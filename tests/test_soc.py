# 用途：SOC 探测、导出与构建 stamp 回归；无需真实 NPU，使用临时目录/模拟依赖。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_soc.py' -v
# Windows 请把 BASH_FOR_TEST 指向 Git Bash，并设置 PYTHONUTF8=1。
# 会启动本地模拟进程/服务或写临时目录；结果不代表 Ascend 实机验证通过。
"""Hardware-independent checks for SOC detection, export and build stamps.

Run: python3 -m unittest discover -s tests -v
On Windows, set BASH_FOR_TEST to the Git Bash executable.
"""
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")


@unittest.skipUnless(BASH, "Bash is required")
class SocTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.bin = self.work / "bin"
        self.bin.mkdir()
        python = shlex.quote(sys.executable.replace("\\", "/"))
        shim = self.bin / "python3"
        shim.write_text('#!/usr/bin/env bash\nif [[ "${SOC_TEST_PYTHON_FAIL:-0}" == 1 ]]; then exit 7; fi\nexec ' + python + ' -S "$@"\n', encoding="utf-8")
        shim.chmod(0o755)
        (self.work / "torch.py").write_text('''import os
class NPU:
    def device_count(self):
        return int(os.environ.get("SOC_TEST_COUNT", "1"))
    def get_device_name(self, index):
        if os.environ.get("SOC_TEST_DETECT_FAIL") == "1":
            raise RuntimeError("device query failed")
        return os.environ.get("SOC_TEST_NAME", "Ascend950DT_9574")
npu = NPU()
''', encoding="utf-8")
        (self.work / "torch_npu.py").write_text('import os\nif os.environ.get("SOC_TEST_IMPORT_FAIL") == "1":\n    raise ImportError("missing torch_npu")\n', encoding="utf-8")
        shutil.copyfile(ROOT / "scripts" / "detect_soc.sh", self.work / "detect_soc.sh")
        # Execute the exact SOC stage from the build script, followed by a
        # stand-in compiler process that observes only inherited environment.
        source = (ROOT / "scripts" / "afd_build_and_compile.sh").read_text(encoding="utf-8")
        block = source[source.index("SOC_SCRIPT_DIR="):source.index("# 8. Clone vLLM")]
        self.stage = self.work / "soc-stage.sh"
        self.stage.write_text("set -euo pipefail\n" + block + '''
python3 -c 'import os; print("COMPILER_SOC=" + os.environ["SOC_VERSION"])'
touch compiler-ran
''', encoding="utf-8")
        self.env = dict(os.environ, PYTHONPATH=str(self.work), SOC_VERSION="ascend950dt_9582")
        # Git Bash constructs its POSIX PATH; prepend the fixture there so
        # Windows Python execution aliases cannot intercept python3.

    def bash(self, code, **overrides):
        env = dict(self.env, **overrides)
        bin_path = self.bin.as_posix()
        if os.name == "nt":
            bin_path = "/" + bin_path[0].lower() + bin_path[2:]
        prelude = 'export PATH=' + shlex.quote(bin_path) + ':"$PATH"\n'
        return subprocess.run([BASH, "-c", prelude + code], cwd=self.work, env=env, text=True, capture_output=True, timeout=30)

    def test_build_overwrites_image_soc_and_exports_to_compiler(self):
        result = self.bash('bash ./soc-stage.sh')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("COMPILER_SOC=ascend950dt_9574", result.stdout)
        self.assertIn("ascend950dt_9582", result.stderr)
        self.assertTrue((self.work / "compiler-ran").exists())

    def test_detection_runs_even_when_environment_matches(self):
        result = self.bash('bash ./soc-stage.sh', SOC_VERSION="ascend950dt_9574", SOC_TEST_NAME="Ascend950PR_957d")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("COMPILER_SOC=ascend950pr_957d", result.stdout)

    def test_source_updates_current_shell(self):
        result = self.bash('source ./detect_soc.sh; printf "CURRENT_SOC=%s\\n" "$SOC_VERSION"')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("CURRENT_SOC=ascend950dt_9574", result.stdout)

    def test_bad_detection_never_reaches_compiler(self):
        cases = [{"SOC_TEST_COUNT": "0"}, {"SOC_TEST_IMPORT_FAIL": "1"},
                 {"SOC_TEST_DETECT_FAIL": "1"}, {"SOC_TEST_NAME": "unknown device"},
                 {"SOC_TEST_NAME": ""}, {"SOC_TEST_PYTHON_FAIL": "1"}]
        for case in cases:
            with self.subTest(case=case):
                result = self.bash('bash ./soc-stage.sh', **case)
                self.assertNotEqual(result.returncode, 0)
                self.assertNotIn("COMPILER_SOC=", result.stdout)
                self.assertFalse((self.work / "compiler-ran").exists())

    def test_missing_detector_stops_before_compiler(self):
        (self.work / "detect_soc.sh").unlink()
        result = self.bash('bash ./soc-stage.sh')
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("detect_soc.sh must be next to", result.stderr)
        self.assertFalse((self.work / "compiler-ran").exists())

    def test_soc_stamp_invalidates_legacy_or_other_chip_builds(self):
        source = (ROOT / "scripts" / "afd_build_and_compile.sh").read_text(encoding="utf-8")
        functions = "\n".join(re.search(r"^" + name + r"\(\)\n\{.*?^\}", source, re.M | re.S).group(0) for name in ("need_build", "write_stamp"))
        code = functions + '''
set -euo pipefail
git() { if [[ "$*" == *'diff --binary HEAD'* ]]; then printf '%s' "${FIXTURE_DIFF:-}"; else printf '%s\\n' same-head; fi; }
FORCE=0
SOC_VERSION=ascend950dt_9574
need_build repo stamp || exit 10
printf 'same-head\\n' > stamp
need_build repo stamp || exit 11
write_stamp repo stamp
if need_build repo stamp; then exit 12; fi
SOC_VERSION=ascend950dt_9582
need_build repo stamp || exit 13
write_stamp repo stamp
if need_build repo stamp; then exit 14; fi
FIXTURE_DIFF=compatibility-patch
need_build repo stamp || exit 16
write_stamp repo stamp
if need_build repo stamp; then exit 17; fi
FORCE=1
need_build repo stamp || exit 15
'''
        result = self.bash(code)
        self.assertEqual(result.returncode, 0, result.stderr)
        lines = (self.work / "stamp").read_text().splitlines()
        self.assertEqual(lines[:2], ["same-head", "soc=ascend950dt_9582"])
        self.assertRegex(lines[2], r"^diff=[0-9a-f]{64}$")


if __name__ == "__main__":
    unittest.main()
