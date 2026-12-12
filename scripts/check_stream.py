#!/usr/bin/env python3
"""Probe real OpenAI SSE delivery; archive timestamps/counts, never credentials or response text."""

import argparse
from datetime import datetime, timezone
import json
import os
from pathlib import Path
import time
import urllib.request


def probe(host, port, model, timeout=120):
    address = f"[{host}]" if ":" in host else host
    body = json.dumps(
        {
            "model": model,
            "stream": True,
            "max_tokens": 32,
            "messages": [{"role": "user", "content": "Count from 1 to 20."}],
            "temperature": 0,
            "ignore_eos": True,
        }
    ).encode()
    headers = {"Content-Type": "application/json"}
    if os.environ.get("OPENAI_API_KEY"):
        headers["Authorization"] = "Bearer " + os.environ["OPENAI_API_KEY"]
    request = urllib.request.Request(
        f"http://{address}:{port}/v1/chat/completions", data=body, headers=headers
    )
    start = time.monotonic()
    arrivals = []
    started_at = datetime.now(timezone.utc).isoformat()
    opener = urllib.request.build_opener(urllib.request.ProxyHandler({}))
    with opener.open(request, timeout=timeout) as response:
        content_type = response.headers.get("Content-Type", "")
        if not content_type.lower().startswith("text/event-stream"):
            raise ValueError("response is not text/event-stream")
        for raw in response:
            if time.monotonic() - start > timeout:
                raise TimeoutError("stream probe exceeded its wall-clock budget")
            if not raw.startswith(b"data:"):
                continue
            payload = raw[5:].strip()
            if payload == b"[DONE]":
                break
            item = json.loads(payload)
            if item.get("error"):
                raise ValueError("server returned an error in the stream")
            useful = False
            for choice in item.get("choices", []):
                delta = choice.get("delta", {})
                useful |= bool(delta.get("content") or delta.get("reasoning_content"))
            if useful:
                arrivals.append(time.monotonic() - start)
    if len(arrivals) < 2 or arrivals[-1] <= arrivals[0]:
        raise ValueError(
            "need multiple timestamped content chunks; positive TTFT alone is insufficient"
        )
    return {
        "host": host,
        "port": port,
        "model": model,
        "started_at": started_at,
        "content_type": content_type,
        "content_chunks": len(arrivals),
        "arrival_offsets_seconds": arrivals,
        "streaming_observed": True,
        "note": "Chunks are not tokens; use native token counts for TPOT.",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--host", default="127.0.0.1")
    parser.add_argument("--port", type=int, required=True)
    parser.add_argument("--model", required=True)
    parser.add_argument("--timeout", type=int, default=120)
    parser.add_argument("--output", type=Path, required=True)
    args = parser.parse_args()
    try:
        if args.output.exists() or not 0 < args.port <= 65535 or args.timeout <= 0:
            raise ValueError("choose a new output file and valid port/timeout")
        result = probe(args.host, args.port, args.model, args.timeout)
        with args.output.open("x", encoding="utf-8") as handle:
            json.dump(result, handle, indent=2)
            handle.write("\n")
        print(
            f"Observed {result['content_chunks']} content chunks; not a TPOT benchmark."
        )
    except (ValueError, OSError, TimeoutError) as exc:
        parser.exit(
            2,
            f"ERROR: {type(exc).__name__}; inspect server/probe logs without dumping credentials\n",
        )


if __name__ == "__main__":
    main()
