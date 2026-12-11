#!/usr/bin/env python3
"""Summarize one rank's kernel_details.csv, optionally against a baseline.

Standard library only. Inputs stay read-only; reports use a new output directory.
Kernel interval coverage is neither device utilization nor a critical-path model.
"""

import argparse
import csv
import hashlib
import io
import json
import math
from pathlib import Path
import statistics
import sys


ALIASES = {
    "name": ("Name", "Kernel Name", "name"),
    "start": ("Start Time(us)", "start_us"),
    "duration": ("Duration(us)", "duration_us"),
    "stream": ("Stream ID", "stream_id"),
    "shape": ("Input Shapes", "Input Shape", "input_shapes"),
    "dtype": ("Input Data Types", "Input Dtypes", "input_dtypes"),
    "type": ("Type", "Op Type", "op_type"),
    "core": ("Accelerator Core", "Core Type", "Task Type"),
    "device": ("Device ID", "device_id"),
    "step": ("Step Id", "step_id"),
}
KEY_FIELDS = ("name", "type", "core", "shape", "dtype")


def header_key(value):
    return "".join(c for c in value.casefold() if c.isalnum())


def columns(headers):
    if not headers or any(not h for h in headers):
        raise ValueError("CSV needs nonempty column names")
    normalized = {header_key(h): h for h in headers}
    if len(normalized) != len(headers):
        raise ValueError("ambiguous duplicate column names")
    result = {}
    for field, aliases in ALIASES.items():
        result[field] = next(
            (normalized[header_key(a)] for a in aliases if header_key(a) in normalized),
            None,
        )
    missing = [k for k in ("name", "start", "duration", "stream") if not result[k]]
    if missing:
        raise ValueError(
            f"not a supported per-kernel CSV: missing {missing}; "
            "start/duration must explicitly use microseconds (us), not an op summary"
        )
    return result


def number(value, context):
    try:
        result = float(value)
    except (TypeError, ValueError):
        raise ValueError(f"{context}: invalid numeric value {value!r}") from None
    if not math.isfinite(result) or result < 0:
        raise ValueError(f"{context}: expected a finite nonnegative value")
    return result


def read_events(path):
    # Read/hash the exact same bytes so evidence references identify the input.
    raw = path.read_bytes()
    reader = csv.reader(io.StringIO(raw.decode("utf-8-sig"), newline=""))
    headers = next(reader, None)
    mapping = columns(headers)
    events, devices = [], set()
    last_line = reader.line_num
    for values in reader:
        first_line, last_line = last_line + 1, reader.line_num
        if not values or all(not v for v in values):
            continue
        if len(values) != len(headers):
            raise ValueError(f"{path}:{first_line}: malformed CSV row")
        row = dict(zip(headers, values))
        event = {
            k: row[column].strip() if column else "" for k, column in mapping.items()
        }
        if not event["name"] or not event["stream"]:
            raise ValueError(f"{path}:{first_line}: empty name/stream")
        event["start"] = number(event["start"], f"{path}:{first_line}: start")
        event["duration"] = number(event["duration"], f"{path}:{first_line}: duration")
        event["end"] = event["start"] + event["duration"]
        if not math.isfinite(event["end"]):
            raise ValueError(f"{path}:{first_line}: end time overflow")
        event["lines"] = [first_line, last_line]
        events.append(event)
        if event["device"]:
            devices.add(event["device"])
    if not events:
        raise ValueError(f"{path}: no kernel events")
    if len(devices) > 1:
        raise ValueError(f"{path}: multiple devices; provide one rank/device CSV")
    return events, {
        "path": str(path.resolve()),
        "sha256": hashlib.sha256(raw).hexdigest(),
        "bytes": len(raw),
        "columns": mapping,
        "device_ids": sorted(devices),
    }


def merge_intervals(intervals):
    merged = []
    for start, end in sorted(intervals):
        if end <= start:
            continue
        if merged and start <= merged[-1][1]:
            merged[-1][1] = max(merged[-1][1], end)
        else:
            merged.append([start, end])
    return merged


def percentile(values, fraction):
    ordered = sorted(values)
    position = (len(ordered) - 1) * fraction
    lo, hi = math.floor(position), math.ceil(position)
    return ordered[lo] + (ordered[hi] - ordered[lo]) * (position - lo)


def source_ranges(events):
    ranges = []
    for start, end in sorted(e["lines"] for e in events):
        if ranges and start <= ranges[-1][1] + 1:
            ranges[-1][1] = end
        else:
            ranges.append([start, end])
    return ranges


