#!/usr/bin/env python3
"""Plan/sweep an owned local service, or explicitly launch one foreground role; no SSH/container/stop automation."""

import argparse
from contextlib import contextmanager
import csv
from datetime import datetime, timezone
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import signal
import shutil
import socket
import statistics
import subprocess

from check_stream import probe
from check_topology import expert_count, positive, validate
from discover_vllm_model import listener_owners
from read_aisbench_perf import discover

SCRIPT_DIR = Path(__file__).resolve().parent


def digest(value):
    return hashlib.sha256(
        json.dumps(value, sort_keys=True, ensure_ascii=False).encode()
    ).hexdigest()


def save(path, value):
    with path.open("x", encoding="utf-8") as handle:
        json.dump(value, handle, indent=2, ensure_ascii=False)
        handle.write("\n")


def profile(path):
    data = json.loads(path.read_text(encoding="utf-8"))
    if (
        data["tp"] != 1
        or data["uniform_ep"] is not True
        or data["prefix_caching"] is not False
    ):
        raise ValueError(
            "this protocol requires TP1, uniform EP and prefix caching disabled"
        )
    if (
        data["quant_mode"] != 0
        or data["gate_on_attention"] is not False
        or data["dbo"] is not False
    ):
        raise ValueError(
            "keep BF16 transport, gate-on-FFN and DBO off in this topology comparison"
        )
    if data["aisbench_numeric_csv_latency_unit"] not in ("s", "ms"):
        raise ValueError("declare the installed AISBench CSV latency unit")
    if data["execution"] not in ("eager", "graph"):
        raise ValueError("execution must be eager or graph")
    for name in ("api_port", "ffn_port", "connector_port"):
        if positive(data[name], name) > 65535:
            raise ValueError("ports must be in 1..65535")
    if len({data[name] for name in ("api_port", "ffn_port", "connector_port")}) != 3:
        raise ValueError("API, FFN and connector ports must be distinct")
    for name in ("max_num_seqs_per_dp", "max_num_batched_tokens", "block_size"):
        positive(data[name], name)
    if not data["deployments"] or not data["workloads"]:
        raise ValueError("select at least one deployment and workload")
    for collection in (data["deployments"], data["workloads"]):
        ids = [item["id"] for item in collection]
        if len(ids) != len(set(ids)) or any(
            not re.fullmatch(r"[A-Za-z0-9_-]+", name) for name in ids
        ):
            raise ValueError("IDs must be unique safe path components")
    for name in ("repetitions", "request_multiplier", "expert_count"):
        positive(data[name], name)
    if not data["batch_sizes"] or len(set(data["batch_sizes"])) != len(
        data["batch_sizes"]
    ):
        raise ValueError("batch sizes must be nonempty and unique")
    for size in data["batch_sizes"]:
        positive(size, "batch size")
    for workload in data["workloads"]:
        for name in ("input_len", "output_len", "max_model_len"):
            positive(workload[name], name)
        if workload["input_len"] + workload["output_len"] >= workload["max_model_len"]:
            raise ValueError(
                "nominal ISL+OSL needs context headroom; actual tokens remain subject to validation"
            )
    for deployment in data["deployments"]:
        if deployment["kind"] == "afd":
            result = validate(
                "afd",
                data["expert_count"],
                a=len(deployment["attention_devices"]),
                f=len(deployment["ffn_devices"]),
                attn=deployment["attention_devices"],
                ffn=deployment["ffn_devices"],
            )
        elif deployment["kind"] == "mix":
            result = validate("mix", data["expert_count"], local=deployment["devices"])
        else:
            raise ValueError("deployment kind must be afd or mix")
        deployment["total_cards"] = result["total_cards"]
    return data


def points(data):
    for deployment in data["deployments"]:
        for workload in data["workloads"]:
            for size in data["batch_sizes"]:
                for repeat in range(1, data["repetitions"] + 1):
                    yield dict(
                        deployment=deployment["id"],
                        kind=deployment["kind"],
                        total_cards=deployment["total_cards"],
                        workload=workload["id"],
                        input_len=workload["input_len"],
                        output_len=workload["output_len"],
                        max_model_len=workload["max_model_len"],
                        batch_size=size,
                        repeat=repeat,
                        request_count=size * data["request_multiplier"],
                    )


