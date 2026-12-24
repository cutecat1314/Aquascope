"""Check the actual entry inputs or HAP; never reads signing profiles."""
from __future__ import annotations

import argparse
import json
from pathlib import Path
import struct
from zipfile import ZIP_DEFLATED, ZipFile

from api26_adaptation_check import load_json5

ROOT = Path(__file__).resolve().parents[1]
META_EXPORTS = {
    'quickStart', 'invokeAction', 'invokeActionBuffered', 'pollEvents',
    'setRemoteMode', 'startListener', 'stopListener', 'getConfig',
    'getTraffic', 'getTotalTraffic', 'setState', 'getRunTime',
    'getAndroidVpnOptions', 'updateDns', 'networkChanged', 'stopTun',
    'listenTunBridge', 'startTUN', 'freeCString', 'registerEventCallback',
    'clearEventCallback',
}
ENTRY_LIBS = ('libmeta.so', 'libmihomo_script.so')
ENGINE_LIB = 'libs/arm64-v8a/libmihomo_script.so'
ENGINE_EXPORTS = (b'MihomoScriptExecJSON', b'MihomoScriptFreeString')
BUNDLED_CORE_ASSETS = ('geoip.metadb', 'GeoSite.dat', 'ASN.mmdb', 'BundleMRS.7z', 'zash.zip')
PAGE = 'mihomo/pages/MihomoIndex'
MAX_HAP_BYTES = 80 * 1024 * 1024


def require(condition: bool, message: str) -> None:
    if not condition:
        raise ValueError(message)


def check_elf(data: bytes, name: str) -> None:
    require(data[:6] == b'\x7fELF\x02\x01' and len(data) >= 64, f'{name}: not ELF64 LE')
    require(struct.unpack_from('<HH', data, 16) == (3, 183), f'{name}: not AArch64 DYN')
    offset = struct.unpack_from('<Q', data, 40)[0]
    size, count, strings_index = struct.unpack_from('<HHH', data, 58)
    require(size == 64 and count > 0 and strings_index < count, f'{name}: missing sections')
    sections = [struct.unpack_from('<IIQQQQIIQQ', data, offset + i * size) for i in range(count)]

    def body(section: tuple) -> bytes:
        return data[section[4]:section[4] + section[5]]

    def string(table: bytes, index: int) -> str:
        return table[index:table.index(b'\0', index)].decode('utf-8')

    names = body(sections[strings_index])
    require(any(string(names, s[0]) == '.init_array' and s[5] >= 8 for s in sections),
            f'{name}: missing loader constructors')
    exports, imports, needed, relocations = set(), set(), set(), set()
    for section in sections:
        section_data = body(section)
        if section[1] == 4:  # SHT_RELA
            for pos in range(0, section[5], section[9]):
                _, info, _ = struct.unpack_from('<QQq', section_data, pos)
                relocations.add(info & 0xffffffff)
        if section[1] == 11:  # SHT_DYNSYM
            table = body(sections[section[6]])
            for pos in range(0, section[5], section[9]):
                index, info, other, shndx, _, _ = struct.unpack_from('<IBBHQQ', section_data, pos)
                symbol = string(table, index)
                if shndx == 0:
                    imports.add(symbol)
                elif info >> 4 in (1, 2) and other & 3 == 0:
                    exports.add(symbol)
        if section[1] == 6:  # SHT_DYNAMIC
            table = body(sections[section[6]])
            for pos in range(0, section[5], 16):
                tag, value = struct.unpack_from('<qQ', section_data, pos)
                if tag == 1:
                    needed.add(string(table, value))
    allowed = {'libc.so', 'libdl.so', 'libm.so'}
    if name == 'libmeta.so':
        require(1030 not in relocations, f'{name}: initial-exec TLS cannot be dlopened on OHOS')
        require(not (META_EXPORTS - exports), f'{name}: missing C ABI {META_EXPORTS - exports}')
        require(len(data) > 5 * 1024 * 1024, f'{name}: kernel is a stub')
        dart_syms = [s for s in (exports | imports) if 'Dart_' in s or 'dart_api' in s or 'initNativeApiBridge' in s]
        require(not dart_syms, f'{name}: forbidden Dart symbols {dart_syms[:5]}')
    elif name == 'libmihomo_script.so':
        require(len(data) > 1024 * 1024, f'{name}: engine is a stub')
        require(all(symbol in data for symbol in ENGINE_EXPORTS),
                f'{name}: missing script engine exports')
    elif name == 'libentry.so':
        allowed |= {'libc++_shared.so', 'libace_napi.z.so', 'libhilog_ndk.z.so'}
        require({'libace_napi.z.so', 'libhilog_ndk.z.so'} <= needed, f'{name}: missing NAPI/hilog dependency')
        require({'napi_module_register', 'dlopen', 'dlsym'} <= imports, f'{name}: missing registration/dlopen')
    require(not (needed - allowed), f'{name}: unexpected DT_NEEDED {needed - allowed}')


def check_module(module: dict, pages: dict) -> None:
    require(module['mainElement'] == 'EntryAbility', 'native entry changed')
    require(module['pages'] == '$profile:main_pages', 'main_pages profile not linked')
    require(module.get('compressNativeLibs') is True,
            'native libraries must be compressed in the HAP')
    require(module.get('extractNativeLibs', True) is not False,
            'compressed native libraries must be extracted at install time')
    extensions = module.get('extensionAbilities', [])
    matches = [item for item in extensions if item['name'] == 'AquascopeVpnAbility']
    require(len(matches) == 1, 'AquascopeVpnAbility must be declared exactly once')
    ability = matches[0]
    require(ability.get('type') == 'vpn' and ability.get('exported') is False and
            ability.get('srcEntry') == './ets/vpnability/AquascopeVpnAbility.ets',
            'invalid/private AquascopeVpnAbility declaration')
    require('extensionProcessMode' not in ability,
            'AquascopeVpnAbility must not declare extensionProcessMode')
    require(all(item['name'] not in ('VpnTunnelAbility', 'MihomoVpnAbility') for item in extensions),
            'legacy/duplicate VPN abilities must stay removed')
    require({'pages/Index', PAGE, 'mihomo/pages/MihomoArchive'} <= set(pages['src']),
            'missing native, mihomo or archive page route')


