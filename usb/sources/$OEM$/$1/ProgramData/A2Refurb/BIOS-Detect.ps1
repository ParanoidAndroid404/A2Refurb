# BIOS-Detect.ps1 - read-only HP/Dell inventory for Windows 11 refurbishment.
# Run in an elevated Windows PowerShell session after Windows boots.
# This script does not change BIOS settings, storage mode, or boot order.
$ErrorActionPreference = 'Stop'
try {
    $system = Get-CimInstance Win32_ComputerSystem
    $product = Get-CimInstance Win32_ComputerSystemProduct
    $bios = Get-CimInstance Win32_BIOS
    $disks = @(Get-CimInstance Win32_DiskDrive | Select-Object Index, Model, InterfaceType, Size, PNPDeviceID)
    $controllers = @(Get-CimInstance Win32_PnPEntity | Where-Object {
        $_.Name -match 'RAID|RST|VMD|AHCI|NVMe|Storage Controller'
    } | Select-Object Name, PNPDeviceID, Status)
    $manufacturer = [string]$system.Manufacturer
    $vendor = if ($manufacturer -match 'Dell') { 'Dell' } elseif ($manufacturer -match 'HP|Hewlett') { 'HP' } else { 'Unsupported/Unknown' }
    $report = [ordered]@{
        Timestamp = (Get-Date).ToString('o')
        Vendor = $vendor
        Manufacturer = $manufacturer
        Model = [string]$system.Model
        ProductNumber = [string]$product.Version
        BIOSVersion = [string]$bios.SMBIOSBIOSVersion
        SerialNumber = [string]$bios.SerialNumber
        FirmwareType = try { (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control' -ErrorAction Stop).PEFirmwareType } catch { $null }
        Disks = $disks
        StorageControllerCandidates = $controllers
        BIOSChangesApplied = $false
        Notes = 'Inventory only. RAID/RST/VMD/AHCI cannot be inferred reliably from controller names alone. Validate exact model and vendor-supported settings before making changes.'
    }
    $folder = Join-Path $env:ProgramData 'A2Refurb'
    New-Item -ItemType Directory -Path $folder -Force | Out-Null
    $path = Join-Path $folder 'bios-inventory.json'
    $report | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath $path -Encoding UTF8
    Write-Host "Inventory saved to $path"
    $report | ConvertTo-Json -Depth 6
} catch {
    Write-Error "BIOS inventory failed: $($_.Exception.Message)"
    exit 1
}
