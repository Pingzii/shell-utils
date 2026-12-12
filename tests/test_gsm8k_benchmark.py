# 用途：服务发现、AISBench 精度/性能和旧参数兼容回归；无需真实 NPU，使用临时目录/模拟依赖。
# 使用示例（从仓库根目录执行）：
#   python3 -m unittest discover -s tests -p 'test_gsm8k_benchmark.py' -v
# Windows 请把 BASH_FOR_TEST 指向 Git Bash，并设置 PYTHONUTF8=1。
# 会启动本地模拟进程/服务或写临时目录；结果不代表 Ascend 实机验证通过。
"""Service discovery and unified accuracy / synthetic performance regressions."""

import ast
import importlib.util
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import threading
from types import SimpleNamespace
import unittest
from unittest import mock
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

ROOT = Path(__file__).resolve().parents[1]
BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")
SPEC = importlib.util.spec_from_file_location(
    "discover_vllm_model", ROOT / "scripts/discover_vllm_model.py"
)
DISCOVERY = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(DISCOVERY)
SCRIPT = (ROOT / "scripts/aisbench_run.sh").read_text(encoding="utf-8")
EDITOR = (
    SCRIPT.split("# 只更新测试关键字段", 1)[1]
    .split("<<'PY'\n", 1)[1]
    .split("\nPY\n", 1)[0]
)
TEMPLATE = """from ais_bench.benchmark.models import VLLMCustomAPIChat
from ais_bench.benchmark.utils.postprocess.model_postprocessors import extract_non_reasoning_content

# 模型配置，保留当前安装版本的类型、导入和后处理器。
models = [
    dict(
        attr="service",
        type=VLLMCustomAPIChat,
        abbr="vllm-api-general-chat",
        path="/old/model",
        model="old-name",
        stream=False,
        request_rate=0,
        use_timestamp=False,
        retry=2,
        api_key="",
        host_ip="localhost",
        host_port=8000,
        url="http://old-url",
        max_out_len=32,
        batch_size=1,
        trust_remote_code=False,
        generation_kwargs=dict(temperature=0.01, ignore_eos=True),
        pred_postprocessor=dict(type=extract_non_reasoning_content),
    )
]
"""
STREAM_TEMPLATE = TEMPLATE.replace(
    'abbr="vllm-api-general-chat"', 'abbr="vllm-api-stream-chat"'
).replace("stream=False", "stream=True")


def values(text):
    node = next(node.value.elts[0] for node in ast.parse(text).body
                if isinstance(node, ast.Assign) and any(isinstance(t, ast.Name) and t.id == "models" for t in node.targets))
    return {field.arg: field.value for field in node.keywords}


class DiscoveryTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.weights = self.work / "model's 权重"
        self.weights.mkdir()
        self.cards = [{"id": "served-alias", "root": str(self.weights), "max_model_len": 9216}]

    def resolve(self, port=18000, cards=None, records=None, **kwargs):
        with mock.patch.object(DISCOVERY, "collect_processes", return_value=records or []), \
             mock.patch.object(DISCOVERY, "fetch_models", return_value=cards or self.cards):
            return DISCOVERY.resolve(port=port, **kwargs)

    def test_model_id_and_weight_root_are_read_from_service_metadata(self):
        result = self.resolve()
        self.assertEqual(result["model_name"], "served-alias")
        self.assertEqual(result["model_path"], str(self.weights.resolve()))
        self.assertEqual(result["path_source"], "GET /v1/models: root")
        self.assertEqual(result["max_model_len"], 9216)

    def test_absolute_model_id_can_be_used_when_root_is_not_provided(self):
        result = self.resolve(cards=[{"id": str(self.weights)}])
        self.assertEqual(result["model_path"], str(self.weights.resolve()))
        self.assertEqual(result["path_source"], "GET /v1/models: id")

    def test_multiple_models_require_an_explicit_model_selection(self):
        cards = self.cards + [{"id": "another-alias", "root": str(self.weights)}]
        with self.assertRaisesRegex(DISCOVERY.DiscoveryError, "多个模型"):
            self.resolve(cards=cards)
        self.assertEqual(self.resolve(cards=cards, model_name="another-alias")["model_name"], "another-alias")

    def test_multiple_endpoints_are_not_silently_selected(self):
        with self.assertRaisesRegex(DISCOVERY.DiscoveryError, "多个服务"):
            self.resolve(port=None)

    def test_auto_discovery_includes_an_explicit_vllm_process_port(self):
        record = dict(pid=41, port=19555, role="attention", model_path=str(self.weights), aliases=[])
        def fetch(host, port):
            if port != 19555:
                raise DISCOVERY.DiscoveryError("closed")
            return self.cards
        with mock.patch.object(DISCOVERY, "collect_processes", return_value=[record]), \
             mock.patch.object(DISCOVERY, "fetch_models", side_effect=fetch):
            self.assertEqual(DISCOVERY.resolve()["port"], 19555)

    def test_process_fallback_requires_socket_owner_and_matching_alias(self):
        record = dict(pid=41, port=18000, role="attention", model_path=str(self.weights), aliases=["served-alias"])
        cards = [{"id": "served-alias"}]
        with mock.patch.object(DISCOVERY, "listener_owners", return_value={41}):
            result = self.resolve(cards=cards, records=[record])
        self.assertIn("PID 41", result["path_source"])
        with mock.patch.object(DISCOVERY, "listener_owners", return_value={99}):
            with self.assertRaisesRegex(DISCOVERY.DiscoveryError, "--model-path"):
                self.resolve(cards=cards, records=[record])

    def test_process_without_explicit_port_is_usable_only_when_it_owns_the_socket(self):
        record = dict(pid=41, port=None, role=None, model_path=str(self.weights), aliases=[])
        path, source = DISCOVERY.process_path([record], 8000, "served-alias", {41})
        self.assertEqual(path, str(self.weights.resolve()))
        self.assertIn("41", source)

    def test_ambiguous_process_paths_are_rejected(self):
        another = self.work / "another-model"
        another.mkdir()
        records = [dict(pid=pid, port=18000, role=None, model_path=str(path), aliases=[])
                   for pid, path in ((41, self.weights), (42, another))]
        with self.assertRaisesRegex(DISCOVERY.DiscoveryError, "多个权重目录"):
            DISCOVERY.process_path(records, 18000, "served-alias", {41, 42})

    def test_remote_root_must_be_available_locally_or_explicitly_mapped(self):
        cards = [{"id": "served-alias", "root": "/unmounted/remote/weights"}]
        with self.assertRaisesRegex(DISCOVERY.DiscoveryError, "--model-path"):
            self.resolve(cards=cards, host="remote.example")
        result = self.resolve(cards=cards, host="remote.example", model_path=str(self.weights))
        self.assertEqual(result["path_source"], "显式参数")

    def test_ffn_api_port_is_not_used_for_gsm8k(self):
        record = dict(pid=41, port=18010, role="ffn", model_path=str(self.weights), aliases=[])
        with self.assertRaisesRegex(DISCOVERY.DiscoveryError, "FFN"):
            self.resolve(port=18010, records=[record])

    def test_process_parsing_handles_positional_models_equals_flags_and_legacy_api_server(self):
        record = DISCOVERY.parse_process(["python3", "/usr/bin/vllm", "serve", "relative-model",
            "--port=18000", "--served-model-name", "a", "b", "--additional-config",
            '{"afd":{"role":"attention"}}'], 41, str(self.work))
        self.assertEqual(record["model_path"], str(self.work / "relative-model"))
        self.assertEqual(record["aliases"], ["a", "b"])
        self.assertEqual(record["role"], "attention")
        legacy = DISCOVERY.parse_process(["python3", "-m", "vllm.entrypoints.openai.api_server",
                                         "--model", str(self.weights), "--port", "8000"], 42)
        self.assertEqual(legacy["model_path"], str(self.weights))
        foreign_mount = DISCOVERY.parse_process(["vllm", "serve", str(self.weights), "--port", "18000"],
                                                 43, same_mount=False)
        self.assertIsNone(foreign_mount["model_path"])
        self.assertIsNone(DISCOVERY.parse_process(["bash", "-c", "vllm serve private"], 44))

    def test_process_scan_filters_network_namespace_and_does_not_use_foreign_mount_paths(self):
        proc = self.work / "proc"
        proc.mkdir()
        argv = b"\0".join((b"vllm", b"serve", b"/model", b"--port", b"18000")) + b"\0"
        for pid in (41, 42, 43):
            (proc / str(pid)).mkdir()
            (proc / str(pid) / "cmdline").write_bytes(argv)
        def readlink(path):
            text = Path(path).as_posix()
            if text.endswith("/ns/net"):
                return "net:other" if "/42/" in text else "net:self"
            if text.endswith("/ns/mnt"):
                return "mnt:other" if "/43/" in text else "mnt:self"
            return str(self.work)
        with mock.patch.object(DISCOVERY.os, "readlink", side_effect=readlink):
            records = DISCOVERY.collect_processes(proc)
        self.assertEqual({record["pid"] for record in records}, {41, 43})
        self.assertIsNone(next(record for record in records if record["pid"] == 43)["model_path"])

    def test_http_errors_and_invalid_model_lists_are_rejected(self):
        for body, status in (("{}", "401"), ("{}", "500"), ("not-json", "200"), ('{"data":[]}', "200")):
            with self.subTest(status=status, body=body), \
                 mock.patch.object(DISCOVERY.shutil, "which", return_value="curl"), \
                 mock.patch.object(DISCOVERY.subprocess, "run",
                                   return_value=SimpleNamespace(returncode=0, stdout=body + "\n" + status)):
                with self.assertRaises(DISCOVERY.DiscoveryError):
                    DISCOVERY.fetch_models("127.0.0.1", 18000)

    def test_api_key_is_passed_through_stdin_and_not_process_arguments(self):
        body = json.dumps({"data": self.cards}) + "\n200"
        with mock.patch.dict(os.environ, OPENAI_API_KEY="secret-test-key", LD_LIBRARY_PATH="/bad", LD_PRELOAD="/bad.so"), \
             mock.patch.object(DISCOVERY.shutil, "which", return_value="curl"), \
             mock.patch.object(DISCOVERY.subprocess, "run",
                               return_value=SimpleNamespace(returncode=0, stdout=body)) as run:
            DISCOVERY.fetch_models("127.0.0.1", 18000)
        args, kwargs = run.call_args
        self.assertNotIn("secret-test-key", repr(args))
        self.assertIn("secret-test-key", kwargs["input"])
        self.assertNotIn("LD_LIBRARY_PATH", kwargs["env"])
        self.assertNotIn("LD_PRELOAD", kwargs["env"])

    def test_host_and_port_validation_rejects_non_endpoint_input(self):
        for host in ("http://localhost", "localhost/path", "localhost\nother"):
            with self.subTest(host=host):
                with self.assertRaises(DISCOVERY.DiscoveryError):
                    self.resolve(host=host)
        for port in ("0", "65536", "abc"):
            with self.subTest(port=port):
                with self.assertRaises(DISCOVERY.DiscoveryError):
                    self.resolve(port=port)

    def test_renamed_vllm_api_server_is_recognized_without_original_arguments(self):
        record = DISCOVERY.parse_process(["VLLM::APIServer"], 41)
        self.assertEqual(record["pid"], 41)
        self.assertIsNone(record["port"])
        self.assertIsNone(record["model_path"])
        self.assertIsNone(DISCOVERY.parse_process(["VLLM::EngineCore"], 42))

    def test_socket_discovery_uses_api_process_owners_and_matching_addresses(self):
        records = [
            dict(pid=41, port=None, role=None),
            dict(pid=42, port=19555, role="attention"),
            dict(pid=43, port=None, role="ffn"),
        ]
        output = "\n".join((
            'LISTEN 0 128 127.0.0.1:24567 0.0.0.0:* users:(("VLLM::APIServer",pid=41,fd=11))',
            'LISTEN 0 128 0.0.0.0:19555 0.0.0.0:* users:(("vllm",pid=42,fd=12))',
            'LISTEN 0 128 127.0.0.1:19666 0.0.0.0:* users:(("vllm",pid=42,fd=13))',
            'LISTEN 0 128 127.0.0.1:18010 0.0.0.0:* users:(("vllm",pid=43,fd=14))',
            'LISTEN 0 128 0.0.0.0:22 0.0.0.0:* users:(("sshd",pid=99,fd=15))',
            'LISTEN 0 128 141.61.1.1:24568 0.0.0.0:* users:(("VLLM::APIServer",pid=41,fd=16))',
        ))
        with mock.patch.object(DISCOVERY.shutil, "which", return_value="ss"), \
             mock.patch.object(DISCOVERY.subprocess, "run",
                               return_value=SimpleNamespace(returncode=0, stdout=output)):
            self.assertEqual(DISCOVERY.collect_listening_ports("127.0.0.1", records), {24567, 19555})

    def test_custom_listener_port_is_confirmed_by_models_api_without_a_port_argument(self):
        record = dict(pid=41, port=None, role=None, model_path=None, aliases=[], host=None)
        def fetch(host, port):
            if port != 24567:
                raise DISCOVERY.DiscoveryError("closed")
            return self.cards
        with mock.patch.object(DISCOVERY, "collect_processes", return_value=[record]), \
             mock.patch.object(DISCOVERY, "collect_listening_ports", return_value={24567}), \
             mock.patch.object(DISCOVERY, "fetch_models", side_effect=fetch):
            result = DISCOVERY.resolve()
        self.assertEqual(result["port"], 24567)
        self.assertEqual(result["port_source"], "vLLM 实际监听端口")


class ConfigurationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.config = self.work / "vllm_api_general_chat.py"
        self.config.write_text(TEMPLATE, encoding="utf-8")

    def edit(self, key=None):
        env = dict(os.environ, PYTHONUTF8="1")
        env.pop("OPENAI_API_KEY", None)
        if key:
            env["OPENAI_API_KEY"] = key
        return subprocess.run([sys.executable, "-X", "utf8", "-c", EDITOR, str(self.config),
                               str(self.work / "model's 权重"), "served-alias", "127.0.0.1", "18000", "2048", "128", "accuracy"],
                              env=env, text=True, encoding="utf-8", capture_output=True, timeout=20)

    def test_general_chat_configuration_uses_requested_defaults_and_preserves_imports(self):
        result = self.edit()
        self.assertEqual(result.returncode, 0, result.stderr)
        content = self.config.read_text(encoding="utf-8")
        fields = values(content)
        for key, expected in dict(max_out_len=2048, batch_size=128, model="served-alias",
                                  host_ip="127.0.0.1", host_port=18000, stream=False, url="").items():
            self.assertEqual(ast.literal_eval(fields[key]), expected)
        generation = {item.arg: ast.literal_eval(item.value) for item in fields["generation_kwargs"].keywords}
        self.assertFalse(generation["ignore_eos"])
        self.assertEqual(generation["temperature"], 0.01)
        self.assertIn(TEMPLATE.splitlines()[0], content)
        self.assertIn(TEMPLATE.splitlines()[1], content)
        self.assertEqual(fields["type"].id, "VLLMCustomAPIChat")
        self.assertEqual(len(list(self.work.glob("*.bak.*"))), 1)

    def test_second_edit_is_idempotent_and_does_not_create_more_backups(self):
        self.assertEqual(self.edit().returncode, 0)
        before = self.config.read_bytes()
        self.assertEqual(self.edit().returncode, 0)
        self.assertEqual(self.config.read_bytes(), before)
        self.assertEqual(len(list(self.work.glob("*.bak.*"))), 1)

    def test_missing_fields_are_added_without_damaging_unicode_comments(self):
        self.config.write_text("# 模型\nmodels = [dict(type=VLLMCustomAPIChat)]\n", encoding="utf-8")
        result = self.edit()
        self.assertEqual(result.returncode, 0, result.stderr)
        fields = values(self.config.read_text(encoding="utf-8"))
        self.assertEqual(ast.literal_eval(fields["generation_kwargs"]), {"ignore_eos": False})
        self.assertEqual(ast.literal_eval(fields["max_out_len"]), 2048)

    def test_api_key_is_read_from_environment_and_not_persisted_or_logged(self):
        result = self.edit(key="secret-config-test")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertNotIn("secret-config-test", self.config.read_text(encoding="utf-8") + result.stdout + result.stderr)
        field = values(self.config.read_text(encoding="utf-8"))["api_key"]
        with mock.patch.dict(os.environ, OPENAI_API_KEY="available-at-runtime"):
            self.assertEqual(eval(compile(ast.Expression(field), "<key>", "eval")), "available-at-runtime")

    def test_unsupported_multi_model_configuration_is_not_modified(self):
        original = "models = [dict(path='a'), dict(path='b')]\n"
        self.config.write_text(original, encoding="utf-8")
        self.assertNotEqual(self.edit().returncode, 0)
        self.assertEqual(self.config.read_text(encoding="utf-8"), original)
        self.assertFalse(list(self.work.glob("*.bak.*")))


