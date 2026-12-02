# A2-Bootstrap.ps1 - place at the ROOT of the Windows installation USB.
# Invoked by autounattend.xml in specialize as SYSTEM. No Wi-Fi secrets copied from USB.
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:ProgramData 'A2Refurb'
$log = Join-Path $env:SystemRoot 'Temp\A2-Bootstrap.log'
try {
    $usbRoot = Split-Path -Parent $PSCommandPath
    $source = Join-Path $usbRoot 'sources\$OEM$\$1\ProgramData\A2Refurb'
    if (-not (Test-Path -LiteralPath $source -PathType Container)) { throw "Missing script directory on USB: $source" }
    New-Item -Path $root -ItemType Directory -Force | Out-Null
    $required = @('Register-Startup.ps1','PostInstall.ps1','WiFi-Manager.ps1','Update-Manager.ps1','Power-Manager.ps1','Finalize.ps1')
    foreach ($name in $required) {
        $from = Join-Path $source $name
        if (-not (Test-Path -LiteralPath $from -PathType Leaf)) { throw "Missing USB script: $from" }
        Copy-Item -LiteralPath $from -Destination (Join-Path $root $name) -Force
    }
    # Do NOT copy A2Guest.xml to the installed Windows drive.
    & (Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe') -NoProfile -NonInteractive -ExecutionPolicy Bypass -File (Join-Path $root 'Register-Startup.ps1')
    if ($LASTEXITCODE -ne 0) { throw "Registration failed with exit code $LASTEXITCODE" }
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) Registered A2Refurb-PostInstall task."
    exit 0
} catch {
    Add-Content -LiteralPath $log -Value "$(Get-Date -Format o) ERROR: $($_.Exception.Message)"
    Write-Error $_
    exit 1
}
