"""Report which devices a built HAP can be installed on.

Reads only package metadata: `module.json`, the `libs/` entries and whether a
`META-INF` signature block exists. Certificate and profile contents are never
read or printed.

Usage:
  python tool/hap_install_profile.py build/native-delivery/Release/entry-default-signed.hap
  python tool/hap_install_profile.py <hap> --device-api 26 --device-type phone --abi arm64-v8a
  python tool/hap_install_profile.py <hap> --json

Exit codes: 0 the package passes the requested gates / 1 at least one gate fails /
2 the HAP is unreadable.
"""
from __future__ import annotations

import argparse
import json
import struct
import sys
import zipfile
from pathlib import Path

SIGNATURE_SUFFIXES = ('.RSA', '.SF', '.DSA', '.EC')


def decode_api(encoded: int | None) -> int | None:
    """Decode an encoded version (60000020) to its API level (20)."""
    if not isinstance(encoded, int):
        return None
    return encoded % 1000


def signature_block_bytes(path: Path) -> int:
    """Size of the HAP signing block, which sits before the central directory."""
    with zipfile.ZipFile(path) as archive:
        if not archive.infolist():
            return 0
        end = max(info.header_offset + 30 + len(info.filename.encode())
                  + len(info.extra) + info.compress_size
                  for info in archive.infolist())
    data = path.read_bytes()
    index = data.rfind(b'PK\x05\x06')
    if index < 0:
        return 0
    central_offset = struct.unpack('<I', data[index + 16:index + 20])[0]
    return max(0, central_offset - end)


def read_hap(path: Path) -> dict:
    block = signature_block_bytes(path)
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        try:
            module = json.loads(archive.read('module.json').decode('utf-8'))
        except KeyError:
            raise SystemExit(f'{path}: module.json missing; not a stage-model HAP')
        app = module.get('app', {})
        mod = module.get('module', {})
        libs = [name for name in names if name.startswith('libs/')]
        signatures = [name for name in names
                      if name.upper().startswith('META-INF/')
                      and name.upper().endswith(SIGNATURE_SUFFIXES)]
    abis = sorted({name.split('/')[1] for name in libs if name.count('/') >= 2})
    signed = bool(signatures) or block > 0
    return {
        'hap': str(path),
        'sizeBytes': path.stat().st_size,
        'bundleName': app.get('bundleName'),
        'versionCode': app.get('versionCode'),
        'versionName': app.get('versionName'),
        'minAPIVersion': app.get('minAPIVersion'),
        'minApiLevel': decode_api(app.get('minAPIVersion')),
        'targetAPIVersion': app.get('targetAPIVersion'),
        'targetApiLevel': decode_api(app.get('targetAPIVersion')),
        'compileSdkVersion': app.get('compileSdkVersion'),
        'apiReleaseType': app.get('apiReleaseType'),
        'debug': app.get('debug'),
        'deviceTypes': mod.get('deviceTypes') or app.get('deviceTypes') or [],
        'abis': abis,
        'nativeLibs': sorted(libs),
        'signed': signed,
        'signBlockBytes': block,
        'signatureFiles': sorted(signatures),
    }


def gates(profile: dict, device_api: int | None, device_type: str | None,
          abi: str | None) -> list[dict]:
    result: list[dict] = []
    minimum = profile.get('minApiLevel')
    if device_api is not None and isinstance(minimum, int):
        result.append({
            'gate': 'minAPIVersion',
            'pass': minimum <= device_api,
            'detail': f'package min API {minimum} ({profile.get("minAPIVersion")}), '
                      f'device API {device_api}',
        })
    if device_type:
        types = profile.get('deviceTypes') or []
        result.append({
            'gate': 'deviceTypes',
            'pass': device_type in types,
            'detail': f'device type {device_type} vs {types}',
        })
    if abi:
        result.append({
            'gate': 'abi',
            'pass': abi in (profile.get('abis') or []),
            'detail': f'abi {abi} vs {profile.get("abis")}',
        })
    block = profile.get('signBlockBytes') or 0
    if block:
        detail = f'signing block {block} bytes before the central directory'
    elif profile.get('signatureFiles'):
        detail = f"{len(profile['signatureFiles'])} META-INF signature entries"
    else:
        detail = 'unsigned; hdc/AppGallery will reject it'
    result.append({'gate': 'signature', 'pass': bool(profile.get('signed')),
                   'detail': detail})
    return result


def warnings(profile: dict) -> list[str]:
    notes: list[str] = []
    release_type = (profile.get('apiReleaseType') or '').lower()
    if release_type.startswith('beta'):
        notes.append(f"compile SDK release type is {profile['apiReleaseType']}; "
                     'AppGallery release requires a Release-type SDK build')
    if profile.get('debug'):
        notes.append('package is marked debug=true')
    if not profile.get('signed'):
        notes.append('package is unsigned')
    return notes


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('hap', nargs='+')
    parser.add_argument('--device-api', type=int)
    parser.add_argument('--device-type')
    parser.add_argument('--abi')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()

    payload = []
    failed = False
    for raw in args.hap:
        path = Path(raw)
        if not path.is_file():
            print(f'missing HAP: {path}', file=sys.stderr)
            return 2
        profile = read_hap(path)
        checks = gates(profile, args.device_api, args.device_type, args.abi)
        profile['gates'] = checks
        profile['warnings'] = warnings(profile)
        failed = failed or any(not check['pass'] for check in checks)
        payload.append(profile)

    if args.json:
        print(json.dumps(payload, ensure_ascii=False, indent=2))
        return 1 if failed else 0

    for profile in payload:
        print(f"== {profile['hap']}")
        print(f"   bundle {profile['bundleName']} versionCode={profile['versionCode']} "
              f"({profile['versionName']}) size={profile['sizeBytes']}")
        print(f"   api min={profile['minAPIVersion']} "
              f"target={profile['targetAPIVersion']} "
              f"compile={profile['compileSdkVersion']} "
              f"releaseType={profile['apiReleaseType']} debug={profile['debug']}")
        print(f"   deviceTypes {profile['deviceTypes']}")
        print(f"   abis {profile['abis']} nativeLibs={len(profile['nativeLibs'])}")
        print(f"   signed {profile['signed']} "
              f"(signing block {profile['signBlockBytes']} bytes, "
              f"{len(profile['signatureFiles'])} META-INF entries)")
        for check in profile['gates']:
            mark = 'PASS' if check['pass'] else 'FAIL'
            print(f"   [{mark}] {check['gate']}: {check['detail']}")
        for note in profile['warnings']:
            print(f"   note: {note}")
    return 1 if failed else 0


if __name__ == '__main__':
    raise SystemExit(main())
