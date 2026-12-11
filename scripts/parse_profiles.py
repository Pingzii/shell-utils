#!/usr/bin/env python3
"""Offline torch-npu analyse with explicit artifact and collection-count checks.

No torch_npu import for --help/--check-only or already complete outputs.
analyse regenerates derived reports in place, never deletes the raw collection.
"""

import argparse
import json
import os
from pathlib import Path
import sys
import time


def analyse_trace(path):
    # Target Ascend container only; import lazily, never during discovery/help.
    from torch_npu.profiler.profiler import analyse

    analyse(str(path))


def complete_artifacts(trace, required):
    return all(
        (trace / item).resolve().is_relative_to(trace.resolve())
        and (trace / item).is_file()
        and (trace / item).stat().st_size > 0
        for item in required
    )


def groups(root, layout, sides):
    if layout == "traces":
        return [("traces", root)]
    runs = (
        [root]
        if layout == "run"
        else sorted(
            p for p in root.iterdir() if p.is_dir() and not p.name.startswith(".")
        )
    )
    return [(f"{run.name}/{side}", run / side) for run in runs for side in sides]


def process(
    root,
    *,
    layout="runs",
    sides=("attn", "ffn"),
    expected_traces=None,
    pattern="*_ascend_pt",
    required=("ASCEND_PROFILER_OUTPUT/trace_view.json",),
    check_only=False,
    progress=None,
):
    result = {
        "root": str(root),
        "layout": layout,
        "groups": [],
        "errors": [],
        "complete": False,
        "counts": {"found": 0, "analysed": 0, "already_ready": 0, "failed": 0},
    }
    if not root.is_dir():
        result["errors"].append("profile root is missing")
        return result
    for name, path in groups(root, layout, sides):
        group = {
            "name": name,
            "expected_traces": expected_traces,
            "traces": [],
            "errors": [],
        }
        result["groups"].append(group)
        if not path.is_dir():
            group["errors"].append("missing side directory")
            continue
        traces = (
            [path]
            if path.match(pattern)
            else sorted(p for p in path.rglob(pattern) if p.is_dir())
        )
        if not traces:
            group["errors"].append("no trace directories found")
        if expected_traces is not None and len(traces) != expected_traces:
            group["errors"].append(
                f"expected {expected_traces} trace directories, found {len(traces)}"
            )
        for trace in traces:
            started = time.monotonic()
            if progress:
                progress(f"CHECK {trace}")
            item = {"path": str(trace), "status": "failed"}
            group["traces"].append(item)
            if not trace.resolve().is_relative_to(root.resolve()):
                item["error"] = "trace directory escapes the requested root"
                continue
            if complete_artifacts(trace, required):
                item["status"] = "already_ready"
                if progress:
                    progress(f"READY {trace}")
                continue
            if check_only:
                item["error"] = "required artifact missing or empty"
                continue
            try:
                if progress:
                    progress(f"ANALYSE {trace}")
                analyse_trace(trace)
                if complete_artifacts(trace, required):
                    item["status"] = "analysed"
                else:
                    item["error"] = (
                        "analyse returned but required artifact is missing or empty"
                    )
            except Exception as exc:
                item["error"] = f"{type(exc).__name__}: {exc}"
            if progress:
                progress(
                    f"{item['status'].upper()} {trace} elapsed={time.monotonic() - started:.1f}s"
                )
    if not result["groups"]:
        result["errors"].append("no run/side directories found")
    result["complete"] = (
        bool(result["groups"])
        and not result["errors"]
        and all(
            not g["errors"]
            and g["traces"]
            and all(t["status"] != "failed" for t in g["traces"])
            for g in result["groups"]
        )
    )
    traces = [t for g in result["groups"] for t in g["traces"]]
    result["counts"] = {"found": len(traces)}
    for status in ("analysed", "already_ready", "failed"):
        result["counts"][status] = sum(t["status"] == status for t in traces)
    return result


def main(argv=None):
    default = os.environ.get(
        "AFD_PROF_ROOT",
        os.environ.get(
            "PROF_ROOT", str(Path(__file__).resolve().parents[1] / "runs/profiling")
        ),
    )
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", nargs="?", type=Path, default=Path(default))
    parser.add_argument("--layout", choices=("runs", "run", "traces"), default="runs")
    parser.add_argument(
        "--sides", nargs="+", choices=("attn", "ffn"), default=["attn", "ffn"]
    )
    parser.add_argument("--expected-traces-per-side", type=int)
    parser.add_argument("--trace-dir-pattern", default="*_ascend_pt")
    parser.add_argument("--require", action="append", default=[])
    parser.add_argument("--check-only", action="store_true")
    parser.add_argument("--summary", type=Path)
    args = parser.parse_args(argv)
    required = args.require or ["ASCEND_PROFILER_OUTPUT/trace_view.json"]
    if args.expected_traces_per_side is not None and args.expected_traces_per_side <= 0:
        parser.error("expected trace count must be positive")
    if not args.trace_dir_pattern or any(
        c in args.trace_dir_pattern for c in ("/", "\\")
    ):
        parser.error("trace-dir-pattern must match directory names, not paths")
    if any(Path(p).is_absolute() or ".." in Path(p).parts or not p for p in required):
        parser.error("required artifacts must be trace-relative paths without '..'")
    if args.summary and args.summary.exists():
        parser.error(
            "summary already exists; choose a new output instead of overwriting"
        )
    try:
        result = process(
            args.root.resolve(),
            layout=args.layout,
            sides=args.sides,
            expected_traces=args.expected_traces_per_side,
            pattern=args.trace_dir_pattern,
            required=required,
            check_only=args.check_only,
            progress=lambda message: print(message, file=sys.stderr, flush=True),
        )
        text = json.dumps(result, ensure_ascii=False, indent=2) + "\n"
        if args.summary:
            args.summary.parent.mkdir(parents=True, exist_ok=True)
            with args.summary.open("x", encoding="utf-8") as out:
                out.write(text)
        print(text)
        return 0 if result["complete"] else 1
    except OSError as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
