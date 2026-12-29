# 用途：验证 wheel 下载中断续传、缓存完整性，以及 AFD 构建前的本地 Triton 安装。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_fetch_wheel.py' -v
# 仅使用本地 HTTP 服务、临时 wheel 和模拟 pip；不下载真实大包、不修改当前 Python 包。
# Windows 设置 BASH_FOR_TEST 为 Git Bash，并设置 PYTHONUTF8=1。
"""Resumable wheel download and Ascend build dependency-gate regressions."""
import hashlib
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
import io
import os
from pathlib import Path
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import threading
import time
import unittest
import zipfile

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")
NAME = "triton_ascend-3.6.0+dev20261215-py3-none-any.whl"
BUILD = (ROOT / "scripts/afd_build_and_compile.sh").read_text(encoding="utf-8")
ENSURE = BUILD[BUILD.index("_ensure_triton_ascend()\n"):BUILD.index("# =============================================================================\n# 14. Build dependencies")]
ASCEND = BUILD.index("# 16. Build vLLM-Ascend")
START = BUILD.index("unset LD_PRELOAD || true", ASCEND)
END = BUILD.index("# -----------------------------------------------------------------------------\n# Verify", START)
ASCEND_INSTALL = BUILD[START:END]


def wheel_bytes(version="3.6.0+dev20261215"):
    buffer = io.BytesIO()
    with zipfile.ZipFile(buffer, "w", compression=zipfile.ZIP_STORED) as wheel:
        wheel.writestr("triton_ascend/payload.bin", b"payload:" + os.urandom(96 * 1024))
        wheel.writestr("triton_ascend-3.6.0+dev20261215.dist-info/METADATA",
                       "Metadata-Version: 2.1\nName: triton-ascend\nVersion: " + version + "\n")
        wheel.writestr("triton_ascend-3.6.0+dev20261215.dist-info/WHEEL",
                       "Wheel-Version: 1.0\nRoot-Is-Purelib: true\nTag: py3-none-any\n")
    return buffer.getvalue()


