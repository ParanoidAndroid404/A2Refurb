# A2 Refurb post-install controller - baseline 2026-11-06 (10,807 bytes) + restart/verification fixes 2026-11-24
# Requires Power-Manager.ps1, WiFi-Manager.ps1, Update-Manager.ps1, Finalize.ps1
# Run elevated. Does not install Windows, modify BIOS, or erase disks.
[CmdletBinding()]
param(
    [int]$MaxReboots = 20,              # restarts allowed since the last attention reset
    [int]$MaxUpdateAttempts = 30,       # Update-Manager runs allowed without any update installing
    [int]$MaxNoProgressRestarts = 5,    # consecutive restarts with no update installed in between
    [int]$MaxConsecutiveFailures = 5,   # transient failures in one boot before a self-healing restart
    [int]$RequiredCleanScans = 2,       # successful empty scans required before finalizing
    [int]$VerifyDelayMinutes = 10,      # minimum spacing between the first and last clean scan
    [switch]$RegisterOnly               # register the resume task and exit (used by SetupComplete.cmd and Register-Startup.ps1)
)
$ErrorActionPreference = 'Stop'
$root = Join-Path $env:ProgramData 'A2Refurb'
$logs = Join-Path $root 'Logs'
$stateFile = Join-Path $root 'postinstall-state.json'
$updateResultFile = Join-Path $root 'update-result.json'
$taskName = 'A2Refurb-PostInstall'
New-Item -ItemType Directory -Path $logs -Force | Out-Null
$logFile = Join-Path $logs 'PostInstall.log'

