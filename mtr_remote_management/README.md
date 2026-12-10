# mtr_remote_management

A Windows tool to reach the AV and Microsoft Teams Rooms (MTR) devices of a site from one window.
Pick a site, a room and a device. The tool pings the room's devices, lists the open ports of the
picked device and shows a button for each thing the device offers.

## Run it

1. Put a site file in `data` ([Site files](#site-files)). `data\Example.csv` shows the format.
2. Optional: copy `remote-settings.example.psd1` to `remote-settings.psd1` (git-ignored) and fill in
   the default sign-ins. Without it, the tool asks for a password when one is needed.
3. Double-click `run-mtr_remote_management.bat`.

Windows PowerShell 5.1. The buttons open these programs when they are installed in their default
folders (see the parameters at the top of `mtr_remote_management.ps1`): Firefox, PuTTY, RealVNC
Viewer, VLC, Dante Controller and Q-SYS Designer.

## What it does

| Button | When | What |
|---|---|---|
| Open Webmin | port 80 or 443 | the device's web page in Firefox |
| Open SSH / Telnet Connection | port 22 or 23 | PuTTY |
| Open VNC Remote | port 5900 | RealVNC Viewer |
| Open Logoff Tool | port 5985 (WinRM) | lists the MTR's sign-ins, signs one out or restarts the PC |
| Run MTR Diagnostic | port 5985 (WinRM) | runs `..\mtr_diag\mtr_diag.ps1` on the MTR and brings back its zip |
| Open Q-SYS Designer | port 1710 | the installed Designer that matches the Core's firmware |
| Open Dante Controller | the device answers Dante | Dante Controller |
| Open Camera Feed | port 554 | the camera's RTSP stream in VLC |
| TV, projector, screen, light, aircon, camera and matrix windows | by device | a remote window of its own ([modules](modules)) |

The full list is in the header of `mtr_remote_management.ps1`.

- **Scan This Network** (the first site in the list) finds the devices on this PC's networks, or on
  subnets you type, and names what it can. **Save Site** keeps a scan as `data\discovered-<name>.csv`.
- **Import Site Data** reads a network register (.xlsx) and writes the site files
  (`modules\netreg-import.ps1`).
- Nothing on a device changes until a button is pressed.

## Site files

| File | What | In git |
|---|---|---|
| `data\<Client>.csv` | the site's devices: client, site name, room, description, model, IP and more | No (only `Example.csv`) |
| `data\<Client>.credentials.csv` | device usernames and passwords from the register | No |
| `data\<Client>.mtr-accounts.csv` | Teams room accounts from the register | No |
| `data\discovered-<name>.csv` | a saved network scan | No |
| `data\oui-lookup.txt` | MAC prefix to maker, from the public IEEE lists (`working_files\build-oui-lookup.ps1`) | Yes |

A Windows sign-in typed in the logoff or diagnostic window that works is saved to the site's
`.credentials.csv`, so the tool does not ask again.

## Logs

`logs\yyyy-MM-dd_mtr_remote_management.log`: start and close, what was picked, each button, scans
and errors. Passwords are never written to it. MTR diagnostic zips go to `logs\mtr_diag_logs`.

## Stand-alone windows

`modules\independant_module_launchers\run-mhi-aircon-control.bat` opens the MHI air conditioner window
without the main tool. Set `AC_IP` at the top, or give the IP as the first argument.

## Working files

| File | What |
|---|---|
| `test-mtr-connection.ps1` | checks a new or failing MTR: ping, WinRM, TrustedHosts, proxy |
| `build-oui-lookup.ps1` | rebuilds `data\oui-lookup.txt` from the IEEE lists |
| `test-sony-visca-reply-port.ps1` | read-only: does a Sony PTZ camera reply to the source port or always to UDP 52381? |
