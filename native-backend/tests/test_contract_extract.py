import json
import re
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONTRACTS = ROOT / "contracts"
UI_FILE = ROOT / "native-backend/src/runtime/router.cpp"


def load(name):
    return json.loads((CONTRACTS / name).read_text(encoding="utf-8"))


class ContractExtractTest(unittest.TestCase):
    def test_ui_methods_match_source_cases(self):
        text = UI_FILE.read_text(encoding="utf-8")
        source = []
        table = re.search(r'kMethods\s*=\s*\{(.*?)\n\};', text, re.S)[1]
        for match in re.finditer(r'\{"([a-zA-Z0-9_]+)",', table):
            if match.group(1) not in source:
                source.append(match.group(1))
        contract = load("ui-methods.json")
        self.assertEqual([item["method"] for item in contract["methods"]], source)
        self.assertEqual(contract["count"], len(source))

    def test_feature_count_and_routing(self):
        contract = load("feature-actions.json")
        self.assertEqual(contract["count"], 42)
        self.assertEqual(len(contract["features"]), 42)
        names = {item["feature"] for item in contract["features"]}
        self.assertEqual(len(names), 42)
        json_tree = [item for item in contract["features"] if item["feature"] == "jsonTree"]
        self.assertEqual(len(json_tree), 1)
        self.assertEqual(json_tree[0]["route"], "structure")
        rules = {"block", "breakpoint", "crypto", "rewrite", "map", "scripts", "hosts", "environment"}
        self.assertTrue(rules.issubset(names))
        self.assertTrue({"history", "favorites", "media", "remote"} .issubset(names))
        self.assertTrue({"settings", "network", "mcp", "certificates"}.issubset(names))

    def test_tool_operations_are_exactly_thirteen(self):
        contract = load("tool-operations.json")
        self.assertEqual(contract["count"], 13)
        operations = [item["operation"] for item in contract["operations"]]
        self.assertEqual(len(operations), 13)
        self.assertIn("json.format", operations)
        self.assertIn("hash.sha256", operations)
        self.assertEqual(contract["operations"][0]["input_bytes_limit"], 64 * 1024)
        self.assertEqual(contract["operations"][0]["output_bytes_limit"], 512 * 1024)

    def test_errors_are_unique_and_retriable_flags_are_stable(self):
        contract = load("errors.json")
        codes = [item["code"] for item in contract["errors"]]
        self.assertEqual(len(codes), len(set(codes)))
        by_code = {item["code"]: item for item in contract["errors"]}
        self.assertIn("unknown_tool_operation", by_code)
        self.assertTrue(by_code["port_in_use"]["retriable"])
        self.assertFalse(by_code["invalid_editor_arguments"]["retriable"])

    def test_mcp_surface_covers_routes_auth_and_tools(self):
        contract = load("mcp-surface.json")
        self.assertEqual(contract["route"], "/mcp")
        self.assertEqual(contract["auth"]["scheme"], "bearer")
        self.assertEqual(contract["auth"]["header"], "Authorization")
        self.assertIn("/mcp/setup.sh", contract["setup_paths"])
        names = {item["name"] for item in contract["tools"]}
        self.assertEqual(len(names), contract["count"])
        self.assertGreaterEqual(len(names), 40)
        self.assertTrue(
            {"get_proxy_status", "list_flows", "replay_flow", "create_rewrite",
             "clear_session", "generate_code"}.issubset(names)
        )

    def test_generated_contracts_are_current(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "tool" / "contract_extract.py"), "--check"],
            capture_output=True,
            text=True,
            cwd=str(ROOT),
        )
        self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
