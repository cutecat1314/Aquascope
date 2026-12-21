"""Mutation/injection tests for tool/verify_unsigned_manifest.py."""
from __future__ import annotations

import hashlib
import json
import os
import shutil
import sys
import unittest
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tool'))
from verify_unsigned_manifest import verify_unsigned_dir  # noqa: E402


def _build_fixture(base: Path, *, signed_entry: bool = False, module_overrides: dict | None = None,
                   manifest_overrides: dict | None = None, sha_override: str | None = None) -> Path:
    base.mkdir(parents=True, exist_ok=True)
    artifact = 'Aquascope-1.1.0-unsigned.hap'
    hap_path = base / artifact
    app_meta = {
        'bundleName': 'com.aquascope.app',
        'versionName': '1.1.0',
        'versionCode': 1001000,
        'compileSdkVersion': '26.0.0.105',
        'apiReleaseType': 'Release',
    }
    if module_overrides:
        app_meta.update(module_overrides)
    with zipfile.ZipFile(hap_path, 'w') as zf:
        zf.writestr('module.json', json.dumps({'app': app_meta}))
        zf.writestr('libs/arm64-v8a/libmihomo.so', b'stub-elf')
        if signed_entry:
            zf.writestr('META-INF/CERT.RSA', b'fake-sig')

    raw = hap_path.read_bytes()
    sha = hashlib.sha256(raw).hexdigest().lower()
    (base / f'{artifact}.sha256').write_text(
        f'{sha_override or sha}  {artifact}\n', encoding='utf-8')
    manifest = {
        'app': 'Aquascope',
        'bundleName': 'com.aquascope.app',
        'versionName': '1.1.0',
        'versionCode': 1001000,
        'compatibleSdkVersion': '26.0.0.105',
        'apiReleaseType': 'Release',
        'buildMode': 'release',
        'signed': False,
        'artifact': artifact,
        'sizeBytes': len(raw),
        'sha256': sha,
        'builtAtUtc': '2026-12-21T00:00:00Z',
        'gitCommit': 'd882205',
    }
    if manifest_overrides:
        manifest.update(manifest_overrides)
    (base / 'manifest.json').write_text(json.dumps(manifest, indent=2), encoding='utf-8')
    return base


class UnsignedManifestTest(unittest.TestCase):
    def setUp(self) -> None:
        self.tmp = ROOT / 'build/tmp' / f'unsigned-manifest-{os.getpid()}-{self._testMethodName}'
        if self.tmp.exists():
            shutil.rmtree(self.tmp)

    def tearDown(self) -> None:
        shutil.rmtree(self.tmp, ignore_errors=True)

    def test_valid_manifest_passes(self) -> None:
        _build_fixture(self.tmp)
        res = verify_unsigned_dir(self.tmp, expected_commit='d882205', expected_version='1.1.0')
        self.assertEqual(res['versionName'], '1.1.0')

    def test_sha256_mismatch_fails(self) -> None:
        _build_fixture(self.tmp, manifest_overrides={'sha256': '0' * 64})
        with self.assertRaisesRegex(ValueError, 'sha256 mismatch'):
            verify_unsigned_dir(self.tmp)

    def test_checksum_file_mismatch_fails(self) -> None:
        _build_fixture(self.tmp, sha_override='f' * 64)
        with self.assertRaisesRegex(ValueError, 'checksum file mismatch'):
            verify_unsigned_dir(self.tmp)

    def test_size_mismatch_fails(self) -> None:
        _build_fixture(self.tmp, manifest_overrides={'sizeBytes': 1})
        with self.assertRaisesRegex(ValueError, 'sizeBytes mismatch'):
            verify_unsigned_dir(self.tmp)

    def test_version_mismatch_against_hap_fails(self) -> None:
        _build_fixture(self.tmp, module_overrides={'versionName': '1.0.1'})
        with self.assertRaisesRegex(ValueError, 'versionName mismatch'):
            verify_unsigned_dir(self.tmp)

    def test_commit_mismatch_fails(self) -> None:
        _build_fixture(self.tmp)
        with self.assertRaisesRegex(ValueError, 'gitCommit mismatch'):
            verify_unsigned_dir(self.tmp, expected_commit='abcdef0')

    def test_signed_hap_is_rejected(self) -> None:
        _build_fixture(self.tmp, signed_entry=True)
        with self.assertRaisesRegex(ValueError, 'signature entries'):
            verify_unsigned_dir(self.tmp)


if __name__ == '__main__':
    unittest.main()
