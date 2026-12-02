# Start-PostInstall.ps1
# Bootstrap for an installed Windows system. Run elevated as Administrator or SYSTEM.
# Requires Register-Startup.ps1 and PostInstall.ps1 in the same folder.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:ProgramData 'A2Refurb'
$logDir = Join-Path $root 'Logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$log = Join-Path $logDir 'Start-PostInstall.log'
try {
    $register = Join-Path $root 'Register-Startup.ps1'
    $controller = Join-Path $root 'PostInstall.ps1'
    if (-not (Test-Path -LiteralPath $register -PathType Leaf)) { throw "Missing $register" }
    if (-not (Test-Path -LiteralPath $controller -PathType Leaf)) { throw "Missing $controller" }
    $powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    & $powershell -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $register -StartNow *>> $log
    if ($LASTEXITCODE -ne 0) { throw "Register-Startup.ps1 exited with code $LASTEXITCODE" }
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) Startup task registered and launch requested."
    exit 0
} catch {
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) ERROR: $($_.Exception.Message)"
    Write-Error $_
    exit 1
}
