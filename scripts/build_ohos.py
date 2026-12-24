#!/usr/bin/env python3
"""Pure-native HarmonyOS HAP builder for Aquascope.

No Dart/Flutter tooling is used: builds the Go mihomo core (libmeta.so) with
scripts/build_native.py, runs hvigor assembleHap through the DevEco SDK, and
verifies the unsigned HAP contains the native bridge, core, compiled ArkTS and
bundled data assets without any debug signing profile or legacy Flutter files.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
HAP_OUT_DIR = ROOT / "build" / "ohos" / "hap"
SOURCE_HAP_DIR = ROOT / "ohos" / "entry" / "build" / "default" / "outputs" / "default"

REQUIRED_ENTRIES = (
    "module.json",
    "ets/modules.abc",
    "libs/arm64-v8a/libentry.so",
    "libs/arm64-v8a/libmeta.so",
    "resources/rawfile/geoip.metadb",
    "resources/rawfile/GeoSite.dat",
    "resources/rawfile/ASN.mmdb",
    "resources/rawfile/BundleMRS.7z",
    "resources/rawfile/zash.zip",
)
SIGNATURE_MARKERS = {
    "developer-id": b"developer-id",
    "device-ids": b"device-ids",
    "development-certificate": b"development-certificate",
    "debug-profile": b'"type":"debug"',
    "META-INF": b"META-INF",
}
FORBIDDEN_ENTRY = re.compile(
    r"(^|/)(flutter_assets|libflutter[^/]*|libdart[^/]*|libapp\.so|libcode_forge\.so|"
    r"kernel_blob\.bin|vm_snapshot[^/]*|isolate_snapshot[^/]*|libaquascope_core\.so|"
    r"libfastdev_quickjs_runtime\.so|libaquascope_zstd\.so)$|\.dart$",
    re.I,
)


def rel(path: Path) -> str:
    try:
        return path.resolve().relative_to(ROOT).as_posix()
    except ValueError:
        return path.name


def read_version() -> tuple[str, int]:
    text = (ROOT / "ohos" / "AppScope" / "app.json5").read_text(encoding="utf-8")
    name_match = re.search(r'"versionName"\s*:\s*"([^"]+)"', text)
    code_match = re.search(r'"versionCode"\s*:\s*(\d+)', text)
    if not name_match or not code_match:
        raise SystemExit("Cannot read versionName/versionCode from AppScope/app.json5")
    return name_match.group(1), int(code_match.group(1))


def resolve_sdk_root(explicit: str | None = None) -> Path:
    if explicit:
        return Path(explicit)
    env = os.environ.get("DEVECO_SDK_HOME", "").strip()
    if env:
        return Path(env)
    local = ROOT / "ohos" / "local.properties"
    if local.is_file():
        match = re.search(r"^hwsdk\.dir=(.+)$", local.read_text(encoding="utf-8"), re.M)
        if match:
            return Path(match.group(1).strip().replace("\\\\", "\\"))
    raise SystemExit("Set DEVECO_SDK_HOME or configure ohos/local.properties hwsdk.dir")


def resolve_tool(name: str, candidates: list[Path | None]) -> str:
    for candidate in candidates:
        if candidate and candidate.is_file():
            return str(candidate)
    found = shutil.which(name)
    if found:
        return found
    raise SystemExit(f"Required build tool not found: {name}")


def ensure_ohpm_dependency(sdk: Path) -> None:
    """Installs the local libentry.so NAPI type package when oh_modules is fresh."""
    if (ROOT / "ohos" / "entry" / "oh_modules" / "libentry.so").exists():
        return
    studio = sdk.parent
    ohpm = shutil.which("ohpm")
    if ohpm is None:
        for candidate in (
            studio / "tools" / "ohpm" / "bin" / "ohpm.bat",
            studio / "tools" / "ohpm" / "bin" / "ohpm",
        ):
            if candidate.is_file():
                ohpm = str(candidate)
                break
    if ohpm is None:
        print("Warning: ohpm not found; hvigor will resolve local dependencies", flush=True)
        return
    env = os.environ.copy()
    env["DEVECO_SDK_HOME"] = str(sdk)
    try:
        subprocess.run([ohpm, "install", "--all"], cwd=ROOT / "ohos", env=env, check=True)
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"ohpm install failed with exit code {error.returncode}") from None


def run_hvigor(sdk: Path, configuration: str) -> None:
    studio = sdk.parent
    node = resolve_tool(
        "node",
        [studio / "tools" / "node" / "node.exe", studio / "tools" / "node" / "node"],
    )
    hvigor = resolve_tool(
        "hvigorw.js",
        [studio / "tools" / "hvigor" / "bin" / "hvigorw.js"],
    )
    env = os.environ.copy()
    env["DEVECO_SDK_HOME"] = str(sdk)
    if not env.get("JAVA_HOME"):
        java_home = studio / "jbr"
        if java_home.is_dir():
            env["JAVA_HOME"] = str(java_home)
    args = [
        node,
        hvigor,
        "--mode",
        "module",
        "-p",
        "product=default",
        "-p",
        f"buildMode={'release' if configuration == 'Release' else 'debug'}",
        "assembleHap",
        "--no-daemon",
    ]
    print(f"Running hvigor assembleHap ({configuration})", flush=True)
    try:
        subprocess.run(args, cwd=ROOT / "ohos", env=env, check=True)
    except subprocess.CalledProcessError as error:
        raise SystemExit(f"hvigor assembleHap failed with exit code {error.returncode}") from None


def verify_unsigned_hap(hap: Path) -> None:
    if not hap.is_file():
        raise SystemExit(f"Missing HAP: {rel(hap)}")
    raw = hap.read_bytes()
    leaked = [label for label, marker in SIGNATURE_MARKERS.items() if marker in raw]
    if leaked:
        raise SystemExit(f"HAP contains signing markers: {', '.join(leaked)}")
    with ZipFile(hap) as package:
        names = set(package.namelist())
        missing = [name for name in REQUIRED_ENTRIES if name not in names]
        if missing:
            raise SystemExit(f"HAP is missing required entries: {', '.join(missing)}")
        forbidden = sorted(name for name in names if FORBIDDEN_ENTRY.search(name))
        if forbidden:
            raise SystemExit(f"HAP contains forbidden legacy entries: {forbidden[:5]}")
        for so_name in sorted(n for n in names if n.startswith("libs/") and n.endswith(".so")):
            header = package.read(so_name)[:64]
            if len(header) < 20 or header[:6] != b"\x7fELF\x02\x01":
                raise SystemExit(f"{so_name}: not an ELF64 little-endian shared object")
            machine = int.from_bytes(header[18:20], "little")
            if machine != 183:
                raise SystemExit(f"{so_name}: not AArch64 (e_machine={machine})")
        module = json.loads(package.read("module.json").decode("utf-8"))
        if "module" not in module or "app" not in module:
            raise SystemExit("module.json lacks module/app metadata")
        napi_libs = [
            name for name in names
            if name.startswith("libs/arm64-v8a/") and name.endswith(".so")
            and ("napi" in name.lower() or name.endswith("/libentry.so"))
        ]
        if not napi_libs:
            raise SystemExit("HAP lacks a NAPI native library")


def patch_app_version(new_code: int | None, new_name: str | None) -> tuple[Path, str] | None:
    if new_code is None and new_name is None:
        return None
    path = ROOT / "ohos" / "AppScope" / "app.json5"
    original = path.read_text(encoding="utf-8")
    updated = original
    if new_code is not None:
        if new_code <= 0:
            raise SystemExit("--version-code must be positive")
        updated, count = re.subn(r'("versionCode"\s*:\s*)\d+', rf"\g<1>{new_code}", updated, count=1)
        if count != 1:
            raise SystemExit("Cannot patch versionCode in AppScope/app.json5")
    if new_name is not None:
        if not re.fullmatch(r"[0-9A-Za-z._-]+", new_name):
            raise SystemExit("Invalid --version-name")
        updated, count = re.subn(r'("versionName"\s*:\s*)"[^"]*"', rf'\g<1>"{new_name}"', updated, count=1)
        if count != 1:
            raise SystemExit("Cannot patch versionName in AppScope/app.json5")
    path.write_text(updated, encoding="utf-8")
    return path, original


ACL_PERMISSION_NAMES = (
    "ohos.permission.KEEP_BACKGROUND_RUNNING_SYSTEM",
    "ohos.permission.READ_PASTEBOARD",
)


def _remove_json5_permission_object(text: str, name: str) -> str:
    """Removes one requestPermissions object by name, preserving valid JSON5."""
    marker = f'"name": "{name}"'
    index = text.find(marker)
    if index < 0:
        return text
    start = text.rfind("{", 0, index)
    if start < 0:
        return text

    depth = 0
    in_string = False
    escaped = False
    end = -1
    for pos in range(start, len(text)):
        ch = text[pos]
        if in_string:
            if escaped:
                escaped = False
            elif ch == "\\":
                escaped = True
            elif ch == '"':
                in_string = False
            continue
        if ch == '"':
            in_string = True
        elif ch == "{":
            depth += 1
        elif ch == "}":
            depth -= 1
            if depth == 0:
                end = pos + 1
                break
    if end < 0:
        raise SystemExit(f"Cannot parse permission object for {name}")

    after = end
    while after < len(text) and text[after] in " \t\r\n":
        after += 1
    if after < len(text) and text[after] == ",":
        after += 1
    else:
        before = start - 1
        while before >= 0 and text[before] in " \t\r\n":
            before -= 1
        if before >= 0 and text[before] == ",":
            start = before
    return text[:start] + text[after:]


def strip_acl_permissions(path: Path) -> str:
    """Temporarily removes ACL permissions the local debug profile cannot grant.

    The source manifest keeps the release-correct ACL declarations; this helper is
    only used by explicit local-device builds and the caller restores the file in
    a finally block.
    """
    original = path.read_text(encoding="utf-8")
    updated = original
    for name in ACL_PERMISSION_NAMES:
        updated = _remove_json5_permission_object(updated, name)
    updated = re.sub(r",(\s*\])", r"\1", updated)
    if updated == original:
        raise SystemExit("ACL permission strip made no change; check module.json5")
    path.write_text(updated, encoding="utf-8")
    return original


def main() -> int:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--configuration", choices=("Debug", "Release"), default="Release")
    parser.add_argument("--debug", action="store_true", help="Build Debug HAP instead of Release")
    parser.add_argument("--release", action="store_true", help="Build Release HAP")
    parser.add_argument("--skip-native", action="store_true", help="Skip libmeta.so rebuild")
    parser.add_argument("--native-only", action="store_true", help="Build Go core only")
    parser.add_argument("--version-code", type=int, default=None)
    parser.add_argument("--version-name", default=None)
    parser.add_argument("--no-copy", action="store_true", help="Do not copy HAP to build/ohos/hap")
    parser.add_argument("--strip-acl-permissions", action="store_true",
                        help="Temporarily remove ACL permissions unsupported by the local debug profile")
    args = parser.parse_args()

    configuration = args.configuration
    if args.release:
        configuration = "Release"
    elif args.debug:
        configuration = "Debug"

    if not args.skip_native:
        print("Building native Go core (libmeta.so)", flush=True)
        subprocess.run([sys.executable, str(ROOT / "scripts" / "build_native.py")], cwd=ROOT, check=True)
    if args.native_only:
        print("Native core build complete (--native-only)", flush=True)
        return 0

    sdk = resolve_sdk_root()
    version_name, version_code = read_version()
    patched = patch_app_version(args.version_code, args.version_name)
    acl_path = ROOT / "ohos" / "entry" / "src" / "main" / "module.json5"
    acl_backup = strip_acl_permissions(acl_path) if args.strip_acl_permissions else None
    try:
        if patched is not None:
            version_name, version_code = read_version()
        ensure_ohpm_dependency(sdk)
        run_hvigor(sdk, configuration)
    finally:
        if acl_backup is not None:
            acl_path.write_text(acl_backup, encoding="utf-8")
        if patched is not None:
            path, original = patched
            path.write_text(original, encoding="utf-8")

    unsigned = SOURCE_HAP_DIR / "entry-default-unsigned.hap"
    verify_unsigned_hap(unsigned)
    target = HAP_OUT_DIR / f"aquascope-{version_name}-ohos-vc{version_code}-unsigned.hap"
    if not args.no_copy:
        HAP_OUT_DIR.mkdir(parents=True, exist_ok=True)
        shutil.copy2(unsigned, target)
        digest = hashlib.sha256(target.read_bytes()).hexdigest()
        (target.with_name(target.name + ".sha256")).write_text(
            f"{digest}  {target.name}\n", encoding="utf-8"
        )
        verify_unsigned_hap(target)
        print(f"Built unsigned HAP: {rel(target)} ({target.stat().st_size} bytes)", flush=True)
        print(f"SHA256: {digest}  {target.name}", flush=True)
    else:
        print(f"Built unsigned HAP: {rel(unsigned)} ({unsigned.stat().st_size} bytes)", flush=True)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
