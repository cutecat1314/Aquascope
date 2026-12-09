#!/usr/bin/env python3
"""Compare native candidate output against compatibility fixtures.

Usage:
  python test/fixtures/ohos_native_compat/compare.py --expected DIR --actual DIR
  python test/fixtures/ohos_native_compat/compare.py --self-check
"""

from __future__ import annotations

import argparse
import json
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
EXPECTED = HERE / "expected"

SEMANTIC_IGNORES = {
    "generatedAt",
    "duration",
    "timestamp",
    "elapsed",
}


def load_json(path: Path):
    return json.loads(path.read_text(encoding="utf-8"))


def diff(expected, actual, path="") -> list[dict]:
    problems = []
    if isinstance(expected, dict) and isinstance(actual, dict):
        for key in expected:
            if key in SEMANTIC_IGNORES:
                continue
            if key not in actual:
                problems.append({"path": f"{path}.{key}", "expected": expected[key], "actual": "<missing>"})
                continue
            problems.extend(diff(expected[key], actual[key], f"{path}.{key}"))
        for key in actual:
            if key not in expected and key not in SEMANTIC_IGNORES:
                problems.append({"path": f"{path}.{key}", "expected": "<absent>", "actual": actual[key]})
        return problems
    if isinstance(expected, list) and isinstance(actual, list):
        if len(expected) != len(actual):
            problems.append({"path": f"{path}.length", "expected": len(expected), "actual": len(actual)})
        for index, (left, right) in enumerate(zip(expected, actual)):
            problems.extend(diff(left, right, f"{path}[{index}]"))
        return problems
    if expected != actual:
        problems.append({"path": path or "<root>", "expected": expected, "actual": actual})
    return problems


def compare_tree(expected_dir: Path, actual_dir: Path) -> list[dict]:
    problems = []
    if not actual_dir.exists():
        return [{"path": str(actual_dir), "expected": "directory", "actual": "<missing>"}]
    expected_json = sorted(expected_dir.rglob("*.json"))
    for path in expected_json:
        rel = path.relative_to(expected_dir)
        candidate = actual_dir / rel
        if not candidate.exists():
            problems.append({"path": rel.as_posix(), "expected": "file", "actual": "<missing>"})
            continue
        problems.extend(diff(load_json(path), load_json(candidate), rel.as_posix()))
    for path in sorted(expected_dir.rglob("*.sha256")):
        rel = path.relative_to(expected_dir)
        candidate = actual_dir / rel
        if not candidate.exists() or candidate.read_text(encoding="utf-8").strip() != path.read_text(encoding="utf-8").strip():
            problems.append({"path": rel.as_posix(), "expected": "sha256 match", "actual": "mismatch"})
    return problems


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--expected", type=Path, default=EXPECTED)
    parser.add_argument("--actual", type=Path)
    parser.add_argument("--self-check", action="store_true")
    args = parser.parse_args()

    if args.self_check:
        problems = compare_tree(EXPECTED, EXPECTED)
        if problems:
            print(json.dumps(problems, indent=2), file=sys.stderr)
            return 1
        print("fixture self-check passed")
        return 0

    if args.actual is None:
        print("--actual is required unless --self-check is used", file=sys.stderr)
        return 2
    problems = compare_tree(args.expected, args.actual)
    if problems:
        print(json.dumps(problems, indent=2), file=sys.stderr)
        return 1
    print("fixtures match")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())