#!/usr/bin/env python3
"""Source lints for VPStudio production code.

These used to be unit tests that read Swift files as text. They guard against
patterns that are easy to reintroduce and hard to catch behaviourally (forced
regex construction, raw error text in logs, destructive calls from a sheet that
must stay read-only).

The rules live in source_lints.json beside this script. Two runners read it:
this script (CI's "Source lints" step and release.sh, before any build) and
VPStudioTests/Architecture/SourceLintTests.swift, so a local test run fails on a
violation too. Keep both runners' semantics identical.

    python3 tools/lint/source_lints.py      # exit 1 and a list on any violation

Add a rule by appending to the JSON. Keep each rule's reason short and concrete.
"""
from __future__ import annotations

import json
import pathlib
import re
import sys

ROOT = pathlib.Path(__file__).resolve().parents[2]
PRODUCTION = ROOT / "VPStudio"
RULES_FILE = pathlib.Path(__file__).with_name("source_lints.json")


def production_files() -> list[pathlib.Path]:
    return sorted(PRODUCTION.rglob("*.swift"))


def relative(path: pathlib.Path) -> str:
    return str(path.relative_to(ROOT))


def scoped_files(rule: dict) -> tuple[list[pathlib.Path], list[str]]:
    """The files a rule reads, and a violation for each listed path that is gone."""
    files, missing = [], []
    for name in rule.get("files", []):
        path = ROOT / name
        if path.is_file():
            files.append(path)
        else:
            missing.append(f"{name}: file listed in a lint rule no longer exists")
    for name in rule.get("directories", []):
        directory = ROOT / name
        if directory.is_dir():
            files.extend(sorted(directory.glob("*.swift")))
        else:
            missing.append(f"{name}: directory listed in a lint rule no longer exists")
    if "files" not in rule and "directories" not in rule:
        files = production_files()
    return files, missing


def check(rule: dict, log_call: re.Pattern[str]) -> list[str]:
    kind = rule["kind"]
    if kind == "require":
        path = ROOT / rule["file"]
        if not path.is_file():
            return [f"{rule['file']}: file listed in a lint rule no longer exists"]
        return [] if rule["token"] in path.read_text(encoding="utf-8") else [f"{rule['file']}: missing `{rule['token']}`"]

    files, hits = scoped_files(rule)
    for path in files:
        for number, line in enumerate(path.read_text(encoding="utf-8").splitlines(), 1):
            if kind == "forbid":
                matched = any(token in line for token in rule["tokens"])
            elif kind == "forbidInLogLines":
                matched = (rule["token"] in line and log_call.search(line) is not None
                           and rule.get("unless", "\0") not in line)
            else:
                raise ValueError(f"unknown lint rule kind {kind!r}")
            if matched:
                hits.append(f"{relative(path)}:{number}: {line.strip()}")
    return hits


def main() -> int:
    spec = json.loads(RULES_FILE.read_text(encoding="utf-8"))
    log_call = re.compile(spec["logCall"])
    failures = 0
    for rule in spec["rules"]:
        hits = check(rule, log_call)
        if hits:
            failures += len(hits)
            print(f"✘ {rule['reason']}")
            for hit in hits:
                print(f"    {hit}")
    if failures:
        print(f"source lints: {failures} violation(s)")
        return 1
    print(f"source lints: {len(spec['rules'])} rules passed")
    return 0


if __name__ == "__main__":
    sys.exit(main())
