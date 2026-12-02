# A2Refurb Windows Update Manager
# Run elevated: powershell.exe -NoProfile -ExecutionPolicy Bypass -File .\Update-Manager.ps1
# Exit codes (consumed by PostInstall.ps1):
#   0    = a fully successful scan found nothing installable and no restart is pending
#   2    = updates were installed, more passes are needed (controller re-runs this script)
#   3010 = restart required (controller owns the restart)
#   1    = transient failure or attention required (controller retries with backoff)
# Details for the controller are written to C:\ProgramData\A2Refurb\update-result.json.
param([int]$MaxPasses=8,[int]$MaxRetries=3,[int]$MaxFailuresPerUpdate=3,[switch]$NoRestart)
$ErrorActionPreference='Stop'
$root='C:\ProgramData\A2Refurb'
$logDir=Join-Path $root 'Logs'
New-Item -ItemType Directory -Path $logDir -Force | Out-Null
$logFile=Join-Path $logDir 'windows-update.log'
$resultFile=Join-Path $root 'update-result.json'
$failFile=Join-Path $root 'update-failures.json'
function Log([string]$Message) {
  $line="$(Get-Date -Format 'yyyy-MM-dd HH:mm:ss') $Message"
  Add-Content -LiteralPath $logFile -Value $line
  Write-Host $line
}
# --- Shared with PostInstall.ps1: keep Get-BootId and Get-PendingRebootSignals identical in both files. ---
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
function Get-WeakRebootSignals {
  $weak=New-Object System.Collections.Generic.List[string]
  $sm=Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -Name PendingFileRenameOperations -ErrorAction SilentlyContinue
  if($sm -and $sm.PendingFileRenameOperations){ $weak.Add('PendingFileRenameOperations') }
  $uev=Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Updates' -Name UpdateExeVolatile -ErrorAction SilentlyContinue
  if($uev -and [int]$uev.UpdateExeVolatile -ne 0){ $weak.Add("UpdateExeVolatile=$($uev.UpdateExeVolatile)") }
  try {
    # Code 14 = "This device cannot work properly until you restart your computer" (a driver waiting on restart).
    $dev=@(Get-CimInstance Win32_PnPEntity -Filter 'ConfigManagerErrorCode=14' -ErrorAction Stop)
    if($dev.Count -gt 0){ $weak.Add("Devices waiting for restart: $(($dev | ForEach-Object Name) -join ', ')") }
  } catch { }
  return $weak.ToArray()
}
# --- end shared section ---
function PendingReboot {
  $strong=@(Get-PendingRebootSignals)
  $weak=@(Get-WeakRebootSignals)
  if($weak.Count -gt 0){ Log "Informational restart markers (not acted on alone): $($weak -join '; ')" }
  if($strong.Count -gt 0){
    Log "Restart pending: $($strong -join '; ')"
    $script:run.RebootSignals=$strong
    return $true
  }
  return $false
}
$script:run=[ordered]@{
  Started=(Get-Date).ToString('o'); Finished=''; ExitCode=$null; Reason=''
  SearchResultCode=$null; InstalledThisRun=0; FailedThisRun=0
  RebootSignals=@(); Deferred=@(); Excluded=@(); SkippedPolicy=@()
}
$script:deferred=New-Object System.Collections.Generic.List[string]
$script:excluded=New-Object System.Collections.Generic.List[string]
$script:skippedPolicy=New-Object System.Collections.Generic.List[string]
function Finish([int]$code,[string]$reason) {
  try {
    $script:run.Finished=(Get-Date).ToString('o')
    $script:run.ExitCode=$code
    $script:run.Reason=$reason
    $script:run.Deferred=@($script:deferred | Select-Object -Unique)
    $script:run.Excluded=@($script:excluded | Select-Object -Unique)
    $script:run.SkippedPolicy=@($script:skippedPolicy | Select-Object -Unique)
    $tmp="$resultFile.tmp"
    $script:run | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $resultFile -Force
  } catch { Write-Host "Could not write update result file: $($_.Exception.Message)" }
  Log "Exit $code. $reason (installed this run: $($script:run.InstalledThisRun); failed this run: $($script:run.FailedThisRun))"
  exit $code
}
function RequestReboot([string]$reason='Restart required.') {
  Log "$reason Signaling controller to restart."
  if($NoRestart){Log 'NoRestart specified; controller owns the restart.'}
  # Controller owns the reboot; worker only signals 3010.
  Finish 3010 $reason
}
function ShowUpdates {
  try {Start-Process 'ms-settings:windowsupdate' -ErrorAction Stop | Out-Null} catch {Log "Could not open Settings: $($_.Exception.Message)"}
}
function CloseUpdates {
  # Only close the Settings app if this script launched it; do not force-close other windows.
  # UI is owned by Update-Visual.ps1 in the signed-in user's session.
  return
}
# Per-update history persisted across restarts so one permanently failing or endlessly re-offered
# update cannot block completion forever. A failure is counted at most once per boot.
function Load-History {
  $h=@{}
  if(Test-Path -LiteralPath $failFile){
    try {
      $o=Get-Content -LiteralPath $failFile -Raw | ConvertFrom-Json
      foreach($p in $o.PSObject.Properties){ $h[$p.Name]=$p.Value }
    } catch { Log "Update history unreadable; starting fresh: $($_.Exception.Message)" }
  }
  return $h
}
function Save-History {
  try {
    $tmp="$failFile.tmp"
    $script:history | ConvertTo-Json -Depth 4 | Set-Content -LiteralPath $tmp -Encoding UTF8
    Move-Item -LiteralPath $tmp -Destination $failFile -Force
  } catch { Log "Could not save update history: $($_.Exception.Message)" }
}
function Get-Entry($u) {
  $id=[string]$u.Identity.UpdateID
  if(-not $script:history.ContainsKey($id)){
    $script:history[$id]=[pscustomobject]@{Title=[string]$u.Title;Failures=0;Successes=0;LastFailBoot='';LastSuccessBoot='';LastHResult=''}
  }
  return $script:history[$id]
}
function Record-Failure($u,[string]$hr) {
  $e=Get-Entry $u
  if($e.LastFailBoot -ne $script:bootId){ $e.Failures=[int]$e.Failures+1; $e.LastFailBoot=$script:bootId }
  $e.LastHResult=$hr
  $script:run.FailedThisRun++
  Log "Recorded failure $($e.Failures)/$MaxFailuresPerUpdate for: $($u.Title) ($hr)"
}
function Record-Success($u) {
  $e=Get-Entry $u
  if($e.LastSuccessBoot -ne $script:bootId){ $e.Successes=[int]$e.Successes+1; $e.LastSuccessBoot=$script:bootId }
  $script:run.InstalledThisRun++
}
function Install-Collection($session,$coll,[bool]$quiet,[string]$label) {
  # Returns $true when any update in this collection requires a restart.
  if($coll.Count -eq 0){return $false}
  Log "Installing $($coll.Count) $label update(s)"
  $installer=$session.CreateUpdateInstaller()
  try {$installer.AllowSourcePrompts=$false} catch { }
  if($quiet){ try {$installer.ForceQuiet=$true} catch {Log "ForceQuiet unavailable: $($_.Exception.Message)"} }
  $installer.Updates=$coll
  $result=$installer.Install()
  Log "Install result ($label): $($result.ResultCode); reboot required: $($result.RebootRequired)"
  $needsReboot=[bool]$result.RebootRequired
  for($j=0;$j -lt $coll.Count;$j++) {
    $individual=$result.GetUpdateResult($j)
    $upd=$coll.Item($j)
    $hr='{0:X8}' -f ($individual.HResult -band 0xffffffff)
    Log "Update result [$($individual.ResultCode)] HRESULT=$hr reboot=$($individual.RebootRequired): $($upd.Title)"
    if([int]$individual.ResultCode -in @(2,3)){ Record-Success $upd } else { Record-Failure $upd $hr }
    if($individual.RebootRequired){$needsReboot=$true}
  }
  Save-History
  return $needsReboot
}
$script:SettingsWasRunning=[bool](Get-Process SystemSettings -ErrorAction SilentlyContinue)
# Do not launch Settings from SYSTEM; Update-Visual handles the user interface.
try {
  $script:bootId=Get-BootId
  $script:onAC=$true
  try {
    $batteries=@(Get-CimInstance Win32_Battery -ErrorAction Stop)
    # BatteryStatus 2 = on AC power. Desktops without a battery count as AC.
    if($batteries.Count -gt 0){ $script:onAC=(@($batteries | Where-Object { $_.BatteryStatus -eq 2 }).Count -gt 0) }
  } catch { }
  Log "AC power connected: $($script:onAC)"
  $script:history=Load-History
  if(PendingReboot){RequestReboot 'Pending reboot detected before update scan.'}
  for($pass=1;$pass -le $MaxPasses;$pass++) {
    $searchSucceeded=$false
    $found=$null
    $partial=$null
    for($attempt=1;$attempt -le $MaxRetries;$attempt++) {
      try {
        Log "Scanning for updates, pass $pass/$MaxPasses, attempt $attempt/$MaxRetries"
        $session=New-Object -ComObject Microsoft.Update.Session
        $session.ClientApplicationID='A2Refurb'
        $searcher=$session.CreateUpdateSearcher()
        $searcher.Online=$true
        # Unhide anything hidden so it is not silently left behind.
        try {
          $hidden=$searcher.Search('IsInstalled=0 and IsHidden=1')
          for($h=0;$h -lt $hidden.Updates.Count;$h++){ $hu=$hidden.Updates.Item($h); Log "Unhiding update: $($hu.Title)"; $hu.IsHidden=$false }
        } catch { Log "Hidden-update check failed: $($_.Exception.Message)" }
        # Keep criteria simple; complex OR expressions can return WU_E_INVALID_CRITERIA (0x80240032).
        $candidate=$searcher.Search('IsInstalled=0 and IsHidden=0')
        $rc=[int]$candidate.ResultCode
        $script:run.SearchResultCode=$rc
        Log "Scan result code: $rc; updates returned: $($candidate.Updates.Count); warnings: $($candidate.Warnings.Count)"
        # 2 = orcSucceeded. 3 = succeeded with errors: results may be incomplete, so an empty
        # result must not be trusted as "fully updated".
        if($rc -eq 2){$found=$candidate;$searchSucceeded=$true;break}
        if($rc -eq 3){$partial=$candidate;throw 'Scan completed with errors; results may be incomplete.'}
        throw "Scan returned result code $rc."
      } catch {
        Log "Scan error: $($_.Exception.Message)"
        if($attempt -lt $MaxRetries){Start-Sleep -Seconds (15*$attempt)}
      }
    }
    $scanPartial=$false
    if(-not $searchSucceeded){
      if($null -ne $partial -and $partial.Updates.Count -gt 0){
        Log 'Using partial scan results to make progress; completion will NOT be declared from this scan.'
        $found=$partial;$scanPartial=$true
      } else { throw 'Windows Update scan failed after retries.' }
    }
    $script:deferred.Clear();$script:excluded.Clear();$script:skippedPolicy.Clear()
    # Combine this scan with what Windows' own updater (the Settings page) has already been offered.
    # Its "Check for updates" scan can find offers (preview updates, optional drivers) that this
    # scan does not return; they are kept in the local Windows Update database.
    $candidates=New-Object System.Collections.ArrayList
    $seen=@{}
    $script:settingsOnly=@{}
    for($i=0;$i -lt $found.Updates.Count;$i++){ $u=$found.Updates.Item($i); $seen[[string]$u.Identity.UpdateID]=$true; [void]$candidates.Add($u) }
    try {
      $local=$session.CreateUpdateSearcher()
      $local.Online=$false
      $lr=$local.Search('IsInstalled=0 and IsHidden=0')
      for($i=0;$i -lt $lr.Updates.Count;$i++){
        $u=$lr.Updates.Item($i); $id=[string]$u.Identity.UpdateID
        if(-not $seen.ContainsKey($id)){
          $seen[$id]=$true
          $h=$null; if($script:history.ContainsKey($id)){ $h=$script:history[$id] }
          # Settings-page entries are best effort: the list can hold stale or superseded offers that can
          # never download. Try each at most once per boot and ignore it after 2 boots; never restart for one.
          if($h -and $h.PSObject.Properties['SettingsSkipBoots'] -and ([int]$h.SettingsSkipBoots -ge 2 -or $h.LastSettingsSkipBoot -eq $script:bootId)){ continue }
          $script:settingsOnly[$id]=$true
          Log "Also offered on the Settings page: $($u.Title)"
          [void]$candidates.Add($u)
        }
      }
    } catch { Log "Settings-page offer check failed: $($_.Exception.Message)" }
    $queue=New-Object -ComObject Microsoft.Update.UpdateColl
    $interactive=New-Object -ComObject Microsoft.Update.UpdateColl
    foreach($u in $candidates) {
      # BrowseOnly means Windows Update presents a Download & install button.
      # It does NOT prevent WUA from downloading and installing the update.
      # Everything is installed: previews, optional updates, feature upgrades, Store/app components
      # and firmware. Firmware is held back ONLY while running on battery, because a power loss
      # during a firmware flash can damage the machine.
      if($u.Title -match '(?i)firmware|\bBIOS\b|\bUEFI\b' -and -not $script:onAC){
        Log "Holding firmware until AC power is connected: $($u.Title)"
        $script:skippedPolicy.Add("$($u.Title) [waiting for AC power]")
        continue
      }
      $id=[string]$u.Identity.UpdateID
      $e=$null
      if($script:history.ContainsKey($id)){$e=$script:history[$id]}
      if($e -and [int]$e.Failures -ge $MaxFailuresPerUpdate){
        Log "Excluding update that failed in $($e.Failures) separate boots (last HRESULT $($e.LastHResult)): $($u.Title)"
        $script:excluded.Add("$($u.Title) [failed $($e.Failures)x, last $($e.LastHResult)]")
        continue
      }
      if($e -and [int]$e.Successes -ge 2){
        Log "Excluding update reported installed in $($e.Successes) separate boots but still offered: $($u.Title)"
        $script:excluded.Add("$($u.Title) [installed $($e.Successes)x but re-offered]")
        continue
      }
      if($e -and ($e.LastFailBoot -eq $script:bootId -or $e.LastSuccessBoot -eq $script:bootId)){
        Log "Deferring until after restart (already attempted this boot): $($u.Title)"
        $script:deferred.Add([string]$u.Title)
        continue
      }
      if(-not $u.EulaAccepted){try {$u.AcceptEula()}catch {Log "Cannot accept EULA for $($u.Title): $($_.Exception.Message)";continue}}
      # Updates that CAN request user input are no longer skipped (skipping them let the
      # script report "complete" while updates remained). They are installed in a separate,
      # forced-quiet batch so a problem with one of them cannot affect the main batch.
      if($u.InstallationBehavior.CanRequestUserInput){
        Log "Selecting update (may request input; quiet batch, BrowseOnly=$($u.BrowseOnly)): $($u.Title)"
        [void]$interactive.Add($u)
      } else {
        Log "Selecting update (BrowseOnly=$($u.BrowseOnly)): $($u.Title)"
        [void]$queue.Add($u)
      }
    }
    $total=$queue.Count+$interactive.Count
    Log "Available automatic updates: $total (quiet batch: $($interactive.Count); deferred: $($script:deferred.Count); excluded: $($script:excluded.Count); held for AC power: $($script:skippedPolicy.Count))"
    if($total -eq 0){
      if(PendingReboot){RequestReboot 'Restart pending after scan.'}
      if($script:deferred.Count -gt 0){RequestReboot "Retrying $($script:deferred.Count) update(s) that did not complete during this boot."}
      if($scanPartial){Finish 1 'Scan was incomplete; completion cannot be verified yet.'}
      Log 'No more automatic updates found.'
      CloseUpdates
      Finish 0 'Successful scan found no installable updates.'
    }
    $all=New-Object -ComObject Microsoft.Update.UpdateColl
    foreach($u in $queue){[void]$all.Add($u)}
    foreach($u in $interactive){[void]$all.Add($u)}
    $downloaded=$false
    for($attempt=1;$attempt -le $MaxRetries;$attempt++) {
      try {
        Log "Downloading $($all.Count) updates (attempt $attempt/$MaxRetries)"
        $downloader=$session.CreateUpdateDownloader()
        $downloader.Updates=$all
        $dr=$downloader.Download()
        Log "Download result: $($dr.ResultCode)"
        if([int]$dr.ResultCode -eq 2 -or [int]$dr.ResultCode -eq 3){
          $remaining = @($all | Where-Object { -not $_.IsDownloaded }).Count
          Log "Updates still not downloaded: $remaining"
          if($remaining -eq 0 -or $attempt -eq $MaxRetries){$downloaded=$true;break}
        }
      }catch {Log "Download error: $($_.Exception.Message)"}
      if($attempt -lt $MaxRetries){Start-Sleep -Seconds (20*$attempt)}
    }
    if(-not $downloaded){
      if(PendingReboot){RequestReboot 'Restart pending after failed download.'}
      # Every download failed: treat as transient (network/service), do not blame individual updates.
      throw 'Windows Update download failed after retries.'
    }
    $ready=New-Object -ComObject Microsoft.Update.UpdateColl
    $readyQuiet=New-Object -ComObject Microsoft.Update.UpdateColl
    foreach($u in @($queue) + @($interactive)){
      if($u.IsDownloaded){ continue }
      $id=[string]$u.Identity.UpdateID
      if($script:settingsOnly.ContainsKey($id)){
        $e=Get-Entry $u
        if(-not $e.PSObject.Properties['SettingsSkipBoots']){ $e | Add-Member -NotePropertyName SettingsSkipBoots -NotePropertyValue 0; $e | Add-Member -NotePropertyName LastSettingsSkipBoot -NotePropertyValue '' }
        if($e.LastSettingsSkipBoot -ne $script:bootId){ $e.SettingsSkipBoots=[int]$e.SettingsSkipBoots+1; $e.LastSettingsSkipBoot=$script:bootId }
        Log "Settings-page offer could not be downloaded; skipping it (not counted as a failure): $($u.Title)"
      } else { Record-Failure $u 'DOWNLOAD' }
    }
    foreach($u in $queue){if($u.IsDownloaded){[void]$ready.Add($u)}}
    foreach($u in $interactive){if($u.IsDownloaded){[void]$readyQuiet.Add($u)}}
    Save-History
    if(($ready.Count+$readyQuiet.Count) -eq 0){
      if(PendingReboot){RequestReboot 'Restart pending; no updates downloaded.'}
      throw 'No updates downloaded successfully.'
    }
    # Do not install while Windows' own updater is mid-install ("other updates are in progress").
    $busyEnd=(Get-Date).AddMinutes(20)
    while((Get-Date) -lt $busyEnd){
      $busy=$false
      try { $busy=[bool](New-Object -ComObject Microsoft.Update.Installer).IsBusy } catch { break }
      if(-not $busy){ break }
      Log 'Windows Update is busy; waiting 30 seconds before installing.'
      Start-Sleep -Seconds 30
    }
    $reboot=$false
    if(Install-Collection $session $ready $false 'standard'){$reboot=$true}
    if(Install-Collection $session $readyQuiet $true 'quiet'){$reboot=$true}
    if($reboot -or (PendingReboot)){RequestReboot 'Installed updates require a restart.'}
    Start-Sleep -Seconds 10
  }
  Log "Maximum of $MaxPasses passes reached; updates may remain."
  CloseUpdates
  Finish 2 "Pass limit reached after installing updates; controller will run another cycle."
} catch {
  Log "ERROR: $($_.Exception.Message)"
  if(PendingReboot){RequestReboot 'Restart pending after error.'}
  CloseUpdates
  Finish 1 "Error: $($_.Exception.Message)"
}
