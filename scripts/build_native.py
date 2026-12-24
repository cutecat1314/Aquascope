#!/usr/bin/env python3
"""Pure-native HarmonyOS cross-compiler for Go Mihomo Core (libmeta.so).

Zero Flutter/Dart dependencies. Uses OHOS NDK clang + Go runtime overlay
(TP+8 TLS slot, zeroed argv buffer, HarmonyOS root CA directories) and verifies
zero R_AARCH64_TLS_TPREL relocations and zero Dart symbols.
"""

import argparse
import os
from pathlib import Path
import subprocess

from ohos_build import find_go_binary, find_native_sdk, go_overlay, no_space_path

ROOT = Path(__file__).resolve().parents[1]


def build_go(out_dir: Path, run_vet: bool = True) -> Path:
    ndk = find_native_sdk(ROOT)
    if os.name == 'nt':
        clang = ndk / 'llvm' / 'bin' / 'clang.exe'
        ar = ndk / 'llvm' / 'bin' / 'llvm-ar.exe'
        readelf = ndk / 'llvm' / 'bin' / 'llvm-readelf.exe'
        nm = ndk / 'llvm' / 'bin' / 'llvm-nm.exe'
        strip = ndk / 'llvm' / 'bin' / 'llvm-strip.exe'
    else:
        clang = ndk / 'llvm' / 'bin' / 'aarch64-unknown-linux-ohos-clang'
        ar = ndk / 'llvm' / 'bin' / 'llvm-ar'
        readelf = ndk / 'llvm' / 'bin' / 'llvm-readelf'
        nm = ndk / 'llvm' / 'bin' / 'llvm-nm'
        strip = ndk / 'llvm' / 'bin' / 'llvm-strip'

    if not clang.is_file():
        raise SystemExit(f'Missing OHOS NDK clang: {clang}')

    go_bin = find_go_binary(ROOT)
    env = os.environ.copy()
    # Reuse workspace Go caches/temp if present so builds never depend on host profile paths
    tools_dir = ROOT / 'mihomo' / '.tools'
    if (tools_dir / 'go-ohos-src').is_dir() and 'go-ohos-src' in go_bin:
        env['GOROOT'] = str(tools_dir / 'go-ohos-src')
    if (tools_dir / 'gopath').is_dir():
        env.setdefault('GOPATH', str(tools_dir / 'gopath'))
        env.setdefault('GOMODCACHE', str(tools_dir / 'gopath' / 'pkg' / 'mod'))
    tmp_dir = ROOT / 'build' / 'go-tmp'
    tmp_dir.mkdir(parents=True, exist_ok=True)
    env['GOTMPDIR'] = str(tmp_dir)
    env['TEMP'] = str(tmp_dir)
    env['TMP'] = str(tmp_dir)
    env.setdefault('GOCACHE', str(ROOT / 'build' / 'go-cache'))
    env.setdefault('GOPROXY', 'https://goproxy.cn,direct')
    env.setdefault('GOSUMDB', 'off')
    env['GOTOOLCHAIN'] = 'local'

    goroot = subprocess.check_output([go_bin, 'env', 'GOROOT'], cwd=ROOT / 'core', env=env, text=True).strip()
    overlay = go_overlay(ROOT, goroot)

    sysroot_str = no_space_path(ndk / 'sysroot')
    clang_str = no_space_path(clang)
    # Two-token "-target aarch64-linux-ohos --sysroot <path>" satisfies Go's strict cgo flag whitelist
    cflags = f'-target aarch64-linux-ohos --sysroot {sysroot_str} -O2'
    ldflags = f'-target aarch64-linux-ohos --sysroot {sysroot_str} -Wl,-z,max-page-size=16384'

    build_env = env.copy()
    build_env.update(
        GOOS='linux',
        GOARCH='arm64',
        CGO_ENABLED='1',
        CC=clang_str,
        CGO_CFLAGS=cflags,
        CGO_LDFLAGS=ldflags,
    )
    if ar.is_file():
        build_env['AR'] = no_space_path(ar)

    if run_vet:
        print('=== [1/3] Running go vet ./core/... ===', flush=True)
        subprocess.run(
            [go_bin, 'vet', '-tags=with_gvisor,ohos', f'-overlay={overlay}', './...'],
            cwd=ROOT / 'core',
            env=build_env,
            check=True,
        )

    out_dir.mkdir(parents=True, exist_ok=True)
    dst_so = out_dir / 'libmeta.so'
    print(f'=== [2/3] Cross-compiling Go Mihomo core -> {dst_so.name} ===', flush=True)
    subprocess.run(
        [
            go_bin,
            'build',
            '-buildvcs=false',
            '-trimpath',
            '-buildmode=c-shared',
            '-tags=with_gvisor,ohos',
            '-ldflags=-w -s -buildid= -extldflags "-Wl,-z,max-page-size=16384"',
            f'-overlay={overlay}',
            '-o',
            str(dst_so),
            '.',
        ],
        cwd=ROOT / 'core',
        env=build_env,
        check=True,
    )

    header = out_dir / 'libmeta.h'
    if header.is_file():
        header.unlink()

    print('=== [3/3] Verifying ELF TLS relocations & zero Dart symbols ===', flush=True)
    if readelf.is_file():
        relocs = subprocess.check_output([str(readelf), '-r', str(dst_so)], text=True)
        if 'R_AARCH64_TLS_TPREL' in relocs:
            raise SystemExit('FATAL: libmeta.so contains initial-exec R_AARCH64_TLS_TPREL; musl cannot dlopen it!')
        dyn = subprocess.check_output([str(readelf), '-d', str(dst_so)], text=True)
        if 'dart' in dyn.lower() or 'flutter' in dyn.lower():
            raise SystemExit('FATAL: libmeta.so DT_NEEDED references Dart/Flutter!')
        print('TLS relocation & DT_NEEDED check passed (0 R_AARCH64_TLS_TPREL, 0 Dart libs).', flush=True)

    if nm.is_file():
        syms = subprocess.check_output([str(nm), '-D', str(dst_so)], text=True)
        for line in syms.splitlines():
            if 'Dart_' in line or 'dart_api' in line or 'initNativeApiBridge' in line:
                raise SystemExit(f'FATAL: libmeta.so contains forbidden Dart symbol: {line}')
        for req in ('quickStart', 'listenTunBridge', 'startTUN', 'stopTun', 'getAndroidVpnOptions',
                    'updateDns', 'networkChanged', 'invokeAction', 'registerEventCallback', 'freeCString'):
            if req not in syms:
                raise SystemExit(f'FATAL: libmeta.so missing required export: {req}')
        print('Dynamic symbol check passed (0 Dart symbols, all required exports present).', flush=True)

    if strip.is_file():
        subprocess.run([str(strip), '--strip-unneeded', str(dst_so)], check=True)

    print(f'Built {dst_so.name}: {dst_so.stat().st_size // 1024} KiB', flush=True)
    return dst_so


def main() -> None:
    parser = argparse.ArgumentParser(description='Build HarmonyOS native Go core (libmeta.so)')
    parser.add_argument('--go-only', action='store_true', help='Build Go core only (default)')
    parser.add_argument('--skip-vet', action='store_true', help='Skip go vet step')
    parser.add_argument('--output-dir', type=Path, default=ROOT / 'ohos' / 'entry' / 'libs' / 'arm64-v8a')
    args = parser.parse_args()
    build_go(args.output_dir, run_vet=not args.skip_vet)


if __name__ == '__main__':
    main()
