"""Record fingerprints of the built HAP and its native shared objects.

This is an evidence manifest for "which inputs produced these bytes", not a
claim of reproducible builds: timestamps, SDK and linker order can change the
hash. Output goes under build/ and is never used as a baseline comparison.

The eight required .so files and the bundled script engine are read from the
HAP that CI verifies, so a manifest cannot mix Debug intermediates into a
Release HAP (and vice versa). Intermediate .so files are only a fallback when
no HAP is available.

Exit codes: 0 complete manifest, 1 HAP or required libraries missing.
"""
import argparse
import hashlib
import io
import json
import platform
import sys
import zipfile
from datetime import datetime, timezone
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SDK_METADATA = [
    Path('default/openharmony/ets/oh-uni-package.json'),
    Path('ets/oh-uni-package.json'),
]
REQUIRED_LIBS = [
    'libaquascope_core.so',
    'libaquascope_zstd.so',
    'libc++_shared.so',
    'libfastdev_quickjs_runtime.so',
    'libmihomo.so',
    'libmihomo_napi.so',
    'libmihomo_mitm.so',
    'libmihomo_mitm_napi.so',
]
# Bundled rawfile artefacts must be fingerprinted with the same HAP, otherwise a
# manifest can describe a package whose goja engine differs from the sources.
REQUIRED_ASSETS = [
    'resources/rawfile/engine/libmihomo_script.so',
]
MODULE_CANDIDATES = [
    ROOT / 'ohos/entry/build/default/intermediates/merge_profile/default/module.json',
    ROOT / 'ohos/entry/build/default/intermediates/package/default/module.json',
]


def sha256_bytes(data: bytes) -> str:
    return hashlib.sha256(data).hexdigest()


def sha256_file(path: Path) -> str:
    digest = hashlib.sha256()
    with path.open('rb') as handle:
        for chunk in iter(lambda: handle.read(1024 * 1024), b''):
            digest.update(chunk)
    return digest.hexdigest()


def iso_from_mtime(path: Path) -> str:
    return datetime.fromtimestamp(path.stat().st_mtime,
                                  tz=timezone.utc).isoformat()


def normalize_module(data: dict, source: str) -> dict:
    app = data.get('app', {})
    module = data.get('module', {})
    return {
        'source': source,
        'minAPIVersion': app.get('minAPIVersion',
                                 module.get('minAPIVersion')),
        'targetAPIVersion': app.get('targetAPIVersion',
                                    module.get('targetAPIVersion')),
        'compileSdkVersion': app.get('compileSdkVersion',
                                     module.get('compileSdkVersion')),
        'apiReleaseType': app.get('apiReleaseType'),
        'buildMode': app.get('buildMode'),
    }


def module_from_hap(hap: Path):
    try:
        with zipfile.ZipFile(hap) as archive:
            raw = archive.read('module.json')
    except (KeyError, OSError, zipfile.BadZipFile):
        return None
    data = json.loads(raw.decode('utf-8-sig'))
    return normalize_module(data, f'hap:{hap.name}!module.json')


def module_from_intermediates() -> dict:
    for path in MODULE_CANDIDATES:
        if not path.is_file():
            continue
        data = json.loads(path.read_text(encoding='utf-8-sig'))
        return normalize_module(
            data, str(path.relative_to(ROOT)).replace('\\', '/'))
    return {}


def sdk_metadata(sdk_root: str) -> dict:
    if not sdk_root:
        return {}
    root = Path(sdk_root)
    for relative in SDK_METADATA:
        path = root / relative
        if path.is_file():
            data = json.loads(path.read_text(encoding='utf-8-sig'))
            return {
                'source': str(path),
                **{key: data.get(key) for key in
                   ('apiVersion', 'platformVersion', 'version', 'releaseType')},
            }
    return {'error': f'oh-uni-package.json not found under {sdk_root}'}


def select_hap(configuration: str):
    """Pick the newest HAP in build/native-delivery/<Config> (CI's artifact)."""
    folder = ROOT / 'build/native-delivery' / configuration
    candidates = list(folder.glob('*.hap')) if folder.is_dir() else []
    if not candidates:
        outputs = ROOT / 'ohos/entry/build/default/outputs/default'
        candidates = list(outputs.glob('entry-default-*.hap'))
    if not candidates:
        return None, []
    candidates.sort(key=lambda path: path.stat().st_mtime, reverse=True)
    return candidates[0], candidates


def libraries_from_hap(hap: Path):
    libraries = []
    found = set()
    with zipfile.ZipFile(hap) as archive:
        for entry in archive.namelist():
            name = entry.rsplit('/', 1)[-1]
            if name not in REQUIRED_LIBS or not entry.endswith('.so'):
                continue
            data = archive.read(entry)
            libraries.append({
                'name': name,
                'entry': entry,
                'bytes': len(data),
                'sha256': sha256_bytes(data),
                'source': f'hap:{hap.name}',
            })
            found.add(name)
    for name in REQUIRED_LIBS:
        if name not in found:
            libraries.append({'name': name, 'missing': True})
    return libraries


