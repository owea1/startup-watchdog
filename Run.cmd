@echo off
title Startup Watchdog
if not exist "%~dp0StartupWatchdog.ps1" (
  echo Please extract the whole zip file to a folder first, then run this again.
  pause
  exit /b 1
)
"%SystemRoot%\System32\WindowsPowerShell\v1.0\powershell.exe" -NoProfile -ExecutionPolicy Bypass -File "%~dp0StartupWatchdog.ps1"
if errorlevel 1 echo Something went wrong. The message above says what.
pause
