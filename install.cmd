@echo off
rem Startet install.ps1 ohne Execution-Policy-Probleme (Doppelklick moeglich)
powershell -NoProfile -ExecutionPolicy Bypass -File "%~dp0install.ps1" %*
echo.
pause
