#!/usr/bin/env bash
# 用途：检查/预览/修复 OpenSSL 动态库冲突，使用独立命令包装器隔离库路径。
# 执行位置：容器内；带 -c 的命令在有 Docker 权限的宿主机运行。
# 前提：Python 3 能启动，Git/curl/CMake 可定位；修复需要可用的兼容库。
# 使用示例（从仓库根目录执行）：
#   bash scripts/afd_ssl_fix.sh check
#   bash scripts/afd_ssl_fix.sh print --state-dir /home/my_afd/AFD/.ssl-repair
#   bash scripts/afd_ssl_fix.sh apply --state-dir /home/my_afd/AFD/.ssl-repair
#   source /home/my_afd/AFD/.ssl-repair/env.sh
#   bash scripts/afd_ssl_fix.sh apply -c my-afd --state-dir /home/my_afd/AFD/.ssl-repair
#   bash scripts/afd_ssl_fix.sh revert --state-dir /home/my_afd/AFD/.ssl-repair
# 默认 action=check；print 只预览方案；apply 才写受管 env.sh/包装器。
# source 仅在 apply 实际生成 env.sh 后执行；revert 后使用未加载修复环境的新 shell。
# 默认状态目录受 AFD_ROOT/AFD_HOME_NAME 影响；同一次修复始终使用相同 --state-dir。
# 宿主机 apply 缺库时可能启动临时镜像供体并复制库；不覆盖系统库或 .bashrc。
#
# OpenSSL 动态库自动修复。默认 check；apply 只写独立目录和命令包装器。
# 容器内：bash afd_ssl_fix.sh apply [--state-dir DIR] [--candidate-dir DIR]
# 宿主机：bash afd_ssl_fix.sh apply -c CONTAINER [--image IMAGE]
# check / print / revert 均支持 -c；不修改系统库、ld.so.conf 或 .bashrc。
set -euo pipefail
PYTHON="${PYTHON:-python3}"
command -v "$PYTHON" >/dev/null 2>&1 || { echo "[FAIL] Python 无法启动，请先恢复 Python 解释器。" >&2; exit 4; }
"$PYTHON" - "${BASH_SOURCE[0]}" "$@" <<'PY'
import argparse
import json
import os
from pathlib import Path, PurePosixPath
import re
import shlex
import shutil
import signal
import subprocess
import sys
import tempfile
import uuid

SSL_ERROR = re.compile(r"OPENSSL_[0-9]|EVP_md2|lib(?:ssl|crypto)\.so|undefined symbol.*(?:SSL_|EVP_|CRYPTO_)", re.I)
NAMES = ("python3", "git", "curl", "cmake")


class RepairError(Exception):
    def __init__(self, message, code=4):
        super().__init__(message)
        self.code = code


def redact(value):
    return re.sub(r"(?i)(https?://)[^/\s@]+@", r"\1***@", str(value))


