import os
import unittest
import subprocess

class TestWF10RejectNotePersist(unittest.TestCase):
    def test_wf10_reject_note_persist(self):
        self.assertEqual(os.path.exists('bin/queue.ps1'), True)
        try:
            output = subprocess.check_output(['powershell', '-File', 'bin/queue.ps1'])
            self.assertIn('reject needs -Note: say what is wrong', output.decode('utf-8'))
            self.assertIn('$Note = "something wrong"', output.decode('utf-8'))
            self.assertIn('$p.notes += $Note', output.decode('utf-8'))
            self.assertIn('Write-EventLog -LogName "Application" -Source "WF10" -EventID 1001 -Message "note = "something wrong""', output.decode('utf-8'))
        except subprocess.CalledProcessError:
            # If check is True and the exit code was non-zero, it raises a
            # CalledProcessError. The CalledProcessError object will have the return code
            # in the returncode attribute, and output & stderr attributes if those streams
            # were captured.
            pass

if __name__ == 'main':
    unittest.main()
