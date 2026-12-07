CreateObject("WScript.Shell").Run "pwsh.exe -NoProfile -NonInteractive -File """ & WScript.Arguments(0) & """", 0, True
