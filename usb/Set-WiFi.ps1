# Set-WiFi.ps1 - A2Refurb Wi-Fi setup window.
# Double-click Set-WiFi.cmd (next to this file on the USB root) to open it.
# Writes A2Guest.xml next to this script. The previous A2Guest.xml is backed up first
# to the A2Guest-backups folder. Nothing is changed on this computer; only the USB file is written.
param([switch]$NoGui, [string]$Ssid, [string]$Password, [ValidateSet('WPA3/WPA2','WPA2','Open')][string]$Security = 'WPA3/WPA2', [string]$Folder)
$ErrorActionPreference = 'Stop'
if (-not $Folder) { $Folder = $PSScriptRoot }
if (-not $Folder) { $Folder = Split-Path -Parent $MyInvocation.MyCommand.Path }
$xmlPath = Join-Path $Folder 'A2Guest.xml'

function Get-CurrentWiFi([string]$path) {
    # Returns the current network name, password and security from A2Guest.xml (if any).
    $r = @{ Ssid = ''; Password = ''; Security = 'WPA3/WPA2' }
    if (-not (Test-Path -LiteralPath $path)) { return $r }
    try {
        [xml]$x = Get-Content -LiteralPath $path -Raw -Encoding UTF8
        $ns = New-Object Xml.XmlNamespaceManager($x.NameTable)
        $ns.AddNamespace('w', 'http://www.microsoft.com/networking/WLAN/profile/v1')
        $n = $x.SelectSingleNode('//w:SSIDConfig/w:SSID/w:name', $ns)
        if ($n) { $r.Ssid = $n.InnerText }
        $k = $x.SelectSingleNode('//w:sharedKey/w:keyMaterial', $ns)
        if ($k) { $r.Password = $k.InnerText }
        $a = $x.SelectSingleNode('//w:authEncryption/w:authentication', $ns)
        if ($a) { $r.Security = switch ($a.InnerText) { 'WPA2PSK' { 'WPA2' } 'open' { 'Open' } default { 'WPA3/WPA2' } } }
        if ($r.Ssid -match '^YOUR_') { $r.Ssid = '' }
        if ($r.Password -match '^YOUR_') { $r.Password = '' }
    } catch { }
    return $r
}

function Test-WiFiInput([string]$ssid, [string]$password, [string]$security) {
    # Returns an error message, or '' when the input is valid.
    if ([string]::IsNullOrWhiteSpace($ssid)) { return 'Enter the Wi-Fi network name.' }
    if ([Text.Encoding]::UTF8.GetByteCount($ssid) -gt 32) { return 'The Wi-Fi name is too long (32 bytes max).' }
    if ($security -ne 'Open') {
        if ($password.Length -lt 8 -or $password.Length -gt 63) { return 'The Wi-Fi password must be 8 to 63 characters.' }
    }
    return ''
}

