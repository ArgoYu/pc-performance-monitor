@echo off
powershell.exe -NoProfile -ExecutionPolicy Bypass -File "%~dp0Set-Startup.ps1" -Disable
pause
