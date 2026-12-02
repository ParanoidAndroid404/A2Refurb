# Read-only preflight for Windows 11 installation media.
# Run from Windows Setup WinPE PowerShell, if available, or full Windows.
$ErrorActionPreference = 'Stop'
Write-Host '=== A2 Refurb disk preflight (READ ONLY) ==='
$disks = Get-Disk | Sort-Object Number
$disks | Select-Object Number,FriendlyName,BusType,PartitionStyle,IsBoot,IsSystem,Size | Format-Table -AutoSize
$internal = @($disks | Where-Object { $_.BusType -in @('NVMe','SATA','RAID') -and $_.Size -gt 32GB })
if ($internal.Count -ne 1) {
  Write-Warning "Expected exactly one candidate internal disk; found $($internal.Count). STOP: no disk changes made."
  exit 2
}
$d = $internal[0]
Write-Host "Candidate internal disk: $($d.Number) | $($d.FriendlyName) | $([math]::Round($d.Size/1GB,1)) GB | $($d.BusType)"
Write-Host 'No partitions were modified. Verify this disk against the installed SSD before enabling unattended erasure.'
