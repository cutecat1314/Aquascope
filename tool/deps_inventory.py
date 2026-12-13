"""Inventory and lock check for the native dependency set.

The repository vendors brotli, zstd and the QuickJS bridge; OpenSSL for OHOS is
built from a pinned archive; everything else comes from the host toolchain or
the DevEco SDK. This script reports that set and fails when a lock is lost:

  * a vendored directory or its provenance record disappears
  * a pinned version, revision or checksum no longer appears in the record
  * a CMake file grows a network download or an unpinned ExternalProject
  * a build script starts downloading from an unapproved host

Run with --json for machine-readable output, --check for the gate.
"""
import argparse
import hashlib
import json
import os
import re
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]

# Each vendored dependency: where it lives, what it is pinned to, and which file
# carries the provenance record. The tokens are matched literally against that
# file, so editing a pin without updating the record fails the check.
VENDORED = [
    {
        'name': 'brotli',
        'path': 'third_party/brotli',
        'version': '1.1.0',
        'license': 'MIT',
        'license_file': 'third_party/brotli/LICENSE',
        'provenance': 'third_party/brotli/AQUASCOPE-SOURCE.md',
        'tokens': ['v1.1.0',
                   'e720a6ca29428b803f4ad165371771f5398faba397edf6778837a18599ea13ff'],
    },
    {
        'name': 'zstd',
        'path': 'third_party/zstd',
        'version': '1.5.7',
        'license': 'BSD-3-Clause',
        'license_file': 'third_party/zstd/LICENSE',
        'provenance': 'third_party/zstd/UPSTREAM_ZSTD.md',
        'tokens': ['d7ee3207cc0db53f78fc6a69babc80747b1b7658',
                   '3f8f9b3f89244638f10bca664c120fd28cb14efe',
                   '1.5.7'],
    },
    {
        'name': 'quickjs-c-bridge',
        'path': 'third_party/quickjs-c-bridge',
        'version': '2021-03-27',
        'license': 'MIT (QuickJS copyright headers)',
        'license_file': 'third_party/quickjs-c-bridge/cxx/quickjs/quickjs.c',
        'provenance': 'third_party/quickjs-c-bridge/AQUASCOPE-SOURCE.md',
        'tokens': ['7204d9bf1afbe0550d51d7decdcce398b2c22e1a',
                   '2021-03-27'],
    },
]

# Downloads are allowed only from these scripts and hosts, and each one must
# carry a SHA-256 pin for the archive it fetches.
ALLOWED_DOWNLOADS = {
    'tool/build_openssl_ohos.ps1': {
        'hosts': ['codeload.github.com/openssl/openssl'],
        'pin': r'expectedSha256\s*=\s*"([0-9a-f]{64})"',
        'record': 'docs/native-dependencies.md',
    },
}

DOWNLOAD_PATTERNS = [
    re.compile(r'FetchContent_Declare'),
    re.compile(r'ExternalProject_Add'),
    re.compile(r'file\s*\(\s*DOWNLOAD'),
    re.compile(r'GIT_REPOSITORY'),
]

SCRIPT_DOWNLOAD = re.compile(
    r'(?:codeload\.github\.com|github\.com/[^\s"\']+/archive|Invoke-WebRequest|'
    r'curl\.exe\s+-[L])')

CMAKE_FILES = ['native-backend/CMakeLists.txt',
               'native-backend/production_sources.cmake',
               'ohos/entry/src/main/cpp/CMakeLists.txt']


def _run(command):
    try:
        output = subprocess.run(command, capture_output=True, text=True,
                                timeout=20)
    except (OSError, subprocess.SubprocessError):
        return None
    if output.returncode != 0:
        return None
    return (output.stdout or '').strip()


def _first_line(text, prefix):
    for line in text.splitlines():
        if line.strip().startswith(prefix):
            return line.strip()
    return None


def toolchain():
    """Best-effort host and SDK versions. Missing tools are reported, not fatal."""
    info = {}
    cxx = ROOT / 'C:/msys64/ucrt64/bin/c++.exe'
    version = _run([str(cxx), '--version'])
    info['host_cxx'] = _first_line(version, 'c++.exe') if version else 'not found'
    for key, command, prefix in [
        ('host_cmake', ['C:/msys64/ucrt64/bin/cmake.exe', '--version'], 'cmake version'),
        ('host_ninja', ['C:/msys64/ucrt64/bin/ninja.exe', '--version'], None),
        ('python', [sys.executable, '--version'], 'Python'),
        ('node', ['node', '--version'], None),
    ]:
        output = _run(command)
        if output is None:
            info[key] = 'not found'
        elif prefix is None:
            info[key] = output.splitlines()[0].strip()
        else:
            info[key] = (_first_line(output, prefix) or output.splitlines()[0]).strip()
    return info


def host_codecs():
    """System libraries the host build links. These are not shipped, so they are
    recorded rather than pinned."""
    pkg_config = 'C:/msys64/ucrt64/bin/pkg-config.exe'
    found = {}
    for name, query in [('zlib', 'zlib'), ('zstd', 'libzstd'),
                        ('brotli', 'libbrotlidec'), ('openssl', 'openssl')]:
        version = _run([pkg_config, '--modversion', query])
        found[name] = version or 'not found'
    return found


