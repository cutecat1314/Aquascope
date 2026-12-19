"""Integration guard, including removal/corruption cases, with no device I/O."""
import copy
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parents[1] / 'tool'))
from check_mihomo_entry import ROOT, check_entry, check_module, check_elf, load_json5


class MihomoEntryTest(unittest.TestCase):
    def test_current_entry(self):
        check_entry()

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