def summarize(path, window=None, step=None):
    events, source = read_events(path)
    file_count = len(events)
    if step is not None:
        if window is not None:
            raise ValueError("choose a time window or a step, not both")
        if source["columns"]["step"] is None:
            raise ValueError(
                "CSV has no Step Id; use a verified local time window, not an inferred peer step"
            )
        events = [event for event in events if event["step"] == str(step)]
        if not events:
            raise ValueError(f"step {step!r} has no tagged kernels")
    start, end = window or (
        min(e["start"] for e in events),
        max(e["end"] for e in events),
    )
    if not all(math.isfinite(v) and v >= 0 for v in (start, end)) or end <= start:
        raise ValueError("window must be finite microseconds with 0 <= start < end")
    complete = [e for e in events if e["start"] >= start and e["end"] <= end]
    visible = [e for e in events if e["start"] < end and e["end"] > start]
    if not complete:
        raise ValueError(f"{path}: no complete kernels in the selected window")
    intervals = merge_intervals(
        (max(start, e["start"]), min(end, e["end"])) for e in visible
    )
    covered = sum(b - a for a, b in intervals)
    cursor, gaps = start, []
    for a, b in intervals + [[end, end]]:
        if a > cursor:
            gaps.append({"start_us": cursor, "end_us": a, "duration_us": a - cursor})
        cursor = b
    grouped, streams = {}, {}
    for event in complete:
        key = tuple(event[k] for k in KEY_FIELDS)
        grouped.setdefault(key, []).append(event)
    for event in visible:
        streams.setdefault(event["stream"], []).append(
            (max(start, event["start"]), min(end, event["end"]))
        )
    total = sum(e["duration"] for e in complete)
    operators = []
    for key, group in grouped.items():
        durations = [e["duration"] for e in group]
        subtotal = sum(durations)
        operators.append(
            dict(
                zip(KEY_FIELDS, key),
                count=len(group),
                total_us=subtotal,
                mean_us=statistics.mean(durations),
                p50_us=statistics.median(durations),
                p90_us=percentile(durations, 0.9),
                min_us=min(durations),
                max_us=max(durations),
                summed_duration_share_percent=100 * subtotal / total if total else None,
                streams=sorted({e["stream"] for e in group}),
                source_line_ranges=source_ranges(group),
            )
        )
    return {
        "source": source,
        "limitations": [
            f"{field} column is missing; grouping cannot distinguish that dimension"
            for field in ("shape", "dtype", "core")
            if source["columns"][field] is None
        ]
        + (
            [
                "Step selection counts only explicitly tagged kernels; untagged work and other steps are excluded."
            ]
            if step is not None
            else []
        ),
        "window": {
            "start_us": start,
            "end_us": end,
            "span_us": end - start,
            "selection": "step_tagged_kernels"
            if step is not None
            else "explicit"
            if window is not None
            else "first_to_last_kernel",
            "step_id": step,
        },
        "counts": {
            "all_kernels": file_count,
            "selected_kernels": len(events),
            "complete_kernels": len(complete),
            "boundary_crossing_kernels": sum(
                e["start"] < start or e["end"] > end for e in visible
            ),
        },
        "intervals": {
            "covered_kernel_union_us": covered,
            "uncovered_us": max(0, end - start - covered),
            "coverage_percent": 100 * covered / (end - start),
            "summed_complete_kernel_us": total,
            "largest_uncovered_intervals": sorted(
                gaps, key=lambda g: g["duration_us"], reverse=True
            )[:10],
            "per_stream": [
                {
                    "stream": stream,
                    "covered_us": sum(b - a for a, b in merge_intervals(values)),
                }
                for stream, values in sorted(streams.items())
            ],
        },
        "operators": sorted(operators, key=lambda op: (-op["total_us"], op["name"])),
    }


def compare(candidate, baseline):
    def index(summary):
        return {tuple(op[k] for k in KEY_FIELDS): op for op in summary["operators"]}

    current, prior = index(candidate), index(baseline)
    result = []
    for key in sorted(current.keys() | prior.keys()):
        a, b = current.get(key), prior.get(key)
        item = dict(zip(KEY_FIELDS, key))
        item.update(
            status="matched" if a and b else "candidate_only" if a else "baseline_only",
            candidate=a,
            baseline=b,
            p50_delta_percent=(a["p50_us"] / b["p50_us"] - 1) * 100
            if a and b and b["p50_us"]
            else None,
            total_delta_us=a["total_us"] - b["total_us"] if a and b else None,
        )
        result.append(item)
    return result


