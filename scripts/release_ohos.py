#!/usr/bin/env python3
"""Publish the Aquascope HarmonyOS unsigned HAP plus its .sha256 checksum.

Defaults to the newest unsigned HAP produced by scripts/build_ohos.py (or the
hvigor outputs directory). Signed HAPs and packages containing debug signing
profiles are rejected: external deliverables must remain unsigned.
"""
from __future__ import annotations

import argparse
import hashlib
from pathlib import Path
import re
import shutil
import sys
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "scripts"))
from build_ohos import (  # noqa: E402
    FORBIDDEN_ENTRY,
    HAP_OUT_DIR,
    REQUIRED_ENTRIES,
    ROOT as REPO_ROOT,
    SIGNATURE_MARKERS,
    read_version,
    rel,
    verify_unsigned_hap,
)


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open("rb") as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b""):
            digest.update(chunk)
    return digest.hexdigest()


def find_default_hap() -> Path:
    version_name, version_code = read_version()
    expected = HAP_OUT_DIR / f"aquascope-{version_name}-ohos-vc{version_code}-unsigned.hap"
    if expected.is_file():
        return expected
    candidates = sorted(HAP_OUT_DIR.glob("*-unsigned.hap"), key=lambda p: p.stat().st_mtime, reverse=True)
    if candidates:
        return candidates[0]
    source = REPO_ROOT / "ohos/entry/build/default/outputs/default/entry-default-unsigned.hap"
    if source.is_file():
        return source
    raise SystemExit("No unsigned HAP found; run scripts/build_ohos.py first")


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--hap", type=Path, default=None, help="Unsigned HAP to release")
    parser.add_argument("--out", type=Path, default=HAP_OUT_DIR, help="Output directory")
    args = parser.parse_args()

    hap = args.hap.resolve() if args.hap else find_default_hap().resolve()
    if not hap.is_file():
        raise SystemExit(f"Missing HAP: {hap.name}")
    if hap.name.endswith("-signed.hap"):
        raise SystemExit("Refusing signed HAP: external deliverables must be unsigned")
    raw = hap.read_bytes()
    leaked = [label for label, marker in SIGNATURE_MARKERS.items() if marker in raw]
    if leaked:
        raise SystemExit(f"Refusing HAP containing signing markers: {', '.join(leaked)}")
    verify_unsigned_hap(hap)

    version_name, version_code = read_version()
    out_dir = args.out if args.out.is_absolute() else ROOT / args.out
    out_dir.mkdir(parents=True, exist_ok=True)
    target = out_dir / f"aquascope-{version_name}-ohos-vc{version_code}-unsigned.hap"
    if target.resolve() != hap.resolve():
        shutil.copy2(hap, target)
    verify_unsigned_hap(target)
    digest = sha256_file(target)
    sha_path = target.with_name(target.name + ".sha256")
    sha_path.write_text(f"{digest}  {target.name}\n", encoding="utf-8")

    print(f"Release unsigned HAP: {rel(target)} ({target.stat().st_size} bytes)")
    print(f"Checksum: {rel(sha_path)}")
    print(f"{digest}  {target.name}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
