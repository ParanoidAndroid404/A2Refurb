# OOBE-AutoFallback.ps1
# Experimental fallback for Windows 11 OOBE network requirement.
# IMPORTANT: Must run in the INTERACTIVE OOBE USER SESSION.
# Copying this file to the USB or running it as SYSTEM does not trigger it.
# This script does not press Shift+F10 and cannot guarantee bypass on all builds.

param([ValidateRange(5,600)][int]$WaitSeconds = 60)

$ErrorActionPreference = 'Stop'
$logDir = Join-Path $env:ProgramData 'A2Refurb\Logs'
New-Item -Path $logDir -ItemType Directory -Force | Out-Null
$logFile = Join-Path $logDir 'OOBE-AutoFallback.log'
function Write-Log([string]$message) {
    "$(Get-Date -Format o) $message" | Add-Content -Path $logFile
}

Write-Log "Started; waiting $WaitSeconds seconds before attempting local-only OOBE flow."
Start-Sleep -Seconds $WaitSeconds

# Avoid launching the local-only dialog if the desktop is already available.
if (Get-Process -Name explorer -ErrorAction SilentlyContinue) {
    Write-Log 'Explorer running; assuming OOBE has completed. No action taken.'
    exit 0
}

try {
    Write-Log 'Attempting ms-cxh:localonly in current interactive session.'
    Start-Process -FilePath 'explorer.exe' -ArgumentList 'ms-cxh:localonly' -ErrorAction Stop
    Write-Log 'URI launch requested; success of OOBE bypass is not guaranteed.'
} catch {
    Write-Log "URI launch failed: $($_.Exception.Message)"
    exit 1
}
