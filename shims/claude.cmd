@echo off
rem Piece-gate shim (claude): blocks headless runs started by an AI unless they come through bin\piece.ps1.
rem People in a terminal are unaffected. Real claude: npm global, the native installer, or ~\tools\claude.
python -I "%~dp0ai_gate_check.py" claude %*
if errorlevel 2 exit /b 2
set "REAL="
for %%p in ("%APPDATA%\npm\claude.cmd" "%USERPROFILE%\.local\bin\claude.exe" "%USERPROFILE%\tools\claude\claude.exe") do if not defined REAL if exist "%%~p" set "REAL=%%~p"
if not defined REAL (echo claude: not found 1>&2 & exit /b 9009)
"%REAL%" %*
exit /b %errorlevel%