@unittest.skipUnless(BASH and shutil.which("curl"), "Bash and curl are required")
class BenchmarkIntegrationTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.work = Path(self.temp.name)
        self.weights = self.work / "weights"
        self.weights.mkdir()
        self.package = self.work / "editable-project" / "ais_bench"
        self.config_dir = self.package / "benchmark/configs/models/vllm_api"
        self.config_dir.mkdir(parents=True)
        self.config = self.config_dir / "vllm_api_general_chat.py"
        self.config.write_text(TEMPLATE, encoding="utf-8")
        self.stream = self.config_dir / "vllm_api_stream_chat.py"
        self.stream.write_text(STREAM_TEMPLATE, encoding="utf-8")
        self.synthetic = self.package / "datasets/synthetic/synthetic_config.py"
        self.synthetic.parent.mkdir(parents=True)
        self.synthetic.write_text(
            "synthetic_config = {'Type': 'tokenid', 'RequestCount': 10}\n",
            encoding="utf-8",
        )
        self.synthetic_dataset = (
            self.package / "benchmark/configs/datasets/synthetic/synthetic_gen.py"
        )
        self.synthetic_dataset.parent.mkdir(parents=True)
        self.synthetic_dataset.write_text(
            "from ais_bench.datasets.synthetic.synthetic_config import synthetic_config\n",
            encoding="utf-8",
        )
        self.stub = self.work / "stub"
        self.stub.mkdir()
        (self.stub / "pip.py").write_text(
            'import os\nprint(os.environ["GSM_TEST_PIP_SHOW"])\n', encoding="utf-8"
        )
        # Exercise dependency probing without a real AISBench/MMEngine install.
        (self.stub / "mmengine").mkdir()
        (self.stub / "mmengine/__init__.py").write_text("", encoding="utf-8")
        (self.stub / "mmengine/config.py").write_text(
            "import os\nclass Config:\n @staticmethod\n def fromfile(path):\n"
            "  if os.environ.get('AIS_TEST_MISSING_PKG'): raise ModuleNotFoundError(\"No module named 'pkg_resources'\")\n"
            "  return {}\n",
            encoding="utf-8",
        )
        self.bin = self.work / "bin"
        self.bin.mkdir()
        (self.bin / "ais_bench").write_text(
            '#!/usr/bin/env bash\nprintf "BENCH_ARGS=%s\\n" "$*"\n', encoding="utf-8"
        )
        (self.bin / "ais_bench").chmod(0o755)
        weights = str(self.weights)
        self.service_context = {"max_model_len": 32768}
        context = self.service_context

        class Handler(BaseHTTPRequestHandler):
            def do_GET(self):
                data = json.dumps(
                    {"data": [{"id": "service-alias", "root": weights, **context}]}
                ).encode()
                self.send_response(200)
                self.send_header("Content-Type", "application/json")
                self.send_header("Content-Length", str(len(data)))
                self.end_headers()
                self.wfile.write(data)

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop_server)
        self.port = self.server.server_port

    def stop_server(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)

    def run_benchmark(self, args, entry="aisbench_run.sh", auto_port=False):
        env = dict(os.environ, PYTHON=sys.executable.replace("\\", "/"), PYTHONUTF8="1", PYTHONPATH=str(self.stub),
                   GSM_TEST_PIP_SHOW=f"Location: {self.work / 'site-packages'}\nEditable project location: {self.package.parent}\n",
                   AISBENCH_BASHRC=str(self.work / ".bashrc"), AISBENCH_WORK_DIR=str(self.work / "outputs"))
        if auto_port:
            import shlex
            launcher = (
                "import importlib.util,sys\n"
                "spec=importlib.util.spec_from_file_location('port_fixture',sys.argv[1])\n"
                "module=importlib.util.module_from_spec(spec);spec.loader.exec_module(module)\n"
                "module.COMMON_PORTS=()\n"
                "module.collect_processes=lambda:[dict(pid=41,port=None,role=None,model_path=None,aliases=[],host=None)]\n"
                f"module.collect_listening_ports=lambda host,records:{{{self.port}}}\n"
                "sys.exit(module.main(sys.argv[2:]))\n"
            )
            shim = self.bin / "python-service-fixture"
            real_python = shlex.quote(sys.executable.replace("\\", "/"))
            shim.write_text(
                '#!/usr/bin/env bash\nif [[ "${1:-}" == */discover_vllm_model.py ]]; then\n'
                "exec " + real_python + " -c " + shlex.quote(launcher) + ' "$@"\nfi\n'
                "exec " + real_python + ' "$@"\n', encoding="utf-8")
            shim.chmod(0o755)
            env["PYTHON"] = shim.as_posix()
        for key in ("OPENAI_API_KEY", "MAX_OUT_LEN", "HOST_IP", "MODEL_PATH", "MODEL_NAME"):
            env.pop(key, None)
        bin_path = self.bin.as_posix()
        if os.name == "nt":
            bin_path = "/" + bin_path[0].lower() + bin_path[2:]
        import shlex
        command = "export PATH=" + shlex.quote(bin_path) + ':"$PATH"\nbash ' + shlex.quote((ROOT / "scripts" / entry).as_posix())
        command += " " + " ".join(shlex.quote(str(arg)) for arg in args)
        return subprocess.run([BASH, "-c", command], cwd=self.work, env=env, text=True,
                              encoding="utf-8", capture_output=True, timeout=45)

    def test_only_port_is_required_and_prepare_mode_updates_general_chat_only(self):
        result = self.run_benchmark(["accuracy", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        fields = values(self.config.read_text(encoding="utf-8"))
        self.assertEqual(ast.literal_eval(fields["model"]), "service-alias")
        self.assertEqual(ast.literal_eval(fields["path"]), str(self.weights.resolve()))
        self.assertEqual(ast.literal_eval(fields["max_out_len"]), 2048)
        self.assertEqual(ast.literal_eval(fields["batch_size"]), 128)
        self.assertEqual(self.stream.read_text(encoding="utf-8"), STREAM_TEMPLATE)
        self.assertIn("--models vllm_api_general_chat", result.stdout)
        self.assertNotIn("BENCH_ARGS=", result.stdout)
        self.assertEqual(
            len((self.package / "datasets/gsm8k/test.jsonl").read_bytes().splitlines()),
            1319,
        )
        metadata = json.loads(
            (self.work / "outputs/service_info.json").read_text(encoding="utf-8")
        )
        self.assertEqual(metadata["model_name"], "service-alias")
        snapshot = json.loads((self.work / "outputs/benchmark-config.json").read_text(encoding="utf-8"))
        self.assertEqual(snapshot["output_len_requested"], 2048)
        self.assertIsNone(snapshot["input_len_requested"])
        self.assertIsNone(snapshot["request_count"])

    def test_legacy_arguments_and_perf_mode_ignore_eos(self):
        result = self.run_benchmark(["perf", self.weights, "service-alias", self.port])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn("BENCH_ARGS=", result.stdout)
        self.assertIn("--models vllm_api_stream_chat", result.stdout)
        self.assertIn("--mode perf", result.stdout)
        self.assertIn("--datasets synthetic_gen", result.stdout)
        generation = values(self.stream.read_text(encoding="utf-8"))[
            "generation_kwargs"
        ]
        self.assertTrue(
            ast.literal_eval(
                next(
                    item.value
                    for item in generation.keywords
                    if item.arg == "ignore_eos"
                )
            )
        )

    def test_accuracy_accepts_an_explicit_concurrency(self):
        result = self.run_benchmark(["accuracy", self.port, "--concurrency", "7", "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(ast.literal_eval(values(self.config.read_text(encoding="utf-8"))["batch_size"]), 7)

    def test_perf_dependency_failure_precedes_model_config_changes(self):
        with mock.patch.dict(os.environ, AIS_TEST_MISSING_PKG="1"):
            result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("pkg_resources", result.stderr)
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)

    def test_invalid_cli_arguments_stop_before_configuration_changes(self):
        for args in (["accuracy", "--port", "0"], ["accuracy", "--model"], ["accuracy", "--max-out-len", "0"]):
            with self.subTest(args=args):
                result = self.run_benchmark(args)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)

    def synthetic_values(self):
        tree = ast.parse(self.synthetic.read_text(encoding="utf-8"))
        return ast.literal_eval(next(node.value for node in tree.body if isinstance(node, ast.Assign)))

    def test_perf_defaults_write_the_requested_16384_1024_128_scenario(self):
        before = self.synthetic.read_bytes()
        result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            self.synthetic_values(),
            {
                "Type": "string",
                "RequestCount": 128,
                "StringConfig": {
                    "Input": {
                        "Method": "uniform",
                        "Params": {"MinValue": 16384, "MaxValue": 16384},
                    },
                    "Output": {
                        "Method": "uniform",
                        "Params": {"MinValue": 1024, "MaxValue": 1024},
                    },
                },
            },
        )
        fields = values(self.stream.read_text(encoding="utf-8"))
        self.assertEqual(ast.literal_eval(fields["max_out_len"]), 1024)
        self.assertEqual(ast.literal_eval(fields["batch_size"]), 128)
        self.assertIn("--datasets synthetic_gen", result.stdout)
        self.assertNotIn("BENCH_ARGS=", result.stdout)
        self.assertFalse((self.package / "datasets/gsm8k").exists())
        backups = list(self.synthetic.parent.glob("synthetic_config.py.bak.*"))
        self.assertEqual(len(backups), 1)
        self.assertEqual(backups[0].read_bytes(), before)
        self.assertEqual(
            (self.work / "outputs/synthetic_config.py").read_bytes(),
            self.synthetic.read_bytes(),
        )
        # 重跑相同场景不产生额外备份。
        result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(
            len(list(self.synthetic.parent.glob("synthetic_config.py.bak.*"))), 1
        )

    def test_perf_parameters_update_both_dataset_and_model_configuration(self):
        result = self.run_benchmark(
            [
                "perf",
                self.port,
                "--input-len",
                "4096",
                "--output-len",
                "64",
                "--request-count",
                "256",
                "--concurrency",
                "32",
            ]
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        config = self.synthetic_values()
        self.assertEqual(config["RequestCount"], 256)
        self.assertEqual(
            config["StringConfig"]["Input"]["Params"],
            {"MinValue": 4096, "MaxValue": 4096},
        )
        self.assertEqual(
            config["StringConfig"]["Output"]["Params"], {"MinValue": 64, "MaxValue": 64}
        )
        fields = values(self.stream.read_text(encoding="utf-8"))
        self.assertEqual(ast.literal_eval(fields["max_out_len"]), 64)
        self.assertEqual(ast.literal_eval(fields["batch_size"]), 32)
        self.assertIn("BENCH_ARGS=", result.stdout)
        self.assertIn("--datasets synthetic_gen", result.stdout)

    def test_legacy_synthetic_arguments_forward_to_the_unified_implementation(self):
        result = self.run_benchmark(
            [self.weights, "service-alias", self.port, "4096", "64", "32", "256"],
            entry="aisbench_run.sh",
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.synthetic_values()["RequestCount"], 256)
        self.assertEqual(
            ast.literal_eval(
                values(self.stream.read_text(encoding="utf-8"))["batch_size"]
            ),
            32,
        )
        self.assertIn("--datasets synthetic_gen", result.stdout)

    def test_explicit_perf_legacy_positions_allow_named_overrides(self):
        result = self.run_benchmark(
            [
                "perf",
                self.weights,
                "service-alias",
                self.port,
                "4096",
                "64",
                "32",
                "256",
                "--output-len",
                "128",
                "--prepare-only",
            ]
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        config = self.synthetic_values()
        self.assertEqual(config["RequestCount"], 256)
        self.assertEqual(config["StringConfig"]["Input"]["Params"]["MinValue"], 4096)
        self.assertEqual(config["StringConfig"]["Output"]["Params"]["MinValue"], 128)
        self.assertEqual(
            ast.literal_eval(
                values(self.stream.read_text(encoding="utf-8"))["batch_size"]
            ),
            32,
        )

    def test_accuracy_rejects_legacy_synthetic_positions(self):
        before = self.config.read_bytes()
        result = self.run_benchmark(["accuracy", self.weights, "service-alias", self.port,
                                     "4096", "64", "32", "256"])
        self.assertEqual(result.returncode, 2)
        self.assertEqual(self.config.read_bytes(), before)

    def test_named_perf_arguments_are_not_mistaken_for_legacy_positions(self):
        result = self.run_benchmark(["perf", self.port, "--input-len", "4096", "--output-len", "64",
                                     "--request-count", "256"], entry="aisbench_run.sh")
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.synthetic_values()["StringConfig"]["Output"]["Params"]["MinValue"], 64)

    def test_accuracy_keeps_the_synthetic_configuration_unchanged(self):
        before = self.synthetic.read_bytes()
        result = self.run_benchmark(["accuracy", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.synthetic.read_bytes(), before)
        self.assertIn("--datasets gsm8k_gen_0_shot_cot_chat_prompt", result.stdout)

    def test_incompatible_synthetic_loader_stops_before_shared_configuration_changes(self):
        self.synthetic_dataset.write_text("synthetic_datasets = []\n", encoding="utf-8")
        before = self.synthetic.read_bytes()
        result = self.run_benchmark(["perf", self.port])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("未引用", result.stdout + result.stderr)
        self.assertEqual(self.synthetic.read_bytes(), before)
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)

    def test_invalid_or_accuracy_only_performance_arguments_are_rejected(self):
        for args in (["accuracy", "--input-len", "8192"], ["perf", "--output-len", "0"],
                     ["perf", "--request-count", "1048577"], ["perf", "--concurrency", "0"]):
            with self.subTest(args=args):
                result = self.run_benchmark(args)
                self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)

    def test_modes_use_separate_configurations_and_eos_policies(self):
        result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        generation = values(self.stream.read_text(encoding="utf-8"))[
            "generation_kwargs"
        ]
        self.assertTrue(
            ast.literal_eval(
                next(
                    item.value
                    for item in generation.keywords
                    if item.arg == "ignore_eos"
                )
            )
        )
        stream_before = self.stream.read_bytes()
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)
        synthetic_before = self.synthetic.read_bytes()
        result = self.run_benchmark(["accuracy", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        generation = values(self.config.read_text(encoding="utf-8"))[
            "generation_kwargs"
        ]
        self.assertFalse(
            ast.literal_eval(
                next(
                    item.value
                    for item in generation.keywords
                    if item.arg == "ignore_eos"
                )
            )
        )
        self.assertEqual(self.synthetic.read_bytes(), synthetic_before)
        self.assertEqual(self.stream.read_bytes(), stream_before)

    def test_perf_prepares_streaming_and_archives_the_effective_configuration(self):
        result = self.run_benchmark(
            [
                "perf",
                self.port,
                "--input-len",
                "8192",
                "--output-len",
                "1024",
                "--concurrency",
                "32",
                "--request-count",
                "128",
                "--prepare-only",
            ]
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        fields = values(self.stream.read_text(encoding="utf-8"))
        for key, value in dict(
            stream=True, request_rate=0, max_out_len=1024, batch_size=32
        ).items():
            self.assertEqual(ast.literal_eval(fields[key]), value)
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)
        output = self.work / "outputs"
        self.assertEqual(
            (output / self.stream.name).read_bytes(), self.stream.read_bytes()
        )
        metadata = json.loads(
            (output / "benchmark-config.json").read_text(encoding="utf-8")
        )
        self.assertTrue(metadata["streaming_requested"])
        self.assertEqual(metadata["context_limit"], 32768)
        self.assertEqual(metadata["global_concurrency"], 32)
        self.assertIn("--models vllm_api_stream_chat", result.stdout)

    def test_missing_stream_configuration_has_no_general_chat_fallback(self):
        self.stream.unlink()
        before = self.synthetic.read_bytes()
        result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("vllm_api_stream_chat.py", result.stderr)
        self.assertEqual(self.synthetic.read_bytes(), before)
        self.assertEqual(self.config.read_text(encoding="utf-8"), TEMPLATE)

    def test_context_limit_rejects_a_long_workload_before_configuration_changes(self):
        before = self.synthetic.read_bytes()
        result = self.run_benchmark(
            [
                "perf",
                self.port,
                "--input-len",
                "131072",
                "--output-len",
                "1024",
                "--context-limit",
                "200000",
                "--prepare-only",
            ]
        )
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("context limit", result.stderr)
        self.assertEqual(self.synthetic.read_bytes(), before)
        self.assertEqual(self.stream.read_text(encoding="utf-8"), STREAM_TEMPLATE)

    def test_missing_service_context_needs_an_explicit_checked_limit(self):
        self.service_context.clear()
        result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("--context-limit", result.stderr)
        result = self.run_benchmark(
            ["perf", self.port, "--context-limit", "32768", "--prepare-only"]
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_configuration_snapshot_redacts_a_literal_api_key(self):
        secret = "snapshot-only-fixture-secret"
        module_secret = "snapshot-module-fixture-token"
        self.stream.write_text(
            f'API_TOKEN="{module_secret}"\n' + STREAM_TEMPLATE.replace('api_key=""', f'api_key="{secret}"'),
            encoding="utf-8",
        )
        result = self.run_benchmark(["perf", self.port, "--prepare-only"])
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertNotIn(
            secret,
            (self.work / "outputs" / self.stream.name).read_text(encoding="utf-8"),
        )
        self.assertNotIn(secret, result.stdout + result.stderr)
        self.assertNotIn(module_secret, (self.work / "outputs" / self.stream.name).read_text(encoding="utf-8"))

    def test_accuracy_without_port_uses_the_discovered_live_service_port(self):
        result = self.run_benchmark(["accuracy", "--prepare-only"], auto_port=True)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        fields = values(self.config.read_text(encoding="utf-8"))
        self.assertEqual(ast.literal_eval(fields["host_port"]), self.port)
        self.assertIn("端口来源：vLLM 实际监听端口", result.stdout)
        metadata = json.loads((self.work / "outputs/service_info.json").read_text(encoding="utf-8"))
        self.assertEqual(metadata["port"], self.port)
        self.assertEqual(metadata["port_source"], "vLLM 实际监听端口")


if __name__ == "__main__":
    unittest.main()
