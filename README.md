# A2Refurb – hands-free Windows 11 refurbishment USB

A2Refurb turns a Windows 11 installer USB into a mostly hands-free refurbishing tool. Plug it in, boot the laptop from it, create the local **Owner** account, and walk away. It:

1. Erases the laptop's internal drive (never the USB) and installs Windows 11.
2. Connects to your shop Wi-Fi.
3. Installs **every** Windows update, driver, preview update and firmware update, restarting as many times as needed, and resumes on its own after every restart.
4. Verifies that nothing is left, the same way you would by clicking **Check for updates** in Settings.
5. Cleans up after itself: disconnects and forgets the Wi-Fi, restores normal power settings, empties Temp, %Temp% and Prefetch, and deletes all of its scripts, scheduled tasks and startup entries from the laptop.

When it's finished, the laptop has Eastern Time, the "Get the latest updates as soon as they're available" toggle turned on, the **Owner** account, and no trace of the refurbishing scripts. The USB keeps all its files, plus a log folder for each laptop.

> ⚠️ **This erases the laptop's internal drive.** Only boot it on machines you intend to wipe.

---

## What you need

- A USB drive, 16 GB or larger (a name-brand drive is best).
- A Windows 11 ISO (from Microsoft's download page).
- [Rufus](https://rufus.ie).
- Your shop Wi-Fi name and password.
- A wired charger for each laptop. Firmware/BIOS updates only install while the laptop is plugged in.

---

## 1. Make the USB (one time)

1. Open **Rufus**, select your USB drive and the Windows 11 ISO.
2. Partition scheme **GPT**, target system **UEFI**, file system **NTFS**. Leave Quick format and the label/icon option on.
3. Click **Start**. When Rufus shows its **"Customize Windows installation"** popup, **untick every box** and click OK. A2Refurb supplies its own answer file.
4. When Rufus finishes, copy **everything inside the `usb` folder** of this repo onto the root of the USB, the same folder that holds `setup.exe` and `sources`. Choose **Replace** if asked.

The USB root should then contain:

```
autounattend.xml      A2-DiskPrep.cmd      A2-Bootstrap.ps1      A2Guest.xml      Set-WiFi.cmd/.ps1
A2Drivers\Storage\    sources\$OEM$\...    setup.exe, boot\, efi\ ... (from Rufus)
```

## 2. Set your Wi-Fi (one time)

**Easy way:** on the USB, double-click **`Set-WiFi.cmd`**. A small window opens: type your Wi-Fi name and password, pick the security type (leave **WPA3/WPA2** unless your router is old), and click **Save**. It writes `A2Guest.xml` on the USB and first backs up the previous one to `A2Guest-backups\`. It changes nothing on the computer you run it on.

**By hand:** open **`A2Guest.xml`** on the USB in Notepad and change **only these two lines**:

```xml
<name>YOUR_WIFI_NAME</name>                 <!-- inside <SSID>: your network name, exact and case-sensitive -->
<keyMaterial>YOUR_WIFI_PASSWORD</keyMaterial>
```

- **Leave the top `<name>A2Guest</name>` alone.** That is the profile's internal name, which the scripts use to connect to it and later delete it. Your real network name goes in the `<SSID>` section.
- **Don't rename the file.** It must stay `A2Guest.xml` at the root of the USB.
- No script needs editing for a different network or password. Everything comes from this one file.
- The template uses WPA3 with WPA2 fallback, which works on most routers. For an older WPA2-only router, change `WPA3SAE` to `WPA2PSK` and delete the `<transitionMode ...>` line.
- The password is stored in plain text on the USB. It is **never copied onto the laptops** (it's read from the USB and the saved network is deleted at the end). **Never commit your real password to GitHub.** Keep the repo copy as the placeholder template.

## 3. Storage drivers (only for some laptops)

Some HP and Dell laptops run their SSD in **Intel VMD / RST / Optane** mode, which Windows Setup can't see without a driver. If that happens, A2Refurb stops safely (see below) and erases nothing. Two fixes:

- **Recommended (stays hands-free):** download the Intel Rapid Storage Technology (RST/VMD) "F6" driver for that model from the manufacturer's support site, unpack it, and copy the folder containing the `.inf` files (e.g. `iaStorVD.inf` or `iaStorAC.inf`) into `A2Drivers\Storage\` on the USB. Drivers for several models can live there together; the script loads all of them and Windows uses whichever fits.
- **Or:** turn off Intel VMD / RST / Optane (or set storage to AHCI) in that laptop's BIOS.

---

## 4. BIOS settings (each laptop)

- **USB boot enabled** (and UEFI boot mode). Secure Boot can stay **on**, since Windows 11 media is signed.
- Use the one-time boot menu to pick the USB: **HP: F9 · Dell: F12 · Lenovo: F12**. A2Refurb then puts Windows first in the boot order itself, so later restarts boot Windows even with the USB still plugged in.
- Plug in the charger.

## 5. Refurbish a laptop

1. Plug in the USB and charger, boot from the USB.
2. A black window briefly lists the drives, e.g. `Disk 0 [NVMe]: internal drive`, `Disk 1 [USB]: installer USB, skipped`. It erases **only** the internal drive and Windows Setup continues by itself.
3. At the **"Let's connect you to a network"** screen:
   - Press **Shift + F10** (on some laptops **Shift + Fn + F10**).
   - Type `start ms-cxh:localonly` and press **Enter**.
   - Enter the user name **`Owner`** (capital **O**), leave the password **blank**, and click **Next**.
4. Windows finishes setting up and signs in as Owner. **From here on, don't touch it.** Leave the USB and charger plugged in.
5. Wait about **2–4 hours** (depends on the laptop and how many updates it needs). It will restart many times, and the Settings > Windows Update page opens on its own so you can watch. Touchpad/keyboard may stop briefly while drivers install; that's normal.

### How you know it's done

- The **Wi-Fi icon shows disconnected** and the A2Guest network is gone from the Wi-Fi list.
- `C:\ProgramData\A2Refurb` no longer exists.
- Settings > Windows Update says **You're up to date**.
- The USB has a new folder `A2Refurb-Logs\<computer>-<serial>-<time>-COMPLETE`.

Then unplug the USB. Windows activation and a hardware check (keyboard, screen, camera, battery, ports) are still up to you.

---

## What happens behind the scenes

See **[docs/HOW-IT-WORKS.md](docs/HOW-IT-WORKS.md)** for the full flow, and **[docs/TROUBLESHOOTING.md](docs/TROUBLESHOOTING.md)** if a laptop stops or gets stuck.

## Repository layout

```
usb/                                   copy the CONTENTS of this folder to the USB root
  autounattend.xml                     Windows Setup answer file
  A2-DiskPrep.cmd                      picks and partitions the internal drive only (runs inside Setup)
  A2-Bootstrap.ps1                     first sign-in: copies scripts and starts the automation
  A2Guest.xml                          Wi-Fi profile template (edit SSID + password)
  Set-WiFi.cmd / Set-WiFi.ps1          Wi-Fi setup window that writes A2Guest.xml (backs up the old one)
  A2Drivers/Storage/                   optional Intel RST/VMD storage drivers
  sources/$OEM$/$$/Setup/Scripts/
    SetupComplete.cmd                  registers the automation at the end of Setup
  sources/$OEM$/$1/ProgramData/A2Refurb/
    PostInstall.ps1                    the controller: state, restarts, verification, cleanup
    Update-Manager.ps1                 scans, downloads and installs updates
    WiFi-Manager.ps1                   connects to / forgets the Wi-Fi from A2Guest.xml
    Power-Manager.ps1                  temporary no-sleep power plan, restored at the end
    Finalize.ps1                       restores settings, forgets Wi-Fi, writes the QA report
    Register-Startup.ps1               registers the startup task
    Update-Visual.ps1                  opens Settings > Windows Update for the Owner to watch
    Repair-And-Start.ps1               manual: restart a stuck run with fresh scripts
    Start-PostInstall.ps1              manual: start the automation by hand
    BIOS-Detect.ps1, BIOS-Configure.ps1, Check-InstallDisk.ps1, Install-Windows.ps1
                                       read-only inventory/preflight tools (no changes made)
    OOBE-AutoFallback.ps1, OOBE-Recovery.cmd
                                       manual helpers for the local-account screen
    Cleanup-Manager.ps1                legacy, not used by the current flow
docs/
```

Windows Setup copies everything under `sources\$OEM$\$1\` to `C:\` and `sources\$OEM$\$$\` to `C:\Windows\` during installation. **Edits must be made in those `$OEM$` folders on the USB**; other copies are never used.

## Customizing

- **Windows edition:** `autounattend.xml` installs **Windows 11 Home** (`/IMAGE/NAME`). Change the value to e.g. `Windows 11 Pro` for Pro.
- **Time zone:** Eastern Time is set in `PostInstall.ps1` (`Set-ShopPreferences`) and re-checked in `Finalize.ps1`.
- **Account name:** `Owner` is referenced in `PostInstall.ps1` (`Start-UpdateVisual`) for the Settings window only.

## Disclaimer

Provided as-is. It erases disks by design. Test on a spare machine first.

---

## Support the project

A2Refurb is free and always will be, under the [GPL-3.0 license](LICENSE). Donations are entirely voluntary: they unlock nothing, and every feature works the same without one.

I built it to take the boring, hours-long part of refurbishing laptops off my plate, and I'm sharing it in case it saves you time too. If it's saved you a few hours (or a few headaches), and you feel like chipping in, donations are appreciated but never expected. They help me keep testing on more laptop models and adding fixes.

**Support the developer**

[![Donate with PayPal](https://img.shields.io/badge/Donate-PayPal-0070BA?logo=paypal&logoColor=white)](https://paypal.me/WilliamWoods258)

### Support A2 Computers – Ann Arbor, Michigan

A2Refurb was built for the refurb bench at **A2 Computers in Ann Arbor, Michigan**. Show them some support, or leave them a good review!

[![Support A2 Computers](https://img.shields.io/badge/Support-A2%20Computers-0070BA?logo=paypal&logoColor=white)](https://www.paypal.com/ncp/payment/FG6MA5JNYR77Y)

Can't donate? No problem. A ⭐ star on the repo, a bug report, or telling another refurbisher about it helps just as much.