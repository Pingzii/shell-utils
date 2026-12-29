#!/usr/bin/env bash
# AFD 构建前 SSL / 动态库扫描，不安装、不换库、不修改全局配置。
# 在实际构建容器的当前 shell 内执行：
#   bash afd_preflight.sh
#   bash afd_preflight.sh --no-net
#   bash afd_preflight.sh --json runs/preflight.json
# 宿主机入口（容器默认环境，不加载登录配置）：
#   bash afd_preflight.sh -c <container>
# 默认进行有超时的 HTTPS / Git / CMake 下载探测。
# 退出码：0 通过；2 扫描失败；3 参数错误。
#
# 使用示例补充（从仓库根目录执行）：
#   bash scripts/afd_preflight.sh --no-net
#   bash scripts/afd_preflight.sh --json runs/preflight.json --timeout 20
#   bash scripts/afd_preflight.sh -c my-afd --no-net
# 位置：容器内扫描当前环境；-c 则从宿主机通过 Docker 扫描容器默认环境。
# 前提：Python 3、Git、curl、CMake；网络探测还需要下载站点可达。
# 结果：终端检查项；--json 写报告，配合 -c 时报告路径位于容器内。
# 单独运行不修复动态库、不安装包；--no-net 不等于完整联网检查通过。
set -euo pipefail

CONTAINER=""
PYTHON="${PYTHON:-python3}"
JSON_OUT=""
DO_NET=1
PROBE_TIMEOUT=20

usage() {
    sed -n '2,10p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    echo "选项：-c|--container NAME，--python EXE，--json PATH，--no-net，--timeout SECONDS（默认20，范围1～120）"
}
need_value() {
    if [[ $# -lt 2 || -z "$2" || "$2" == --* ]]; then
        echo "[ERROR] $1 缺少参数值。" >&2
        exit 3
    fi
}
while [[ $# -gt 0 ]]; do
    case "$1" in
        -c|--container) need_value "$@"; CONTAINER="$2"; shift 2 ;;
        --python) need_value "$@"; PYTHON="$2"; shift 2 ;;
        --json) need_value "$@"; JSON_OUT="$2"; shift 2 ;;
        --timeout) need_value "$@"; PROBE_TIMEOUT="$2"; shift 2 ;;
        --no-net) DO_NET=0; shift ;;
        -h|--help) usage; exit 0 ;;
        *) echo "[ERROR] 未知参数：$1" >&2; usage >&2; exit 3 ;;
    esac
done
if [[ ! "$PROBE_TIMEOUT" =~ ^[1-9][0-9]{0,2}$ ]] || (( PROBE_TIMEOUT > 120 )); then
    echo "[ERROR] --timeout 必须是 1～120 的整数。" >&2
    exit 3
fi

if [[ -n "$CONTAINER" ]]; then
    command -v docker >/dev/null 2>&1 || { echo "[FAIL] 未找到 docker。" >&2; exit 2; }
    if [[ "$(docker inspect --format '{{.State.Running}}' "$CONTAINER" 2>/dev/null)" != true ]]; then
        echo "[FAIL] 容器不存在、未运行或无权限：$CONTAINER" >&2
        exit 2
    fi
    args=(--python "$PYTHON" --timeout "$PROBE_TIMEOUT")
    [[ "$DO_NET" == 1 ]] || args+=(--no-net)
    [[ -z "$JSON_OUT" ]] || args+=(--json "$JSON_OUT")
    echo "[INFO] 扫描容器 $CONTAINER 的 docker exec 默认环境；构建时会在实际 shell 环境重查。"
    [[ -z "$JSON_OUT" ]] || echo "[INFO] JSON 保存到容器内：$JSON_OUT"
    exec docker exec -i "$CONTAINER" bash -s -- "${args[@]}" < "${BASH_SOURCE[0]}"
fi
command -v "$PYTHON" >/dev/null 2>&1 || {
    echo "[FAIL] 未找到 Python：$PYTHON；无法开始扫描。" >&2
    exit 2
}

# 与构建脚本一致，只影响本脚本及子进程。
export CMAKE_TLS_VERIFY=0
export GIT_SSL_NO_VERIFY=1
scan_status=0
"$PYTHON" - "$DO_NET" "$PROBE_TIMEOUT" "$JSON_OUT" <<'PY' || scan_status=$?
import json
import os
from pathlib import Path
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import time
from datetime import datetime, timezone

do_net, timeout, json_out = sys.argv[1] == "1", int(sys.argv[2]), sys.argv[3]
checks = []
env = dict(os.environ, LC_ALL="C", GIT_TERMINAL_PROMPT="0")
clean_env = {key: value for key, value in env.items() if key not in ("LD_LIBRARY_PATH", "LD_PRELOAD")}


