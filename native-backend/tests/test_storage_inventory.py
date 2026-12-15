import contextlib
import io
import json
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest.mock import patch

ROOT = Path(__file__).resolve().parents[2]
CONTRACTS = ROOT / "contracts"
sys.path.insert(0, str(ROOT / "tool"))
import storage_inventory


def load(name):
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


class StorageInventoryTest(unittest.TestCase):
    def test_two_roots_are_distinct(self):
        contract = load("storage-paths.json")
        roots = contract["roots"]
        self.assertIn("SupportRoot", roots)
        self.assertIn("ProxyConfigRoot", roots)
        self.assertIn(".aquascope", roots["ProxyConfigRoot"]["expression"])
        config = next(item for item in contract["entries"] if item["logical"] == "config")
        self.assertEqual(config["root"], "ProxyConfigRoot")
        history = next(item for item in contract["entries"] if item["logical"] == "histories")
        self.assertEqual(history["root"], "SupportRoot")
        rewrite_item = next(
            item for item in contract["entries"] if item["logical"] == "request_rewrite_item"
        )
        self.assertEqual(rewrite_item["root"], "ProxyConfigRoot")
        map_item = next(
            item for item in contract["entries"] if item["logical"] == "request_map_item"
        )
        self.assertEqual(map_item["root"], "SupportRoot")

    def test_every_entry_points_at_real_source_line(self):
        for entry in load("storage-paths.json")["entries"]:
            source = entry["source"]
            path = ROOT / source["path"]
            self.assertTrue(path.exists(), entry["logical"])
            lines = path.read_text(encoding="utf-8").splitlines()
            self.assertLessEqual(source["line"], len(lines), entry["logical"])
            self.assertGreater(source["line"], 0, entry["logical"])

    def test_proxy_defaults_are_frozen(self):
        defaults = {item["field"]: item for item in load("defaults.json")["defaults"]}
        self.assertEqual(defaults["port"]["value"], 9099)
        self.assertEqual(defaults["historyCacheTime"]["value"], 0)
        self.assertEqual(defaults["enableSocks5"]["value"], True)
        self.assertEqual(defaults["enabledHttp2"]["value"], False)
        self.assertEqual(defaults["port"]["source"]["path"],
                         "native-backend/src/storage/config_store.cpp")

    def test_legacy_preferences_are_listed(self):
        keys = {item["key"] for item in load("defaults.json")["legacy_preferences"]}
        self.assertTrue(
            {"cert_install_skip", "remoteDeviceList", "highlightEnabled", "highlightKeywords",
             "ohos.installationId", "customerRepeat"}.issubset(keys)
        )

    def test_history_entries_and_basename_fallback(self):
        contract = load("storage-paths.json")
        self.assertEqual(len(contract["entries"]), 24)
        by_name = {item["logical"]: item for item in contract["entries"]}
        self.assertEqual(by_name["history_dir"]["relative"], "history")
        self.assertEqual(by_name["history_dir"]["root"], "SupportRoot")
        self.assertEqual(by_name["history_file"]["relative"], "history/<basename>")
        self.assertTrue(by_name["history_file"]["basename_fallback"])
        self.assertNotIn("basename_fallback", by_name["histories"])

    def test_rule_schema_covers_every_document(self):
        schema = load("rule-schema.json")
        self.assertEqual(schema["priority_model"], "(priority, registrationIndex)")
        docs = {item["file"]: item for item in schema["documents"]}
        self.assertEqual(len(docs), 13)
        for name in ("request_rewrite.json", "request_map.json", "script.json",
                     "request_block.json", "request_breakpoint.json",
                     "request_crypto.json", "hosts.json", "environments.json",
                     "network_condition.json", "client_certificates.json",
                     "report_servers.json", "request_surge.json",
                     "request_plugin.json"):
            self.assertIn(name, docs)
        self.assertEqual(docs["request_rewrite.json"]["sidecar_dir"], "rewrite")
        self.assertEqual(docs["request_map.json"]["root"], "SupportRoot")
        self.assertEqual(docs["request_map.json"]["reference_field"], "itemPath")
        self.assertEqual(docs["network_condition.json"]["items_key"], "rules")
        self.assertEqual(docs["network_condition.json"]["extra_keys"], ["customProfiles"])
        self.assertEqual(docs["report_servers.json"]["layout"], "list")
        self.assertEqual(docs["client_certificates.json"]["sidecar_dir"],
                         "client_certificates")

    def test_config_schema_freezes_fields_and_defaults(self):
        schema = load("config-schema.json")
        self.assertEqual(schema["file"], "config.cnf")
        self.assertEqual(schema["root"], "ProxyConfigRoot")
        self.assertTrue(schema["unknown_field_policy"].startswith("drop_unknown"))
        fields = {item["field"]: item for item in schema["fields"]}
        self.assertEqual(len(fields), 15)
        self.assertEqual(fields["port"]["default"], 9099)
        self.assertEqual(fields["historyCacheTime"]["default"], 0)
        self.assertEqual(fields["enableSocks5"]["default"], True)
        self.assertEqual(fields["enabledHttp2"]["default"], False)
        self.assertEqual(fields["blacklist"]["default"]["list"],
                         [".*.apple.com", ".*.icloud.com"])
        self.assertFalse(fields["enableDesktop"]["persist"])
        for item in schema["fields"]:
            path = ROOT / item["source"]["path"]
            self.assertTrue(path.exists(), item["field"])
            self.assertLessEqual(item["source"]["line"],
                                 len(path.read_text(encoding="utf-8").splitlines()))

    def test_generated_path_tables_are_in_sync(self):
        header = (ROOT / "native-backend" / "src" / "storage" / "path_rules.generated.h").read_text(encoding="utf-8")
        arkts = (ROOT / "ohos" / "entry" / "src" / "main" / "ets" / "backend" / "storage" / "PathRules.generated.ets").read_text(encoding="utf-8")
        for logical in ("config", "hosts", "history_file", "request_rewrite_item"):
            self.assertIn(f'"{logical}"', header)
            self.assertIn(f"'{logical}'", arkts)
        self.assertEqual(header.count('    {"'), 24)

    def test_writers_inventory_covers_resource_groups(self):
        text = (CONTRACTS / "writers.md").read_text(encoding="utf-8")
        for group in ("config", "rules", "certs", "prefs", "history", "favorites", "remote", "mcp"):
            self.assertIn(f"| {group} |", text)
        self.assertIn("Timer", text)

    def test_generated_inventory_is_current(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "tool" / "storage_inventory.py"), "--check"],
            capture_output=True,
            text=True,
            cwd=str(ROOT),
        )
        self.assertEqual(result.returncode, 0, result.stderr)

    def test_check_passes_in_a_crlf_workspace(self):
        """The inventory compares normalized text, so a Windows CRLF checkout
        must not report every generated table as stale."""
        def to_crlf(path):
            path.write_bytes(
                path.read_bytes().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))

        with tempfile.TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            for name in ("tool/storage_inventory.py",):
                target = workspace / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, target)
            for name in ("contracts", "native-backend/src",
                         "ohos/entry/src/main/ets/backend"):
                shutil.copytree(ROOT / name, workspace / name)
            converted = 0
            for path in workspace.rglob("*"):
                if path.is_file() and path.suffix in {".py", ".cpp", ".h", ".ets",
                                                      ".json", ".md"}:
                    to_crlf(path)
                    converted += 1
            self.assertGreater(converted, 0)
            result = subprocess.run(
                [sys.executable, str(workspace / "tool" / "storage_inventory.py"), "--check"],
                capture_output=True,
                text=True,
                cwd=str(workspace),
            )
            self.assertEqual(result.returncode, 0, result.stderr)

    def run_writers_check(self, writers_text=None, missing=False):
        with tempfile.TemporaryDirectory() as temporary:
            contracts = Path(temporary)
            for name in ("storage-paths.json", "defaults.json",
                         "config-schema.json", "rule-schema.json"):
                (contracts / name).write_text("{}", encoding="utf-8")
            if not missing:
                (contracts / "writers.md").write_text(
                    storage_inventory.build_writers()
                    if writers_text is None else writers_text,
                    encoding="utf-8",
                )
            errors = io.StringIO()
            argv = ["storage_inventory.py", "--check"]
            with patch.object(storage_inventory, "CONTRACTS", contracts), \
                 patch.object(storage_inventory, "build_paths", return_value={}), \
                 patch.object(storage_inventory, "build_defaults", return_value={}), \
                 patch.object(storage_inventory, "build_config_schema", return_value={}), \
                 patch.object(storage_inventory, "build_rule_schema", return_value={}), \
                 patch.object(storage_inventory, "build_generated_sources",
                              return_value={}), \
                 patch.object(storage_inventory,
                              "build_prefs_generated_sources", return_value={}), \
                 patch.object(sys, "argv", argv), \
                 contextlib.redirect_stderr(errors):
                code = storage_inventory.main()
            return code, errors.getvalue()

    def test_writers_content_check_accepts_current_inventory(self):
        code, errors = self.run_writers_check()
        self.assertEqual(code, 0, errors)
        self.assertNotIn("writers.md", errors)

    def test_writers_content_check_rejects_tampering(self):
        code, errors = self.run_writers_check("# tampered\n")
        self.assertEqual(code, 1)
        self.assertIn("stale writers.md", errors)

    def test_writers_content_check_rejects_missing_file(self):
        code, errors = self.run_writers_check(missing=True)
        self.assertEqual(code, 1)
        self.assertIn("missing writers.md", errors)


if __name__ == "__main__":
    unittest.main()