def process_identity(pid):
    root = Path("/proc") / str(positive(pid, "PID"))
    # /proc stat's comm field may contain spaces/parentheses; starttime is field 22.
    stat = (root / "stat").read_text().rsplit(")", 1)[1].split()
    command = (root / "cmdline").read_bytes()
    return {
        "pid": pid,
        "start_ticks": stat[19],
        "cmdline_sha256": hashlib.sha256(command).hexdigest(),
    }, command


def process_environment(pid):
    """Read only runtime identity/profiler flags, never return unrelated environment secrets."""
    allowed = {
        b"ASCEND_RT_VISIBLE_DEVICES",
        b"VLLM_PLUGINS",
        b"AFD_NPU_ATTENTION_PROFILER_ENABLE",
        b"AFD_NPU_FFN_PROFILER_ENABLE",
    }
    return {
        name.decode(): value.decode()
        for entry in (Path("/proc") / str(pid) / "environ").read_bytes().split(b"\0")
        if b"=" in entry
        for name, value in [entry.split(b"=", 1)]
        if name in allowed
    }


def verify_identity(evidence, data, deployment, workload):
    kv_tokens = evidence.get("kv_tokens_per_replica")
    validate_kv_tokens(kv_tokens)
    kv_replicas = len(
        deployment["attention_devices"]
        if deployment["kind"] == "afd"
        else deployment["devices"]
    )
    if kv_tokens is not None and len(kv_tokens) != kv_replicas:
        raise ValueError(
            "kv_tokens_per_replica must contain one capacity per independent KV replica"
        )
    expected = (
        deployment["id"],
        workload["id"],
        data["api_host"],
        data["api_port"],
        data["served_model_name"],
    )
    actual = tuple(
        evidence.get(name)
        for name in ("deployment", "workload", "host", "port", "model")
    )
    if actual != expected or evidence.get("accuracy_accepted") is not True:
        raise ValueError(
            "service evidence must match this case and reference accepted accuracy evidence"
        )
    if (
        evidence.get("warmup_complete") is not True
        or evidence.get("aisbench_units_verified") is not True
    ):
        raise ValueError(
            "record completed warmup and verify the installed AISBench numeric latency units"
        )
    if (
        evidence.get("numeric_csv_latency_unit")
        != data["aisbench_numeric_csv_latency_unit"]
    ):
        raise ValueError("latency-unit evidence differs from the selected profile")
    expected_roles = {"attention", "ffn"} if deployment["kind"] == "afd" else {"mix"}
    processes = evidence["processes"]
    if {item["role"] for item in processes} != expected_roles or len(processes) != len(
        expected_roles
    ):
        raise ValueError("record the current launcher process for every required role")
    api_pid = None
    for item in processes:
        observed, command = process_identity(item["pid"])
        if any(item.get(name) != value for name, value in observed.items()):
            raise ValueError("service PID/starttime/command fingerprint changed")
        environment = process_environment(item["pid"])
        selected_devices = (
            deployment["devices"]
            if deployment["kind"] == "mix"
            else deployment["ffn_devices"]
            if item["role"] == "ffn"
            else deployment["attention_devices"]
        )
        if environment.get("ASCEND_RT_VISIBLE_DEVICES") != ",".join(
            map(str, selected_devices)
        ):
            raise ValueError(
                "observed service devices differ from the selected topology"
            )
        plugins = {
            name for name in environment.get("VLLM_PLUGINS", "").split(",") if name
        }
        native_plugins = {
            "ascend",
            "ascend_model",
            "ascend_model_loader",
            "ascend_kv_connector",
            "ascend_service_profiling",
        }
        if deployment["kind"] == "mix":
            if (
                not {"ascend", "ascend_model"} <= plugins
                or not plugins <= native_plugins
            ):
                raise ValueError(
                    "native plugins must include ascend and ascend_model; "
                    "only Ascend entry points are allowed, without afd"
                )
        elif plugins != {"ascend", "afd"}:
            raise ValueError("observed plugins differ from the selected deployment")
        if any(
            environment.get(name, "0").lower() not in ("0", "false", "")
            for name in (
                "AFD_NPU_ATTENTION_PROFILER_ENABLE",
                "AFD_NPU_FFN_PROFILER_ENABLE",
            )
        ):
            raise ValueError(
                "formal performance requires server-side profiling disabled"
            )
        if b"--no-enable-prefix-caching" not in command.split(b"\0"):
            raise ValueError(
                "the observed role command does not explicitly disable prefix caching"
            )
        if b"--enable-prefix-caching" in command.split(b"\0"):
            raise ValueError("conflicting prefix-caching flags in the observed command")
        argv = [part.decode("utf-8") for part in command.split(b"\0") if part]

        def option(name):
            positions = [index for index, value in enumerate(argv) if value == name]
            if len(positions) != 1 or positions[0] + 1 >= len(argv):
                raise ValueError(f"observed service must declare exactly one {name}")
            return argv[positions[0] + 1]

        expected_dp = (
            len(deployment["devices"])
            if deployment["kind"] == "mix"
            else len(
                deployment["ffn_devices"]
                if item["role"] == "ffn"
                else deployment["attention_devices"]
            )
        )
        expected_options = {
            "--max-model-len": workload["max_model_len"],
            "--max-num-seqs": data["max_num_seqs_per_dp"],
            "--max-num-batched-tokens": data["max_num_batched_tokens"],
            "--block-size": data["block_size"],
            "--kv-cache-dtype": data["kv_cache_dtype"],
            "--tensor-parallel-size": 1,
            "--data-parallel-size": expected_dp,
            "--served-model-name": data["served_model_name"],
            "--port": data["ffn_port"] if item["role"] == "ffn" else data["api_port"],
        }
        if any(option(name) != str(value) for name, value in expected_options.items()):
            raise ValueError(
                "observed service options differ from the selected profile"
            )
        if (
            "serve" not in argv
            or Path(argv[argv.index("serve") + 1]).resolve()
            != Path(data["model_path"]).resolve()
        ):
            raise ValueError(
                "observed service checkpoint differs from the selected profile"
            )
        if (
            "--profiler-config" in argv
            or "--enable-dbo" in argv
            or "--enable-expert-parallel" not in argv
        ):
            raise ValueError("this comparison requires expert parallelism with DBO off")
        if ("--enforce-eager" in argv) != (data["execution"] == "eager"):
            raise ValueError(
                "observed execution mode differs from the selected profile"
            )
        if data["execution"] == "graph":
            graph = json.loads(option("--compilation-config"))
            if (
                graph.get("cudagraph_mode") != "FULL_DECODE_ONLY"
                or graph.get("cudagraph_capture_sizes")
                != data["cudagraph_capture_sizes"]
            ):
                raise ValueError(
                    "observed graph configuration differs from the selected profile"
                )
        if deployment["kind"] == "afd":
            afd = json.loads(option("--additional-config"))["afd"]
            expected_afd = dict(
                role=item["role"],
                connector="CAMP2pAFDConnector",
                num_attention_ranks=len(deployment["attention_devices"]),
                num_ffn_ranks=len(deployment["ffn_devices"]),
                compute_gate_on_attention=False,
                connector_extra_config={"quant_mode": 0},
                port=data["connector_port"],
                host=data["api_host"],
            )
            if afd != expected_afd:
                raise ValueError(
                    "observed AFD configuration differs from the selected profile"
                )
        elif "--additional-config" in argv:
            raise ValueError(
                "native mixed baseline must not carry an AFD configuration"
            )
        if item["role"] != "ffn":
            api_pid = item["pid"]
    if api_pid not in listener_owners(data["api_port"], data["api_host"]):
        raise ValueError("expected launcher is not the current API listener/ancestor")


