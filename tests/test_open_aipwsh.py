import importlib.machinery
import os
from pathlib import Path
import unittest


if os.name != "nt":
    raise unittest.SkipTest("Windows-only launcher")

ROOT = Path(__file__).resolve().parent.parent
launcher = importlib.machinery.SourceFileLoader(
    "open_aipwsh", str(ROOT / "bin" / "open-aipwsh.pyw")
).load_module()


class NativeLaunchTests(unittest.TestCase):
    def test_one_command_builds_shell_and_footer_with_same_token(self):
        token = "a" * 32
        args = launcher.command("new", False, 0.2, token)
        self.assertEqual(args[:4], [str(launcher.WT), "-w", f"ai-{token}", "new-tab"])
        self.assertEqual(args.count(";"), 2)
        self.assertEqual(args.count(token), 2)
        self.assertEqual(args[args.index(";") + 1], "split-pane")
        self.assertIn("footer-view.cjs", " ".join(args))
        self.assertIn("-NoPanel", args)
        self.assertEqual(args[-2:], ["move-focus", "up"])

    def test_admin_uses_red_admin_shell_and_smaller_footer_profile(self):
        args = launcher.command("0", True, 0.2, "b" * 32)
        self.assertEqual(args.count("AI PowerShell (Admin)"), 1)
        self.assertEqual(args.count("AI PowerShell Footer (Admin)"), 1)
        self.assertEqual(args.count("#A64444"), 2)


if __name__ == "__main__":
    unittest.main()
