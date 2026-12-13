"""Assert the DevEco/OpenHarmony SDK version used by this repository.

Reads only <sdk>/default/openharmony/ets/oh-uni-package.json (older layouts with
<sdk>/ets/oh-uni-package.json are also accepted). Never reads signing files.

Exit codes: 0 match / allowed mismatch, 1 mismatch, 2 SDK metadata missing.
"""
import argparse
import json
import sys
from pathlib import Path

EXPECTED = {
    'apiVersion': '26',
    'platformVersion': '26.0.0',
    'version': '26.0.0.105',
    'releaseType': 'Release',
}


def metadata_path(sdk_root: Path) -> Path:
    candidates = [
        sdk_root / 'default' / 'openharmony' / 'ets' / 'oh-uni-package.json',
        sdk_root / 'ets' / 'oh-uni-package.json',
    ]
    for candidate in candidates:
        if candidate.is_file():
            return candidate
    return candidates[0]


def read_metadata(sdk_root: Path) -> dict:
    path = metadata_path(sdk_root)
    data = json.loads(path.read_text(encoding='utf-8-sig'))
    return {
        'path': str(path),
        'apiVersion': str(data.get('apiVersion', '')),
        'platformVersion': str(data.get('platformVersion', '')),
        'version': str(data.get('version', '')),
        'releaseType': str(data.get('releaseType', '')),
    }


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--sdk-root', required=True)
    parser.add_argument('--allow-mismatch', action='store_true',
                        help='record a mismatch but exit 0; CI must not use '
                             'this for release evidence')
    parser.add_argument('--json', action='store_true')
    args = parser.parse_args()
    root = Path(args.sdk_root)
    try:
        actual = read_metadata(root)
    except (OSError, ValueError) as exc:
        print(f'SDK metadata unavailable under {root}: {exc}', file=sys.stderr)
        return 2
    mismatches = {key: {'expected': value, 'actual': actual[key]}
                  for key, value in EXPECTED.items()
                  if actual.get(key) != value}
    result = {'sdk': actual, 'expected': EXPECTED,
             'match': not mismatches, 'mismatches': mismatches,
             'allowed': bool(mismatches and args.allow_mismatch)}
    if args.json:
        print(json.dumps(result, ensure_ascii=False, indent=2))
    else:
        print(f"SDK apiVersion={actual['apiVersion']} "
              f"platformVersion={actual['platformVersion']} "
              f"version={actual['version']} "
              f"releaseType={actual['releaseType']}")
        for key, diff in mismatches.items():
            print(f"SDK mismatch {key}: expected {diff['expected']}, "
                  f"actual {diff['actual']}", file=sys.stderr)
    if mismatches and not args.allow_mismatch:
        print('Pass -AllowSdkMismatch / --allow-mismatch only for local '
              'exploration; release evidence requires the recorded SDK.',
              file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