@unittest.skipUnless(BASH and shutil.which("curl"), "Bash and curl are required")
class WheelDownloadTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix="wheel resume ")
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.out = self.work / "wheel cache" / NAME
        self.out.parent.mkdir()
        self.python_bin = self.work / "python-bin"
        self.python_bin.mkdir()
        launcher = self.python_bin / "python3"
        launcher.write_text("#!/usr/bin/env bash\nexec " + shlex.quote(Path(sys.executable).as_posix()) + ' "$@"\n', encoding="utf-8", newline="\n")
        launcher.chmod(0o755)
        self.payload = wheel_bytes()
        self.requests = []
        self.cut = 16384
        self.truncate_once = False
        self.timeout_once = False
        self.ignore_range = False
        fixture = self

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                value = self.headers.get("Range")
                start = int(value[6:].split("-", 1)[0]) if value else 0
                fixture.requests.append(start)
                if fixture.ignore_range:
                    start = 0
                if start >= len(fixture.payload):
                    self.send_response(416)
                    self.end_headers()
                    return
                self.send_response(206 if start else 200)
                if start:
                    self.send_header("Content-Range", f"bytes {start}-{len(fixture.payload)-1}/{len(fixture.payload)}")
                self.send_header("Content-Length", str(len(fixture.payload) - start))
                self.end_headers()
                body = fixture.payload[start:]
                first = len(fixture.requests) == 1
                if first and (fixture.truncate_once or fixture.timeout_once):
                    self.wfile.write(body[:fixture.cut])
                    self.wfile.flush()
                    if fixture.timeout_once:
                        time.sleep(2)
                    try:
                        self.connection.shutdown(socket.SHUT_RDWR)
                    except OSError:
                        pass
                    return
                try:
                    self.wfile.write(body)
                except (BrokenPipeError, ConnectionResetError):
                    pass

            def log_message(self, *_):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.server.daemon_threads = True
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop_server)
        self.url = f"http://127.0.0.1:{self.server.server_port}/{NAME}"
        self.env = dict(os.environ)
        for name in list(self.env):
            if name.upper().endswith("_PROXY") or name in ("BASH_ENV", "ENV"):
                self.env.pop(name, None)
        self.env.update(PYTHONUTF8="1", PROXY_INSECURE_SSL="0", AFD_WHL_MAX_ATTEMPTS="3",
                        AFD_WHL_RETRY_DELAY="0", AFD_WHL_MAX_TIME="5",
                        NO_PROXY="127.0.0.1,localhost", no_proxy="127.0.0.1,localhost")

    def stop_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=3)

    def fetch(self, extra=None, sha=None, out=None):
        args = [BASH, (ROOT / "scripts/fetch_whl.sh").as_posix(), self.url,
                (out or self.out).as_posix(), str(len(self.payload))]
        if sha is not None:
            args.append(sha)
        value = self.python_bin.as_posix()
        if os.name == "nt":
            value = "/" + value[0].lower() + value[2:]
        command = "export PATH=" + shlex.quote(value) + ':"$PATH"\n'
        command += "bash " + " ".join(shlex.quote(arg) for arg in args[1:])
        return subprocess.run([BASH, "-c", command], env=dict(self.env, **(extra or {})), cwd=self.work,
                              capture_output=True, text=True, encoding="utf-8", timeout=30)

    def assert_complete(self, result):
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.out.read_bytes(), self.payload)
        self.assertFalse(Path(str(self.out) + ".part").exists())

    def test_truncated_transfer_resumes_from_the_received_offset(self):
        self.truncate_once = True
        result = self.fetch()
        self.assert_complete(result)
        self.assertEqual(self.requests, [0, self.cut])

    def test_retry_exhaustion_keeps_a_partial_file_for_the_next_run(self):
        self.truncate_once = True
        result = self.fetch(extra=dict(AFD_WHL_MAX_ATTEMPTS="1"))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.out.exists())
        self.assertEqual(Path(str(self.out) + ".part").stat().st_size, self.cut)
        self.assert_complete(self.fetch())
        self.assertEqual(self.requests, [0, self.cut])

    def test_valid_cached_wheel_does_not_access_the_network(self):
        self.out.write_bytes(self.payload)
        self.assert_complete(self.fetch(sha=hashlib.sha256(self.payload).hexdigest()))
        self.assertEqual(self.requests, [])

    def test_same_size_corrupt_cache_is_quarantined_and_replaced(self):
        bad = bytearray(self.payload)
        bad[100] ^= 0xFF
        self.out.write_bytes(bad)
        self.assert_complete(self.fetch())
        quarantine = list(self.out.parent.glob(NAME + ".bad.*"))
        self.assertEqual(len(quarantine), 1)
        self.assertEqual(quarantine[0].read_bytes(), bad)

    def test_server_ignoring_range_restarts_instead_of_appending(self):
        Path(str(self.out) + ".part").write_bytes(self.payload[:self.cut])
        self.ignore_range = True
        self.assert_complete(self.fetch())
        self.assertEqual(self.requests, [self.cut, 0])

    def test_timeout_preserves_progress_and_next_attempt_resumes(self):
        self.timeout_once = True
        self.assert_complete(self.fetch(extra=dict(AFD_WHL_MAX_TIME="1")))
        self.assertEqual(self.requests, [0, self.cut])

    def test_wrong_sha_or_package_version_never_publishes_a_final_wheel(self):
        result = self.fetch(extra=dict(AFD_WHL_MAX_ATTEMPTS="1"), sha="0" * 64)
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.out.exists())
        self.payload = wheel_bytes(version="9.9")
        Path(str(self.out) + ".part").unlink()
        result = self.fetch(extra=dict(AFD_WHL_MAX_ATTEMPTS="1"))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.out.exists())

    def test_short_filename_is_rejected_before_any_request(self):
        result = self.fetch(out=self.work / "triton_ascend-3.6.0+dev20261215.whl")
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.requests, [])
        self.assertIn("完整合法 wheel 文件名", result.stderr)

    def prepare_build(self):
        self.marker = self.work / "installed"
        self.pip_log = self.work / "pip.log"
        self.stamp = self.work / "build.stamp"
        bin_dir = self.work / "bin"
        bin_dir.mkdir()
        wrapper = bin_dir / "python3"
        wrapper.write_text(r'''#!/usr/bin/env bash
if [[ "$1" == -m && "$2" == pip ]]; then
    printf 'CALL\n' >> "$PIP_TEST_LOG"
    printf '%s\n' "$@" >> "$PIP_TEST_LOG"
    if [[ "$*" == *"--no-index --no-deps"* ]]; then touch "$PIP_TEST_INSTALLED"; fi
    exit 0
fi
if [[ "$1" == - ]]; then
    program="$(cat)"
    if [[ "$program" == *"from importlib.metadata import"* ]]; then
        [[ -f "$PIP_TEST_INSTALLED" ]]
        exit $?
    fi
    printf '%s\n' "$program" | "$REAL_TEST_PYTHON" "$@"
    exit $?
fi
exec "$REAL_TEST_PYTHON" "$@"
''', encoding="utf-8", newline="\n")
        wrapper.chmod(0o755)
        self.entry = self.work / "build-step.sh"
        self.entry.write_text(
            "#!/usr/bin/env bash\nset -euo pipefail\n" + ENSURE
            + "\nneed_build() { return 0; }\nwrite_stamp() { printf done > \"$VLLM_ASCEND_STAMP\"; }\n"
            + ASCEND_INSTALL, encoding="utf-8", newline="\n")
        value = bin_dir.as_posix()
        self.bin_path = "/" + value[0].lower() + value[2:] if os.name == "nt" else value
        self.build_env = dict(self.env, ROOT=self.work.as_posix(), BUILD_SCRIPT_DIR=(ROOT / "scripts").as_posix(),
            AFD_WHEEL_CACHE=self.out.parent.as_posix(), TRITON_ASCEND_WHEEL_URL=self.url,
            TRITON_ASCEND_WHEEL_SIZE=str(len(self.payload)), PIP_TEST_LOG=self.pip_log.as_posix(),
            PIP_TEST_INSTALLED=self.marker.as_posix(), REAL_TEST_PYTHON=Path(sys.executable).as_posix(),
            VLLM_ASCEND_DIR=self.work.as_posix(), VLLM_ASCEND_STAMP=self.stamp.as_posix(),
            VLLM_ASCEND_COMMIT="fixture", SOC_VERSION="ascend950pr_957d")

    def run_build(self, extra=None):
        command = "export PATH=" + shlex.quote(self.bin_path) + ':"$PATH"\n'
        command += "exec bash " + shlex.quote(self.entry.as_posix())
        return subprocess.run([BASH, "-c", command], env=dict(self.build_env, **(extra or {})),
                              capture_output=True, text=True, encoding="utf-8", timeout=30)

    def test_build_installs_verified_local_wheel_before_editable_and_stamp(self):
        self.prepare_build()
        self.truncate_once = True
        result = self.run_build()
        self.assert_complete(result)
        log = self.pip_log.read_text(encoding="utf-8")
        self.assertLess(log.index("--no-index"), log.index("-e"))
        self.assertIn("--no-deps", log)
        self.assertEqual(log.count("CALL"), 2)
        self.assertTrue(self.stamp.exists())
        self.assertEqual(self.requests, [0, self.cut])

    def test_build_failure_never_calls_pip_or_writes_success_stamp(self):
        self.prepare_build()
        self.truncate_once = True
        result = self.run_build(extra=dict(AFD_WHL_MAX_ATTEMPTS="1"))
        self.assertNotEqual(result.returncode, 0)
        self.assertFalse(self.pip_log.exists())
        self.assertFalse(self.stamp.exists())
        self.assertFalse(self.out.exists())

    def test_wrong_version_url_is_rejected_before_download_or_install(self):
        self.prepare_build()
        url = self.url.replace("3.6.0+dev20261215", "9.9")
        result = self.run_build(extra=dict(TRITON_ASCEND_WHEEL_URL=url))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.requests, [])
        self.assertFalse(self.pip_log.exists())
        self.assertFalse(self.stamp.exists())

    def test_missing_dev_wheel_source_stops_before_download_or_install(self):
        self.prepare_build()
        result = self.run_build(extra=dict(TRITON_ASCEND_WHEEL_URL=""))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.requests, [])
        self.assertFalse(self.pip_log.exists())
        self.assertFalse(self.stamp.exists())

    def test_missing_dev_wheel_size_stops_before_download_or_install(self):
        self.prepare_build()
        result = self.run_build(extra=dict(TRITON_ASCEND_WHEEL_SIZE=""))
        self.assertNotEqual(result.returncode, 0)
        self.assertEqual(self.requests, [])
        self.assertFalse(self.pip_log.exists())
        self.assertFalse(self.stamp.exists())

    def test_encoded_dev_version_keeps_the_complete_wheel_filename(self):
        self.prepare_build()
        result = self.run_build(extra=dict(TRITON_ASCEND_WHEEL_URL=self.url.replace("+", "%2B")))
        self.assert_complete(result)
        self.assertTrue(self.stamp.exists())

    def test_installed_exact_version_skips_download_but_keeps_editable_build(self):
        self.prepare_build()
        self.marker.touch()
        result = self.run_build()
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.requests, [])
        log = self.pip_log.read_text(encoding="utf-8")
        self.assertNotIn("--no-index", log)
        self.assertEqual(log.count("CALL"), 1)
        self.assertTrue(self.stamp.exists())


if __name__ == "__main__":
    unittest.main()