def validate_kv_tokens(tokens_per_replica):
    if tokens_per_replica is None:
        return
    if not isinstance(tokens_per_replica, list) or not tokens_per_replica:
        raise ValueError(
            "kv_tokens_per_replica must be null or a nonempty list of positive integers"
        )
    for value in tokens_per_replica:
        positive(value, "kv_tokens_per_replica entry")


def capacity(tokens_per_replica, input_len, output_len):
    validate_kv_tokens(tokens_per_replica)
    if tokens_per_replica is None:
        return None
    return sum(
        positive(value, "KV tokens per independent replica") // (input_len + output_len)
        for value in tokens_per_replica
    )


def serve(args, data):
    deployment = next(
        item for item in data["deployments"] if item["id"] == args.deployment
    )
    workload = next(item for item in data["workloads"] if item["id"] == args.workload)
    allowed = {"attention", "ffn"} if deployment["kind"] == "afd" else {"mix"}
    if args.role not in allowed:
        raise ValueError("role is incompatible with the selected deployment")
    values = dict(
        MODEL_PATH=data["model_path"],
        SERVED_MODEL_NAME=data["served_model_name"],
        MAX_MODEL_LEN=str(workload["max_model_len"]),
        MAX_NUM_SEQS=str(data["max_num_seqs_per_dp"]),
        MAX_NUM_BATCHED_TOKENS=str(data["max_num_batched_tokens"]),
        BLOCK_SIZE=str(data["block_size"]),
        KV_CACHE_DTYPE=data["kv_cache_dtype"],
        PREFIX_CACHING="0",
        QUANT_MODE="0",
        DBO="0",
        GATE_ON_ATTENTION="false",
        ENFORCE_EAGER="1" if data["execution"] == "eager" else "0",
        CUDAGRAPH_CAPTURE_SIZES=json.dumps(data["cudagraph_capture_sizes"]),
        API_HOST=data["api_host"],
        API_PORT=str(data["api_port"]),
        AFD_NPU_ATTENTION_PROFILER_ENABLE="0",
        AFD_NPU_FFN_PROFILER_ENABLE="0",
    )
    if args.role == "mix":
        values["MIX_DEVICES"] = ",".join(map(str, deployment["devices"]))
        script = SCRIPT_DIR / "mix_serve.sh"
    else:
        values.update(
            ATTN_DEVICES=",".join(map(str, deployment["attention_devices"])),
            FFN_DEVICES=",".join(map(str, deployment["ffn_devices"])),
            ATTN_RANKS=str(len(deployment["attention_devices"])),
            FFN_RANKS=str(len(deployment["ffn_devices"])),
            ATTN_PORT=str(data["api_port"]),
            FFN_PORT=str(data["ffn_port"]),
            AFD_PORT=str(data["connector_port"]),
            AFD_HOST=data["api_host"],
        )
        script = SCRIPT_DIR / (
            "afd_serve_A.sh" if args.role == "attention" else "afd_serve_F.sh"
        )
    command = [args.bash, str(script)]
    if args.print_only:
        print(json.dumps({"environment": values, "command": command}, indent=2))
        return
    if (
        not values["MODEL_PATH"]
        or expert_count(values["MODEL_PATH"]) != data["expert_count"]
    ):
        raise ValueError(
            "fill and verify the checkpoint path/expert count before serving"
        )
    ports = (
        [data["ffn_port"], data["connector_port"]]
        if args.role == "ffn"
        else [data["api_port"]]
    )
    for port in ports:
        family = socket.AF_INET6 if ":" in data["api_host"] else socket.AF_INET
        with socket.socket(family, socket.SOCK_STREAM) as candidate:
            candidate.bind(
                (data["api_host"], port)
            )  # Check, then release; not a reservation.
    os.execvpe(args.bash, command, dict(os.environ, **values))


