#!/usr/bin/env python3
"""Offline run ledger and acceptance gates; never executes deployment commands."""

import argparse
from contextlib import contextmanager
from datetime import datetime, timezone
import hashlib
import json
import math
import os
from pathlib import Path
import re
import sys
import tempfile

PHASES = {
    "P0": "preflight",
    "P1": "container",
    "P2": "build",
    "P3": "serve",
    "P4": "api",
    "P5": "accuracy",
    "P6": "performance",
    "P7": "profiling",
}
GOALS = {
    "container": 1,
    "build": 2,
    "serve": 4,
    "accuracy": 5,
    "performance": 6,
    "profiling": 7,
    "e2e": 6,
}
CHECKS = {
    "P0": ("resources_checked", "config_complete"),
    "P1": ("container_ready",),
    "P2": ("imports_loaded", "required_ops_loaded", "required_libraries_loaded"),
    "P3": ("roles_alive", "connector_ready"),
    "P4": ("models_ok", "chat_content_nonempty"),
    "P7": ("trace_available", "analysis_completed"),
}
ACTIONS = (
    "allocate_npu",
    "container_change",
    "force_build",
    "source_cleanup",
    "stop_service",
    "host_change",
    "tls_disable",
)
SENSITIVE = re.compile(
    r"password|secret|authorization|api[_-]?key|cookie|access[_-]?token", re.I
)


def load(path):
    return json.loads(Path(path).read_text(encoding="utf-8"))


def safe_metadata(value):
    """Reject credentials rather than silently putting them in an audit file."""
    if isinstance(value, dict):
        for key, item in value.items():
            if SENSITIVE.search(key):
                raise ValueError("credential-like metadata key is forbidden")
            safe_metadata(item)
    elif isinstance(value, list):
        for item in value:
            safe_metadata(item)
    elif isinstance(value, str):
        if re.search(
            r"https?://[^/\s]*@|\bBearer\s+\S+|\bsk-[A-Za-z0-9_-]{12,}", value, re.I
        ):
            raise ValueError("credential-like metadata value is forbidden")
    elif isinstance(value, float) and not math.isfinite(value):
        raise ValueError("non-finite metadata is forbidden")


def digest(config):
    return hashlib.sha256(json.dumps(config, sort_keys=True).encode()).hexdigest()


def write_json(path, value):
    path = Path(path)
    with tempfile.NamedTemporaryFile(
        mode="w", encoding="utf-8", dir=path.parent, delete=False
    ) as out:
        temporary = Path(out.name)
        json.dump(value, out, ensure_ascii=False, indent=2, allow_nan=False)
        out.write("\n")
    try:
        os.replace(temporary, path)
    finally:
        temporary.unlink(missing_ok=True)


def now():
    return datetime.now(timezone.utc).isoformat()


@contextmanager
def locked(root):
    path = root / ".ledger.lock"
    try:
        with path.open("x", encoding="utf-8") as lock:
            lock.write(str(os.getpid()))
    except FileExistsError:
        raise ValueError(
            "run is locked; inspect the owner before removing a stale lock"
        ) from None
    try:
        yield
    finally:
        path.unlink()


def evidence_files(root, evidence):
    if not isinstance(evidence, list) or not evidence:
        raise ValueError("at least one run-relative evidence file is required")
    for item in evidence:
        if not isinstance(item, str) or Path(item).is_absolute():
            raise ValueError("evidence must be a run-relative file path")
        path = (root / item).resolve()
        if not path.is_relative_to(root.resolve()) or not path.is_file():
            raise ValueError("evidence is missing or escapes the run directory")


def finite_number(value, name):
    if (
        isinstance(value, bool)
        or not isinstance(value, (int, float))
        or not math.isfinite(value)
    ):
        raise ValueError(name + " must be a finite number")
    return value


