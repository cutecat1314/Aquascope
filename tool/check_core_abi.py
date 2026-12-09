"""Validate the explicit legacy ABI retirement, including consumer references."""
import json
from pathlib import Path
import re

REPO = Path(__file__).resolve().parent.parent


def check_retirement(root=REPO):
    errors = []
    try:
        contract = json.loads((root / "contracts/core-abi.json").read_text(encoding="utf-8"))
        header = (root / "native-backend/include/aquascope_core.h").read_text(encoding="utf-8")
    except (OSError, ValueError) as exc:
        return [f"retirement contract unreadable: {exc}"]
    for key, value in {"status": "retired", "retiredMajor": 1,
                       "diagnosticMajor": 2, "capabilities": 0}.items():
        if contract.get(key) != value:
            errors.append(f"invalid retirement field: {key}")
    if contract.get("error") != {"code": -12, "message": "abi_retired"}:
        errors.append("invalid retirement error")
    for pattern in (r"#define PP_CORE_ABI_RETIRED 1u", r"#define PP_ABI_MAJOR 2u",
                    r"PP_E_ABI_RETIRED\s*=\s*-12"):
        if not re.search(pattern, header):
            errors.append("missing public retirement/version declaration")
    declared = set(re.findall(r"\b(pp_\w+)\s*\(", header))
    listed = set(contract.get("retiredOperations", []) + contract.get("diagnostics", []))
    if declared != listed or len(declared) != 24:
        errors.append("retirement manifest does not cover all 24 core exports")
    for relative in contract.get("replacement", {}).values():
        if not (root / relative).is_file():
            errors.append(f"replacement missing: {relative}")
    # A new production consumer makes retirement invalid and blocks P6.
    # Also catch dynamic lookup strings (FFI/dlsym), not only direct calls.
    pattern = re.compile(r"\b(?:" + "|".join(sorted(declared)) + r")\b")
    for directory in ("ohos/entry/src", "native-backend/src", "native-backend/tools"):
        for path in (root / directory).rglob("*"):
            if not path.is_file() or path.suffix not in (".cpp", ".cc", ".c", ".h", ".ets"):
                continue
            if path == root / "native-backend/src/core/core.cpp":
                continue
            text = path.read_text(encoding="utf-8", errors="replace")
            if pattern.search(text):
                errors.append(f"retired ABI consumer: {path.relative_to(root).as_posix()}")
    return errors


if __name__ == "__main__":
    problems = check_retirement()
    print("\n".join(problems) if problems else "Core ABI retirement contract passed; no production consumers")
    raise SystemExit(bool(problems))
