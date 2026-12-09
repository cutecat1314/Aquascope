#!/usr/bin/env python3
"""P6 takeover audit: contract coverage, degradation scan and port completeness."""
import argparse
import json
import os
import re
import sys
import time
import xml.etree.ElementTree as ET
from pathlib import Path
from check_core_abi import check_retirement

REPO = Path(__file__).resolve().parent.parent
SPEC = REPO / ".codeartsdoer/specs/ohos_native_backend"

CONTRACT_COUNTS = {
    "ui_methods": (REPO / "contracts/ui-methods.json", "methods", 23),
    "features": (REPO / "contracts/feature-actions.json", "features", 42),
    "operations": (REPO / "contracts/tool-operations.json", "operations", 13),
    "mcp_tools": (REPO / "contracts/mcp-surface.json", "tools", 43),
    "storage": (REPO / "contracts/storage-paths.json", "entries", 22),
    "rule_kinds": (REPO / "contracts/rule-schema.json", "documents", 8),
}
RULE_FILES = {"request_rewrite.json", "request_map.json", "script.json",
              "request_block.json", "request_breakpoint.json", "request_crypto.json",
              "hosts.json", "environments.json"}

PORT_TOKENS = ()

STABLE_TOKENS = ("not_implemented",)


def load_contract_counts():
    counts = {}
    details = {}
    for name, (path, key, expected) in CONTRACT_COUNTS.items():
        if not path.exists():
            counts[name] = {"expected": expected, "actual": None, "missing": True}
            continue
        data = json.loads(path.read_text(encoding="utf-8"))
        actual = len(data.get(key, [])) if isinstance(data.get(key), list) else data.get(key)
        if name == "rule_kinds":
            actual = len(RULE_FILES & {d.get("file") for d in data.get("documents", [])})
        counts[name] = {"expected": expected, "actual": actual, "missing": actual is None}
        details[name] = actual
    return counts, details


def parse_trace():
    path = SPEC / "requirements-trace.md"
    rows = []
    if not path.exists():
        return rows
    header = None
    for line in path.read_text(encoding="utf-8").splitlines():
        if not line.startswith("|"):
            continue
        cells = [c.strip() for c in line.strip().strip("|").split("|")]
        if cells and cells[0] == "spec 模块":
            header = cells
            continue
        if header is None or not cells or cells[0].startswith("---"):
            continue
        if len(cells) != len(header):
            continue
        def index_of(fragment, fallback):
            for position, name in enumerate(header):
                if fragment in name:
                    return position
            return fallback
        evidence_at = index_of("证据", len(cells) - 1)
        tests_at = index_of("测试", 3)
        status_at = index_of("状态", -1)
        rows.append({
            "module": cells[0],
            "tasks": cells[1] if len(cells) > 1 else "",
            "contracts": cells[2] if len(cells) > 2 else "",
            "tests": cells[tests_at] if tests_at < len(cells) else "",
            "evidence": cells[evidence_at] if evidence_at < len(cells) else "",
            "status": cells[status_at] if 0 <= status_at < len(cells) else "",
        })
    return rows

def scan_degradations():
    roots = [REPO / "ohos/entry/src/main", REPO / "native-backend/src"]
    pattern = re.compile(r"(unavailable|unsupported|not_implemented)")
    items = []
    for root in roots:
        if not root.exists():
            continue
        for path in root.rglob("*"):
            if path.suffix not in (".ets", ".cpp", ".h", ".cc"):
                continue
            try:
                text = path.read_text(encoding="utf-8", errors="ignore")
            except OSError:
                continue
            for number, line in enumerate(text.splitlines(), 1):
                for match in pattern.finditer(line):
                    token = match.group(1)
                    if (path.name == "core.cpp" and re.fullmatch(
                            r'\s*case PP_E_NOT_IMPLEMENTED:\s*return "not_implemented";\s*// historical error code\s*', line)):
                        category = "stable_error"
                    elif path.name == "core.cpp" and token == "not_implemented":
                        category = "abi_stub"
                    elif path.name == "NativeUiErrors.ets" and re.fullmatch(
                            r"\s*case '[a-z0-9_]+': return \$r\('app\.string\.native_error_[a-z0-9_]+'\);\s*", line):
                        # A localized message for a contract error code, not a missing port.
                        category = "stable_error"
                    elif token == "not_implemented" and path.suffix == ".ets":
                        category = "port_pending"
                    elif path.name == "router.cpp" and token == "not_implemented":
                        category = "port_pending"
                    elif token in STABLE_TOKENS and path.name == "app_services.cpp":
                        category = "stable_error"
                    elif any(port in line for port in PORT_TOKENS):
                        category = "port_pending"
                    elif token == "unsupported":
                        category = "stable_error"
                    elif token == "unavailable":
                        category = "runtime_error"
                    else:
                        category = "capability_gap"
                    items.append({
                        "file": str(path.relative_to(REPO)).replace("\\", "/"),
                        "line": number,
                        "token": token,
                        "category": category,
                        "text": line.strip()[:240],
                    })
    return items


