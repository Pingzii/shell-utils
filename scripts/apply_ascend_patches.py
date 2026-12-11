#!/usr/bin/env python3
"""Apply checksum-pinned compatibility backports; never resets a worktree."""

import argparse
import hashlib
import json
from pathlib import Path
import subprocess


def git(repo, *args, check=True):
    result = subprocess.run(
        ["git", "-C", str(repo), *args], capture_output=True, text=True
    )
    if check and result.returncode:
        raise ValueError(result.stderr.strip() or "git command failed")
    return result


def apply(repo, manifest_path):
    manifest = json.loads(manifest_path.read_text(encoding="utf-8"))
    head = git(repo, "rev-parse", "HEAD").stdout.strip()
    result = {"head": head, "patches": []}
    plans = []
    for item in manifest["patches"]:
        path = (manifest_path.parent / item["file"]).resolve()
        if not path.is_relative_to(manifest_path.parent.resolve()):
            raise ValueError("patch path escapes its manifest directory")
        actual = hashlib.sha256(path.read_bytes()).hexdigest()
        if actual != item["sha256"]:
            raise ValueError("compatibility patch checksum mismatch")
        if head != manifest["base_commit"]:
            if git(
                repo,
                "merge-base",
                "--is-ancestor",
                item["upstream_commit"],
                "HEAD",
                check=False,
            ).returncode:
                raise ValueError(
                    "unsupported source revision: select a verified patch manifest"
                )
            status = "included_upstream"
        elif (
            git(
                repo, "apply", "--reverse", "--check", str(path), check=False
            ).returncode
            == 0
        ):
            status = "already_applied"
        else:
            git(repo, "apply", "--check", str(path))
            status = "apply"
        plans.append((path, item, status))
    for path, item, status in plans:
        if status == "apply":
            git(repo, "apply", str(path))
            status = "applied"
        result["patches"].append(
            {
                "file": item["file"],
                "sha256": item["sha256"],
                "upstream_commit": item["upstream_commit"],
                "status": status,
            }
        )
    return result


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repository", type=Path)
    parser.add_argument("--manifest", type=Path, required=True)
    args = parser.parse_args()
    try:
        print(
            json.dumps(
                apply(args.repository.resolve(), args.manifest.resolve()), indent=2
            )
        )
        return 0
    except (OSError, ValueError, KeyError) as exc:
        parser.exit(1, f"ERROR: {exc}\n")


if __name__ == "__main__":
    raise SystemExit(main())