def with_accuracy_comparison(root, result, policy):
    """Read the baseline evidence and derive percentage-point changes locally."""
    result = dict(result, metrics=dict(result.get("metrics", {})))
    metrics = result["metrics"]
    baseline = policy.get("baseline_percent")
    baseline_path = result.get("baseline_result")
    if baseline_path is not None:
        evidence_files(root, [baseline_path])
        if baseline_path not in result["evidence"]:
            raise ValueError("baseline_result must be included in evidence")
        prior = load(root / baseline_path)
        if (
            not isinstance(prior, dict)
            or prior.get("status") != "passed"
            or prior.get("execution") != "hardware"
        ):
            raise ValueError("baseline needs a passed hardware accuracy result")
        prior_metrics = prior.get("metrics", {})
        if not isinstance(prior_metrics, dict):
            raise ValueError("baseline needs accuracy metrics")
        if any(
            prior_metrics.get(k) != policy.get(k) for k in ("dataset", "sample_count")
        ):
            raise ValueError("baseline dataset/sample count does not match")
        measured = finite_number(
            prior_metrics.get("accuracy_percent"), "baseline accuracy"
        )
        if not 0 <= measured <= 100:
            raise ValueError("baseline accuracy uses percent units in [0,100]")
        if baseline is not None and baseline != measured:
            raise ValueError("configured baseline does not match baseline evidence")
        baseline = measured
    # Caller-supplied deltas cannot replace calculations from score/evidence.
    metrics.pop("baseline_accuracy_percent", None)
    metrics.pop("accuracy_delta_pp", None)
    metrics.pop("comparison_feature", None)
    if baseline is not None and metrics.get("accuracy_percent") is not None:
        baseline = finite_number(baseline, "baseline_percent")
        score = finite_number(metrics.get("accuracy_percent"), "accuracy_percent")
        metrics["baseline_accuracy_percent"] = baseline
        metrics["accuracy_delta_pp"] = score - baseline
        if policy.get("comparison_feature"):
            metrics["comparison_feature"] = policy["comparison_feature"]
    return result


def validate_pass(phase, result, config):
    if result.get("execution") != "hardware":
        raise ValueError(
            "simulation/static evidence cannot pass a hardware deployment gate"
        )
    checks = result.get("checks", {})
    for check in CHECKS.get(phase, ()):
        if checks.get(check) is not True:
            raise ValueError("missing passing check: " + check)
    metrics = result.get("metrics", {})
    if phase == "P2" and metrics.get("marker") != "AFD_OPS_OK":
        raise ValueError("P2 needs AFD_OPS_OK plus actual operator/library checks")
    if phase == "P5":
        policy = config.get("accuracy", {})
        threshold = finite_number(
            policy.get("threshold_percent"), "user accuracy threshold"
        )
        score = finite_number(metrics.get("accuracy_percent"), "accuracy_percent")
        if not 0 <= threshold <= 100 or not 0 <= score <= 100:
            raise ValueError("accuracy uses percent units in [0,100]")
        samples = metrics.get("sample_count")
        expected = policy.get("sample_count")
        if (
            type(samples) is not int
            or samples <= 0
            or type(expected) is not int
            or expected <= 0
            or samples != expected
        ):
            raise ValueError("sample count must match the configured accuracy workload")
        if not policy.get("dataset") or metrics.get("dataset") != policy["dataset"]:
            raise ValueError("accuracy dataset does not match configuration")
        if score < threshold:
            raise ValueError(
                "accuracy is below the configured threshold; record P5 as failed"
            )
        feature = policy.get("comparison_feature")
        baseline = metrics.get(
            "baseline_accuracy_percent", policy.get("baseline_percent")
        )
        if feature is not None:
            if not isinstance(feature, str) or not feature.strip():
                raise ValueError(
                    "comparison_feature must name the feature being tested"
                )
            if not result.get("baseline_result") or baseline is None:
                raise ValueError(
                    "feature accuracy comparison needs baseline_result evidence"
                )
            if checks.get("single_feature_comparison") is not True:
                raise ValueError(
                    "feature comparison needs a reviewed single-variable setup"
                )
        drop = policy.get("max_drop_pp")
        if baseline is not None:
            baseline = finite_number(baseline, "baseline_percent")
            if not 0 <= baseline <= 100:
                raise ValueError("baseline accuracy uses percent units in [0,100]")
            if feature is not None and baseline < threshold:
                raise ValueError("baseline accuracy is below the configured threshold")
        if drop is not None:
            drop = finite_number(drop, "max_drop_pp")
            if baseline is None or drop < 0:
                raise ValueError(
                    "max_drop_pp needs a baseline and nonnegative tolerance"
                )
            if baseline - score > drop:
                raise ValueError("accuracy exceeds the configured baseline drop")
    if phase == "P6":
        if metrics.get("profiling_enabled") is not False:
            raise ValueError(
                "formal performance must explicitly have profiling disabled"
            )
        throughput = finite_number(
            metrics.get("total_token_throughput"), "total_token_throughput"
        )
        if (
            throughput <= 0
            or type(metrics.get("failed_requests")) is not int
            or metrics["failed_requests"] != 0
        ):
            raise ValueError(
                "performance requires positive throughput and zero failed requests"
            )
        if type(metrics.get("streaming")) is not bool:
            raise ValueError("performance must record the effective streaming mode")
        policy = config.get("performance", {})
        if policy.get("streaming") is True and metrics["streaming"] is not True:
            raise ValueError(
                "configured streaming performance cannot use non-streaming results"
            )
        if metrics["streaming"]:
            if checks.get("streaming_observed") is not True:
                raise ValueError(
                    "streaming latency needs observed response/timestamp evidence"
                )
            for field in ("ttft_ms", "tpot_ms"):
                if finite_number(metrics.get(field), field) <= 0:
                    raise ValueError("streaming latency must be positive")
            requested = metrics.get("request_count")
            if (
                type(requested) is not int
                or requested <= 0
                or type(metrics.get("success_requests")) is not int
                or metrics["success_requests"] != requested
                or (
                    policy.get("request_count") is not None
                    and requested != policy["request_count"]
                )
            ):
                raise ValueError(
                    "streaming result must account for every configured request"
                )
        if not metrics["streaming"] and any(
            metrics.get(k) is not None for k in ("ttft_ms", "tpot_ms", "itl_ms")
        ):
            raise ValueError(
                "non-streaming runs cannot qualify token arrival latency metrics"
            )


