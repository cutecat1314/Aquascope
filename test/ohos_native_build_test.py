"""Inspect pure-mihomo HarmonyOS delivery package."""
import json
import os
from pathlib import Path
import re
import struct
import subprocess
import tempfile
import unittest
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
import sys
sys.path.insert(0, str(ROOT / 'tool'))
from check_mihomo_entry import check_hap


class OhosNativeBuildTest(unittest.TestCase):
    def test_mihomo_is_integrated_in_the_delivered_hap(self):
        check_hap(self.hap)

    @classmethod
    def setUpClass(cls):
        sdk = os.environ.get('DEVECO_SDK_HOME')
        if not sdk:
            properties_path = ROOT / 'ohos/local.properties'
            properties = properties_path.read_text() if properties_path.exists() else ''
            match = re.search(r'^hwsdk.dir=(.+)$', properties, re.M)
            sdk = match[1].strip().replace('\\\\', '\\') if match else None
        if not sdk:
            raise RuntimeError('Set DEVECO_SDK_HOME for native package verification')
        cls.readelf = Path(sdk) / 'default/openharmony/native/llvm/bin/llvm-readelf.exe'
        cls.hap = ROOT / os.environ.get(
            'AQUASCOPE_TEST_HAP',
            'ohos/entry/build/default/outputs/default/entry-default-signed.hap',
        )
        cls.temp = tempfile.TemporaryDirectory(prefix='aquascope_native_')
        cls.addClassCleanup(cls.temp.cleanup)
        cls.libs = {}
        with ZipFile(cls.hap) as package:
            cls.packaged = set(package.namelist())
            for name in ['meta', 'entry', 'mihomo_mitm', 'mihomo_script', 'mihomo_mitm_napi']:
                path = Path(cls.temp.name) / f'lib{name}.so'
                path.write_bytes(package.read(f'libs/arm64-v8a/lib{name}.so'))
                cls.libs[name] = path

    def test_api26_baseline_and_harmonyos6_floor(self):
        template = (ROOT / 'ohos/build-profile.example.json5').read_text(encoding='utf-8')
        self.assertIn('"compatibleSdkVersion": "6.0.0(20)"', template)
        self.assertIn('"targetSdkVersion": "26.0.0"', template)
        self.assertIn('"compileSdkVersion": "26.0.0"', template)
        with ZipFile(self.hap) as package:
            module = json.loads(package.read('module.json'))
        app = module.get('app', module.get('module', {}))
        expected_minimum = int(os.environ.get('AQUASCOPE_EXPECTED_MIN_API', '60000020'))
        self.assertGreaterEqual(expected_minimum, 60000020,
                                'API 12-19 is outside the compatibility range')
        self.assertEqual(int(app['minAPIVersion']), expected_minimum,
                         'Unexpected minimum API for the selected compatibility package')
        self.assertEqual(int(app['targetAPIVersion']), 260000026,
                         'API 26.0.0 / 260000026 remains the baseline target')
        self.assertEqual(app.get('compileSdkVersion'), '26.0.0.105',
                         'the baseline package must be built with the recorded SDK')
        self.assertEqual(app.get('apiReleaseType'), 'Release',
                         'the baseline package must be built with a Release SDK')

    def test_immersive_material_is_disabled_in_packaged_module(self):
        with ZipFile(self.hap) as package:
            module = json.loads(package.read('module.json'))
        metadata = module.get('module', {}).get('metadata', [])
        self.assertTrue(
            any(item.get('name') == 'ohos.arkui.UIMaterial.state'
                and item.get('value') == 'disable' for item in metadata),
            'entry module metadata must disable immersive UI material')

    def test_packaged_libraries_are_arm64_elf_shared_objects(self):
        for name, path in self.libs.items():
            with self.subTest(library=name):
                data = path.read_bytes()
                self.assertEqual(data[:6], b'\x7fELF\x02\x01')
                self.assertEqual(struct.unpack_from('<HH', data, 16), (3, 183))

    def test_no_legacy_flutter_or_retired_cpp_stack_assets(self):
        forbidden = re.compile(
            r'(^|/)(flutter_assets|libflutter[^/]*|libdart[^/]*|libapp\.so|libcode_forge\.so|'
            r'kernel_blob\.bin|vm_snapshot[^/]*|isolate_snapshot[^/]*|'
            r'libaquascope_core\.so|libfastdev_quickjs_runtime\.so|libaquascope_zstd\.so)$|\.dart$',
            re.I,
        )
        self.assertFalse([name for name in self.packaged if forbidden.search(name)])
        self.assertFalse(any('flutter_assets/' in name for name in self.packaged))

    def test_mihomo_napi_dependencies(self):
        for name, path in self.libs.items():
            dynamic = subprocess.check_output([str(self.readelf), '-d', str(path)], text=True)
            needed = set(re.findall(r'\(NEEDED\).*?\[([^]]+)\]', dynamic))
            allowed = {'libc.so', 'libc++_shared.so', 'libm.so', 'libdl.so'}
            if name in ('entry', 'mihomo_mitm_napi'):
                allowed.add('libace_napi.z.so')
                self.assertIn('libace_napi.z.so', needed)
            if name == 'entry':
                allowed.add('libhilog_ndk.z.so')
            self.assertEqual(needed - allowed, set(), f'{name}: unexpected dependency')
            if 'libc++_shared.so' in needed:
                self.assertIn('libs/arm64-v8a/libc++_shared.so', self.packaged)

    def test_mihomo_ui_is_in_delivered_package(self):
        with ZipFile(self.hap) as package:
            ark = package.read('ets/modules.abc')
            for name in ['NativeWorkspace', 'AquascopeVpnAbility', 'CoreManager', 'VpnManager',
                         'NetworkMonitor', 'KeepAliveManager', 'MihomoDashboard', 'MihomoPolicy',
                         'MihomoRequests', 'MihomoConfigHome', 'MihomoIndex', 'MihomoSessionDetail',
                         'MihomoHistoryPage', 'MihomoFavoritesPage', 'MihomoAppFilter', 'MihomoArchive',
                         'ConnectionLibrary', 'NativeUiStore', 'NativeFeatureHub', 'NativeNavigation',
                         'NativeSecondaryHeader', 'NativeAboutPage', 'NativeAboutInfo', 'NativeBrandLaunch']:
                self.assertIn(name.encode(), ark, f'{name} missing from compiled ArkUI')


if __name__ == '__main__':
    unittest.main()
