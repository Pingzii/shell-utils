"""Offline protocol/stream/launch checks with local HTTP and a fake vLLM executable."""

from copy import deepcopy
import csv
import importlib.util
import json
import os
from pathlib import Path
import shlex
import shutil
import subprocess
import sys
import tempfile
import threading
import time
from types import SimpleNamespace
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer
from unittest import mock

ROOT = Path(__file__).resolve().parents[1]
with mock.patch.object(sys, "path", [str(ROOT / "scripts"), *sys.path]):
    spec = importlib.util.spec_from_file_location(
        "perf_matrix", ROOT / "scripts/perf_matrix.py"
    )
    matrix = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(matrix)
    from read_aisbench_perf import discover, read_pair
    from check_stream import probe
    from check_topology import validate

BASH = os.environ.get("BASH_FOR_TEST") or shutil.which("bash")


class ProtocolTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)

    def test_the_requested_matrix_has_270_runs_and_no_six_card_mix(self):
        data = matrix.profile(ROOT / "scenarios/deepseek-v4-flash-perf.example.json")
        points = list(matrix.points(data))
        self.assertEqual(len(points), 270)
        self.assertEqual({p["batch_size"] for p in points}, {32, 64, 128, 256, 512})
        self.assertEqual(
            {p["total_cards"] for p in points if p["kind"] == "mix"}, {4, 8}
        )
        self.assertTrue(all(p["request_count"] == 4 * p["batch_size"] for p in points))

    def test_topology_rules_are_protocol_and_expert_count_specific(self):
        for a, f in ((2, 2), (4, 2), (6, 2), (4, 4)):
            result = validate(
                "afd", 256, a=a, f=f, attn=list(range(a)), ffn=list(range(a, a + f))
            )
            self.assertEqual(result["total_cards"], a + f)
        for a, f, aa, ff in (
            (3, 2, [0, 1, 2], [3, 4]),
            (2, 4, [0, 1], [2, 3, 4, 5]),
            (2, 2, [0, 1], [1, 2]),
        ):
            with self.assertRaises(ValueError):
                validate("afd", 256, a=a, f=f, attn=aa, ffn=ff)
        with self.assertRaises(ValueError):
            validate("mix", 256, local=list(range(6)))
        self.assertEqual(validate("mix", 252, local=list(range(6)))["total_cards"], 6)

    def test_kv_capacity_is_an_estimate_over_independent_replicas(self):
        self.assertEqual(matrix.capacity([100, 100], 30, 20), 4)
        self.assertIsNone(matrix.capacity(None, 30, 20))

    def test_kv_capacity_rejects_scalar_empty_and_noninteger_evidence(self):
        for invalid in (425204, "425204", [], [0], [-1], [True], [1.5], ["425204"]):
            with self.subTest(value=invalid):
                with self.assertRaisesRegex(ValueError, "kv_tokens_per_replica"):
                    matrix.capacity(invalid, 30, 20)

    def test_bad_kv_evidence_is_rejected_before_touching_the_service(self):
        data = matrix.profile(ROOT / "scenarios/deepseek-v4-flash-perf.example.json")
        workload = data["workloads"][0]
        for deployment_id, replica_count in (("afd-4a4f", 4), ("mix-8", 8)):
            deployment = next(
                item for item in data["deployments"] if item["id"] == deployment_id
            )
            for invalid in (425204, [425204] * (replica_count - 1)):
                with self.subTest(deployment=deployment_id, value=invalid):
                    with mock.patch.object(matrix, "process_identity") as current:
                        with self.assertRaisesRegex(
                            ValueError, "kv_tokens_per_replica"
                        ):
                            matrix.verify_identity(
                                {"kv_tokens_per_replica": invalid},
                                data,
                                deployment,
                                workload,
                            )
                        current.assert_not_called()

    def test_missing_or_broken_socket_inspector_reports_the_dependency(self):
        with (
            mock.patch.object(matrix.shutil, "which", return_value=None),
            mock.patch.object(matrix.subprocess, "run") as command,
        ):
            with self.assertRaisesRegex(ValueError, "'ss'.*missing"):
                matrix.check_socket_inspection()
            command.assert_not_called()
        with (
            mock.patch.object(matrix.shutil, "which", return_value="/usr/bin/ss"),
            mock.patch.object(matrix.subprocess, "run") as command,
        ):
            command.return_value = SimpleNamespace(returncode=127)
            with self.assertRaisesRegex(ValueError, "'ss' exited 127"):
                matrix.check_socket_inspection()
            command.side_effect = FileNotFoundError("fixture loader unavailable")
            with self.assertRaisesRegex(ValueError, "'ss' could not execute"):
                matrix.check_socket_inspection()
            command.side_effect = None
            command.return_value = SimpleNamespace(returncode=0)
            matrix.check_socket_inspection()

    def test_configuration_restoration_preserves_external_changes(self):
        package = self.root / "ais_bench"
        model = package / "benchmark/configs/models/vllm_api/vllm_api_stream_chat.py"
        synth = package / "datasets/synthetic/synthetic_config.py"
        for path in (model, synth):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("original\n", encoding="utf-8")
        with matrix.config_session(package, self.root) as checkpoint:
            model.write_text("our edit\n", encoding="utf-8")
            synth.write_text("our synthetic\n", encoding="utf-8")
            checkpoint()
        self.assertEqual(model.read_text(encoding="utf-8"), "original\n")
        self.assertEqual(synth.read_text(encoding="utf-8"), "original\n")
        # A different backup identity models a subsequent invocation.
        with self.assertRaisesRegex(ValueError, "outside"):
            with matrix.config_session(package, self.root / "second"):
                model.write_text("someone else's edit\n", encoding="utf-8")
        self.assertEqual(model.read_text(encoding="utf-8"), "someone else's edit\n")
        self.assertFalse((package / ".shell-utils-perf.lock").exists())

    def test_profile_context_drift_and_invalid_native_ep_are_rejected(self):
        original = json.loads(
            (ROOT / "scenarios/deepseek-v4-flash-perf.example.json").read_text(
                encoding="utf-8"
            )
        )
        for change in ("context", "native_ep", "caching"):
            data = deepcopy(original)
            if change == "context":
                data["workloads"][-1]["max_model_len"] = 32768
            elif change == "native_ep":
                data["deployments"].append(
                    {"id": "mix-6", "kind": "mix", "devices": list(range(6))}
                )
            else:
                data["prefix_caching"] = True
            path = self.root / "profile.json"
            path.write_text(json.dumps(data), encoding="utf-8")
            with self.subTest(change=change), self.assertRaises(ValueError):
                matrix.profile(path)

    def test_summary_compares_only_equal_card_count_and_keeps_missing_points(self):
        raw = json.loads(
            (ROOT / "scenarios/deepseek-v4-flash-perf.example.json").read_text(
                encoding="utf-8"
            )
        )
        raw.update(batch_sizes=[32], repetitions=1)
        raw["workloads"] = raw["workloads"][:1]
        path = self.root / "profile.json"
        path.write_text(json.dumps(raw), encoding="utf-8")
        data = matrix.profile(path)
        path.write_text(json.dumps(data), encoding="utf-8")
        for point in matrix.points(data):
            if point["deployment"] not in ("afd-2a2f", "mix-4", "afd-4a2f"):
                continue
            directory = self.root / point["deployment"]
            directory.mkdir()
            metrics = dict(
                output_token_throughput=100 if point["kind"] == "mix" else 120,
                tpot_mean_ms=10 if point["kind"] == "mix" else 8,
                ttft_p50_ms=95,
                ttft_p90_ms=115,
                e2el_mean_ms=20560,
                e2el_p50_ms=20500,
                e2el_p90_ms=20600,
                request_count=128,
                success_requests=128,
                input_tokens_min=8372,
                input_tokens_max=8372,
                output_tokens_min=1024,
                output_tokens_max=1024,
            )
            matrix.save(
                directory / "case.json",
                dict(
                    point,
                    status="passed",
                    metrics=metrics,
                    profile_sha256=matrix.digest(data),
                ),
            )
        output = self.root / "report"
        matrix.summarize(self.root, output)
        comparison = json.loads(
            (output / "comparison.json").read_text(encoding="utf-8")
        )
        paired = next(row for row in comparison if row["deployment"] == "afd-2a2f")
        self.assertEqual(paired["baseline"], "mix-4")
        self.assertAlmostEqual(paired["output_throughput_gain_percent"], 20)
        self.assertAlmostEqual(paired["tpot_reduction_percent"], 20)
        missing = next(row for row in comparison if row["deployment"] == "afd-4a2f")
        self.assertEqual(missing["status"], "no_equal_card_baseline")
        self.assertIn("not_run", (output / "summary.csv").read_text(encoding="utf-8"))
        with (output / "summary.csv").open(encoding="utf-8", newline="") as handle:
            rows = list(csv.DictReader(handle))
        observed = next(row for row in rows if row["deployment"] == "mix-4")
        self.assertEqual(observed["ttft_p50_ms"], "95")
        self.assertEqual(observed["ttft_p90_ms"], "115")
        self.assertEqual(observed["e2el_p50_ms"], "20500")
        self.assertEqual(observed["e2el_p90_ms"], "20600")
        self.assertEqual(observed["request_count"], "128")
        self.assertEqual(observed["input_tokens_min"], "8372")
        self.assertEqual(observed["output_tokens_max"], "1024")
        self.assertEqual(observed["tpot_p90_ms"], "")


class NativeResultTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.csv = self.root / "synthetic.csv"
        self.common = self.csv.with_suffix(".json")
        with self.csv.open("w", encoding="utf-8", newline="") as handle:
            writer = csv.writer(handle)
            writer.writerow(
                [
                    "Performance Parameters",
                    "Stage",
                    "Average",
                    "Median",
                    "P90",
                    "Min",
                    "Max",
                    "N",
                ]
            )
            for metric, value in (
                ("TPOT", 0.02),
                ("TTFT", 0.1),
                ("E2EL", 20.56),
                ("InputTokens", 8372),
                ("OutputTokens", 1024),
            ):
                writer.writerow(
                    [metric, "total", value, value, value, value, value, 128]
                )
        common = {
            name: {"total": value}
            for name, value in (
                ("Total Requests", 128),
                ("Success Requests", 128),
                ("Failed Requests", 0),
                ("Total Token Throughput", 40000),
                ("Output Token Throughput", 4000),
            )
        }
        self.common.write_text(json.dumps(common), encoding="utf-8")

    def test_sweep_records_fixed_length_results_and_retains_failed_retries(self):
        raw = json.loads(
            (ROOT / "scenarios/deepseek-v4-flash-perf.example.json").read_text(
                encoding="utf-8"
            )
        )
        raw.update(
            batch_sizes=[32],
            repetitions=2,
            model_path=str(self.root / "model"),
            container="test-container",
            source_revisions={"fixture": "offline-only"},
        )
        Path(raw["model_path"]).mkdir()
        (Path(raw["model_path"]) / "config.json").write_text(
            '{"n_routed_experts":256}', encoding="utf-8"
        )
        profile_path = self.root / "profile.json"
        profile_path.write_text(json.dumps(raw), encoding="utf-8")
        data = matrix.profile(profile_path)
        package = self.root / "package"
        model_config = (
            package / "benchmark/configs/models/vllm_api/vllm_api_stream_chat.py"
        )
        synthetic = package / "datasets/synthetic/synthetic_config.py"
        for path in (model_config, synthetic):
            path.parent.mkdir(parents=True, exist_ok=True)
            path.write_text("original", encoding="utf-8")
        log = self.root / "api.log"
        log.touch()
        evidence = self.root / "service.json"
        matrix.save(evidence, {"api_log": str(log)})
        args = SimpleNamespace(
            deployment="afd-2a2f",
            workload="8k_1k",
            repeat=2,
            timeout=30,
            service_evidence=evidence,
            root=self.root / "sweep",
            bash=BASH,
            resume=False,
        )
        calls = []

        def fake_client(command, environment, handle, timeout):
            calls.append(command)
            target = Path(environment["AISBENCH_WORK_DIR"])
            target.mkdir()
            shutil.copy2(self.csv, target / self.csv.name)
            shutil.copy2(self.common, target / self.common.name)
            model_config.write_text("stream config", encoding="utf-8")
            synthetic.write_text("synthetic config", encoding="utf-8")
            shutil.copy2(synthetic, target / "synthetic_config.py")
            matrix.save(
                target / "benchmark-config.json",
                dict(
                    source_sha256=matrix.hashlib.sha256(
                        model_config.read_bytes()
                    ).hexdigest(),
                    streaming_requested=True,
                ),
            )
            with log.open("a", encoding="utf-8") as access:
                access.write("POST /v1/chat/completions HTTP/1.1 200 OK\n" * 128)
            return 0

        with (
            mock.patch.object(matrix, "check_socket_inspection") as socket_check,
            mock.patch.object(matrix, "verify_identity"),
            mock.patch.object(
                matrix, "probe", return_value={"streaming_observed": True}
            ),
            mock.patch.object(
                matrix.importlib.util,
                "find_spec",
                return_value=SimpleNamespace(origin=str(package / "__init__.py")),
            ),
            mock.patch.object(matrix, "run_client", side_effect=fake_client),
        ):
            matrix.run(args, data)
            socket_check.assert_called_once()
            case = next(args.root.rglob("case.json"))
            record = json.loads(case.read_text(encoding="utf-8"))
            self.assertEqual(
                (record["status"], record["repeat"], record["metrics"]["tpot_mean_ms"]),
                ("passed", 2, 20),
            )
            self.assertEqual(record["server_post_count"], 128)
            self.assertFalse((args.root / "afd-2a2f/8k_1k/b32/r1").exists())
            self.assertEqual(model_config.read_text(encoding="utf-8"), "original")
            args.resume = True
            matrix.run(args, data)
            self.assertEqual(len(calls), 1)
            # A different repetition must retain failure rather than borrow the old result.
            args.repeat = 1
            self.csv.write_text(
                self.csv.read_text(encoding="utf-8").replace("1024", "1000"),
                encoding="utf-8",
            )
            with self.assertRaisesRegex(ValueError, "point failed"):
                matrix.run(args, data)
            failed = args.root / "afd-2a2f/8k_1k/b32/r1/attempt-0001/case.json"
            self.assertEqual(
                json.loads(failed.read_text(encoding="utf-8"))["status"], "failed"
            )
            matrix.run_client.side_effect = lambda *unused: 9
            with self.assertRaisesRegex(ValueError, "point failed"):
                matrix.run(args, data)
            retry = failed.parent.parent / "attempt-0002/case.json"
            self.assertIn(
                "exited 9", json.loads(retry.read_text(encoding="utf-8"))["error"]
            )
            self.assertTrue(failed.exists())
            matrix.run_client.side_effect = lambda *unused: 0
            with self.assertRaisesRegex(ValueError, "point failed"):
                matrix.run(args, data)
            missing = failed.parent.parent / "attempt-0003/case.json"
            self.assertIn(
                "configuration snapshot",
                json.loads(missing.read_text(encoding="utf-8"))["error"],
            )

    def test_service_fingerprints_do_not_accept_the_wrong_context_or_device_set(self):
        data = matrix.profile(ROOT / "scenarios/deepseek-v4-flash-perf.example.json")
        data["model_path"] = str(self.root / "model")
        deployment = next(item for item in data["deployments"] if item["id"] == "mix-4")
        workload = data["workloads"][0]
        argv = [
            "vllm",
            "serve",
            data["model_path"],
            "--no-enable-prefix-caching",
            "--enable-expert-parallel",
        ]
        for name, value in (
            ("--max-model-len", workload["max_model_len"]),
            ("--max-num-seqs", data["max_num_seqs_per_dp"]),
            ("--max-num-batched-tokens", data["max_num_batched_tokens"]),
            ("--block-size", data["block_size"]),
            ("--kv-cache-dtype", data["kv_cache_dtype"]),
            ("--tensor-parallel-size", 1),
            ("--data-parallel-size", 4),
            ("--served-model-name", data["served_model_name"]),
            ("--port", data["api_port"]),
            (
                "--compilation-config",
                json.dumps(
                    dict(
                        cudagraph_mode="FULL_DECODE_ONLY",
                        cudagraph_capture_sizes=data["cudagraph_capture_sizes"],
                    )
                ),
            ),
        ):
            argv.extend((name, str(value)))
        identity = dict(pid=123, start_ticks="1", cmdline_sha256="fixture")
        evidence = dict(
            deployment=deployment["id"],
            workload=workload["id"],
            host=data["api_host"],
            port=data["api_port"],
            model=data["served_model_name"],
            accuracy_accepted=True,
            warmup_complete=True,
            aisbench_units_verified=True,
            numeric_csv_latency_unit="s",
            processes=[dict(identity, role="mix")],
        )
        environment = {
            "ASCEND_RT_VISIBLE_DEVICES": "0,1,2,3",
            "VLLM_PLUGINS": "ascend,ascend_model,ascend_kv_connector,ascend_service_profiling",
        }
        with (
            mock.patch.object(matrix, "process_identity") as current,
            mock.patch.object(matrix, "process_environment", return_value=environment),
            mock.patch.object(matrix, "listener_owners", return_value=[123]),
        ):
            current.return_value = identity, "\0".join(argv).encode()
            matrix.verify_identity(evidence, data, deployment, workload)
            evidence["kv_tokens_per_replica"] = [425204] * 4
            matrix.verify_identity(evidence, data, deployment, workload)
            environment["VLLM_PLUGINS"] = "ascend_model,ascend"
            matrix.verify_identity(evidence, data, deployment, workload)
            for plugins in (
                "ascend",
                "ascend, ascend_model",
                "ascend,ascend_model,afd",
                "ascend,ascend_model,other",
            ):
                environment["VLLM_PLUGINS"] = plugins
                with self.subTest(plugins=plugins):
                    with self.assertRaisesRegex(ValueError, "native plugins"):
                        matrix.verify_identity(evidence, data, deployment, workload)
            environment["VLLM_PLUGINS"] = "ascend,ascend_model"
            argv[argv.index("--max-model-len") + 1] = "9216"
            current.return_value = identity, "\0".join(argv).encode()
            with self.assertRaisesRegex(ValueError, "options differ"):
                matrix.verify_identity(evidence, data, deployment, workload)
            environment["ASCEND_RT_VISIBLE_DEVICES"] = "4,5,6,7"
            with self.assertRaisesRegex(ValueError, "devices differ"):
                matrix.verify_identity(evidence, data, deployment, workload)

    def test_numeric_seconds_and_explicit_ms_are_normalized_without_unit_guessing(self):
        metrics = read_pair(self.csv, self.common, "total", "s")
        self.assertEqual(metrics["tpot_mean_ms"], 20)
        self.assertEqual(metrics["request_count"], 128)
        self.csv.write_text(
            self.csv.read_text(encoding="utf-8").replace("0.02", "20 ms"),
            encoding="utf-8",
        )
        self.assertEqual(
            read_pair(self.csv, self.common, "total", "s")["tpot_mean_ms"], 20
        )
        with self.assertRaises(ValueError):
            read_pair(self.csv, self.common, "total", "unknown")

    def test_ambiguous_results_and_missing_latency_fail_closed(self):
        duplicate = self.root / "other.csv"
        shutil.copy2(self.csv, duplicate)
        shutil.copy2(self.common, duplicate.with_suffix(".json"))
        with self.assertRaisesRegex(ValueError, "one native"):
            discover(self.root, "total", "s")
        self.csv.write_text(
            self.csv.read_text(encoding="utf-8").replace("0.02", "0"), encoding="utf-8"
        )
        with self.assertRaisesRegex(ValueError, "TTFT/TPOT"):
            read_pair(self.csv, self.common, "total", "s")


