from pathlib import Path
import re
import unittest


class EmptyFilesRefusalTest(unittest.TestCase):
    def test_empty_files_refuses_with_one_to_three_files_message(self):
        source = (Path(__file__).resolve().parents[1] / "bin" / "piece.ps1").read_text(encoding="utf-8")
        self.assertRegex(
            source,
            re.compile(
                r"if\s*\(\s*\$Files\.Count\s*-lt\s*1\s*\)\s*\{\s*Refuse\s+'name the 1-3 files the worker may create or edit \(-Files\)\.'\s*\}",
                re.IGNORECASE | re.DOTALL,
            ),
        )


if __name__ == "__main__":
    unittest.main()
