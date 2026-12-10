# mtr_setup_portable

Sets up Windows on a Microsoft Teams Rooms (MTR) PC from a USB stick. Installers and wallpaper come
from the stick. The report goes back to the stick. No network share is needed.

Matches script version `2026.12.10-001`.

| Find | Section |
|---|---|
| How to run it | [1](#1-run-it) |
| The setup prompt | [2](#2-the-prompts) |
| Audio settings | [3.6](#36-audio) |
| Software and default ticks | [3.2](#32-software-defaults) |
| Change a default | [4](#4-change-a-default) |
| The report | [5](#5-report-and-end-of-run) |
| Fix a problem | [6](#6-troubleshooting) |

---

## 1. Run it

1. Copy the whole `mtr_setup_portable` folder to a USB stick, with `assets\Software` and `config`.
   The installers are not in git: put them in `assets\Software` first
   ([assets/Software/README.md](assets/Software/README.md)). For a fresh TightVNC install, put the
   VNC password on the first line of `vnc-password.txt` next to the script (git-ignored; VNC uses
   the first 8 characters).
2. Sign in to the MTR as the local **Admin** account.
3. Put the stick in the MTR. Double-click `run-mtr_setup.bat` on the stick.
4. Click **Yes** on the UAC prompt.
5. Set the setup prompt, then click **Config + Software** ([2](#2-the-prompts)).
6. Do not touch the keyboard or mouse until the summary shows. The only exception is the Logitech
   Sync window ([3.2](#32-software-defaults)).
7. Keep the stick in the MTR until the summary shows.
8. Wait 120 seconds. The MTR logs off, or restarts if a restart is pending.

---

## 2. The prompts

Each prompt continues with its defaults after 60 seconds. Touch a control to stop the countdown.

**Setup prompt**

| Control | Default |
|---|---|
| Site template | `Generic` |
| Software tick-boxes | See [3.2](#32-software-defaults) |
| Turn display off after | 20 minutes (5 on Yealink, 20 on Crestron) |
| Disable Wi-Fi | Ticked |
| Overwrite Hostname | Unticked. Tick it to rename a PC that already has a real name |

- Change the site template first. It resets the software ticks.
- Q-SYS Control and Extron Control cannot both be ticked.
- Blocked software is greyed out and cannot be ticked (Crestron: Extron Control, Q-SYS Control. Yealink: Q-SYS Control).
- **Config Only** applies the settings and installs no software. **Cancel** changes nothing.

**Hostname prompt** opens for a `DESKTOP-xxxxxxx` name, or when **Overwrite Hostname** is ticked.
Use 1 to 15 letters, digits or hyphens. The new name applies after the restart at the end of the run. It opens before the Logitech Sync window.

**Logitech Sync Provision Code** opens when Logitech Sync is ticked and the PC is not yet connected to a
Sync Portal room. Get the code from Sync Portal > Meeting Rooms > the room > **Provision**: 12 letters
and digits, for example `B2SG-S3ZS-PZWV`. Click **Use code**, or **Connect later** to connect by hand.

**Q-SYS Control Version** opens when Q-SYS Control is ticked, after the Sync window. Pick a version from
the installers on the stick (newest is picked). The window also shows the installed version. Click
**Install** or **Don't install**. Pick an older version and click **Install** to downgrade: the newer one is uninstalled first. After the 60-second countdown, a newer installed version is kept.

---

## 3. What it sets

The numbers match the script sections. Every step records `OK`, `SKIP` or `FAILED`, and the run
continues after a failure. `HKCU` settings apply to the Admin account only.

### 3.0 Hostname

Renames a `DESKTOP-xxxxxxx` PC to the name you type. Other names stay as they are.

### 3.1 Shortcuts and folders

| Item | Where |
|---|---|
| `_mtrsetup` work folder (report, installer logs) | `Downloads` |
| `_temp` empty folder for your own files | `Downloads` |
| `_mtrsetup`, MTR console | Desktop |

### 3.2 Software Defaults

| Software | Generic | Yealink | Crestron |
|---|---|---|---|
| 7-Zip | Ticked | Ticked | Ticked |
| Extron Control | - | - | Blocked |
| Firefox ESR | Ticked | Ticked | Ticked |
| Logitech Sync | Ticked | - | - |
| Q-SYS Control | - | Blocked | Blocked |
| Splashtop Streamer | - | - | - |
| TightVNC | Ticked | Ticked | - |

- Ticked = installed by default. '-' = unticked. Blocked = greyed out, cannot be ticked.
- The Generic ticks come from `Ticked` in `config\clients\Generic.psd1`. The Yealink and Crestron
  templates then untick or block items. See [4](#4-change-a-default).
- Software at the same or a newer version is skipped. An older version is upgraded. Exception: a
  Q-SYS Control version picked in its window ([2](#2-the-prompts)).
- All installs are silent. Install logs: `Downloads\_mtrsetup\Software`.
- Add a Q-SYS Control version: copy its `Q-SYS Control For MTR Installer <version>.exe` into
  `assets\Software\QSYS` on the stick (or into a subfolder of it).

**Logitech Sync room connection.** A PC already connected to a room is skipped. Otherwise, after the
Sync install, Sync opens with the provision code on the clipboard. A small window at the bottom right
shows the code.

1. In Logitech Sync, click **Get Started** or **Connect room**.
2. Select **Room provision code**.
3. Press **Ctrl+V**, or type the code.
4. Wait until Sync connects the room. The small window then closes by itself.
5. If the small window stays open, click **Connected** or **Not connected**.

### 3.3 Start menu

| Setting | Value |
|---|---|
| Recommendations, recent files, most-used apps, recently added apps | Off |
| Recommended section | Hidden (`SKIP` if the policy key is locked) |
| Pinned apps | None |
| Folders next to the power button | Settings, Downloads |

### 3.4 Taskbar

| Setting | Value |
|---|---|
| Search, Task View, Widgets | Off (Widgets removed; its Settings toggle still shows On) |
| Alignment | Left |
| Tray icons | All shown |
| Badges, flashing, share any window, auto-hide | Off |
| Buttons | Always combined, smaller when full |
| Pins | File Explorer, MTR console, Settings, Firefox, Yealink Room Connect (Yealink only), Logitech Sync. The last three only if installed |

### 3.5 File Explorer

| Setting | Value |
|---|---|
| File extensions | Shown |
| Downloads, Group by | (None) |

### 3.6 Audio

| Device | Renamed to | Volume | Set as |
|---|---|---|---|
| Room speaker | **Room Audio Output** | **60** | Default device and default communications device |
| Room mics | **Room Mics** | **100** | Default communications device |
| Content capture | **Content Capture Input** | **100** | Default device |
| All other outputs and inputs | - | - | **Disabled** |

- Device names: `config\audio.psd1`. No speaker or mics found = audio not changed, and the report lists the devices it found.
- Enable a disabled device: `mmsys.cpl` > right-click > **Show Disabled Devices** > **Enable**.

### 3.7 Power

| Setting | Value |
|---|---|
| Sleep, hibernate, hybrid sleep | Never / off |
| Display off | From the prompt (20 minutes, 5 on Yealink, 20 on Crestron) |
| USB selective suspend, PCIe power saving, USB device power saving | Off |
| Wake from presence sensor and touch screen | On (`SKIP` if the PC does not have them) |
| Modern Standby | Off (after a restart) |

### 3.8 Network and remote management

| Setting | Value |
|---|---|
| Wired adapter | Renamed `LAN`. Not renamed when another adapter already has the name |
| Wi-Fi | Disabled if ticked. Stays on if no wired adapter has an address and a default gateway |
| IPv6 | Off on every network adapter (IPv4 is not changed) |
| Time (NTP) | The client's `NtpServer`, or `au.pool.ntp.org` and `time.cloudflare.com`. Windows Time set to Automatic, clock synced once |
| Network category | Private |
| WinRM (PowerShell Remoting) | On |
| Ping | On |
| Q-SYS Control firewall | Inbound allow rule for the app (the Q-SYS Core connects on TCP 2112), all profiles (Domain, Private, Public). Only when Q-SYS Control is installed |
| TightVNC | "Hide desktop wallpaper" off, "Serve Java Viewer" off |

### 3.9 Appearance

| Setting | Value |
|---|---|
| Wallpaper | `assets\AV-OOS-BG-Blue.png` (set in the client template), or a solid colour (`BackgroundColor`) |
| Theme | Dark, automatic accent colour |

### 3.10 Cleanup

Removes the Xbox, WhatsApp, Solitaire and LinkedIn Store apps, and TeamViewer.

Then restarts Explorer, which shows the new taskbar pins. The report has an `Explorer restart` line.

---

## 4. Change a default

Edit `mtr_setup_portable\config` on the stick, not the script. The next run from that stick uses the change.

| To change | File | Setting |
|---|---|---|
| Client wallpaper or solid colour | `clients\<client>.psd1` | `Wallpaper` or `BackgroundColor` |
| Client default ticks | `clients\<client>.psd1` | `Ticked` |
| Client auto-select network | `clients\<client>.psd1` | `Network` |
| Client time servers | `clients\<client>.psd1` | `NtpServer` (leave out = default) |
| Client display-off default | `clients\<client>.psd1` | `DisplayTimeoutMinutes` (wins over the make's) |
| Make: unticked, blocked software | `vendors\<make>.psd1` | `Unticked`, `Blocked` |
| Make: display-off default | `vendors\<make>.psd1` | `DisplayTimeoutMinutes` |
| Audio device names | `audio.psd1` | `Output`, `Input`, `Content`, `OutputFallback`, `InputFallback` |

- Add a client: copy `Generic.psd1` to a new name (letters, digits, `-`, `_` only). Put its
  wallpaper in `assets` and give that path in `Wallpaper`.
- A config fault stops the run with `CONFIG ERROR:` before anything changes.

---

## 5. Report and end of run

- Report: `<HOSTNAME>_Applied-Settings.log` in `Downloads\_mtrsetup` and in `logs` on the stick.
- After 120 seconds the MTR logs off, or restarts if a restart is pending.

---

## 6. Troubleshooting

**Start the run**

| Problem | Do this |
|---|---|
| `ERROR: mtr-windows-settings.ps1 not found next to this batch file` | Copy the whole `mtr_setup_portable` folder to the stick, not only the batch file |
| `ERROR: config\clients\Generic.psd1 not found` | Copy the `config` folder to the stick too |
| "The script stopped with exit code ..." | The script stopped part way. Read the red text above it and take a photo of the window. The MTR does not log off |
| `CONFIG ERROR: ...` | Correct the config file named in the message ([4](#4-change-a-default)). Nothing on the MTR was changed |

**Prompts**

| Problem | Do this |
|---|---|
| Wrong site template picked | Pick the correct one in the drop-down. It resets the ticks |
| A software item is greyed out | It is blocked on this make of MTR. See [3.2](#32-software-defaults) |
| Extron Control greys out | Q-SYS Control is ticked. They cannot both be installed |
| Sync code window: "Not valid: 12 letters and digits, no I, L, O or U" | Check the code in Sync Portal. A round character is the digit 0. Or click **Connect later** |
| No Sync code window, with Logitech Sync ticked | Normal. The PC is already connected to a room. The report shows `already connected: <room> in <org>` |

**Report lines** (`FAILED` = tried and broke)

| Line | Do this |
|---|---|
| `FAILED Start Folders page` or `FAILED Start folder: ...` | A window took the focus from Settings. Do not touch the MTR during the run. Run it again |
| `FAILED ... not found: <path>` | The file is not on the stick. Put the installer in `assets\Software` ([assets/Software/README.md](assets/Software/README.md)) |
| `FAILED TightVNC install = no VNC password` | Put the VNC password on the first line of `vnc-password.txt` next to the script, then run it again |
| `FAILED` on a software install | Read its install log in `Downloads\_mtrsetup\Software`. Run it again |
| `FAILED Q-SYS Control install = no installer` | No Q-SYS installer on the stick. Copy one into `assets\Software\QSYS` ([3.2](#32-software-defaults)) |
| `FAILED Q-SYS Control install = downgrading ... - not done` | The newer version could not be uninstalled. Nothing was installed. Uninstall Q-SYS Control in Settings > Apps, then run it again |
| `Q-SYS Control install = already installed (x)` | Normal after the countdown: a newer installed version is kept. To downgrade, pick the version and click **Install** |
| `FAILED Logitech Sync install`, detail `Sync.exe is missing` | The Sync install is broken and the installer did not fix it. Uninstall Logitech Sync in Settings > Apps and install it again by hand |
| `SKIP Sync room connection = no provision code` | Connect the room by hand: Sync > **Connect room** > **Room provision code** |
| `FAILED Sync room connection = not connected` | Make a new code in Sync Portal and connect the room by hand |
| Sync: "This room already has host PC" | The room is connected to another PC. Remove that PC in Sync Portal first |
| `SKIP Audio ...` or the wrong audio device renamed | Connect the device. The `SKIP Audio devices` line lists the devices found: add the right name to `audio.psd1` |
| A needed audio device is disabled | `mmsys.cpl` > **Show Disabled Devices** > **Enable**. Then add its name to `audio.psd1` |
| `FAILED Time sync = not synced` | The MTR cannot reach the time servers. Ask the client to open UDP 123, or add their own server as `NtpServer` |
| `SKIP Wi-Fi = left on` | No wired adapter had an address and a default gateway. Connect the LAN and run it again |
| `SKIP LAN adapter = not renamed`, "the name LAN is taken" | An old or unplugged adapter has the name. Rename it in Device Manager or `ncpa.cpl`, then run it again |
| `FAILED Q-SYS Control firewall rule`, block rule named | A Windows block rule for the app wins over the allow rule. Turn the named rule off in Windows Defender Firewall |
| `SKIP Q-SYS Control firewall rule = not done` | Q-SYS Control is not installed. Check its install line |
| `FAILED Default browser` | Set Firefox as the default browser by hand in Settings |

**Expected `SKIP` lines** (no action)

| Line | Why |
|---|---|
| `AllowNewsAndInterests (policy)` | The policy key is locked on MTR builds. Widgets are removed in a different way |
| `Xbox app = Microsoft.XboxGameCallableUI` | Windows marks it non-removable |
| `Wake: HID Human Presence Sensor` / `HID-compliant touch screen` | The MTR does not have that device |
| `<software> = not selected` | It was unticked in the setup prompt |
| `Q-SYS Control install = not installed` | **Don't install** was clicked in the Q-SYS window |
| `Taskbar pin: Logitech Sync = not installed` | Logitech Sync was not installed |
| `TightVNC settings = TightVNC not installed` | TightVNC was not installed (Crestron uses CRC) |

**After the run**

| Problem | Do this |
|---|---|
| The MTR restarted, not logged off | A restart was pending (rename, Q-SYS install or Windows Update). The report names the reason |
| The report's `User:` line shows the old `DESKTOP-...` name | Normal. The new name shows after the restart |
| Taskbar pins not shown | Sign out and sign in to the Admin account again |
| The Widgets toggle in Settings still shows On | Normal. Widgets are removed. Check the taskbar |
