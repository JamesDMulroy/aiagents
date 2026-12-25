import json
from pathlib import Path
import re
import unittest


ROOT = Path(__file__).resolve().parents[1]


class RoutingDefaultLevelShapeTests(unittest.TestCase):
    def test_default_config_has_required_level_rows(self):
        config = json.loads((ROOT / "config" / "routing.default.json").read_text(encoding="utf-8"))
        self.assertIn("levels", config)
        for level in ("1", "2", "3"):
            with self.subTest(level=level):
                self.assertIn(level, config["levels"])
                row = config["levels"][level]
                self.assertTrue({"what", "effort", "ladder"}.issubset(row))

    def test_set_route_reads_levels_and_ladder(self):
        source = (ROOT / "bin" / "queue.ps1").read_text(encoding="utf-8")
        match = re.search(r"(?ms)^function\s+Set-Route\s*\{(.*?)^\}", source)
        self.assertIsNotNone(match, "Set-Route function was not found")
        body = match.group(1)
        self.assertRegex(body, r"\$cfg\.levels\b")
        self.assertRegex(body, r"\$row\.ladder\b")


if __name__ == "__main__":
    unittest.main()
