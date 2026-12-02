# Register-Startup.ps1
# Run elevated in the installed Windows OS (not Windows PE).
# Registers PostInstall.ps1 to run as SYSTEM at every startup until it removes its own task.
[CmdletBinding()]
param([switch]$StartNow)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:ProgramData 'A2Refurb'
$controller = Join-Path $root 'PostInstall.ps1'
$taskName = 'A2Refurb-PostInstall'
$logDir = Join-Path $root 'Logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$logPath = Join-Path $logDir 'Register-Startup.log'
function Write-Log([string]$Message) {
    Add-Content -LiteralPath $logPath -Value ('{0:u} {1}' -f (Get-Date), $Message)
}
try {
    $current = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principalCheck = New-Object Security.Principal.WindowsPrincipal($current)
    if (-not $principalCheck.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Run this script elevated (Administrator or SYSTEM).'
    }
    if (-not (Test-Path -LiteralPath $controller -PathType Leaf)) {
        throw "Post-install controller missing: $controller"
    }
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    # PostInstall.ps1 owns the task definition (startup + sign-in triggers, battery settings), so the
    # task is identical no matter which entry point registers it.
    $ErrorActionPreference = 'Continue'
    $out = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $controller -RegisterOnly 2>&1
    $code = $LASTEXITCODE
    $ErrorActionPreference = 'Stop'
    if ($code -ne 0) { throw "PostInstall.ps1 -RegisterOnly failed (exit $code): $($out -join ' ')" }
    Write-Log "Registered $taskName for startup and sign-in."
    # Start immediately on first registration; the AtStartup trigger handles later reboots.
    # -StartNow remains accepted for compatibility with existing bootstrap callers.
    Start-ScheduledTask -TaskName $taskName -ErrorAction Stop
    Write-Log "Started $taskName immediately after registration."
    exit 0
} catch {
    Write-Log "ERROR: $($_.Exception.Message)"
    Write-Error $_
    exit 1
}
