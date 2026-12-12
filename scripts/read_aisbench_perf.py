#!/usr/bin/env python3
"""Read a matched AISBench request-metric CSV/common-metric JSON pair; fail on ambiguity."""

import argparse
import csv
import hashlib
import json
import math
from pathlib import Path
import re


def key(value):
    return re.sub(r"[^a-z0-9]", "", value.lower())


def number(value, units=("",)):
    if isinstance(value, bool):
        raise ValueError("boolean is not a metric")
    suffix = ""
    if isinstance(value, str):
        match = re.fullmatch(
            r"\s*([+-]?[0-9][0-9,.]*(?:[eE][+-]?[0-9]+)?)\s*(.*?)\s*", value
        )
        if match is None:
            raise ValueError(f"unsupported metric value: {value!r}")
        value, suffix = match.groups()
        value = value.replace(",", "")
    result = float(value)
    if not math.isfinite(result) or result < 0 or suffix not in units:
        raise ValueError(
            "metric must be finite, nonnegative and use the declared units"
        )
    return result, suffix


def read_pair(csv_path, json_path, stage, latency_unit):
    if latency_unit not in ("s", "ms"):
        raise ValueError(
            "declare the installed backend's numeric CSV latency unit: s or ms"
        )
    with csv_path.open(encoding="utf-8-sig", newline="") as handle:
        reader = csv.DictReader(handle)
        headers = {key(name): name for name in reader.fieldnames or ()}
        if not {"performanceparameters", "stage", "average"} <= headers.keys():
            raise ValueError("not an AISBench request-metric CSV")
        rows = {}
        for raw in reader:
            if raw[headers["stage"]].strip() != stage:
                continue
            name = key(raw[headers["performanceparameters"]])
            if name in rows:
                raise ValueError("duplicate metric/stage rows")
            rows[name] = {key(name): value for name, value in raw.items() if name}
    common = json.loads(json_path.read_text(encoding="utf-8"))
    if not isinstance(common, dict):
        raise ValueError("native common metrics must be a JSON object")
    common = {key(name): value for name, value in common.items()}

    def common_value(name, units=("",)):
        value = common[key(name)]
        if not isinstance(value, dict) or stage not in value:
            raise ValueError("common metrics do not contain the requested stage")
        return number(value[stage], units)[0]

    result = {"stage": stage, "numeric_csv_latency_unit": latency_unit}
    for source, target in (
        ("Total Requests", "request_count"),
        ("Success Requests", "success_requests"),
        ("Failed Requests", "failed_requests"),
    ):
        value = common_value(source)
        if value != int(value):
            raise ValueError("request counts must be integers")
        result[target] = int(value)
    if (
        result["request_count"]
        != result["success_requests"] + result["failed_requests"]
    ):
        raise ValueError("request accounting does not balance")
    for source, target in (
        ("Total Token Throughput", "total_token_throughput"),
        ("Output Token Throughput", "output_token_throughput"),
    ):
        result[target] = common_value(source, ("", " token/s", "token/s", "tokens/s"))
        if result[target] <= 0:
            raise ValueError("native throughput must be positive")
    for source, target in (("TTFT", "ttft"), ("TPOT", "tpot"), ("E2EL", "e2el")):
        row = rows[key(source)]
        for stat in ("average", "median", "p90"):
            if not row.get(stat):
                if stat == "average":
                    raise ValueError(f"{source} average missing")
                continue
            value, suffix = number(row[stat], ("", "s", "ms"))
            unit = suffix or latency_unit
            result[
                f"{target}_{'mean' if stat == 'average' else 'p50' if stat == 'median' else 'p90'}_ms"
            ] = value * (1000 if unit == "s" else 1)
    if result["ttft_mean_ms"] <= 0 or result["tpot_mean_ms"] <= 0:
        raise ValueError(
            "TTFT/TPOT missing or zero; positive metrics alone still do not prove streaming"
        )
    for source, target in (
        ("InputTokens", "input_tokens"),
        ("OutputTokens", "output_tokens"),
    ):
        for stat in ("average", "min", "max"):
            result[f"{target}_{'mean' if stat == 'average' else stat}"] = number(
                rows[key(source)][stat]
            )[0]
    result["sources"] = [
        {
            "path": str(path.resolve()),
            "sha256": hashlib.sha256(path.read_bytes()).hexdigest(),
        }
        for path in (csv_path, json_path)
    ]
    return result


def discover(root, stage, latency_unit):
    matches = []
    for path in sorted(root.rglob("*.csv")):
        other = path.with_suffix(".json")
        if not other.is_file():
            continue
        with path.open(encoding="utf-8-sig", newline="") as handle:
            header = next(csv.reader(handle), [])
        if {"performanceparameters", "stage", "average"} <= {
            key(item) for item in header
        }:
            matches.append((path, other))
    if len(matches) != 1:
        raise ValueError(
            f"expected one native CSV/JSON pair, found {len(matches)}; do not merge runs/stages"
        )
    return read_pair(*matches[0], stage, latency_unit)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("root", type=Path)
    parser.add_argument("--stage", default="total")
    parser.add_argument("--latency-unit", choices=("s", "ms"), required=True)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        result = discover(args.root, args.stage, args.latency_unit)
        with args.output.open("x", encoding="utf-8") as handle:
            json.dump(result, handle, indent=2)
            handle.write("\n")
    except (ValueError, KeyError, TypeError, OSError) as exc:
        parser.exit(2, f"ERROR: {exc}\n")


if __name__ == "__main__":
    main()