@contextmanager
def config_session(package, output):
    lock = package / ".shell-utils-perf.lock"
    lock.mkdir()  # Existing locks require diagnosis; never remove another owner's lock.
    (lock / "owner").write_text(str(os.getpid()), encoding="ascii")
    paths = [
        package / "benchmark/configs/models/vllm_api/vllm_api_stream_chat.py",
        package / "datasets/synthetic/synthetic_config.py",
    ]
    originals, expected = {}, {}
    try:
        for path in paths:
            originals[path] = path.read_bytes()
            expected[path] = hashlib.sha256(originals[path]).hexdigest()
            stamp = datetime.now(timezone.utc).strftime("%Y%m%dT%H%M%S%f")
            backup = path.with_name(
                path.name + f".before-sweep.{os.getpid()}.{stamp}.{output.name}"
            )
            with backup.open("xb") as handle:
                handle.write(originals[path])
            backup.chmod(0o600)

        def checkpoint():
            for path in paths:
                expected[path] = hashlib.sha256(path.read_bytes()).hexdigest()

        yield checkpoint
    finally:
        conflict = []
        for path, content in originals.items():
            if (
                path.exists()
                and hashlib.sha256(path.read_bytes()).hexdigest() == expected[path]
            ):
                path.write_bytes(content)
            else:
                conflict.append(str(path))
        if (lock / "owner").read_text(encoding="ascii") == str(os.getpid()):
            (lock / "owner").unlink()
            lock.rmdir()
        else:
            conflict.append(str(lock))
        if conflict:
            raise ValueError(
                "configuration changed outside the verified checkpoint; originals kept in .before-sweep backups: "
                + ", ".join(conflict)
            )