def check_arkts_mirror(source: Path, shipped: Path) -> None:
    """Reject missing files on either side as well as differing ArkTS content."""
    require(source.is_dir() and shipped.is_dir(), 'mihomo ArkTS source or shipped tree missing')
    source_files = {path.relative_to(source) for path in source.rglob('*.ets')}
    shipped_files = {path.relative_to(shipped) for path in shipped.rglob('*.ets')}
    require(bool(source_files), f'no ArkTS files in mihomo source tree: {source}')
    missing_shipped = sorted(source_files - shipped_files)
    missing_source = sorted(shipped_files - source_files)
    require(not missing_shipped, f'ArkTS files missing from shipped tree: {missing_shipped}')
    require(not missing_source, f'ArkTS files missing from mihomo/app/ets: {missing_source}')
    for relative in sorted(source_files):
        require((source / relative).read_bytes() == (shipped / relative).read_bytes(),
                f'ArkTS copy drift: {relative}')


def check_entry(root: Path = ROOT) -> None:
    entry = root / 'ohos/entry'
    check_module(load_json5(entry / 'src/main/module.json5')['module'],
                 json.loads((entry / 'src/main/resources/base/profile/main_pages.json').read_text()))
    canonical = root / 'mihomo/core/config/config.min.yaml'
    require((entry / 'src/main/resources/rawfile/config.min.yaml').read_bytes() == canonical.read_bytes(),
            'shipped config differs from mihomo template')
    for asset in BUNDLED_CORE_ASSETS:
        require((entry / 'src/main/resources/rawfile' / asset).is_file(),
                f'missing bundled core asset: {asset}')
    for name in ENTRY_LIBS:
        check_elf((entry / 'libs/arm64-v8a' / name).read_bytes(), name)
    require(not (entry / 'libs/arm64-v8a/libmihomo.so').exists(),
            'duplicate legacy libmihomo.so must stay removed')
    bundled = entry / 'libs/arm64-v8a/libmihomo_script.so'
    require(bundled.is_file() and bundled.stat().st_size > 1024 * 1024,
            'bundled script engine missing from libs')
    check_arkts_mirror(root / 'mihomo/app/ets', entry / 'src/main/ets/mihomo')
    package = load_json5(entry / 'oh-package.json5')
    require(package['dependencies'].get('libentry.so') ==
            'file:./src/main/cpp/types/libentry', 'missing libentry.so native type package')
    types = entry / 'src/main/cpp/types/libentry'
    require(load_json5(types / 'oh-package.json5')['name'] == 'libentry.so', 'wrong type package name')
    require((types / 'index.d.ts').is_file(), 'missing libentry.so NAPI type declarations')


def check_hap(hap: Path, root: Path = ROOT) -> None:
    require(hap.stat().st_size <= MAX_HAP_BYTES,
            f'HAP exceeds 80 MiB: {hap.stat().st_size} bytes')
    with ZipFile(hap) as package:
        names = package.namelist()
        check_module(json.loads(package.read('module.json'))['module'],
                     json.loads(package.read('resources/base/profile/main_pages.json')))
        require(package.read('resources/rawfile/config.min.yaml') ==
                (root / 'mihomo/core/config/config.min.yaml').read_bytes(), 'HAP config differs from template')
        require('libs/arm64-v8a/libc++_shared.so' in names, 'HAP lacks C++ runtime')
        require('libs/arm64-v8a/libmihomo.so' not in names, 'duplicate legacy libmihomo.so must not be packaged')
        for info in package.infolist():
            if info.filename.startswith('libs/') and info.filename.endswith('.so'):
                require(info.compress_type == ZIP_DEFLATED,
                        f'{info.filename}: native library is not Deflate compressed')
        for name in ('libmeta.so', 'libentry.so', 'libmihomo_script.so'):
            require(f'libs/arm64-v8a/{name}' in names, f'HAP lacks {name}')
            check_elf(package.read('libs/arm64-v8a/' + name), name)
        for asset in BUNDLED_CORE_ASSETS:
            require(f'resources/rawfile/{asset}' in names, f'HAP lacks bundled asset {asset}')
        engine = package.read(ENGINE_LIB)
        require(len(engine) > 1024 * 1024, 'bundled script engine is a stub')
        require(all(symbol in engine for symbol in ENGINE_EXPORTS),
                'bundled script engine lacks its exports')
        ark = package.read('ets/modules.abc')
        for symbol in ('AquascopeVpnAbility', 'CoreManager', 'VpnManager', 'NetworkMonitor',
                       'KeepAliveManager', 'MihomoApi', 'MihomoIndex',
                       'MihomoDashboard', 'MihomoPolicy', 'MihomoRequests', 'MihomoConfigHome',
                       'MihomoArchive'):
            require(symbol.encode() in ark, f'{symbol} missing from compiled ArkTS')


if __name__ == '__main__':
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--hap', type=Path)
    args = parser.parse_args()
    try:
        check_hap(args.hap) if args.hap else check_entry()
        print('MIHOMO_HAP_OK' if args.hap else 'MIHOMO_ENTRY_OK')
    except (OSError, ValueError, KeyError, IndexError, struct.error) as error:
        parser.exit(1, f'MIHOMO_CHECK_FAILED: {error}\n')
