#!/usr/bin/env python3
"""Repeatable host performance harness.

Runs a native benchmark suite several times, keeps median and P95 per metric and
writes machine-readable JSON under ``build/perf/<date>/``. Host numbers are not
device conclusions; every report carries ``hostOnly``/``device`` so a device run
can never be mistaken for one of these.

Threshold checking is opt-in (``--check``) and compares against
``tool/perf_baseline.json``; the first run only records a baseline. A timing
metric regresses only when it is both proportionally and absolutely worse, so
noise on a shared host does not turn into a false gate. The gate compares the
*best* sample of each metric rather than the median: on this host a single
metric can swing 1.9x between repeats because another process held a core, and
the best sample is the stable estimate of what the code actually costs.
Microsecond metrics are already per-item averages, so they carry no absolute
floor: a 2x move there is signal, not jitter.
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
BUILD_DIR = ROOT / "build" / "native-host"
DEFAULT_BASELINE = ROOT / "tool" / "perf_baseline.json"
BASELINE_FORMAT = 3

SUITES = {
    "p2": {
        "exe": "aquascope_test_perf.exe",
        "workload": "1000 records; 200 connections; 1 MiB body; 200k wildcard; "
                    "20k regex; 2000 h2 header streams",
    },
    "p3": {
        "exe": "aquascope_test_perf_p3.exe",
        "workload": "200 HTTP/1.1 forwards; 100 h2c streams; 256 KiB "
                    "gzip/br/zstd decode; 2000 history entries; 200 HAR "
                    "records; 350 rules x 500 requests",
    },
    "p3x": {
        "exe": "aquascope_test_perf_p3.exe",
        "args": ["--only", "extended"],
        "workload": "history 2k/20k/100k; HAR/zip 1k/10k; text/binary "
                    "gzip/br/zstd at 1 MiB/8 MiB",
    },
    "memory": {
        "exe": "aquascope_test_perf_p3.exe",
        "workload": "1 KiB/1 MiB/8 MiB/64 MiB response, with and without "
                    "capture; fresh process per sample",
    },
    "surge": {
        "exe": "aquascope_test_perf_surge.exe",
        "workload": "4096-rule mixed table + 4 plugins load; 200 near-end "
                    "hits and 200 full-scan misses; 512 URL-REGEX rules x "
                    "200 matches",
    },
}

MEMORY_BODY_BYTES = [1024, 1024 * 1024, 8 * 1024 * 1024, 64 * 1024 * 1024]

# A metric regresses only when it is both proportionally and absolutely worse.
RATIO_LIMIT = 2.0
# Absolute floor per unit; units not listed are not timing metrics and are
# handled separately (or not gated at all).
TIMING_FLOORS = {"ms": 5.0, "us": 0.0}


def percentile(values: list[float], fraction: float) -> float:
    ordered = sorted(values)
    index = max(0, math.ceil(fraction * len(ordered)) - 1)
    return ordered[min(index, len(ordered) - 1)]


def default_out(suite: str) -> Path:
    day = dt.datetime.now().strftime("%Y%m%d")
    return ROOT / "build" / "perf" / day / f"host-{suite}.json"


def run_once(exe: Path, extra_args: list[str] | None = None) -> dict:
    """Run the executable once and return its report.

    A non-zero exit means one case failed its own internal budget assertion. The
    report is still complete, so the harness keeps the numbers and surfaces the
    failure through ``allOk`` instead of aborting the whole run: a single slow
    repeat on a shared host must not throw away five good samples.
    """
    with tempfile.TemporaryDirectory() as directory:
        target = Path(directory) / "run.json"
        command = [str(exe), "--json", str(target)] + list(extra_args or [])
        result = subprocess.run(command, capture_output=True, text=True)
        if not target.exists():
            raise RuntimeError(result.stderr.strip()
                               or "benchmark wrote no report")
        report = json.loads(target.read_text(encoding="utf-8"))
        report["exitCode"] = result.returncode
        return report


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
                "min": round(min(samples), 3),
                "median": round(percentile(samples, 0.5), 3),
                "p95": round(percentile(samples, 0.95), 3),
                "samples": [round(value, 3) for value in samples],
            })
        summarized.append({"id": case["id"], "ok": case["ok"],
                           "metrics": metrics})
    return summarized


def baseline_shape(report: dict) -> dict:
    return {
        "generatedAt": report["generatedAt"],
        "metrics": {
            case["id"]: {metric["name"]: {"min": metric["min"],
                                          "median": metric["median"]}
                         for metric in case["metrics"]}
            for case in report["results"]
        },
    }


def _normalize_entry(entry) -> dict:
    """Baseline entries are ``{"min": .., "median": ..}``; older files stored a
    bare median, which then also serves as the best sample."""
    if isinstance(entry, dict):
        median = float(entry.get("median", entry.get("min", 0.0)))
        return {"min": float(entry.get("min", median)), "median": median}
    value = float(entry)
    return {"min": value, "median": value}


def load_baseline(path: Path) -> dict:
    """Return ``{suite: {"metrics": {...}}}``.

    Accepts the legacy flat document (``{"suite": ..., "metrics": ...}``) so an
    older baseline file keeps working instead of silently disabling the gate.
    """
    if not path.exists():
        return {}
    document = json.loads(path.read_text(encoding="utf-8"))
    suites = document.get("suites")
    if suites is None:
        legacy_suite = document.get("suite")
        if not legacy_suite:
            return {}
        suites = {legacy_suite: {"generatedAt": document.get("generatedAt"),
                                 "metrics": document.get("metrics", {})}}
    normalized = {}
    for suite, stored in suites.items():
        normalized[suite] = {
            "generatedAt": stored.get("generatedAt"),
            "metrics": {
                case: {name: _normalize_entry(entry)
                       for name, entry in metrics.items()}
                for case, metrics in stored.get("metrics", {}).items()
            },
        }
    return normalized


def check_baseline(report: dict, stored: dict) -> list[str]:
    problems = []
    expected = stored.get("metrics", {})
    for case in report["results"]:
        known = expected.get(case["id"], {})
        for metric in case["metrics"]:
            entry = known.get(metric["name"])
            if entry is None:
                continue
            reference = entry["min"]
            value = metric["min"]
            unit = metric["unit"]
            if unit == "bytes":
                if value != reference:
                    problems.append(
                        f"{case['id']}.{metric['name']}: {value:.0f}bytes vs "
                        f"baseline {reference:.0f}bytes (benchmark payload "
                        f"changed)")
                continue
            floor = TIMING_FLOORS.get(unit)
            if floor is None or reference <= 0:
                continue
            if value > reference * RATIO_LIMIT and value - reference > floor:
                problems.append(
                    f"{case['id']}.{metric['name']}: best {value:.3f}{unit}"
                    f" vs baseline {reference:.3f}{unit}")
    return problems


def bench_suite(suite: str, exe: Path, iterations: int,
                out: Path) -> dict:
    run_once(exe)  # warm-up, discarded
    runs = [run_once(exe, SUITES[suite].get("args"))
            for _ in range(iterations)]
    report = {
        "suite": suite,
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
        "workload": SUITES[suite]["workload"],
        "exitCodes": [run["exitCode"] for run in runs],
        "results": summarize(runs),
    }
    report["allOk"] = all(case["ok"] for case in report["results"])
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n",
                   encoding="utf-8")
    print(f"benchmark report [{suite}]: {out}")
    return report


def bench_memory(exe: Path, iterations: int, out: Path) -> dict:
    """Run each body size in a fresh process for trustworthy peak WS."""
    runs = []
    for body_bytes in MEMORY_BODY_BYTES:
        for capture, stream in ((0, 0), (1, 0), (1, 1)):
            args = ["--only", "memory", "--memory-body-bytes", str(body_bytes),
                    "--memory-capture", str(capture),
                    "--memory-stream", str(stream)]
            samples = []
            for _ in range(iterations):
                report = run_once(exe, args)
                report["exitCode"] = report.get("exitCode", 0)
                samples.append(report)
            combined = {"results": [], "exitCode": 0}
            for report in samples:
                combined["results"].extend(report.get("results", []))
                combined["exitCode"] = max(combined["exitCode"],
                                           report.get("exitCode", 1))
            runs.append(combined)
    report = {
        "suite": "memory",
        "generatedAt": dt.datetime.now(dt.timezone.utc)
        .replace(microsecond=0).isoformat().replace("+00:00", "Z"),
        "device": "not-verified (host peak working set; not device RSS)",
        "hostOnly": True,
        "iterations": iterations,
        "warmup": 0,
        "host": {"os": sys.platform, "machine": platform.machine(),
                 "hardwareThreads": os.cpu_count()},
        "workload": SUITES["memory"]["workload"],
        "exitCodes": [run["exitCode"] for run in runs],
        "results": summarize(runs),
    }
    report["allOk"] = all(case["ok"] for case in report["results"])
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, indent=2, ensure_ascii=False) + "\n",
                   encoding="utf-8")
    print(f"benchmark report [memory]: {out}")
    return report


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--suite", default="p2", choices=sorted(SUITES) + ["all"])
    parser.add_argument("--exe", type=Path,
                        help="override the suite executable (single suite only)")
    parser.add_argument("--iterations", type=int, default=5)
    parser.add_argument("--out", type=Path,
                        help="override the report path (single suite only)")
    parser.add_argument("--baseline", type=Path, default=DEFAULT_BASELINE)
    parser.add_argument("--check", action="store_true",
                        help="fail when a metric exceeds the stored baseline")
    parser.add_argument("--write-baseline", action="store_true",
                        help="store this run as the reference baseline")
    args = parser.parse_args()

    selected = sorted(SUITES) if args.suite == "all" else [args.suite]
    if len(selected) > 1 and (args.exe is not None or args.out is not None):
        print("--exe/--out need a single --suite", file=sys.stderr)
        return 2

    iterations = max(1, args.iterations)
    reports: dict[str, dict] = {}
    for suite in selected:
        exe = args.exe or (BUILD_DIR / SUITES[suite]["exe"])
        if not exe.exists():
            print(f"missing benchmark executable: {exe}", file=sys.stderr)
            return 2
        out = args.out or default_out(suite)
        try:
            if suite == "memory":
                reports[suite] = bench_memory(exe, iterations, out)
            else:
                reports[suite] = bench_suite(suite, exe, iterations, out)
        except (RuntimeError, json.JSONDecodeError) as error:
            print(f"benchmark failed [{suite}]: {error}", file=sys.stderr)
            return 1

    if args.write_baseline:
        documents = load_baseline(args.baseline)
        for suite, report in reports.items():
            documents[suite] = baseline_shape(report)
        args.baseline.parent.mkdir(parents=True, exist_ok=True)
        args.baseline.write_text(json.dumps({
            "format": BASELINE_FORMAT,
            "note": "Host-only reference medians. Regenerate with "
                    "tool/bench_native.py --suite all --write-baseline.",
            "suites": documents,
        }, indent=2, ensure_ascii=False) + "\n", encoding="utf-8")
        print(f"baseline written: {args.baseline} "
              f"({', '.join(sorted(documents))})")

    exit_code = 0
    if not all(report["allOk"] for report in reports.values()):
        for suite, report in reports.items():
            for case in report["results"]:
                if not case["ok"]:
                    print(f"benchmark case failed: {suite}/{case['id']}",
                          file=sys.stderr)
        exit_code = 1

    if args.check:
        if not args.baseline.exists():
            print(f"missing baseline: {args.baseline}; run with "
                  "--write-baseline first", file=sys.stderr)
            return 2
        documents = load_baseline(args.baseline)
        problems = []
        for suite, report in reports.items():
            stored = documents.get(suite)
            if stored is None:
                print(f"baseline has no {suite} suite; run --suite {suite} "
                      "--write-baseline to record one", file=sys.stderr)
                problems.append(f"{suite}: no baseline")
                continue
            problems.extend(check_baseline(report, stored))
        for problem in problems:
            print(f"performance regression: {problem}", file=sys.stderr)
        if problems:
            return 1

    return exit_code


if __name__ == "__main__":
    raise SystemExit(main())