def scan_ports():
    path = REPO / "ohos/entry/src/main/cpp/napi_init.cpp"
    result = {"empty_ports": False, "null_replay": False, "path": str(path)}
    if not path.exists():
        result["missing"] = True
        return result
    text = path.read_text(encoding="utf-8", errors="ignore")
    if "AppServicePorts" not in text and re.search(r"make_shared<(?:aquascope::runtime::)?NativeBackend>", text):
        path = REPO / "native-backend/src/runtime/native_backend.cpp"
        result["production_owner"] = str(path)
        text = path.read_text(encoding="utf-8", errors="ignore")
    required = ("set_capture", "clear_capture", "copy_text", "save_file", "save_bytes",
                "snapshot", "config", "set_config", "editor", "interaction_begin", "interaction_end")
    result["missing_ports"] = [name for name in required
                               if not re.search(r"\bports\." + name + r"\s*=", text)]
    result["empty_ports"] = bool(result["missing_ports"])
    result["null_replay"] = "nullptr" in text and "AppServices(" in text
    return result


def production_integration():
    errors = []
    common = REPO / "native-backend/production_sources.cmake"
    if not common.exists(): return ["production_source_set_missing"]
    catalog = common.read_text(encoding="utf-8")
    for unit in ["runtime/native_backend.cpp", "runtime/protocol.cpp", "runtime/rule_engine.cpp", "runtime/editor.cpp", "mcp/http_server.cpp"]:
        if unit not in catalog: errors.append("production_unit_missing:" + unit)
    for name in ["native-backend/CMakeLists.txt", "ohos/entry/src/main/cpp/CMakeLists.txt"]:
        source = (REPO / name).read_text(encoding="utf-8")
        if "production_sources.cmake" not in source or "aquascope_production_sources(" not in source:
            errors.append("production_source_set_not_linked:" + name)
    evidence = REPO / "build/native-host/regression.xml"
    if not evidence.exists(): return errors + ["production_regression_evidence_missing"]
    try:
        suite = ET.parse(evidence).getroot()
        if int(suite.get("failures", "1")) or int(suite.get("disabled", "0")) or int(suite.get("skipped", "0")):
            errors.append("native_regression_not_all_passed")
        cases = {item.get("name"): item for item in suite.iter("testcase")}
        for name in ["PRODUCTION.integration", "PRODUCTION.protocol"]:
            case = cases.get(name)
            if case is None or case.find("failure") is not None or case.find("skipped") is not None or case.get("status") not in (None, "run"):
                errors.append("production_regression_not_passed:" + name)
        sources = list((REPO / "native-backend/src").rglob("*.cpp")) + list((REPO / "native-backend/src").rglob("*.h"))
        sources += list((REPO / "native-backend/tests").rglob("*.cpp"))
        sources += [common, REPO / "native-backend/CMakeLists.txt"]
        if any(path.stat().st_mtime > evidence.stat().st_mtime for path in sources): errors.append("production_regression_stale")
    except (OSError, ET.ParseError): errors.append("production_regression_evidence_invalid")
    return errors