def hbm_snapshot(target):
    path = target / "hbm.txt"
    result = {"hbm_snapshot": str(path)}
    if not shutil.which("npu-smi"):
        path.write_text("npu-smi unavailable; no HBM observation\n", encoding="utf-8")
        return result
    with path.open("wb") as handle:
        try:
            snapshot = subprocess.run(
                ["npu-smi", "info"],
                stdout=handle,
                stderr=subprocess.STDOUT,
                timeout=10,
                check=False,
            )
            result["hbm_snapshot_exit_code"] = snapshot.returncode
        except (OSError, subprocess.SubprocessError) as exc:
            result["hbm_snapshot_error"] = type(exc).__name__
    return result


def check_socket_inspection():
    """Fail explicitly on a missing/broken inspector, before comparing service ownership."""
    executable = shutil.which("ss")
    if executable is None:
        raise ValueError(
            "required socket inspection command 'ss' is missing from this container's PATH; "
            "install iproute (RPM-based) or iproute2 (Debian-based), verify ss -ltnpH, and retry"
        )
    try:
        result = subprocess.run(
            [executable, "-ltnpH"],
            stdout=subprocess.DEVNULL,
            stderr=subprocess.PIPE,
            text=True,
            timeout=3,
            check=False,
        )
    except (OSError, subprocess.SubprocessError) as exc:
        raise ValueError(
            "socket inspection command 'ss' could not execute; check the installed tool, libraries and timeout"
        ) from exc
    if result.returncode:
        raise ValueError(
            f"socket inspection command 'ss' exited {result.returncode}; repair this dependency before checking service ownership"
        )


