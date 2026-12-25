@echo off
rem Piece-gate shim (codex): blocks headless runs started by an AI unless they come through bin\piece.ps1.
rem People in a terminal are unaffected. Real codex: npm global, the native installer, or ~\tools\codex.
python -I "%~dp0ai_gate_check.py" codex %*
if errorlevel 2 exit /b 2
set "REAL="
for %%p in ("%APPDATA%\npm\codex.cmd" "%USERPROFILE%\.local\bin\codex.exe" "%USERPROFILE%\tools\codex\codex.exe") do if not defined REAL if exist "%%~p" set "REAL=%%~p"
if not defined REAL (echo codex: not found 1>&2 & exit /b 9009)
"%REAL%" %*
exit /b %errorlevel%