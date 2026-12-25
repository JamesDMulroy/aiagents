here = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
CreateObject("WScript.Shell").Run "pwsh -NoProfile -WindowStyle Hidden -File """ & here & "\leadpc-runner-keepalive.ps1"" keepalive", 0, False
