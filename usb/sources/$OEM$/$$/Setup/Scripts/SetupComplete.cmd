@echo off
setlocal EnableExtensions
REM Windows Setup invokes this file only when installed at:
REM %WINDIR%\Setup\Scripts\SetupComplete.cmd
REM It is NOT executed merely because it is on the installer USB.
set "LOGDIR=%ProgramData%\A2Refurb\Logs"
if not exist "%LOGDIR%" mkdir "%LOGDIR%" 2>nul
set "LOG=%LOGDIR%\SetupComplete.log"
echo [%date% %time%] SetupComplete started.>>"%LOG%"
set "SCRIPT=%ProgramData%\A2Refurb\PostInstall.ps1"
if not exist "%SCRIPT%" (
  echo [%date% %time%] No PostInstall.ps1 staged at %SCRIPT%. No action taken.>>"%LOG%"
  exit /b 0
)
REM Only REGISTER the A2Refurb task here. Running the full update cycle inside SetupComplete
REM holds Windows Setup on "Getting ready" and can restart the PC before Setup has finished.
REM The task starts automatically at the first sign-in (and at every startup after that).
powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File "%SCRIPT%" -RegisterOnly >>"%LOG%" 2>&1
set "RC=%ERRORLEVEL%"
echo [%date% %time%] PostInstall exit code %RC%.>>"%LOG%"
exit /b %RC%
