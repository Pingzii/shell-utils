# 用途：代理地址解析与隔离容器初始化回归；无需真实 NPU，使用临时目录/模拟依赖。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_proxy.py' -v
# Windows 请把 BASH_FOR_TEST 指向 Git Bash，并设置 PYTHONUTF8=1。
# 会启动本地模拟进程/服务或写临时目录；结果不代表 Ascend 实机验证通过。
"""Proxy resolution and isolated host/container initialization regressions."""
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile
import threading
import time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")


def shell_path(path):
    value = str(path).replace("\\", "/")
    if os.name == "nt" and len(value) > 1 and value[1] == ":":
        return "/" + value[0].lower() + value[2:]
    return value


@unittest.skipUnless(BASH, "Bash is required")
class ProxyTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="shell proxy ")
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.env = os.environ.copy()
        for key in list(self.env):
            if key.upper().endswith("_PROXY") or key.startswith(("PROXY_", "AFD_PROXY", "AFD_RESOLVE")) or key in (
                "SSH_CLIENT", "SSH_CONNECTION", "BASH_ENV", "ENV", "ip_addr", "AFD_ALLOW_NO_PROXY"
            ):
                self.env.pop(key, None)
        self.env.update(
            HOME=shell_path(self.work), CURL_HOME=shell_path(self.work),
            PROXY_CACHE=shell_path(self.work / ".proxy_ip"),
            AFD_PROXY_VERIFY_URL="http://proxy-test.invalid/",
            PROXY_PASSWORD="dummy-test-password", PYTHONUTF8="1",
        )
        self.status = 407
        self.delay = 0
        self.requests = 0
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                fixture.requests += 1
                time.sleep(fixture.delay)
                self.send_response(fixture.status)
                self.send_header("Content-Length", "0")
                self.end_headers()

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop_server)
        self.port = self.server.server_port
        self.env["AFD_TUNNEL_PORT"] = str(self.port)

    def stop_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=2)

    def run_bash(self, code, extra=None):
        return subprocess.run(
            [BASH, "-c", code], env=dict(self.env, **(extra or {})),
            cwd=self.work, capture_output=True, text=True, encoding="utf-8", timeout=40,
        )

    def resolve(self, *args, **extra):
        import shlex
        code = "bash " + shlex.quote((ROOT / "scripts/resolve_proxy_ip.sh").as_posix())
        code += " " + " ".join(shlex.quote(str(value)) for value in args)
        return self.run_bash(code, extra)

    def test_invalid_explicit_addresses_and_cache_cannot_execute_code(self):
        for value in ("999.1.1.1", "1.2.3.256", "1.2.3.4.5", "1.2.3.4;id"):
            with self.subTest(value=value):
                self.assertEqual(self.resolve(value).returncode, 2)
        marker = self.work / "marker"
        cache = self.work / ".proxy_ip"
        cache.write_text('$(printf${IFS}BAD>"$PROXY_TEST_MARKER"):8080\n', encoding="utf-8")
        self.status = 503
        result = self.resolve(PROXY_TEST_MARKER=shell_path(marker))
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertFalse(marker.exists())
        self.assertIn("缓存内容非法", result.stderr)

    def test_tunnel_endpoint_keeps_its_port_and_is_not_cached(self):
        result = self.resolve("--port-only", PROXY_PORT="8080")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), str(self.port))
        result = self.resolve("--export")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn(f"AFD_PROXY_ENDPOINT=127.0.0.1:{self.port}", result.stdout)
        self.assertNotIn("export PROXY_IP=", result.stdout)
        self.assertFalse((self.work / ".proxy_ip").exists())

    def test_explicit_success_writes_the_shared_cache_atomically(self):
        result = self.resolve("--port", self.port, "127.0.0.1")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual((self.work / ".proxy_ip").read_text().strip(), f"127.0.0.1:{self.port}")
        self.assertEqual(list(self.work.glob(".proxy_ip.*")), [])

    def test_http_wait_cannot_outlive_the_remaining_deadline(self):
        self.delay = 4
        start = time.perf_counter()
        result = self.resolve("--deadline", "1", "--http-timeout", "5")
        elapsed = time.perf_counter() - start
        self.assertNotEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertLess(elapsed, 2.8, result.stderr)

    def test_require_verify_cannot_be_disabled_by_no_verify(self):
        self.status = 503
        result = self.resolve("--no-verify", "--require-verify")
        self.assertNotEqual(result.returncode, 0, result.stdout)
        self.assertGreater(self.requests, 0)

    def prepare_container_fixture(self):
        self.source = self.work / "source"
        shutil.copytree(ROOT / "scripts", self.source / "scripts")
        shutil.copytree(ROOT / "datasets", self.source / "datasets")
        self.shared = self.work / "shared"
        self.package = self.work / "editable-project" / "ais_bench"
        self.package.mkdir(parents=True)
        self.bashrc = self.work / ".bashrc"
        self.bin = self.work / "bin"
        self.bin.mkdir()
        self.log = self.work / "commands.log"
        self.log.write_text("")
        stub = self.work / "python-stub"
        stub.mkdir()
        (stub / "pip.py").write_text(
            'import os\nprint("Editable project location: " + os.environ["PROXY_TEST_PROJECT"])\n',
            encoding="utf-8",
        )
        create = (self.source / "scripts/create_container.sh").read_text(encoding="utf-8")
        create = create.replace('USER_HOME="/home/${AFD_HOME_NAME}"', 'USER_HOME="$PROXY_TEST_HOME"')
        create = create.replace('BASHRC="/root/.bashrc"', 'BASHRC="$PROXY_TEST_BASHRC"')
        create = create.replace("exec bash -i", "echo CONTAINER_INITIALIZED\n    exit 0")
        # Existing repository credentials are never used or logged by fixtures.
        create = re.sub(r"""(https?://)[^/\s"'@]*:[^/\s"'@]*@""", r"\1test:dummy@", create)
        (self.source / "scripts/create_container.sh").write_text(create, encoding="utf-8", newline="\n")
        self.env.update(
            AFD_HOME_NAME="fixture", PROXY_TEST_HOME=self.shared.as_posix(),
            PROXY_TEST_BASHRC=self.bashrc.as_posix(), PROXY_TEST_LOG=shell_path(self.log),
            PROXY_TEST_PROJECT=self.package.parent.as_posix(),
            PYTHON=sys.executable.replace("\\", "/"), PYTHONPATH=str(stub),
        )
        for name in ("git", "pip3"):
            self.write_stub(name, 'printf "%s\\n" "' + name + ' $*" >> "$PROXY_TEST_LOG"\nexit 0\n')
        import shlex
        self.write_stub("python3", "exec " + shlex.quote(sys.executable.replace("\\", "/")) + ' "$@"\n')
        self.write_stub("docker", r'''printf 'docker %s\n' "$*" >> "$PROXY_TEST_LOG"
case "${1:-} ${2:-}" in
    "image inspect") exit 0 ;;
    "container inspect") exit 1 ;;
esac
if [[ "${1:-}" == exec ]]; then
    shift
    while [[ "${1:-}" == --* || "${1:-}" == -it ]]; do
        case "$1" in
            --user) shift 2 ;;
            --env) export "$2"; shift 2 ;;
            -it) shift ;;
            *) exit 99 ;;
        esac
    done
    shift
    exec "$@"
fi
exit 0
''')

    def write_stub(self, name, source):
        target = self.bin / name
        target.write_text("#!/usr/bin/env bash\n" + source, encoding="utf-8", newline="\n")
        target.chmod(0o755)

    def launch(self, script=None, offline=False, network="host", extra=None):
        import shlex
        values = dict(extra or {})
        values["AFD_ALLOW_NO_PROXY"] = "1" if offline else "0"
        script = script or self.source / "scripts/create_container.sh"
        code = "export PATH=" + shlex.quote(shell_path(self.bin)) + ':"$PATH"\n'
        code += "bash " + shlex.quote(script.as_posix()) + " image fixture " + network
        if network == "port":
            code += " 2222:22"
        return self.run_bash(code, values)

    def test_offline_host_and_container_skip_resolution_and_keep_gsm8k_aliases(self):
        self.prepare_container_fixture()
        result = self.launch(offline=True, extra=dict(PROXY_IP="999.1.1.1", http_proxy="http://stale.invalid:8080", PIP_PROXY="http://stale.invalid:8080"))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.requests, 0)
        self.assertIn("CONTAINER_INITIALIZED", result.stdout)
        log = self.log.read_text()
        self.assertIn("--env AFD_ALLOW_NO_PROXY=1", log)
        self.assertIn("git config --global --unset-all http.proxy", log)
        self.assertNotIn("--replace-all http.proxy", log)
        self.assertEqual(len((self.package / "datasets/gsm8k/test.jsonl").read_bytes().splitlines()), 1319)
        self.assertIn(str(self.package), self.bashrc.read_text(encoding="utf-8"))

    def test_rerunning_deployed_copy_does_not_copy_resolver_to_itself(self):
        self.prepare_container_fixture()
        first = self.launch(offline=True)
        self.assertEqual(first.returncode, 0, first.stdout + first.stderr)
        second = self.launch(self.shared / "create-container.sh", offline=True)
        self.assertEqual(second.returncode, 0, second.stdout + second.stderr)
        self.assertNotIn("same file", second.stderr)
        self.assertEqual(list(self.shared.glob("proxy.sh.bak.*")), [])

    def test_normal_initialization_preserves_the_resolved_tunnel_port_in_git(self):
        self.prepare_container_fixture()
        result = self.launch(extra=dict(PROXY_PORT="8080"))
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f"@127.0.0.1:{self.port}", self.log.read_text())
        self.assertNotIn("@127.0.0.1:8080", self.log.read_text())

    def test_v1_proxy_template_is_upgraded_with_a_backup(self):
        self.prepare_container_fixture()
        self.shared.mkdir()
        old = "_pp_fallback=203.0.113.10\n"
        (self.shared / "proxy.sh").write_text(old)
        result = self.launch(offline=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("AFD_PROXY_TEMPLATE_VERSION=3", (self.shared / "proxy.sh").read_text())
        backups = list(self.shared.glob("proxy.sh.bak.*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_text(), old)

    def test_invalid_explicit_address_stops_before_docker_or_git_configuration(self):
        self.prepare_container_fixture()
        result = self.launch(extra=dict(PROXY_IP="999.1.1.1"))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.log.read_text(), "")

    def test_bridge_network_rejects_a_host_loopback_tunnel(self):
        self.prepare_container_fixture()
        result = self.launch(network="port")
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("bridge", result.stderr)
        self.assertEqual(self.log.read_text(), "")

    def test_proxy_refresh_failure_clears_shell_pip_and_endpoint_state(self):
        self.prepare_container_fixture()
        import shlex
        entry = shlex.quote((self.source / "scripts/proxy.sh").as_posix())
        code = "export PATH=" + shlex.quote(shell_path(self.bin)) + ':"$PATH"\n'
        code += f"source {entry} || exit 90\n"
        code += 'export PROXY_IP=999.1.1.1\n'
        code += f"source {entry}; status=$?\n"
        code += 'printf "STATE=%s/%s/%s/%s\\n" "$status" "${http_proxy-unset}" "${PIP_PROXY-unset}" "${AFD_PROXY_ENDPOINT-unset}"\n'
        result = self.run_bash(code)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("STATE=1/unset/unset/unset", result.stdout)


if __name__ == "__main__":
    unittest.main()

