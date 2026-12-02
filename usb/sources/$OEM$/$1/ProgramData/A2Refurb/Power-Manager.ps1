# Power-Manager.ps1 - Temporary power plan for unattended Windows updates.
# Run as Administrator on the installed Windows OS.
# Usage: .\Power-Manager.ps1 -Action Start
#        .\Power-Manager.ps1 -Action Restore
param(
    [ValidateSet('Start','Restore')]
    [string]$Action = 'Start'
)
$ErrorActionPreference = 'Stop'
$StateDir = Join-Path $env:ProgramData 'A2Refurb'
$StateFile = Join-Path $StateDir 'power-state.json'
$LogFile = Join-Path $StateDir 'power.log'
# Fast Startup turns a cold boot into a hibernate resume, which skips AtStartup scheduled tasks.
# It is disabled only while updating and restored to the customer's original value by -Restore.
$HiberbootKey = 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power'
New-Item -Path $StateDir -ItemType Directory -Force | Out-Null
function Log([string]$message) {
    ('{0:u} {1}' -f (Get-Date), $message) | Add-Content -Path $LogFile
}
function RunPowerCfg([string[]]$Arguments) {
    $output = & powercfg.exe @Arguments 2>&1
    if ($LASTEXITCODE -ne 0) { throw "powercfg $($Arguments -join ' ') failed: $output" }
    return ($output | Out-String)
}
function GetActiveGuid {
    $result = RunPowerCfg @('/getactivescheme')
    $match = [regex]::Match($result, '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}')
    if (-not $match.Success) { throw 'Unable to determine active power plan GUID.' }
    return $match.Value
}
try {
    if ($Action -eq 'Start') {
        if (Test-Path $StateFile) {
            Log 'Existing power state found; leaving temporary plan unchanged.'
            exit 0
        }
        $original = GetActiveGuid
        $result = RunPowerCfg @('/duplicatescheme', $original)
        $match = [regex]::Match($result, '[0-9a-fA-F]{8}-(?:[0-9a-fA-F]{4}-){3}[0-9a-fA-F]{12}')
        if (-not $match.Success) { throw 'Unable to identify temporary power plan.' }
        $temporary = $match.Value
        $hiberboot = (Get-ItemProperty -LiteralPath $HiberbootKey -Name HiberbootEnabled -ErrorAction SilentlyContinue).HiberbootEnabled
        $originalHiberboot = if ($null -eq $hiberboot) { -1 } else { [int]$hiberboot }
        # Save state BEFORE activating so the original plan can be restored after an outage.
        @{ OriginalGuid = $original; TemporaryGuid = $temporary; OriginalHiberboot = $originalHiberboot } |
            ConvertTo-Json | Set-Content -Path $StateFile -Encoding UTF8
        RunPowerCfg @('/changename', $temporary, 'A2 Temporary Updates') | Out-Null
        RunPowerCfg @('/setacvalueindex', $temporary, 'SUB_VIDEO', 'VIDEOIDLE', '0') | Out-Null
        RunPowerCfg @('/setdcvalueindex', $temporary, 'SUB_VIDEO', 'VIDEOIDLE', '0') | Out-Null
        RunPowerCfg @('/setacvalueindex', $temporary, 'SUB_SLEEP', 'STANDBYIDLE', '0') | Out-Null
        RunPowerCfg @('/setdcvalueindex', $temporary, 'SUB_SLEEP', 'STANDBYIDLE', '0') | Out-Null
        RunPowerCfg @('/setacvalueindex', $temporary, 'SUB_SLEEP', 'HIBERNATEIDLE', '0') | Out-Null
        RunPowerCfg @('/setdcvalueindex', $temporary, 'SUB_SLEEP', 'HIBERNATEIDLE', '0') | Out-Null
        RunPowerCfg @('/setactive', $temporary) | Out-Null
        Log "Temporary update plan active: $temporary; original: $original"
        Set-ItemProperty -LiteralPath $HiberbootKey -Name HiberbootEnabled -Value 0 -Type DWord
        Log "Fast Startup disabled for updates (original HiberbootEnabled: $originalHiberboot)"
    } else {
        if (-not (Test-Path $StateFile)) {
            Log 'No saved power state; nothing to restore.'
            exit 0
        }
        $state = Get-Content $StateFile -Raw | ConvertFrom-Json
        RunPowerCfg @('/setactive', [string]$state.OriginalGuid) | Out-Null
        if ([string]$state.TemporaryGuid -ne [string]$state.OriginalGuid) {
            RunPowerCfg @('/delete', [string]$state.TemporaryGuid) | Out-Null
        }
        if ($state.PSObject.Properties.Name -contains 'OriginalHiberboot') {
            if ([int]$state.OriginalHiberboot -lt 0) {
                Remove-ItemProperty -LiteralPath $HiberbootKey -Name HiberbootEnabled -ErrorAction SilentlyContinue
            } else {
                Set-ItemProperty -LiteralPath $HiberbootKey -Name HiberbootEnabled -Value ([int]$state.OriginalHiberboot) -Type DWord
            }
            Log "Restored Fast Startup setting (HiberbootEnabled: $($state.OriginalHiberboot))"
        }
        Remove-Item $StateFile -Force
        Log "Restored original power plan: $($state.OriginalGuid)"
    }
} catch {
    Log "ERROR: $($_.Exception.Message)"
    Write-Error $_
    exit 1
}
