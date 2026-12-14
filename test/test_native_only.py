"""The native workflow works when archived runtime sources are inaccessible."""
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / 'tool'))
import check_native_only
import contract_extract
import deps_inventory
import storage_inventory


class NativeOnlyTest(unittest.TestCase):
    def test_active_tree_has_no_old_dependencies(self):
        self.assertEqual(check_native_only.check(), [])

    def test_generation_does_not_read_archived_app_sources(self):
        original = Path.read_text
        def read(path, *args, **kwargs):
            if path.suffix == '.dart' or path.is_relative_to(ROOT / 'lib'):
                raise AssertionError('Native generation tried to read an archived source')
            return original(path, *args, **kwargs)
        with patch.object(Path, 'read_text', read):
            self.assertEqual(len(contract_extract.build()['ui-methods.json']['methods']), 23)
            self.assertEqual(len(storage_inventory.build_paths()['entries']), 22)
            self.assertEqual(len(storage_inventory.build_defaults()['legacy_preferences']), 6)
            storage_inventory.build_writers()

    def make_tree(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        for relative in check_native_only.ACTIVE_TOOLS + [
            'ohos/oh-package.json5', 'ohos/oh-package-lock.json5', 'ohos/hvigorfile.ts', 'ohos/entry/src/main/cpp/CMakeLists.txt']:
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, target)
        (root / 'contracts').mkdir()
        return root

    def test_old_build_command_blocks(self):
        root = self.make_tree()
        path = root / 'ohos/build-native.ps1'
        path.write_text(path.read_text() + '\n& flutter build hap\n')
        self.assertTrue(check_native_only.check(root))

    def test_old_contract_source_blocks(self):
        root = self.make_tree()
        (root / 'contracts/test.json').write_text(json.dumps({'source': 'lib/native/archived.dart'}))
        self.assertTrue(check_native_only.check(root))

    def test_old_lock_dependency_blocks(self):
        root = self.make_tree()
        (root / 'ohos/oh-package-lock.json5').write_text(json.dumps({'dependencies': {'flutter-hvigor-plugin': 'local'}}))
        self.assertTrue(check_native_only.check(root))

    def test_compatible_data_prefix_remains_valid(self):
        root = self.make_tree()
        (root / 'contracts/test.json').write_text(json.dumps({'prefix': 'flutter.'}))
        self.assertEqual(check_native_only.check(root), [])

    def test_dependency_pins_survive_crlf_provenance_records(self):
        """Pin tokens are matched against decoded text, so a Windows CRLF
        checkout of the provenance records must still satisfy the guard."""
        def to_crlf(path):
            path.write_bytes(
                path.read_bytes().replace(b'\r\n', b'\n').replace(b'\n', b'\r\n'))

        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        root = Path(temp.name)
        for item in deps_inventory.VENDORED:
            (root / item['path']).mkdir(parents=True, exist_ok=True)
            for relative in (item['provenance'], item['license_file']):
                target = root / relative
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / relative, target)
                to_crlf(target)
        version = root / 'third_party/quickjs-c-bridge/cxx/quickjs/VERSION'
        version.write_bytes(b'2021-03-27\r\n')
        for relative in deps_inventory.CMAKE_FILES:
            target = root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(ROOT / relative, target)
            to_crlf(target)
        (root / 'tool').mkdir()
        self.assertEqual(deps_inventory.check(root), [])
        to_crlf(version)
        self.assertEqual(deps_inventory.check(root), [])

    def test_self_hosted_gate_preserves_runner_local_signing_files(self):
        text = (ROOT / '.github/workflows/native-gate.yml').read_text(
            encoding='utf-8')
        for token in (
            'runs-on: [self-hosted, windows, x64, aquascope]',
            'shell: powershell',
            'clean: false',
            'github.event.pull_request.head.repo.full_name == github.repository',
            "if: always()",
            "uses: actions/upload-artifact@v4",
            "'ctest'",
            'sys.version_info.minor',
            'ohos/build-profile.json5',
            'tool/ci_native.ps1',
        ):
            self.assertIn(token, text)
        run_gate = text.split('- name: Run full gate', 1)[1].split(
            '- name: Collect evidence', 1)[0]
        self.assertNotIn('continue-on-error', run_gate)
        # The release workflow is intentionally outside this CI change.
        self.assertNotEqual(
            (ROOT / '.github/workflows/publish-unsigned.yml').read_text(
                encoding='utf-8'), '')


if __name__ == '__main__':
    unittest.main()
