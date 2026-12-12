#!/usr/bin/env python3
"""Validate the selected TP1, uniform-EP benchmark protocol without loading NPU code."""

import argparse
import json
from pathlib import Path


def positive(value, name):
    if type(value) is not int or value <= 0:
        raise ValueError(f"{name} must be a positive integer")
    return value


def devices(value):
    result = value.split(",") if isinstance(value, str) else value
    if not isinstance(result, list) or not result:
        raise ValueError("devices must be a nonempty list")
    parsed = []
    for item in result:
        if isinstance(item, bool) or not str(item).isdigit():
            raise ValueError("device IDs must be nonnegative integers")
        parsed.append(int(item))
    if len(set(parsed)) != len(parsed):
        raise ValueError("device IDs must be unique")
    return parsed


def expert_count(model):
    config = json.loads((Path(model) / "config.json").read_text(encoding="utf-8"))
    text = config.get("text_config", config)
    value = text.get("n_routed_experts", text.get("num_experts"))
    return positive(value, "checkpoint expert count")


def validate(
    kind, experts, tp=1, a=None, f=None, local=None, role=None, attn=None, ffn=None
):
    positive(experts, "expert count")
    if tp != 1:
        raise ValueError("this benchmark protocol supports TP1 only")
    if kind == "mix":
        selected = devices(local)
        if experts % len(selected):
            raise ValueError(
                "uniform-EP protocol needs expert count divisible by mixed deployment size"
            )
        return {
            "kind": kind,
            "devices": selected,
            "total_cards": len(selected),
            "tp": tp,
        }
    positive(a, "Attention ranks")
    positive(f, "FFN ranks")
    if a < f or a % f or experts % f:
        raise ValueError(
            "selected CAMP2P protocol requires A>=F, A%F=0 and experts%F=0"
        )
    if attn is not None and ffn is not None:
        aa, ff = devices(attn), devices(ffn)
        if len(aa) != a or len(ff) != f or set(aa) & set(ff):
            raise ValueError(
                "rank/device counts must match and A/F devices must be disjoint"
            )
    else:
        selected = devices(local)
        if role not in ("attention", "ffn") or len(selected) != (
            a if role == "attention" else f
        ):
            raise ValueError("local device count must match the selected role ranks")
    return {
        "kind": kind,
        "attention_ranks": a,
        "ffn_ranks": f,
        "total_cards": a + f,
        "tp": tp,
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--kind", choices=("afd", "mix"), required=True)
    parser.add_argument("--model", type=Path, required=True)
    parser.add_argument("--devices", required=True)
    parser.add_argument("--role", choices=("attention", "ffn"))
    parser.add_argument("--attention-ranks", type=int)
    parser.add_argument("--ffn-ranks", type=int)
    args = parser.parse_args()
    try:
        result = validate(
            args.kind,
            expert_count(args.model),
            a=args.attention_ranks,
            f=args.ffn_ranks,
            local=args.devices,
            role=args.role,
        )
        print(json.dumps(result))
    except (ValueError, OSError, TypeError) as exc:
        parser.exit(2, f"ERROR: {exc}\n")


if __name__ == "__main__":
    main()