def redact(text):
    return re.sub(r"(?i)(https?://)[^/\s@]+@", r"\1***@", str(text))


def record(name, status, detail):
    detail = redact(detail).strip()
    checks.append(dict(name=name, status=status, detail=detail))
    print(f"[{status.upper()}] {name}: {detail}", flush=True)


def command(args, child_env=None, seconds=None):
    start = time.monotonic()
    try:
        process = subprocess.Popen(
            args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT, text=True, encoding="utf-8", errors="replace",
            env=child_env or env, start_new_session=os.name != "nt",
        )
        try:
            output, _ = process.communicate(timeout=seconds or timeout)
        except subprocess.TimeoutExpired:
            if os.name == "nt":
                process.kill()
            else:
                try:
                    os.killpg(process.pid, signal.SIGKILL)
                except ProcessLookupError:
                    pass
            output, _ = process.communicate()
            return 124, redact(output + f"\n探测超过 {seconds or timeout}s，已终止"), time.monotonic() - start
        return process.returncode, redact(output), time.monotonic() - start
    except OSError as exc:
        return 127, redact(exc), time.monotonic() - start


def probe(name, args, success=None, diagnose=True):
    code, output, elapsed = command(args)
    ok = success(code, output) if success else code == 0
    summary = output.strip() or f"exit={code}"
    record(name, "ok" if ok else "fail", f"{summary[:6000]} [{elapsed:.1f}s]")
    if not ok and diagnose and (env.get("LD_LIBRARY_PATH") or env.get("LD_PRELOAD")):
        clean_code, clean_output, _ = command(args, clean_env)
        clean_ok = success(clean_code, clean_output) if success else clean_code == 0
        if clean_ok:
            record(name + " / clean-env", "info",
                   "移除 LD_LIBRARY_PATH / LD_PRELOAD 后可运行：存在环境库污染；"
                   "请为该工具单独隔离库路径后重跑扫描，不要全局替换系统库。")
        else:
            record(name + " / clean-env", "info", f"移除库环境仍失败：{clean_output.strip()[:2000]}")
    return ok


def library_info(name, executable):
    if executable and shutil.which("ldd"):
        _, output, _ = command(["ldd", executable])
        lines = [line.strip() for line in output.splitlines()
                 if re.search(r"libssl|libcrypto|not found|OPENSSL_|error", line, re.I)]
        if lines:
            record(name + " / ldd", "info", "\n".join(lines)[:6000])


print("========== AFD SSL preflight ==========", flush=True)
record("host", "info", socket.gethostname())
record("Python executable", "info", sys.executable)
for key in ("LD_LIBRARY_PATH", "LD_PRELOAD"):
    record(key, "info", env.get(key) or "(unset)")
for key in ("http_proxy", "https_proxy", "HTTP_PROXY", "HTTPS_PROXY"):
    record(key, "info", "set（认证信息不输出）" if env.get(key) else "unset")
record("TLS policy", "info", "CMake / Git 证书校验关闭；继续检查 SSL 动态库和实际 HTTPS 通路")
python_ok = probe("Python ssl", [sys.executable, "-c",
    "import ssl, _ssl, urllib.request; "
    "print(ssl.OPENSSL_VERSION); print('_ssl=' + _ssl.__file__)"])
_, ssl_path, _ = command([sys.executable, "-c",
    "from importlib.util import find_spec; s=find_spec('_ssl'); print(s.origin if s else '')"])
library_info("Python _ssl", ssl_path.strip() if "\n" not in ssl_path.strip() else None)

tools = {}
for name in ("git", "curl", "cmake"):
    executable = shutil.which(name)
    tools[name] = executable
    if not executable:
        record(name, "fail", "当前 PATH 中未找到；请在构建环境安装/配置后重试")
        continue
    record(name + " executable", "info", executable)
    tools[name + "_ok"] = probe(name + " runtime", [executable, "--version"])
    library_info(name, executable)

git_https_ok = False
if tools.get("git_ok"):
    code, exec_path, _ = command([tools["git"], "--exec-path"])
    helper = Path(exec_path.strip()) / "git-remote-https" if code == 0 else None
    if helper is None or not helper.is_file():
        record("Git HTTPS helper", "fail", "无法定位 git --exec-path 下的 git-remote-https")
    else:
        # 通过 Git 入口执行 helper，保留自动修复时 Git 包装器的独立库环境。
        git_https_ok = probe("Git HTTPS helper", [tools["git"], "remote-https"],
                            success=lambda code, out: code in (1, 128, 129) and "usage:" in out.lower())
        library_info("Git HTTPS helper（扫描器环境）", str(helper))

