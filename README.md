# mtr_scripts

Scripts for setting up and managing Windows-based Microsoft Teams Rooms (MTR) devices.

| Folder | What it is |
|---|---|
| [`mtr_setup_portable/`](mtr_setup_portable/) | Standardises Windows settings and installs software on an MTR NUC, run from a USB stick with no network needed |
| [`mtr_setup_network/`](mtr_setup_network/) | The same, run from a file share: installers and wallpaper come from the share and each report is uploaded back to it |
| [`mtr_remote_management/`](mtr_remote_management/) | A window to reach a site's AV and MTR devices: web pages, SSH, VNC, sign-out, diagnostics and remotes for TVs, projectors, screens, lights, aircons, cameras and matrix switchers |
| [`mtr_diag/`](mtr_diag/) | Read-only USB, camera and audio diagnostic for an MTR or AV room PC |

Vendor installers, passwords, share details, site data and run logs are git-ignored - see each
folder's README for what to add before running.

These scripts change system settings. Try them on a spare device before a production room.
