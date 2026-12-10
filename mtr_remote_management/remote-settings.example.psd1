# Copy this file to remote-settings.psd1 (git-ignored) next to mtr_remote_management.ps1 and fill it in.
# These are the fall-back sign-ins, used when a site's <Client>.credentials.csv has nothing for the
# device. Leave a value empty ('') to be asked instead. Leave the file out and the tool still runs.
@{
    VncPassword       = ''        # VNC on an MTR (RealVNC Viewer)
    MtrAdminUser      = 'Admin'   # the local account on an MTR (logoff tool, diagnostic)
    MtrAdminPassword  = ''        # that account's usual password; tried before DevicePassword
    DeviceUsername    = 'admin'   # SSH
    DevicePassword    = ''        # SSH and other device sign-ins
    ProjectorPassword = ''        # PJLink projectors
    QsysVersion       = '9.13.2'  # Q-SYS Designer to open when no version is documented or none matches
}
