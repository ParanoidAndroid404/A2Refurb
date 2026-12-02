# Cleanup-Manager.ps1: invoked by the A2Refurb-Cleanup scheduled task.
# Runs only after Finalize.ps1 has written a READY report and the controller
# has recorded Phase=Complete. Keeps C:\ProgramData\A2Refurb-Result.txt for QA.
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:ProgramData 'A2Refurb'
$stateFile = Join-Path $root 'postinstall-state.json'
$reportFile = Join-Path $env:ProgramData 'A2Refurb-Result.txt'
$taskName = 'A2Refurb-Cleanup'
try {
    if (-not (Test-Path -LiteralPath $stateFile -PathType Leaf)) { throw 'State file missing; refusing cleanup.' }
    if (-not (Test-Path -LiteralPath $reportFile -PathType Leaf)) { throw 'QA report missing; refusing cleanup.' }
    $state = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    $report = Get-Content -LiteralPath $reportFile -Raw
    if ($state.Phase -ne 'Complete') { throw "Phase is $($state.Phase), not Complete." }
    if ($report -notmatch '(?m)^Status: READY -') { throw 'QA report does not confirm READY.' }
    # Do not delete a working update controller or leave a pending reboot.
    $sys = New-Object -ComObject Microsoft.Update.SystemInfo
    $pending = [bool]$sys.RebootRequired -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') -or
        (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired')
    if ($pending) { throw 'Windows reports a pending reboot; refusing cleanup.' }
    foreach ($name in @('A2Refurb-PostInstall','A2Refurb-UpdateVisual')) {
        Unregister-ScheduledTask -TaskName $name -Confirm:$false -ErrorAction SilentlyContinue
    }
    # Use a detached batch file because this PowerShell process is executing
    # from the directory to be deleted. No customer files are touched.
    $batch = Join-Path $env:SystemRoot 'Temp\A2Refurb-Delete.cmd'
    $lines = @(
        '@echo off',
        'timeout /t 15 /nobreak >nul',
        'rmdir /s /q "%ProgramData%\A2Refurb"',
        'schtasks /Delete /TN "A2Refurb-Cleanup" /F >nul 2>&1',
        'del /f /q "%~f0"'
    )
    Set-Content -LiteralPath $batch -Value $lines -Encoding ASCII
    Start-Process -FilePath $env:ComSpec -ArgumentList ('/c "{0}"' -f $batch) -WindowStyle Hidden
} catch {
    $message = 'A2Refurb cleanup deferred: ' + $_.Exception.Message
    Write-Error $message
    # Leave scripts and task for troubleshooting; do not delete on failure.
    exit 1
}
