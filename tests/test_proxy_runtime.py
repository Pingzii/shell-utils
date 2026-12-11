"""Proxy runtime authentication and no-enter container setup with local fixtures."""

import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")


@unittest.skipUnless(BASH and shutil.which("git"), "Bash and Git required")
class ProxyRuntimeTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="proxy-runtime-")
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.env = {
            k: v
            for k, v in os.environ.items()
            if not k.startswith(("GIT_CONFIG_", "AFD_PROXY", "PROXY_"))
            and not k.lower().endswith("_proxy")
        }
        self.env.update(
            HOME=self.root.as_posix(),
            GIT_CONFIG_GLOBAL=(self.root / "gitconfig").as_posix(),
            GIT_CONFIG_NOSYSTEM="1",
            PROXY_IP="192.0.2.10",
            PROXY_PORT="8080",
            PROXY_PASSWORD="fixture-pw-only",
            PROXY_INSECURE_SSL="0",
            AFD_PROXY_SAVE_CRED="0",
        )

    def run_shell(self, code):
        return subprocess.run(
            [BASH, "-c", code],
            cwd=self.root,
            env=self.env,
            capture_output=True,
            text=True,
            encoding="utf-8",
            timeout=40,
        )

    def test_no_save_keeps_git_auth_only_in_environment_across_repeated_source(self):
        proxy = shlex.quote((ROOT / "scripts/proxy.sh").as_posix())
        result = self.run_shell(
            "pip3() { return 0; }; export -f pip3\n"
            "export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=test.keep GIT_CONFIG_VALUE_0=yes\n"
            f"source {proxy} || exit $?\nsource {proxy} || exit $?\n"
            'printf "COUNT=%s KEEP=%s\\n" "$GIT_CONFIG_COUNT" "$(git config --get test.keep)"\n'
            "git config --get http.proxy > proxy-runtime.txt\n"
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("COUNT=3 KEEP=yes", result.stdout)
        self.assertIn("fixture-pw-only", (self.root / "proxy-runtime.txt").read_text())
        self.assertNotIn("fixture-pw-only", (self.root / "gitconfig").read_text())
        self.assertNotIn("fixture-pw-only", result.stdout + result.stderr)

    def test_no_enter_initializes_a_container_without_an_interactive_shell(self):
        source = self.root / "source"
        shutil.copytree(ROOT / "scripts", source / "scripts")
        shutil.copytree(ROOT / "datasets", source / "datasets")
        (source / "README.md").write_text("fixture\n", encoding="utf-8")
        (source / "scripts/proxy.sh").write_text("return 1\n", encoding="utf-8")
        create = (source / "scripts/create_container.sh").read_text(encoding="utf-8")
        create = create.replace(
            'USER_HOME="/home/${AFD_HOME_NAME}"', 'USER_HOME="$CASE_HOME"'
        )
        create = create.replace('BASHRC="/root/.bashrc"', 'BASHRC="$CASE_BASHRC"')
        (source / "scripts/create_container.sh").write_text(
            create, encoding="utf-8", newline="\n"
        )
        for args in (
            ("init", "-q", "--initial-branch=main"),
            ("add", "."),
            (
                "-c",
                "user.name=Fixture",
                "-c",
                "user.email=fixture@example.invalid",
                "commit",
                "-qm",
                "fixture",
            ),
        ):
            subprocess.run(
                ["git", "-C", str(source), *args], check=True, capture_output=True
            )
        package = self.root / "package/ais_bench"
        package.mkdir(parents=True)
        stub = self.root / "stub"
        stub.mkdir()
        (stub / "pip.py").write_text(
            f"print('Editable project location: ' + {str(package.parent)!r})\n",
            encoding="utf-8",
        )
        binaries = self.root / "bin"
        binaries.mkdir()
        docker = r"""#!/usr/bin/env bash
case "$1 ${2:-}" in
 "container inspect") exit 1 ;;
 "image inspect") exit 0 ;;
esac
if [[ "$1" == exec ]]; then
 shift
 while [[ "$1" == -* ]]; do
  case "$1" in
   --user) shift 2 ;;
   --env) [[ "$2" != *=* ]] || export "$2"; shift 2 ;;
   -i|-t) shift ;;
   *) exit 99 ;;
  esac
 done
 shift
 exec "$@"
fi
exit 0
"""
        for name, content in (
            ("docker", docker),
            ("pip3", "#!/usr/bin/env bash\nexit 0\n"),
            (
                "python3",
                "#!/usr/bin/env bash\nexec "
                + shlex.quote(sys.executable.replace("\\", "/"))
                + ' "$@"\n',
            ),
        ):
            path = binaries / name
            path.write_text(content, encoding="utf-8", newline="\n")
            path.chmod(0o755)
        self.env.update(
            CASE_HOME=(self.root / "shared").as_posix(),
            CASE_BASHRC=(self.root / "bashrc").as_posix(),
            AFD_HOME_NAME="fixture",
            AFD_ALLOW_NO_PROXY="1",
            PYTHONPATH=str(stub),
            AFD_SHELL_UTILS_REPO=source.as_posix(),
        )
        result = self.run_shell(
            "export PATH="
            + shlex.quote(binaries.as_posix())
            + ':"$PATH"\nbash '
            + shlex.quote((source / "scripts/create_container.sh").as_posix())
            + " fixture-image fixture-container host --no-enter"
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("Container initialized", result.stdout)
        self.assertTrue((self.root / "shared/shell-utils/.git").is_dir())
        self.assertTrue((self.root / "bashrc").is_file())

    def test_failed_refresh_restores_runtime_without_persisting_auth(self):
        proxy = shlex.quote((ROOT / "scripts/proxy.sh").as_posix())
        result = self.run_shell(
            "pip3() { return 0; }; export -f pip3\n"
            f"source {proxy} || exit $?\n"
            'git() { if [[ "$*" == "config --global --replace-all http.sslVerify true" ]]; then return 1; fi; command git "$@"; }\n'
            f'source {proxy}; rc=$?\nprintf \'REFRESH=%s COUNT=%s\\n\' "$rc" "$GIT_CONFIG_COUNT"\n'
        )
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn("REFRESH=1 COUNT=2", result.stdout)
        self.assertNotIn("fixture-pw-only", (self.root / "gitconfig").read_text())


if __name__ == "__main__":
    unittest.main()
