@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Import-Client.ps1"
set "RD_EXIT=%ERRORLEVEL%"
pause
exit /b %RD_EXIT%