def assets_from_hap(hap: Path):
    assets = []
    found = set()
    with zipfile.ZipFile(hap) as archive:
        for entry in REQUIRED_ASSETS:
            try:
                data = archive.read(entry)
            except KeyError:
                assets.append({'entry': entry, 'missing': True})
                continue
            assets.append({
                'name': entry.rsplit('/', 1)[-1],
                'entry': entry,
                'bytes': len(data),
                'sha256': sha256_bytes(data),
                'source': f'hap:{hap.name}',
            })
            found.add(entry)
    for entry in REQUIRED_ASSETS:
        if entry not in found and not any(item.get('entry') == entry for item in assets):
            assets.append({'entry': entry, 'missing': True})
    return assets


def assets_from_intermediates():
    assets = []
    for entry in REQUIRED_ASSETS:
        path = ROOT / 'ohos/entry/src/main' / entry
        if not path.is_file():
            assets.append({'entry': entry, 'missing': True})
            continue
        assets.append({
            'name': path.name,
            'entry': entry,
            'bytes': path.stat().st_size,
            'sha256': sha256_file(path),
            'source': 'intermediate (no HAP available; configuration ambiguous)',
        })
    return assets


def libraries_from_intermediates():
    libraries = []
    for name in REQUIRED_LIBS:
        pattern = f'ohos/entry/build/default/intermediates/libs/**/{name}'
        matches = [path for path in ROOT.glob(pattern) if path.is_file()]
        if not matches:
            libraries.append({'name': name, 'missing': True})
            continue
        path = max(matches, key=lambda item: item.stat().st_mtime)
        libraries.append({
            'name': name,
            'path': str(path.relative_to(ROOT)).replace('\\', '/'),
            'bytes': path.stat().st_size,
            'sha256': sha256_file(path),
            'source': 'intermediate (no HAP available; configuration ambiguous)',
        })
    return libraries


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument('--configuration', default='Debug',
                        choices=['Debug', 'Release'])
    parser.add_argument('--sdk-root', default='')
    parser.add_argument('--out', default='')
    args = parser.parse_args()

    hap, candidates = select_hap(args.configuration)
    hap_info = None
    if hap is not None:
        hap_info = {
            'path': str(hap.relative_to(ROOT)).replace('\\', '/'),
            'bytes': hap.stat().st_size,
            'sha256': sha256_file(hap),
            'built_at_utc': iso_from_mtime(hap),
            'selection': 'newest HAP in delivery/output folder',
            'other_candidates': [
                str(path.relative_to(ROOT)).replace('\\', '/')
                for path in candidates if path != hap
            ],
        }
        try:
            libraries = libraries_from_hap(hap)
            assets = assets_from_hap(hap)
        except (OSError, zipfile.BadZipFile) as exc:
            print(f'cannot read HAP {hap}: {exc}', file=sys.stderr)
            libraries = libraries_from_intermediates()
            assets = assets_from_intermediates()
        module = module_from_hap(hap) or module_from_intermediates()
    else:
        libraries = libraries_from_intermediates()
        assets = assets_from_intermediates()
        module = module_from_intermediates()

    missing = [item['name'] for item in libraries if item.get('missing')]
    missing_assets = [item['entry'] for item in assets if item.get('missing')]
    result = {
        'schema': 1,
        'generated_at_utc': datetime.now(timezone.utc).isoformat(),
        'configuration': args.configuration,
        'host': platform.system().lower(),
        'python': platform.python_version(),
        'sdk': sdk_metadata(args.sdk_root),
        'module': module,
        'hap': hap_info,
        'libraries': sorted(libraries, key=lambda item: item['name']),
        'missing_libraries': missing,
        'bundled_assets': sorted(assets, key=lambda item: item.get('entry', '')),
        'missing_assets': missing_assets,
        'reproducibility_claim': (
            'fingerprint only; not byte-reproducible proof. Timestamps, SDK, '
            'link order and signing can change these hashes; do not use this '
            'manifest as a baseline comparison.'),
        'sdk_note': ('API 26 SDK is Release (26.0.0.105). Regenerate '
                     'manifests whenever the SDK changes; do not assume '
                     'identical bytes.'),
    }
    out = Path(args.out) if args.out else (
        ROOT / 'build' / f'artifact-hashes-{args.configuration.lower()}.json')
    if not out.is_absolute():
        out = ROOT / out
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_text(json.dumps(result, ensure_ascii=False, indent=2) + '\n',
                   encoding='utf-8')
    print(f'artifact manifest: {out}')
    if hap_info:
        print(f"  HAP {hap_info['path']} sha256={hap_info['sha256'][:16]}...")
    else:
        print('  HAP not found; libraries recorded from intermediates')
    for item in result['libraries']:
        if item.get('missing'):
            print(f"  MISSING {item['name']}", file=sys.stderr)
        else:
            print(f"  {item['name']:<34} {item['sha256'][:16]}... "
                  f"{item['bytes']} bytes")
    for item in result['bundled_assets']:
        if item.get('missing'):
            print(f"  MISSING {item['entry']}", file=sys.stderr)
        else:
            print(f"  {item['entry']:<47} {item['sha256'][:16]}... "
                  f"{item['bytes']} bytes")
    return 1 if missing or missing_assets or hap_info is None else 0


if __name__ == '__main__':
    sys.exit(main())
