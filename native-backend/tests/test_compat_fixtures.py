import json
import subprocess
import sys
import unittest
from pathlib import Path

ROOT = Path(__file__).resolve().parents[2]
FIXTURES = ROOT / "test" / "fixtures" / "ohos_native_compat"
REPORTS = ROOT / ".codeartsdoer" / "specs" / "ohos_native_backend" / "reports"


def load(path):
    return json.loads(path.read_text(encoding="utf-8"))


class CompatFixtureTest(unittest.TestCase):
    def test_generation_is_reproducible(self):
        result = subprocess.run(
            [sys.executable, str(FIXTURES / "generate.py"), "--check"],
            capture_output=True,
            text=True,
            cwd=str(ROOT),
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

    def test_matrix_covers_all_required_categories(self):
        expected = FIXTURES / "expected"
        for rel in (
            "config/missing_fields.expected.json",
            "config/unknown_fields.expected.json",
            "config/corrupt.expected.json",
            "har/multivalue.expected.json",
            "frames/websocket.expected.json",
            "frames/sse.expected.json",
            "favorites/favorites.expected.json",
            "scripts/sample.expected.json",
            "tools/operations.expected.json",
        ):
            self.assertTrue((expected / rel).exists(), rel)
        for rule in ("rewrite", "map", "scripts", "block", "breakpoint", "crypto", "hosts", "environment"):
            self.assertTrue((expected / "rules" / f"{rule}.expected.json").exists(), rule)

    def test_capture_and_favorite_boundaries(self):
        frames = load(FIXTURES / "expected" / "frames" / "websocket.expected.json")
        self.assertEqual(frames["frame_count"], 201)
        self.assertGreater(frames["total_bytes"], 1024 * 1024)
        self.assertEqual(frames["favorite_trim"]["max_frames"], 200)
        large = load(FIXTURES / "expected" / "frames" / "large_frame.expected.json")
        self.assertGreater(large["raw_bytes"], 4 * 1024 * 1024)
        self.assertTrue(large["exceeds_message_limit"])
        self.assertTrue(large["must_stream"])
        favorites = load(FIXTURES / "expected" / "favorites" / "favorites.expected.json")
        self.assertEqual(favorites["input_message_count"], 250)
        self.assertTrue(favorites["active_capture_must_not_trim"])
        sse = load(FIXTURES / "expected" / "frames" / "sse.expected.json")
        self.assertEqual(sse["event_count"], 200)
        self.assertTrue(sse["incremental"])

    def test_har_preserves_multivalue_headers_and_body_hash(self):
        har = load(FIXTURES / "expected" / "har" / "multivalue.expected.json")
        self.assertEqual(har["set_cookie_count"], 2)
        self.assertEqual(har["body_encoding"], "base64")
        self.assertTrue(har["order_matters"])

    def test_tools_cover_thirteen_operations(self):
        data = load(FIXTURES / "expected" / "tools" / "operations.expected.json")
        self.assertEqual(len(data["results"]), 13)
        self.assertEqual(data["results"]["hash.sha256"],
                         "6c4110cfe0e4292b6cbbec6cad96158ae0825d61a7969e3732b8317b4df25f2d")
        self.assertEqual(data["nondeterministic"], ["time.now"])

    def test_diff_ledger_has_no_unresolved_entries(self):
        text = (REPORTS / "compat-differences.md").read_text(encoding="utf-8")
        self.assertNotIn("unresolved", text.lower())
        self.assertIn("pending-legacy", text)
        self.assertIn("CD-001", text)

    def test_self_check_passes(self):
        result = subprocess.run(
            [sys.executable, str(FIXTURES / "compare.py"), "--self-check"],
            capture_output=True,
            text=True,
            cwd=str(ROOT),
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)


if __name__ == "__main__":
    unittest.main()