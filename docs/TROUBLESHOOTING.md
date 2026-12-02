# Troubleshooting

Open PowerShell **as administrator** (right-click Start → Terminal (Admin)) for these commands.

## Where to look

| What | Command |
|---|---|
| Main log | `Get-Content C:\ProgramData\A2Refurb\Logs\PostInstall.log -Tail 40` |
| Update log | `Get-Content C:\ProgramData\A2Refurb\Logs\windows-update.log -Tail 40` |
| Current phase | `Get-Content C:\ProgramData\A2Refurb\postinstall-state.json` |
| Task status | `Get-ScheduledTaskInfo A2Refurb-PostInstall` |
| Finished/stuck machines | the `A2Refurb-Logs` folder on the USB |

`PostInstall.log` only adds a line when each update step **finishes**. Long gaps (30–60+ minutes) are normal during big downloads; check `windows-update.log` for live progress.

## Setup stops: "A2 DISK PREP STOPPED – NOTHING WAS ERASED"

- **Found 0 internal drives:** Setup can't see the SSD. Add the Intel RST/VMD driver to `A2Drivers\Storage`, or turn off Intel VMD/RST/Optane in the BIOS. (Also check that the SSD is detected in the BIOS at all.)
- **Found 2 or more:** the laptop has several internal drives; A2Refurb won't guess which to erase. Remove the extra drive or install manually.
- Details: `A2-DiskPrep-STOPPED.log` on the USB.

## It doesn't seem to be restarting

- Touchpad/keyboard freezing for a while is normal; new input drivers need a restart.
- It waits up to 30 minutes when Windows' own updater is busy ("other updates are in progress"), then continues.
- If `PostInstall.log` has had no new line **and** `windows-update.log` hasn't changed for over 45 minutes, send/collect the logs.

## "Phase": "NeedsAttention"

The run hit a safety limit. The reason is in `LastError` and the logs were copied to the USB. A restart retries automatically. To restart with fresh scripts and reset the counters, run (replace `D:` with the USB's letter):

```
powershell -ExecutionPolicy Bypass -File "D:\sources\$OEM$\$1\ProgramData\A2Refurb\Repair-And-Start.ps1"
```

## Settings shows "Retry" / "Download & install"

Those are Windows' own attempts that collided with the script. During verification A2Refurb tells Windows to retry and install them, then does a final restart before cleaning up.

## Wi-Fi doesn't connect

- Check the network name (case-sensitive) and password in `A2Guest.xml`, and that the top `<name>A2Guest</name>` is unchanged.
- For a WPA2-only router, use `WPA2PSK` and remove the `transitionMode` line.
- Some laptops need a Wi-Fi driver Windows doesn't include. Use a USB Ethernet adapter, or plug in Ethernet; any internet connection works.

## The USB keeps showing "You need to format the disk"

That was caused by old answer files that erased *Disk 0*, which on some laptops is the USB. The current `A2-DiskPrep.cmd` never touches USB drives. Also always **Eject** before unplugging the USB.