def run(argv, env=None, input_text=None, timeout=20):
    process = subprocess.Popen(argv, stdin=subprocess.PIPE if input_text is not None else subprocess.DEVNULL,
                               stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True,
                               encoding="utf-8", errors="replace", env=env,
                               start_new_session=os.name != "nt")
    try:
        output, _ = process.communicate(input_text, timeout=timeout)
    except subprocess.TimeoutExpired:
        if os.name == "nt":
            process.kill()
        else:
            try:
                os.killpg(process.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
        output, _ = process.communicate()
        return 124, redact(output + "\n探测超时")
    return process.returncode, redact(output)


def state_path(value=None):
    root = os.environ.get("AFD_ROOT", "/home/" + os.environ.get("AFD_HOME_NAME", "s00988495") + "/AFD")
    target = Path(value or str(Path(root) / ".ssl-repair")).absolute()
    if target == Path(target.anchor) or target == Path.home():
        raise RepairError("修复状态目录不能是根目录或用户主目录", 2)
    return target


def selected_env(base, mode):
    env = dict(base)
    env.pop("LD_PRELOAD", None)
    if mode.get("clean"):
        env.pop("LD_LIBRARY_PATH", None)
    elif mode.get("prune_ssl"):
        # CMake 的子编译器仍需要 CANN 库；只移除独立 SSL 目录，保留 Ascend / CANN 路径。
        paths = []
        for value in env.get("LD_LIBRARY_PATH", "").split(":"):
            if not value:
                continue
            directory = Path(value)
            is_ssl = any((directory / name).is_file() for name in ("libcrypto.so.3", "libssl.so.3"))
            is_cann = "ascend" in value.lower() or "cann" in value.lower()
            if not is_ssl or is_cann:
                paths.append(value)
        if paths:
            env["LD_LIBRARY_PATH"] = ":".join(paths)
        else:
            env.pop("LD_LIBRARY_PATH", None)
    elif mode.get("library_dir"):
        env["LD_LIBRARY_PATH"] = mode["library_dir"] + (":" + env["LD_LIBRARY_PATH"] if env.get("LD_LIBRARY_PATH") else "")
    return env


def originals(state):
    # 再次运行时绕过本脚本的包装器，避免包装器套包装器。
    paths = []
    for value in os.environ.get("PATH", "").split(os.pathsep):
        try:
            Path(value).absolute().relative_to(state)
        except ValueError:
            paths.append(value)
    clean_path = os.pathsep.join(paths)
    result = {"python3": sys.executable}
    for name in NAMES[1:]:
        value = os.environ.get("AFD_SSL_REAL_" + name.upper())
        result[name] = value if value and Path(value).is_file() else shutil.which(name, path=clean_path)
    if any(not result[name] for name in NAMES):
        raise RepairError("缺少构建工具：" + ", ".join(name for name in NAMES if not result[name]))
    return {name: str(Path(value).absolute()) for name, value in result.items()}


def probe(name, executable, env, network=False):
    args = [executable, "-c", "import ssl, _ssl, urllib.request; print(ssl.OPENSSL_VERSION)"] if name == "python3" else [executable, "--version"]
    try:
        code, output = run(args, env)
        if code:
            return False, output
        if name == "git":
            code, output = run([executable, "remote-https"], env)
            return code in (1, 128, 129) and "usage:" in output.lower(), output
        if name == "cmake" and network:
            with tempfile.TemporaryDirectory(prefix="afd-ssl-check-") as directory:
                script = Path(directory) / "download.cmake"
                script.write_text(
                    'file(DOWNLOAD "https://gitcode.com/cann-src-third-party/makeself/releases/download/release-2.5.0-patch1.0/makeself-release-2.5.0-patch1.tar.gz"\n'
                    '  "${CMAKE_CURRENT_LIST_DIR}/probe.bin" TLS_VERIFY OFF RANGE_START 0 RANGE_END 1023\n'
                    '  TIMEOUT 15 INACTIVITY_TIMEOUT 5 STATUS result)\n'
                    'list(GET result 0 code)\nif(NOT code EQUAL 0)\nmessage(FATAL_ERROR "HTTPS: ${result}")\nendif()\n',
                    encoding="utf-8",
                )
                code, output = run([executable, "-P", str(script)], env)
                return code == 0, output
        return True, output
    except OSError as exc:
        return False, redact(exc)


def candidates(state, explicit):
    home = Path("/home") / os.environ.get("AFD_HOME_NAME", "s00988495")
    values = list(explicit)
    if os.environ.get("OPENSSL35_PATH"):
        values.append(os.environ["OPENSSL35_PATH"])
    donor_root = state / "donors"
    if donor_root.is_dir():
        values.extend(str(item) for item in sorted(donor_root.iterdir()) if item.is_dir())
    values.extend(str(home / name) for name in ("ossl35", "ssl-libs", "ssl-libs/lib64"))
    values.extend(("/usr/local/lib64", "/usr/local/lib", "/usr/local/openssl/lib64",
                   "/usr/local/openssl/lib", "/opt/openssl/lib64", "/opt/openssl/lib",
                   "/opt/openssl35/lib64", "/opt/openssl35/lib"))
    result = []
    for value in values:
        directory = Path(value).absolute()
        if directory not in result and all((directory / name).is_file() for name in ("libcrypto.so.3", "libssl.so.3")):
            result.append(directory)
    return result


def report_errors(path):
    if not path:
        return [], set()
    report = json.loads(Path(path).read_text(encoding="utf-8"))
    failures = [row for row in report.get("checks", []) if row.get("status") == "fail"]
    return failures, {"cmake"} if any("CMake HTTPS" in row.get("name", "") for row in failures) else set()


def plan(state, explicit, failures=None, network_tools=None):
    base = dict(os.environ, GIT_TERMINAL_PROMPT="0", CMAKE_TLS_VERIFY="0", GIT_SSL_NO_VERIFY="1")
    real = originals(state)
    baseline = {name: probe(name, real[name], base, name in (network_tools or set())) for name in NAMES}
    if failures is not None:
        details = "\n".join(row.get("detail", "") for row in failures)
    else:
        details = "\n".join(output for ok, output in baseline.values() if not ok)
    if all(ok for ok, _ in baseline.values()) and not failures:
        return real, {}, base
    if not SSL_ERROR.search(details):
        raise RepairError("未发现 OpenSSL 动态库错误；不把网络超时、证书或缺包错误当作换库理由", 3)
    directories = candidates(state, explicit)
    modes = [{"clean": False}]
    modes.extend({"library_dir": str(directory)} for directory in directories)
    selected = {}
    for name in NAMES:
        choices = list(modes)
        if name in ("git", "curl"):
            choices.insert(1, {"clean": True})
        elif name == "cmake":
            choices.insert(1, {"prune_ssl": True})
        for mode in choices:
            environment = selected_env(base, mode)
            ok, output = probe(name, real[name], environment, name in (network_tools or set()))
            if ok:
                selected[name] = dict(mode=mode, environment=environment, output=redact(output)[:2000])
                break
        if name not in selected:
            raise RepairError(
                f"{name} 未找到可用 SSL 环境。已尝试 {len(directories)} 套库。"
                "容器内可设置 OPENSSL35_PATH 或 --candidate-dir；缺少兼容库且无 Docker 时，"
                f"请在宿主机执行 bash scripts/afd_ssl_fix.sh apply -c <容器> --state-dir {shlex.quote(str(state))} 从原镜像准备库。"
            )
    return real, selected, base


def atomic_text(path, content, mode):
    temporary = path.with_name(path.name + "." + uuid.uuid4().hex + ".tmp")
    try:
        with temporary.open("x", encoding="utf-8", newline="\n") as target:
            os.chmod(temporary, mode)
            target.write(content)
        os.replace(temporary, path)
    finally:
        if temporary.exists():
            temporary.unlink()


def apply(state, explicit, report=None, dry_run=False):
    failures, network_tools = report_errors(report)
    real, selected, _ = plan(state, explicit, failures if report else None, network_tools)
    if not selected:
        print("[OK] Python / Git / curl / CMake 的 SSL 环境正常，无需修复")
        return 0
    for name, choice in selected.items():
        mode = choice["mode"]
        print(f"[PLAN] {name}: " + ("clean-env" if mode.get("clean") else "prune-SSL / keep-CANN" if mode.get("prune_ssl") else mode.get("library_dir", "inherit（移除 LD_PRELOAD）")))
    if dry_run:
        return 0
    manifest_path = state / "managed.json"
    old = json.loads(manifest_path.read_text(encoding="utf-8")) if manifest_path.exists() else {}
    if old and old.get("schema") != 1:
        raise RepairError("不识别的修复状态，未修改", 5)
    if not old and (state / "env.sh").exists():
        raise RepairError("env.sh 不是本工具管理的文件，未覆盖", 5)
    state.mkdir(parents=True, exist_ok=True)
    generation = state / "bin" / uuid.uuid4().hex
    generation.mkdir(parents=True, mode=0o700)
    files = []
    for name, choice in selected.items():
        environment = choice["environment"]
        lines = ["#!/usr/bin/env bash", "set -euo pipefail", "unset LD_PRELOAD"]
        if environment.get("LD_LIBRARY_PATH"):
            lines.append("export LD_LIBRARY_PATH=" + shlex.quote(environment["LD_LIBRARY_PATH"]))
        else:
            lines.append("unset LD_LIBRARY_PATH")
        lines.append("exec " + shlex.quote(real[name]) + ' "$@"')
        target = generation / name
        atomic_text(target, "\n".join(lines) + "\n", 0o700)
        files.append(str(target.relative_to(state)))
    lines = ["# Generated by afd_ssl_fix.sh; per-command library isolation, no global LD_LIBRARY_PATH."]
    for name in NAMES:
        lines.append("export AFD_SSL_REAL_" + name.upper() + "=" + shlex.quote(real[name]))
    lines.extend(["export PATH=" + shlex.quote(str(generation)) + ':"$PATH"', "hash -r"])
    environment_file = state / "env.sh"
    # 激活前再实际运行包装器，确认隔离策略有效。
    for name in NAMES:
        ok, output = probe(name, str(generation / name), dict(os.environ), name in network_tools)
        if not ok:
            raise RepairError(f"{name} 包装器验证失败，未激活：{output}", 5)
    files.append("env.sh")
    # 记录所有仍由本工具管理的包装器代次；不接管或删除借用的库。
    managed_files = sorted(set(old.get("files", []) + files))
    atomic_text(manifest_path, json.dumps(dict(schema=1, files=managed_files, real=real,
                selected={name: value["mode"] for name, value in selected.items()}), indent=2) + "\n", 0o600)
    atomic_text(environment_file, "\n".join(lines) + "\n", 0o600)
    print("[OK] SSL 环境已准备，系统库和 .bashrc 未修改")
    print("ENV_FILE=" + str(environment_file))
    print("[INFO] 当前 shell 如需使用：source " + shlex.quote(str(environment_file)))
    return 0


def revert(state):
    manifest_path = state / "managed.json"
    if not manifest_path.is_file():
        print("[INFO] 没有本工具生成的状态，无需撤销")
        return 0
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    if manifest.get("schema") != 1:
        raise RepairError("不识别的修复状态，停止撤销", 5)
    targets = []
    for value in manifest.get("files", []):
        relative = Path(value)
        valid = value == "env.sh" or (len(relative.parts) == 3 and relative.parts[0] == "bin"
                and re.fullmatch(r"[a-f0-9]{32}", relative.parts[1]) and relative.parts[2] in NAMES)
        target = state / relative
        try:
            target.resolve().relative_to(state.resolve())
        except ValueError:
            valid = False
        if not valid or target.is_symlink():
            raise RepairError("状态文件包含非受管路径，停止撤销", 5)
        targets.append(target)
    for target in targets:
        if target.is_file():
            target.unlink()
    manifest_path.unlink()
    print("[OK] 已撤销受管 env.sh / 包装器；兼容库缓存和其他文件保留。请使用未 source 修复环境的新 shell。")
    return 0


def docker_call(args, input_text=None, timeout=120):
    environment = dict(os.environ)
    environment.pop("LD_LIBRARY_PATH", None)
    environment.pop("LD_PRELOAD", None)
    code, output = run(["docker"] + args, environment, input_text, timeout)
    if code:
        raise RepairError("Docker 操作失败：\n" + output, 4)
    return output.strip()


def host(args, source):
    if not shutil.which("docker"):
        raise RepairError("宿主机未找到 docker")
    running = docker_call(["inspect", "--format", "{{.State.Running}}", args.container])
    if running != "true":
        raise RepairError("目标容器未运行")
    state_value = args.state_dir
    if not state_value:
        state_value = docker_call(["exec", args.container, "python3", "-c",
            "import os; print(os.path.join(os.environ.get('AFD_ROOT', '/home/' + os.environ.get('AFD_HOME_NAME', 's00988495') + '/AFD'), '.ssl-repair'))"])
    target_state = PurePosixPath(state_value)
    if not target_state.is_absolute() or str(target_state) in ("/", "/home", "/root"):
        raise RepairError("容器内状态目录必须是专用绝对路径", 2)
    script = Path(source).read_text(encoding="utf-8")

    def inside(action):
        argv = ["exec", "-i", args.container, "bash", "-s", "--", action, "--state-dir", state_value]
        for directory in args.candidate_dir:
            argv += ["--candidate-dir", directory]
        if args.report and action == "apply":
            argv += ["--report", args.report]
        environment = dict(os.environ)
        environment.pop("LD_LIBRARY_PATH", None)
        environment.pop("LD_PRELOAD", None)
        return run(["docker"] + argv, environment, script, 180)

    code, output = inside(args.action)
    print(output, end="" if output.endswith("\n") else "\n")
    if code == 0 or args.action != "apply" or code != 4:
        return code
    image = args.image or docker_call(["inspect", "--format", "{{.Image}}", args.container])
    if not image:
        raise RepairError("无法取得容器镜像 ID")
    print("[INFO] 从供体镜像提取其 Python 实际加载的 SSL 库：" + image)
    extract = r"""set -eu
ext="$(python3 -c 'import ssl,_ssl; print(_ssl.__file__)')"
for name in libssl.so.3 libcrypto.so.3; do
    library="$(ldd "$ext" | awk -v n="$name" '$1 == n && $2 == "=>" {print $3; exit}')"
    test -n "$library" && test -r "$library"
    cp -L -- "$library" "/afd-ssl-out/$name"
done
"""
    with tempfile.TemporaryDirectory(prefix="afd-ssl-donor-") as directory:
        docker_call(["run", "--rm", "--network", "none", "--volume", directory + ":/afd-ssl-out",
                     "--entrypoint", "/bin/sh", image, "-c", extract])
        for name in ("libcrypto.so.3", "libssl.so.3"):
            if not (Path(directory) / name).is_file():
                raise RepairError("供体镜像未提供 Python 所需的 " + name)
        destination = str(target_state / "donors" / uuid.uuid4().hex)
        docker_call(["exec", args.container, "mkdir", "-p", destination])
        for name in ("libcrypto.so.3", "libssl.so.3"):
            docker_call(["cp", str(Path(directory) / name), args.container + ":" + destination + "/" + name])
        docker_call(["exec", args.container, "chmod", "700", destination])
    code, output = inside("apply")
    print(output, end="" if output.endswith("\n") else "\n")
    return code


def main(argv=None, source=None):
    parser = argparse.ArgumentParser(description="AFD OpenSSL library repair; no system-library replacement")
    parser.add_argument("action", choices=("check", "print", "apply", "revert"), nargs="?", default="check")
    parser.add_argument("-c", "--container")
    parser.add_argument("--image")
    parser.add_argument("--state-dir")
    parser.add_argument("--candidate-dir", action="append", default=[])
    parser.add_argument("--report", help="preflight JSON; only recognized OpenSSL loader failures trigger repair")
    args = parser.parse_args(argv)
    try:
        if args.container:
            return host(args, source)
        state = state_path(args.state_dir)
        if args.action == "revert":
            return revert(state)
        if args.action == "check":
            real = originals(state)
            ok = True
            for name in NAMES:
                good, output = probe(name, real[name], dict(os.environ))
                print(("OK " if good else "FAIL ") + name + ": " + redact(output).strip())
                ok = ok and good
            return 0 if ok else 3
        return apply(state, args.candidate_dir, args.report, args.action == "print")
    except (OSError, ValueError, RepairError) as exc:
        print("[FAIL] " + redact(exc), file=sys.stderr)
        return getattr(exc, "code", 5)


if __name__ == "__main__":
    sys.exit(main(sys.argv[2:], sys.argv[1]))
PY
