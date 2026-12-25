@echo off
rem Piece-gate shim (opencode): blocks headless runs started by an AI unless they come through bin\piece.ps1.
rem People in a terminal are unaffected. Real opencode: npm global, the native installer, or ~\tools\opencode.
python -I "%~dp0ai_gate_check.py" opencode %*
if errorlevel 2 exit /b 2
set "REAL="
for %%p in ("%APPDATA%\npm\opencode.cmd" "%USERPROFILE%\.local\bin\opencode.exe" "%USERPROFILE%\tools\opencode\opencode.exe") do if not defined REAL if exist "%%~p" set "REAL=%%~p"
if not defined REAL (echo opencode: not found 1>&2 & exit /b 9009)
"%REAL%" %*
exit /b %errorlevel%