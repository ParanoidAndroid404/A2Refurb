# Run once in Administrator PowerShell on the installed Windows computer.
# Place this file alongside PostInstall.ps1 and Update-Manager.ps1.
$ErrorActionPreference = 'Stop'
$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = [Security.Principal.WindowsPrincipal]::new($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) { throw 'Run as Administrator.' }
$source = Split-Path -Parent $MyInvocation.MyCommand.Path
$root = Join-Path $env:ProgramData 'A2Refurb'
if (-not (Test-Path (Join-Path $root 'WiFi-Manager.ps1'))) { throw "Existing A2Refurb installation not found at $root" }
foreach ($name in @('PostInstall.ps1','Update-Manager.ps1')) {
    $src = Join-Path $source $name
    if (-not (Test-Path $src)) { throw "Missing $src" }
    Copy-Item $src (Join-Path $root $name) -Force
}
# Revised helpers are copied when present next to this file; otherwise the installed copies are kept.
foreach ($name in @('Finalize.ps1','Power-Manager.ps1','WiFi-Manager.ps1','Update-Visual.ps1')) {
    $src = Join-Path $source $name
    if (Test-Path $src) { Copy-Item $src (Join-Path $root $name) -Force }
}
$statePath = Join-Path $root 'postinstall-state.json'
if (Test-Path $statePath) {
    $state = Get-Content $statePath -Raw | ConvertFrom-Json
    $state.Phase = 'Updating'
    $state.LastError = ''
    $state.UpdateAttempts = 0
    # Reset the newer retry counters too (added with -Force so older state files are accepted).
    foreach ($pair in @(@('FailedPhase',''),@('AttentionBoot',''),@('RebootsSinceAttention',0),@('NoProgressRestarts',0),
                        @('ConsecutiveFailures',0),@('AttemptsSinceProgress',0),@('RestartRequestedBoot',''),
                        @('CleanScans',0),@('FirstCleanScanAt',''))) {
        $state | Add-Member -NotePropertyName $pair[0] -NotePropertyValue $pair[1] -Force
    }
    $state | ConvertTo-Json -Depth 6 | Set-Content $statePath -Encoding UTF8
}
$task = 'A2Refurb-PostInstall'
$exe = "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe"
$action = New-ScheduledTaskAction -Execute $exe -Argument ('-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $root 'PostInstall.ps1'))
$trigger = New-ScheduledTaskTrigger -AtStartup
$system = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
$settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 12)
Register-ScheduledTask -TaskName $task -Action $action -Trigger $trigger -Principal $system -Settings $settings -Force | Out-Null
Start-ScheduledTask -TaskName $task
Write-Host 'Repair installed; A2Refurb-PostInstall started. Keep the USB connected and laptop plugged in.'
