@echo off
setlocal
title Simulation Surveillance Robot Setup
powershell.exe -NoLogo -NoProfile -ExecutionPolicy Bypass -File "%~dp0setup_and_run.ps1" %*
set "RESULT=%ERRORLEVEL%"
if not "%RESULT%"=="0" (
  echo.
  echo Setup stopped with exit code %RESULT%. Read the message above, fix that item, then run this file again.
  echo.
  pause
)
exit /b %RESULT%
