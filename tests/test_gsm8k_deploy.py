# 用途：内置 GSM8K 校验、部署和容器接入回归；无需真实 NPU，使用临时目录/模拟依赖。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_gsm8k_deploy.py' -v
# Windows 请把 BASH_FOR_TEST 指向 Git Bash，并设置 PYTHONUTF8=1。
# 会启动本地模拟进程/服务或写临时目录；结果不代表 Ascend 实机验证通过。
"""Bundled GSM8K deployment, metadata lookup and deployment-hook regressions."""
import contextlib
import hashlib
import io
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
from types import SimpleNamespace
import unittest
from unittest import mock
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")
SOURCE = (ROOT / "scripts" / "install_gsm8k.sh").read_text(encoding="utf-8")
PROGRAM = SOURCE.split("<<'PY'\n", 1)[1].rsplit("\nPY\n", 1)[0]


class Gsm8kDeploymentTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.data = self.work / "data"
        self.package = self.work / "editable project" / "ais_bench"
        self.data.mkdir()
        self.package.mkdir(parents=True)
        self.ns = {"__name__": "install_gsm8k"}
        exec(compile(PROGRAM, "install_gsm8k.sh", "exec"), self.ns)
        self.payloads = {}
        manifest = dict(schema=1, archive="gsm8k.zip", files=[])
        with zipfile.ZipFile(self.data / "gsm8k.zip", "w", zipfile.ZIP_DEFLATED) as archive:
            for name in sorted(self.ns["DATA_NAMES"]):
                content = (json.dumps({"question": "1+1?", "answer": "#### 2"}) + "\n").encode()
                self.payloads[name] = content
                entry = "gsm8k/" + name
                archive.writestr(entry, content)
                manifest["files"].append(dict(name=name, entry=entry, bytes=len(content), rows=1,
                                              sha256=hashlib.sha256(content).hexdigest()))
        license_data = b"MIT fixture license\n"
        (self.data / "GSM8K.LICENSE").write_bytes(license_data)
        self.payloads["LICENSE"] = license_data
        archive = (self.data / "gsm8k.zip").read_bytes()
        manifest.update(archive_bytes=len(archive), archive_sha256=hashlib.sha256(archive).hexdigest(),
                        license=dict(file="GSM8K.LICENSE", sha256=hashlib.sha256(license_data).hexdigest()))
        self.manifest = manifest
        self.write_manifest()

    def write_manifest(self):
        (self.data / "gsm8k.manifest.json").write_text(json.dumps(self.manifest), encoding="utf-8")

    def deploy(self):
        with contextlib.redirect_stdout(io.StringIO()):
            return self.ns["deploy"](self.data, self.package)

    def test_real_bundled_archive_and_license_match_the_manifest(self):
        payloads, manifest = self.ns["bundle_payloads"](ROOT / "datasets")
        self.assertEqual({item["name"]: item["rows"] for item in manifest["files"]},
                         {"train.jsonl": 7473, "test.jsonl": 1319,
                          "train_socratic.jsonl": 7473, "test_socratic.jsonl": 1319})
        self.assertEqual(len(payloads), 5)
        self.assertIn(b"Copyright (c) 2021 OpenAI", payloads["LICENSE"])

    def test_fresh_install_and_second_run_are_idempotent(self):
        first = self.deploy()
        target = self.package / "datasets/gsm8k"
        before = {name: (target / name).stat().st_mtime_ns for name in self.payloads}
        self.assertEqual(first["copied"], 5)
        self.assertEqual(self.deploy()["copied"], 0)
        self.assertEqual(before, {name: (target / name).stat().st_mtime_ns for name in self.payloads})
        self.assertFalse((target / ".shell-utils-backups").exists())

    def test_existing_different_data_is_backed_up_and_other_files_are_preserved(self):
        target = self.package / "datasets/gsm8k"
        target.mkdir(parents=True)
        (target / "test.jsonl").write_bytes(b"custom-data\n")
        (target / "notes.txt").write_text("personal")
        result = self.deploy()
        self.assertEqual((Path(result["backup"]) / "test.jsonl").read_bytes(), b"custom-data\n")
        self.assertEqual((target / "test.jsonl").read_bytes(), self.payloads["test.jsonl"])
        self.assertEqual((target / "notes.txt").read_text(), "personal")

    def test_corrupted_archive_stops_before_changing_existing_data(self):
        target = self.package / "datasets/gsm8k"
        target.mkdir(parents=True)
        (target / "test.jsonl").write_bytes(b"keep\n")
        with (self.data / "gsm8k.zip").open("ab") as archive:
            archive.write(b"corrupt")
        with self.assertRaises(RuntimeError):
            self.deploy()
        self.assertEqual((target / "test.jsonl").read_bytes(), b"keep\n")
        self.assertFalse((target / ".shell-utils-backups").exists())

    def test_per_file_checksum_failure_does_not_create_target_dataset(self):
        self.manifest["files"][0]["sha256"] = "0" * 64
        self.write_manifest()
        with self.assertRaises(RuntimeError):
            self.deploy()
        self.assertFalse((self.package / "datasets").exists())

    def test_write_failure_rolls_back_previously_replaced_files(self):
        target = self.package / "datasets/gsm8k"
        target.mkdir(parents=True)
        for name in self.payloads:
            (target / name).write_bytes(b"old-" + name.encode())
        replace = os.replace
        count = 0
        def failing_replace(source, destination):
            nonlocal count
            count += 1
            if count == 2:
                raise OSError("simulated disk failure")
            return replace(source, destination)
        with mock.patch("os.replace", side_effect=failing_replace):
            with self.assertRaises(OSError):
                self.deploy()
        for name in self.payloads:
            self.assertEqual((target / name).read_bytes(), b"old-" + name.encode())

    def test_editable_location_takes_priority_over_site_packages(self):
        text = f"Location: {self.work / 'site-packages'}\nEditable project location: {self.package.parent}\n"
        with mock.patch("subprocess.run", return_value=SimpleNamespace(returncode=0, stdout=text)):
            self.assertEqual(self.ns["locate_package"](), self.package)

    def test_ordinary_install_uses_location(self):
        text = f"Location: {self.work}\n"
        with mock.patch("subprocess.run", return_value=SimpleNamespace(returncode=0, stdout=text)):
            self.assertEqual(self.ns["locate_package"](), self.work / "ais_bench")

    def test_missing_package_is_deferred_unless_required(self):
        with mock.patch.dict(self.ns, locate_package=lambda: None), \
             contextlib.redirect_stdout(io.StringIO()), contextlib.redirect_stderr(io.StringIO()):
            self.assertEqual(self.ns["main"]([], str(self.data)), 0)
            self.assertEqual(self.ns["main"](["--required"], str(self.data)), 1)
        self.assertFalse((self.package / "datasets").exists())

    def test_unlisted_archive_entries_are_never_extracted(self):
        with zipfile.ZipFile(self.data / "gsm8k.zip", "a") as archive:
            archive.writestr("../unexpected-file", "do not extract")
        archive = (self.data / "gsm8k.zip").read_bytes()
        self.manifest.update(archive_bytes=len(archive), archive_sha256=hashlib.sha256(archive).hexdigest())
        self.write_manifest()
        self.deploy()
        self.assertFalse((self.package / "datasets/unexpected-file").exists())
        self.assertFalse((self.work / "unexpected-file").exists())