function Log([string]$message) {
    $line = '{0:u} {1}' -f (Get-Date), $message
    Add-Content -LiteralPath $logFile -Value $line
    Write-Host $line
}
function Save-State {
    $tmp = "$stateFile.tmp"
    $script:state | ConvertTo-Json -Depth 5 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $stateFile -Force
}
function Initialize-StateFields {
    # State files written by earlier revisions lack the newer fields; ConvertFrom-Json objects
    # throw when an unknown property is assigned, so add any missing field with its default.
    $defaults = [ordered]@{
        Phase = 'Initialize'; Reboots = 0; UpdateAttempts = 0; LastError = ''; Started = (Get-Date).ToString('o')
        FailedPhase = ''; AttentionBoot = ''; RebootsSinceAttention = 0; NoProgressRestarts = 0
        ProgressSinceRestart = $false; AttemptsSinceProgress = 0; ConsecutiveFailures = 0
        CleanScans = 0; FirstCleanScanAt = ''; UpdatesInstalled = 0
        RestartRequestedAt = ''; RestartRequestedBoot = ''; LastRestartReason = ''
        FinalRestartDone = $false
    }
    $names = @($script:state.PSObject.Properties | ForEach-Object { $_.Name })
    foreach ($k in $defaults.Keys) {
        if ($names -notcontains $k) { $script:state | Add-Member -NotePropertyName $k -NotePropertyValue $defaults[$k] }
    }
}
function Run-Script([string]$file, [string[]]$arguments = @()) {
    $path = Join-Path $root $file
    if (-not (Test-Path -LiteralPath $path)) { throw "Missing required script: $path" }
    Log "Starting $file $($arguments -join ' ')"
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    # Capture child output separately; never return log lines as function output.
    # Windows PowerShell 5.1 turns a child's stderr line into a TERMINATING error when
    # 2>&1 is combined with ErrorActionPreference=Stop, which aborted the controller with
    # exit 1 even though the child finished. Relax the preference only around the call.
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $output = & $exe -NoProfile -NonInteractive -ExecutionPolicy Bypass -File $path @arguments 2>&1
        $code = [int]$LASTEXITCODE
    } finally { $ErrorActionPreference = $previousPreference }
    foreach ($line in $output) { Log "[$file] $line" }
    Log "$file exit code: $code"
    return $code
}
# --- Shared with Update-Manager.ps1: keep Get-BootId and Get-PendingRebootSignals identical in both files. ---
function Get-BootId {
  # A volatile registry key disappears at every restart, so its GUID identifies the current boot
  # without depending on LastBootUpTime (which can shift after a clock resync).
  try {
    $hklm=[Microsoft.Win32.Registry]::LocalMachine
    $key=$hklm.OpenSubKey('SOFTWARE\A2Refurb-BootSession',$true)
    if($null -eq $key){
      $key=$hklm.CreateSubKey('SOFTWARE\A2Refurb-BootSession',[Microsoft.Win32.RegistryKeyPermissionCheck]::ReadWriteSubTree,[Microsoft.Win32.RegistryOptions]::Volatile)
    }
    try {
      $id=[string]$key.GetValue('BootId','')
      if(-not $id){$id=[guid]::NewGuid().ToString();$key.SetValue('BootId',$id)}
      return $id
    } finally {$key.Close()}
  } catch {
    return ('boot-' + (Get-CimInstance Win32_OperatingSystem).LastBootUpTime.ToUniversalTime().ToString('yyyyMMddHHmm'))
  }
}
function Get-PendingRebootSignals {
  # Strong signals only. PendingFileRenameOperations and UpdateExeVolatile are logged by the caller
  # as informational because unrelated components can leave them populated across restarts,
  # which previously caused restart loops that consumed the reboot budget.
  $signals=New-Object System.Collections.Generic.List[string]
  $keys=[ordered]@{
    'CBS RebootPending'='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending'
    'CBS RebootInProgress'='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootInProgress'
    'CBS PackagesPending'='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\PackagesPending'
    'WU Auto Update RebootRequired'='HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired'
  }
  foreach($name in $keys.Keys){ if(Test-Path -LiteralPath $keys[$name]){ $signals.Add($name) } }
  try {
    $sysInfo=New-Object -ComObject Microsoft.Update.SystemInfo
    if($sysInfo.RebootRequired){ $signals.Add('WUA SystemInfo.RebootRequired') }
  } catch { }
  try {
    # Updates installed by this script OR by the Windows Update orchestrator (Settings page) that
    # are waiting for a restart. Offline search uses the local WUA datastore and is fast.
    $searcher=(New-Object -ComObject Microsoft.Update.Session).CreateUpdateSearcher()
    $searcher.Online=$false
    $pending=$searcher.Search('RebootRequired=1')
    if($pending.Updates.Count -gt 0){ $signals.Add("WUA updates awaiting restart: $($pending.Updates.Count)") }
  } catch { }
  return $signals.ToArray()
}
# --- end shared section ---
function Test-PendingReboot {
    $signals = @(Get-PendingRebootSignals)
    if ($signals.Count -gt 0) { Log "Pending restart signals: $($signals -join '; ')"; return $true }
    return $false
}
function Get-Elapsed([string]$isoTime) {
    if (-not $isoTime) { return [timespan]::Zero }
    try {
        $t = [datetime]::Parse($isoTime, [Globalization.CultureInfo]::InvariantCulture, [Globalization.DateTimeStyles]::RoundtripKind)
        return ((Get-Date) - $t)
    } catch { return [timespan]::Zero }
}
function Set-WindowsBootFirst {
    # The installer USB stays plugged in for the whole run. If the firmware boots the USB before the
    # internal drive (some HP models, or after a BIOS update resets the order), every restart lands in
    # Windows Setup, and autounattend.xml wipes disk 0 and reinstalls. Keep Windows Boot Manager first.
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    try {
        $out = & "$env:SystemRoot\System32\bcdedit.exe" /set '{fwbootmgr}' displayorder '{bootmgr}' /addfirst 2>&1
        if ($LASTEXITCODE -eq 0) { Log 'Windows Boot Manager set first in firmware boot order.' }
        else { Log "Could not set boot order (bcdedit exit $LASTEXITCODE): $($out -join ' ')" }
    } catch { Log "Could not set boot order: $($_.Exception.Message)" }
    finally { $ErrorActionPreference = $previousPreference }
}
function Wait-WUIdle([int]$maxMinutes = 30) {
    # Windows' own updater (the Settings page engine) installs in the background. Installing at the
    # same time causes "We can't install some updates because other updates are in progress" (Retry).
    $end = (Get-Date).AddMinutes($maxMinutes)
    $logged = $false
    while ((Get-Date) -lt $end) {
        $busy = $false
        try { $busy = [bool](New-Object -ComObject Microsoft.Update.Installer).IsBusy } catch { return }
        if (-not $busy) { if ($logged) { Log 'Windows Update is idle; continuing.' }; return }
        if (-not $logged) { Log 'Windows Update is busy installing; waiting so installs do not collide.'; $logged = $true }
        Start-Sleep -Seconds 30
    }
    Log "Windows Update still busy after $maxMinutes minutes; continuing anyway."
}
function Assert-ResumeTask {
    # Never restart unless the resume task is present and enabled.
    $task = Get-ScheduledTask -TaskName $taskName -ErrorAction SilentlyContinue
    if ($null -eq $task) { Log 'Resume task missing before restart; re-registering.'; Register-ResumeTask; return }
    if ($task.State -eq 'Disabled') { Log 'Resume task disabled before restart; enabling.'; Enable-ScheduledTask -TaskName $taskName | Out-Null }
}
function Request-ControlledRestart([string]$reason, [switch]$Planned) {
    $state.Reboots = [int]$state.Reboots + 1
    $state.RebootsSinceAttention = [int]$state.RebootsSinceAttention + 1
    if ([bool]$state.ProgressSinceRestart -or $Planned) { $state.NoProgressRestarts = 0 }
    else { $state.NoProgressRestarts = [int]$state.NoProgressRestarts + 1 }
    if ([int]$state.RebootsSinceAttention -gt $MaxReboots) { Mark-Attention "Maximum update reboots exceeded ($reason)." }
    if ([int]$state.NoProgressRestarts -gt $MaxNoProgressRestarts) {
        Mark-Attention "$($state.NoProgressRestarts) consecutive restarts without any update installing ($reason)."
    }
    $state.ProgressSinceRestart = $false
    $state.ConsecutiveFailures = 0
    $state.CleanScans = 0
    $state.FirstCleanScanAt = ''
    $state.LastError = ''
    Assert-ResumeTask
    Set-WindowsBootFirst
    $state.RestartRequestedAt = (Get-Date).ToString('o')
    $state.RestartRequestedBoot = $script:bootId
    $state.LastRestartReason = $reason
    Save-State
    Log "Restarting ($($state.RebootsSinceAttention)/$MaxReboots; no-progress $($state.NoProgressRestarts)/$MaxNoProgressRestarts; total $($state.Reboots)): $reason"
    $previousPreference = $ErrorActionPreference
    $ErrorActionPreference = 'Continue'
    $shutdownExe = "$env:SystemRoot\System32\shutdown.exe"
    $comment = 'A2Refurb: updates require a restart; continuing after reboot.'
    try {
        & $shutdownExe /r /t 30 /c $comment /f 2>&1 | Out-Null
        $code = $LASTEXITCODE
        if ($code -eq 1190) {
            # 1190 = another timed shutdown is already scheduled (e.g. by Windows Update) and may be hours away.
            # Previously this threw, marked NeedsAttention and left the machine waiting. Replace it with ours.
            Log 'Another restart was already scheduled; replacing it with the controlled 30-second restart.'
            & $shutdownExe /a 2>&1 | Out-Null
            Start-Sleep -Seconds 2
            & $shutdownExe /r /t 30 /c $comment /f 2>&1 | Out-Null
            $code = $LASTEXITCODE
        }
    } finally { $ErrorActionPreference = $previousPreference }
    # 1115 = a shutdown is already in progress; nothing further is needed.
    if ($code -eq 1115 -or $code -eq 1190) {
        Log "Windows restart already in progress or scheduled (shutdown.exe exit $code); letting it proceed."
    } elseif ($code -ne 0) { throw "Unable to schedule restart (exit $code)" }
    else { Log 'Restart scheduled in 30 seconds; startup task remains registered.' }
    exit 0
}
function Set-ShopPreferences {
    try {
        Set-TimeZone -Id 'Eastern Standard Time' -ErrorAction Stop
        Log 'Time zone set to Eastern Time (DST automatic).'
    } catch { Log "Time zone configuration failed: $($_.Exception.Message)" }
    try {
        $key = 'HKLM:\SOFTWARE\Microsoft\WindowsUpdate\UX\Settings'
        New-Item -Path $key -Force -ErrorAction Stop | Out-Null
        New-ItemProperty -Path $key -Name 'IsContinuousInnovationOptedIn' -PropertyType DWord -Value 1 -Force -ErrorAction Stop | Out-Null
        Log 'Requested latest-updates preference (registry best effort; Windows may override).'
    } catch { Log "Latest-updates preference failed: $($_.Exception.Message)" }
    try {
        Start-Service W32Time -ErrorAction SilentlyContinue
        & "$env:SystemRoot\System32\w32tm.exe" /resync | Out-Null
        Log 'Requested Windows time synchronization.'
    } catch { Log "Time sync unavailable: $($_.Exception.Message)" }
}
function Test-GuestInternet {
    # netsh wlan show interfaces may fail when Location access is off.
    # Windows networking APIs do not require that netsh WLAN permission.
    $profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue |
        Where-Object { $_.Name -eq 'A2Guest' -and $_.IPv4Connectivity -eq 'Internet' })
    return ($profiles.Count -gt 0)
}
function Test-AnyInternet {
    # NLA can name the network "A2Guest 2" or report only IPv6 internet; WiFi-Manager.ps1 already
    # accepts any wireless internet, so the controller must not reject what the connector accepted.
    $profiles = @(Get-NetConnectionProfile -ErrorAction SilentlyContinue |
        Where-Object { $_.IPv4Connectivity -eq 'Internet' -or $_.IPv6Connectivity -eq 'Internet' })
    if ($profiles.Count -gt 0) { return $true }
    try {
        # NCSI can lag or misreport shortly after boot; confirm with the same probe Windows uses.
        $r = Invoke-WebRequest -Uri 'http://www.msftconnecttest.com/connecttest.txt' -UseBasicParsing -TimeoutSec 15
        return ([string]$r.Content -match 'Microsoft Connect Test')
    } catch { return $false }
}
function Wait-Internet([int]$seconds) {
    $end = (Get-Date).AddSeconds($seconds)
    do {
        if (Test-AnyInternet) { return $true }
        Start-Sleep -Seconds 10
    } while ((Get-Date) -lt $end)
    return (Test-AnyInternet)
}
function Ensure-Internet {
    if (Test-GuestInternet) { Log 'A2Guest already has IPv4 internet connectivity; skipping Wi-Fi reconnect.'; return $true }
    if (Wait-Internet 90) { Log 'Internet connectivity detected; skipping Wi-Fi reconnect.'; return $true }
    Log 'Internet connectivity not detected; running Wi-Fi connector.'
    $wifiResult = Run-Script 'WiFi-Manager.ps1' @('-Action','Connect')
    if (Wait-Internet 120) { Log 'Internet connection verified.'; return $true }
    $script:lastFailure = "Wi-Fi connection failed (exit $wifiResult) and no internet connectivity was detected."
    return $false
}
function Register-ResumeTask {
    $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy Bypass -File "{0}"' -f (Join-Path $root 'PostInstall.ps1')
    $action = New-ScheduledTaskAction -Execute $exe -Argument $arguments
    $trigger = New-ScheduledTaskTrigger -AtStartup
    $trigger.Delay = 'PT2M'
    # Backup trigger: a cold boot with Fast Startup enabled, or a missed startup trigger, still resumes at sign-in.
    # The single-instance mutex and restart guard make a duplicate launch harmless.
    $logonTrigger = New-ScheduledTaskTrigger -AtLogOn
    $logonTrigger.Delay = 'PT1M'
    $principal = New-ScheduledTaskPrincipal -UserId 'SYSTEM' -LogonType ServiceAccount -RunLevel Highest
    $settings = New-ScheduledTaskSettingsSet -StartWhenAvailable -ExecutionTimeLimit (New-TimeSpan -Hours 12) -MultipleInstances IgnoreNew -RestartCount 3 -RestartInterval (New-TimeSpan -Minutes 5) -AllowStartIfOnBatteries -DontStopIfGoingOnBatteries
    Register-ScheduledTask -TaskName $taskName -Action $action -Trigger @($trigger, $logonTrigger) -Principal $principal -Settings $settings -Force | Out-Null
}
function Start-UpdateVisual {
    # Windows Settings must run in the signed-in user's session, not SYSTEM.
    $visual = Join-Path $root 'Update-Visual.ps1'
    if (-not (Test-Path -LiteralPath $visual)) { Log 'Visual helper absent; continuing updates headlessly.'; return }
    try {
        $user = 'Owner'
        $exe = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
        $action = New-ScheduledTaskAction -Execute $exe -Argument ('-NoProfile -WindowStyle Hidden -ExecutionPolicy Bypass -File "{0}"' -f $visual)
        $trigger = New-ScheduledTaskTrigger -AtLogOn -User $user
        $principal = New-ScheduledTaskPrincipal -UserId $user -LogonType Interactive -RunLevel Limited
        $settings = New-ScheduledTaskSettingsSet -MultipleInstances IgnoreNew -ExecutionTimeLimit (New-TimeSpan -Hours 12)
        Register-ScheduledTask -TaskName 'A2Refurb-UpdateVisual' -Action $action -Trigger $trigger -Principal $principal -Settings $settings -Force | Out-Null
        # Launch immediately when Owner is already logged on; otherwise logon trigger handles it.
        try { Start-ScheduledTask -TaskName 'A2Refurb-UpdateVisual' -ErrorAction Stop } catch { Log "Visual will open at Owner logon: $($_.Exception.Message)" }
    } catch { Log "Could not register visual monitor: $($_.Exception.Message)" }
}
function Remove-UpdateVisual {
    Unregister-ScheduledTask -TaskName 'A2Refurb-UpdateVisual' -Confirm:$false -ErrorAction SilentlyContinue
}
function Remove-ResumeTask {
    Unregister-ScheduledTask -TaskName $taskName -Confirm:$false -ErrorAction SilentlyContinue
}
function Mark-Attention([string]$reason) {
    if ($script:state.Phase -ne 'NeedsAttention') { $script:state.FailedPhase = $script:state.Phase }
    $script:state.Phase = 'NeedsAttention'
    $script:state.LastError = $reason
    $script:state.AttentionBoot = $script:bootId
    Save-State
    Log "NEEDS ATTENTION: $reason"
    Export-LogsToUsb 'ATTENTION'
    # Keep startup task installed so the workflow can be repaired and resumed.
    exit 1
}
function Register-Failure([string]$reason) {
    # Transient problems (Wi-Fi drop, WU service error) are retried in-process with backoff instead
    # of exiting 1 and waiting for a manual reboot. Persistent failure triggers one self-healing
    # restart, bounded by MaxNoProgressRestarts.
    $state.ConsecutiveFailures = [int]$state.ConsecutiveFailures + 1
    $state.LastError = $reason
    Save-State
    Log "Failure $($state.ConsecutiveFailures)/$MaxConsecutiveFailures this boot: $reason"
    if ([int]$state.ConsecutiveFailures -ge $MaxConsecutiveFailures) {
        Request-ControlledRestart "Repeated failures: $reason"
    }
    $minutes = [math]::Min(15, 2 * [int]$state.ConsecutiveFailures)
    Log "Retrying in $minutes minute(s)."
    Start-Sleep -Seconds ($minutes * 60)
}
function Read-UpdateResult {
    if (-not (Test-Path -LiteralPath $updateResultFile)) { return $null }
    try { return (Get-Content -LiteralPath $updateResultFile -Raw | ConvertFrom-Json) }
    catch { Log "Update result unreadable: $($_.Exception.Message)"; return $null }
}
function Test-ReferencesA2Refurb([string]$path) {
    try {
        $item = Get-Item -LiteralPath $path -ErrorAction Stop
        if ($item.Name -match 'A2Refurb') { return $true }
        if ($item.Length -gt 1MB) { return $false }
        $bytes = [IO.File]::ReadAllBytes($path)
        $ascii = [Text.Encoding]::ASCII.GetString($bytes)
        $unicode = [Text.Encoding]::Unicode.GetString($bytes)
        return ($ascii -match 'A2Refurb' -or $unicode -match 'A2Refurb')
    } catch { return $false }
}
function Remove-A2RefurbArtifacts {
    # Removes ONLY items that are named after or launch A2Refurb. Customer files, the Owner
    # account, the time zone and the Windows Update preference are not touched.
    foreach ($t in @(Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object { $_.TaskName -like 'A2Refurb*' })) {
        try {
            Unregister-ScheduledTask -TaskName $t.TaskName -TaskPath $t.TaskPath -Confirm:$false -ErrorAction Stop
            Log "Removed scheduled task $($t.TaskPath)$($t.TaskName)"
        } catch { Log "Could not remove scheduled task $($t.TaskName): $($_.Exception.Message)" }
    }
    $runKeys = New-Object System.Collections.Generic.List[string]
    foreach ($base in @('HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion')) {
        $runKeys.Add("$base\Run"); $runKeys.Add("$base\RunOnce")
    }
    foreach ($hive in @(Get-ChildItem -Path 'Registry::HKEY_USERS' -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -notlike '*_Classes' })) {
        $runKeys.Add("Registry::$($hive.Name)\Software\Microsoft\Windows\CurrentVersion\Run")
        $runKeys.Add("Registry::$($hive.Name)\Software\Microsoft\Windows\CurrentVersion\RunOnce")
    }
    $skip = @('PSPath','PSParentPath','PSChildName','PSDrive','PSProvider')
    foreach ($k in $runKeys) {
        if (-not (Test-Path -LiteralPath $k)) { continue }
        try {
            $props = Get-ItemProperty -LiteralPath $k -ErrorAction Stop
            foreach ($p in $props.PSObject.Properties) {
                if ($skip -contains $p.Name) { continue }
                if ($p.Name -match 'A2Refurb' -or [string]$p.Value -match 'A2Refurb') {
                    Remove-ItemProperty -LiteralPath $k -Name $p.Name -ErrorAction Stop
                    Log "Removed startup entry '$($p.Name)' from $k"
                }
            }
        } catch { Log "Could not inspect startup key ${k}: $($_.Exception.Message)" }
    }
    $folders = New-Object System.Collections.Generic.List[string]
    $folders.Add((Join-Path $env:ProgramData 'Microsoft\Windows\Start Menu\Programs\Startup'))
    foreach ($profileDir in @(Get-ChildItem -LiteralPath (Join-Path $env:SystemDrive 'Users') -Directory -ErrorAction SilentlyContinue)) {
        $folders.Add((Join-Path $profileDir.FullName 'AppData\Roaming\Microsoft\Windows\Start Menu\Programs\Startup'))
    }
    $folders.Add((Join-Path $env:SystemRoot 'Setup\Scripts'))
    foreach ($folder in $folders) {
        if (-not (Test-Path -LiteralPath $folder)) { continue }
        foreach ($f in @(Get-ChildItem -LiteralPath $folder -File -Force -ErrorAction SilentlyContinue |
                Where-Object { $_.Extension -in @('.lnk','.cmd','.bat','.ps1','.vbs','.url') })) {
            if (Test-ReferencesA2Refurb $f.FullName) {
                try { Remove-Item -LiteralPath $f.FullName -Force -ErrorAction Stop; Log "Removed startup file $($f.FullName)" }
                catch { Log "Could not remove $($f.FullName): $($_.Exception.Message)" }
            }
        }
    }
    try { [Microsoft.Win32.Registry]::LocalMachine.DeleteSubKeyTree('SOFTWARE\A2Refurb-BootSession', $false) } catch { }
}
function Export-LogsToUsb([string]$label) {
    # Copies logs, state and the QA report to <USB>\A2Refurb-Logs\<computer>-<serial>-<time>-<label>.
    # Only ADDS files to the USB; never modifies or deletes anything already on it.
    try {
        $usb = $null
        foreach ($disk in @(Get-CimInstance Win32_LogicalDisk | Where-Object { $_.DriveType -in 2,3 -and $_.DeviceID -ne $env:SystemDrive })) {
            if (Test-Path -LiteralPath (Join-Path ($disk.DeviceID + '\') 'A2Guest.xml') -PathType Leaf) { $usb = $disk.DeviceID + '\'; break }
        }
        if (-not $usb) { Log 'Installer USB not found; logs not copied to USB.'; return }
        $serial = ''
        try { $serial = [string](Get-CimInstance Win32_BIOS).SerialNumber } catch { }
        $serial = ($serial -replace '[^A-Za-z0-9-]', '')
        $name = '{0}-{1}-{2:yyyyMMdd-HHmmss}-{3}' -f $env:COMPUTERNAME, $serial, (Get-Date), $label
        $dest = Join-Path (Join-Path $usb 'A2Refurb-Logs') $name
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        Log "Copying logs to USB: $dest"
        if (Test-Path -LiteralPath $logs) { Copy-Item -Path (Join-Path $logs '*') -Destination $dest -Recurse -Force -ErrorAction SilentlyContinue }
        foreach ($f in @('postinstall-state.json','update-result.json','update-failures.json','power.log','bios-inventory.json')) {
            $src = Join-Path $root $f
            if (Test-Path -LiteralPath $src) { Copy-Item -LiteralPath $src -Destination $dest -Force -ErrorAction SilentlyContinue }
        }
        $report = Join-Path $env:ProgramData 'A2Refurb-Result.txt'
        if (Test-Path -LiteralPath $report) { Copy-Item -LiteralPath $report -Destination $dest -Force -ErrorAction SilentlyContinue }
        # Re-copy PostInstall.log last so it includes the line above.
        Copy-Item -LiteralPath $logFile -Destination $dest -Force -ErrorAction SilentlyContinue
    } catch { Log "Could not copy logs to USB: $($_.Exception.Message)" }
}
function Clear-TempFolders {
    # Same as Win+R "temp", "%temp%" and "prefetch" -> select all -> Delete -> Skip for files in use.
    # Covers C:\Windows\Temp, C:\Windows\Prefetch and every user's AppData\Local\Temp.
    $targets = New-Object System.Collections.Generic.List[string]
    $targets.Add((Join-Path $env:SystemRoot 'Temp'))
    $targets.Add((Join-Path $env:SystemRoot 'Prefetch'))
    foreach ($p in @(Get-ChildItem -LiteralPath (Join-Path $env:SystemDrive 'Users') -Directory -Force -ErrorAction SilentlyContinue |
            Where-Object { -not ($_.Attributes -band [IO.FileAttributes]::ReparsePoint) })) {
        $t = Join-Path $p.FullName 'AppData\Local\Temp'
        if (Test-Path -LiteralPath $t) { $targets.Add($t) }
    }
    foreach ($dir in $targets) {
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        $removed = 0; $skipped = 0
        foreach ($item in @(Get-ChildItem -LiteralPath $dir -Force -ErrorAction SilentlyContinue)) {
            try {
                if ($item.PSIsContainer) {
                    # rmdir never follows junctions, so nothing outside the temp folder can be deleted.
                    if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) { & $env:ComSpec /c rmdir "$($item.FullName)" 2>&1 | Out-Null }
                    else { & $env:ComSpec /c rmdir /s /q "$($item.FullName)" 2>&1 | Out-Null }
                } else {
                    Remove-Item -LiteralPath $item.FullName -Force -ErrorAction Stop
                }
                if (Test-Path -LiteralPath $item.FullName) { $skipped++ } else { $removed++ }
            } catch { $skipped++ }
        }
        Log "Cleared ${dir}: removed $removed item(s); skipped $skipped in use."
    }
}
function Start-SelfCleanup {
    # Self-clean after the controller exits. The report C:\ProgramData\A2Refurb-Result.txt is deleted too unless cleanup fails.
    $cleanup = Join-Path $env:SystemRoot 'Temp\A2Refurb-Cleanup.cmd'
    $report = Join-Path $env:ProgramData 'A2Refurb-Result.txt'
    $lines = @(
        '@echo off',
        "set ""TARGET=$root""",
        "set ""REPORT=$report""",
        'timeout /t 15 /nobreak >nul',
        'for /l %%i in (1,1,10) do (',
        '  if exist "%TARGET%" rmdir /s /q "%TARGET%" >nul 2>&1',
        '  if not exist "%TARGET%" goto done',
        '  timeout /t 30 /nobreak >nul',
        ')',
        ':done',
        'REM Delete the QA report once the temporary folder is gone; keep it only if removal failed.',
        'if exist "%TARGET%" (echo Cleanup: WARNING - temporary folder could not be fully removed.>>"%REPORT%") else (del /f /q "%REPORT%" >nul 2>&1)',
        'del /f /q "%~f0"'
    )
    Set-Content -LiteralPath $cleanup -Value $lines -Encoding ASCII
    Start-Process -FilePath $env:ComSpec -ArgumentList ('/c "{0}"' -f $cleanup) -WindowStyle Hidden
}

$script:mutex = $null
try {
    $identity = [Security.Principal.WindowsIdentity]::GetCurrent()
    $principal = [Security.Principal.WindowsPrincipal]::new($identity)
    if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
        throw 'Administrator or SYSTEM privileges required.'
    }
    if ($RegisterOnly) {
        Register-ResumeTask
        Log 'Resume task registered (RegisterOnly); the controller starts at the next sign-in or startup.'
        exit 0
    }
    # One controller at a time (startup trigger, logon trigger, Repair-And-Start, manual run).
    $script:mutex = New-Object System.Threading.Mutex($false, 'Global\A2Refurb-PostInstall')
    $owned = $false
    try { $owned = $script:mutex.WaitOne(0) } catch [System.Threading.AbandonedMutexException] { $owned = $true }
    if (-not $owned) { Log 'Another controller instance is already running; exiting.'; exit 0 }

    $script:bootId = Get-BootId
    Set-WindowsBootFirst
    if (Test-Path -LiteralPath $stateFile) {
        $script:state = Get-Content -LiteralPath $stateFile -Raw | ConvertFrom-Json
    } else {
        $script:state = [pscustomobject]@{ Phase='Initialize'; Reboots=0; UpdateAttempts=0; LastError=''; Started=(Get-Date).ToString('o') }
    }
    Initialize-StateFields
    Save-State
    if ($state.Phase -eq 'Complete') {
        Log 'Already complete; ensuring temporary automation is removed.'
        Remove-A2RefurbArtifacts
        Start-SelfCleanup
        exit 0
    }

    # Restart guard: distinguish "restart requested but not yet happened" from "resumed after restart".
    if ($state.RestartRequestedBoot) {
        if ($state.RestartRequestedBoot -eq $script:bootId) {
            $age = Get-Elapsed $state.RestartRequestedAt
            if ($age.TotalMinutes -lt 10) {
                Log "A restart requested $([int]$age.TotalSeconds)s ago is still pending; exiting without changes."
                exit 0
            }
            Log "Requested restart has not occurred after $([int]$age.TotalMinutes) minutes; re-evaluating."
        } else {
            Log "Resumed after restart #$($state.Reboots): $($state.LastRestartReason)"
        }
        $state.RestartRequestedBoot = ''
        Save-State
    }

    if ($state.Phase -eq 'NeedsAttention') {
        if ($state.AttentionBoot -eq $script:bootId) {
            Log "Attention was raised during this boot ($($state.LastError)); waiting for a restart or Repair-And-Start."
            exit 1
        }
        $resume = 'Updating'
        if (@('Initialize','Updating','Finalizing') -contains $state.FailedPhase) { $resume = $state.FailedPhase }
        Log "Retrying phase '$resume' after previous failure: $($state.LastError)"
        $state.Phase = $resume
        $state.LastError = ''
        $state.FailedPhase = ''
        $state.RebootsSinceAttention = 0
        $state.NoProgressRestarts = 0
        $state.ConsecutiveFailures = 0
        $state.AttemptsSinceProgress = 0
        Save-State
    }
    Register-ResumeTask
    Set-ShopPreferences
    Start-UpdateVisual

    if ($state.Phase -eq 'Initialize') {
        if ((Run-Script 'Power-Manager.ps1' @('-Action','Start')) -ne 0) {
            Mark-Attention 'Unable to activate temporary power settings.'
        }
        $state.Phase = 'Updating'
        Save-State
    }

    while ($state.Phase -eq 'Updating') {
        if (-not (Ensure-Internet)) { Register-Failure $script:lastFailure; continue }
        # Do not scan/install again while Windows is still waiting for servicing reboot.
        if (Test-PendingReboot) { Request-ControlledRestart 'Pending reboot before next update scan' }
        if ([int]$state.AttemptsSinceProgress -ge $MaxUpdateAttempts) {
            Mark-Attention 'Update attempt limit reached without any update installing.'
        }
        $state.UpdateAttempts = [int]$state.UpdateAttempts + 1
        $state.AttemptsSinceProgress = [int]$state.AttemptsSinceProgress + 1
        Save-State
        if ([int]$state.CleanScans -ge 1) {
            # Verification pass: press 'Check for updates' the way a person would (interactive/seeker scan).
            # Optional preview updates (monthly preview LCU, .NET preview) are only offered to an interactive check.
            $uso = Join-Path $env:SystemRoot 'System32\UsoClient.exe'
            try {
                Start-Process -FilePath $uso -ArgumentList 'StartInteractiveScan' -WindowStyle Hidden -ErrorAction Stop
                Log 'Asked Windows Update (Settings engine) to check for updates; waiting 3 minutes.'
                Start-Sleep -Seconds 180
                # Same as pressing "Retry" / "Download & install" on the Settings page: items Windows' own
                # updater left behind (for example "other updates are in progress") are retried now.
                foreach ($cmd in @('StartDownload','StartInstall')) {
                    Start-Process -FilePath $uso -ArgumentList $cmd -WindowStyle Hidden -ErrorAction SilentlyContinue
                    Start-Sleep -Seconds 60
                }
                Log 'Asked Windows Update to download and install anything listed on the Settings page (Retry / Download & install).'
                Wait-WUIdle 45
            } catch { Log "Could not start Windows Update check: $($_.Exception.Message)" }
            if (Test-PendingReboot) { Request-ControlledRestart 'Windows Update installed updates during verification' }
        }
        Wait-WUIdle
        Remove-Item -LiteralPath $updateResultFile -Force -ErrorAction SilentlyContinue
        $result = Run-Script 'Update-Manager.ps1' @('-NoRestart')
        $details = Read-UpdateResult
        $installed = 0
        $reason = ''
        if ($null -ne $details) { $installed = [int]$details.InstalledThisRun; $reason = [string]$details.Reason }
        if ($installed -gt 0) {
            $state.ProgressSinceRestart = $true
            $state.AttemptsSinceProgress = 0
            $state.UpdatesInstalled = [int]$state.UpdatesInstalled + $installed
            $state.CleanScans = 0
            $state.FirstCleanScanAt = ''
            $state.FinalRestartDone = $false
            Save-State
        }
        if ($result -eq 3010) {
            Request-ControlledRestart "Update manager returned 3010: $reason"
        }
        if ($result -eq 2) {
            $state.ConsecutiveFailures = 0
            Save-State
            Log "Update manager made progress and needs another cycle: $reason"
            continue
        }
        if ($result -ne 0) {
            if (Test-PendingReboot) { Request-ControlledRestart "Update manager returned $result and Windows reports a pending reboot" }
            Register-Failure "Windows Update returned exit code $result. $reason"
            continue
        }
        # Exit 0: a fully successful scan found nothing installable. Verify before finalizing.
        $state.ConsecutiveFailures = 0
        if (Test-PendingReboot) { Request-ControlledRestart 'Windows reports a pending reboot after a clean scan' }
        if ($installed -gt 0) {
            Log 'Updates were installed during this cycle; starting a fresh verification sequence.'
            Start-Sleep -Seconds 60
            continue
        }
        $state.CleanScans = [int]$state.CleanScans + 1
        if (-not $state.FirstCleanScanAt) { $state.FirstCleanScanAt = (Get-Date).ToString('o') }
        Save-State
        $spacing = Get-Elapsed $state.FirstCleanScanAt
        if ([int]$state.CleanScans -ge $RequiredCleanScans -and $spacing.TotalMinutes -ge $VerifyDelayMinutes) {
            if (-not [bool]$state.FinalRestartDone) {
                # Drivers installed by Windows' own updater can show "Pending restart" in Settings without
                # setting any flag the scripts can read. One planned restart finishes them; then verify again.
                $state.FinalRestartDone = $true
                Save-State
                Request-ControlledRestart 'Final restart before verification (finishes anything Settings shows as Pending restart)' -Planned
            }
            Log "Verified: $($state.CleanScans) clean scans over $([int]$spacing.TotalMinutes) minutes and no pending restart. Total updates installed: $($state.UpdatesInstalled)."
            if ($null -ne $details) {
                foreach ($x in @($details.Excluded)) { if ($x) { Log "Excluded after repeated failure: $x" } }
                foreach ($x in @($details.SkippedPolicy)) { if ($x) { Log "Not installed: $x" } }
            }
            $state.Phase = 'Finalizing'
            Save-State
            break
        }
        Log "Clean scan $($state.CleanScans)/$RequiredCleanScans; verifying again in $VerifyDelayMinutes minutes."
        Start-Sleep -Seconds ($VerifyDelayMinutes * 60)
    }

    if ($state.Phase -eq 'Finalizing') {
        if (Test-PendingReboot) {
            $state.Phase = 'Updating'
            Save-State
            Request-ControlledRestart 'Pending reboot detected before finalization'
        }
        if ((Run-Script 'Finalize.ps1' @('-UpdatesVerified','-ScriptDirectory',$root)) -ne 0) {
            Mark-Attention 'Cleanup failed. Check Finalize.log and C:\ProgramData\A2Refurb-Result.txt.'
        }
        $state.Phase = 'Complete'
        Save-State
        Remove-UpdateVisual
        Remove-ResumeTask
        Remove-A2RefurbArtifacts
        Log 'Post-install automation completed. Activation and hardware QA still required.'
        Export-LogsToUsb 'COMPLETE'
        $previousPreference = $ErrorActionPreference
        $ErrorActionPreference = 'Continue'
        try { Clear-TempFolders } catch { Log "Temp cleanup error: $($_.Exception.Message)" }
        finally { $ErrorActionPreference = $previousPreference }
        Start-SelfCleanup
        exit 0
    }
} catch {
    Log "FATAL: $($_.Exception.Message)"
    if ($null -ne $script:state) {
        try {
            if ($state.Phase -ne 'NeedsAttention') { $state.FailedPhase = $state.Phase }
            $state.Phase = 'NeedsAttention'
            $state.LastError = $_.Exception.Message
            $state.AttentionBoot = $script:bootId
            Save-State
        } catch { }
    }
    Export-LogsToUsb 'FATAL'
    # Keep startup task installed so the workflow can be repaired and resumed.
    exit 1
}
