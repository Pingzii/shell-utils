# 用途：验证 shell-utils 真实 Git 部署、旧文件副本迁移、凭据保留与 git pull。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_shell_utils_deploy.py' -v
# 只使用临时目录和本地 Git 仓库，不访问 GitHub、不运行 Docker 或真实代理。
# Windows 设置 BASH_FOR_TEST 为 Git Bash，并设置 PYTHONUTF8=1。
"""Local Git deployment and migration regressions."""
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")
GIT = shutil.which("git")
SOURCE = (ROOT / "scripts/create_container.sh").read_text(encoding="utf-8")
INSTALLER = SOURCE[SOURCE.index("_install_shell_utils()\n"):SOURCE.index("\n_install_shell_utils || exit 1")]


@unittest.skipUnless(BASH and GIT, "Bash and Git are required")
class ShellUtilsDeployTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="shell-utils git ")
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.home = self.work / "custom home"
        self.home.mkdir()
        self.target = self.home / "shell-utils"
        self.source = self.work / "source"
        (self.source / "scripts").mkdir(parents=True)
        for name in ("create_container.sh", "proxy.sh", "resolve_proxy_ip.sh"):
            (self.source / "scripts" / name).write_text("#!/usr/bin/env bash\nreturn 0\n", encoding="utf-8")
        for name in ("docs", "datasets", "tests"):
            (self.source / name).mkdir()
            (self.source / name / "marker").write_text(name, encoding="utf-8")
        (self.source / "README.md").write_text("v1\n", encoding="utf-8")
        (self.source / ".gitignore").write_text(
            "**/.proxy_auth\n**/.proxy_auth.*\n**/.proxy_ip\n**/.proxy_ip.*\n", encoding="utf-8")
        self.git("init", "--initial-branch=main", str(self.source))
        self.commit("initial")
        self.origin = self.work / "origin.git"
        self.git("clone", "--bare", str(self.source), str(self.origin))
        self.git("-C", str(self.source), "remote", "add", "origin", str(self.origin))
        self.entry = self.work / "install.sh"
        self.entry.write_text(
            "#!/usr/bin/env bash\nset -euo pipefail\n" + INSTALLER
            + '\n_install_shell_utils || exit 1\nprintf "RESOLVE_DIR=%s\\n" "$RESOLVE_DIR"\n',
            encoding="utf-8", newline="\n",
        )

    def git(self, *args, check=True):
        return subprocess.run([GIT, *args], check=check, capture_output=True, text=True,
                              encoding="utf-8", timeout=20)

    def commit(self, message):
        self.git("-C", str(self.source), "add", ".")
        self.git("-C", str(self.source), "-c", "user.name=Fixture",
                 "-c", "user.email=fixture@example.invalid", "commit", "-m", message)

    def launch(self, source=None, extra=None, prefix=""):
        # Every renamed directory is contained in this test's dedicated temporary home.
        self.assertTrue(self.home.resolve().is_relative_to(self.work.resolve()))
        env = dict(os.environ)
        for key in ("BASH_ENV", "ENV"):
            env.pop(key, None)
        env.update(USER_HOME=self.home.as_posix(),
                   RESOLVE_DIR=(source or self.source / "scripts").as_posix(),
                   AFD_SHELL_UTILS_REPO=self.origin.as_posix(), AFD_ALLOW_NO_PROXY="1")
        env.update(extra or {})
        command = prefix + "exec bash " + shlex.quote(self.entry.as_posix())
        return subprocess.run([BASH, "-c", command], env=env, cwd=self.work,
                              capture_output=True, text=True, encoding="utf-8", timeout=30)

    def assert_repository(self):
        self.assertTrue((self.target / ".git").is_dir())
        self.assertEqual(self.git("-C", str(self.target), "branch", "--show-current").stdout.strip(), "main")
        self.assertEqual(self.git("-C", str(self.target), "config", "--get", "remote.origin.url").stdout.strip(),
                         self.origin.as_posix())
        self.assertEqual(self.git("-C", str(self.target), "status", "--porcelain").stdout, "")

    def test_local_clone_is_complete_and_can_pull_a_new_commit(self):
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assert_repository()
        for path in ("README.md", "docs/marker", "datasets/marker", "tests/marker"):
            self.assertTrue((self.target / path).is_file(), path)
        (self.source / "README.md").write_text("v2\n", encoding="utf-8")
        self.commit("update")
        self.git("-C", str(self.source), "push", "origin", "main")
        self.git("-C", str(self.target), "pull", "--ff-only")
        self.assertEqual((self.target / "README.md").read_text(encoding="utf-8"), "v2\n")

    def test_legacy_copy_is_backed_up_and_current_credentials_win(self):
        (self.target / "scripts").mkdir(parents=True)
        (self.target / "README.md").write_text("local changes\n", encoding="utf-8")
        (self.target / "scripts/proxy.sh").write_text("local proxy changes\n", encoding="utf-8")
        (self.target / ".proxy_auth").write_text("user:old-dummy\n", encoding="utf-8")
        (self.target / "scripts/.proxy_auth").write_text("user:current-dummy\n", encoding="utf-8")
        (self.target / ".proxy_ip").write_text("192.0.2.10:8080\n", encoding="utf-8")
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assert_repository()
        backups = list(self.home.glob("shell-utils.backup.*/shell-utils"))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / "README.md").read_text(encoding="utf-8"), "local changes\n")
        self.assertEqual((backups[0] / "scripts/proxy.sh").read_text(encoding="utf-8"), "local proxy changes\n")
        self.assertEqual((self.target / "scripts/.proxy_auth").read_text(encoding="utf-8"), "user:current-dummy\n")
        self.assertEqual((self.target / "scripts/.proxy_ip").read_text(encoding="utf-8"), "192.0.2.10:8080\n")
        self.assertFalse((self.target / ".proxy_auth").exists())

    def test_root_layout_credentials_and_source_credentials_are_migrated(self):
        self.target.mkdir()
        (self.target / ".proxy_auth").write_text("user:legacy-dummy\n", encoding="utf-8")
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.target / "scripts/.proxy_auth").read_text(encoding="utf-8"), "user:legacy-dummy\n")
        self.assert_repository()

    def test_new_workspace_can_reuse_ignored_source_credentials(self):
        (self.source / "scripts/.proxy_auth").write_text("user:source-dummy\n", encoding="utf-8")
        result = self.launch()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual((self.target / "scripts/.proxy_auth").read_text(encoding="utf-8"), "user:source-dummy\n")
        self.assert_repository()

    def test_existing_git_repository_keeps_local_changes_and_supports_rerun(self):
        first = self.launch()
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        head = self.git("-C", str(self.target), "rev-parse", "HEAD").stdout
        (self.target / "README.md").write_text("keep me\n", encoding="utf-8")
        second = self.launch(source=self.home)
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertEqual((self.target / "README.md").read_text(encoding="utf-8"), "keep me\n")
        self.assertEqual(self.git("-C", str(self.target), "rev-parse", "HEAD").stdout, head)
        self.assertEqual(list(self.home.glob("shell-utils.backup.*")), [])

    def test_file_only_source_bootstraps_proxy_and_clones_the_origin(self):
        mirror = self.work / "file-only"
        shutil.copytree(self.source, mirror, ignore=shutil.ignore_patterns(".git"))
        marker = self.work / "proxy-loaded"
        (mirror / "scripts/proxy.sh").write_text(
            '#!/usr/bin/env bash\nprintf loaded > "$PROXY_TEST_MARKER"\n', encoding="utf-8")
        result = self.launch(source=mirror / "scripts", extra=dict(
            AFD_ALLOW_NO_PROXY="0", PROXY_TEST_MARKER=marker.as_posix()))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(marker.read_text(), "loaded")
        self.assert_repository()

    def test_deployed_launcher_finds_and_migrates_its_adjacent_file_copy(self):
        shutil.copytree(self.source, self.target, ignore=shutil.ignore_patterns(".git"))
        (self.target / "README.md").write_text("old deployment\n", encoding="utf-8")
        result = self.launch(source=self.home)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assert_repository()
        self.assertEqual((self.target / "README.md").read_text(encoding="utf-8"), "v1\n")
        backups = list(self.home.glob("shell-utils.backup.*/shell-utils"))
        self.assertEqual(len(backups), 1)
        self.assertEqual((backups[0] / "README.md").read_text(encoding="utf-8"), "old deployment\n")

    def test_clone_failure_does_not_replace_the_existing_directory(self):
        self.target.mkdir()
        (self.target / "keep").write_text("original", encoding="utf-8")
        result = self.launch(source=self.work / "missing-source", extra=dict(
            AFD_SHELL_UTILS_REPO=(self.work / "missing-origin").as_posix()))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.target / "keep").read_text(), "original")
        self.assertFalse((self.target / ".git").exists())
        self.assertEqual(list(self.home.glob("shell-utils.backup.*")), [])

    def test_invalid_git_metadata_is_not_overwritten(self):
        self.target.mkdir()
        (self.target / ".git").write_text("invalid", encoding="utf-8")
        result = self.launch()
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.target / ".git").read_text(), "invalid")

    def test_failed_final_rename_restores_the_original_directory(self):
        self.target.mkdir()
        (self.target / "keep").write_text("original", encoding="utf-8")
        bin_dir = self.work / "bin"
        bin_dir.mkdir()
        wrapper = bin_dir / "mv"
        wrapper.write_text(
            '#!/usr/bin/env bash\n'
            'for arg in "$@"; do\n'
            '  [[ "$arg" != *"/.shell-utils-clone."* ]] || exit 1\n'
            'done\nexec /usr/bin/mv "$@"\n', encoding="utf-8", newline="\n")
        wrapper.chmod(0o755)
        value = bin_dir.as_posix()
        if os.name == "nt":
            value = "/" + value[0].lower() + value[2:]
        result = self.launch(prefix="export PATH=" + shlex.quote(value) + ':"$PATH"\n')
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual((self.target / "keep").read_text(), "original")
        self.assertFalse((self.target / ".git").exists())


if __name__ == "__main__":
    unittest.main()
