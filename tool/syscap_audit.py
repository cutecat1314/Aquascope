"""Audit SystemCapability coverage of the ArkTS sources per device type.

Every OpenHarmony `.d.ts` declaration carries `@syscap`, and the SDK ships the
per-device-type capability sets under `ets/api/device-define/<type>.json`. This
tool resolves the symbols the application actually calls, takes the `@syscap` of
those declarations, and reports which of them each device type lacks.

`@hms.*` modules are reported separately: HMS capabilities are provided by HMS
Core and are not part of the OpenHarmony device capability lists, so a missing
entry there is not a device gap.

Usage:
  python tool/syscap_audit.py --sdk-root "$DEVECO_SDK_HOME"
  python tool/syscap_audit.py --sdk-root ... --device-type default --device-type 2in1 --json

Exit codes: 0 every requested device covers all used capabilities / 1 at least one
gap / 2 SDK or source missing.
"""
from __future__ import annotations

import argparse
import json
import re
import sys
from pathlib import Path

sys.path.insert(0, str(Path(__file__).resolve().parent))
from api_compat_scan import SdkIndex, parse_imports  # noqa: E402

CALL_RE = re.compile(r'\b([A-Za-z_$][\w$]*)\.([A-Za-z_$][\w$]*)\s*\(')
ENUM_RE = re.compile(r'\b([A-Z][A-Za-z0-9_]*)\.([A-Z][A-Z0-9_]*)(?![A-Za-z0-9_])')


def used_capabilities(sdk: SdkIndex,
                      source_root: Path) -> tuple[dict[str, set[str]], dict[str, set[str]]]:
    """Return (openharmony caps, hms caps), each mapped to its call sites."""
    caps: dict[str, set[str]] = {}
    hms: dict[str, set[str]] = {}

    def record(capability: str, site: str, module: str) -> None:
        target = hms if module.startswith('@hms.') else caps
        target.setdefault(capability, set()).add(site)

    for path in sorted(source_root.rglob('*.ets')):
        text = path.read_text(encoding='utf-8', errors='replace')
        named, namespaces, dynamic = parse_imports(text)
        lines = text.splitlines()
        rel = path.as_posix()
        resolved_named: dict[str, str] = {}
        for local, (module, original) in named.items():
            resolved = sdk.resolve_symbol(module, original)
            if not resolved:
                continue
            resolved_named[local] = resolved[0]
            for capability in sdk.syscaps_of_symbol(resolved[0], original):
                record(capability, rel, resolved[0])
        resolved_ns: dict[str, str] = {}
        for local, module in namespaces.items():
            resolved_module = sdk.namespace_module(module, local)
            if resolved_module:
                resolved_ns[local] = resolved_module
        for index, line in enumerate(lines, 1):
            for receiver, member in CALL_RE.findall(line):
                site = f'{rel}:{index}'
                module = resolved_ns.get(receiver) or resolved_named.get(receiver)
                if module:
                    for capability in sdk.syscaps_of_member(module, member):
                        record(capability, site, module)
                    continue
                for module in dynamic:
                    for capability in sdk.syscaps_of_member(module, member):
                        record(capability, site, module)
            for enum_name, enum_member in set(ENUM_RE.findall(line)):
                owner = sdk.enum_owner(enum_name)
                if not owner:
                    continue
                module, decls = owner
                for capability in decls.member_syscaps.get(
                        f'{enum_name}.{enum_member}', set()):
                    record(capability, f'{rel}:{index}', module)
    return caps, hms


def device_sets(sdk_root: Path) -> dict[str, set[str]]:
    directory = sdk_root / 'default/openharmony/ets/api/device-define'
    sets: dict[str, set[str]] = {}
    if not directory.is_dir():
        return sets
    for path in sorted(directory.glob('*.json')):
        data = json.loads(path.read_text(encoding='utf-8-sig'))
        sets[path.stem] = set(data.get('SysCaps') or [])
    return sets


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--sdk-root', required=True)
    parser.add_argument('--source-root', default='ohos/entry/src/main/ets')
    parser.add_argument('--device-type', action='append',
                        help='device-define name; repeatable. Default: every set '
                             'the SDK ships')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()

    sdk_root = Path(args.sdk_root)
    source_root = Path(args.source_root)
    if not source_root.is_dir():
        print(f'Source root missing: {source_root}', file=sys.stderr)
        return 2
    sdk = SdkIndex(sdk_root)
    caps, hms = used_capabilities(sdk, source_root)
    sets = device_sets(sdk_root)
    if not sets:
        print(f'No device-define/*.json under {sdk_root}', file=sys.stderr)
        return 2
    devices = args.device_type or sorted(sets)
    payload = {
        'capabilities': {cap: sorted(sites) for cap, sites in sorted(caps.items())},
        'hmsCapabilities': {cap: sorted(sites) for cap, sites in sorted(hms.items())},
        'devices': {},
    }
    failed = False
    for device in devices:
        if device not in sets:
            print(f'Unknown device type: {device}', file=sys.stderr)
            return 2
        missing = sorted(set(caps) - sets[device])
        payload['devices'][device] = {
            'declared': len(sets[device]),
            'used': len(caps),
            'missing': missing,
            'missingFrom': {cap: sorted(caps[cap]) for cap in missing},
        }
        failed = failed or bool(missing)

    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 1 if failed else 0

    print(f'{len(caps)} OpenHarmony capabilities used at call sites, '
          f'{len(hms)} HMS capabilities (not in device lists)')
    for device in devices:
        info = payload['devices'][device]
        status = 'OK' if not info['missing'] else f"MISSING {len(info['missing'])}"
        print(f"\n== {device}: {status} (device declares {info['declared']})")
        for cap in info['missing']:
            print(f"   {cap}")
            for site in info['missingFrom'][cap]:
                print(f"      {site}")
    return 1 if failed else 0


if __name__ == '__main__':
    raise SystemExit(main())