def run(args, data):
    if (
        not data.get("model_path")
        or not Path(data["model_path"]).is_dir()
        or not data.get("container")
    ):
        raise ValueError(
            "fill the actual model path and container identity in a private profile"
        )
    if not data["source_revisions"] or any(
        not value for value in data["source_revisions"].values()
    ):
        raise ValueError(
            "record the actual framework/operator/AISBench revisions before running"
        )
    if expert_count(data["model_path"]) != data["expert_count"]:
        raise ValueError("checkpoint expert count does not match this profile")
    deployment = next(
        item for item in data["deployments"] if item["id"] == args.deployment
    )
    workload = next(item for item in data["workloads"] if item["id"] == args.workload)
    if args.repeat is not None and not 1 <= args.repeat <= data["repetitions"]:
        raise ValueError("repeat must select an existing repetition")
    if args.timeout <= 0:
        raise ValueError("timeout must be positive")
    check_socket_inspection()
    evidence = json.loads(args.service_evidence.read_text(encoding="utf-8"))
    verify_identity(evidence, data, deployment, workload)
    log = Path(evidence["api_log"])
    if not log.is_file():
        raise ValueError("current API access log is required for request correlation")
    root = args.root
    root.mkdir(parents=True, exist_ok=True)
    stored = root / "profile.json"
    if stored.exists():
        if json.loads(stored.read_text(encoding="utf-8")) != data:
            raise ValueError("profile changed; choose a new experiment root")
    else:
        if any(root.iterdir()):
            raise ValueError("new experiment root must be empty")
        save(stored, data)
    spec = importlib.util.find_spec("ais_bench")
    if spec is None or spec.origin is None:
        raise ValueError(
            "install and verify the dedicated AISBench environment before sweeping"
        )
    package = Path(spec.origin).parent
    batch_root = root / args.deployment / args.workload
    batch_root.mkdir(parents=True, exist_ok=True)
    probe_path = (
        batch_root
        / f"stream-probe-{datetime.now(timezone.utc).strftime('%Y%m%dT%H%M%S%f')}.json"
    )
    try:
        stream = probe(data["api_host"], data["api_port"], data["served_model_name"])
    except (ValueError, OSError) as exc:
        save(
            probe_path, {"streaming_observed": False, "error_type": type(exc).__name__}
        )
        raise
    save(probe_path, stream)
    with config_session(package, root) as checkpoint:
        for point in points(data):
            if (
                point["deployment"] != args.deployment
                or point["workload"] != args.workload
            ):
                continue
            if args.repeat is not None and point["repeat"] != args.repeat:
                continue
            base = batch_root / f"b{point['batch_size']}" / f"r{point['repeat']}"
            attempts = sorted(base.glob("attempt-*")) if base.exists() else []
            if attempts and not args.resume:
                raise ValueError(
                    "point already exists; --resume retains attempts and skips completed points"
                )
            if attempts and (attempts[-1] / "case.json").exists():
                prior = json.loads(
                    (attempts[-1] / "case.json").read_text(encoding="utf-8")
                )
                if prior.get("status") == "passed":
                    continue
            target = base / f"attempt-{len(attempts) + 1:04d}"
            target.mkdir(parents=True)
            meta = dict(
                point,
                profile_sha256=digest(data),
                status="running",
                started_at=datetime.now(timezone.utc).isoformat(),
                service_evidence=evidence,
                stream_evidence=str(probe_path),
                sources=dict(data["source_revisions"]),
            )
            command = [
                args.bash,
                str(SCRIPT_DIR / "aisbench_run.sh"),
                "perf",
                "--host",
                data["api_host"],
                "--port",
                str(data["api_port"]),
                "--model",
                data["served_model_name"],
                "--model-path",
                data["model_path"],
                "--input-len",
                str(point["input_len"]),
                "--output-len",
                str(point["output_len"]),
                "--concurrency",
                str(point["batch_size"]),
                "--request-count",
                str(point["request_count"]),
                "--context-limit",
                str(point["max_model_len"]),
            ]
            try:
                meta.update(hbm_snapshot(target))
                before = log.stat().st_size
                verify_identity(evidence, data, deployment, workload)
                env = dict(os.environ, AISBENCH_WORK_DIR=str(target / "aisbench"))
                with (target / "benchmark.log").open("wb") as handle:
                    result = run_client(command, env, handle, args.timeout)
                prepared = target / "aisbench/benchmark-config.json"
                if prepared.is_file():
                    config = json.loads(prepared.read_text(encoding="utf-8"))
                    actual = hashlib.sha256(
                        (
                            package
                            / "benchmark/configs/models/vllm_api/vllm_api_stream_chat.py"
                        ).read_bytes()
                    ).hexdigest()
                    if (
                        actual != config["source_sha256"]
                        or config["streaming_requested"] is not True
                    ):
                        raise ValueError(
                            "benchmark runtime config differs from its snapshot"
                        )
                    snapshot = target / "aisbench/synthetic_config.py"
                    if (
                        not snapshot.is_file()
                        or snapshot.read_bytes()
                        != (
                            package / "datasets/synthetic/synthetic_config.py"
                        ).read_bytes()
                    ):
                        raise ValueError(
                            "synthetic runtime config differs from its snapshot"
                        )
                    checkpoint()
                if result:
                    raise ValueError(f"AISBench exited {result}; inspect benchmark.log")
                if not prepared.is_file():
                    raise ValueError(
                        "successful benchmark is missing its effective configuration snapshot"
                    )
                verify_identity(evidence, data, deployment, workload)
                metrics = discover(
                    target / "aisbench",
                    data["summary_stage"],
                    data["aisbench_numeric_csv_latency_unit"],
                )
                meta["metrics"] = metrics
                with log.open("rb") as handle:
                    if log.stat().st_size < before:
                        raise ValueError(
                            "API log was rotated/truncated during the point"
                        )
                    handle.seek(before)
                    posts = [
                        line for line in handle if b"POST /v1/chat/completions" in line
                    ]
                (target / "server-posts.log").write_bytes(b"".join(posts))
                meta["server_post_count"] = len(posts)
                if len(posts) < point["request_count"]:
                    raise ValueError(
                        "API log has fewer POSTs than the requested sample count; identity/correlation not qualified"
                    )
                if (
                    metrics["request_count"] != point["request_count"]
                    or metrics["failed_requests"]
                ):
                    raise ValueError("native result has missing/failed requests")
                if (
                    metrics["output_tokens_min"] != point["output_len"]
                    or metrics["output_tokens_max"] != point["output_len"]
                ):
                    raise ValueError("actual output lengths differ from the fixed OSL")
                if (
                    metrics["input_tokens_max"] + metrics["output_tokens_max"]
                    > point["max_model_len"]
                ):
                    raise ValueError("actual token counts exceed the selected context")
                estimate = capacity(
                    evidence.get("kv_tokens_per_replica"),
                    int(metrics["input_tokens_max"]),
                    point["output_len"],
                )
                meta["estimated_active_capacity"] = estimate
                meta["capacity_label"] = (
                    "UNKNOWN"
                    if estimate is None
                    else "QUEUED_ESTIMATE"
                    if point["batch_size"] > estimate
                    else "WITHIN_ESTIMATE"
                )
                meta["status"] = "passed"
            except (
                ValueError,
                KeyError,
                TypeError,
                OSError,
                subprocess.SubprocessError,
            ) as exc:
                meta["status"] = "failed"
                meta["error"] = str(exc)
            except KeyboardInterrupt:
                meta["status"] = "interrupted"
                raise
            finally:
                meta["finished_at"] = datetime.now(timezone.utc).isoformat()
                save(target / "case.json", meta)
            print(
                f"{args.deployment}/{args.workload}/b{point['batch_size']}/r{point['repeat']}: {meta['status']}",
                flush=True,
            )
            if meta["status"] != "passed":
                raise ValueError(f"point failed; raw artifacts retained at {target}")


