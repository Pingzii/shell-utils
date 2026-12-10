# 用途：OpenSSL 修复规划、包装器和撤销回归；无需真实 NPU，使用临时目录/模拟依赖。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_ssl_fix.py' -v
# Windows 请把 BASH_FOR_TEST 指向 Git Bash，并设置 PYTHONUTF8=1。
# 会启动本地模拟进程/服务或写临时目录；结果不代表 Ascend 实机验证通过。
"""OpenSSL repair planning, activation, donor extraction and safe revert tests."""
import contextlib
import io
import json
import os
from pathlib import Path
import tempfile
import shlex
import shutil
import subprocess
from types import SimpleNamespace
import unittest
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
SOURCE = (ROOT / "scripts" / "afd_ssl_fix.sh").read_text(encoding="utf-8")
PROGRAM = SOURCE.split("<<'PY'\n", 1)[1].rsplit("\nPY\n", 1)[0]


class SslRepairTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.state = self.work / "state"
        self.library = self.work / "compatible ssl's libs"
        self.library.mkdir()
        for name in ("libcrypto.so.3", "libssl.so.3"):
            (self.library / name).write_text("fixture", encoding="utf-8")
        self.ns = {"__name__": "afd_ssl_fix"}
        exec(compile(PROGRAM, "afd_ssl_fix.sh", "exec"), self.ns)
        self.real = {name: str(self.work / (name + "-original")) for name in self.ns["NAMES"]}
        self.environment = dict(os.environ, LD_LIBRARY_PATH="/cann-libs", LD_PRELOAD="/old/preload.so")
        for name in ("OPENSSL35_PATH", "AFD_SSL_REAL_GIT", "AFD_SSL_REAL_CURL", "AFD_SSL_REAL_CMAKE"):
            self.environment.pop(name, None)

    def fake_probe(self, name, executable, env, network=False):
        if Path(executable).parent.parent.parent == self.state:
            # Simulate the activation probe; generated wrappers are also executed by Bash below.
            return True, "wrapper verified"
        if name == "python3":
            good = env.get("LD_LIBRARY_PATH", "").startswith(str(self.library))
            return good, "OpenSSL new" if good else "OPENSSL_3.3.0 not found"
        if name == "git":
            good = not env.get("LD_LIBRARY_PATH")
            return good, "usage: git remote-curl" if good else "undefined symbol: EVP_md2"
        return True, name + " OK"

    def report(self, detail, name="Python ssl"):
        path = self.work / "preflight.json"
        path.write_text(json.dumps({"checks": [{"name": name, "status": "fail", "detail": detail}]}), encoding="utf-8")
        return path

    def patch_plan(self, probe=None):
        stack = contextlib.ExitStack()
        stack.enter_context(mock.patch.dict(os.environ, self.environment, clear=True))
        stack.enter_context(mock.patch.dict(self.ns, originals=lambda state: self.real,
                                            candidates=lambda state, explicit: [self.library],
                                            probe=probe or self.fake_probe))
        stack.enter_context(contextlib.redirect_stdout(io.StringIO()))
        return stack

    def test_python_uses_compatible_libraries_and_git_uses_clean_environment(self):
        with self.patch_plan():
            code = self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"))
        self.assertEqual(code, 0)
        manifest = json.loads((self.state / "managed.json").read_text())
        self.assertEqual(manifest["selected"]["python3"]["library_dir"], str(self.library))
        self.assertTrue(manifest["selected"]["git"]["clean"])
        environment = (self.state / "env.sh").read_text()
        self.assertIn("export PATH=", environment)
        self.assertNotIn("export LD_LIBRARY_PATH", environment)
        wrappers = list((self.state / "bin").glob("*/python3"))
        self.assertEqual(len(wrappers), 1)
        python_wrapper = wrappers[0].read_text()
        self.assertIn("/cann-libs", python_wrapper)
        self.assertIn("unset LD_PRELOAD", python_wrapper)
        git_wrapper = wrappers[0].with_name("git").read_text()
        self.assertIn("unset LD_LIBRARY_PATH", git_wrapper)

    def test_network_failure_does_not_trigger_library_repair(self):
        with self.patch_plan():
            with self.assertRaises(self.ns["RepairError"]) as caught:
                self.ns["apply"](self.state, [], self.report("HTTP 403 proxy timeout", "CMake HTTPS"))
        self.assertEqual(caught.exception.code, 3)
        self.assertFalse(self.state.exists())

    def test_missing_compatible_library_fails_without_activation(self):
        with self.patch_plan(), mock.patch.dict(self.ns, candidates=lambda state, explicit: []):
            with self.assertRaises(self.ns["RepairError"]) as caught:
                self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"))
        self.assertEqual(caught.exception.code, 4)
        self.assertFalse((self.state / "env.sh").exists())

    def test_failed_wrapper_validation_does_not_activate_environment(self):
        def probe(name, executable, env, network=False):
            if Path(executable).parent.parent.parent == self.state:
                return False, "wrapper failed"
            return self.fake_probe(name, executable, env, network)
        with self.patch_plan(probe):
            with self.assertRaises(self.ns["RepairError"]) as caught:
                self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"))
        self.assertEqual(caught.exception.code, 5)
        self.assertFalse((self.state / "env.sh").exists())

    def test_unmanaged_env_file_is_never_overwritten(self):
        self.state.mkdir()
        env_file = self.state / "env.sh"
        env_file.write_text("# personal configuration\n")
        with self.patch_plan():
            with self.assertRaises(self.ns["RepairError"]):
                self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"))
        self.assertEqual(env_file.read_text(), "# personal configuration\n")

    def test_revert_preserves_libraries_and_unrelated_files(self):
        with self.patch_plan():
            self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"))
            personal = self.state / "keep-me.txt"
            personal.write_text("personal")
            self.ns["revert"](self.state)
        self.assertFalse((self.state / "env.sh").exists())
        self.assertEqual(personal.read_text(), "personal")
        self.assertTrue((self.library / "libcrypto.so.3").is_file())

    def test_revert_rejects_paths_outside_its_managed_tree(self):
        self.state.mkdir()
        outside = self.work / "outside"
        outside.write_text("keep")
        (self.state / "managed.json").write_text(json.dumps({"schema": 1, "files": [str(outside)]}))
        with self.assertRaises(self.ns["RepairError"]):
            self.ns["revert"](self.state)
        self.assertEqual(outside.read_text(), "keep")

    def test_healthy_environment_does_not_write_repair_state(self):
        with self.patch_plan(lambda *args: (True, "OK")):
            self.assertEqual(self.ns["apply"](self.state, []), 0)
        self.assertFalse(self.state.exists())

    def test_dry_run_does_not_write_repair_state(self):
        with self.patch_plan():
            self.assertEqual(self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"), True), 0)
        self.assertFalse(self.state.exists())

    def test_cmake_network_failure_is_retested_when_selecting_libraries(self):
        flags = []
        def probe(name, executable, env, network=False):
            if name == "cmake":
                flags.append(network)
            return self.fake_probe(name, executable, env, network)
        with self.patch_plan(probe):
            self.ns["apply"](self.state, [], self.report("libcrypto.so.3: OPENSSL_3.3.0 not found", "CMake HTTPS / makeself"))
        self.assertTrue(flags and all(flags))

    def test_host_uses_immutable_image_and_copies_only_required_libraries(self):
        calls = []
        inside_count = 0
        args = SimpleNamespace(container="fixture", state_dir="/home/test/AFD/.ssl-repair",
                               candidate_dir=[], report=None, action="apply", image=None)
        def docker_call(argv, input_text=None, timeout=120):
            calls.append(argv)
            if argv[:2] == ["inspect", "--format"]:
                return "true" if argv[2] == "{{.State.Running}}" else "sha256:immutable"
            if argv[0] == "run":
                mount = argv[argv.index("--volume") + 1]
                directory = mount.rsplit(":/afd-ssl-out", 1)[0]
                for name in ("libcrypto.so.3", "libssl.so.3"):
                    (Path(directory) / name).write_text("donor")
            return ""
        def run(argv, env=None, input_text=None, timeout=20):
            nonlocal inside_count
            inside_count += 1
            return (4, "no compatible library\n") if inside_count == 1 else (0, "repaired\n")
        with mock.patch("shutil.which", return_value="docker"), \
             mock.patch.dict(self.ns, docker_call=docker_call, run=run), \
             contextlib.redirect_stdout(io.StringIO()):
            self.assertEqual(self.ns["host"](args, ROOT / "scripts" / "afd_ssl_fix.sh"), 0)
        self.assertTrue(any("{{.Image}}" in call for call in calls))
        self.assertFalse(any("{{.Config.Image}}" in call for call in calls))
        donor = next(call for call in calls if call[0] == "run")
        self.assertIn("none", donor)
        self.assertIn("sha256:immutable", donor)
        copies = [call for call in calls if call[0] == "cp"]
        self.assertEqual(len(copies), 2)


    @unittest.skipUnless(os.environ.get("BASH_FOR_TEST") or shutil.which("bash"), "Bash is required")
    def test_generated_wrappers_actually_isolate_the_selected_library_environment(self):
        for name in self.ns["NAMES"]:
            script = self.work / (name + "-original")
            script.write_text(
                '#!/usr/bin/env bash\nprintf "LD=%s\\nPRELOAD=%s\\n" "${LD_LIBRARY_PATH-unset}" "${LD_PRELOAD-unset}"\n',
                encoding="utf-8")
            script.chmod(0o755)
            self.real[name] = script.as_posix()
        with self.patch_plan():
            self.ns["apply"](self.state, [], self.report("OPENSSL_3.3.0 not found"))
        generation = next((self.state / "bin").iterdir())
        bash = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")
        for name in ("python3", "git"):
            result = subprocess.run([bash, (generation / name).as_posix()],
                                    text=True, encoding="utf-8", capture_output=True, timeout=20)
            self.assertEqual(result.returncode, 0, result.stderr)
            self.assertIn("PRELOAD=unset", result.stdout)
            if name == "python3":
                self.assertIn(str(self.library) + ":/cann-libs", result.stdout)
            else:
                self.assertIn("LD=unset", result.stdout)


    def test_cmake_pruning_preserves_cann_paths_for_child_compilers(self):
        base = dict(LD_LIBRARY_PATH="/bad-ssl:/usr/local/Ascend/lib64:/other", LD_PRELOAD="/bad.so")
        def is_file(path):
            return str(path).replace("\\", "/").startswith("/bad-ssl/")
        with mock.patch.object(Path, "is_file", is_file):
            result = self.ns["selected_env"](base, {"prune_ssl": True})
        self.assertEqual(result["LD_LIBRARY_PATH"], "/usr/local/Ascend/lib64:/other")
        self.assertNotIn("LD_PRELOAD", result)


if __name__ == "__main__":
    unittest.main()
