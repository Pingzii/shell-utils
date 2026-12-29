# 用途：SSL 扫描与构建前检查回归；无需真实 NPU，使用临时目录/模拟依赖。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_preflight.py' -v
# Windows 请把 BASH_FOR_TEST 指向 Git Bash，并设置 PYTHONUTF8=1。
# 会启动本地模拟进程/服务或写临时目录；结果不代表 Ascend 实机验证通过。
"""Hardware-independent SSL preflight and build-gate regressions.

Run: python3 -m unittest discover -s tests -v
Set BASH_FOR_TEST to Git Bash on Windows.
"""
import contextlib
import io
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import types
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")
SCANNER = (ROOT / "scripts" / "afd_preflight.sh").read_text(encoding="utf-8")
PROGRAM = SCANNER.split("<<'PY' || scan_status=$?\n", 1)[1].split("\nPY\n", 1)[0]


class PreflightTests(unittest.TestCase):
    def scan(self, broken="", net=True, dirty=False, missing=""):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            helper = work / "git-remote-https"
            helper.touch()
            report = work / "report.json"
            calls = []

            class Process:
                pid = 12345

                def __init__(self, args, **kwargs):
                    self.args = args
                    self.env = kwargs["env"]
                    self.returncode = 0
                    self.count = 0
                    calls.append((args, kwargs))
                    if broken == "spawn" and args[0] == "fake-cmake":
                        raise OSError("cannot load cmake")

                def communicate(self, timeout=None):
                    self.count += 1
                    args = self.args
                    executable = args[0]
                    tag, code, output = "", 0, "OK"
                    if executable == sys.executable:
                        if "find_spec" in args[-1]:
                            output = str(work / "_ssl.so")
                        elif len(args) > 2 and "urlopen" in args[2]:
                            tag, output = "python-net", "HTTP 200 read 256 bytes"
                        else:
                            tag, output = "python", "OpenSSL test\n_ssl=/test/_ssl.so"
                    elif executable == "fake-git":
                        if "remote-https" in args:
                            tag, code, output = "helper", 128, "usage: git remote-curl <remote> [<url>]"
                        elif "--exec-path" in args:
                            output = str(work)
                        elif "ls-remote" in args:
                            tag, output = "git-net", "abc123 refs/heads/main"
                        else:
                            tag, output = "git", "git version test"
                    elif executable == str(helper):
                        tag, code, output = "helper", 128, "usage: git remote-curl <remote> [<url>]"
                    elif executable == "fake-curl":
                        tag = "curl" if "--version" in args else "curl-net"
                        output = "curl test" if "--version" in args else "HTTP 200"
                    elif executable == "fake-cmake":
                        tag = "cmake" if "--version" in args else "cmake-net"
                        if tag == "cmake-net":
                            text = Path(args[-1]).read_text(encoding="utf-8")
                            assert "TLS_VERIFY OFF" in text and "RANGE_START" in text
                            assert self.env["AFD_PROBE_URL"].startswith("https://gitcode.com/")
                        output = "cmake test"
                    if broken == "timeout" and tag == "cmake-net" and self.count == 1:
                        raise subprocess.TimeoutExpired(args, timeout)
                    dirty_failure = broken == "dirty-git" and tag == "git" and "LD_LIBRARY_PATH" in self.env
                    if (broken and tag == broken) or dirty_failure:
                        code = 1
                        output = 'OPENSSL_3.3.0 not found\npath="C:\\libs"\nhttp://u:secret@proxy:8080'
                    self.returncode = code
                    return output, None

                def kill(self):
                    self.returncode = -9

            def which(name):
                if name == missing:
                    return None
                return {"git": "fake-git", "curl": "fake-curl", "cmake": "fake-cmake"}.get(name)

            environment = dict(os.environ, CMAKE_TLS_VERIFY="0", GIT_SSL_NO_VERIFY="1",
                               http_proxy="http://u:secret@proxy:8080")
            environment.pop("LD_LIBRARY_PATH", None)
            environment.pop("LD_PRELOAD", None)
            if dirty:
                environment["LD_LIBRARY_PATH"] = "/test/broken-libs"
            output = io.StringIO()
            with mock.patch.dict(os.environ, environment, clear=True), \
                 mock.patch.object(sys, "argv", ["preflight", str(int(net)), "1", str(report)]), \
                 mock.patch("shutil.which", side_effect=which), \
                 mock.patch("subprocess.Popen", side_effect=Process), \
                 mock.patch("os.killpg", create=True), contextlib.redirect_stdout(output):
                try:
                    exec(compile(PROGRAM, "afd_preflight.sh", "exec"), {})
                    status = 0
                except SystemExit as exc:
                    status = exc.code
            data = json.loads(report.read_text(encoding="utf-8"))
            return status, data, output.getvalue(), calls

    def test_healthy_scan_checks_real_download_clients_and_writes_json(self):
        status, data, output, calls = self.scan()
        self.assertEqual(status, 0, output)
        self.assertEqual(data["fails"], 0)
        names = {row["name"] for row in data["checks"]}
        self.assertIn("Python HTTPS", names)
        self.assertIn("Git HTTPS helper", names)
        self.assertIn("CMake HTTPS / abseil", names)
        self.assertIn("CMake HTTPS / makeself", names)
        self.assertEqual(sum("Git remote / " in name for name in names), 3)
        vllm_probe = next(args for args, _ in calls if "ls-remote" in args
                          and "https://github.com/vllm-project/vllm.git" in args)
        self.assertEqual(vllm_probe[-1], "refs/tags/v0.36.0")
        self.assertNotIn("secret", json.dumps(data))
        self.assertNotIn("secret", output)

    def test_runtime_and_network_failures_are_fatal_with_valid_redacted_json(self):
        for broken in ("python", "git", "helper", "curl", "cmake",
                       "python-net", "git-net", "curl-net", "cmake-net", "spawn"):
            with self.subTest(broken=broken):
                status, data, output, _ = self.scan(broken=broken)
                self.assertEqual(status, 2, output)
                self.assertGreater(data["fails"], 0)
                self.assertNotIn("secret", json.dumps(data))
                self.assertNotIn("secret", output)

    def test_clean_environment_is_diagnostic_and_does_not_turn_failure_into_pass(self):
        status, data, output, calls = self.scan(broken="dirty-git", dirty=True)
        self.assertEqual(status, 2, output)
        self.assertTrue(any(row["name"] == "git runtime / clean-env" for row in data["checks"]))
        environments = [kwargs["env"] for args, kwargs in calls if args == ["fake-git", "--version"]]
        self.assertEqual(len(environments), 2)
        self.assertIn("LD_LIBRARY_PATH", environments[0])
        self.assertNotIn("LD_LIBRARY_PATH", environments[1])

    def test_missing_tool_is_fatal(self):
        status, data, output, _ = self.scan(missing="cmake")
        self.assertEqual(status, 2, output)
        self.assertTrue(any(row["name"] == "cmake" and row["status"] == "fail" for row in data["checks"]))

    def test_local_only_scan_does_not_run_network_probes(self):
        status, data, output, calls = self.scan(net=False)
        self.assertEqual(status, 0, output)
        self.assertFalse(data["network_checked"])
        self.assertEqual(data["warns"], 1)
        self.assertFalse(any("ls-remote" in args or "-P" in args for args, _ in calls))

    def test_timeout_is_fatal(self):
        status, data, output, _ = self.scan(broken="timeout")
        # The timeout path remains a failure even if the killed fixture returns code zero.
        self.assertEqual(status, 2, output)
        self.assertTrue(any("超过 1s" in row["detail"] for row in data["checks"]))


