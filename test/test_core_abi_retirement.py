"""Retirement cannot mask a new consumer or an unlisted public API."""
import json
from pathlib import Path
import shutil
import sys
import tempfile
import unittest

ROOT = Path(__file__).resolve().parents[1]
sys.path.insert(0, str(ROOT / "tool"))
from check_core_abi import check_retirement
from unittest.mock import patch
import audit_coverage


class CoreAbiRetirementTest(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        contract = json.loads((ROOT / "contracts/core-abi.json").read_text())
        for relative in ["contracts/core-abi.json", "native-backend/include/aquascope_core.h",
                         *contract["replacement"].values()]:
            target = self.root / relative
            target.parent.mkdir(parents=True, exist_ok=True)
            # Only the header/contract contents matter here; do not copy large services.
            if relative in ("contracts/core-abi.json", "native-backend/include/aquascope_core.h"):
                shutil.copyfile(ROOT / relative, target)
            else:
                target.write_text("")

    def test_repository_has_no_consumers(self):
        self.assertEqual(check_retirement(), [])

    def test_new_consumer_blocks_retirement(self):
        (self.root / "ohos/entry/src/main/cpp/napi_init.cpp").write_text("pp_runtime_start(core, cfg, &v);")
        self.assertTrue(any("consumer" in error for error in check_retirement(self.root)))

    def test_dynamic_lookup_blocks_retirement(self):
        (self.root / "ohos/entry/src/main/cpp/napi_init.cpp").write_text('dlsym(handle, "pp_runtime_start");')
        self.assertTrue(any("consumer" in error for error in check_retirement(self.root)))

    def test_version_mismatch_blocks_retirement(self):
        path = self.root / "native-backend/include/aquascope_core.h"
        path.write_text(path.read_text().replace("PP_ABI_MAJOR 2u", "PP_ABI_MAJOR 1u"))
        self.assertTrue(check_retirement(self.root))

    def test_unlisted_export_blocks_retirement(self):
        path = self.root / "native-backend/include/aquascope_core.h"
        path.write_text(path.read_text() + "\nvoid pp_unlisted(void);\n")
        self.assertTrue(check_retirement(self.root))

    def test_missing_replacement_blocks_retirement(self):
        (self.root / "native-backend/src/runtime/app_services.cpp").unlink()
        self.assertTrue(check_retirement(self.root))

    def test_scanner_distinguishes_stable_code_from_real_stub(self):
        path = self.root / "native-backend/src/core/core.cpp"
        path.parent.mkdir(parents=True)
        path.write_text('case PP_E_NOT_IMPLEMENTED: return "not_implemented"; // historical error code\n'
                        'return MakeError(PP_E_NOT_IMPLEMENTED, "rules_not_implemented", 0);\n')
        with patch.object(audit_coverage, "REPO", self.root):
            hits = audit_coverage.scan_degradations()
        self.assertEqual([hit['category'] for hit in hits], ['stable_error', 'abi_stub'])

    def test_real_contract_layout_is_counted(self):
        counts, _ = audit_coverage.load_contract_counts()
        entries = json.loads((ROOT / 'contracts/storage-paths.json').read_text())['entries']
        self.assertEqual(counts['storage']['actual'], len(entries))
        for name, item in counts.items():
            self.assertEqual(item['actual'], item['expected'])

    def test_empty_port_declaration_is_insufficient(self):
        path = self.root / 'ohos/entry/src/main/cpp/napi_init.cpp'
        path.write_text('AppServicePorts ports;')
        with patch.object(audit_coverage, 'REPO', self.root):
            self.assertTrue(audit_coverage.scan_ports()['empty_ports'])
            path.write_text(path.read_text() + '\nports.set_capture = [] {};')
            self.assertTrue(audit_coverage.scan_ports()['empty_ports'])


if __name__ == "__main__":
    unittest.main()
