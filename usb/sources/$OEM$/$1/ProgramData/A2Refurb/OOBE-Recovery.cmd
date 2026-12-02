@echo off
setlocal EnableExtensions
REM Manual fallback for Windows 11 OOBE, if unattended OOBE handling fails.
REM This file does not simulate Shift+F10 or run automatically.
REM Run it from a command prompt in the interactive OOBE session.
set "LOGDIR=%ProgramData%\A2Refurb\Logs"
if not exist "%LOGDIR%" mkdir "%LOGDIR%" 2>nul
set "LOG=%LOGDIR%\OOBE-Recovery.log"
echo [%date% %time%] Requesting local-only OOBE flow.>>"%LOG%"
start "" "ms-cxh:localonly"
if errorlevel 1 (
  echo [%date% %time%] URI launch failed.>>"%LOG%"
  exit /b 1
)
echo [%date% %time%] URI launch requested; outcome not guaranteed.>>"%LOG%"
exit /b 0