def initialize(root, config):
    safe_metadata(config)
    goal = config.get("goal")
    if goal not in GOALS or type(config.get("profiling_requested", False)) is not bool:
        raise ValueError("invalid goal or profiling_requested")
    end = max(GOALS[goal], 7 if config.get("profiling_requested") else 0)
    root.mkdir(parents=True, exist_ok=True)
    with locked(root):
        for entry in root.iterdir():
            if entry.name == ".ledger.lock":
                continue
            if (
                entry.name not in ("logs", "evidence")
                or not entry.is_dir()
                or entry.is_symlink()
            ):
                raise FileExistsError("run already contains state or unrelated files")
        _initialize_files(root, config, end)


def _initialize_files(root, config, end):
    for directory in ("logs", "evidence", "results"):
        (root / directory).mkdir(exist_ok=True)
    state = {
        "schema_version": 1,
        "run_id": root.name,
        "created_at": now(),
        "config_sha256": digest(config),
        "required": list(PHASES)[: end + 1],
        "phases": {
            p: {"status": "pending", "attempts": 0} for p in list(PHASES)[: end + 1]
        },
    }
    for name, value in (
        ("config", config),
        ("state", state),
        ("environment", {}),
        ("metrics", {}),
        ("interventions", []),
    ):
        write_json(root / (name + ".json"), value)


def read_run(root):
    config, state = load(root / "config.json"), load(root / "state.json")
    safe_metadata(config)
    if state["config_sha256"] != digest(config):
        raise ValueError(
            "config changed: start a new run instead of reusing stale gates"
        )
    return config, state


def record(root, phase, result):
    config, state = read_run(root)
    safe_metadata(result)
    if phase not in state["required"]:
        raise ValueError("phase is outside this run's goal")
    index = state["required"].index(phase)
    status = result.get("status")
    if status not in ("passed", "failed", "blocked"):
        raise ValueError("status must be passed, failed or blocked")
    blocked_by = [
        p for p in state["required"][:index] if state["phases"][p]["status"] != "passed"
    ]
    if blocked_by and status != "blocked":
        raise ValueError("upstream gate is not passed")
    if any(
        state["phases"][p]["status"] == "passed" for p in state["required"][index + 1 :]
    ):
        raise ValueError(
            "later gates already passed: start a new run for changed upstream evidence"
        )
    evidence_files(root, result.get("evidence"))
    if phase == "P5":
        result = with_accuracy_comparison(root, result, config.get("accuracy", {}))
    if status == "passed":
        validate_pass(phase, result, config)
    attempts = state["phases"][phase]["attempts"] + 1
    name = f"results/{phase}-{attempts:04d}.json"
    if (root / name).exists():
        raise ValueError("attempt artifact exists; do not overwrite it")
    result = dict(result, recorded_at=now(), config_sha256=state["config_sha256"])
    if blocked_by:
        result["blocked_by"] = blocked_by
    write_json(root / name, result)
    state["phases"][phase] = {"status": status, "attempts": attempts, "result": name}
    if blocked_by:
        state["phases"][phase]["blocked_by"] = blocked_by
    metrics = load(root / "metrics.json")
    metrics[phase] = result.get("metrics", {})
    environment = load(root / "environment.json")
    environment[phase] = result.get("environment", {})
    write_json(root / "metrics.json", metrics)
    write_json(root / "environment.json", environment)
    write_json(root / "state.json", state)
    return status == "passed"