class StreamTests(unittest.TestCase):
    def setUp(self):
        self.mode = {"value": "stream"}
        auth = mock.patch.dict(os.environ, OPENAI_API_KEY="")
        auth.start()
        self.addCleanup(auth.stop)
        mode = self.mode

        class Handler(BaseHTTPRequestHandler):
            def do_POST(self):
                self.rfile.read(int(self.headers["Content-Length"]))
                self.send_response(200)
                self.send_header(
                    "Content-Type",
                    "application/json"
                    if mode["value"] == "json"
                    else "text/event-stream",
                )
                self.end_headers()
                if mode["value"] == "json":
                    self.wfile.write(b'{"choices": []}')
                    return
                for _ in range(2 if mode["value"] == "stream" else 1):
                    self.wfile.write(
                        b'data: {"choices":[{"delta":{"content":"hello"}}]}\n\n'
                    )
                    self.wfile.flush()
                    time.sleep(0.02)
                self.wfile.write(b"data: [DONE]\n\n")

            def log_message(self, *args):
                pass

        self.server = ThreadingHTTPServer(("127.0.0.1", 0), Handler)
        self.thread = threading.Thread(target=self.server.serve_forever, daemon=True)
        self.thread.start()
        self.addCleanup(self.stop)

    def stop(self):
        self.server.shutdown()
        self.server.server_close()
        self.thread.join(timeout=5)

    def test_multiple_sse_chunks_are_observed_without_archiving_response_text(self):
        result = probe("127.0.0.1", self.server.server_port, "fixture-model")
        self.assertTrue(result["streaming_observed"])
        self.assertEqual(result["content_chunks"], 2)
        self.assertNotIn("hello", json.dumps(result))

    def test_json_or_a_single_chunk_is_not_qualified_by_a_positive_duration(self):
        for mode in ("json", "one"):
            self.mode["value"] = mode
            with self.subTest(mode=mode), self.assertRaises(ValueError):
                probe("127.0.0.1", self.server.server_port, "fixture-model")


