import json
import re
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
CONTRACTS = ROOT / "contracts"
UI_FILE = ROOT / "native-backend/src/runtime/router.cpp"
sys.path.insert(0, str(ROOT / "tool"))
import contract_extract

SOURCES = [
    "native-backend/src/runtime/router.cpp",
    "native-backend/src/tools/features.cpp",
    "native-backend/src/tools/tools.cpp",
    "mcp/src/tools.ts",
    "native-backend/src/core/core.cpp",
    "ohos/entry/src/main/ets/nativeui/NativeAdvancedModels.ets",
    "contracts/baseline/ui-errors.json",
]
GENERATED = ["ui-methods.json", "feature-actions.json", "tool-operations.json",
             "errors.json", "mcp-surface.json"]


def to_crlf(path):
    path.write_bytes(path.read_bytes().replace(b"\r\n", b"\n").replace(b"\n", b"\r\n"))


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
        self.assertEqual(contract["count"], 44)
        self.assertEqual(len(contract["features"]), 44)
        names = {item["feature"] for item in contract["features"]}
        self.assertEqual(len(names), 44)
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

    def test_mcp_surface_covers_stdio_auth_and_tools(self):
        contract = load("mcp-surface.json")
        self.assertEqual(contract["transport"], "stdio")
        self.assertEqual(contract["auth"]["scheme"], "environment")
        self.assertEqual(contract["auth"]["variable"], "AQUASCOPE_CONTROLLER_SECRET")
        self.assertFalse(contract["auth"]["mobile_only"])
        self.assertNotIn("route", contract)
        self.assertNotIn("setup_paths", contract)
        names = {item["name"] for item in contract["tools"]}
        self.assertEqual(contract["count"], 8)
        self.assertEqual(len(names), contract["count"])
        self.assertEqual(names, {
            "list_proxies", "get_version", "get_recent_connections", "get_traffic",
            "select_proxy", "test_delay", "test_group_delay", "update_subscription"
        })
        self.assertNotIn("get_proxy_status", names)
        self.assertNotIn("create_surge_rule", names)

    def test_generated_contracts_are_current(self):
        result = subprocess.run(
            [sys.executable, str(ROOT / "tool" / "contract_extract.py"), "--check"],
            capture_output=True,
            text=True,
            cwd=str(ROOT),
        )
        self.assertEqual(result.returncode, 0, result.stderr)


class ContractLineEndingTest(unittest.TestCase):
    """A checkout is CRLF on Windows and LF everywhere else. Source stamps must
    not depend on that, or every cross-platform commit turns all five contracts
    stale for the other platform."""

    def test_source_stamp_is_identical_for_crlf_and_lf(self):
        (ROOT / "build").mkdir(exist_ok=True)
        with tempfile.TemporaryDirectory(dir=ROOT / "build") as temporary:
            directory = Path(temporary)
            lf = directory / "sample.cpp"
            lf.write_bytes(b"int a = 1;\nint b = 2;\n")
            crlf = directory / "sample-crlf.cpp"
            crlf.write_bytes(b"int a = 1;\r\nint b = 2;\r\n")
            self.assertNotEqual(lf.read_bytes(), crlf.read_bytes())
            self.assertEqual(contract_extract.source(lf)["sha256"],
                             contract_extract.source(crlf)["sha256"])

    def test_check_passes_in_a_crlf_workspace(self):
        relative = (["tool/contract_extract.py"] + SOURCES +
                    ["contracts/" + name for name in GENERATED])
        with tempfile.TemporaryDirectory() as temporary:
            workspace = Path(temporary)
            for name in relative:
                target = workspace / name
                target.parent.mkdir(parents=True, exist_ok=True)
                shutil.copyfile(ROOT / name, target)
                to_crlf(target)
            self.assertIn(b"\r\n", (workspace / SOURCES[0]).read_bytes())
            result = subprocess.run(
                [sys.executable, str(workspace / "tool" / "contract_extract.py"), "--check"],
                capture_output=True,
                text=True,
                cwd=str(workspace),
            )
            self.assertEqual(result.returncode, 0, result.stderr)


if __name__ == "__main__":
    unittest.main()