def report(root):
    config, state = read_run(root)
    complete = all(p["status"] == "passed" for p in state["phases"].values())
    lines = [
        "# AFD deployment run " + state["run_id"],
        "",
        "Overall: " + ("PASSED" if complete else "INCOMPLETE / NOT ACCEPTED"),
        "Goal: " + config["goal"],
        "",
        "| Phase | Status | Evidence record |",
        "| --- | --- | --- |",
    ]
    for phase, name in PHASES.items():
        item = state["phases"].get(phase, {"status": "not requested"})
        lines.append(
            f"| {phase} {name} | {item['status']} | {item.get('result', '')} |"
        )
    accuracy = load(root / "metrics.json").get("P5", {})
    if accuracy.get("accuracy_delta_pp") is not None:
        lines += [
            "",
            "## Accuracy comparison",
            "",
            "| Measurement | Value |",
            "| --- | ---: |",
            f"| Baseline accuracy | {accuracy['baseline_accuracy_percent']:.2f}% |",
            f"| Candidate accuracy | {accuracy['accuracy_percent']:.2f}% |",
            f"| Candidate - baseline | {accuracy['accuracy_delta_pp']:+.2f} pp |",
            "",
            "The difference is measured for this comparison; it is not an accuracy-loss bound.",
        ]
    lines += [
        "",
        "## Metrics",
        "",
        "```json",
        json.dumps(load(root / "metrics.json"), ensure_ascii=False, indent=2),
        "```",
        "",
        "## Provenance and interventions",
        "",
        "See config.json, environment.json, interventions.json and results/.",
        "This ledger records reviewed evidence; it does not authenticate hardware or grant execution permission.",
        "P8 report: "
        + ("completed" if complete else "partial; unresolved gates remain"),
        "",
    ]
    (root / "report.md").write_text("\n".join(lines), encoding="utf-8")
    return complete


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", type=Path, required=True)
    sub = parser.add_subparsers(dest="command", required=True)
    init = sub.add_parser("init")
    init.add_argument("--config", type=Path, required=True)
    rec = sub.add_parser("record")
    rec.add_argument("--phase", choices=PHASES, required=True)
    rec.add_argument("--result", type=Path, required=True)
    auth = sub.add_parser("authorize")
    auth.add_argument("--action", choices=ACTIONS, required=True)
    auth.add_argument("--scope", required=True)
    auth.add_argument("--evidence", required=True)
    sub.add_parser("status")
    sub.add_parser("report")
    args = parser.parse_args(argv)
    try:
        root = args.run.resolve()
        if args.command == "init":
            initialize(root, load(args.config))
            return 0
        with locked(root):
            if args.command == "record":
                return 0 if record(root, args.phase, load(args.result)) else 2
            if args.command == "authorize":
                read_run(root)
                item = {
                    "action": args.action,
                    "scope": args.scope,
                    "evidence": [args.evidence],
                    "recorded_at": now(),
                }
                safe_metadata(item)
                evidence_files(root, item["evidence"])
                items = load(root / "interventions.json")
                items.append(item)
                write_json(root / "interventions.json", items)
                return 0
            if args.command == "report":
                return 0 if report(root) else 2
            _, state = read_run(root)
            print(json.dumps(state, indent=2))
            return (
                0
                if all(p["status"] == "passed" for p in state["phases"].values())
                else 2
            )
    except (ValueError, OSError, KeyError, TypeError) as exc:
        print("ERROR: " + str(exc), file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
