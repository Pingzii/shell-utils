#!/usr/bin/env python3
"""Validate skill packaging, references and declared real-script options; offline."""

import json
from pathlib import Path
import re
import sys

try:
    import yaml
except ImportError:
    raise SystemExit(
        "Validation requires PyYAML in the local test environment (not the deployment runtime)."
    ) from None


def validate(root):
    errors = []
    contract = json.loads(
        (root / "docs/agent-script-contracts.json").read_text(encoding="utf-8")
    )
    base = root / ".agents/skills"
    actual = {p.parent.name for p in base.glob("*/SKILL.md")}
    if actual != set(contract["skills"]) or len(actual) != 7:
        errors.append("expected exactly the seven declared AFD skills")
    for name in contract["skills"]:
        path = base / name / "SKILL.md"
        if not path.is_file():
            errors.append("missing skill: " + name)
            continue
        text = path.read_text(encoding="utf-8")
        try:
            front = text.split("---", 2)
            if front[0] != "" or len(front) != 3:
                raise ValueError("missing frontmatter")
            metadata = yaml.safe_load(front[1])
            if (
                metadata["name"] != name
                or not isinstance(metadata["description"], str)
                or not metadata["description"].strip()
            ):
                raise ValueError("name/description mismatch")
            ui = yaml.safe_load(
                (path.parent / "agents/openai.yaml").read_text(encoding="utf-8")
            )["interface"]
            if (
                "$" + name not in ui["default_prompt"]
                or not 25 <= len(ui["short_description"]) <= 64
            ):
                raise ValueError("invalid UI prompt/description")
        except (ValueError, KeyError, TypeError, OSError, yaml.YAMLError) as exc:
            errors.append(name + ": " + str(exc))
    documents = list(base.rglob("*.md")) + [
        root / "docs/agent-skills.md",
        root / "docs/agent-capabilities.md",
        root / "docs/scenario-contract.md",
        root / "docs/profiling.md",
    ]
    for path in documents:
        text = path.read_text(encoding="utf-8")
        if any(ord(c) < 32 and c not in "\r\n\t" for c in text):
            errors.append(str(path) + ": control characters")
        for target in re.findall(r"\[[^\]]*\]\(([^)]+)\)", text):
            if re.match(r"[a-z]+://|#", target):
                continue
            target = target.strip("<>").split("#", 1)[0]
            if target and not (path.parent / target).exists():
                errors.append(f"{path.relative_to(root)}: broken link {target}")
        for script in re.findall(r"scripts/([\w.-]+\.(?:sh|py))", text):
            if not (root / "scripts" / script).is_file():
                errors.append(f"{path.relative_to(root)}: nonexistent script {script}")
    for script, options in contract["commands"].items():
        path = root / "scripts" / script
        if not path.is_file():
            errors.append("missing command: " + script)
            continue
        source = path.read_text(encoding="utf-8")
        for option in options:
            if option not in source:
                errors.append(f"{script}: undeclared option {option}")
    return errors


if __name__ == "__main__":
    issues = validate(Path(__file__).resolve().parents[1])
    if issues:
        print("\n".join(issues), file=sys.stderr)
        raise SystemExit(1)
    print(
        "Seven skills: YAML/UI, local links, real script paths and declared options OK."
    )
    print(
        "This is static validation, not hardware or autonomous-Agent execution evidence."
    )