class BuildRuntimeTests(unittest.TestCase):
    def test_plugin_target_gate_rejects_an_existing_034_checkout(self):
        source = (ROOT / "scripts/afd_build_and_compile.sh").read_text(encoding="utf-8")
        program = source.split("# Check the plugin's declared vLLM target", 1)[1]
        program = program.split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
        with tempfile.TemporaryDirectory() as directory:
            config = Path(directory) / "pyproject.toml"
            for version in ("0.34.0", "0.36.0"):
                with self.subTest(version=version):
                    config.write_text(
                        '[project]\nname="fixture"\n[project.optional-dependencies]\n'
                        f'vllm=["vllm=={version}"]\n', encoding="utf-8",
                    )
                    result = subprocess.run(
                        [sys.executable, "-c", program, str(config), "0.36.0"],
                        capture_output=True, text=True,
                    )
                    self.assertEqual(result.returncode == 0, version == "0.36.0")
                    if version == "0.34.0":
                        self.assertIn("does not declare vllm==0.36.0", result.stderr)

    def test_runtime_gate_accepts_target_and_rejects_old_stack_before_device_queries(self):
        source = (ROOT / "scripts/afd_build_and_compile.sh").read_text(encoding="utf-8")
        program = source.split("# 6. torch / torch_npu 检查", 1)[1]
        program = program.split("<<'PY'\n", 1)[1].split("\nPY\n", 1)[0]
        for torch_version, npu_version, accepted in (
            ("2.13.0+cpu", "2.13.0.post1+dev20261216", True),
            ("2.10.0+cpu", "2.13.0.post1+dev20261216", False),
            ("2.13.0+cpu", "2.10.0.post7", False),
        ):
            with self.subTest(torch=torch_version, torch_npu=npu_version):
                npu = types.SimpleNamespace(
                    device_count=mock.Mock(return_value=1),
                    get_device_name=mock.Mock(return_value="fixture"),
                )
                versions = {"torch": torch_version, "torch-npu": npu_version}
                modules = {
                    "torch": types.SimpleNamespace(__version__=torch_version, npu=npu),
                    "torch_npu": types.SimpleNamespace(__version__=npu_version),
                }
                with mock.patch.dict(sys.modules, modules), \
                     mock.patch("importlib.metadata.version", side_effect=versions.__getitem__), \
                     contextlib.redirect_stdout(io.StringIO()):
                    if accepted:
                        exec(compile(program, "build-runtime", "exec"), {})
                        npu.device_count.assert_called_once()
                    else:
                        with self.assertRaisesRegex(RuntimeError, "requires.*found"):
                            exec(compile(program, "build-runtime", "exec"), {})
                        npu.device_count.assert_not_called()


