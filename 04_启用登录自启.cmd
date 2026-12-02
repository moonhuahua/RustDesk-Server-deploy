@echo off
setlocal
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Setup.ps1" -Stage Autostart
set "RD_EXIT=%ERRORLEVEL%"
echo.
if "%RD_EXIT%"=="3010" echo Please restart Windows, then run this file again.
pause
exit /b %RD_EXIT%
