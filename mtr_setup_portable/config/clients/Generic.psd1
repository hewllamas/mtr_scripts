# Client template: Generic. The default template, used when no other template's Network matches.
# The file name is the template name shown in the setup prompt and used with -site.
# Use only letters, digits, - and _ in a client file name (no spaces).
#
#   Wallpaper  desktop background. A path that does not start with a drive or \\ is read from
#              the mtr_setup_portable folder on the stick, e.g. assets\AV-OOS-BG-Blue.png.
#   Ticked     software ticked by default for this client. Everything not listed starts unticked.
#              The vendor template can still untick or block an item on its make of MTR.
#              Names: 7-Zip, Extron Control, Firefox ESR, Logitech Sync, Q-SYS Control,
#              Splashtop Streamer, TightVNC.
#   Network    regex on the MTR's IPv4 addresses that selects this template by itself. $null = never.
#   NtpServer  optional: this client's time servers, e.g. @('ntp.client.local', '10.1.1.1').
#              Leave the line out to use the default: au.pool.ntp.org, time.cloudflare.com.
#   BackgroundColor  optional, in place of Wallpaper: a solid desktop colour, no picture. Red, green and
#              blue, 0-255, e.g. '76 74 72' (dark grey). Use Wallpaper or BackgroundColor, not both.
#   DisplayTimeoutMinutes  optional: display-off default in minutes for this client (0 = never),
#              e.g. 20. Wins over the vendor template. Leave the line out to use the vendor's or 20 min.
@{
    Wallpaper = 'assets\AV-OOS-BG-Blue.png'
    Ticked    = @('7-Zip', 'Firefox ESR', 'Logitech Sync', 'TightVNC')
    Network   = $null
}
