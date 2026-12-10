# Vendor template: Yealink MTRs (MCore). Applied when Match fits the MTR.
# See Crestron.psd1 for what each setting does.
@{
    Match    = '*Yealink*'
    Unticked = @('Extron Control', 'Logitech Sync')
    Blocked  = @('Q-SYS Control')
    DisplayTimeoutMinutes = 5
}
