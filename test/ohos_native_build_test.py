"""Inspect native HarmonyOS delivery, using only C++/ArkTS source contracts."""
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
        cls.hap = ROOT / os.environ.get('AQUASCOPE_TEST_HAP',
            'ohos/entry/build/default/outputs/default/entry-default-signed.hap')
        cls.temp = tempfile.TemporaryDirectory(prefix='aquascope_native_')
        cls.addClassCleanup(cls.temp.cleanup)
        cls.libs, cls.exports = {}, {}
        with ZipFile(cls.hap) as package:
            cls.packaged = set(package.namelist())
            for name in ['aquascope_core', 'fastdev_quickjs_runtime', 'aquascope_zstd']:
                path = Path(cls.temp.name) / f'lib{name}.so'
                path.write_bytes(package.read(f'libs/arm64-v8a/lib{name}.so'))
                cls.libs[name] = path
                symbols = subprocess.check_output([str(cls.readelf), '--dyn-syms', '--wide', str(path)], text=True)
                cls.exports[name] = {line.split()[-1] for line in symbols.splitlines()
                    if re.search(r'\b(?:GLOBAL|WEAK)\s+DEFAULT\s+(?!UND)\d+\s+', line)}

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

    def test_quickjs_exports_native_cpp_wrapper_contract(self):
        source = (ROOT / 'third_party/quickjs-c-bridge/cxx/libfastdev_quickjs_runtime.cpp').read_text()
        required = set(re.findall(r'^\s+DLLEXPORT\s+[\w\s*]+?\b(\w+)\s*\(', source, re.M))
        self.assertGreater(len(required), 35)
        self.assertEqual(required - self.exports['fastdev_quickjs_runtime'], set())

    def test_zstd_exports_all_codec_functions(self):
        required = {'ZSTD_compress', 'ZSTD_compressBound', 'ZSTD_isError',
                    'ZSTD_createDStream', 'ZSTD_freeDStream', 'ZSTD_initDStream',
                    'ZSTD_DStreamOutSize', 'ZSTD_decompressStream'}
        self.assertEqual(required - self.exports['aquascope_zstd'], set())

    def test_no_previous_runtime_assets(self):
        forbidden = re.compile(r'(^|/)(flutter_assets|libflutter[^/]*|libdart[^/]*|libapp\.so|libcode_forge\.so|kernel_blob\.bin|vm_snapshot[^/]*|isolate_snapshot[^/]*)$|\.dart$', re.I)
        self.assertFalse([name for name in self.packaged if forbidden.search(name)])
        self.assertFalse(any('flutter_assets/' in name for name in self.packaged))

    def test_core_dependencies_and_registration(self):
        for name, path in self.libs.items():
            dynamic = subprocess.check_output([str(self.readelf), '-d', str(path)], text=True)
            needed = set(re.findall(r'\(NEEDED\).*?\[([^]]+)\]', dynamic))
            allowed = {'libc.so', 'libc++_shared.so', 'libm.so', 'libdl.so'}
            if name == 'aquascope_core':
                allowed.add('libace_napi.z.so')
                allowed.add('libz.so')
                allowed.add('libaquascope_zstd.so')
                allowed.add('libfastdev_quickjs_runtime.so')
                self.assertIn('libace_napi.z.so', needed)
                symbols = subprocess.check_output([str(self.readelf), '--dyn-syms', '--wide', str(path)], text=True)
                self.assertIn('napi_module_register', symbols)
                self.assertFalse(any(symbol.startswith('pp_runtime_') or symbol == 'pp_core_create'
                                     for symbol in self.exports[name]))
            self.assertEqual(needed - allowed, set(), f'{name}: unexpected dependency')
            if 'libc++_shared.so' in needed:
                self.assertIn('libs/arm64-v8a/libc++_shared.so', self.packaged)

    def test_production_integrations_are_linked_in_delivered_core(self):
        # Packaged C++ symbols are hidden/stripped. Check distinct production
        # code anchors in addition to the common source graph and live host tests.
        data = self.libs['aquascope_core'].read_bytes()
        for owner, anchor in [('NativeBackend', b'platform_state_unconfirmed'),
                              ('ProtocolSession', b'h2_upgrade_requires_extended_connect'),
                              ('RuleEngine', b'invalid_rule_snapshot'),
                              ('Editor', b'unknown_replay_action'),
                              ('MCP', b'tools/call')]:
            self.assertTrue(anchor in data, f'{owner} absent from delivered native core')
        hap_cmake = (ROOT / 'ohos/entry/src/main/cpp/CMakeLists.txt').read_text(encoding='utf-8')
        host_cmake = (ROOT / 'native-backend/CMakeLists.txt').read_text(encoding='utf-8')
        for source in [hap_cmake, host_cmake]:
            self.assertIn('production_sources.cmake', source)
            self.assertIn('aquascope_production_sources(', source)
        self.assertNotIn('AQUASCOPE_NO_HTTP_CLIENT', hap_cmake)

    def test_native_ui_and_backend_are_in_delivered_package(self):
        with ZipFile(self.hap) as package:
            ark = package.read('ets/modules.abc')
            for name in ['NativeWorkspace', 'MihomoDashboard', 'MihomoPolicy', 'MihomoRequests', 'MihomoConfigHome',
                         'MihomoIndex', 'MihomoSessionDetail', 'MihomoHistoryPage', 'MihomoFavoritesPage',
                         'ConnectionLibrary', 'NativeRequestDetail',
                         'NativeConfigPage', 'NativeToolRunner', 'NativeDetailCodec',
                         'NativeAdvancedPage', 'NativeAdvancedCodec', 'NativeCodeEditor', 'NativeCodeCodec',
                         'NativeJsonTree', 'NativeCore', 'CoreRuntime', 'NativeUiStore', 'EntryNativePorts',
                         'NativeFeatureHub', 'NativeUiCatalog', 'NativeNavigation', 'NativeQrPreview',
                         'NativeSecondaryHeader', 'NativeDocumentForm', 'NativeFormCodec',
                         'NativeCertificatePage', 'NativeCertificateCodec', 'NativeFormSchemas', 'NativeFormLabels',
                         'NativeAboutPage', 'NativeAboutInfo', 'OhosDocuments']:
                self.assertIn(name.encode(), ark, f'{name} missing from compiled ArkUI')
            for retired in [b'FlutterAbility', b'FlutterPage', b'MethodChannel']:
                self.assertNotIn(retired, ark)

    def test_about_license_is_available_offline_and_matches_project_license(self):
        with ZipFile(self.hap) as package:
            licenses = [name for name in package.namelist() if name.endswith('/rawfile/about/LICENSE.txt')]
            self.assertEqual(len(licenses), 1)
            self.assertEqual(package.read(licenses[0]), (ROOT / 'LICENSE').read_bytes())


if __name__ == '__main__':
    unittest.main()
