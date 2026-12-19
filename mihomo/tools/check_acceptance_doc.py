#!/usr/bin/env python3
"""Check that every evidence path referenced by the device acceptance record exists.

The acceptance record (mihomo/docs/DEVICE-ACCEPTANCE-20261217.md) is only useful
if a later reviewer can open the file it cites. Device evidence lives under
mihomo/build/device-evidence/ (git-ignored), so this check runs locally where the
evidence exists; CI cannot run it.

Exit codes: 0 all references found, 1 missing/invalid references.
"""
from __future__ import annotations

import glob
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
DOC = ROOT / "mihomo" / "docs" / "DEVICE-ACCEPTANCE-20261217.md"
PATTERN = re.compile(r"`([^`]*device-evidence[^`]*)`")
SKIP_SUFFIXES = (".md",)


def refs() -> list[str]:
    text = DOC.read_text(encoding="utf-8")
    seen: list[str] = []
    for m in PATTERN.finditer(text):
        ref = m.group(1).strip().rstrip("/")
        if ref and ref not in seen and "<" not in ref and "…" not in ref:
            seen.append(ref)
    return seen


def main() -> int:
    if not DOC.exists():
        print(f"ACCEPTANCE_DOC_MISSING {DOC}")
        return 1
    missing: list[str] = []
    wildcards: list[str] = []
    found = 0
    for ref in refs():
        base = ref[:-1] if ref.endswith("/") else ref
        candidates = [ROOT / base, ROOT / "mihomo" / base]
        if "*" in base:
            matches: list[str] = []
            for root in (ROOT, ROOT / "mihomo"):
                matches.extend(glob.glob(str(root / base)))
            if matches:
                wildcards.append(ref)
                found += len(matches)
            else:
                missing.append(ref)
            continue
        if any(p.exists() for p in candidates):
            found += 1
        else:
            missing.append(ref)
    print(f"ACCEPTANCE_REFS refs={len(refs())} found={found} wildcards={len(wildcards)}")
    for ref in missing:
        print(f"  MISSING {ref}")
    if missing:
        print("ACCEPTANCE_DOC_FAIL")
        return 1
    print("ACCEPTANCE_DOC_OK")
    return 0


if __name__ == "__main__":
    sys.exit(main())
