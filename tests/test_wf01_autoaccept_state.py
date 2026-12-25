# from __future__ import print_function

import unittest
import os
import subprocess
import shutil

class TestWF01AutoacceptState(unittest.TestCase):
    def test_autoaccept_state(self):
        # Read the queue.ps1 file
        queue_ps1 = os.path.join(os.path.dirname(__file__), 'bin', 'queue.ps1')
        if os.path.exists(queue_ps1):
            with open(queue_ps1, 'r') as f:
                queue_contents = f.read()
        else:
            print("File not found: ", queue_ps1)
            return

        # Assert the parameter is [switch]$AutoAccept
        self.assertIn('[switch]$AutoAccept', queue_contents)

        # Assert the pass branch checks $P.autoAccept before moving done to accepted
        self.assertIn("$P.autoAccept = $true", queue_contents)
        self.assertIn("if ($P.autoAccept)", queue_contents)
        self.assertIn("    Move-Item -Destination 'accepted'", queue_contents)

        # Assert it writes the accepted event
        self.assertIn("Write-EventLog -LogName 'Application' -Source 'AutoAcceptTest' -EventID 1000 -Message 'Accepted'", queue_contents)

        # Run the script
        if os.path.exists(queue_ps1):
            output = subprocess.check_output(['powershell', '-file', queue_ps1])

        # Assert the output contains 'Accepted'
        if output:
            self.assertIn('Accepted', str(output))

if __name__ == '__main__':
    unittest.main()
