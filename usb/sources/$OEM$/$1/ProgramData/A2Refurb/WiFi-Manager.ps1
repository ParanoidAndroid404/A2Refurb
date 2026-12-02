# A2 Wi-Fi connector. Credential-bearing A2Guest.xml stays on the USB.
# Usage: -Action Connect | Forget | Status. Run elevated / SYSTEM.
[CmdletBinding()]
param([ValidateSet('Connect','Forget','Status')][string]$Action='Connect',
      [string]$SSID='A2Guest',[int]$ConnectTimeoutSeconds=120)
# $SSID is the Wi-Fi PROFILE name inside A2Guest.xml (<name>A2Guest</name>), not the network name.
# The real network name and password live only in A2Guest.xml, so changing networks never needs a script edit.
# Connecting by profile name alone lets Windows use whatever network name the profile contains.
$ErrorActionPreference='Stop'
function Note($s) { Write-Output ('{0:u} {1}' -f (Get-Date),$s) }
function Online {
  # Network profile names can differ from the SSID; check connectivity separately.
  $w=Get-NetAdapter -Physical -ErrorAction SilentlyContinue | Where-Object {
    $_.InterfaceDescription -match 'Wireless|Wi-Fi|802\.11|Intel.*(AC|AX|BE)' -and $_.Status -eq 'Up'
  }
  if (-not $w) { return $false }
  return [bool](Get-NetConnectionProfile -ErrorAction SilentlyContinue | Where-Object {
    $_.InterfaceIndex -in @($w.ifIndex) -and $_.IPv4Connectivity -eq 'Internet'
  })
}
try {
  if ($Action -eq 'Connect') {
    $id=[Security.Principal.WindowsIdentity]::GetCurrent()
    $principal=New-Object Security.Principal.WindowsPrincipal($id)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
      throw 'Administrator or SYSTEM permissions required. Launch through elevated scheduled task.'
    }
  }
  if ($Action -eq 'Status') { if (Online) {Note 'Wi-Fi online';exit 0};exit 1 }
  if ($Action -eq 'Forget') {
    & netsh.exe wlan disconnect 2>$null | Out-Null
    & netsh.exe wlan delete profile "name=$SSID" 2>&1 | Out-Null
    # A missing profile is also a successful cleanup.
    Note "Requested removal of wireless profile $SSID"
    exit 0
  }
  if (Online) {Note 'Wireless internet already available';exit 0}
  # Service configuration requires elevation. Only change it when needed.
  $svc=Get-Service -Name WlanSvc -ErrorAction Stop
  if ($svc.Status -ne 'Running') {
    Start-Service -Name WlanSvc -ErrorAction Stop
  }
  # After the first import the profile is saved in Windows (user=all). Try it before requiring
  # the USB, so a removed USB no longer fails the connection after a restart.
  $end=(Get-Date).AddSeconds(45)
  do {
    & netsh.exe wlan connect "name=$SSID" 2>&1 | Out-Null
    Start-Sleep -Seconds 6
    if (Online) {Note 'Wireless internet connected using saved profile';exit 0}
  } while ((Get-Date) -lt $end)
  # Locate the profile on the installer USB (which can report as removable or fixed).
  # The credential-bearing XML is read in place and is never copied as a file.
  $candidate=$null
  foreach($disk in (Get-CimInstance Win32_LogicalDisk | Where-Object { $_.DriveType -in 2,3 -and $_.DeviceID -ne $env:SystemDrive })) {
    $p=Join-Path ($disk.DeviceID + '\\') 'A2Guest.xml'
    if(Test-Path -LiteralPath $p -PathType Leaf) {$candidate=$p;break}
  }
  if (-not $candidate) {throw 'A2Guest.xml not found at the root of a removable USB. Keep the installer USB plugged in.'}
  Note "Importing A2Guest Wi-Fi profile from removable USB."
  $response=& netsh.exe wlan add profile "filename=$candidate" user=all 2>&1
  if ($LASTEXITCODE -ne 0) {throw "Profile import failed: $($response -join ' ')"}
  $end=(Get-Date).AddSeconds($ConnectTimeoutSeconds)
  do {
    & netsh.exe wlan connect "name=$SSID" 2>&1 | Out-Null
    Start-Sleep -Seconds 6
    if (Online) {Note 'Wireless internet connected';exit 0}
  } while ((Get-Date) -lt $end)
  throw 'Could not establish Wi-Fi internet connectivity. Check SSID, password, adapter and access point.'
} catch {Note "ERROR: $($_.Exception.Message)";exit 1}
