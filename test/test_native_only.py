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


if __name__ == '__main__':
    unittest.main()
