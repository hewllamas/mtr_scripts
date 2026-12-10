# Vendor template: Crestron MTRs (UC-Engine). Applied when Match fits the MTR.
#
#   Match                  wildcard tested against "<Manufacturer> <Model>" from Windows
#                          (the MACHINE block of a setup log shows both). Required.
#   Unticked               software that starts unticked on this vendor's MTRs.
#                          Names: 7-Zip, Extron Control, Firefox ESR, Logitech Sync, Q-SYS Control,
#                          Splashtop Streamer, TightVNC.
#   DisplayTimeoutMinutes  default for "Display off after" (0 = never). Leave the line out to keep
#                          the script's default. -DisplayTimeoutMinutes on the command line wins.
#   Blocked                software that cannot be ticked on this vendor's MTRs: it is unticked
#                          and greyed out in the setup prompt. Same names as Unticked.
#
# TightVNC is unticked because a Crestron MTR comes with Crestron Remote Control (CRC) installed.
@{
    Match                 = '*Crestron*'
    Unticked              = @('TightVNC', 'Logitech Sync')
    Blocked               = @('Extron Control', 'Q-SYS Control')
    DisplayTimeoutMinutes = 20
}
