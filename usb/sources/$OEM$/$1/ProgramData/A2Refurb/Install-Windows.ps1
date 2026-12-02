# Install-Windows.ps1 — A2 refurb installation preflight, version 0.1
# READ-ONLY PROTOTYPE. Does NOT partition, format, wipe, or install Windows.
# Intended to be run from an elevated PowerShell session in full Windows.
# Windows Setup consumes autounattend.xml when booted from the installer USB;
# simply copying this script onto the USB does NOT cause it to execute.
[CmdletBinding()]
param([string]$ReportPath = "$env:PUBLIC\Documents\A2-Install-Preflight.json")
$ErrorActionPreference = 'Stop'
try {
    $system = Get-CimInstance Win32_ComputerSystem
    $bios = Get-CimInstance Win32_BIOS
    $disks = @(Get-CimInstance Win32_DiskDrive | ForEach-Object {
        [pscustomobject]@{
            Index = $_.Index
            Model = $_.Model
            SizeGB = [math]::Round($_.Size / 1GB, 1)
            InterfaceType = $_.InterfaceType
            PNPDeviceID = $_.PNPDeviceID
        }
    })
    $report = [ordered]@{
        Timestamp = (Get-Date).ToString('o')
        Computer = $env:COMPUTERNAME
        Manufacturer = $system.Manufacturer
        Model = $system.Model
        BIOSVersion = $bios.SMBIOSBIOSVersion
        DetectedDisks = $disks
        DesiredLocalUser = 'Owner'
        PlannedPartitionStyle = 'GPT'
        InstallationState = 'Preflight only — no disk modified, no Windows installation launched'
        RequirementsBeforeEnablingDestructiveInstall = @(
            'Verify the target internal NVMe by model and capacity, not Disk 0 alone',
            'Exclude the USB installer and any other attached storage',
            'Verify storage controller/UEFI settings for this specific HP or Dell model',
            'Validate Windows edition/licensing and image index',
            'Test the full unattended answer file and post-install automation on a spare device'
        )
    }
    $parent = Split-Path -Parent $ReportPath
    if ($parent -and !(Test-Path -LiteralPath $parent)) {
        New-Item -ItemType Directory -Path $parent -Force | Out-Null
    }
    $report | ConvertTo-Json -Depth 7 | Set-Content -LiteralPath $ReportPath -Encoding UTF8
    Write-Host "A2 installation preflight complete: $ReportPath"
    Write-Warning 'This script did not erase a drive or install Windows. The unattended installation workflow is not yet complete.'
} catch {
    Write-Error "Installation preflight failed: $($_.Exception.Message)"
    exit 1
}
