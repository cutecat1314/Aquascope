#!/usr/bin/env python3
"""Run the P2 host benchmark and publish a reproducible JSON report."""

from __future__ import annotations

import argparse
import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / "build" / "native-host" / "aquascope_test_perf.exe"
DEFAULT_OUT = (ROOT / ".codeartsdoer" / "specs" / "ohos_native_backend" /
               "reports" / "P2-perf.json")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("--suite", default="p2")
    parser.add_argument("--exe", type=Path, default=DEFAULT_EXE)
    parser.add_argument("--out", type=Path, default=DEFAULT_OUT)
    parser.add_argument("--iterations", type=int, default=1)
    args = parser.parse_args()

    if args.suite != "p2":
        print(f"unsupported suite: {args.suite}", file=sys.stderr)
        return 2
    if not args.exe.exists():
        print(f"missing benchmark executable: {args.exe}", file=sys.stderr)
        return 2

    args.out.parent.mkdir(parents=True, exist_ok=True)
    runs = []
    for _ in range(max(1, args.iterations)):
        result = subprocess.run(
            [str(args.exe), "--json", str(args.out)],
            capture_output=True, text=True)
        if result.returncode != 0:
            print(result.stderr, file=sys.stderr)
            return result.returncode
        runs.append(json.loads(args.out.read_text(encoding="utf-8")))

    report = runs[-1]
    report["iterations"] = len(runs)
    report["allOk"] = all(
        item.get("ok", False)
        for run in runs
        for item in run.get("results", [])
    )
    report["device"] = "not-verified"
    args.out.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n",
                        encoding="utf-8")
    print(f"benchmark report: {args.out}")
    print("allOk:", report["allOk"])
    return 0 if report["allOk"] else 1


if __name__ == "__main__":
    raise SystemExit(main())