@unittest.skipUnless(BASH, "Bash required")
class LaunchTests(unittest.TestCase):
    def test_native_and_afd_launchers_disable_prefix_cache_and_keep_role_boundaries(
        self,
    ):
        with tempfile.TemporaryDirectory() as directory:
            root = Path(directory)
            model = root / "model"
            model.mkdir()
            (model / "config.json").write_text(
                '{"n_routed_experts":256}', encoding="utf-8"
            )
            binaries = root / "bin"
            binaries.mkdir()
            python = shlex.quote(sys.executable.replace("\\", "/"))
            files = {
                "python3": f'#!/usr/bin/env bash\nexec {python} "$@"\n',
                "vllm": "#!/usr/bin/env bash\nexec "
                + python
                + " -c "
                + shlex.quote(
                    "import json,os,sys;print(json.dumps(dict(args=sys.argv[1:],plugins=os.environ['VLLM_PLUGINS'])))"
                )
                + ' "$@"\n',
            }
            for name, content in files.items():
                path = binaries / name
                path.write_text(content, encoding="utf-8", newline="\n")
                path.chmod(0o755)
            env = dict(
                os.environ,
                MODEL_PATH=model.as_posix(),
                SERVED_MODEL_NAME="fixture",
                MIX_DEVICES="0,1,2,3,4,5,6,7",
                ATTN_DEVICES="0,1,2,3",
                FFN_DEVICES="4,5,6,7",
                ATTN_RANKS="4",
                FFN_RANKS="4",
                PREFIX_CACHING="0",
                CUDAGRAPH_CAPTURE_SIZES="[32,64,128,256]",
                ENFORCE_EAGER="0",
                DBO="0",
                QUANT_MODE="0",
                GATE_ON_ATTENTION="false",
                MAX_MODEL_LEN="20480",
                MAX_NUM_SEQS="256",
                MAX_NUM_BATCHED_TOKENS="3072",
                BLOCK_SIZE="32",
                KV_CACHE_DTYPE="fp8",
            )
            bin_path = binaries.as_posix()
            if os.name == "nt":
                bin_path = "/" + bin_path[0].lower() + bin_path[2:]
            for script, plugins in (
                (
                    "mix_serve.sh",
                    "ascend,ascend_model,ascend_kv_connector,ascend_service_profiling",
                ),
                ("afd_serve_A.sh", "ascend,afd"),
                ("afd_serve_F.sh", "ascend,afd"),
            ):
                command = (
                    "export PATH="
                    + shlex.quote(bin_path)
                    + ':"$PATH"\nbash '
                    + shlex.quote((ROOT / "scripts" / script).as_posix())
                )
                result = subprocess.run(
                    [BASH, "-c", command],
                    env=env,
                    capture_output=True,
                    text=True,
                    encoding="utf-8",
                    timeout=20,
                )
                self.assertEqual(
                    result.returncode, 0, script + result.stdout + result.stderr
                )
                observed = json.loads(result.stdout.splitlines()[-1])
                self.assertEqual(observed["plugins"], plugins)
                self.assertIn("--no-enable-prefix-caching", observed["args"])
                self.assertEqual(
                    "--additional-config" in observed["args"], script != "mix_serve.sh"
                )
                graph = observed["args"][
                    observed["args"].index("--compilation-config") + 1
                ]
                self.assertEqual(
                    json.loads(graph)["cudagraph_capture_sizes"], [32, 64, 128, 256]
                )
                self.assertEqual(
                    json.loads(graph)["cudagraph_mode"], "FULL_DECODE_ONLY"
                )
                for flag, value in {
                    "--max-model-len": "20480",
                    "--max-num-seqs": "256",
                    "--max-num-batched-tokens": "3072",
                    "--block-size": "32",
                    "--kv-cache-dtype": "fp8",
                    "--tensor-parallel-size": "1",
                    "--data-parallel-size": "8" if script == "mix_serve.sh" else "4",
                }.items():
                    self.assertEqual(
                        observed["args"][observed["args"].index(flag) + 1], value
                    )
                self.assertIn("--enable-expert-parallel", observed["args"])
                self.assertNotIn("--enable-dbo", observed["args"])


if __name__ == "__main__":
    unittest.main()
