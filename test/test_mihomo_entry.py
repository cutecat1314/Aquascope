"""Integration guard, including removal/corruption cases, with no device I/O."""
import copy
import json
import os
from pathlib import Path
import shutil
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tool'))
from check_mihomo_entry import ROOT, check_arkts_mirror, check_entry, check_module, check_elf, load_json5


class MihomoEntryTest(unittest.TestCase):
    def test_current_entry(self):
        check_entry()

    def test_uncompressed_or_non_extracted_native_libraries_are_rejected(self):
        module = load_json5(ROOT / 'ohos/entry/src/main/module.json5')['module']
        pages = {'src': json.loads(
            (ROOT / 'ohos/entry/src/main/resources/base/profile/main_pages.json').read_text())['src']}
        check_module(module, pages)
        cases = (
            ('compressNativeLibs', False, 'compressed in the HAP'),
            ('extractNativeLibs', False, 'extracted at install time'),
        )
        for key, value, message in cases:
            with self.subTest(setting=key):
                mutated = copy.deepcopy(module)
                mutated[key] = value
                with self.assertRaisesRegex(ValueError, message):
                    check_module(mutated, pages)

    def test_mirror_requires_both_file_sets_and_identical_bytes(self):
        # Mutate disposable trees, never the working application source.
        # Create under build/tmp instead of %TEMP%: CI pins its scratch root
        # there, and a freshly provisioned temp directory can be unreadable
        # to processes that inherit a different workspace token.
        temp = ROOT / 'build/tmp' / f'mihomo-mirror-{os.getpid()}'
        temp.mkdir(parents=True, exist_ok=True)
        try:
            source = Path(temp) / 'source'
            shipped = Path(temp) / 'shipped'
            source.mkdir()
            shipped.mkdir()
            (source / 'A.ets').write_bytes(b'export const a = 1;')
            (shipped / 'A.ets').write_bytes(b'export const a = 1;')
            (source / 'OnlySource.ets').write_bytes(b'x')
            with self.assertRaisesRegex(ValueError, 'OnlySource.ets'):
                check_arkts_mirror(source, shipped)
            (shipped / 'OnlySource.ets').write_bytes(b'x')
            (shipped / 'OnlyShipped.ets').write_bytes(b'y')
            with self.assertRaisesRegex(ValueError, 'OnlyShipped.ets'):
                check_arkts_mirror(source, shipped)
            (source / 'OnlyShipped.ets').write_bytes(b'y')
            (shipped / 'A.ets').write_bytes(b'export const a = 2;')
            with self.assertRaisesRegex(ValueError, 'A.ets'):
                check_arkts_mirror(source, shipped)
            (shipped / 'A.ets').write_bytes(b'export const a = 1;')
            check_arkts_mirror(source, shipped)
            (source / 'A.ets').unlink()
            (source / 'OnlySource.ets').unlink()
            (source / 'OnlyShipped.ets').unlink()
            with self.assertRaisesRegex(ValueError, 'no ArkTS files'):
                check_arkts_mirror(source, shipped)
        finally:
            shutil.rmtree(temp, ignore_errors=True)

    def test_declaration_and_route_removal_are_rejected(self):
        module = load_json5(ROOT / 'ohos/entry/src/main/module.json5')['module']
        for change in ('missing', 'wrong_type', 'exported', 'wrong_entry', 'duplicate', 'missing_page'):
            with self.subTest(change=change):
                mutated = copy.deepcopy(module)
                ability = next(a for a in mutated['extensionAbilities'] if a['name'] == 'MihomoVpnAbility')
                pages = {'src': ['pages/Index', 'mihomo/pages/MihomoIndex']}
                if change == 'missing':
                    mutated['extensionAbilities'].remove(ability)
                elif change == 'duplicate':
                    mutated['extensionAbilities'].append(copy.deepcopy(ability))
                elif change == 'missing_page':
                    pages['src'].pop()
                else:
                    ability[{'wrong_type': 'type', 'exported': 'exported', 'wrong_entry': 'srcEntry'}[change]] = {
                        'wrong_type': 'service', 'exported': True, 'wrong_entry': './ets/missing.ets'}[change]
                with self.assertRaises(ValueError):
                    check_module(mutated, pages)

    def test_wrong_abi_and_kernel_symbol_are_rejected(self):
        data = (ROOT / 'ohos/entry/libs/arm64-v8a/libmihomo.so').read_bytes()
        for corrupted in (data[:18] + b'\x3e\x00' + data[20:],
                          data.replace(b'mihomo_start\0', b'mihomo_stArt\0')):
            with self.assertRaises(ValueError):
                check_elf(corrupted, 'libmihomo.so')

    def test_initial_exec_tls_is_rejected_before_packaging(self):
        import struct
        data = (ROOT / 'ohos/entry/libs/arm64-v8a/libmihomo.so').read_bytes()
        with self.assertRaisesRegex(ValueError, 'initial-exec TLS'):
            check_elf(data.replace(struct.pack('<Q', 1031), struct.pack('<Q', 1030)), 'libmihomo.so')

    def test_wrong_napi_registration_and_missing_runtime_are_rejected(self):
        data = (ROOT / 'ohos/entry/libs/arm64-v8a/libmihomo_napi.so').read_bytes()
        for old, new in ((b'mihomo_napi\0', b'mihomo_fake\0'),
                         (b'libace_napi.z.so\0', b'libace_fake.z.so\0')):
            with self.subTest(symbol=old), self.assertRaises(ValueError):
                check_elf(data.replace(old, new), 'libmihomo_napi.so')


if __name__ == '__main__':
    unittest.main()