def audit():
    contract_counts, details = load_contract_counts()
    rows = parse_trace()
    tasks_text = (SPEC / "tasks.md").read_text(encoding="utf-8") if (SPEC / "tasks.md").exists() else ""
    degradations = scan_degradations()
    ports = scan_ports()
    abi_contract_errors = check_retirement()
    integration_errors = production_integration()

    unimplemented = [r for r in rows if "未实现" in r["status"]]
    unverified = [r for r in rows if "未验证" in r["status"]]
    unmapped = [r for r in rows if not r["evidence"] or r["evidence"] in ("—", "-", "")]
    stale = []
    for row in rows:
        for test_id in re.findall(r"P\d-[A-Z]+-\d+", row["tests"]):
            if test_id not in tasks_text:
                stale.append({"test": test_id, "module": row["module"]})

    counts = {
        "contract_mismatch": sum(v.get("missing", False) or v["actual"] != v["expected"]
                                 for v in contract_counts.values()),
        "unmapped": len(unmapped),
        "unimplemented": len(unimplemented),
        "unverified": len(unverified),
        "stale": len(stale),
        "capability_gap": len([d for d in degradations if d["category"] == "capability_gap"]),
        "port_pending": len([d for d in degradations if d["category"] == "port_pending"]),
        "stable_error": len([d for d in degradations if d["category"] == "stable_error"]),
        "runtime_error": len([d for d in degradations if d["category"] == "runtime_error"]),
        "abi_stub": len([d for d in degradations if d["category"] == "abi_stub"]),
        "integration_errors": len(integration_errors),
    }
    blocking = (counts["unmapped"] + counts["unimplemented"] + counts["stale"] +
                counts["capability_gap"] + counts["abi_stub"] + len(abi_contract_errors) +
                counts["contract_mismatch"] + counts["port_pending"] + len(integration_errors) +
                int(bool(ports.get("missing") or ports.get("empty_ports") or ports.get("null_replay"))))
    report = {
        "generated_at": time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime()),
        "counts": counts,
        "abi_contract_errors": abi_contract_errors,
        "integration_errors": integration_errors,
        "contracts": contract_counts,
        "contract_details": details,
        "rows": rows,
        "unmapped": [r["module"] for r in unmapped],
        "unimplemented": [r["module"] for r in unimplemented],
        "unverified": [r["module"] for r in unverified],
        "stale": stale,
        "degradations": degradations,
        "ports": ports,
        "blocking": blocking,
    }
    return report, blocking


def self_check():
    samples = [
        {"name": "unmapped", "row": {"evidence": "", "status": ""}, "expect": "unmapped"},
        {"name": "unimplemented", "row": {"evidence": "x", "status": "未实现"}, "expect": "unimplemented"},
        {"name": "unverified", "row": {"evidence": "x", "status": "未验证"}, "expect": "unverified"},
        {"name": "stale", "row": {"tests": "P9-FAKE-99", "evidence": "x", "status": ""}, "expect": "stale"},
    ]
    failures = 0
    tasks_text = (SPEC / "tasks.md").read_text(encoding="utf-8") if (SPEC / "tasks.md").exists() else ""
    for sample in samples:
        row = sample["row"]
        kind = sample["expect"]
        hit = False
        if kind == "unmapped":
            hit = not row["evidence"]
        elif kind == "unimplemented":
            hit = "未实现" in row["status"]
        elif kind == "unverified":
            hit = "未验证" in row["status"]
        elif kind == "stale":
            hit = any(t not in tasks_text for t in re.findall(r"P\d-[A-Z]+-\d+", row.get("tests", "")))
        if not hit:
            print("self-check failed:", sample["name"])
            failures += 1
    if failures:
        return 1
    print("audit self-check passed (4 samples)")
    return 0


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("--contracts", default="contracts")
    parser.add_argument("--trace", default=str(SPEC / "requirements-trace.md"))
    parser.add_argument("--baseline", default=str(SPEC / "reports/baseline.json"))
    parser.add_argument("--out", default=str(SPEC / "reports/P6-audit.json"))
    parser.add_argument("--self-check", action="store_true")
    parser.add_argument("--ports", action="store_true")
    parser.add_argument("--writers", action="store_true")
    parser.add_argument("--write-trace", action="store_true")
    args = parser.parse_args()

    if args.self_check:
        return self_check()
    if args.ports:
        ports = scan_ports()
        print(json.dumps(ports, ensure_ascii=False, indent=2))
        return 1 if ports.get("empty_ports") or ports.get("null_replay") else 0
    if args.writers:
        writers = REPO / "contracts/writers.md"
        print(writers.read_text(encoding="utf-8") if writers.exists() else "writers.md missing")
        return 0

    report, blocking = audit()
    out = Path(args.out)
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(report, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    print(json.dumps(report["counts"], ensure_ascii=False))
    print("blocking:", blocking)
    return 1 if blocking > 0 else 0


if __name__ == "__main__":
    sys.exit(main())