@unittest.skipUnless(BASH, "Bash is required")
class DeploymentHookTests(unittest.TestCase):
    def test_existing_container_update_deploys_to_editable_package_and_updates_aliases(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            editable = work / "editable project" / "ais_bench"
            ordinary = work / "site-packages" / "ais_bench"
            editable.mkdir(parents=True)
            ordinary.mkdir(parents=True)
            stub = work / "stub"
            stub.mkdir()
            (stub / "pip.py").write_text('import os\nprint(os.environ["GSM_TEST_PIP_SHOW"])\n', encoding="utf-8")
            bashrc = work / ".bashrc"
            env = dict(os.environ, PYTHON=sys.executable.replace("\\", "/"), PYTHONUTF8="1", PYTHONPATH=str(stub),
                       BASHRC_FILE=str(bashrc), GSM_TEST_PIP_SHOW=f"Location: {ordinary.parent}\nEditable project location: {editable.parent}\n",
                       PATH=str(Path(BASH).parent) + os.pathsep + os.environ["PATH"])
            env.pop("AISBENCH_PACKAGE_DIR", None)
            result = subprocess.run([BASH, (ROOT / "scripts" / "update_container_bashrc.sh").as_posix()],
                                    env=env, text=True, encoding="utf-8", capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(len((editable / "datasets/gsm8k/test.jsonl").read_bytes().splitlines()), 1319)
            self.assertTrue((editable / "datasets/gsm8k/LICENSE").is_file())
            self.assertFalse((ordinary / "datasets").exists())
            self.assertIn(str(editable), bashrc.read_text(encoding="utf-8"))

    def test_container_resource_copy_includes_archive_helper_and_metadata(self):
        source = (ROOT / "scripts" / "create_container.sh").read_text(encoding="utf-8")
        start = source.index("# 同步离线 GSM8K 资源到 /home")
        end = source.index("# =============================================================================", start)
        block = source[start:end]
        with tempfile.TemporaryDirectory(prefix="gsm shared home ") as directory:
            env = dict(os.environ, CURRENT_SCRIPT=(ROOT / "scripts" / "create_container.sh").as_posix(), USER_HOME=Path(directory).as_posix())
            result = subprocess.run([BASH, "-c", "set -euo pipefail\n" + block], env=env,
                                    text=True, encoding="utf-8", capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            target = Path(directory)
            self.assertEqual((target / "datasets/gsm8k.zip").read_bytes(), (ROOT / "datasets/gsm8k.zip").read_bytes())
            self.assertTrue((target / "install_gsm8k.sh").is_file())
            self.assertTrue((target / "datasets/gsm8k.manifest.json").is_file())
            # 复制到容器共享目录后的平铺脚本，也必须能自动找到同级 datasets/。
            package = target / "fixture-aisbench"
            package.mkdir()
            install_env = dict(env, PYTHON=sys.executable.replace("\\", "/"), PYTHONUTF8="1")
            install = subprocess.run([BASH, (target / "install_gsm8k.sh").as_posix(),
                                      "--required", "--package-dir", package.as_posix()],
                                     env=install_env, text=True, encoding="utf-8",
                                     capture_output=True, timeout=30)
            self.assertEqual(install.returncode, 0, install.stdout + install.stderr)
            self.assertEqual(len((package / "datasets/gsm8k/test.jsonl").read_bytes().splitlines()), 1319)
            # 已同步目录内重复执行时，-ef 判断避免 cp 同一个文件报错。
            env["CURRENT_SCRIPT"] = (target / "create-container.sh").as_posix()
            result = subprocess.run([BASH, "-c", "set -euo pipefail\n" + block], env=env,
                                    text=True, encoding="utf-8", capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


    def test_installer_runs_from_outside_the_repository(self):
        with tempfile.TemporaryDirectory() as directory:
            work = Path(directory)
            package = work / "ais_bench"
            package.mkdir()
            env = dict(os.environ, PYTHON=sys.executable.replace("\\", "/"), PYTHONUTF8="1")
            result = subprocess.run([BASH, (ROOT / "scripts/install_gsm8k.sh").as_posix(),
                                     "--required", "--package-dir", package.as_posix()],
                                    env=env, cwd=work, text=True, encoding="utf-8",
                                    capture_output=True, timeout=30)
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            self.assertEqual(len((package / "datasets/gsm8k/test.jsonl").read_bytes().splitlines()), 1319)


if __name__ == "__main__":
    unittest.main()