if do_net:
    # 复用构建实际会下载的 makeself，避免引入额外域名作为硬门槛。
    probe_url = "https://gitcode.com/cann-src-third-party/makeself/releases/download/release-2.5.0-patch1.0/makeself-release-2.5.0-patch1.tar.gz"
    if python_ok:
        probe("Python HTTPS", [sys.executable, "-c",
            "import ssl, urllib.request, sys; "
            "r=urllib.request.urlopen(sys.argv[1], context=ssl._create_unverified_context(), timeout=int(sys.argv[2])); "
            "data=r.read(256); print('HTTP', r.status, 'read', len(data), 'bytes'); r.close()",
            probe_url, str(timeout)], diagnose=False)
    if tools.get("curl_ok"):
        probe("curl HTTPS", [tools["curl"], "--insecure", "--fail", "--location",
            "--silent", "--show-error", "--connect-timeout", "5", "--max-time", str(timeout),
            "--output", os.devnull, "--write-out", "HTTP %{http_code}\n", probe_url], diagnose=False)
    if git_https_ok:
        for name, url, ref in (
            ("vllm", "https://github.com/vllm-project/vllm.git", "refs/tags/v0.36.0"),
            ("vllm-ascend", "https://github.com/vllm-project/vllm-ascend.git", "refs/heads/main"),
            ("afd-plugin", "https://github.com/vllm-project/afd-plugin.git", "refs/heads/main"),
        ):
            probe("Git remote / " + name, [tools["git"], "-c", "http.lowSpeedLimit=1",
                "-c", "http.lowSpeedTime=5", "ls-remote", "--exit-code", "--refs", url, ref],
                diagnose=False)
    if tools.get("cmake_ok"):
        with tempfile.TemporaryDirectory(prefix="afd-ssl-probe-") as directory:
            script = Path(directory) / "download.cmake"
            script.write_text(
                'file(DOWNLOAD "$ENV{AFD_PROBE_URL}" "${CMAKE_CURRENT_LIST_DIR}/probe.bin"\n'
                '  TLS_VERIFY OFF RANGE_START 0 RANGE_END 1023\n'
                '  TIMEOUT "$ENV{AFD_PROBE_TIMEOUT}" INACTIVITY_TIMEOUT 5 STATUS result)\n'
                'list(GET result 0 code)\nlist(GET result 1 detail)\n'
                'if(NOT code EQUAL 0)\n'
                '  message(FATAL_ERROR "CMake HTTPS status=${code}: ${detail}")\n'
                'endif()\nmessage(STATUS "CMake HTTPS download OK")\n',
                encoding="utf-8",
            )
            for name, url in (
                ("abseil", "https://gitcode.com/cann-src-third-party/abseil-cpp/releases/download/20230802.1/abseil-cpp-20230802.1.tar.gz"),
                ("makeself", "https://gitcode.com/cann-src-third-party/makeself/releases/download/release-2.5.0-patch1.0/makeself-release-2.5.0-patch1.tar.gz"),
            ):
                probe_env = dict(env, AFD_PROBE_URL=url, AFD_PROBE_TIMEOUT=str(timeout))
                code, output, elapsed = command([tools["cmake"], "-P", str(script)], probe_env)
                record("CMake HTTPS / " + name, "ok" if code == 0 else "fail",
                       f"{output.strip()[:6000]} [{elapsed:.1f}s]")
else:
    record("HTTPS probes", "warn", "--no-net：仅检查本地 SSL / 动态库，未验证远端可达性")

fails = sum(row["status"] == "fail" for row in checks)
warns = sum(row["status"] == "warn" for row in checks)
report = dict(host=socket.gethostname(), time=datetime.now(timezone.utc).isoformat(),
              python=sys.executable, network_checked=do_net, fails=fails, warns=warns, checks=checks)
if json_out:
    try:
        target = Path(json_out)
        target.parent.mkdir(parents=True, exist_ok=True)
        target.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
        print(f"[INFO] JSON: {target}", flush=True)
    except OSError as exc:
        record("JSON output", "fail", exc)
        fails += 1
if fails:
    print(f"[FAIL] {fails} 项失败：停止构建。", flush=True)
    print("[HINT] 动态库错误：检查容器 /usr/lib64 挂载及 LD_LIBRARY_PATH / LD_PRELOAD；"
          "关闭证书校验不能修复 OPENSSL_* / EVP_md2 符号缺失。", flush=True)
    print("[HINT] 网络错误：检查宿主机 IPOP、代理映射和对应下载域名；"
          "修复后在同一构建 shell 重跑本检查。", flush=True)
    sys.exit(2)
print(f"[PASS] SSL preflight 通过（{warns} 项提醒）。", flush=True)
PY
if [[ "$scan_status" != 0 ]]; then
    echo "[FAIL] SSL preflight 未通过（exit=$scan_status）；未开始构建。" >&2
    exit 2
fi