def markdown(report):
    candidate = report["candidate"]
    timing = candidate["intervals"]
    lines = [
        "# Kernel profile summary",
        "",
        f"Source: `{candidate['source']['path']}`",
        f"SHA-256: `{candidate['source']['sha256']}`",
        "",
        f"Window: {candidate['window']['span_us']:.3f} us; "
        f"complete kernels: {candidate['counts']['complete_kernels']}; "
        f"boundary crossings: {candidate['counts']['boundary_crossing_kernels']}.",
        f"Recorded kernel interval union: {timing['covered_kernel_union_us']:.3f} us "
        f"({timing['coverage_percent']:.2f}%); uncovered: {timing['uncovered_us']:.3f} us.",
        "",
        "Coverage includes recorded communication/wait kernels. It is not device "
        "utilization; uncovered intervals are not proven device idle time.",
        "Kernel-duration shares are not wall-clock shares or critical-path costs.",
        "Boundary-crossing events contribute clipped intervals to coverage only.",
        *candidate["limitations"],
        "",
        "| Operator (shape/dtype groups stay separate) | Count | Total us | p50 us | p90 us |",
        "| --- | ---: | ---: | ---: | ---: |",
    ]
    for op in candidate["operators"][:20]:
        name = op["name"].replace("|", "\\|").replace("\n", " ")
        lines.append(
            f"| {name} | {op['count']} | {op['total_us']:.3f} | "
            f"{op['p50_us']:.3f} | {op['p90_us']:.3f} |"
        )
    if report["comparison"] is not None:
        lines += [
            "",
            "Comparison: candidate / baseline - 1; positive p50 means slower.",
            "See summary.json for shape/core/dtype keys, source lines and unmatched groups.",
        ]
        for item in report["comparison"]:
            if item["p50_delta_percent"] is not None:
                lines.append(
                    f"- {item['name']!r}: p50 {item['p50_delta_percent']:+.2f}%; "
                    f"count {item['baseline']['count']} -> {item['candidate']['count']}."
                )
    lines += [
        "",
        "## Analysis to complete from evidence",
        "",
        "- Workload/window and rank identity: ...",
        "- Observed evidence (source rows/trace events): ...",
        "- Hypothesis and a falsifying check: ...",
        "- Unknowns and next measurement: ...",
        "",
    ]
    return "\n".join(lines)


def main(argv=None):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("kernel_csv", type=Path)
    selection = parser.add_mutually_exclusive_group()
    selection.add_argument(
        "--window", type=float, nargs=2, metavar=("START_US", "END_US")
    )
    selection.add_argument(
        "--step", help="Exact Step Id from this CSV; never inferred across ranks"
    )
    parser.add_argument("--baseline", type=Path)
    baseline_selection = parser.add_mutually_exclusive_group()
    baseline_selection.add_argument(
        "--baseline-window", type=float, nargs=2, metavar=("START_US", "END_US")
    )
    baseline_selection.add_argument("--baseline-step")
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args(argv)
    if (
        args.baseline_window is not None or args.baseline_step is not None
    ) and not args.baseline:
        parser.error("baseline selection requires --baseline")
    if args.baseline and bool(args.window is not None or args.step is not None) != bool(
        args.baseline_window is not None or args.baseline_step is not None
    ):
        parser.error("a selected comparison needs a window/step for both inputs")
    try:
        if args.output.exists():
            raise ValueError("output already exists; choose a new report directory")
        candidate = summarize(args.kernel_csv, args.window, args.step)
        baseline = (
            summarize(args.baseline, args.baseline_window, args.baseline_step)
            if args.baseline
            else None
        )
        report = {
            "schema_version": 1,
            "candidate": candidate,
            "baseline": baseline,
            "comparison": compare(candidate, baseline) if baseline else None,
        }
        args.output.mkdir(parents=True, exist_ok=False)
        with (args.output / "summary.json").open("x", encoding="utf-8") as handle:
            json.dump(report, handle, ensure_ascii=False, indent=2, allow_nan=False)
            handle.write("\n")
        with (args.output / "analysis.md").open("x", encoding="utf-8") as handle:
            handle.write(markdown(report))
        print(f"Reports: {args.output / 'summary.json'}, {args.output / 'analysis.md'}")
        return 0
    except (OSError, ValueError, UnicodeError, csv.Error) as exc:
        print(f"ERROR: {exc}", file=sys.stderr)
        return 1


if __name__ == "__main__":
    raise SystemExit(main())
