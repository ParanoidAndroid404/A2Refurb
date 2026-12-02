# Finalize.ps1 - A2 refurbishment prototype cleanup.
# Run elevated on installed Windows only after update verification.
# Usage: powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Finalize.ps1
# This script does NOT itself verify Windows Update completion.
[CmdletBinding()]
param(
    [string]$ScriptDirectory = $PSScriptRoot,
    [switch]$UpdatesVerified
)
$ErrorActionPreference = 'Stop'
$stateDir = Join-Path $env:ProgramData 'A2Refurb'
# $PSScriptRoot can be empty when used as a param() default in Windows PowerShell 5.1,
# which made every Join-Path on $ScriptDirectory fail. Fall back to the script's own folder.
if (-not $ScriptDirectory) { $ScriptDirectory = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $ScriptDirectory) { $ScriptDirectory = $stateDir }
$logDir = Join-Path $stateDir 'Logs'
New-Item -ItemType Directory -Force -Path $logDir | Out-Null
$logFile = Join-Path $logDir 'Finalize.log'
$reportFile = Join-Path $env:ProgramData 'A2Refurb-Result.txt'
function Log([string]$message) {
    $line = '{0:u} {1}' -f (Get-Date), $message
    Add-Content -LiteralPath $logFile -Value $line
    Write-Host $line
}
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    throw 'Finalize.ps1 must run as Administrator.'
}
# Do not label an unverified machine ready. Caller must explicitly attest completion.
$issues = [System.Collections.Generic.List[string]]::new()
if (-not $UpdatesVerified) {
    $issues.Add('Update completion has not been verified. Run with -UpdatesVerified only after verification.')
}
$powerScript = Join-Path $ScriptDirectory 'Power-Manager.ps1'
if (Test-Path -LiteralPath $powerScript) {
    $ErrorActionPreference = 'Continue'
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $powerScript -Action Restore 2>&1 | ForEach-Object { Log "[Power-Manager] $_" }
    $powerCode = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($powerCode -ne 0) { $issues.Add('Failed to restore power settings.') }
} else { $issues.Add('Power-Manager.ps1 missing; cannot restore original power settings.') }
$wifiScript = Join-Path $ScriptDirectory 'WiFi-Manager.ps1'
if (Test-Path -LiteralPath $wifiScript) {
    $ErrorActionPreference = 'Continue'
    & powershell.exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $wifiScript -Action Forget 2>&1 | ForEach-Object { Log "[WiFi-Manager] $_" }
    $wifiCode = $LASTEXITCODE
    # Verify that the saved profile is absent, without requiring a WLAN scan.
    $profiles = (& netsh.exe wlan show profiles 2>&1) -join "`n"
    $ErrorActionPreference = 'Stop'
    if ($wifiCode -ne 0) { $issues.Add('Failed to forget A2Guest Wi-Fi.') }
    if ($profiles -match '(?im)^\s*(All User Profile|Current User Profile)\s*:\s*A2Guest\s*$') {
        $issues.Add('A2Guest wireless profile is still present after cleanup.')
    }
} else { $issues.Add('WiFi-Manager.ps1 missing; cannot forget Wi-Fi.') }
# Disable any temporary Winlogon auto-sign-in; do not set or store a password.
try {
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion\Winlogon'
    Set-ItemProperty -Path $key -Name AutoAdminLogon -Value '0' -Type String
    foreach ($name in @('DefaultPassword','AutoLogonCount','ForceAutoLogon')) {
        Remove-ItemProperty -Path $key -Name $name -ErrorAction SilentlyContinue
    }
    Log 'Disabled temporary automatic sign-in.'
} catch { $issues.Add("Unable to disable automatic sign-in: $($_.Exception.Message)") }
# Re-assert and verify the settings that must stay on the customer's machine.
try {
    if ((Get-TimeZone).Id -ne 'Eastern Standard Time') { Set-TimeZone -Id 'Eastern Standard Time' }
    if ((Get-TimeZone).Id -ne 'Eastern Standard Time') { $issues.Add('Time zone is not Eastern Time.') } else { Log 'Verified Eastern Time.' }
} catch { $issues.Add("Unable to verify time zone: $($_.Exception.Message)") }
try {
    $wuKey = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
    New-Item -Path $wuKey -Force | Out-Null
    New-ItemProperty -Path $wuKey -Name 'IsContinuousInnovationOptedIn' -PropertyType DWord -Value 1 -Force | Out-Null
    if ((Get-ItemProperty -Path $wuKey -Name 'IsContinuousInnovationOptedIn').IsContinuousInnovationOptedIn -ne 1) { $issues.Add('Latest-updates toggle is not on.') } else { Log 'Verified latest-updates toggle is on.' }
} catch { $issues.Add("Unable to verify latest-updates toggle: $($_.Exception.Message)") }
# Informational: updates Update-Manager excluded after repeated failures, and firmware
# held back because the machine was on battery. These are listed for QA; they do not block READY.
$updateNotes = [System.Collections.Generic.List[string]]::new()
try {
    $historyFile = Join-Path $stateDir 'update-failures.json'
    if (Test-Path -LiteralPath $historyFile) {
        $history = Get-Content -LiteralPath $historyFile -Raw | ConvertFrom-Json
        foreach ($p in $history.PSObject.Properties) {
            $e = $p.Value
            if ([int]$e.Failures -ge 3) { $updateNotes.Add("Excluded after $($e.Failures) failed attempts (last $($e.LastHResult)): $($e.Title)") }
            elseif ([int]$e.Successes -ge 2) { $updateNotes.Add("Re-offered after $($e.Successes) successful installs: $($e.Title)") }
        }
    }
    $resultFile = Join-Path $stateDir 'update-result.json'
    if (Test-Path -LiteralPath $resultFile) {
        $last = Get-Content -LiteralPath $resultFile -Raw | ConvertFrom-Json
        foreach ($t in @($last.SkippedPolicy)) { if ($t) { $updateNotes.Add("Not installed: $t") } }
    }
} catch { $updateNotes.Add("Update notes unavailable: $($_.Exception.Message)") }
$ready = ($issues.Count -eq 0)
$status = if ($ready) { 'READY - updates attested verified; cleanup succeeded' } else { 'NEEDS ATTENTION' }
$report = @(
    "A2 refurbishment report - $(Get-Date -Format o)",
    "Computer: $env:COMPUTERNAME",
    "Status: $status",
    'Note: Driver hardware functionality and Windows activation still require QA.',
    'Issues:'
) + $(if ($issues.Count -gt 0) { @($issues) } else { @('None reported') }) + @('Update notes:') + $(if ($updateNotes.Count -gt 0) { @($updateNotes) } else { @('None') })
$report | Set-Content -LiteralPath $reportFile -Encoding UTF8
Log "Report written to $reportFile; status: $status"
if (-not $ready) { exit 1 }
exit 0
