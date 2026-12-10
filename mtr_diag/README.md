# mtr_diag - USB, camera and audio diagnostic

A read-only diagnostic for Teams Rooms (MTR) and house PCs in AV rooms. It collects what is
needed to chase camera and USB drop-outs: the devices, how each camera is connected, the USB and
PnP event logs, and every power-saving setting that can suspend a USB device.

**It changes nothing on the PC.** The only things it writes are its output folder and the zip
made from it. No registry, power plan, device or service is touched.

Windows PowerShell 5.1 on Windows 10 / 11. No modules, no internet.

## Usage

1. Copy the `mtr_diag` folder to the PC, or run it straight from the USB stick.
2. Double-click one of:

   | File | What it does |
   |---|---|
   | `run-mtr_diag.bat` | One-off report, 60 days of logs. |
   | `run-mtr_diag_monitor.bat` | The same report, then watches cameras and USB live. Drops show red, reconnects green. **Stop with Ctrl+C**, not the X: the zip is written when it stops. |

3. Both launchers ask for administrator rights. Choose **Yes** where allowed: the report then
   opens in a new, elevated window. Choose **No** (or cancel) and it carries on in the same window
   without admin: the group policy summary is skipped and Teams is checked for the current user only.

If double-clicking is blocked, open PowerShell in the folder:

```
powershell -NoProfile -ExecutionPolicy Bypass -File .\mtr_diag.ps1
```

### Parameters

| Parameter | Default | Meaning |
|---|---|---|
| `-Days` | 60 | Days of event logs to read. |
| `-Monitor` | off | Watch cameras / USB after the report. |
| `-IntervalSec` | 5 | Monitor poll interval, seconds. |
| `-MonitorMinutes` | 0 | Stop monitoring after N minutes (0 = until Ctrl+C). |
| `-MaxEvents` | 20000 | Cap on events read per log, newest first. |
| `-OutDir` | `logs` next to the script | Where the zip is saved. |

`Get-Help .\mtr_diag.ps1 -Full` shows the same.

### Exit codes

| Code | Meaning |
|---|---|
| 0 | Done, zip written. |
| 2 | The output folder could not be created (stick full or read-only). |
| 3 | PowerShell is in Constrained Language Mode (AppLocker / WDAC); the script cannot run on this PC. |
| 4 | The zip failed; the results are left in the folder. |

## Output

One zip per run: `logs\mtr_diag_<PC>_<yyyyMMdd-HHmmss>.zip`. Start with `summary.txt`.

| File | Contents |
|---|---|
| `summary.txt` | Everything below, readable top to bottom. |
| `system.csv`, `network.csv` | PC model, serial, BIOS, OS, last boot; IP-enabled adapters. |
| `cameras.csv` | Cameras, imaging and capture devices, present and ghost. |
| `camera_boot_check.csv` | Per camera: arrival time against last boot, USB link, USB path. |
| `audio.csv` | Present audio devices and endpoints. |
| `usb_devices.csv` | Present USB controllers, hubs and devices. |
| `problem_devices.csv` | Present devices whose status is not OK (only written if there are any). |
| `all_pnp_devices.csv` | Every PnP device, present or not. |
| `usb_pnp_events.csv` | USB / PnP events for the log window. |
| `power_settings.csv` | Active power plan values for the USB, PCIe, sleep and display settings. |
| `device_power_mgmt.csv` | Per-device power saving for controllers, hubs and cameras. |
| `restarts.csv` | Restart, shutdown and boot events. |
| `gpresult_computer.txt` | Computer group policy summary (admin only). |
| `monitor_log.csv` | Monitor mode only: START, DROPPED, CONNECTED, STATUS, HEARTBEAT (hourly), STOP. |

The output holds the hostname, serial number, IP and MAC addresses, device serials and the group
policy summary. Treat the zip as client data.

## Sections of summary.txt

