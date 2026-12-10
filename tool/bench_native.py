#!/usr/bin/env python3
"""Repeatable host performance harness.

Runs the native P2 benchmark several times, keeps median and P95 per metric and
writes machine-readable JSON under ``build/perf/<date>/``. Host numbers are not
device conclusions. Threshold checking is opt-in (``--check``) and compares
against ``tool/perf_baseline.json``; the first run only records a baseline.
"""
from __future__ import annotations

import argparse
import datetime as dt
import json
import math
import os
import platform
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DEFAULT_EXE = ROOT / "build" / "native-host" / "aquascope_test_perf.exe"
DEFAULT_BASELINE = ROOT / "tool" / "perf_baseline.json"
# A metric regresses only when it is both proportionally and absolutely worse;
# timing noise on a shared host must not turn into a false gate.
RATIO_LIMIT = 2.0
ABSOLUTE_MARGIN_MS = 5.0


def percentile(values: list[float], fraction: float) -> float:
    ordered = sorted(values)
    index = max(0, math.ceil(fraction * len(ordered)) - 1)
    return ordered[min(index, len(ordered) - 1)]


def default_out(suite: str) -> Path:
    day = dt.datetime.now().strftime("%Y%m%d")
    return ROOT / "build" / "perf" / day / f"host-{suite}.json"


def run_once(exe: Path, suite: str) -> dict:
    with tempfile.TemporaryDirectory() as directory:
        target = Path(directory) / "run.json"
        result = subprocess.run([str(exe), "--json", str(target)],
                                capture_output=True, text=True)
        if result.returncode != 0:
            raise RuntimeError(result.stderr.strip() or "benchmark exited non-zero")
        return json.loads(target.read_text(encoding="utf-8"))


def summarize(runs: list[dict]) -> list[dict]:
    cases: dict[str, dict] = {}
    for run in runs:
        for item in run.get("results", []):
            case = cases.setdefault(item["id"], {
                "id": item["id"], "ok": True, "metrics": {}})
            case["ok"] = case["ok"] and bool(item.get("ok", False))
            for metric in item.get("metrics", []):
                slot = case["metrics"].setdefault(metric["name"], {
                    "unit": metric.get("unit", ""), "samples": []})
                slot["samples"].append(float(metric["value"]))
    summarized = []
    for case in cases.values():
        metrics = []
        for name, slot in case["metrics"].items():
            samples = slot["samples"]
            metrics.append({
                "name": name,
                "unit": slot["unit"],
                "median": round(percentile(samples, 0.5), 3),
                "p95": round(percentile(samples, 0.95), 3),
                "samples": [round(value, 3) for value in samples],
            })
        summarized.append({"id": case["id"], "ok": case["ok"],
                           "metrics": metrics})
    return summarized


def baseline_shape(report: dict) -> dict:
    return {
        "suite": report["suite"],
        "generatedAt": report["generatedAt"],
        "metrics": {
            case["id"]: {metric["name"]: metric["median"]
                         for metric in case["metrics"]}
            for case in report["results"]
        },
    }


def check_baseline(report: dict, baseline: dict) -> list[str]:
    problems = []
    expected = baseline.get("metrics", {})
    for case in report["results"]:
        stored = expected.get(case["id"], {})
        for metric in case["metrics"]:
            reference = stored.get(metric["name"])
            if reference is None:
                continue
            value = metric["median"]
            if (metric["unit"] == "ms" and value > reference * RATIO_LIMIT
                    and value - reference > ABSOLUTE_MARGIN_MS):
                problems.append(
                    f"{case['id']}.{metric['name']}: {value:.3f}{metric['unit']}"
                    f" vs baseline {reference:.3f}{metric['unit']}")
    return problems


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", default="p2")
    parser.add_argument("--exe", type=Path, default=DEFAULT_EXE)
    parser.add_argument("--iterations", type=int, default=5)
    parser.add_argument("--out", type=Path)
    parser.add_argument("--baseline", type=Path, default=DEFAULT_BASELINE)
    parser.add_argument("--check", action="store_true",
                        help="fail when a metric exceeds the stored baseline")
    parser.add_argument("--write-baseline", action="store_true",
                        help="store this run as the reference baseline")
    args = parser.parse_args()

    if args.suite != "p2":
        print(f"unsupported suite: {args.suite}", file=sys.stderr)
        return 2
    if not args.exe.exists():
        print(f"missing benchmark executable: {args.exe}", file=sys.stderr)
        return 2

    out = args.out or default_out(args.suite)
    out.parent.mkdir(parents=True, exist_ok=True)
    iterations = max(1, args.iterations)
    try:
        run_once(args.exe, args.suite)  # warm-up, discarded
        runs = [run_once(args.exe, args.suite) for _ in range(iterations)]
    except (RuntimeError, json.JSONDecodeError) as error:
        print(f"benchmark failed: {error}", file=sys.stderr)
        return 1

    report = {
        "suite": args.suite,
        "generatedAt": dt.datetime.now(dt.timezone.utc)
        .replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        "device": "not-verified (host benchmark; not a device conclusion)",
        "hostOnly": True,
        "iterations": iterations,
        "warmup": 1,
        "host": {
            "os": sys.platform,
            "machine": platform.machine(),
            "hardwareThreads": os.cpu_count(),
        },
        "workload": "1000 records; 200 connections; 1 MiB body; 200k wildcard; "
                    "20k regex; 2000 h2 header streams",
        "results": summarize(runs),
    }
    report["allOk"] = all(case["ok"] for case in report["results"])
    out.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n",
                   encoding="utf-8")
    print(f"benchmark report: {out}")

    if args.write_baseline:
        args.baseline.parent.mkdir(parents=True, exist_ok=True)
        args.baseline.write_text(
            json.dumps(baseline_shape(report), indent=2, ensure_ascii=False) + "\n",
            encoding="utf-8")
        print(f"baseline written: {args.baseline}")

    if args.check:
        if not args.baseline.exists():
            print(f"missing baseline: {args.baseline}; run with "
                  "--write-baseline first", file=sys.stderr)
            return 2
        problems = check_baseline(
            report, json.loads(args.baseline.read_text(encoding="utf-8")))
        for problem in problems:
            print(f"performance regression: {problem}", file=sys.stderr)
        if problems:
            return 1

    return 0 if report["allOk"] else 1


if __name__ == "__main__":
    raise SystemExit(main())
