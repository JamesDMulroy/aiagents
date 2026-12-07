from pathlib import Path
import re
import unittest


class OutsideFilesReportContractTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.source = (Path(__file__).parents[1] / "bin" / "piece.ps1").read_text(
            encoding="utf-8"
        )

    def test_outside_set_is_computed_against_allowed_files(self):
        self.assertRegex(
            self.source,
            re.compile(
                r"(?ms)^\$allowed\s*=\s*\$Files\b.*?"
                r"^\$outside\s*=.*?\$allowed\s*\|\s*Where-Object",
            ),
        )

    def test_nonempty_outside_set_emits_warning_report(self):
        self.assertRegex(
            self.source,
            re.compile(
                r'(?m)^if\s*\(\$outside\)\s*\{\s*'
                r'"--- WARNING: edits outside -Files \(review or revert\): '
                r'\$\(\$outside -join .*?\)"\s*\}'
            ),
        )


if __name__ == "__main__":
    unittest.main()
