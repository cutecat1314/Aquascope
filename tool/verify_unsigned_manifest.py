"""Verify dist/unsigned manifest consistency against the staged HAP and checksum.

Fails closed on any mismatch in artifact presence, size, SHA-256, checksum file,
unsigned guarantee, module.json metadata, or expected git commit.
"""
from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
SIG_RE = re.compile(r'^META-INF/.*\.(RSA|SF|DSA)$', re.IGNORECASE)
HEX_COMMIT_RE = re.compile(r'^[0-9a-f]{7,40}$', re.IGNORECASE)


def _require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def verify_unsigned_dir(
    dist_dir: Path,
    expected_commit: str | None = None,
    expected_version: str | None = None,
) -> dict:
    manifest_path = dist_dir / 'manifest.json'
    _require(manifest_path.is_file(), f'manifest.json missing: {manifest_path}')
    manifest = json.loads(manifest_path.read_text(encoding='utf-8-sig'))

    artifact = manifest.get('artifact')
    _require(isinstance(artifact, str) and artifact.endswith('.hap'),
             f'invalid artifact field in manifest: {artifact!r}')
    hap_path = dist_dir / artifact
    _require(hap_path.is_file(), f'artifact missing: {hap_path}')

    actual_size = hap_path.stat().st_size
    _require(manifest.get('sizeBytes') == actual_size,
             f'sizeBytes mismatch: manifest={manifest.get("sizeBytes")} actual={actual_size}')

    actual_sha = hashlib.sha256(hap_path.read_bytes()).hexdigest().lower()
    _require(str(manifest.get('sha256', '')).lower() == actual_sha,
             f'sha256 mismatch: manifest={manifest.get("sha256")} actual={actual_sha}')

    sha_file = dist_dir / f'{artifact}.sha256'
    _require(sha_file.is_file(), f'checksum file missing: {sha_file}')
    sha_line = sha_file.read_text(encoding='utf-8-sig').strip()
    _require(sha_line == f'{actual_sha}  {artifact}',
             f'checksum file mismatch: {sha_line!r}')

    _require(manifest.get('signed') is False, 'manifest signed must be false')

    commit = str(manifest.get('gitCommit', ''))
    _require(bool(HEX_COMMIT_RE.match(commit)), f'invalid gitCommit in manifest: {commit!r}')
    if expected_commit:
        _require(commit.lower().startswith(expected_commit.lower()) or
                 expected_commit.lower().startswith(commit.lower()),
                 f'gitCommit mismatch: manifest={commit} expected={expected_commit}')

    with zipfile.ZipFile(hap_path, 'r') as zf:
        names = zf.namelist()
        sigs = [n for n in names if SIG_RE.match(n)]
        _require(not sigs, f'unsigned HAP contains signature entries: {sigs}')
        _require('module.json' in names, 'HAP missing module.json')
        module = json.loads(zf.read('module.json').decode('utf-8'))

    app = module.get('app', {})
    _require(app.get('bundleName') == manifest.get('bundleName'),
             f'bundleName mismatch: manifest={manifest.get("bundleName")} hap={app.get("bundleName")}')
    _require(app.get('versionName') == manifest.get('versionName'),
             f'versionName mismatch: manifest={manifest.get("versionName")} hap={app.get("versionName")}')
    _require(app.get('versionCode') == manifest.get('versionCode'),
             f'versionCode mismatch: manifest={manifest.get("versionCode")} hap={app.get("versionCode")}')
    _require(app.get('compileSdkVersion') == manifest.get('compatibleSdkVersion'),
             f'compatibleSdkVersion mismatch: manifest={manifest.get("compatibleSdkVersion")} hap={app.get("compileSdkVersion")}')
    _require(app.get('apiReleaseType') == manifest.get('apiReleaseType'),
             f'apiReleaseType mismatch: manifest={manifest.get("apiReleaseType")} hap={app.get("apiReleaseType")}')

    if expected_version:
        _require(manifest.get('versionName') == expected_version,
                 f'versionName mismatch against expected: manifest={manifest.get("versionName")} expected={expected_version}')

    return manifest


def main() -> int:
    parser = argparse.ArgumentParser(description='Verify dist/unsigned manifest against HAP.')
    parser.add_argument('--dir', default=str(ROOT / 'dist/unsigned'), help='Directory containing manifest.json and HAP')
    parser.add_argument('--expected-commit', default=None, help='Expected git commit prefix')
    parser.add_argument('--expected-version', default=None, help='Expected versionName')
    args = parser.parse_args()
    manifest = verify_unsigned_dir(Path(args.dir), args.expected_commit, args.expected_version)
    print(f'UNSIGNED_MANIFEST_OK version={manifest["versionName"]} sha256={manifest["sha256"][:16]}...')
    return 0


if __name__ == '__main__':
    try:
        raise SystemExit(main())
    except ValueError as exc:
        print(f'UNSIGNED_MANIFEST_FAIL {exc}', file=sys.stderr)
        raise SystemExit(1)