def run_client(command, env, output, timeout):
    """Own only this benchmark process group; never stop a model service."""
    with subprocess.Popen(
        command,
        env=env,
        stdout=output,
        stderr=subprocess.STDOUT,
        start_new_session=os.name != "nt",
    ) as process:
        try:
            return process.wait(timeout=timeout)
        except (KeyboardInterrupt, subprocess.TimeoutExpired):
            if os.name != "nt":
                os.killpg(process.pid, signal.SIGINT)
            else:
                process.terminate()
            try:
                process.wait(timeout=10)
            except subprocess.TimeoutExpired:
                if os.name != "nt":
                    os.killpg(process.pid, signal.SIGKILL)
                else:
                    process.kill()
                process.wait()
            raise


def summarize(root, output):
    data = profile(root / "profile.json")
    latest = {}
    for path in sorted(root.rglob("case.json")):
        record = json.loads(path.read_text(encoding="utf-8"))
        if record["profile_sha256"] != digest(data):
            raise ValueError("case does not belong to this frozen profile")
        latest[
            (
                record["deployment"],
                record["workload"],
                record["batch_size"],
                record["repeat"],
            )
        ] = (path, record)
    rows = []
    for point in points(data):
        item = latest.get(
            (
                point["deployment"],
                point["workload"],
                point["batch_size"],
                point["repeat"],
            )
        )
        if item is None:
            rows.append(dict(point, status="not_run"))
            continue
        path, record = item
        row = dict(
            point,
            status=record["status"],
            evidence=str(path),
            capacity_label=record.get("capacity_label"),
            error=record.get("error"),
        )
        for field in (
            "total_token_throughput",
            "output_token_throughput",
            "ttft_mean_ms",
            "ttft_p50_ms",
            "ttft_p90_ms",
            "tpot_mean_ms",
            "tpot_p50_ms",
            "tpot_p90_ms",
            "e2el_mean_ms",
            "e2el_p50_ms",
            "e2el_p90_ms",
            "request_count",
            "success_requests",
            "failed_requests",
            "input_tokens_mean",
            "input_tokens_min",
            "input_tokens_max",
            "output_tokens_mean",
            "output_tokens_min",
            "output_tokens_max",
        ):
            row[field] = record.get("metrics", {}).get(field)
        rows.append(row)
    output.mkdir(parents=True, exist_ok=False)
    with (output / "summary.csv").open("w", encoding="utf-8", newline="") as handle:
        writer = csv.DictWriter(
            handle, fieldnames=list(dict.fromkeys(k for row in rows for k in row))
        )
        writer.writeheader()
        writer.writerows(rows)
    groups = {}
    for row in rows:
        if row["status"] == "passed":
            groups.setdefault(
                (row["deployment"], row["workload"], row["batch_size"]), []
            ).append(row)
    comparisons = []
    for (deployment, workload, batch), group in groups.items():
        if group[0]["kind"] != "afd":
            continue
        peers = [
            rows
            for (name, load, bs), rows in groups.items()
            if load == workload
            and bs == batch
            and rows[0]["kind"] == "mix"
            and rows[0]["total_cards"] == group[0]["total_cards"]
        ]
        if len(peers) > 1:
            raise ValueError(
                "multiple equal-card baselines; select an explicit comparison policy"
            )
        if not peers:
            comparisons.append(
                dict(
                    deployment=deployment,
                    workload=workload,
                    batch_size=batch,
                    status="no_equal_card_baseline",
                )
            )
            continue
        peer = peers[0]
        t = statistics.median(item["output_token_throughput"] for item in group)
        b = statistics.median(item["output_token_throughput"] for item in peer)
        p = statistics.median(item["tpot_mean_ms"] for item in group)
        q = statistics.median(item["tpot_mean_ms"] for item in peer)
        comparisons.append(
            dict(
                deployment=deployment,
                workload=workload,
                batch_size=batch,
                baseline=peer[0]["deployment"],
                afd_repeats=len(group),
                baseline_repeats=len(peer),
                status="complete"
                if min(len(group), len(peer)) == data["repetitions"]
                else "preliminary",
                output_throughput_gain_percent=(t / b - 1) * 100,
                tpot_reduction_percent=(1 - p / q) * 100,
            )
        )
    with (output / "comparison.json").open("x", encoding="utf-8") as handle:
        json.dump(comparisons, handle, indent=2)
        handle.write("\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    sub = parser.add_subparsers(dest="command", required=True)
    plan = sub.add_parser("plan")
    plan.add_argument("--profile", type=Path, required=True)
    launch = sub.add_parser("serve")
    launch.add_argument("--profile", type=Path, required=True)
    launch.add_argument("--deployment", required=True)
    launch.add_argument("--workload", required=True)
    launch.add_argument("--role", choices=("attention", "ffn", "mix"), required=True)
    launch.add_argument("--bash", default="bash")
    launch.add_argument("--print", dest="print_only", action="store_true")
    identity = sub.add_parser("identity")
    identity.add_argument("--pid", type=int, required=True)
    execute = sub.add_parser("run")
    execute.add_argument("--profile", type=Path, required=True)
    execute.add_argument("--deployment", required=True)
    execute.add_argument("--workload", required=True)
    execute.add_argument("--service-evidence", type=Path, required=True)
    execute.add_argument("--root", type=Path, required=True)
    execute.add_argument("--bash", default="bash")
    execute.add_argument("--timeout", type=int, default=36000)
    execute.add_argument("--resume", action="store_true")
    execute.add_argument(
        "--repeat",
        type=int,
        help="select one repetition for interleaved deployment order",
    )
    summary = sub.add_parser("summary")
    summary.add_argument("--root", type=Path, required=True)
    summary.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.command == "plan":
            data = profile(args.profile)
            print(
                json.dumps(
                    {"profile_sha256": digest(data), "points": list(points(data))},
                    indent=2,
                )
            )
        elif args.command == "serve":
            serve(args, profile(args.profile))
        elif args.command == "identity":
            print(json.dumps(process_identity(args.pid)[0], indent=2))
        elif args.command == "run":
            run(args, profile(args.profile))
        else:
            summarize(args.root, args.output)
    except (
        ValueError,
        KeyError,
        TypeError,
        OSError,
        StopIteration,
        subprocess.SubprocessError,
    ) as exc:
        parser.exit(2, f"ERROR: {exc}\n")


if __name__ == "__main__":
    main()