def inventory():
    vendored = []
    for item in VENDORED:
        record = ROOT / item['provenance']
        vendored.append({
            'name': item['name'],
            'version': item['version'],
            'license': item['license'],
            'path': item['path'],
            'provenance': item['provenance'],
            'record_present': record.is_file(),
        })
    return {
        'vendored': vendored,
        'fetched': [{
            'name': 'openssl',
            'version': '3.0.15',
            'license': 'Apache-2.0',
            'script': 'tool/build_openssl_ohos.ps1',
            'sha256_pinned': True,
            'scope': 'OHOS aarch64 static libs (libssl.a, libcrypto.a)',
        }],
        'sdk': {
            'component': 'DevEco SDK native',
            'api_version': '26',
            'platform_version': '26.0.0',
            'package_version': '26.0.0.105',
            'clang': '15.0.4 (OHOS)',
            'sysroot_libs': ['libz.so', 'libace_napi.z.so', 'libc++.so'],
        },
        'host_codecs': host_codecs(),
        'toolchain': toolchain(),
    }


def check(root=ROOT):
    errors = []
    for item in VENDORED:
        directory = root / item['path']
        if not directory.is_dir():
            errors.append(f"vendored dependency missing: {item['path']}")
            continue
        record = root / item['provenance']
        if not record.is_file():
            errors.append(f"provenance record missing: {item['provenance']}")
            continue
        text = record.read_text(encoding='utf-8', errors='replace')
        for token in item['tokens']:
            if token not in text:
                errors.append(
                    f"pin not recorded: {item['name']} expects {token} in "
                    f"{item['provenance']}")
        if not (root / item['license_file']).is_file():
            errors.append(
                f"license material missing: {item['license_file']}")
    quickjs_version = root / 'third_party/quickjs-c-bridge/cxx/quickjs/VERSION'
    if quickjs_version.is_file():
        declared = quickjs_version.read_text(encoding='utf-8').strip()
        if declared != '2021-03-27':
            errors.append(
                f'QuickJS VERSION changed to {declared!r}; update the record')
    else:
        errors.append('third_party/quickjs-c-bridge/cxx/quickjs/VERSION missing')

    for relative in CMAKE_FILES:
        path = root / relative
        if not path.is_file():
            errors.append(f'build input missing: {relative}')
            continue
        text = path.read_text(encoding='utf-8', errors='replace')
        for pattern in DOWNLOAD_PATTERNS:
            if pattern.search(text):
                errors.append(
                    f'network fetch in build files: {relative} matches '
                    f'{pattern.pattern}')
    if (root / '.gitmodules').exists():
        errors.append('.gitmodules appeared; vendored dependencies must stay '
                      'in-tree so an offline clone still builds')

    scripts = sorted((root / 'tool').glob('*.ps1'))
    for script in scripts:
        relative = script.relative_to(root).as_posix()
        text = script.read_text(encoding='utf-8', errors='replace')
        if not SCRIPT_DOWNLOAD.search(text):
            continue
        allowed = ALLOWED_DOWNLOADS.get(relative)
        if allowed is None:
            errors.append(f'unapproved download in {relative}')
            continue
        for host in allowed['hosts']:
            if host in text and not re.search(allowed['pin'], text):
                errors.append(
                    f'{relative} downloads from {host} without a SHA-256 pin')
    return errors


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument('--json', action='store_true')
    parser.add_argument('--check', action='store_true')
    parser.add_argument('--sdk-root', default='',
                        help='when set with --check, assert the installed SDK '
                             'matches the recorded API 26 Release versions')
    parser.add_argument('--allow-sdk-mismatch', action='store_true')
    args = parser.parse_args()
    sdk_root = args.sdk_root or os.environ.get('DEVECO_SDK_HOME', '')
    if args.check and sdk_root:
        checker = Path(__file__).with_name('sdk_version_check.py')
        command = [sys.executable, str(checker), '--sdk-root', sdk_root]
        if args.allow_sdk_mismatch:
            command.append('--allow-mismatch')
        result = subprocess.run(command, cwd=ROOT)
        if result.returncode != 0:
            raise SystemExit(result.returncode)
    if args.check:
        errors = check()
        for error in errors:
            print(error, file=sys.stderr)
        print('native dependency locks intact' if not errors
              else f'{len(errors)} dependency lock problem(s)')
        raise SystemExit(bool(errors))
    data = inventory()
    if args.json:
        print(json.dumps(data, indent=2, sort_keys=True))
        return 0
    print('vendored')
    for item in data['vendored']:
        print(f"  {item['name']:<18} {item['version']:<12} {item['license']:<28}"
              f" {item['provenance']}")
    print('fetched at build time')
    for item in data['fetched']:
        print(f"  {item['name']:<18} {item['version']:<12} {item['license']:<28}"
              f" {item['script']}")
    print('sdk')
    sdk = data['sdk']
    print(f"  {sdk['component']} {sdk['package_version']} (API {sdk['api_version']},"
          f" clang {sdk['clang']})")
    print('host codecs')
    for name, version in sorted(data['host_codecs'].items()):
        print(f'  {name:<18} {version}')
    print('toolchain')
    for name, version in sorted(data['toolchain'].items()):
        print(f'  {name:<18} {version}')
    return 0


if __name__ == '__main__':
    raise SystemExit(main())
