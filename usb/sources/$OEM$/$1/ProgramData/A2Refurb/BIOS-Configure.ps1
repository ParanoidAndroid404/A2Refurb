# BIOS-Configure.ps1 — HP/Dell BIOS preflight (prototype)
# This script intentionally does NOT change firmware settings.
# BIOS changes require model-specific, tested vendor commands and may require an admin password.
# Run in an elevated Windows PowerShell session on a test machine.
[CmdletBinding()]
param([string]$ReportPath = "$env:PUBLIC\Documents\BIOS-Preflight.json")
$ErrorActionPreference = 'Stop'
try {
    $system = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $model = Get-CimInstance Win32_ComputerSystemProduct
    $controllers = @(Get-CimInstance Win32_PnPEntity | Where-Object {
        $_.Name -match 'RAID|RST|VMD|AHCI|NVMe|NVM Express|Storage Controller'
    } | Select-Object Name, PNPDeviceID, Status)
    $manufacturer = [string]$system.Manufacturer
    $vendor = if ($manufacturer -match 'Dell') {'Dell'} elseif ($manufacturer -match 'HP|Hewlett') {'HP'} else {'Unsupported'}
    $report = [ordered]@{
        Timestamp = (Get-Date).ToString('o')
        Vendor = $vendor
        Manufacturer = $manufacturer
        Model = $system.Model
        ProductName = $model.Name
        ProductVersion = $model.Version
        BIOSVersion = $bios.SMBIOSBIOSVersion
        Controllers = $controllers
        ProposedAction = 'No changes performed; model-specific firmware procedure requires verification.'
        Result = if ($vendor -eq 'Unsupported') {'Unsupported manufacturer'} else {'Preflight only'}
    }
    $dir = Split-Path -Parent $ReportPath
    if ($dir -and !(Test-Path $dir)) { New-Item -ItemType Directory -Path $dir -Force | Out-Null }
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
    Write-Host "Detected $vendor $($system.Model); BIOS $($bios.SMBIOSBIOSVersion)"
    Write-Host "Preflight report: $ReportPath"
    Write-Warning 'No BIOS settings were changed. Do not assume AHCI is enabled.'
} catch {
    Write-Error "BIOS preflight failed: $($_.Exception.Message)"
    exit 1
}
