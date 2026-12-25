here = CreateObject("Scripting.FileSystemObject").GetParentFolderName(WScript.ScriptFullName)
CreateObject("WScript.Shell").Run "pwsh -NoProfile -WindowStyle Hidden -File """ & here & "\remote-tunnel-keepalive.ps1"" keepalive", 0, False