1. **System** - model, serial, BIOS, OS build, last boot, uptime, network adapters.
2. **Cameras / imaging / capture** - present devices, ghosts, then the boot check and USB link path.
3. **Audio devices**
4. **USB controllers / hubs / devices**
5. **Devices with problems**
6. **USB / PnP event logs** - errors and warnings, AV-related events, unexpected shutdowns and sleep / resume.
7. **Power / USB settings** - power plan values, `DisableSelectiveSuspend`, fast startup, sleep
   states, per-device power saving, policy-enforced settings, gpresult.
8. **Restarts** - what triggered each restart, and scheduled tasks that restart the PC.
9. **Camera access / services** - camera privacy, services, Teams / Teams Rooms version, camera drivers.

## Reading the key results

### USB 2 or USB 3 camera path (section 2, `Link`)

The link is worked out from the nearest hub above the camera, using the hub's hardware ID.

| Link | Meaning |
|---|---|
| `USB 3 (on a SuperSpeed hub)` | The camera is running at USB 3 through an external hub or extender. |
| `USB 2 (on a USB 2 hub, or the USB 2 side of a USB 3 hub)` | The camera is running at USB 2. A USB 3 hub shows up in Windows as two hubs; a device that lands on the USB 2 one has not negotiated USB 3. For a USB 3 camera this points at the cable, extender or hub port. |
| `Direct on a USB 3 controller port - USB 2 or USB 3, PnP does not show which` | The camera is plugged straight into the PC. Windows does not expose the speed here; check the port and cable, or the camera's own status page. |
| `USB 2 (direct on a USB 2 controller)` | Plugged into a USB 2 only port. |

`UsbPath` lists the parents from the camera up to the controller, each hub tagged with its kind.
A USB 3 capture device that reports USB 2 will usually still work, at a lower resolution or frame
rate, and is more likely to drop.

`CameUpWithBoot False` means the camera arrived more than 10 minutes after the last boot: it was
replugged, switched between hosts, or did not enumerate at boot. With fast startup on, a shutdown
and power-on may not count as a boot, so the summary flags that this result can be a false alarm.

### Port Reset Failed ghosts (sections 2, 4 and 5)

`Unknown USB Device (Port Reset Failed)` or `(Device Descriptor Request Failed)` means a device
was seen on a port but could not complete enumeration. Present, it shows in section 5 with problem
code 43. Not present, it shows as a ghost in `all_pnp_devices.csv`, and its `Location` in
`usb_devices.csv` / the events names the hub and port.

One or two old ghosts are normal. Many of them, or ones whose times line up with the reported
drop-outs, point at the physical link on that port: cable length or quality, the extender, a hub
that is short of power, or a failing port. Match the times against the errors in section 6.

### Selective suspend (section 7)

Windows can suspend an idle USB device or hub, and some cameras and capture devices do not wake
cleanly. Three places decide it:

- **Power plan**: `USB selective suspend` = `ENABLED` allows it. `USB 3 link power management`
  above `Off` lets USB 3 links drop into low-power states.
- **Per device**: `AllowTurnOffToSavePower True` on a hub, controller or camera means Windows may
  power that device down. `n/a` means the device has no such option; `not readable` means
  Windows returned no per-device power data at all.
- **Policy**: anything listed under *Policy-enforced power settings* overrides the plan, and a
  local change will be put back at the next policy refresh. Fixing it then needs the client's IT.

`DisableSelectiveSuspend = 1` under `Services\USB` turns selective suspend off system-wide.

## Notes

- The launchers try to elevate and fall back to a non-admin run if that is refused. `mtr_diag.ps1`
  run directly does not elevate.
- A monitor window closed with the X is not zipped; the results stay in the
  `logs\mtr_diag_<PC>_<date-time>` folder.
- First used on NNSWLHD Grafton, VPT3139346 (AVer PTC310UV2 on direct USB 3, Magewell USB Capture
  SDI Gen2 through a Lightware Taurus UCX).