function New-WiFiProfileXml([string]$ssid, [string]$password, [string]$security) {
    $esc = { param($s) [Security.SecurityElement]::Escape($s) }
    $hex = (([Text.Encoding]::UTF8.GetBytes($ssid)) | ForEach-Object { $_.ToString('X2') }) -join ''
    if ($security -eq 'Open') {
        $sec = @"
			<authEncryption>
				<authentication>open</authentication>
				<encryption>none</encryption>
				<useOneX>false</useOneX>
			</authEncryption>
"@
    } else {
        $auth = if ($security -eq 'WPA2') { 'WPA2PSK' } else { 'WPA3SAE' }
        $transition = if ($security -eq 'WPA2') { '' } else { "`r`n				<transitionMode xmlns=`"http://www.microsoft.com/networking/WLAN/profile/v4`">true</transitionMode>" }
        $sec = @"
			<authEncryption>
				<authentication>$auth</authentication>
				<encryption>AES</encryption>
				<useOneX>false</useOneX>$transition
			</authEncryption>
			<sharedKey>
				<keyType>passPhrase</keyType>
				<protected>false</protected>
				<keyMaterial>$(& $esc $password)</keyMaterial>
			</sharedKey>
"@
    }
    return @"
<?xml version="1.0"?>
<WLANProfile xmlns="http://www.microsoft.com/networking/WLAN/profile/v1">
	<!-- Written by Set-WiFi.ps1. Keep this profile name as A2Guest; the scripts connect to and delete it by this name. -->
	<name>A2Guest</name>
	<SSIDConfig>
		<SSID>
			<hex>$hex</hex>
			<name>$(& $esc $ssid)</name>
		</SSID>
	</SSIDConfig>
	<connectionType>ESS</connectionType>
	<connectionMode>auto</connectionMode>
	<MSM>
		<security>
$sec		</security>
	</MSM>
	<MacRandomization xmlns="http://www.microsoft.com/networking/WLAN/profile/v3">
		<enableRandomization>false</enableRandomization>
	</MacRandomization>
</WLANProfile>
"@
}

function Save-WiFiProfile([string]$path, [string]$ssid, [string]$password, [string]$security) {
    # Backs up the existing file, then writes the new one. Returns the backup path ('' if none).
    $content = New-WiFiProfileXml $ssid $password $security
    [void]([xml]$content)   # refuse to write anything that is not valid XML
    $backup = ''
    if (Test-Path -LiteralPath $path) {
        $dir = Join-Path (Split-Path -Parent $path) 'A2Guest-backups'
        New-Item -ItemType Directory -Path $dir -Force | Out-Null
        $backup = Join-Path $dir ('A2Guest-{0:yyyyMMdd-HHmmss}.xml' -f (Get-Date))
        Copy-Item -LiteralPath $path -Destination $backup -Force
    }
    $tmp = "$path.tmp"
    [IO.File]::WriteAllText($tmp, ($content -replace "`r?`n", "`r`n"), (New-Object Text.UTF8Encoding($false)))
    Move-Item -LiteralPath $tmp -Destination $path -Force
    return $backup
}

if ($NoGui) {
    $err = Test-WiFiInput $Ssid $Password $Security
    if ($err) { Write-Error $err; exit 1 }
    $b = Save-WiFiProfile $xmlPath $Ssid $Password $Security
    Write-Output "Saved $xmlPath$(if ($b) { " (previous version backed up to $b)" })"
    exit 0
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()
$current = Get-CurrentWiFi $xmlPath

$form = New-Object Windows.Forms.Form
$form.Text = 'A2Refurb - Wi-Fi setup'
$form.ClientSize = New-Object Drawing.Size(440, 300)
$form.StartPosition = 'CenterScreen'
$form.FormBorderStyle = 'FixedDialog'
$form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font('Segoe UI', 10)

function Add-Label($text, $y, $h = 22) {
    $l = New-Object Windows.Forms.Label
    $l.Text = $text; $l.Location = New-Object Drawing.Point(20, $y); $l.Size = New-Object Drawing.Size(400, $h)
    $form.Controls.Add($l); return $l
}
[void](Add-Label 'The laptops will use this Wi-Fi to download updates.' 12)
[void](Add-Label 'Wi-Fi network name (exactly as it appears, case-sensitive):' 44)
$ssidBox = New-Object Windows.Forms.TextBox
$ssidBox.Location = New-Object Drawing.Point(20, 68); $ssidBox.Size = New-Object Drawing.Size(400, 26); $ssidBox.Text = $current.Ssid
$form.Controls.Add($ssidBox)

[void](Add-Label 'Password:' 104)
$passBox = New-Object Windows.Forms.TextBox
$passBox.Location = New-Object Drawing.Point(20, 128); $passBox.Size = New-Object Drawing.Size(400, 26)
$passBox.UseSystemPasswordChar = $true; $passBox.Text = $current.Password
$form.Controls.Add($passBox)
$show = New-Object Windows.Forms.CheckBox
$show.Text = 'Show password'; $show.Location = New-Object Drawing.Point(20, 158); $show.Size = New-Object Drawing.Size(150, 24)
$show.Add_CheckedChanged({ $passBox.UseSystemPasswordChar = -not $show.Checked })
$form.Controls.Add($show)

[void](Add-Label 'Security:' 190 22)
$secBox = New-Object Windows.Forms.ComboBox
$secBox.DropDownStyle = 'DropDownList'
$secBox.Location = New-Object Drawing.Point(100, 187); $secBox.Size = New-Object Drawing.Size(320, 26)
[void]$secBox.Items.AddRange(@('WPA3/WPA2', 'WPA2', 'Open'))
$secBox.SelectedItem = $current.Security
$secBox.Add_SelectedIndexChanged({ $passBox.Enabled = ($secBox.SelectedItem -ne 'Open'); $show.Enabled = $passBox.Enabled })
$form.Controls.Add($secBox)
$hint = Add-Label 'WPA3/WPA2 works with almost every router. Pick WPA2 only for older routers.' 218 22
$hint.ForeColor = [Drawing.Color]::DimGray; $hint.Font = New-Object Drawing.Font('Segoe UI', 8.5)

$save = New-Object Windows.Forms.Button
$save.Text = 'Save'; $save.Location = New-Object Drawing.Point(234, 252); $save.Size = New-Object Drawing.Size(90, 32)
$cancel = New-Object Windows.Forms.Button
$cancel.Text = 'Cancel'; $cancel.Location = New-Object Drawing.Point(330, 252); $cancel.Size = New-Object Drawing.Size(90, 32)
$cancel.Add_Click({ $form.Close() })
$save.Add_Click({
    $sec = [string]$secBox.SelectedItem
    $err = Test-WiFiInput $ssidBox.Text $passBox.Text $sec
    if ($err) { [void][Windows.Forms.MessageBox]::Show($err, 'A2Refurb', 'OK', 'Warning'); return }
    try {
        $b = Save-WiFiProfile $xmlPath $ssidBox.Text $passBox.Text $sec
        $msg = "Saved. The laptops will connect to `"$($ssidBox.Text)`"."
        if ($b) { $msg += "`n`nThe previous settings were backed up to:`n$b" }
        [void][Windows.Forms.MessageBox]::Show($msg, 'A2Refurb', 'OK', 'Information')
        $form.Close()
    } catch {
        [void][Windows.Forms.MessageBox]::Show("Could not save A2Guest.xml:`n$($_.Exception.Message)", 'A2Refurb', 'OK', 'Error')
    }
})
$form.Controls.AddRange(@($save, $cancel))
$form.AcceptButton = $save; $form.CancelButton = $cancel
[void]$form.ShowDialog()