@unittest.skipUnless(BASH, "Bash is required")
class BuildGateTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.root = self.work / "AFD"
        for name in ("vllm", "vllm-ascend", "afd-plugin"):
            target = self.root / name
            target.mkdir(parents=True)
            (target / "keep.patch").write_text("do not remove", encoding="utf-8")
        self.script = self.work / "afd_build_and_compile.sh"
        shutil.copyfile(ROOT / "scripts" / "afd_build_and_compile.sh", self.script)
        self.shim_dir = self.work / "bin"
        self.shim_dir.mkdir()
        python = shlex.quote(sys.executable.replace("\\", "/"))
        (self.shim_dir / "python3").write_text("#!/usr/bin/env bash\nexec " + python + ' "$@"\n', encoding="utf-8")
        (self.shim_dir / "python3").chmod(0o755)
        self.env = dict(os.environ, AFD_ROOT=str(self.root), PYTHONUTF8="1")
        self.env.pop("AFD_PREFLIGHT_NET", None)

    def run_build(self, *args):
        bin_path = self.shim_dir.as_posix()
        if os.name == "nt":
            bin_path = "/" + bin_path[0].lower() + bin_path[2:]
        command = "export PATH=" + shlex.quote(bin_path) + ':"$PATH"\nbash ' + shlex.quote(self.script.as_posix())
        command += " " + " ".join(shlex.quote(arg) for arg in args)
        return subprocess.run([BASH, "-c", command], env=self.env, cwd=self.work,
                              text=True, encoding="utf-8", capture_output=True, timeout=30)

    def assert_sources_preserved(self):
        for name in ("vllm", "vllm-ascend", "afd-plugin"):
            self.assertEqual((self.root / name / "keep.patch").read_text(encoding="utf-8"), "do not remove")

    def test_failed_preflight_stops_force_before_cleanup_and_install(self):
        (self.work / "afd_preflight.sh").write_text("echo scan-failed\nexit 2\n", encoding="utf-8")
        result = self.run_build("--force")
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("no source cleanup, clone or compilation", result.stdout + result.stderr)
        self.assert_sources_preserved()

    def test_missing_scanner_stops_before_cleanup(self):
        result = self.run_build("--force")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("afd_preflight.sh must be next", result.stdout + result.stderr)
        self.assert_sources_preserved()

    def test_preflight_only_passes_environment_and_stops_before_torch(self):
        (self.work / "afd_preflight.sh").write_text(
            '[[ "$CMAKE_TLS_VERIFY" == 0 && "$GIT_SSL_NO_VERIFY" == 1 ]] || exit 9\n'
            'printf "SCAN_ARGS=%s\\n" "$*"\n', encoding="utf-8")
        self.env["AFD_PREFLIGHT_NET"] = "0"
        result = self.run_build("--force", "--preflight-only")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("--no-net", result.stdout)
        self.assertIn("[DONE] Preflight only.", result.stdout)
        self.assertNotIn("Checking torch", result.stdout)
        self.assert_sources_preserved()

    def test_scanner_rejects_missing_values_and_invalid_timeout(self):
        for args in (["--json"], ["--container"], ["--python"], ["--timeout", "0"], ["--timeout", "999"]):
            with self.subTest(args=args):
                result = subprocess.run([BASH, str(ROOT / "scripts" / "afd_preflight.sh"), *args],
                                        text=True, encoding="utf-8", capture_output=True, timeout=10)
                self.assertEqual(result.returncode, 3, result.stdout + result.stderr)


    def repair_stub(self, body):
        (self.work / "afd_ssl_fix.sh").write_text(body, encoding="utf-8")

    def repair_scanner(self, after_repair_success=True):
        body = 'printf "scan\\n" >> "$AFD_ROOT/scan-count"\n'
        body += 'if [[ "${AFD_SSL_TEST_FIXED:-}" != 1 ]]; then exit 2; fi\n'
        body += "exit 0\n" if after_repair_success else "exit 2\n"
        (self.work / "afd_preflight.sh").write_text(body, encoding="utf-8")

    def good_repair(self):
        self.repair_stub('state=""\nwhile [[ $# -gt 0 ]]; do\n'
                         'case "$1" in --state-dir) state="$2"; shift 2;; *) shift;; esac\ndone\n'
                         'mkdir -p "$state"\nprintf "export AFD_SSL_TEST_FIXED=1\\n" > "$state/env.sh"\n')

    def test_ssl_failure_repairs_sources_environment_and_rescans_before_build(self):
        self.repair_scanner()
        self.good_repair()
        result = self.run_build("--force", "--preflight-only")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.root / "scan-count").read_text().splitlines(), ["scan", "scan"])
        self.assertIn("[DONE] Preflight only", result.stdout)
        self.assert_sources_preserved()

    def test_failed_repair_never_reaches_cleanup(self):
        self.repair_scanner()
        self.repair_stub("exit 4\n")
        result = self.run_build("--force")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SSL repair failed", result.stdout + result.stderr)
        self.assert_sources_preserved()

    def test_failed_rescan_never_reaches_cleanup(self):
        self.repair_scanner(after_repair_success=False)
        self.good_repair()
        result = self.run_build("--force")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("SSL repair validation failed", result.stdout + result.stderr)
        self.assert_sources_preserved()

    def test_repair_without_env_file_does_not_continue(self):
        self.repair_scanner()
        self.repair_stub("exit 0\n")
        result = self.run_build("--force")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("did not produce env.sh", result.stdout + result.stderr)
        self.assert_sources_preserved()


if __name__ == "__main__":
    unittest.main()
