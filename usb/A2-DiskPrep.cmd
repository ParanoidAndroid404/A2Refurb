@echo off
setlocal EnableExtensions EnableDelayedExpansion
REM A2-DiskPrep.cmd - runs inside Windows Setup BEFORE anything is erased (called by autounattend.xml).
REM Uses only commands that exist inside Windows Setup: cmd built-ins, diskpart and wpeutil.
REM Finds the ONE internal drive (NVMe/SATA/RAID/SAS/ATA/SCSI) and partitions only that drive.
REM It never touches USB or SD drives, or the drive this file is on (the installer USB).
REM If it finds no internal drive, or more than one, it erases NOTHING, shows why, and waits.
set "USB=%~d0\"
set "L=%~d0"
set "L=!L:~0,1!"
set "WORK=X:\A2DiskPrep"
if not exist "%WORK%" mkdir "%WORK%"
set "LOG=%WORK%\A2-DiskPrep.log"
echo A2 disk prep: looking for the internal drive. Installer USB is %USB%
echo [%date% %time%] A2 disk prep started. Installer USB is %USB%>"%LOG%"
REM Storage drivers (Intel RST/VMD etc.). Many HP/Dell laptops hide the SSD from Windows Setup
REM until this driver is loaded. Put the driver folder(s) with .inf files in A2Drivers\Storage on the USB.
REM X:\A2Drivers is always created: autounattend.xml injects it into the installed Windows too.
if not exist "X:\A2Drivers" mkdir "X:\A2Drivers"
set "DRV=%USB%A2Drivers\Storage"
if exist "%DRV%\" (
  echo Loading storage drivers from the USB...
  echo Loading storage drivers from %DRV%>>"%LOG%"
  for /r "%DRV%" %%f in (*.inf) do (
    echo drvload %%~nxf>>"%LOG%"
    drvload "%%f" >>"%LOG%" 2>&1
  )
  xcopy "%DRV%" "X:\A2Drivers\" /e /i /q /y >>"%LOG%" 2>&1
  if errorlevel 1 robocopy "%DRV%" "X:\A2Drivers" /e /njh /njs >>"%LOG%" 2>&1
  >"%WORK%\rescan.txt" echo rescan
  diskpart /s "%WORK%\rescan.txt" >>"%LOG%" 2>&1
  ping -n 6 127.0.0.1 >nul 2>&1
) else (
  echo No A2Drivers\Storage folder on the USB; no extra storage drivers loaded.>>"%LOG%"
)
>"%WORK%\list.txt" echo list disk
diskpart /s "%WORK%\list.txt" >"%WORK%\list.out" 2>&1
type "%WORK%\list.out">>"%LOG%"
set COUNT=0
set "TARGET="
set "CANDIDATES="
for /f "usebackq tokens=1,2" %%a in ("%WORK%\list.out") do (
  if /i "%%a"=="Disk" if not "%%b"=="###" call :checkdisk %%b
)
echo Internal drives found: %COUNT% -%CANDIDATES%>>"%LOG%"
echo Internal drives found: %COUNT%
if not "%COUNT%"=="1" (
  echo STOPPED: expected exactly 1 internal drive, found %COUNT%. Nothing was erased.>>"%LOG%"
  if "%COUNT%"=="0" echo Setup cannot see the internal SSD. Put the Intel RST/VMD storage driver for this model in A2Drivers\Storage on the USB, or turn off Intel VMD/RST/Optane in the BIOS.>>"%LOG%"
  goto stop
)
(
echo select disk %TARGET%
echo clean
echo convert gpt
echo create partition primary size=1024
echo format quick fs=ntfs label="Recovery"
echo set id="de94bba4-06d1-4d40-a16a-bfd50179d6ac"
echo gpt attributes=0x8000000000000001
echo create partition efi size=260
echo format quick fs=fat32 label="System"
echo create partition msr size=16
echo create partition primary
echo format quick fs=ntfs label="Windows"
)>"%WORK%\prep.txt"
echo Partitioning disk %TARGET% only...
echo Partitioning disk %TARGET% only.>>"%LOG%"
diskpart /s "%WORK%\prep.txt" >>"%LOG%" 2>&1
if errorlevel 1 (
  echo STOPPED: diskpart reported an error while partitioning disk %TARGET%.>>"%LOG%"
  goto stop
)
echo [%date% %time%] Disk %TARGET% ready; Windows Setup will install to its Windows partition.>>"%LOG%"
copy /y "%LOG%" "%USB%A2-DiskPrep.log" >nul 2>&1
echo Disk %TARGET% is ready. Windows Setup is continuing.
exit /b 0

:stop
copy /y "%LOG%" "%USB%A2-DiskPrep-STOPPED.log" >nul 2>&1
echo.
echo ================================================================
echo  A2 DISK PREP STOPPED - NOTHING WAS ERASED.
echo  Found %COUNT% internal drive(s); exactly 1 is required.
echo  Details were saved to A2-DiskPrep-STOPPED.log on the USB.
echo  The computer will turn itself off in 60 seconds.
echo ================================================================
ping -n 61 127.0.0.1 >nul 2>&1
wpeutil shutdown
exit /b 1

:checkdisk
set "N=%~1"
>"%WORK%\detail.txt" echo select disk %N%
>>"%WORK%\detail.txt" echo detail disk
diskpart /s "%WORK%\detail.txt" >"%WORK%\detail.out" 2>&1
type "%WORK%\detail.out">>"%LOG%"
set "T="
set "MEDIA="
for /f "usebackq tokens=1,2,3 delims=: " %%a in ("%WORK%\detail.out") do (
  if /i "%%a"=="Type" if not defined T set "T=%%b"
  if /i "%%a"=="Volume" if /i "%%c"=="%L%" set "MEDIA=1"
)
set "OK="
for %%x in (NVMe SATA RAID SAS ATA SCSI) do if /i "%T%"=="%%x" set "OK=1"
if defined MEDIA set "OK="
if defined OK (
  set /a COUNT+=1
  set "TARGET=%N%"
  set "CANDIDATES=!CANDIDATES! %N%[%T%]"
  echo Disk %N% type %T%: internal drive candidate>>"%LOG%"
  echo   Disk %N% [%T%]: internal drive
) else if defined MEDIA (
  echo Disk %N% type %T%: skipped, this is the installer USB>>"%LOG%"
  echo   Disk %N% [%T%]: installer USB, skipped
) else (
  echo Disk %N% type %T%: skipped, not an internal drive>>"%LOG%"
  echo   Disk %N% [%T%]: skipped
)
exit /b 0
