# How A2Refurb works

## 1. Windows Setup (from the USB)

1. **`autounattend.xml`** is read automatically by Windows Setup from the USB root. It sets English (US), accepts the license, and picks the Windows 11 edition.
2. Before anything is erased, Setup runs **`A2-DiskPrep.cmd`**:
   - Loads any storage drivers found in `A2Drivers\Storage` (Intel RST/VMD).
   - Lists every disk with `diskpart` and keeps only internal ones (NVMe, SATA, RAID, SAS, ATA, SCSI). USB/SD disks and the disk holding the installer are always skipped.
   - **Exactly one** internal disk → it is wiped and partitioned (Recovery 1 GB, EFI 260 MB, MSR 16 MB, Windows = rest).
   - **Zero or more than one** → nothing is erased; it saves `A2-DiskPrep-STOPPED.log` to the USB and powers off after 60 seconds.
3. Setup installs Windows onto the new Windows partition (`InstallToAvailablePartition`). Any loaded storage driver is also added to the installed Windows.
4. Windows Setup copies `sources\$OEM$\$1\ProgramData\A2Refurb\*` to `C:\ProgramData\A2Refurb\`, and `SetupComplete.cmd` to `C:\Windows\Setup\Scripts\`.
5. **`SetupComplete.cmd`** runs at the end of Setup and only **registers** the scheduled task `A2Refurb-PostInstall` (`PostInstall.ps1 -RegisterOnly`). Nothing long-running happens inside Setup.

## 2. First sign-in

You create the local **Owner** account at the network screen (`start ms-cxh:localonly`). At first sign-in:

- `A2-Bootstrap.ps1` (from the USB, via `FirstLogonCommands`) re-copies the core scripts and starts the task.
- The task also has its own sign-in and startup triggers, so it starts even if the bootstrap can't find the USB.

## 3. The controller: `PostInstall.ps1`

Runs as SYSTEM, one instance at a time (global mutex), and keeps its progress in `C:\ProgramData\A2Refurb\postinstall-state.json`, so every restart resumes where it left off.

**Every run:** puts Windows Boot Manager first in the firmware boot order (so a restart with the USB still plugged in can never boot back into Setup), sets Eastern Time, turns on the latest-updates toggle, syncs the clock, and opens Settings > Windows Update for the Owner.

**Phases:**

| Phase | What happens |
|---|---|
| Initialize | `Power-Manager.ps1 -Action Start`: temporary plan with no sleep/screen-off, Fast Startup off (so startup tasks always fire). |
| Updating | Loop: make sure there's internet (`WiFi-Manager.ps1` imports `A2Guest.xml` from the USB if needed) → restart first if Windows has a restart pending → wait while Windows' own updater is busy → run `Update-Manager.ps1`. |
| Verifying | After an empty scan: wait 10 minutes, press **Check for updates** for Windows (`UsoClient StartInteractiveScan`), then **Download & install / Retry** (`StartDownload`, `StartInstall`), wait until idle, scan again. Needs **2 clean scans ≥10 minutes apart**, then does **one final planned restart** and verifies again. |
| Finalizing | `Finalize.ps1`, then cleanup (below). |
| Complete | Nothing left on the laptop. |

**Restarts:** a restart is triggered by any of: Component Based Servicing RebootPending / RebootInProgress / PackagesPending, Windows Update RebootRequired, `SystemInfo.RebootRequired`, or any update waiting on a restart. It uses `shutdown /r /t 30` and replaces a restart Windows scheduled for later.

**Safety limits:** up to 20 restarts and 5 restarts in a row with nothing installed; transient errors (Wi-Fi drop, Windows Update service errors) retry with growing waits, then trigger a self-healing restart. Hitting a limit sets `NeedsAttention`, copies logs to the USB, and keeps the task installed so a later restart or `Repair-And-Start.ps1` can resume it.

## 4. Updates: `Update-Manager.ps1`

- Scans Windows Update online. An empty result is trusted only when the scan reports full success.
- Also picks up what the **Settings page** has been offered (preview updates, optional drivers). Those are best effort: if one can't download, it's skipped without counting as a failure.
- Installs **everything**: security, cumulative, preview, .NET, drivers, feature upgrades, firmware. Firmware/BIOS waits only if the laptop is **on battery**.
- Updates that may ask for input are installed in a separate forced-quiet batch.
- Each update's failures are counted **once per boot**. A failed update is retried after the next restart and excluded (and listed in the report) after failing in 3 separate boots, so one broken driver can never loop forever.
- Exit codes back to the controller: `0` clean, `2` progress (run again), `3010` restart needed, `1` retry. Details go to `update-result.json`.

## 5. Cleanup

**`Finalize.ps1`:** restores the original power plan and Fast Startup setting, disconnects and **forgets the A2Guest Wi-Fi**, turns off any auto sign-in, re-checks Eastern Time and the latest-updates toggle, writes `C:\ProgramData\A2Refurb-Result.txt`.

**`PostInstall.ps1` then:**
1. Removes every `A2Refurb*` scheduled task, every Run/RunOnce entry, Startup-folder file and `SetupComplete.cmd` that references A2Refurb.
2. Copies all logs, state files and the report to the USB: `A2Refurb-Logs\<computer>-<serial>-<time>-COMPLETE\`.
3. Empties `C:\Windows\Temp`, every user's `%Temp%`, and `C:\Windows\Prefetch` (files in use are skipped).
4. Deletes `C:\ProgramData\A2Refurb` and the report.

Kept on purpose: the Owner account, Eastern Time, the latest-updates toggle, and all non-A2Refurb files. Nothing on the USB is ever deleted or changed; it only gains log folders.
