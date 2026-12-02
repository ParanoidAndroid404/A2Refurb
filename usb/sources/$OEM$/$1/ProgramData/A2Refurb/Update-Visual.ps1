# Runs in the interactive Owner session; never as SYSTEM.
[CmdletBinding()]
param([int]$PollSeconds = 12)
$root = Join-Path $env:ProgramData 'A2Refurb'
$statePath = Join-Path $root 'postinstall-state.json'
$opened = $false
while ($true) {
    if (-not (Test-Path -LiteralPath $statePath)) { break }
    try {
        $state = Get-Content -LiteralPath $statePath -Raw | ConvertFrom-Json
        if ($state.Phase -in @('Complete','NeedsAttention','Finalizing')) { break }
        if ($state.Phase -eq 'Updating') {
            $internet = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object { $_.IPv4Connectivity -eq 'Internet' -or $_.IPv6Connectivity -eq 'Internet' }).Count -gt 0
            if ($internet -and -not $opened) {
                Start-Process 'ms-settings:windowsupdate'
                $opened = $true
            }
        }
    } catch { }
    Start-Sleep -Seconds $PollSeconds
}
if ($opened) {
    # Close only the Windows Settings application started for update monitoring.
    Get-Process SystemSettings -ErrorAction SilentlyContinue | Stop-Process -ErrorAction SilentlyContinue
}
