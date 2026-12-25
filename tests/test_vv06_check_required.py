from pathlib import Path
import re
import unittest


class CheckRequiredSourceTest(unittest.TestCase):
    def test_missing_check_is_refused_unless_doc_is_set(self):
        source = Path(__file__).resolve().parents[1].joinpath("bin", "piece.ps1").read_text(encoding="utf-8")
        guard = re.search(r"(?m)^if\s*\(-not\s+\$Check\s+-and\s+-not\s+\$Doc\)\s*\{\s*Refuse\s+'([^']*)'\s*\}", source)
        self.assertIsNotNone(guard, "piece.ps1 must refuse a missing -Check unless -Doc is set")
        self.assertRegex(guard.group(1), r"(?i)-Check")
        self.assertRegex(guard.group(1), r"(?i)command that runs it")
