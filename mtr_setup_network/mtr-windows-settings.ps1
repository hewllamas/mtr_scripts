<#
    mtr-windows-settings.ps1  (NETWORK edition)

    Standardises Windows shell, power, audio and desktop settings on MTR NUCs,
    with a client (site) template from config\clients. Run elevated as the ADMIN account - the HKCU settings
    apply only to the account that runs it, not to the Skype/MTR auto-logon account.

    Reads the wallpaper, the MTR console, the empty Start layout and the
    installers off the share, and writes a per-host report into
    Downloads\_mtrsetup and uploads it to the share.

    The portable edition (mtr_setup_portable in the same repo) does the same
    from a USB stick. Both carry the same settings and installs.

    Usage:  run-mtr_setup.bat  (or powershell.exe -ExecutionPolicy Bypass -File
            .\mtr-windows-settings.ps1). The share details come from
            network-settings.psd1 next to this script, or from parameters.
#>

# NOTE: there is no default share host, account, password or VNC password. Put them
#       in network-settings.psd1 next to this script (git-ignored - copy
#       network-settings.example.psd1), or pass them as parameters. The share
#       account is stored in the MTR's credential manager for the Admin user.
param(
    [string]$Site           = 'Generic',         # site template, one per file in config\clients: wallpaper, repo shortcut, default ticks. Auto-picked from this PC's IP when not given; also picked in the setup prompt
    [string]$ConfigRoot     = (Join-Path $PSScriptRoot 'config'),   # client and vendor templates; the launcher stages the folder next to this script
    [string]$ShareHost      = '',                       # where the share is reached: a name or an IP. The launcher passes the address it was started from
    [string]$ShareMachine   = '',                       # the file server's computer name - only qualifies the share account, so $ShareHost can be an IP. Default: $ShareHost
    [string]$ShareUser      = '',                       # local account on the file server, used as ShareMachine\ShareUser
    [string]$SharePass      = '',
    [string]$VncPassword    = '',                       # used for both the viewer and admin passwords; VNC auth honours 8 chars max
    [string]$ToolShare      = 'MTR\mtr_setup_network',  # path under \\$ShareHost holding this tool: run-mtr_setup.bat, assets\, logs\
    [string]$SourceFile,                                # wallpaper; when not given it comes from the site template
    [string]$TempFolderName = '_mtrsetup',
    [string]$SoftwareShare  = 'Software',               # share under \\$ShareHost holding the installers
    [string]$SoftwareFolderName = 'Software',
    [string]$InstallersRoot,                            # default \\$ShareHost\$SoftwareShare
    [string]$ExtronMtrZip,                              # default <InstallersRoot>\Extron\MTR\ExtronControlforMicrosoftTeamsRooms_2x5x1.zip
    [string]$ExtronMsiName  = 'ExtronControlforMicrosoftTeamsRooms.msi',
    [string]$LogiSyncExe,                               # default <InstallersRoot>\Logitech\LogiSyncApp-Setup.exe
    [string]$QsysExe        = '',                       # a Q-SYS Control installer; when not given, picked in the Q-SYS version window from <InstallersRoot>\QSC (-NoPrompt: the newest)
    [string]$VncMsi,                                    # default <InstallersRoot>\TightVNC\tightvnc-2.8.85-gpl-setup-64bit.msi
    [string]$FirefoxMsi,                                # default <InstallersRoot>\Firefox\Firefox Setup 140.16.0esr.msi
    [string]$SevenZipMsi,                               # default <InstallersRoot>\7zip\7z2501-x64.msi
    [string]$SplashtopExe,                              # default: the Splashtop_Streamer_Windows_DEPLOY_INSTALLER_*.exe in <InstallersRoot>\Splashtop (the team code is in its filename - never rename it)
    [string]$MmcFile,                                   # default \\$ShareHost\$ToolShare\assets\MTR-MMC-Local.msc
    [string]$StartPinsFile,                             # default \\$ShareHost\$ToolShare\assets\start2.bin - a start2.bin with nothing pinned, captured from a cleared MTR
    [string]$RepoShare,                                 # share a "<name> on <host>" shortcut points at; when not given it comes from the site template (none = no shortcut)
    [string]$SetupBat,                                  # default \\$ShareHost\$ToolShare\run-mtr_setup.bat
    [string]$LogShare,                                  # default \\$ShareHost\$ToolShare\logs
    [int]$DisplayTimeoutMinutes = 3,                    # display off after (0 = never); also picked in the setup prompt, this is its default
    [string[]]$Install,          # skip the software prompt and install only these, e.g. -Install Extron,TightVNC (matches the start of the name)
    [switch]$NoPrompt,           # skip the software prompt and install the default selection (the client template's Ticked list, see $siteUnticked)
    [string]$NewHostname,        # if the PC still has a Windows default name (DESKTOP-xxxxxxx), rename it to this without asking
    [int]$PromptSeconds = 60,    # the prompts carry on with their defaults after this long if nobody touches them
    [switch]$KeepWifi,           # leave Wi-Fi adapters on; otherwise the setup prompt's "Disable Wi-Fi" tick-box (ticked by default) decides
    [switch]$Debug   # extra [diag] console lines for things like the MSI ProductCode lookup
)

# Bump on every change to this file, format YYYY.MM.DD-NNN.
$ScriptVersion = '2026.12.10-001'

$ErrorActionPreference = 'Continue'
Write-Host "mtr-windows-settings.ps1 v$ScriptVersion (network)`n" -ForegroundColor Cyan

# Site settings: any key in network-settings.psd1 that matches a parameter name
# sets it, unless it was passed on the command line.
$settingsFile = Join-Path $PSScriptRoot 'network-settings.psd1'
if (Test-Path $settingsFile) {
    $siteSettings = Import-PowerShellDataFile -Path $settingsFile
    $knownParams  = @($MyInvocation.MyCommand.Parameters.Keys)
    foreach ($key in $siteSettings.Keys) {
        if ($knownParams -contains $key -and -not $PSBoundParameters.ContainsKey($key)) { Set-Variable -Name $key -Value $siteSettings[$key] }
    }
}
if (-not ($ShareHost -and $ShareUser -and $SharePass)) {
    Write-Host 'ShareHost, ShareUser and SharePass are not set. Copy network-settings.example.psd1 to' -ForegroundColor Red
    Write-Host 'network-settings.psd1 next to this script and fill it in, or pass them as parameters.' -ForegroundColor Red
    exit 2
}
if (-not $ShareMachine)   { $ShareMachine   = $ShareHost }
if (-not $InstallersRoot) { $InstallersRoot = "\\$ShareHost\$SoftwareShare" }
if (-not $ExtronMtrZip)   { $ExtronMtrZip   = "$InstallersRoot\Extron\MTR\ExtronControlforMicrosoftTeamsRooms_2x5x1.zip" }
if (-not $LogiSyncExe)    { $LogiSyncExe    = "$InstallersRoot\Logitech\LogiSyncApp-Setup.exe" }
if (-not $VncMsi)         { $VncMsi         = "$InstallersRoot\TightVNC\tightvnc-2.8.85-gpl-setup-64bit.msi" }
if (-not $FirefoxMsi)     { $FirefoxMsi     = "$InstallersRoot\Firefox\Firefox Setup 140.16.0esr.msi" }
if (-not $SevenZipMsi)    { $SevenZipMsi    = "$InstallersRoot\7zip\7z2501-x64.msi" }
if (-not $MmcFile)        { $MmcFile        = "\\$ShareHost\$ToolShare\assets\MTR-MMC-Local.msc" }
if (-not $StartPinsFile)  { $StartPinsFile  = "\\$ShareHost\$ToolShare\assets\start2.bin" }
if (-not $SetupBat)       { $SetupBat       = "\\$ShareHost\$ToolShare\run-mtr_setup.bat" }
if (-not $LogShare)       { $LogShare       = "\\$ShareHost\$ToolShare\logs" }
# The Splashtop deploy installer carries the team's deployment code in its filename, so
# it is found by pattern rather than by a fixed name.
if (-not $SplashtopExe) {
    $splashFound  = Get-ChildItem -Path "$InstallersRoot\Splashtop" -Filter 'Splashtop_Streamer_Windows_DEPLOY_INSTALLER_*.exe' -ErrorAction SilentlyContinue | Select-Object -First 1
    $SplashtopExe = if ($splashFound) { $splashFound.FullName } else { "$InstallersRoot\Splashtop\Splashtop_Streamer_Windows_DEPLOY_INSTALLER_VERSION_CODE.exe" }
}

$script:Results = @()
$script:Section = ''
$script:RestartReasons = @()   # why a restart is needed, added to as the run goes; the launcher restarts instead of logging off when non-empty

function Add-Result {
    param($Name, $Value, $Status = 'OK', $Detail = '')
    $script:Results += [pscustomobject]@{
        Section = $script:Section
        Setting = $Name
        Value   = "$Value"
        Status  = $Status
        Detail  = $Detail
    }
}

# Section banner - also tags every Add-Result that follows.
function Write-Section {
    param($Number, $Title)
    $script:Section = $Title
    Write-Host "`n[$Number] $Title" -ForegroundColor Cyan
}

function Set-Reg {
    param($Path, $Name, $Value, $Type = 'DWord')
    try {
        if (-not (Test-Path $Path)) { New-Item -Path $Path -Force -ErrorAction Stop | Out-Null }
        New-ItemProperty -Path $Path -Name $Name -Value $Value -PropertyType $Type -Force -ErrorAction Stop | Out-Null
        Write-Host ("  {0,-42} = {1}" -f $Name, $Value)
        Add-Result $Name $Value 'OK' $Path
    }
    catch {
        Write-Host ("  {0,-42} = {1}   FAILED: {2}" -f $Name, $Value, $_.Exception.Message) -ForegroundColor Red
        Add-Result $Name $Value 'FAILED' "$Path - $($_.Exception.Message)"
    }
}

# Apply one powercfg setting on both AC and DC. Values are staged into the
# stored scheme; the caller must run /setactive to apply them.
function Set-PowerValue {
    param($Scheme, $Label, $SubGroup, $Setting, $Value)
    $out  = @()
    $out += & powercfg /setacvalueindex $Scheme $SubGroup $Setting $Value
    $acOk = ($LASTEXITCODE -eq 0)
    $out += & powercfg /setdcvalueindex $Scheme $SubGroup $Setting $Value
    $dcOk = ($LASTEXITCODE -eq 0)

    if ($acOk -and $dcOk) {
        Write-Host ("  {0,-42} = {1}" -f $Label, $Value)
        Add-Result $Label $Value 'OK' "$SubGroup / $Setting (AC+DC)"
    } else {
        $msg = (($out | Where-Object { $_ }) -join ' ').Trim()
        Write-Host ("  {0,-42} = {1}   FAILED: {2}" -f $Label, $Value, $msg) -ForegroundColor Red
        Add-Result $Label $Value 'FAILED' "$SubGroup / $Setting - $msg"
    }
}

$Advanced = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Advanced'

$SoftwareChoices = @('Extron Control', 'Logitech Sync', 'TightVNC', 'Firefox ESR', '7-Zip', 'Q-SYS Control', 'Splashtop Streamer') | Sort-Object   # order shown in the prompt

# Templates live in the config folder, one .psd1 per template, so a default can be
# changed without touching this script:
#   config\clients\<name>.psd1   what differs between clients (see Generic.psd1)
#   config\vendors\<name>.psd1   what differs between MTR makes (see Crestron.psd1)
# A fault in a template stops the run here, before anything is changed. Exit code 2
# is the launcher's "nothing was changed".
function Stop-ForConfig {
    param([string]$Message)
    Write-Host "CONFIG ERROR: $Message" -ForegroundColor Red
    exit 2
}

function Read-ConfigTemplates {
    param([string]$Folder)
    if (-not (Test-Path -LiteralPath $Folder -PathType Container)) { Stop-ForConfig "folder not found: $Folder" }
    $found = [ordered]@{}
    foreach ($file in @(Get-ChildItem -LiteralPath $Folder -Filter *.psd1 -File | Sort-Object Name)) {
        try   { $data = Import-PowerShellDataFile -LiteralPath $file.FullName -ErrorAction Stop }
        catch { Stop-ForConfig "$($file.FullName) could not be read: $($_.Exception.Message)" }
        $unknown = @(@($data.Ticked) + @($data.Unticked) + @($data.Blocked) | Where-Object { $_ -and $SoftwareChoices -notcontains $_ })
        if ($unknown.Count) { Stop-ForConfig "$($file.FullName): Ticked, Unticked or Blocked names software that is not in the list: $($unknown -join ', '). The list: $($SoftwareChoices -join ', ')" }
        if ($data.ContainsKey('DisplayTimeoutMinutes') -and ($data.DisplayTimeoutMinutes -isnot [int] -or $data.DisplayTimeoutMinutes -lt 0)) {
            Stop-ForConfig "$($file.FullName): DisplayTimeoutMinutes must be a whole number, 0 or more"
        }
        $found[$file.BaseName] = $data
    }
    $found
}

# Client templates. Picked in the setup prompt or with -Site. Generic is the
# default and comes first in the list; a template with a Network pattern is used
# automatically when one of this PC's IPv4 addresses matches it. -SourceFile and
# -RepoShare, when given, win over the template.
# Time servers for a client template without an NtpServer list.
$DefaultNtpServers = @('au.pool.ntp.org', 'time.cloudflare.com')
$clientTemplates = Read-ConfigTemplates (Join-Path $ConfigRoot 'clients')
if (-not $clientTemplates.Contains('Generic')) { Stop-ForConfig "no Generic.psd1 in $(Join-Path $ConfigRoot 'clients')" }
$SiteProfiles = [ordered]@{}
foreach ($k in @('Generic') + @($clientTemplates.Keys | Where-Object { $_ -ne 'Generic' })) {
    $t = $clientTemplates[$k]
    # The launcher passes the name on its command line twice, so a space or a symbol in it cannot work with -site.
    if ($k -notmatch '^[A-Za-z0-9_-]+$') { Stop-ForConfig "client template file name '$k.psd1': use only letters, digits, - and _ (no spaces)" }
    if ($t.Wallpaper -and $t.BackgroundColor) { Stop-ForConfig "client template '$k': use Wallpaper or BackgroundColor, not both" }
    if (-not $t.Wallpaper -and -not $t.BackgroundColor) { Stop-ForConfig "client template '$k' has no Wallpaper or BackgroundColor" }
    if ($t.BackgroundColor -and ("$($t.BackgroundColor)" -notmatch '^\d{1,3} \d{1,3} \d{1,3}$' -or @("$($t.BackgroundColor)" -split ' ' | Where-Object { [int]$_ -gt 255 }).Count)) {
        Stop-ForConfig "client template '$k': BackgroundColor must be red, green and blue, each 0-255, with one space between, e.g. '76 74 72'"
    }
    if (-not $t.ContainsKey('Ticked')) { Stop-ForConfig "client template '$k' has no Ticked list (the software ticked by default; @() = none)" }
    if ($t.ContainsKey('Unticked'))    { Stop-ForConfig "client template '$k': Unticked is not used in a client template. List the default software in Ticked" }
    if ($t.Network) { try { [void][regex]::new("$($t.Network)") } catch { Stop-ForConfig "client template '$k': Network is not a valid regex: $($t.Network)" } }
    $ntpFrom = if ($t.ContainsKey('NtpServer')) { 'template' } else { 'default' }
    $ntp = if ($ntpFrom -eq 'template') { @(@($t.NtpServer) | Where-Object { $_ } | ForEach-Object { "$_".Trim() }) } else { @($DefaultNtpServers) }
    if (-not $ntp.Count -or @($ntp | Where-Object { $_ -notmatch '^[A-Za-z0-9.:-]+$' }).Count) {
        Stop-ForConfig "client template '$k': NtpServer must list one or more server names or IP addresses, each in its own quotes (no spaces or commas)"
    }
    $SiteProfiles[$k] = @{
        Wallpaper = "$($t.Wallpaper)".Replace('{ShareHost}', $ShareHost).Replace('{ToolShare}', $ToolShare)
        Color     = "$($t.BackgroundColor)"
        RepoShare = "$($t.RepoShare)"
        Ticked    = @(@($t.Ticked) | Where-Object { $_ })
        NtpServer = $ntp
        NtpFrom   = $ntpFrom
        Network   = $t.Network
        Display   = if ($t.ContainsKey('DisplayTimeoutMinutes')) { [int]$t.DisplayTimeoutMinutes } else { $null }
    }
}
$siteAutoFrom = $null
if (-not $PSBoundParameters.ContainsKey('Site')) {
    $myAddresses = @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | ForEach-Object { $_.IPAddress })
    foreach ($k in $SiteProfiles.Keys) {
        $pattern = $SiteProfiles[$k].Network
        $hit = @(if ($pattern) { $myAddresses | Where-Object { $_ -match $pattern } })
        if ($hit.Count) { $Site = $k; $siteAutoFrom = $hit[0]; break }
    }
}
if (-not $SiteProfiles.Contains($Site)) { Stop-ForConfig "-Site '$Site' has no template. Templates: $(@($SiteProfiles.Keys) -join ', ')" }
$Site = @($SiteProfiles.Keys | Where-Object { $_ -eq $Site })[0]   # same spelling as the template name, whatever case was typed
$siteAutoName = if ($siteAutoFrom) { $Site } else { $null }

# Vendor templates. The client template's Ticked list is the starting selection;
# each vendor template whose Match fits this MTR unticks or blocks its own software and
# can set the display-off default (-DisplayTimeoutMinutes, when given, wins).
# Everything is still in the list and can be ticked; the default selection is also
# what -NoPrompt and an untouched prompt go with, so an unticked item is not installed.
$computer = try { Get-CimInstance Win32_ComputerSystem -ErrorAction Stop } catch { $null }
$maker = "$($computer.Manufacturer)"
if (-not $computer) { Write-Warning 'Could not read the manufacturer and model - no vendor template applied' }
$UntickedByDefault = @()   # the vendor templates' unticked and blocked software
$vendorTemplates = Read-ConfigTemplates (Join-Path $ConfigRoot 'vendors')
$vendorNames   = @()
$vendorDisplay = $null
$vendorBlocked = @()   # software the setup prompt greys out on this make of MTR
foreach ($k in $vendorTemplates.Keys) {
    $t = $vendorTemplates[$k]
    if (-not $t.Match) { Stop-ForConfig "vendor template '$k' has no Match" }
    if ("$maker $($computer.Model)" -notlike "$($t.Match)") { continue }
    $vendorNames += $k
    $UntickedByDefault += @(@($t.Unticked) | Where-Object { $_ })
    $vendorBlocked     += @(@($t.Blocked)  | Where-Object { $_ })
    if ($null -eq $vendorDisplay -and $t.ContainsKey('DisplayTimeoutMinutes')) { $vendorDisplay = [int]$t.DisplayTimeoutMinutes }
}
if ($null -ne $vendorDisplay -and -not $PSBoundParameters.ContainsKey('DisplayTimeoutMinutes')) { $DisplayTimeoutMinutes = $vendorDisplay }
# Display-off default per site template: -DisplayTimeoutMinutes when given, else the
# client template's DisplayTimeoutMinutes, else the vendor template's, else the
# script default. The setup prompt switches to it when the template is changed.
$siteDisplay = @{}
foreach ($k in $SiteProfiles.Keys) {
    $siteDisplay[$k] = if (-not $PSBoundParameters.ContainsKey('DisplayTimeoutMinutes') -and $null -ne $SiteProfiles[$k].Display) { $SiteProfiles[$k].Display } else { $DisplayTimeoutMinutes }
}
$DisplayTimeoutMinutes = $siteDisplay[$Site]
$vendorBlocked = @($vendorBlocked | Select-Object -Unique)
$UntickedByDefault += $vendorBlocked   # blocked software is also never part of the default selection
# Audio device names for section 6 (config\audio.psd1): which playback and recording
# devices are the room's speaker, microphones and content capture.
$audioConfigFile = Join-Path $ConfigRoot 'audio.psd1'
if (-not (Test-Path -LiteralPath $audioConfigFile -PathType Leaf)) { Stop-ForConfig "file not found: $audioConfigFile" }
try   { $audioConfig = Import-PowerShellDataFile -LiteralPath $audioConfigFile -ErrorAction Stop }
catch { Stop-ForConfig "$audioConfigFile could not be read: $($_.Exception.Message)" }
$audioNames = @{}
foreach ($kind in 'Output', 'Input', 'Content', 'OutputFallback', 'InputFallback') { $audioNames[$kind] = @(@($audioConfig[$kind]) | Where-Object { $_ } | ForEach-Object { "$_" }) }
foreach ($kind in 'Output', 'Input', 'Content') { if (-not $audioNames[$kind].Count) { Stop-ForConfig "$audioConfigFile has no $kind names" } }
# Default ticks per site template: the template's Ticked list, less the vendor's unticked and blocked software.
$siteUnticked = @{}
foreach ($k in $SiteProfiles.Keys) {
    $notTicked = @($SoftwareChoices | Where-Object { $SiteProfiles[$k].Ticked -notcontains $_ })
    $siteUnticked[$k] = @(@($notTicked) + @($UntickedByDefault) | Select-Object -Unique)
    # Q-SYS Control and Extron Control exclude each other, as in the setup prompt, so
    # -NoPrompt does not install both when a template ticks both.
    if ($siteUnticked[$k] -notcontains 'Q-SYS Control') { $siteUnticked[$k] = @(@($siteUnticked[$k]) + 'Extron Control' | Select-Object -Unique) }
}

# The wallpaper, MTR console, empty Start layout and installers all live on the
# share. An elevated session has no share credentials of its own, so map the two
# roots for the whole run and drop them just before the report is uploaded.
# The share is reached at $ShareHost, which is whatever address the launcher was
# started from - a name or an IP. The account is always qualified with the file
# server's computer name, so an IP works where the name does not resolve.
$shareLogin = "$ShareMachine\$ShareUser"

$shareRoots = @("\\$ShareHost\$(($ToolShare -split '\\')[0])", "\\$ShareHost\$SoftwareShare")
foreach ($root in $shareRoots) { net use $root /user:"$shareLogin" "$SharePass" 2>&1 | Out-Null }

# Version for comparisons: four fields, padded with zeros, so "25.01" and
# "25.01.00.0" compare equal.
function ConvertTo-PaddedVersion {
    param([string]$Text)
    $parts = @($Text -split '\.' | Select-Object -First 4)
    while ($parts.Count -lt 4) { $parts += '0' }
    [version]($parts -join '.')
}

# Everything that says a restart is pending: what this run recorded plus
# Windows' own markers (servicing, Windows Update, a renamed computer, files
# waiting to be replaced).
function Get-PendingRestartReasons {
    $reasons = @($script:RestartReasons)
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Component Based Servicing\RebootPending') { $reasons += 'Windows servicing update' }
    if (Test-Path 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\WindowsUpdate\Auto Update\RebootRequired') { $reasons += 'Windows Update' }
    $active = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ActiveComputerName' -ErrorAction SilentlyContinue).ComputerName
    $set    = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\ComputerName\ComputerName' -ErrorAction SilentlyContinue).ComputerName
    if ($active -and $set -and $active -ne $set) { $reasons += 'hostname change' }
    if ((Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager' -ErrorAction SilentlyContinue).PendingFileRenameOperations) { $reasons += 'files to replace on restart' }
    @($reasons | Select-Object -Unique)
}

# Sync Portal room provision code: 12 characters from 0-9 and A-Z without I, L,
# O and U (the Sync App's own input mask), shown as XXXX-XXXX-XXXX, e.g.
# B2SG-S3ZS-PZWV. Spaces and hyphens are ignored and letters made capitals.
# Returns '' when the text is not a valid code.
function ConvertTo-SyncCode {
    param([string]$Text)
    $c = ($Text -replace '[\s-]', '').ToUpperInvariant()
    if ($c -cnotmatch '^[0-9A-HJKMNP-TV-Z]{12}$') { return '' }
    '{0}-{1}-{2}' -f $c.Substring(0, 4), $c.Substring(4, 4), $c.Substring(8, 4)
}

# Installed-programs entry whose name matches, or $null.
function Test-AppInstalled {
    param([string]$NameLike)
    $uninstallPaths = @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    )
    Get-ItemProperty -Path $uninstallPaths -ErrorAction SilentlyContinue |
        Where-Object { $_.DisplayName -like $NameLike } |
        Select-Object -First 1
}

# Sync's own UI log (C:\ProgramData\Logitech\LogiSync\UI\main.log). When a room
# is connected, the Sync App writes a provisioningDataAvailableEvent line, then a
# data line that starts {"isProvisioned":true and holds the room and org names -
# and the device's private key, so only the two names are taken from it. Reads
# the log from byte $From on (from 0 if the log is now shorter) and returns the
# room and org of the last such event, or $null.
function Get-SyncProvisionEvent {
    param([string]$Path, [long]$From = 0)
    if (-not (Test-Path -LiteralPath $Path)) { return $null }
    $fs = [IO.File]::Open($Path, 'Open', 'Read', 'ReadWrite, Delete')
    $reader = New-Object IO.StreamReader($fs, [Text.Encoding]::UTF8)
    try {
        if ($fs.Length -lt $From) { $From = 0 }
        [void]$fs.Seek($From, 'Begin')
        $text = $reader.ReadToEnd()
    } finally { $reader.Dispose() }
    $found = [regex]::Matches($text, 'provisioningDataAvailableEvent[^\n]*\n(\{"isProvisioned":true[^\n]*)')
    if (-not $found.Count) { return $null }
    $data = $found[$found.Count - 1].Groups[1].Value
    $room = if ($data -match '\\"room\\":\{[^}]*?\\"name\\":\\"([^\\"]+)\\"') { $Matches[1] } else { '' }
    $org  = if ($data -match '\\"org\\":\{[^}]*?\\"name\\":\\"([^\\"]+)\\"') { $Matches[1] } else { '' }
    [pscustomobject]@{ Room = $room; Org = $org }
}

# Logitech Sync on this PC, read without opening a window. Installed is the
# installed-programs version ('' = not installed). Connected is true while Sync's
# handler holds a DeprovisionUrl: Sync writes it when a room is connected and
# removes it when the room is deleted in Sync Portal. Room and Org come from the
# last connection in Sync's log ('' when the log has none).
function Get-SyncState {
    $app = Test-AppInstalled '*Logitech Sync*'
    $connected = $false
    foreach ($key in 'HKLM:\SOFTWARE\Logitech\LogiSyncHandler', 'HKLM:\SOFTWARE\WOW6432Node\Logitech\LogiSyncHandler') {
        $url = (Get-ItemProperty -LiteralPath $key -Name DeprovisionUrl -ErrorAction SilentlyContinue).DeprovisionUrl
        if ($null -ne $url -and "$url" -ne '') { $connected = $true }
    }
    $last = $null
    if ($connected) { try { $last = Get-SyncProvisionEvent -Path (Join-Path $env:ProgramData 'Logitech\LogiSync\UI\main.log') } catch { } }
    [pscustomobject]@{
        Installed = if (-not $app) { '' } elseif ($app.DisplayVersion) { "$($app.DisplayVersion)" } else { '(version unknown)' }
        Connected = $connected
        Room      = if ($last) { $last.Room } else { '' }
        Org       = if ($last) { $last.Org } else { '' }
    }
}

# Setup prompt: tick-boxes for which software to install, plus how long before
# the display turns off. Shown once, up front, so a tech can choose and walk
# away: if nobody touches it, it carries on with the ticked items and the
# installs nothing but still applies the display setting. "Cancel" or closing the window
# stops the script before anything is changed (exit code 2).
# installs nothing but still applies the display setting. Returns an object
# with Software (the ticked names) and DisplayTimeoutMinutes (0 = never).
function Show-SetupPrompt {
    param([string[]]$Choices, [string[]]$Unticked = @(), [int]$DisplayMinutes, [int]$Seconds, [bool]$DisableWifi = $true, [string[]]$Sites = @(), [string]$Site, [hashtable]$SiteUnticked = @{}, [hashtable]$SiteDisplay = @{}, [string[]]$Blocked = @())
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text            = 'MTR Setup Tool - Network Edition'
    $form.StartPosition   = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox     = $false
    $form.MinimizeBox     = $false
    $form.TopMost         = $true
    $form.ClientSize      = New-Object System.Drawing.Size(340, 437)

    # Header inside the window, both lines centred: the same text as the title
    # bar, then the script version.
    $banner          = New-Object System.Windows.Forms.Label
    $banner.Text     = $form.Text
    $banner.Font     = New-Object System.Drawing.Font($form.Font, [System.Drawing.FontStyle]::Bold)
    $banner.Location = New-Object System.Drawing.Point(16, 12)
    $banner.Size      = New-Object System.Drawing.Size(308, 18)
    $banner.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $versionLabel           = New-Object System.Windows.Forms.Label
    $versionLabel.Text      = "Version $ScriptVersion"
    $versionLabel.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLabel.Location  = New-Object System.Drawing.Point(16, 32)
    $versionLabel.Size      = New-Object System.Drawing.Size(308, 16)
    $versionLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $siteLabel          = New-Object System.Windows.Forms.Label
    $siteLabel.Text     = 'Site template:'
    $siteLabel.Location = New-Object System.Drawing.Point(16, 70)
    $siteLabel.AutoSize = $true

    $siteBox               = New-Object System.Windows.Forms.ComboBox
    $siteBox.DropDownStyle = 'DropDownList'
    $siteBox.Location      = New-Object System.Drawing.Point(158, 66)
    $siteBox.Size          = New-Object System.Drawing.Size(166, 24)
    foreach ($s in $Sites) { [void]$siteBox.Items.Add($s) }
    $siteBox.SelectedItem  = $Site

    $heading          = New-Object System.Windows.Forms.Label
    $heading.Text     = 'Please select the software you want to install:'
    $heading.Location = New-Object System.Drawing.Point(16, 98)
    $heading.AutoSize = $true

    # One tick-box per item rather than a CheckedListBox, so a single item can be
    # greyed out: an MTR takes only one room-control app, so ticking Q-SYS Control
    # unticks Extron Control and disables it until Q-SYS Control is unticked again.
    $list             = New-Object System.Windows.Forms.Panel
    $list.Location    = New-Object System.Drawing.Point(16, 124)
    $list.Size        = New-Object System.Drawing.Size(308, 135)
    $list.BorderStyle = 'Fixed3D'
    $list.BackColor   = [System.Drawing.SystemColors]::Window
    $boxes = @()
    foreach ($c in $Choices) {
        $box          = New-Object System.Windows.Forms.CheckBox
        $box.Text     = $c
        $box.Checked  = ($Unticked -notcontains $c)
        # Software a vendor template blocks for this make of MTR: unticked and greyed out.
        if ($Blocked -contains $c) { $box.Checked = $false; $box.Enabled = $false }
        $box.Location = New-Object System.Drawing.Point(6, (4 + 18 * $boxes.Count))
        $box.Size     = New-Object System.Drawing.Size(290, 18)
        $list.Controls.Add($box)
        $boxes += $box
    }
    $extronBox = $boxes | Where-Object { $_.Text -eq 'Extron Control' }
    $qsysBox   = $boxes | Where-Object { $_.Text -eq 'Q-SYS Control' }
    if ($extronBox -and $qsysBox -and $Blocked -notcontains 'Extron Control') {
        if ($qsysBox.Checked) { $extronBox.Checked = $false; $extronBox.Enabled = $false }
        $qsysBox.Add_CheckedChanged({
            if ($qsysBox.Checked) { $extronBox.Checked = $false }
            $extronBox.Enabled = -not $qsysBox.Checked
        })
    }

    $offLabel          = New-Object System.Windows.Forms.Label
    $offLabel.Text     = 'Turn display off after:'
    $offLabel.Location = New-Object System.Drawing.Point(16, 273)
    $offLabel.AutoSize = $true

    # 0 = never. A value passed with -DisplayTimeoutMinutes that isn't in the
    # usual list is added, so it is never silently changed.
    $offValues = @(0, 1, 3, 5, 10, 15, 20, 30, 45, 60)
    $offValues = @(($offValues + $DisplayMinutes + @($SiteDisplay.Values)) | Sort-Object -Unique)
    $off               = New-Object System.Windows.Forms.ComboBox
    $off.DropDownStyle = 'DropDownList'
    $off.Location      = New-Object System.Drawing.Point(158, 269)
    $off.Size          = New-Object System.Drawing.Size(166, 24)
    foreach ($v in $offValues) {
        $text = if ($v -eq 0) { 'Never' } elseif ($v -eq 1) { '1 minute' } else { "$v minutes" }
        [void]$off.Items.Add($text)
    }
    $off.SelectedIndex = [array]::IndexOf($offValues, $DisplayMinutes)

    $wifiOff          = New-Object System.Windows.Forms.CheckBox
    $wifiOff.Text     = 'Disable Wi-Fi'
    $wifiOff.Checked  = $DisableWifi
    $wifiOff.Location = New-Object System.Drawing.Point(16, 305)
    $wifiOff.Size     = New-Object System.Drawing.Size(308, 22)

    $force          = New-Object System.Windows.Forms.CheckBox
    $force.Text     = "Overwrite Hostname ($env:COMPUTERNAME)"
    $force.Location = New-Object System.Drawing.Point(16, 329)
    $force.Size     = New-Object System.Drawing.Size(308, 22)

    $countdown          = New-Object System.Windows.Forms.Label
    $countdown.Location = New-Object System.Drawing.Point(16, 359)
    $countdown.Size     = New-Object System.Drawing.Size(308, 20)

    $ok              = New-Object System.Windows.Forms.Button
    $ok.Text         = 'Config + Software'
    $ok.Location     = New-Object System.Drawing.Point(16, 393)
    $ok.Size         = New-Object System.Drawing.Size(136, 28)
    $ok.DialogResult = [System.Windows.Forms.DialogResult]::OK

    $configOnly              = New-Object System.Windows.Forms.Button
    $configOnly.Text         = 'Config Only'
    $configOnly.Location     = New-Object System.Drawing.Point(160, 393)
    $configOnly.Size         = New-Object System.Drawing.Size(96, 28)
    $configOnly.DialogResult = [System.Windows.Forms.DialogResult]::Ignore

    $cancel              = New-Object System.Windows.Forms.Button
    $cancel.Text         = 'Cancel'
    $cancel.Location     = New-Object System.Drawing.Point(264, 393)
    $cancel.Size         = New-Object System.Drawing.Size(60, 28)
    $cancel.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $form.AcceptButton = $ok
    $form.CancelButton = $cancel
    $form.Controls.AddRange(@($banner, $versionLabel, $siteLabel, $siteBox, $heading, $list, $offLabel, $off, $wifiOff, $force, $countdown, $ok, $configOnly, $cancel))


    $script:promptLeft = $Seconds
    $countdown.Text    = "Carrying on with these settings in $($script:promptLeft)s..."
    $timer          = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        $script:promptLeft--
        if ($script:promptLeft -le 0) {
            $timer.Stop()
            $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $form.Close()
        } else {
            $countdown.Text = "Carrying on with these settings in $($script:promptLeft)s..."
        }
    })
    # Any change means someone is at the keyboard - stop the auto-continue.
    foreach ($box in $boxes) { $box.Add_CheckedChanged({ $timer.Stop(); $countdown.Text = '' }) }
    $off.Add_SelectedIndexChanged({ $timer.Stop(); $countdown.Text = '' })
    # Changing the template resets the ticks to that template's defaults. Q-SYS
    # Control goes first so Extron Control is enabled or greyed out before its turn.
    $siteBox.Add_SelectedIndexChanged({
        $timer.Stop(); $countdown.Text = ''
        $picked = "$($siteBox.SelectedItem)"
        if ($SiteUnticked.ContainsKey($picked)) {
            $siteDefaults = @($SiteUnticked[$picked])
            if ($qsysBox) { $qsysBox.Checked = ($siteDefaults -notcontains $qsysBox.Text) }
            foreach ($box in $boxes) { if ($box.Enabled) { $box.Checked = ($siteDefaults -notcontains $box.Text) } }
        }
        if ($SiteDisplay.ContainsKey($picked)) { $off.SelectedIndex = [array]::IndexOf($offValues, [int]$SiteDisplay[$picked]) }
    })
    $wifiOff.Add_CheckedChanged({ $timer.Stop(); $countdown.Text = '' })
    $force.Add_CheckedChanged({ $timer.Stop(); $countdown.Text = '' })
    $timer.Start()

    $result  = $form.ShowDialog()
    $timer.Dispose()
    $checked = @($boxes | Where-Object { $_.Checked } | ForEach-Object { $_.Text })
    $minutes = $offValues[$off.SelectedIndex]
    $forceRename = $force.Checked
    $wifiChoice  = $wifiOff.Checked
    $siteChoice  = "$($siteBox.SelectedItem)"
    $form.Dispose()
    $picked = @()
    if ($result -eq [System.Windows.Forms.DialogResult]::OK) { $picked = $checked }
    $cancelled = ($result -ne [System.Windows.Forms.DialogResult]::OK -and $result -ne [System.Windows.Forms.DialogResult]::Ignore)
    [pscustomobject]@{ Software = $picked; DisplayTimeoutMinutes = $minutes; Cancelled = $cancelled; ForceRename = $forceRename; DisableWifi = $wifiChoice; Site = $siteChoice }
}

# Windows names a fresh PC DESKTOP-xxxxxxx. If that is still the name, ask for
# a proper one and rename. A rename only takes effect after the next restart.
$DefaultNamePattern = '^DESKTOP-[A-Z0-9]{6,7}$'

# NetBIOS-safe: 1-15 letters/digits/hyphens, no leading or trailing hyphen, not
# all digits, and not another Windows default name.
function Test-HostnameValid {
    param([string]$Name)
    ($Name -match '^(?!-)(?!\d+$)[A-Za-z0-9-]{1,15}(?<!-)$') -and ($Name -notmatch $DefaultNamePattern)
}

# Asks for a new hostname. Returns the name, or $null to leave it alone (Keep
# current name, closing the window, or nobody typing anything for $Seconds).
function Read-NewHostname {
    param([string]$Current, [int]$Seconds, [switch]$Forced)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text            = 'MTR Hostname Set'
    $form.StartPosition   = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox     = $false
    $form.MinimizeBox     = $false
    $form.TopMost         = $true
    $form.ClientSize      = New-Object System.Drawing.Size(360, 214)

    $info          = New-Object System.Windows.Forms.Label
    $info.Text     = if ($Forced) { "This PC is named $Current. Enter a new hostname:" } else { "This PC still has the default Windows name ($Current). Enter a new hostname:" }
    $info.Location = New-Object System.Drawing.Point(16, 14)
    $info.Size     = New-Object System.Drawing.Size(328, 36)

    $box           = New-Object System.Windows.Forms.TextBox
    $box.Location  = New-Object System.Drawing.Point(16, 58)
    $box.Size      = New-Object System.Drawing.Size(328, 24)
    $box.MaxLength = 15

    $err           = New-Object System.Windows.Forms.Label
    $err.Text      = 'Letters, numbers and hyphens, up to 15 characters.'
    $err.Location  = New-Object System.Drawing.Point(16, 90)
    $err.Size      = New-Object System.Drawing.Size(328, 36)

    $countdown          = New-Object System.Windows.Forms.Label
    $countdown.Location = New-Object System.Drawing.Point(16, 132)
    $countdown.Size     = New-Object System.Drawing.Size(328, 20)

    $rename          = New-Object System.Windows.Forms.Button
    $rename.Text     = 'Rename'
    $rename.Location = New-Object System.Drawing.Point(96, 170)
    $rename.Size     = New-Object System.Drawing.Size(110, 28)

    $keep              = New-Object System.Windows.Forms.Button
    $keep.Text         = 'Keep current name'
    $keep.Location     = New-Object System.Drawing.Point(214, 170)
    $keep.Size         = New-Object System.Drawing.Size(130, 28)
    $keep.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $form.AcceptButton = $rename
    $form.CancelButton = $keep
    $form.Controls.AddRange(@($info, $box, $err, $countdown, $rename, $keep))

    $script:chosenHostname = $null
    $rename.Add_Click({
        $name = $box.Text.Trim()
        if (Test-HostnameValid $name) {
            $script:chosenHostname = $name
            $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $form.Close()
        } else {
            $err.Text = 'Not valid: letters, numbers and hyphens only, up to 15 characters, not all digits, and not another DESKTOP-xxxxxxx name.'
        }
    })

    $script:hostnameLeft = $Seconds
    $countdown.Text      = "Keeping the current name in $($script:hostnameLeft)s..."
    $timer          = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        $script:hostnameLeft--
        if ($script:hostnameLeft -le 0) {
            $timer.Stop()
            $form.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
            $form.Close()
        } else {
            $countdown.Text = "Keeping the current name in $($script:hostnameLeft)s..."
        }
    })
    # Typing means someone is at the keyboard - stop the countdown.
    $box.Add_TextChanged({ $timer.Stop(); $countdown.Text = '' })
    $timer.Start()

    [void]$form.ShowDialog()
    $timer.Dispose()
    $form.Dispose()
    return $script:chosenHostname
}

# Asks for the Sync Portal room provision code, when Logitech Sync is ticked and
# this PC is not connected to a room yet. Returns the code as XXXX-XXXX-XXXX, or
# $null to connect later by hand (Connect later, closing the window, or nobody
# typing anything for $Seconds). $Installed is the Sync version already on the PC.
function Read-SyncCode {
    param([string]$Installed, [int]$Seconds)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text            = 'Logitech Sync Provision Code'
    $form.StartPosition   = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox     = $false
    $form.MinimizeBox     = $false
    $form.TopMost         = $true
    $form.ClientSize      = New-Object System.Drawing.Size(360, 226)

    $info          = New-Object System.Windows.Forms.Label
    $info.Text     = if ($Installed) { "Logitech Sync $Installed is installed, but this PC is not connected to a room. Enter the room provision code from Sync Portal (Meeting Rooms > the room > Provision):" } else { 'Logitech Sync will be installed. Enter the room provision code from Sync Portal (Meeting Rooms > the room > Provision):' }
    $info.Location = New-Object System.Drawing.Point(16, 14)
    $info.Size     = New-Object System.Drawing.Size(328, 48)

    $box                 = New-Object System.Windows.Forms.TextBox
    $box.Location        = New-Object System.Drawing.Point(16, 68)
    $box.Size            = New-Object System.Drawing.Size(328, 24)
    $box.MaxLength       = 20
    $box.CharacterCasing = 'Upper'

    $err          = New-Object System.Windows.Forms.Label
    $err.Text     = "Example: B2SG-S3ZS-PZWV`r`nSync opens with the code after the install."
    $err.Location = New-Object System.Drawing.Point(16, 100)
    $err.Size     = New-Object System.Drawing.Size(328, 36)

    $countdown          = New-Object System.Windows.Forms.Label
    $countdown.Location = New-Object System.Drawing.Point(16, 144)
    $countdown.Size     = New-Object System.Drawing.Size(328, 20)

    $use          = New-Object System.Windows.Forms.Button
    $use.Text     = 'Use code'
    $use.Location = New-Object System.Drawing.Point(96, 182)
    $use.Size     = New-Object System.Drawing.Size(110, 28)

    $later              = New-Object System.Windows.Forms.Button
    $later.Text         = 'Connect later'
    $later.Location     = New-Object System.Drawing.Point(214, 182)
    $later.Size         = New-Object System.Drawing.Size(130, 28)
    $later.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $form.AcceptButton = $use
    $form.CancelButton = $later
    $form.Controls.AddRange(@($info, $box, $err, $countdown, $use, $later))

    $script:chosenSyncCode = $null
    $use.Add_Click({
        $code = ConvertTo-SyncCode $box.Text
        if ($code) {
            $script:chosenSyncCode = $code
            $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $form.Close()
        } else {
            $err.ForeColor = [System.Drawing.Color]::Firebrick
            $err.Text = "Not valid: 12 letters and digits, no I, L, O or U.`r`nExample: B2SG-S3ZS-PZWV"
        }
    })

    $script:syncCodeLeft = $Seconds
    $countdown.Text      = "Connecting later in $($script:syncCodeLeft)s..."
    $timer          = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        $script:syncCodeLeft--
        if ($script:syncCodeLeft -le 0) {
            $timer.Stop()
            $form.DialogResult = [System.Windows.Forms.DialogResult]::Cancel
            $form.Close()
        } else {
            $countdown.Text = "Connecting later in $($script:syncCodeLeft)s..."
        }
    })
    # Typing means someone is at the keyboard - stop the countdown.
    $box.Add_TextChanged({ $timer.Stop(); $countdown.Text = '' })
    $timer.Start()

    [void]$form.ShowDialog()
    $timer.Dispose()
    $form.Dispose()
    return $script:chosenSyncCode
}

# Q-SYS Control installers on the share: every "Q-SYS Control For MTR Installer
# <version>.exe" one folder down in $Root\QSC (one folder per Designer release,
# e.g. Q-SYS_Designer_Installer_10.5.2). Adding a release = adding its folder.
# Newest first; the version comes from the file name.
function Get-QsysInstallers {
    param([string]$Root)
    $found = foreach ($exe in @(Get-ChildItem -Path (Join-Path $Root 'QSC\*\Q-SYS Control For MTR Installer *.exe') -File -ErrorAction SilentlyContinue)) {
        if ($exe.Name -match 'Installer (\d+(\.\d+){1,3})\.exe$') { [pscustomobject]@{ Version = $Matches[1]; Path = $exe.FullName } }
    }
    @($found | Group-Object Version | ForEach-Object { $_.Group[0] } | Sort-Object { [version]$_.Version } -Descending)
}

# Asks which Q-SYS Control version to install, when Q-SYS Control is ticked.
# $Installers from Get-QsysInstallers (newest first, picked by default);
# $Installed is the version already on the PC ('' = none). Returns the picked
# installer's path, or $null for "Don't install". Nobody touching it for
# $Seconds = the picked version is installed, and $script:qsysTimedOut is set.
function Read-QsysVersion {
    param([object[]]$Installers, [string]$Installed, [int]$Seconds)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()

    $form = New-Object System.Windows.Forms.Form
    $form.Text            = 'Q-SYS Control Version'
    $form.StartPosition   = 'CenterScreen'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox     = $false
    $form.MinimizeBox     = $false
    $form.TopMost         = $true
    $form.ClientSize      = New-Object System.Drawing.Size(360, 226)

    $info          = New-Object System.Windows.Forms.Label
    $info.Text     = if ($Installed) { "Q-SYS Control $Installed is installed. Pick the version to install (use the Designer version of the room's Core):" } else { "Q-SYS Control will be installed. Pick the version (use the Designer version of the room's Core):" }
    $info.Location = New-Object System.Drawing.Point(16, 14)
    $info.Size     = New-Object System.Drawing.Size(328, 48)

    $list               = New-Object System.Windows.Forms.ComboBox
    $list.DropDownStyle = 'DropDownList'
    $list.Location      = New-Object System.Drawing.Point(16, 68)
    $list.Size          = New-Object System.Drawing.Size(328, 24)
    foreach ($i in $Installers) { [void]$list.Items.Add($i.Version) }
    $list.SelectedIndex = 0

    $note          = New-Object System.Windows.Forms.Label
    $note.Text     = "Installers found: $($Installers.Count). If a newer version is installed, it is uninstalled first."
    $note.Location = New-Object System.Drawing.Point(16, 100)
    $note.Size     = New-Object System.Drawing.Size(328, 36)

    $countdown          = New-Object System.Windows.Forms.Label
    $countdown.Location = New-Object System.Drawing.Point(16, 144)
    $countdown.Size     = New-Object System.Drawing.Size(328, 20)

    $install              = New-Object System.Windows.Forms.Button
    $install.Text         = 'Install'
    $install.Location     = New-Object System.Drawing.Point(96, 182)
    $install.Size         = New-Object System.Drawing.Size(110, 28)
    $install.DialogResult = [System.Windows.Forms.DialogResult]::OK

    $skip              = New-Object System.Windows.Forms.Button
    $skip.Text         = "Don't install"
    $skip.Location     = New-Object System.Drawing.Point(214, 182)
    $skip.Size         = New-Object System.Drawing.Size(130, 28)
    $skip.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $form.AcceptButton = $install
    $form.CancelButton = $skip
    $form.Controls.AddRange(@($info, $list, $note, $countdown, $install, $skip))

    $script:qsysLeft     = $Seconds
    $script:qsysTimedOut = $false
    $countdown.Text  = "Installing $($list.SelectedItem) in $($script:qsysLeft)s..."
    $timer          = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        $script:qsysLeft--
        if ($script:qsysLeft -le 0) {
            $timer.Stop()
            $script:qsysTimedOut = $true
            $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
            $form.Close()
        } else {
            $countdown.Text = "Installing $($list.SelectedItem) in $($script:qsysLeft)s..."
        }
    })
    # A change means someone is at the keyboard - stop the countdown.
    $list.Add_SelectedIndexChanged({ $timer.Stop(); $countdown.Text = '' })
    $timer.Start()

    $result = $form.ShowDialog()
    $picked = $list.SelectedIndex
    $timer.Dispose()
    $form.Dispose()
    if ($result -ne [System.Windows.Forms.DialogResult]::OK) { return $null }
    return $Installers[$picked].Path
}

$selected = @($SoftwareChoices | Where-Object { $siteUnticked[$Site] -notcontains $_ })
$ForceHostnameRename = $false
$DisableWifi = -not $KeepWifi
$SyncProvisionCode = ''   # XXXX-XXXX-XXXX from the code window; empty = no code (already connected, or connect the room in Sync by hand)
if ($Install) {
    $Install  = @($Install | ForEach-Object { $_ -split ',' } | ForEach-Object { $_.Trim() } | Where-Object { $_ })
    $selected = @($SoftwareChoices | Where-Object { $c = $_; @($Install | Where-Object { $c -like "$_*" }).Count })
}
elseif (-not $NoPrompt) {
    try {
        $choice = Show-SetupPrompt -Choices $SoftwareChoices -Unticked $siteUnticked[$Site] -DisplayMinutes $DisplayTimeoutMinutes -Seconds $PromptSeconds -DisableWifi $DisableWifi -Sites @($SiteProfiles.Keys) -Site $Site -SiteUnticked $siteUnticked -SiteDisplay $siteDisplay -Blocked $vendorBlocked
        if ($choice.Cancelled) {
            foreach ($root in $shareRoots) { net use $root /delete /y 2>&1 | Out-Null }
            Write-Host "`nCancelled - nothing was changed." -ForegroundColor Yellow
            exit 2
        }
        $selected = @($choice.Software)
        $DisplayTimeoutMinutes = $choice.DisplayTimeoutMinutes
        $ForceHostnameRename = [bool]$choice.ForceRename
        $DisableWifi = [bool]$choice.DisableWifi
        if ("$($choice.Site)" -ne $Site) { $siteAutoName = $null }
        $Site = "$($choice.Site)"
    }
    catch { Write-Warning "Could not show the setup prompt ($($_.Exception.Message)) - going with the default software selection" }
}
# -SourceFile wins over the template. A template with BackgroundColor has no picture.
$BackgroundColor = ''
if (-not $SourceFile) { $SourceFile = $SiteProfiles[$Site].Wallpaper; $BackgroundColor = $SiteProfiles[$Site].Color }
$siteNote = if ($siteAutoName -eq $Site) { ", auto-detected from $siteAutoFrom" } else { '' }
Write-Host "Site template: $Site$siteNote   (share at \\$ShareHost)"
if ($vendorNames.Count) { Write-Host "Vendor template: $($vendorNames -join ', ')" }
$doExtron = $selected -contains 'Extron Control'
$doLogi   = $selected -contains 'Logitech Sync'
$doVnc    = $selected -contains 'TightVNC'
$doFirefox = $selected -contains 'Firefox ESR'
$do7zip    = $selected -contains '7-Zip'
$doQsys    = $selected -contains 'Q-SYS Control'
$doSplash  = $selected -contains 'Splashtop Streamer'

Write-Section 0 "Hostname"
$currentHost    = $env:COMPUTERNAME
$ReportHost     = $currentHost
$hostChangeNote = $null
if ($currentHost -notmatch $DefaultNamePattern -and -not $ForceHostnameRename) {
    Write-Host ("  {0,-42} = {1}" -f 'Hostname', $currentHost)
    Add-Result 'Hostname' $currentHost 'OK' 'not a Windows default name - left as is'
}
else {
    $newName = $NewHostname
    if (-not $newName -and -not $NoPrompt) {
        try { $newName = Read-NewHostname -Current $currentHost -Seconds $PromptSeconds -Forced:($currentHost -notmatch $DefaultNamePattern) }
        catch { Write-Warning "Could not show the hostname prompt ($($_.Exception.Message))" }
    }
    if (-not $newName -or $newName -eq $currentHost) {
        Write-Host ("  {0,-42} = {1} (left as is)" -f 'Hostname', $currentHost) -ForegroundColor Yellow
        Add-Result 'Hostname' $currentHost 'SKIP' 'no new name entered'
    }
    elseif (-not (Test-HostnameValid $newName)) {
        Write-Host ("  {0,-42} = FAILED: '{1}' is not a valid hostname" -f 'Hostname', $newName) -ForegroundColor Red
        Add-Result 'Hostname' $newName 'FAILED' 'not valid: letters, numbers, hyphens; 1-15 characters; not all digits'
    }
    else {
        try {
            Rename-Computer -NewName $newName -Force -WarningAction SilentlyContinue -ErrorAction Stop
            $ReportHost     = $newName
            $hostChangeNote = "$currentHost -> $newName"
            $script:RestartReasons += 'hostname change'
            Write-Host ("  {0,-42} = {1} (takes effect after a restart)" -f 'Hostname', $hostChangeNote) -ForegroundColor Green
            Add-Result 'Hostname' $hostChangeNote 'OK' 'takes effect after a restart'
        }
        catch {
            Write-Host ("  {0,-42} = FAILED: {1}" -f 'Hostname', $_.Exception.Message) -ForegroundColor Red
            Add-Result 'Hostname' $newName 'FAILED' $_.Exception.Message
        }
    }
}



# Logitech Sync: checked without a window once the software is picked. A PC that
# is already connected to a Sync Portal room needs no code. Otherwise the code
# window asks for the room provision code (not with -NoPrompt); no code = the
# room is connected later by hand. It runs after the hostname prompt, so the
# hostname is always asked first.
$syncBefore = $null
if ($doLogi) {
    $syncBefore = Get-SyncState
    if ($syncBefore.Connected) {
        $where = if ($syncBefore.Room) { "$($syncBefore.Room) in $($syncBefore.Org)" } else { 'room name not in the log' }
        Write-Host "Logitech Sync: already connected ($where) - no code needed"
    }
    elseif (-not $NoPrompt) {
        try { $code = Read-SyncCode -Installed $syncBefore.Installed -Seconds $PromptSeconds; if ($code) { $SyncProvisionCode = $code } }
        catch { Write-Warning "Could not show the Sync code window ($($_.Exception.Message)) - connect the room in Sync by hand" }
    }
}

# Q-SYS Control: which version. Without -QsysExe the version window lists every
# installer found under $InstallersRoot\QSC (newest picked); -NoPrompt takes the
# newest. "Don't install" skips the install. A version the tech picks with
# Install (or gives with -QsysExe) is installed even when a newer one is on the
# PC (downgrade); the countdown and -NoPrompt keep a newer one.
$qsysSkipped   = $false
$qsysDowngrade = [bool]$QsysExe
if ($doQsys -and -not $QsysExe) {
    $qsysFound = @(Get-QsysInstallers $InstallersRoot)
    if ($qsysFound.Count -eq 0) { }   # reported FAILED in the install step
    elseif ($NoPrompt) { $QsysExe = $qsysFound[0].Path }
    else {
        $qsApp  = Join-Path $env:ProgramFiles 'QSC\Q-SYS Control for Microsoft Teams Rooms\spe_uci.exe'
        $qsHave = if (Test-Path $qsApp) { "$((Get-Item $qsApp).VersionInfo.FileVersion)".Trim() } else { '' }
        try {
            $QsysExe = Read-QsysVersion -Installers $qsysFound -Installed $qsHave -Seconds $PromptSeconds
            if (-not $QsysExe) { $qsysSkipped = $true }
            $qsysDowngrade = -not $script:qsysTimedOut
        }
        catch {
            Write-Warning "Could not show the Q-SYS version window ($($_.Exception.Message)) - installing the newest, $($qsysFound[0].Version)"
            $QsysExe = $qsysFound[0].Path
        }
    }
}


# ---------------------------------------------------------------------------
# 1. SHORTCUTS AND FOLDER STRUCTURE
# ---------------------------------------------------------------------------
Write-Section 1 "Shortcuts and Folder Structure"

# Resolve the real Downloads path (survives folder redirection)
$dlKey  = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\User Shell Folders'
$dlGuid = '{374DE290-123F-4565-9164-39C4925E467B}'
$downloads = (Get-ItemProperty -Path $dlKey -Name $dlGuid -ErrorAction SilentlyContinue).$dlGuid
if ($downloads) { $downloads = [Environment]::ExpandEnvironmentVariables($downloads) }
else            { $downloads = Join-Path $env:USERPROFILE 'Downloads' }
Write-Host "  Downloads  = $downloads"

$workDir = Join-Path $downloads $TempFolderName
New-Item -Path $workDir -ItemType Directory -Force | Out-Null
Write-Host "  created    = $workDir"
Add-Result 'Temp folder' $TempFolderName 'OK' $workDir

# An empty _temp folder next to it, for the tech's own files. The script puts
# nothing in it, and a folder that is already there is left as it is.
$techTemp = Join-Path $downloads '_temp'
if (Test-Path -LiteralPath $techTemp -PathType Container) {
    Write-Host "  exists     = $techTemp"
    Add-Result 'Tech folder' '_temp' 'OK' "already there: $techTemp"
}
else {
    try {
        New-Item -Path $techTemp -ItemType Directory -ErrorAction Stop | Out-Null
        Write-Host "  created    = $techTemp"
        Add-Result 'Tech folder' '_temp' 'OK' $techTemp
    }
    catch {
        Write-Host "  FAILED     = $techTemp" -ForegroundColor Red
        Add-Result 'Tech folder' '_temp' 'FAILED' $_.Exception.Message
    }
}

# Desktop shortcut to the work folder, so the reports and installer logs are one click away.
$folderLnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) "$TempFolderName.lnk"
$folderLnk = (New-Object -ComObject WScript.Shell).CreateShortcut($folderLnkPath)
$folderLnk.TargetPath  = $workDir
$folderLnk.Description = "MTR setup work folder - $workDir"
$folderLnk.Save()
Write-Host "  shortcut   = $folderLnkPath  ->  $workDir"
Add-Result 'Shortcut' ([IO.Path]::GetFileName($folderLnkPath)) 'OK' "$folderLnkPath -> $workDir"

# MTR management console - kept in _mtrsetup, with a Desktop shortcut to that copy.
$mmcName = [IO.Path]::GetFileName($MmcFile)
if (Test-Path $MmcFile) {
    Copy-Item -Path $MmcFile -Destination $workDir -Force
    $mmcLocal = Join-Path $workDir $mmcName
    Write-Host "  copied $mmcName -> $workDir" -ForegroundColor Green
    Add-Result 'MMC console' $mmcName 'OK' "$MmcFile -> $workDir"

    $mmcLnkPath = Join-Path ([Environment]::GetFolderPath('Desktop')) ([IO.Path]::GetFileNameWithoutExtension($mmcName) + '.lnk')
    $wsh = New-Object -ComObject WScript.Shell
    $mmcLnk = $wsh.CreateShortcut($mmcLnkPath)
    $mmcLnk.TargetPath       = $mmcLocal
    $mmcLnk.WorkingDirectory = $workDir
    $mmcLnk.Description      = 'MTR management console'
    $mmcLnk.Save()
    Write-Host "  shortcut   = $mmcLnkPath  ->  $mmcLocal"
    Add-Result 'Shortcut' ([IO.Path]::GetFileName($mmcLnkPath)) 'OK' "$mmcLnkPath -> $mmcLocal"
} else {
    Write-Warning "Not found on the share: $MmcFile"
    Add-Result 'MMC console' $mmcName 'FAILED' "not found: $MmcFile"
}



# Stash the share credential so the shortcut opens without a prompt
cmdkey /delete:$ShareHost 2>&1 | Out-Null
cmdkey /add:$ShareHost /user:"$shareLogin" /pass:"$SharePass" | Out-Null
Write-Host "  credential = $shareLogin  (stored for $env:USERNAME)"
Add-Result 'Stored credential' "$shareLogin" 'OK' "for $env:USERNAME"

$lnkTarget = "\\$ShareHost\$SoftwareShare"
$lnkPath   = Join-Path $workDir "$SoftwareShare on $ShareHost.lnk"
$wsh = New-Object -ComObject WScript.Shell
$lnk = $wsh.CreateShortcut($lnkPath)
$lnk.TargetPath  = $lnkTarget
$lnk.Description = "Software share - $lnkTarget"
$lnk.Save()
Write-Host "  shortcut   = $lnkPath  ->  $lnkTarget"
Add-Result 'Shortcut' ([IO.Path]::GetFileName($lnkPath)) 'OK' "$lnkPath -> $lnkTarget"

# A repo shortcut only when -RepoShare or the site template names a share.
$repoPath = if ($RepoShare) { $RepoShare } else { $SiteProfiles[$Site].RepoShare }
if ($repoPath) {
    $repoTarget  = "\\$ShareHost\$repoPath"
    $repoLnkPath = Join-Path $workDir "$(Split-Path $repoPath -Leaf) on $ShareHost.lnk"
    $repoLnk = $wsh.CreateShortcut($repoLnkPath)
    $repoLnk.TargetPath  = $repoTarget
    $repoLnk.Description = "Repo share - $repoTarget"
    $repoLnk.Save()
    Write-Host "  shortcut   = $repoLnkPath  ->  $repoTarget"
    Add-Result 'Shortcut' ([IO.Path]::GetFileName($repoLnkPath)) 'OK' "$repoLnkPath -> $repoTarget"
}
# Points at the network copy (not the C:\Scripts staged copy) so re-running
# it always picks up whatever this script currently does.
$setupLnkPath = Join-Path $workDir 'Run MTR Setup Script.lnk'
$setupLnk = $wsh.CreateShortcut($setupLnkPath)
$setupLnk.TargetPath  = $SetupBat
$setupLnk.Description = "Re-run MTR setup - $SetupBat"
$setupLnk.Save()
Write-Host "  shortcut   = $setupLnkPath  ->  $SetupBat"
Add-Result 'Shortcut' ([IO.Path]::GetFileName($setupLnkPath)) 'OK' "$setupLnkPath -> $SetupBat"

# Root of the share, on the Desktop rather than in _mtrsetup - meant to be
# visible without digging through Downloads.
$desktop         = [Environment]::GetFolderPath('Desktop')
$shareRootTarget = "\\$ShareHost"
$shareRootLnkPath = Join-Path $desktop "$ShareHost share.lnk"
$shareRootLnk = $wsh.CreateShortcut($shareRootLnkPath)
$shareRootLnk.TargetPath  = $shareRootTarget
$shareRootLnk.Description = "MTR share - $shareRootTarget"
$shareRootLnk.Save()
Write-Host "  shortcut   = $shareRootLnkPath  ->  $shareRootTarget"
Add-Result 'Shortcut' ([IO.Path]::GetFileName($shareRootLnkPath)) 'OK' "$shareRootLnkPath -> $shareRootTarget"


# ---------------------------------------------------------------------------
# 2. SOFTWARE INSTALLS
# ---------------------------------------------------------------------------
Write-Section 2 "Software installs"

$selectedText = if ($selected.Count) { $selected -join ', ' } else { 'none' }
Write-Host ("  {0,-42} = {1}" -f 'Selected', $selectedText)
Add-Result 'Software selected' $selectedText 'OK' ''

$softwareFolder = Join-Path $workDir $SoftwareFolderName
New-Item -Path $softwareFolder -ItemType Directory -Force | Out-Null
Write-Host "  created    = $softwareFolder"
Add-Result 'Software folder' $SoftwareFolderName 'OK' $softwareFolder

# Helpers for the install blocks below, which run in alphabetical order so the
# report lists them that way. Every install waits for its installer to finish,
# so the end-of-script logoff/restart can't cut one off mid-way.
# Reads a summary property straight out of the MSI's own database, rather
# than trusting the zip's filename.
function Get-MsiProperty {
    param([string]$Path, [string]$Property)
    # The COM objects are released in finally: otherwise the MSI stays open until
    # garbage collection, which locks the file on the share or the stick.
    $installer = $db = $view = $record = $null
    try {
        $installer = New-Object -ComObject WindowsInstaller.Installer
        $db     = $installer.OpenDatabase($Path, 0)
        $view   = $db.OpenView("SELECT Value FROM Property WHERE Property = '$Property'")
        [void]$view.Execute()
        $record = $view.Fetch()
        if ($record) { return $record.StringData(1).Trim() }
    }
    catch { }
    finally {
        if ($view) { try { [void]$view.Close() } catch { } }
        foreach ($o in $record, $view, $db, $installer) { if ($o) { [void][Runtime.InteropServices.Marshal]::ReleaseComObject($o) } }
    }
    return $null
}

# 7-Zip - MSI, judged by version like Firefox: same or newer is left alone.
$szName = [IO.Path]::GetFileName($SevenZipMsi)
if (-not $do7zip) {
    Write-Host ("  {0,-42} = not selected" -f '7-Zip')
    Add-Result '7-Zip' 'not selected' 'SKIP' 'unticked in the software prompt'
}
elseif (-not (Test-Path $SevenZipMsi)) {
    Write-Warning "Not found on the share: $SevenZipMsi"
    Add-Result '7-Zip install' $szName 'FAILED' "not found: $SevenZipMsi"
}
else {
    $szVersion   = Get-MsiProperty $SevenZipMsi 'ProductVersion'
    $szInstalled = Test-AppInstalled '*7-Zip*'
    $szUpToDate  = $false
    if ($szInstalled -and $szInstalled.DisplayVersion -and $szVersion) {
        try { $szUpToDate = (ConvertTo-PaddedVersion $szInstalled.DisplayVersion) -ge (ConvertTo-PaddedVersion $szVersion) } catch { }
    }
    if ($szUpToDate) {
        Write-Host ("  {0,-42} = already installed ({1})" -f '7-Zip', $szInstalled.DisplayVersion)
        Add-Result '7-Zip install' "already installed ($($szInstalled.DisplayVersion))" 'OK' ''
    } else {
        Copy-Item -Path $SevenZipMsi -Destination $softwareFolder -Force
        $szPath   = Join-Path $softwareFolder $szName
        $szLog    = Join-Path $softwareFolder '7-ZipInstall.log'
        $szAction = if ($szInstalled) { "upgrading $($szInstalled.DisplayVersion) -> $szVersion" } else { "installing $szVersion" }
        Write-Host ("  {0,-42} = {1}" -f '7-Zip', $szAction) -ForegroundColor Yellow
        $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$szPath`"", '/qn', '/norestart', '/l*v', "`"$szLog`"") -Wait -PassThru
        if ($p.ExitCode -in 0, 3010) { if ($p.ExitCode -eq 3010) { $script:RestartReasons += 'an installer asked for a restart' }
            Write-Host ("  {0,-42} = installed (exit {1})" -f '7-Zip', $p.ExitCode) -ForegroundColor Green
            Add-Result '7-Zip install' "$szAction (exit $($p.ExitCode))" 'OK' $szLog
        } else {
            Write-Host ("  {0,-42} = FAILED (exit {1})" -f '7-Zip', $p.ExitCode) -ForegroundColor Red
            Add-Result '7-Zip install' "exit $($p.ExitCode)" 'FAILED' "see $szLog"
        }
    }
}

# Extron Teams MTR app - copied down and extracted into the Software folder
$zipName = [IO.Path]::GetFileName($ExtronMtrZip)

if (-not $doExtron) {
    Write-Host ("  {0,-42} = not selected" -f 'Extron Control')
    Add-Result 'Extron Control' 'not selected' 'SKIP' 'unticked in the software prompt'
} elseif (Test-Path $ExtronMtrZip) {
    Copy-Item -Path $ExtronMtrZip -Destination $softwareFolder -Force
    Write-Host "  copied $zipName -> $softwareFolder" -ForegroundColor Green
    Add-Result 'Extron Teams MTR zip' $zipName 'OK' "$ExtronMtrZip -> $softwareFolder"

    $zipLocal    = Join-Path $softwareFolder $zipName
    $extractTemp = Join-Path $softwareFolder '_extract_tmp'
    try {
        Expand-Archive -Path $zipLocal -DestinationPath $extractTemp -Force -ErrorAction Stop
        # .msi (not .exe) - it's a plain Windows Installer package, so it
        # can be driven silently via msiexec rather than the double-click
        # .exe wrapper. See "Installer Read Me.txt" inside the zip.
        $msi = Get-ChildItem -Path $extractTemp -Filter '*.msi' -Recurse -File | Select-Object -First 1
        if ($msi) {
            # Copied under a fixed name, not the zip's versioned filename
            # (e.g. "..._v2x5x1.msi") - Windows Installer caches the exact
            # source filename a product was installed from, and a repair
            # later resolves against that cached name. A mismatch there
            # fails with "SecureRepair Failed" / ProcessComponents return 3
            # (surfaces as msiexec exit 1603), confirmed on a test MTR.
            $msi = Copy-Item -Path $msi.FullName -Destination (Join-Path $softwareFolder $ExtronMsiName) -Force -PassThru
            Write-Host ("  extracted  = {0} -> {1}" -f $msi.Name, $softwareFolder) -ForegroundColor Green
            Add-Result 'Extron Teams MTR extract' $msi.Name 'OK' $msi.FullName

            Remove-Item -Path $zipLocal -Force -ErrorAction SilentlyContinue
            Write-Host "  removed    = $zipLocal"
        } else {
            Write-Host "  extract FAILED: no .msi found in $zipName" -ForegroundColor Red
            Add-Result 'Extron Teams MTR extract' $zipName 'FAILED' 'no .msi found inside the archive'
        }
    }
    catch {
        $msi = $null
        Write-Host "  extract FAILED: $($_.Exception.Message)" -ForegroundColor Red
        Add-Result 'Extron Teams MTR extract' $zipName 'FAILED' $_.Exception.Message
    }
    finally {
        Remove-Item -Path $extractTemp -Recurse -Force -ErrorAction SilentlyContinue
    }
} else {
    Write-Warning "Not found on the share: $ExtronMtrZip"
    Add-Result 'Extron Teams MTR zip' $zipName 'FAILED' "not found: $ExtronMtrZip"
}

if ($msi) {
    $msiPath        = Join-Path $softwareFolder $msi.Name
    $msiLog         = Join-Path $softwareFolder 'ExtronInstall.log'
    $packageVersion = Get-MsiProperty $msiPath 'ProductVersion'
    $productCode    = Get-MsiProperty $msiPath 'ProductCode'

    # Ask Windows Installer directly whether this exact ProductCode is
    # registered, rather than pattern-matching the Uninstall registry's
    # DisplayName - that missed a real install on a test MTR whose DisplayName
    # didn't match '*Extron Control*', and disagreeing with Windows Installer
    # here is exactly what leads to msiexec refusing with 1638 below.
    $installedVersion = $null
    $productState     = $null
    $productStateErr  = $null
    if ($productCode) {
        try {
            $installerCom = New-Object -ComObject WindowsInstaller.Installer
            $productState = $installerCom.ProductState($productCode)
            if ($productState -eq 5) {
                $installedVersion = $installerCom.ProductInfo($productCode, 'VersionString')
            }
        }
        catch { $productStateErr = $_.Exception.Message }
    }
    if ($Debug) {
        Write-Host ("  [diag] ProductCode={0} ProductState={1} InstalledVersion={2} Error={3}" -f `
            $productCode, $productState, $installedVersion, $productStateErr) -ForegroundColor DarkGray
    }

    # Windows Installer's own version comparisons only honour the first three
    # fields (Major.Minor.Build) of ProductVersion - a 4th field is legal but
    # ignored for product-identity purposes. Truncate both sides the same way
    # before comparing, or a package whose metadata carries a 4th field (e.g.
    # 2.5.1.1) reads as "newer" than an installed 2.5.1 that MSI itself
    # considers identical - which is what led to the same install being
    # attempted twice on a test MTR (1638, then 1603 on the forced repair).
    function ConvertTo-MsiVersion {
        param([string]$VersionString)
        if (-not $VersionString) { return $null }
        $parts = @($VersionString -split '\.')[0..2]
        return [version]($parts -join '.')
    }

    # Only treat it as up to date if both versions actually parsed and the
    # installed one is not older - anything else (not installed, older, or
    # version unreadable either side) falls through to installing/upgrading.
    $upToDate = $false
    if ($installedVersion -and $packageVersion) {
        try { $upToDate = (ConvertTo-MsiVersion $installedVersion) -ge (ConvertTo-MsiVersion $packageVersion) }
        catch { $upToDate = $false }
    }

    if ($upToDate) {
        Write-Host ("  {0,-42} = already installed ({1})" -f 'Extron Control', $installedVersion)
        Add-Result 'Extron Control install' "already installed ($installedVersion)" 'OK' $installedVersion
    } else {
        $action = if ($installedVersion) { "upgrading $installedVersion -> $packageVersion" } else { "installing $packageVersion" }
        Write-Host ("  {0,-42} = {1}" -f 'Extron Control', $action) -ForegroundColor Yellow
        $msiArgs = @('/i', "`"$msiPath`"", '/qn', '/norestart', '/l*v', "`"$msiLog`"")
        $p = Start-Process msiexec.exe -ArgumentList $msiArgs -Wait -PassThru

        if ($p.ExitCode -eq 1638) {
            # ERROR_PRODUCT_VERSION - a build already on the machine shares this package's
            # ProductCode, so plain /i refuses it outright. /f (repair) is what MSI expects
            # to bring a same-ProductCode install forward to a different package's version.
            Write-Host ("  {0,-42} = same product code installed, repairing to {1}" -f 'Extron Control', $packageVersion) -ForegroundColor Yellow
            $repairArgs = @('/fvomus', "`"$msiPath`"", '/qn', '/norestart', '/l*v', "`"$msiLog`"")
            $p = Start-Process msiexec.exe -ArgumentList $repairArgs -Wait -PassThru
        }

        if ($p.ExitCode -in 0, 3010) { if ($p.ExitCode -eq 3010) { $script:RestartReasons += 'an installer asked for a restart' }
            Write-Host ("  {0,-42} = installed (exit {1})" -f 'Extron Control', $p.ExitCode) -ForegroundColor Green
            Add-Result 'Extron Control install' "$action (exit $($p.ExitCode))" 'OK' $msiLog
        } else {
            Write-Host ("  {0,-42} = FAILED (exit {1})" -f 'Extron Control', $p.ExitCode) -ForegroundColor Red
            Add-Result 'Extron Control install' "exit $($p.ExitCode)" 'FAILED' "see $msiLog"
        }
    }
}

# Firefox ESR - judged by version from the installed-programs list, which sees
# both MSI and regular-installer copies. (MSI ProductState can't be used: every
# Firefox MSI shares one ProductCode, and an .exe install isn't an MSI at all.)
# Same or newer is left alone; older is upgraded by the install.
$ffName = [IO.Path]::GetFileName($FirefoxMsi)
if (-not $doFirefox) {
    Write-Host ("  {0,-42} = not selected" -f 'Firefox ESR')
    Add-Result 'Firefox ESR' 'not selected' 'SKIP' 'unticked in the software prompt'
}
elseif (-not (Test-Path $FirefoxMsi)) {
    Write-Warning "Not found on the share: $FirefoxMsi"
    Add-Result 'Firefox install' $ffName 'FAILED' "not found: $FirefoxMsi"
}
else {
    $ffVersion   = Get-MsiProperty $FirefoxMsi 'ProductVersion'
    $ffInstalled = Test-AppInstalled '*Mozilla Firefox*'
    $ffUpToDate  = $false
    if ($ffInstalled -and $ffInstalled.DisplayVersion -and $ffVersion) {
        try { $ffUpToDate = (ConvertTo-PaddedVersion $ffInstalled.DisplayVersion) -ge (ConvertTo-PaddedVersion $ffVersion) } catch { }
    }
    if ($ffUpToDate) {
        Write-Host ("  {0,-42} = already installed ({1})" -f 'Firefox ESR', $ffInstalled.DisplayVersion)
        Add-Result 'Firefox install' "already installed ($($ffInstalled.DisplayVersion))" 'OK' ''
    } else {
        Copy-Item -Path $FirefoxMsi -Destination $softwareFolder -Force
        $ffPath = Join-Path $softwareFolder $ffName
        $ffLog  = Join-Path $softwareFolder 'FirefoxInstall.log'
        $ffAction = if ($ffInstalled) { "upgrading $($ffInstalled.DisplayVersion) -> $ffVersion" } else { "installing $ffVersion" }
        Write-Host ("  {0,-42} = {1}" -f 'Firefox ESR', $ffAction) -ForegroundColor Yellow
        $p = Start-Process msiexec.exe -ArgumentList @('/i', "`"$ffPath`"", '/qn', '/norestart', '/l*v', "`"$ffLog`"") -Wait -PassThru
        if ($p.ExitCode -in 0, 3010) { if ($p.ExitCode -eq 3010) { $script:RestartReasons += 'an installer asked for a restart' }
            Write-Host ("  {0,-42} = installed (exit {1})" -f 'Firefox ESR', $p.ExitCode) -ForegroundColor Green
            Add-Result 'Firefox install' "$ffAction (exit $($p.ExitCode))" 'OK' $ffLog
        } else {
            Write-Host ("  {0,-42} = FAILED (exit {1})" -f 'Firefox ESR', $p.ExitCode) -ForegroundColor Red
            Add-Result 'Firefox install' "exit $($p.ExitCode)" 'FAILED' "see $ffLog"
        }
    }
}

# Logitech Sync - an NSIS installer, run silently with /S. Judged by version:
# the installed DisplayVersion against the installer's ProductVersion, both
# padded to 4 fields. Same or newer is left alone; older is upgraded. The 200 MB
# installer is only copied when it is going to be run, and a copy already in the
# software folder (same size and date) is used as it is. The script waits for
# the installer process only (not its children), so a Sync app it starts can't
# hold the run. Installed means the installed-programs entry AND Sync.exe on
# disk: an entry without Sync.exe (a broken install, seen on a test MTR) is
# installed again. Success is confirmed by both, not just the exit code.
$logiName = [IO.Path]::GetFileName($LogiSyncExe)
if (-not $doLogi) {
    Write-Host ("  {0,-42} = not selected" -f 'Logitech Sync')
    Add-Result 'Logitech Sync' 'not selected' 'SKIP' 'unticked in the software prompt'
} elseif (-not (Test-Path $LogiSyncExe)) {
    Write-Warning "Not found on the share: $LogiSyncExe"
    Add-Result 'Logitech Sync installer' $logiName 'FAILED' "not found: $LogiSyncExe"
} else {
    $logiSource    = Get-Item -LiteralPath $LogiSyncExe
    $logiVersion   = $logiSource.VersionInfo.ProductVersion
    $logiInstalled = Test-AppInstalled '*Logitech Sync*'
    $logiApp       = Join-Path ${env:ProgramFiles(x86)} 'Logitech\LogiSync\frontend\Sync.exe'
    $logiUpToDate  = $false
    if ($logiInstalled -and $logiInstalled.DisplayVersion -and $logiVersion) {
        try { $logiUpToDate = (ConvertTo-PaddedVersion $logiInstalled.DisplayVersion) -ge (ConvertTo-PaddedVersion $logiVersion) } catch { }
    }
    if ($logiUpToDate -and (Test-Path -LiteralPath $logiApp)) {
        Write-Host ("  {0,-42} = already installed ({1})" -f 'Logitech Sync', $logiInstalled.DisplayVersion)
        Add-Result 'Logitech Sync install' "already installed ($($logiInstalled.DisplayVersion))" 'OK' "installer is $logiVersion"
    } else {
        $logiLocal = Join-Path $softwareFolder $logiName
        $logiHave  = Get-Item -LiteralPath $logiLocal -ErrorAction SilentlyContinue
        if ($logiHave -and $logiHave.Length -eq $logiSource.Length -and $logiHave.LastWriteTimeUtc -eq $logiSource.LastWriteTimeUtc) {
            Write-Host "  $logiName already in $softwareFolder"
            Add-Result 'Logitech Sync installer' $logiName 'OK' "already in $softwareFolder - not copied again"
        } else {
            Copy-Item -Path $LogiSyncExe -Destination $softwareFolder -Force
            Write-Host "  copied $logiName -> $softwareFolder" -ForegroundColor Green
            Add-Result 'Logitech Sync installer' $logiName 'OK' "$LogiSyncExe -> $softwareFolder"
        }
        $logiAction = if (-not $logiInstalled) { "installing $logiVersion" } elseif ($logiUpToDate) { "reinstalling $logiVersion (Sync.exe missing)" } else { "upgrading $($logiInstalled.DisplayVersion) -> $logiVersion" }
        Write-Host ("  {0,-42} = {1}" -f 'Logitech Sync', $logiAction) -ForegroundColor Yellow
        $p = Start-Process -FilePath $logiLocal -ArgumentList '/S' -PassThru
        $null = $p.Handle   # keeps the process handle, so ExitCode is readable after the wait
        $p.WaitForExit()
        $logiNow = Test-AppInstalled '*Logitech Sync*'
        $logiNowVersion = if ($logiNow) { $logiNow.DisplayVersion } else { $null }
        $logiNowOk = $false
        if ($logiNowVersion -and $logiVersion) {
            try { $logiNowOk = (ConvertTo-PaddedVersion $logiNowVersion) -ge (ConvertTo-PaddedVersion $logiVersion) } catch { }
        }
        $logiAppNow = Test-Path -LiteralPath $logiApp
        if (($p.ExitCode -in 0, 3010) -and $logiNowOk -and $logiAppNow) { if ($p.ExitCode -eq 3010) { $script:RestartReasons += 'an installer asked for a restart' }
            Write-Host ("  {0,-42} = installed {1} (exit {2})" -f 'Logitech Sync', $logiNowVersion, $p.ExitCode) -ForegroundColor Green
            Add-Result 'Logitech Sync install' "$logiAction (exit $($p.ExitCode))" 'OK' $logiNowVersion
        } else {
            $logiSeen = if (-not $logiNowVersion) { 'not in the installed-programs list' } elseif (-not $logiAppNow) { "installed-programs list shows $logiNowVersion, but $logiApp is missing" } else { "installed-programs list shows $logiNowVersion" }
            Write-Host ("  {0,-42} = FAILED (exit {1}, {2})" -f 'Logitech Sync', $p.ExitCode, $logiSeen) -ForegroundColor Red
            Add-Result 'Logitech Sync install' "exit $($p.ExitCode)" 'FAILED' "$logiSeen after $logiName /S"
        }
    }
}

# Sync room connection - the window that walks the tech through connecting the
# room with the provision code. TopMost in the bottom-right corner so it stays
# visible without covering the Sync window. It watches Sync's log every second
# (only what is written after it opens) and closes by itself 2 s after the room
# connects; the buttons are for when that never shows. Returns Connected (the
# window closed as connected) and Event (room and org from the log, or $null).
function Show-SyncConnectPrompt {
    param([string]$Code, [string]$LogPath)
    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    $script:syncLogFrom = if (Test-Path -LiteralPath $LogPath) { (Get-Item -LiteralPath $LogPath).Length } else { 0 }
    $script:syncEvent   = $null
    $script:syncCloseIn = -1
    $form = New-Object System.Windows.Forms.Form
    $form.Text            = 'Logitech Sync - connect this room'
    $form.FormBorderStyle = 'FixedDialog'
    $form.MaximizeBox     = $false
    $form.MinimizeBox     = $false
    $form.TopMost         = $true
    $form.ControlBox      = $false
    $form.ClientSize      = New-Object System.Drawing.Size(340, 262)
    $form.StartPosition   = 'Manual'
    $area = [System.Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    $form.Location        = New-Object System.Drawing.Point(($area.Right - 360), ($area.Bottom - 316))

    $codeText           = New-Object System.Windows.Forms.Label
    $codeText.Text      = $Code
    $codeText.Font      = New-Object System.Drawing.Font('Consolas', 20, [System.Drawing.FontStyle]::Bold)
    $codeText.Location  = New-Object System.Drawing.Point(16, 12)
    $codeText.Size      = New-Object System.Drawing.Size(308, 40)
    $codeText.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $steps          = New-Object System.Windows.Forms.Label
    $steps.Text     = "The code is on the clipboard.`r`n`r`n1. In Logitech Sync, click Get Started or Connect room.`r`n2. Select Room provision code.`r`n3. Press Ctrl+V, or type the code.`r`n4. Wait until Sync shows the room as connected.`r`n   This window then closes by itself.`r`n5. Use the buttons only if it does not close."
    $steps.Location = New-Object System.Drawing.Point(16, 60)
    $steps.Size     = New-Object System.Drawing.Size(308, 124)

    $status           = New-Object System.Windows.Forms.Label
    $status.Text      = 'Waiting for Sync to connect the room...'
    $status.ForeColor = [System.Drawing.SystemColors]::GrayText
    $status.Location  = New-Object System.Drawing.Point(16, 188)
    $status.Size      = New-Object System.Drawing.Size(308, 20)

    $yes              = New-Object System.Windows.Forms.Button
    $yes.Text         = 'Connected'
    $yes.Location     = New-Object System.Drawing.Point(16, 220)
    $yes.Size         = New-Object System.Drawing.Size(146, 28)
    $yes.DialogResult = [System.Windows.Forms.DialogResult]::OK

    $no              = New-Object System.Windows.Forms.Button
    $no.Text         = 'Not connected'
    $no.Location     = New-Object System.Drawing.Point(178, 220)
    $no.Size         = New-Object System.Drawing.Size(146, 28)
    $no.DialogResult = [System.Windows.Forms.DialogResult]::Cancel

    $timer          = New-Object System.Windows.Forms.Timer
    $timer.Interval = 1000
    $timer.Add_Tick({
        if ($script:syncCloseIn -ge 0) {
            if ($script:syncCloseIn -eq 0) {
                $timer.Stop()
                $form.DialogResult = [System.Windows.Forms.DialogResult]::OK
                $form.Close()
            }
            $script:syncCloseIn--
            return
        }
        try { $script:syncEvent = Get-SyncProvisionEvent -Path $LogPath -From $script:syncLogFrom } catch { }
        if ($script:syncEvent) {
            $where = if ($script:syncEvent.Room) { "$($script:syncEvent.Room) ($($script:syncEvent.Org))" } else { 'the room' }
            $status.Text      = "Connected: $where"
            $status.ForeColor = [System.Drawing.Color]::Green
            $yes.Enabled = $false; $no.Enabled = $false
            $script:syncCloseIn = 2
        }
    })

    $form.Controls.AddRange(@($codeText, $steps, $status, $yes, $no))
    $timer.Start()
    $result = $form.ShowDialog()
    $timer.Dispose()
    $form.Dispose()
    # One last look, for a click on Connected just as Sync connected.
    if (-not $script:syncEvent) { try { $script:syncEvent = Get-SyncProvisionEvent -Path $LogPath -From $script:syncLogFrom } catch { } }
    [pscustomobject]@{ Connected = ($result -eq [System.Windows.Forms.DialogResult]::OK); Event = $script:syncEvent }
}

# Sync room connection. A PC already connected to a room (Get-SyncState, before
# and after the install) is reported with its room and needs nothing more.
# Otherwise it uses the provision code from the code window. The installer can't
# take the code, so Sync is opened with the code on the clipboard and the tech
# pastes it. The window closes by itself when Sync's log shows the room
# connected (no timeout otherwise). Sync's log decides the result when it shows
# the connection; the tech's button only when it does not. No code = connect by
# hand, recorded SKIP.
if ($doLogi) {
    $syncApp = Join-Path ${env:ProgramFiles(x86)} 'Logitech\LogiSync\frontend\Sync.exe'
    $syncNow = if ($SyncProvisionCode) { $null } else { Get-SyncState }
    if ($syncNow -and $syncNow.Connected) {
        $where = if ($syncNow.Room) { "$($syncNow.Room) in $($syncNow.Org)" } else { 'room name not in the log' }
        Write-Host ("  {0,-42} = already connected: {1}" -f 'Sync room connection', $where) -ForegroundColor Green
        Add-Result 'Sync room connection' "already connected: $where" 'OK' 'connected before this run - no code needed'
    } elseif (-not $SyncProvisionCode) {
        $why = if ($NoPrompt) { 'no code window with -NoPrompt' } else { 'none entered in the code window' }
        Write-Host ("  {0,-42} = no provision code" -f 'Sync room connection')
        Add-Result 'Sync room connection' 'no provision code' 'SKIP' "$why - connect the room in Sync by hand"
    } elseif (-not (Test-AppInstalled '*Logitech Sync*') -or -not (Test-Path -LiteralPath $syncApp)) {
        Write-Host ("  {0,-42} = Sync not installed" -f 'Sync room connection') -ForegroundColor Red
        Add-Result 'Sync room connection' 'not done' 'FAILED' "Logitech Sync is not installed ($syncApp)"
    } else {
        try {
            Set-Clipboard -Value $SyncProvisionCode
            Start-Process -FilePath $syncApp
            Write-Host ("  {0,-42} = waiting for the tech to connect the room" -f 'Sync room connection') -ForegroundColor Yellow
            $syncLog = Join-Path $env:ProgramData 'Logitech\LogiSync\UI\main.log'
            $connect = Show-SyncConnectPrompt -Code $SyncProvisionCode -LogPath $syncLog
            if ($connect.Event) {
                $where = if ($connect.Event.Room) { "$($connect.Event.Room) in $($connect.Event.Org)" } else { 'room name not in the log' }
                Write-Host ("  {0,-42} = connected: {1}" -f 'Sync room connection', $where) -ForegroundColor Green
                Add-Result 'Sync room connection' "connected: $where" 'OK' "seen in Sync's log"
            } elseif ($connect.Connected) {
                Write-Host ("  {0,-42} = connected (tech)" -f 'Sync room connection') -ForegroundColor Green
                Add-Result 'Sync room connection' 'connected (confirmed by the tech)' 'OK' "not seen in Sync's log ($syncLog)"
            } else {
                Write-Host ("  {0,-42} = not connected" -f 'Sync room connection') -ForegroundColor Red
                Add-Result 'Sync room connection' 'not connected (reported by the tech)' 'FAILED' "connect the room in Sync by hand"
            }
        } catch {
            Write-Host ("  {0,-42} = FAILED ({1})" -f 'Sync room connection', $_.Exception.Message) -ForegroundColor Red
            Add-Result 'Sync room connection' 'not done' 'FAILED' "$($_.Exception.Message)"
        }
    }
}
# Q-SYS Control for Microsoft Teams Rooms - an InstallAware setup. /s runs it
# silently, and without SKIP_REBOOT=TRUE it restarts the PC itself as soon as it
# finishes, cutting the run short. The restart it needs is left to the end of
# the run instead. Installed version is read from spe_uci.exe (the file Q-SYS'
# own Intune guide detects on), compared on 3 fields. The same version is left
# alone. A newer one is kept, unless the tech picked this version: then it is
# uninstalled first with its own cached uninstaller (the Uninstall entry, run
# with the switches from Q-SYS' Intune guide) and the picked version installed.
$qsName = if ($QsysExe) { [IO.Path]::GetFileName($QsysExe) } else { '' }
if (-not $doQsys) {
    Write-Host ("  {0,-42} = not selected" -f 'Q-SYS Control')
    Add-Result 'Q-SYS Control' 'not selected' 'SKIP' 'unticked in the software prompt'
}
elseif ($qsysSkipped) {
    Write-Host ("  {0,-42} = not installed (Don't install)" -f 'Q-SYS Control') -ForegroundColor Yellow
    Add-Result 'Q-SYS Control install' 'not installed' 'SKIP' "Don't install in the Q-SYS version window"
}
elseif (-not $QsysExe) {
    Write-Warning "No Q-SYS Control installer found under $InstallersRoot\QSC"
    Add-Result 'Q-SYS Control install' 'no installer' 'FAILED' "no Q-SYS Control For MTR Installer *.exe in a folder under $InstallersRoot\QSC"
}
elseif (-not (Test-Path $QsysExe)) {
    Write-Warning "Not found on the share: $QsysExe"
    Add-Result 'Q-SYS Control install' $qsName 'FAILED' "not found: $QsysExe"
}
else {
    $qsVersion   = "$((Get-Item $QsysExe).VersionInfo.ProductVersion)".Trim()
    $qsApp       = Join-Path $env:ProgramFiles 'QSC\Q-SYS Control for Microsoft Teams Rooms\spe_uci.exe'
    $qsHave      = if (Test-Path $qsApp) { "$((Get-Item $qsApp).VersionInfo.FileVersion)".Trim() } else { $null }
    $qsCompare   = $null   # below 0 = older installed, 0 = same, above 0 = newer installed
    if ($qsHave -and $qsVersion) {
        try {
            $qsA = ConvertTo-PaddedVersion $qsHave
            $qsB = ConvertTo-PaddedVersion $qsVersion
            $qsCompare = ([version]"$($qsA.Major).$($qsA.Minor).$($qsA.Build)").CompareTo([version]"$($qsB.Major).$($qsB.Minor).$($qsB.Build)")
        } catch { }
    }
    # A version that cannot be read could be a newer one: kept, unless the tech clicked Install.
    $qsUnknown = ($null -eq $qsCompare -and (Test-Path $qsApp) -and -not $qsysDowngrade)
    if ($qsCompare -eq 0 -or ($qsCompare -gt 0 -and -not $qsysDowngrade) -or $qsUnknown) {
        $qsKept = if ($qsCompare -eq 0) { "picked $qsVersion - same version" } elseif ($qsUnknown) { "version not readable (installed '$qsHave', installer '$qsVersion') - kept" } else { "newer than $qsVersion - kept (no version picked in the window)" }
        Write-Host ("  {0,-42} = already installed ({1})" -f 'Q-SYS Control', $qsHave)
        Add-Result 'Q-SYS Control install' "already installed ($qsHave)" 'OK' $qsKept
    } else {
        Copy-Item -Path $QsysExe -Destination $softwareFolder -Force
        $qsPath   = Join-Path $softwareFolder $qsName
        $qsAction = if ($qsCompare -gt 0) { "downgrading $qsHave -> $qsVersion" } elseif (Test-Path $qsApp) { "upgrading $qsHave -> $qsVersion" } else { "installing $qsVersion" }
        Write-Host ("  {0,-42} = {1}" -f 'Q-SYS Control', $qsAction) -ForegroundColor Yellow
        $qsReady  = $true
        $qsDetail = $qsName
        if ($qsCompare -gt 0) {
            $qsReady = $false
            $qsUninstallKeys = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Uninstall\*', 'HKLM:\SOFTWARE\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*'
            $qsEntries = @(Get-ItemProperty $qsUninstallKeys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like '*Q-SYS Control*' -and $_.UninstallString })
            $qsUninstallError = ''
            if (-not $qsEntries.Count) { $qsUninstallError = "no Q-SYS Control entry with an uninstaller in installed programs" }
            foreach ($qsEntry in $qsEntries) {
                $u = "$($qsEntry.UninstallString)".Trim()
                $uExe = if ($u.StartsWith('"')) { $u.Substring(1, $u.IndexOf('"', 1) - 1) } elseif ($u.ToLower().Contains('.exe')) { $u.Substring(0, $u.ToLower().IndexOf('.exe') + 4) } else { $u }
                if (-not (Test-Path -LiteralPath $uExe)) { $qsUninstallError = "uninstaller not found: $uExe"; break }
                $pu = Start-Process -FilePath $uExe -ArgumentList @('/s', 'SKIP_REBOOT=TRUE', 'MODIFY=FALSE', 'REMOVE=TRUE', 'UNINSTALL=YES') -Wait -PassThru
                if ($pu.ExitCode -notin 0, 3010) { $qsUninstallError = "uninstall of $qsHave ended with exit $($pu.ExitCode)"; break }
            }
            if (-not $qsUninstallError) {
                # The entry goes when the uninstall is complete: up to 2 minutes.
                $qsWait = 0
                while ($qsWait -lt 120 -and @(Get-ItemProperty $qsUninstallKeys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like '*Q-SYS Control*' -and $_.UninstallString }).Count) {
                    Start-Sleep -Seconds 2
                    $qsWait += 2
                }
                if ($qsWait -ge 120 -and @(Get-ItemProperty $qsUninstallKeys -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like '*Q-SYS Control*' -and $_.UninstallString }).Count) { $qsUninstallError = "Q-SYS Control $qsHave still in installed programs 2 minutes after its uninstall" }
            }
            if ($qsUninstallError) {
                Write-Host ("  {0,-42} = FAILED ({1})" -f 'Q-SYS Control', $qsUninstallError) -ForegroundColor Red
                Add-Result 'Q-SYS Control install' "$qsAction - not done" 'FAILED' "$qsUninstallError - uninstall Q-SYS Control by hand, then run again"
            } else {
                Write-Host ("  {0,-42} = {1} uninstalled" -f 'Q-SYS Control', $qsHave) -ForegroundColor Green
                $qsReady  = $true
                $qsDetail = "$qsName - $qsHave uninstalled first"
            }
        }
        if ($qsReady) {
            $p = Start-Process -FilePath $qsPath -ArgumentList @('/s', 'SKIP_REBOOT=TRUE') -Wait -PassThru
            if ($p.ExitCode -in 0, 3010) { $script:RestartReasons += 'Q-SYS Control was installed'
                Write-Host ("  {0,-42} = installed (exit {1})" -f 'Q-SYS Control', $p.ExitCode) -ForegroundColor Green
                Add-Result 'Q-SYS Control install' "$qsAction (exit $($p.ExitCode))" 'OK' $qsDetail
            } else {
                Write-Host ("  {0,-42} = FAILED (exit {1})" -f 'Q-SYS Control', $p.ExitCode) -ForegroundColor Red
                Add-Result 'Q-SYS Control install' "exit $($p.ExitCode)" 'FAILED' "exit code from $qsName"
            }
        }
    }
}

# Windows Firewall rule for Q-SYS Control: the Core reaches it on TCP 2112, and
# Q-SYS' own troubleshooting guide says to allow spe_uci.exe. One inbound allow
# rule for the program on every network profile (Domain, Private, Public); a rule left by an
# earlier run is updated. A Windows block rule for the same program wins over
# it, so one that is on is reported FAILED.
$qsRuleName = 'Q-SYS Control for Microsoft Teams Rooms'
$qsApp      = Join-Path $env:ProgramFiles 'QSC\Q-SYS Control for Microsoft Teams Rooms\spe_uci.exe'
if ($doQsys -and -not $qsysSkipped) {
    if (-not (Test-Path $qsApp)) {
        Write-Host ("  {0,-42} = not done (Q-SYS Control not installed)" -f 'Q-SYS Control firewall rule') -ForegroundColor Yellow
        Add-Result 'Q-SYS Control firewall rule' 'not done' 'SKIP' "$qsApp not found"
    } else {
        try {
            $qsRule = @(Get-NetFirewallRule -DisplayName $qsRuleName -ErrorAction SilentlyContinue)
            if ($qsRule.Count) {
                $qsRule | Set-NetFirewallRule -Direction Inbound -Action Allow -Profile Any -Enabled True -ErrorAction Stop
                $qsRule | Get-NetFirewallApplicationFilter | Set-NetFirewallApplicationFilter -Program $qsApp -ErrorAction Stop
                $qsRuleDone = 'updated'
            } else {
                New-NetFirewallRule -DisplayName $qsRuleName -Direction Inbound -Program $qsApp -Action Allow -Profile Any -Enabled True -ErrorAction Stop | Out-Null
                $qsRuleDone = 'added'
            }
            $qsBlocks = @(Get-NetFirewallApplicationFilter -Program $qsApp -ErrorAction SilentlyContinue | Get-NetFirewallRule -ErrorAction SilentlyContinue |
                Where-Object { $_.Action -eq 'Block' -and $_.Enabled -eq 'True' -and $_.Direction -eq 'Inbound' })
            if ($qsBlocks.Count) {
                $qsBlockNames = ($qsBlocks | ForEach-Object { "$($_.DisplayName) ($($_.Profile))" }) -join ', '
                Write-Host ("  {0,-42} = {1}, but a block rule is on: {2}" -f 'Q-SYS Control firewall rule', $qsRuleDone, $qsBlockNames) -ForegroundColor Red
                Add-Result 'Q-SYS Control firewall rule' "allow rule $qsRuleDone" 'FAILED' "block rule for spe_uci.exe still on, and it wins: $qsBlockNames - turn it off in Windows Defender Firewall"
            } else {
                Write-Host ("  {0,-42} = {1} (inbound, all profiles)" -f 'Q-SYS Control firewall rule', $qsRuleDone) -ForegroundColor Green
                Add-Result 'Q-SYS Control firewall rule' "allow rule $qsRuleDone" 'OK' "'$qsRuleName': inbound, all profiles, $qsApp"
            }
        } catch {
            Write-Host ("  {0,-42} = FAILED ({1})" -f 'Q-SYS Control firewall rule', $_.Exception.Message) -ForegroundColor Red
            Add-Result 'Q-SYS Control firewall rule' 'not done' 'FAILED' $_.Exception.Message
        }
    }
}
# Splashtop Streamer - the DEPLOY installer carries this team's deployment code
# in its filename, so it is copied and run under its original name. prevercheck
# makes it upgrade an existing Streamer in place. Version comes from the exe's
# ProductVersion (FileVersion is a different scheme, e.g. 3.74.4.29).
$spName = [IO.Path]::GetFileName($SplashtopExe)
if (-not $doSplash) {
    Write-Host ("  {0,-42} = not selected" -f 'Splashtop Streamer')
    Add-Result 'Splashtop Streamer' 'not selected' 'SKIP' 'unticked in the software prompt'
}
elseif (-not (Test-Path $SplashtopExe)) {
    Write-Warning "Not found on the share: $SplashtopExe"
    Add-Result 'Splashtop install' $spName 'FAILED' "not found: $SplashtopExe"
}
else {
    $spVersion = (Get-Item $SplashtopExe).VersionInfo.ProductVersion
    if (-not $spVersion -and $spName -match '_v([\d.]+)_') { $spVersion = $Matches[1] }
    $spInstalled = Test-AppInstalled '*Splashtop*Streamer*'
    $spUpToDate  = $false
    if ($spInstalled -and $spInstalled.DisplayVersion -and $spVersion) {
        try { $spUpToDate = (ConvertTo-PaddedVersion $spInstalled.DisplayVersion) -ge (ConvertTo-PaddedVersion $spVersion) } catch { }
    }
    if ($spUpToDate) {
        Write-Host ("  {0,-42} = already installed ({1})" -f 'Splashtop Streamer', $spInstalled.DisplayVersion)
        Add-Result 'Splashtop install' "already installed ($($spInstalled.DisplayVersion))" 'OK' ''
    } else {
        Copy-Item -Path $SplashtopExe -Destination $softwareFolder -Force
        $spPath   = Join-Path $softwareFolder $spName
        $spAction = if ($spInstalled) { "upgrading $($spInstalled.DisplayVersion) -> $spVersion" } else { "installing $spVersion" }
        Write-Host ("  {0,-42} = {1}" -f 'Splashtop Streamer', $spAction) -ForegroundColor Yellow
        $p = Start-Process -FilePath $spPath -ArgumentList @('prevercheck', '/s', '/i', 'confirm_d=0,hidewindow=1') -Wait -PassThru
        if ($p.ExitCode -in 0, 3010) { if ($p.ExitCode -eq 3010) { $script:RestartReasons += 'an installer asked for a restart' }
            Write-Host ("  {0,-42} = installed (exit {1})" -f 'Splashtop Streamer', $p.ExitCode) -ForegroundColor Green
            Add-Result 'Splashtop install' "$spAction (exit $($p.ExitCode))" 'OK' $spName
        } else {
            Write-Host ("  {0,-42} = FAILED (exit {1})" -f 'Splashtop Streamer', $p.ExitCode) -ForegroundColor Red
            Add-Result 'Splashtop install' "exit $($p.ExitCode)" 'FAILED' "exit code from $spName"
        }
    }
}

# TightVNC server - skipped if any TightVNC is already on the machine, so an
# existing config and password are never overwritten. Wallpaper handling is
# set afterwards in the Network Configuration & Remote Management section.
$vncName      = [IO.Path]::GetFileName($VncMsi)
$vncInstalled = Test-AppInstalled '*TightVNC*'
if (-not $doVnc) {
    Write-Host ("  {0,-42} = not selected" -f 'TightVNC')
    Add-Result 'TightVNC' 'not selected' 'SKIP' 'unticked in the software prompt'
}
elseif ($vncInstalled) {
    $ver = if ($vncInstalled.DisplayVersion) { " ($($vncInstalled.DisplayVersion))" } else { '' }
    Write-Host ("  {0,-42} = already installed{1}" -f 'TightVNC', $ver)
    Add-Result 'TightVNC install' "already installed$ver" 'OK' $vncInstalled.DisplayVersion
}
elseif (-not $VncPassword) {
    Write-Host ("  {0,-42} = FAILED: no VNC password supplied" -f 'TightVNC') -ForegroundColor Red
    Add-Result 'TightVNC install' 'no VNC password' 'FAILED' 'set VncPassword in network-settings.psd1, or pass -VncPassword'
}
elseif (-not (Test-Path $VncMsi)) {
    Write-Warning "Not found on the share: $VncMsi"
    Add-Result 'TightVNC install' $vncName 'FAILED' "not found: $VncMsi"
}
else {
    Copy-Item -Path $VncMsi -Destination $softwareFolder -Force
    $vncPath = Join-Path $softwareFolder $vncName
    $vncLog  = Join-Path $softwareFolder 'TightVNCInstall.log'
    Write-Host ("  {0,-42} = installing silently" -f 'TightVNC') -ForegroundColor Yellow
    # /le logs errors only - a fuller log would record the password properties.
    $vncArgs = @('/i', "`"$vncPath`"", '/qn', '/norestart', '/le', "`"$vncLog`"",
                 'ADDLOCAL=Server', 'SERVER_REGISTER_AS_SERVICE=1', 'SERVER_ADD_FIREWALL_EXCEPTION=1', 'SERVER_ALLOW_SAS=1',
                 'SET_USEVNCAUTHENTICATION=1', 'VALUE_OF_USEVNCAUTHENTICATION=1',
                 'SET_PASSWORD=1', "VALUE_OF_PASSWORD=$VncPassword",
                 'SET_USECONTROLAUTHENTICATION=1', 'VALUE_OF_USECONTROLAUTHENTICATION=1',
                 'SET_CONTROLPASSWORD=1', "VALUE_OF_CONTROLPASSWORD=$VncPassword",
                 'SET_REMOVEWALLPAPER=1', 'VALUE_OF_REMOVEWALLPAPER=0',           # "Hide desktop wallpaper" off from the first start
                 'SET_ACCEPTHTTPCONNECTIONS=1', 'VALUE_OF_ACCEPTHTTPCONNECTIONS=0')   # "Serve Java Viewer to Web clients" off
    $p = Start-Process msiexec.exe -ArgumentList $vncArgs -Wait -PassThru
    if ($p.ExitCode -in 0, 3010) { if ($p.ExitCode -eq 3010) { $script:RestartReasons += 'an installer asked for a restart' }
        Write-Host ("  {0,-42} = installed (exit {1})" -f 'TightVNC', $p.ExitCode) -ForegroundColor Green
        Add-Result 'TightVNC install' "installed (exit $($p.ExitCode))" 'OK' $vncLog
    } else {
        Write-Host ("  {0,-42} = FAILED (exit {1})" -f 'TightVNC', $p.ExitCode) -ForegroundColor Red
        Add-Result 'TightVNC install' "exit $($p.ExitCode)" 'FAILED' "see $vncLog"
    }
}


# --- Default browser: Firefox ---
# Windows protects each user's own default (the UserChoice value is hashed), so it is set
# the supported way: a default associations file named by policy, which Windows applies to
# every account at sign-in, plus the same file imported for new profiles. The ProgIds come
# from what Firefox registered, so it only runs when Firefox is installed.
try {
    $ffReg = @((Get-ItemProperty 'HKLM:\SOFTWARE\RegisteredApplications' -ErrorAction Stop).PSObject.Properties | Where-Object { $_.Name -like 'Firefox*' }) | Select-Object -First 1
    $ffUrl = $null; $ffHtml = $null
    if ($ffReg) {
        $ffCap  = 'HKLM:\' + $ffReg.Value
        $ffUrl  = (Get-ItemProperty "$ffCap\URLAssociations"  -ErrorAction SilentlyContinue).http
        $ffHtml = (Get-ItemProperty "$ffCap\FileAssociations" -ErrorAction SilentlyContinue).'.html'
    }
    if (-not $ffUrl -or -not $ffHtml) {
        Write-Host ("  {0,-42} = Firefox not installed" -f 'Default browser') -ForegroundColor DarkGray
        Add-Result 'Default browser' 'Firefox' 'SKIP' 'Firefox is not registered on this machine'
    } else {
        $assoc = @()
        foreach ($p in 'http', 'https') { $assoc += "  <Association Identifier=`"$p`" ProgId=`"$ffUrl`" ApplicationName=`"Firefox`" />" }
        foreach ($x in '.htm', '.html', '.shtml', '.xht', '.xhtml') { $assoc += "  <Association Identifier=`"$x`" ProgId=`"$ffHtml`" ApplicationName=`"Firefox`" />" }
        $assocXml = "<?xml version=`"1.0`" encoding=`"UTF-8`"?>`r`n<DefaultAssociations>`r`n" + ($assoc -join "`r`n") + "`r`n</DefaultAssociations>`r`n"
        $assocFile = Join-Path $env:ProgramData 'MTR-Setup\DefaultAssociations.xml'
        $assocDir  = Split-Path $assocFile
        if (-not (Test-Path $assocDir)) { New-Item -Path $assocDir -ItemType Directory -Force -ErrorAction Stop | Out-Null }
        $assocNow = if (Test-Path $assocFile) { [IO.File]::ReadAllText($assocFile) } else { $null }
        if ($assocNow -cne $assocXml) { [IO.File]::WriteAllText($assocFile, $assocXml, (New-Object System.Text.UTF8Encoding($false))) }
        Set-Reg 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\System' 'DefaultAssociationsConfiguration' $assocFile 'String'
        $dismOut = & dism.exe /Online /Import-DefaultAppAssociations:"$assocFile" 2>&1
        if ($LASTEXITCODE -eq 0) {
            Add-Result 'Default browser' 'Firefox' 'OK' "http, https and the web file types (.htm, .html, ...) set for every account at sign-in ($ffUrl)"
            Write-Host ("  {0,-42} = Firefox (applies at sign-in)" -f 'Default browser')
            $script:DefaultBrowserSet = $true
        } else {
            Add-Result 'Default browser' 'Firefox' 'FAILED' "dism import returned $LASTEXITCODE - $((($dismOut | Where-Object { $_ }) -join ' ').Trim())"
            Write-Host ("  {0,-42} = FAILED: dism returned {1}" -f 'Default browser', $LASTEXITCODE) -ForegroundColor Red
        }
    }
}
catch {
    Write-Host ("  {0,-42} = FAILED: {1}" -f 'Default browser', $_.Exception.Message) -ForegroundColor Red
    Add-Result 'Default browser' 'Firefox' 'FAILED' $_.Exception.Message
}

# ---------------------------------------------------------------------------
# 3. PERSONALIZATION > START
# ---------------------------------------------------------------------------
Write-Section 3 "Start menu"

Set-Reg $Advanced 'Start_TrackDocs'            0   # recommended + recent files + jump lists
Set-Reg $Advanced 'Start_IrisRecommendations'  0   # tips, shortcuts, new apps
Set-Reg $Advanced 'Start_TrackProgs'           0   # most used apps
Set-Reg $Advanced 'Start_AccountNotifications' 0
# "Show recently added apps" - newly installed apps (7-Zip, Firefox...) otherwise
# land in the Recommended section right after the installs. Not an Advanced value.
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Start' 'ShowRecentList' 0
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Start' 'ShowFrequentList' 0

# Hide the Recommended section itself. Policy key - expected to be refused on
# builds where HKLM Policies is locked to SYSTEM (as for AllowNewsAndInterests).
$hideRec = 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\Explorer'
try {
    if (-not (Test-Path $hideRec)) { New-Item -Path $hideRec -Force -ErrorAction Stop | Out-Null }
    Set-ItemProperty -Path $hideRec -Name 'HideRecommendedSection' -Value 1 -Type DWord -ErrorAction Stop
    Write-Host ("  {0,-42} = 1" -f 'HideRecommendedSection (policy)')
    Add-Result 'HideRecommendedSection (policy)' 1 'OK' $hideRec
}
catch {
    Write-Host ("  {0,-42} = skipped (Policies locked)" -f 'HideRecommendedSection (policy)') -ForegroundColor DarkGray
    Add-Result 'HideRecommendedSection (policy)' 1 'SKIP' "$hideRec - $($_.Exception.Message)"
}

# Empty the Pinned grid (Edge, Outlook, Store, Photos, WhatsApp, LinkedIn ...) by
# swapping in a start2.bin with nothing pinned. The "Configure Start Pins" policy
# with an empty list was written and ignored on Windows 11 25H2, so it is not used.
if (Test-Path -LiteralPath $StartPinsFile) {
    try {
        $startState = Join-Path $env:LOCALAPPDATA 'Packages\Microsoft.Windows.StartMenuExperienceHost_cw5n1h2txyewy\LocalState'
        Stop-Process -Name StartMenuExperienceHost -Force -ErrorAction SilentlyContinue
        Start-Sleep -Milliseconds 800
        Copy-Item -LiteralPath $StartPinsFile -Destination (Join-Path $startState 'start2.bin') -Force -ErrorAction Stop
        Write-Host ("  {0,-42} = cleared" -f 'Start pinned apps')
        Add-Result 'Start pinned apps' 'cleared' 'OK' "start2.bin -> $startState"
    }
    catch {
        Write-Host ("  {0,-42} = FAILED: {1}" -f 'Start pinned apps', $_.Exception.Message) -ForegroundColor Red
        Add-Result 'Start pinned apps' 'clear' 'FAILED' $_.Exception.Message
    }
} else {
    Write-Host ("  {0,-42} = no start2.bin" -f 'Start pinned apps') -ForegroundColor DarkGray
    Add-Result 'Start pinned apps' 'no start2.bin' 'SKIP' "not found: $StartPinsFile"
}

# Folders shown next to the Power button. This build does not read the
# classic per-user values (Start_Show*, tested above) or the HKLM GPO
# equivalent (AllowPinnedFolder*) - both write cleanly and are ignored,
# survives a full logoff/logon. The Settings app is also UWP-hosted
# (ApplicationFrameHost owns the window, not SystemSettings.exe), so this
# drives the toggle directly via UI Automation instead of the registry.
Add-Type -AssemblyName UIAutomationClient, UIAutomationTypes
Add-Type -AssemblyName System.Windows.Forms

$StartFolderIds = @{
    'Settings'  = 'SystemSettings_Start_PlacesSettings_ToggleSwitch'
    'Downloads' = 'SystemSettings_Start_PlacesDownloads_ToggleSwitch'
}

function Get-SettingsWindow {
    $proc = Get-Process -Name 'ApplicationFrameHost' -ErrorAction SilentlyContinue |
            Where-Object { $_.MainWindowHandle -ne 0 -and $_.MainWindowTitle -eq 'Settings' } |
            Select-Object -First 1
    if ($proc) { return [System.Windows.Automation.AutomationElement]::FromHandle($proc.MainWindowHandle) }
    return $null
}

# Invoke where supported, fall back to selecting - WinUI list items on the
# Settings nav pages support SelectionItemPattern rather than Invoke.
function Invoke-AutomationElement {
    param($Element)
    try {
        $Element.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    }
    catch {
        $Element.GetCurrentPattern([System.Windows.Automation.SelectionItemPattern]::Pattern).Select()
    }
}

# Names (and AutomationIds) of what the Settings window currently exposes, for
# failure messages - element names differ between Windows builds.
function Get-SettingsSeen {
    param($Root, [int]$Max = 120)
    $names = @($Root.FindAll([System.Windows.Automation.TreeScope]::Descendants, [System.Windows.Automation.Condition]::TrueCondition) |
               ForEach-Object {
                   $t = $_.Current.ControlType.ProgrammaticName -replace 'ControlType\.', ''
                   # One line each, and no network details (IP, MAC, DNS suffix) when Settings
                   # opened on a Network page.
                   $n = ("$($_.Current.Name)" -replace '\s+', ' ').Trim()
                   $n = $n -replace '\b\d{1,3}(\.\d{1,3}){3}\b', '<ip>' -replace '\b([0-9A-Fa-f]{2}[:-]){5}[0-9A-Fa-f]{2}\b', '<mac>'
                   $id = $_.Current.AutomationId
                   if ("$id" -like 'SystemSettings_Connections*' -or "$id" -like 'SystemSettings_Network*') { $n = ''; $id = '' }
                   if ($n -or $id) { if ($id) { "$t '$n' [$id]" } else { "$t '$n'" } }
               } |
               Select-Object -Unique -First $Max)
    return ($names -join '; ')
}

# The "Folders" row on Personalization > Start: a group (AutomationId below) holding
# the clickable button. The button's own name varies between builds (plain
# "Folders", "Folders <description>", or none), so match the group by id or name
# and return whichever of the row / its button can be invoked.
function Find-StartFoldersRow {
    param($Root)
    $descendants = [System.Windows.Automation.TreeScope]::Descendants
    $isInvokable = [System.Windows.Automation.AutomationElement]::IsInvokePatternAvailableProperty
    $rows = @($Root.FindAll($descendants, [System.Windows.Automation.Condition]::TrueCondition) |
              Where-Object { $_.Current.AutomationId -eq 'SystemSettings_Start_LinkToPlacesPage_ButtonEntityItem' -or
                             $_.Current.Name -eq 'Folders' -or $_.Current.Name -like 'Folders *' })
    foreach ($row in $rows) {
        if ($row.GetCurrentPropertyValue($isInvokable)) { return $row }
        $inner = $row.FindFirst($descendants, (New-Object System.Windows.Automation.PropertyCondition($isInvokable, $true)))
        if ($inner) { return $inner }
    }
    return $null
}

# Scroll every vertically scrollable region to its end. Rows below the fold may
# not exist in the automation tree until they have been scrolled towards.
function Move-SettingsPageToEnd {
    param($Root)
    $scrollable = [System.Windows.Automation.AutomationElement]::IsScrollPatternAvailableProperty
    $regions = $Root.FindAll([System.Windows.Automation.TreeScope]::Descendants, (New-Object System.Windows.Automation.PropertyCondition($scrollable, $true)))
    foreach ($region in $regions) {
        try {
            $sp = $region.GetCurrentPattern([System.Windows.Automation.ScrollPattern]::Pattern)
            if ($sp.Current.VerticallyScrollable) { $sp.SetScrollPercent([System.Windows.Automation.ScrollPattern]::NoScroll, 100) }
        } catch { }
    }
}

$startFoldersRoot = $null
$foldersPageOpened = $false
try {
    # ms-settings: URI activation (Start-Process 'ms-settings:...') is
    # intercepted by the Teams Rooms shell on this hardware - confirmed
    # on-device: even right-click desktop > Display settings, which also
    # fires via ms-settings:, shows the same brief purple Teams splash
    # instead of opening Settings. Opening Settings from the Start menu
    # (like a human has to on this image) avoids the URI entirely.
    # Two tries: on a test MTR (first run after the run-order change) the
    # Settings window did not open once. Esc closes a Start menu left open, then 3 s.
    for ($try = 1; $try -le 2 -and -not $startFoldersRoot; $try++) {
        if ($try -gt 1) {
            Write-Host "  Settings window did not open - trying again" -ForegroundColor Yellow
            [System.Windows.Forms.SendKeys]::SendWait('{ESC}')
            Start-Sleep -Seconds 3
        }
        [System.Windows.Forms.SendKeys]::SendWait('^{ESC}')
        Start-Sleep -Milliseconds 500
        [System.Windows.Forms.SendKeys]::SendWait('Settings')
        Start-Sleep -Milliseconds 500
        [System.Windows.Forms.SendKeys]::SendWait('~')

        for ($i = 0; $i -lt 40 -and -not $startFoldersRoot; $i++) {
            Start-Sleep -Milliseconds 500
            $startFoldersRoot = Get-SettingsWindow
        }
        if ($startFoldersRoot -and $try -gt 1) { Add-Result 'Settings window' "opened on try $try" 'OK' 'did not open on the first try' }
    }
    if (-not $startFoldersRoot) { throw "Settings window did not appear (2 tries)" }

    # On some builds (seen on Windows 11 23H2) Settings opens in a window narrow
    # enough that the left nav collapses into an "Open Navigation" button and
    # Personalization is not in the tree at all. Maximise it first so the nav is
    # expanded; if it is still collapsed, open it below.
    try { $startFoldersRoot.GetCurrentPattern([System.Windows.Automation.WindowPattern]::Pattern).SetWindowVisualState([System.Windows.Automation.WindowVisualState]::Maximized) } catch { }
    Start-Sleep -Milliseconds 800

    # Click through Personalization -> Start by hand, since the ms-settings:
    # deep link that would have jumped straight there is exactly what's
    # being intercepted. The item reads "Personalisation" when the Windows
    # display language is English (United Kingdom) or English (Australia).
    $personalizationCond = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)),
        (New-Object System.Windows.Automation.OrCondition(
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Personalization')),
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Personalisation'))
        ))
    )
    $personalizationItem = $null
    for ($i = 0; $i -lt 20 -and -not $personalizationItem; $i++) {
        Start-Sleep -Milliseconds 500
        $personalizationItem = $startFoldersRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $personalizationCond)
    }
    if (-not $personalizationItem) {
        $navCond = New-Object System.Windows.Automation.AndCondition(
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::Button)),
            (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Open Navigation'))
        )
        # The button reads "Open Navigation" only while the pane is closed, so if
        # the pane shut again (or the click didn't take) it is found and clicked again.
        for ($attempt = 0; $attempt -lt 3 -and -not $personalizationItem; $attempt++) {
            $navButton = $startFoldersRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $navCond)
            if ($navButton) { Invoke-AutomationElement $navButton }
            for ($i = 0; $i -lt 6 -and -not $personalizationItem; $i++) {
                Start-Sleep -Milliseconds 500
                $personalizationItem = $startFoldersRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $personalizationCond)
            }
        }
    }
    if (-not $personalizationItem) {
        throw "Could not find Personalization in the Settings nav. Settings showed: $(Get-SettingsSeen $startFoldersRoot)"
    }
    $startItemCond = New-Object System.Windows.Automation.AndCondition(
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::ControlTypeProperty, [System.Windows.Automation.ControlType]::ListItem)),
        (New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::NameProperty, 'Start'))
    )
    # On a slow-loading page (seen on 24H2 with the Ethernet page open) the first
    # click can be swallowed, so click again if Start has not appeared.
    $startItem = $null
    for ($attempt = 0; $attempt -lt 3 -and -not $startItem; $attempt++) {
        Invoke-AutomationElement $personalizationItem
        for ($i = 0; $i -lt 10 -and -not $startItem; $i++) {
            Start-Sleep -Milliseconds 500
            $startItem = $startFoldersRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $startItemCond)
        }
    }
    if (-not $startItem) { throw "Could not find Start in the Personalization list. Settings showed: $(Get-SettingsSeen $startFoldersRoot)" }
    Invoke-AutomationElement $startItem
    Start-Sleep -Milliseconds 500

    $foldersRow = $null
    for ($i = 0; $i -lt 20 -and -not $foldersRow; $i++) {
        Start-Sleep -Milliseconds 500
        $foldersRow = Find-StartFoldersRow $startFoldersRoot
        if (-not $foldersRow -and $i -eq 4) { Move-SettingsPageToEnd $startFoldersRoot }
    }
    if (-not $foldersRow) { throw "Could not find the Folders row on the Start page. Settings showed: $(Get-SettingsSeen $startFoldersRoot)" }
    $foldersRow.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke()
    $foldersPageOpened = $true
    Start-Sleep -Seconds 1
}
catch {
    Write-Host ("  {0,-42} = FAILED: {1}" -f 'Start Folders page', $_.Exception.Message) -ForegroundColor Red
    Add-Result 'Start Folders page' 'navigate' 'FAILED' $_.Exception.Message
}

$seenReported = $false
foreach ($name in $StartFolderIds.Keys) {
    if (-not $startFoldersRoot) {
        Add-Result "Start folder: $name" 'on' 'FAILED' 'Settings navigation failed'
        continue
    }
    try {
        $cond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, $StartFolderIds[$name])
        $toggle = $startFoldersRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $cond)
        if (-not $toggle) {
            $why = "toggle not found (AutomationId=$($StartFolderIds[$name]))"
            if ($foldersPageOpened -and -not $seenReported) {
                $why += ". Settings showed: $(Get-SettingsSeen $startFoldersRoot)"
                $seenReported = $true
            }
            throw $why
        }

        $pattern = $toggle.GetCurrentPattern([System.Windows.Automation.TogglePattern]::Pattern)
        if ($pattern.Current.ToggleState -eq [System.Windows.Automation.ToggleState]::On) {
            Write-Host ("  {0,-42} = already on" -f "Start folder: $name")
        } else {
            $pattern.Toggle()
            Write-Host ("  {0,-42} = turned on" -f "Start folder: $name")
        }
        Add-Result "Start folder: $name" 'on' 'OK' "AutomationId=$($StartFolderIds[$name])"
    }
    catch {
        Write-Host ("  {0,-42} = FAILED: {1}" -f "Start folder: $name", $_.Exception.Message) -ForegroundColor Red
        Add-Result "Start folder: $name" 'on' 'FAILED' $_.Exception.Message
    }
}

if ($startFoldersRoot) {
    try {
        $closeCond = New-Object System.Windows.Automation.PropertyCondition([System.Windows.Automation.AutomationElement]::AutomationIdProperty, 'Close')
        $closeBtn = $startFoldersRoot.FindFirst([System.Windows.Automation.TreeScope]::Descendants, $closeCond)
        if ($closeBtn) { $closeBtn.GetCurrentPattern([System.Windows.Automation.InvokePattern]::Pattern).Invoke() }
    } catch { }
}


# ---------------------------------------------------------------------------
# 4. PERSONALIZATION > TASKBAR
# ---------------------------------------------------------------------------
# Runs after the installs so the pins step can find Firefox's Start menu shortcut.
Write-Section 4 "Taskbar"

# --- Items ---
# Search: Hide   (0=Hide 1=Icon only 2=Search box 3=Icon+label)
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Search' 'SearchboxTaskbarMode' 0
Set-Reg $Advanced 'ShowTaskViewButton' 0      # Task view: Off

# Widgets. Neither registry route works on the MTR build - TaskbarDa is
# anti-tampered below the ACL layer and ignored by the shell, and
# SOFTWARE\Policies is locked to SYSTEM. Removing the package is what takes.
# The policy write is still attempted for hosts that are not locked down;
# failure is expected here, so it is recorded as SKIP rather than FAILED.
$dsh = 'HKLM:\SOFTWARE\Policies\Microsoft\Dsh'
try {
    if (-not (Test-Path $dsh)) { New-Item -Path $dsh -Force -ErrorAction Stop | Out-Null }
    New-ItemProperty -Path $dsh -Name 'AllowNewsAndInterests' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    Write-Host ("  {0,-42} = {1}" -f 'AllowNewsAndInterests (policy)', 0)
    Add-Result 'AllowNewsAndInterests (policy)' 0 'OK' $dsh
}
catch {
    Write-Host ("  {0,-42} = skipped (Policies locked to SYSTEM)" -f 'AllowNewsAndInterests (policy)') -ForegroundColor DarkGray
    Add-Result 'AllowNewsAndInterests (policy)' 0 'SKIP' "$dsh - expected on this build: $($_.Exception.Message)"
}

$widgets = @()
try { $widgets = @(Get-AppxPackage -AllUsers -Name 'MicrosoftWindows.Client.WebExperience' -ErrorAction Stop) } catch { }

if ($widgets.Count) {
    foreach ($w in $widgets) {
        try {
            Remove-AppxPackage -Package $w.PackageFullName -AllUsers -ErrorAction Stop
            Write-Host ("  {0,-42} = removed" -f 'Widgets (WebExperience)') -ForegroundColor Green
            Add-Result 'Widgets (WebExperience)' 'removed' 'OK' $w.PackageFullName
        }
        catch {
            Write-Host ("  {0,-42} = FAILED: {1}" -f 'Widgets (WebExperience)', $_.Exception.Message) -ForegroundColor Red
            Add-Result 'Widgets (WebExperience)' 'remove' 'FAILED' "$($w.PackageFullName) - $($_.Exception.Message)"
        }
    }
} else {
    Write-Host ("  {0,-42} = not installed" -f 'Widgets (WebExperience)')
    Add-Result 'Widgets (WebExperience)' 'not installed' 'OK' 'nothing to remove'
}

# Deprovision so a newly created profile does not get it back
try {
    $prov = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop |
              Where-Object DisplayName -like '*WebExperience*')
    foreach ($p in $prov) {
        Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction Stop | Out-Null
        Write-Host ("  {0,-42} = deprovisioned" -f 'Widgets (provisioned)') -ForegroundColor Green
        Add-Result 'Widgets (provisioned)' 'deprovisioned' 'OK' $p.PackageName
    }
    if (-not $prov.Count) {
        Write-Host ("  {0,-42} = not provisioned" -f 'Widgets (provisioned)')
        Add-Result 'Widgets (provisioned)' 'not provisioned' 'OK' 'nothing to remove'
    }
}
catch {
    Write-Host ("  {0,-42} = FAILED: {1}" -f 'Widgets (provisioned)', $_.Exception.Message) -ForegroundColor Red
    Add-Result 'Widgets (provisioned)' 'deprovision' 'FAILED' $_.Exception.Message
}

# --- System tray icons ---
Set-Reg 'HKCU:\Software\Microsoft\Input\Settings' 'EnableExpressiveInputShellHotkey' 0   # Emoji and more: Never
Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\PenWorkspace' 'PenWorkspaceButtonDesiredVisibility' 0
Set-Reg $Advanced 'TaskbarVirtualTouchpadVisibility' 0

# Show every registered tray icon rather than hiding them in the overflow menu
$notify = 'HKCU:\Control Panel\NotifyIconSettings'
if (Test-Path $notify) {
    $icons = Get-ChildItem $notify
    $icons | ForEach-Object {
        New-ItemProperty -Path $_.PSPath -Name 'IsPromoted' -Value 1 -PropertyType DWord -Force | Out-Null
    }
    Write-Host "  promoted $($icons.Count) tray icons to always-visible"
    Add-Result 'Tray icons promoted' $icons.Count 'OK' (($icons.Name | Split-Path -Leaf) -join ', ')
}

# --- Behaviours ---
Set-Reg $Advanced 'TaskbarAl'          0   # Alignment: Left
Set-Reg $Advanced 'TaskbarBadges'      0   # Badges on taskbar apps
Set-Reg $Advanced 'TaskbarFlashing'    0   # Flashing on taskbar apps
Set-Reg $Advanced 'MMTaskbarEnabled'   0   # Taskbar on all displays
Set-Reg $Advanced 'TaskbarSn'          0   # Share any window from taskbar
Set-Reg $Advanced 'TaskbarSd'          0   # Far corner shows desktop
Set-Reg $Advanced 'TaskbarGlomLevel'   0   # Combine buttons + hide labels: Always
Set-Reg $Advanced 'MMTaskbarGlomLevel' 0   # ...on other taskbars: Always
Set-Reg $Advanced 'TaskbarSi'          1   # Smaller buttons: When taskbar is full

# Auto-hide lives in a binary blob, bit 0x01 of byte 8
$stuck = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\StuckRects3'
if (Test-Path $stuck) {
    $bytes = (Get-ItemProperty -Path $stuck -Name Settings).Settings
    $bytes[8] = $bytes[8] -band 0xFE
    Set-ItemProperty -Path $stuck -Name Settings -Value $bytes
    Write-Host "  Automatically hide the taskbar              = off"
    Add-Result 'Automatically hide the taskbar' 'off' 'OK' "$stuck (Settings byte 8, bit 0x01)"
}

# --- Pins ---
# Only these, in this order, with every default pin cleared: File Explorer, the
# MTR management console, Settings, Firefox, Yealink Room Connect (Yealink
# hardware only) and Logitech Sync - the last three only if installed. Set with a
# taskbar layout file plus the per-user "Start Layout" policy (User Configuration
# > Administrative Templates > Start Menu and Taskbar), so it applies to the
# account running this (Admin). The Explorer restart at the end of Cleanup applies it,
# and it applies again at any sign-in after the file changes. A pin whose shortcut
# is missing when it is applied is not shown.
$pinEntries = @()

function Add-PinApp {
    param($Name, $Entry, $Detail)
    $script:pinEntries += $Entry
    Write-Host ("  {0,-42} = after Explorer restart" -f "Taskbar pin: $Name")
    Add-Result "Taskbar pin: $Name" 'after Explorer restart' 'OK' $Detail
}

function Add-PinShortcut {
    param($Name, $LnkPath)
    $p = $LnkPath.Replace($env:ALLUSERSPROFILE, '%ALLUSERSPROFILE%').Replace($env:APPDATA, '%APPDATA%').Replace($env:USERPROFILE, '%USERPROFILE%')
    Add-PinApp $Name ('<taskbar:DesktopApp DesktopApplicationLinkPath="' + [Security.SecurityElement]::Escape($p) + '"/>') $LnkPath
}

# First top-level Start menu shortcut (all-users, then Admin) the filter accepts.
$pinShell = New-Object -ComObject WScript.Shell
function Find-StartMenuLink {
    param([scriptblock]$Filter)
    foreach ($programs in @((Join-Path $env:ALLUSERSPROFILE 'Microsoft\Windows\Start Menu\Programs'), (Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs'))) {
        $hit = Get-ChildItem -Path $programs -Filter '*.lnk' -Recurse -ErrorAction SilentlyContinue | Where-Object {
            $sc = $pinShell.CreateShortcut($_.FullName)
            & $Filter $_ $sc
        } | Select-Object -First 1
        if ($hit) { return $hit }
    }
    return $null
}

Add-PinApp 'File Explorer' '<taskbar:DesktopApp DesktopApplicationID="Microsoft.Windows.Explorer"/>' 'Microsoft.Windows.Explorer'

if ($mmcLnkPath -and (Test-Path $mmcLnkPath)) {
    Add-PinShortcut 'MTR console' $mmcLnkPath
} else {
    Write-Host ("  {0,-42} = no shortcut" -f 'Taskbar pin: MTR console')
    Add-Result 'Taskbar pin: MTR console' 'no shortcut' 'SKIP' 'MMC Desktop shortcut was not created'
}

Add-PinApp 'Settings' '<taskbar:UWA AppUserModelID="windows.immersivecontrolpanel_cw5n1h2txyewy!microsoft.windows.immersivecontrolpanel"/>' 'windows.immersivecontrolpanel'

$firefoxLink = Find-StartMenuLink { param($file, $sc) $sc.TargetPath -like '*\firefox.exe' -and -not $sc.Arguments }
if ($firefoxLink) { Add-PinShortcut 'Firefox' $firefoxLink.FullName }
else {
    Write-Host ("  {0,-42} = not installed" -f 'Taskbar pin: Firefox')
    Add-Result 'Taskbar pin: Firefox' 'not installed' 'SKIP' $(if ($doFirefox) { 'no Firefox Start menu shortcut found' } else { 'unticked in the software prompt' })
}

if ($maker -like '*Yealink*') {
    $rcExe  = Join-Path $env:ProgramFiles 'Yealink Room Connect\bin\Yealink Room Connect.exe'
    $rcLink = Find-StartMenuLink { param($file, $sc) $sc.TargetPath -eq $rcExe }
    if (-not $rcLink -and (Test-Path -LiteralPath $rcExe)) {
        # Installed but no Start menu shortcut: make one so there is a .lnk to pin.
        $rcPath = Join-Path $env:ALLUSERSPROFILE 'Microsoft\Windows\Start Menu\Programs\Yealink Room Connect.lnk'
        $rcSc = $pinShell.CreateShortcut($rcPath)
        $rcSc.TargetPath = $rcExe
        $rcSc.WorkingDirectory = Split-Path $rcExe
        $rcSc.Save()
        $rcLink = Get-Item -LiteralPath $rcPath
    }
    if ($rcLink) { Add-PinShortcut 'Yealink Room Connect' $rcLink.FullName }
    else {
        Write-Host ("  {0,-42} = not installed" -f 'Taskbar pin: Yealink Room Connect')
        Add-Result 'Taskbar pin: Yealink Room Connect' 'not installed' 'SKIP' "not found: $rcExe"
    }
}

$syncExe  = Join-Path ${env:ProgramFiles(x86)} 'Logitech\LogiSync\frontend\Sync.exe'
$syncLink = Find-StartMenuLink { param($file, $sc) $sc.TargetPath -eq $syncExe }
if (-not $syncLink -and (Test-Path -LiteralPath $syncExe)) {
    # Installed but no Start menu shortcut: make one so there is a .lnk to pin.
    $syncPath = Join-Path $env:ALLUSERSPROFILE 'Microsoft\Windows\Start Menu\Programs\Logi Sync.lnk'
    $syncSc = $pinShell.CreateShortcut($syncPath)
    $syncSc.TargetPath = $syncExe
    $syncSc.WorkingDirectory = Split-Path $syncExe
    $syncSc.Save()
    $syncLink = Get-Item -LiteralPath $syncPath
}
if ($syncLink) { Add-PinShortcut 'Logitech Sync' $syncLink.FullName }
else {
    Write-Host ("  {0,-42} = not installed" -f 'Taskbar pin: Logitech Sync')
    Add-Result 'Taskbar pin: Logitech Sync' 'not installed' 'SKIP' $(if ($doLogi) { "not found: $syncExe" } else { 'unticked in the software prompt' })
}
$layoutXml = @"
<?xml version="1.0" encoding="utf-8"?>
<LayoutModificationTemplate
    xmlns="http://schemas.microsoft.com/Start/2014/LayoutModification"
    xmlns:defaultlayout="http://schemas.microsoft.com/Start/2014/FullDefaultLayout"
    xmlns:start="http://schemas.microsoft.com/Start/2014/StartLayout"
    xmlns:taskbar="http://schemas.microsoft.com/Start/2014/TaskbarLayout"
    Version="1">
  <CustomTaskbarLayoutCollection PinListPlacement="Replace">
    <defaultlayout:TaskbarLayout>
      <taskbar:TaskbarPinList>
        $($pinEntries -join "`r`n        ")
      </taskbar:TaskbarPinList>
    </defaultlayout:TaskbarLayout>
  </CustomTaskbarLayoutCollection>
</LayoutModificationTemplate>
"@

# Left untouched when the content is unchanged, so a re-run does not make the
# file look newer and re-apply the pins at the next Explorer start.
$layoutFile = Join-Path $env:ProgramData 'MTR-Setup\TaskbarLayout.xml'
try {
    $layoutDir = Split-Path $layoutFile
    if (-not (Test-Path $layoutDir)) { New-Item -Path $layoutDir -ItemType Directory -Force -ErrorAction Stop | Out-Null }
    $current = if (Test-Path $layoutFile) { [IO.File]::ReadAllText($layoutFile) } else { $null }
    if ($current -ceq $layoutXml) {
        Write-Host ("  {0,-42} = unchanged" -f 'Taskbar layout file')
        Add-Result 'Taskbar layout file' 'unchanged' 'OK' $layoutFile
    } else {
        [IO.File]::WriteAllText($layoutFile, $layoutXml, (New-Object System.Text.UTF8Encoding($true)))
        Write-Host ("  {0,-42} = written" -f 'Taskbar layout file')
        Add-Result 'Taskbar layout file' 'written' 'OK' $layoutFile
    }

    $explorerPolicy = 'HKCU:\Software\Policies\Microsoft\Windows\Explorer'
    Set-Reg $explorerPolicy 'StartLayoutFile'   $layoutFile 'ExpandString'
    Set-Reg $explorerPolicy 'LockedStartLayout' 1
    $script:TaskbarPinsSet = $true
}
catch {
    Write-Host ("  {0,-42} = FAILED: {1}" -f 'Taskbar layout file', $_.Exception.Message) -ForegroundColor Red
    Add-Result 'Taskbar layout file' 'write' 'FAILED' $_.Exception.Message
}


# ---------------------------------------------------------------------------
# 5. FILE EXPLORER
# ---------------------------------------------------------------------------
Write-Section 5 "File Explorer"

Set-Reg $Advanced 'HideFileExt' 0   # show file name extensions

# Group by (None) in Downloads. Windows groups that folder by date modified; every
# other folder type already starts with no grouping. The default for the Downloads
# folder type is set first, then each view Explorer has already saved for a
# Downloads folder has its grouping cleared. Explorer reads the views when a
# window opens, so this shows in windows opened after the run.
$bagsRoot       = 'HKCU:\Software\Classes\Local Settings\Software\Microsoft\Windows\Shell\Bags'
$downloadsType  = '{885a186e-a440-4ada-812b-db871b942259}'
Set-Reg "$bagsRoot\AllFolders\Shell\$downloadsType" 'GroupView' 0
$savedViews = @()
if (Test-Path -LiteralPath $bagsRoot) {
    $savedViews = @(Get-ChildItem -LiteralPath $bagsRoot -ErrorAction SilentlyContinue | Where-Object { $_.PSChildName -ne 'AllFolders' } |
                    ForEach-Object { Get-ChildItem -LiteralPath (Join-Path $_.PSPath 'Shell') -ErrorAction SilentlyContinue } |
                    Where-Object { $_.PSChildName -eq $downloadsType -or (Get-ItemProperty -LiteralPath $_.PSPath -ErrorAction SilentlyContinue).SniffedFolderType -eq 'Downloads' })
}
$viewsFailed = 0
foreach ($view in $savedViews) {
    try {
        foreach ($name in 'GroupByKey:FMTID', 'GroupByKey:PID', 'GroupByDirection') { Remove-ItemProperty -LiteralPath $view.PSPath -Name $name -ErrorAction SilentlyContinue }
        New-ItemProperty -LiteralPath $view.PSPath -Name 'GroupView' -Value 0 -PropertyType DWord -Force -ErrorAction Stop | Out-Null
    }
    catch { $viewsFailed++ }
}
Write-Host ("  {0,-42} = {1} cleared" -f 'Downloads saved views', ($savedViews.Count - $viewsFailed))
if ($viewsFailed) { Add-Result 'Downloads saved views' "$($savedViews.Count - $viewsFailed) of $($savedViews.Count) cleared" 'FAILED' "$viewsFailed view(s) could not be written" }
else              { Add-Result 'Downloads saved views' "$($savedViews.Count) cleared" 'OK' 'Group by (None)' }


# ---------------------------------------------------------------------------
# 6. AUDIO
# ---------------------------------------------------------------------------
# Same as doing it by hand in mmsys.cpl: the Echo Cancelling Speakerphone
# (a QSYS DSP, Extron DSP USB interface or Logitech Rally System, whatever the room
# has) is the only output, renamed Room Audio Output, volume 60 and the default
# playback device. The inputs are cut down to that device (renamed Room Mics, volume 100,
# default communications device) and the content capture input (volume 100, default
# device). Endpoint state, names and volume are machine-wide; the default devices
# are per user, so they are set for the account running this (Admin).
# Nothing is changed when no Echo Cancelling Speakerphone is found, so a room is
# never left with no audio. The Windows audio API has no cmdlets for this, hence the
# small interop class.
Write-Section 6 "Audio"

$audioSource = @'
using System;
using System.Collections.Generic;
using System.Runtime.InteropServices;

public class MtrAudioEndpoint
{
    public string Id;
    public string Flow;
    public int State;
    public string FriendlyName;
    public string Desc;
    public string Adapter;
}

public static class MtrAudio
{
    [StructLayout(LayoutKind.Sequential)]
    struct PropertyKey { public Guid fmtid; public int pid; }

    [StructLayout(LayoutKind.Explicit)]
    struct PropVariant
    {
        [FieldOffset(0)] public ushort vt;
        [FieldOffset(8)] public IntPtr p1;
        [FieldOffset(16)] public IntPtr p2;
    }

    [DllImport("ole32.dll")]
    static extern int PropVariantClear(ref PropVariant pv);

    [ComImport, Guid("886d8eeb-8cf2-4446-8d02-cdba1dbdcf99"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPropertyStore
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int GetAt(uint index, out PropertyKey key);
        [PreserveSig] int GetValue(ref PropertyKey key, out PropVariant value);
        [PreserveSig] int SetValue(ref PropertyKey key, ref PropVariant value);
        [PreserveSig] int Commit();
    }

    [ComImport, Guid("D666063F-1587-4E43-81F1-B948E807363F"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDevice
    {
        [PreserveSig] int Activate(ref Guid iid, int clsCtx, IntPtr activationParams, [MarshalAs(UnmanagedType.IUnknown)] out object iface);
        [PreserveSig] int OpenPropertyStore(int access, out IPropertyStore store);
        [PreserveSig] int GetId([MarshalAs(UnmanagedType.LPWStr)] out string id);
        [PreserveSig] int GetState(out int state);
    }

    [ComImport, Guid("0BD7A1BE-7A1A-44DB-8397-CC5392387B5E"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceCollection
    {
        [PreserveSig] int GetCount(out uint count);
        [PreserveSig] int Item(uint index, out IMMDevice device);
    }

    [ComImport, Guid("A95664D2-9614-4F35-A746-DE8DB63617E6"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IMMDeviceEnumerator
    {
        [PreserveSig] int EnumAudioEndpoints(int dataFlow, int stateMask, out IMMDeviceCollection devices);
        [PreserveSig] int GetDefaultAudioEndpoint(int dataFlow, int role, out IMMDevice device);
        [PreserveSig] int GetDevice([MarshalAs(UnmanagedType.LPWStr)] string id, out IMMDevice device);
    }

    [ComImport, Guid("BCDE0395-E52F-467C-8E3D-C4579291692E")]
    class MMDeviceEnumeratorClass { }

    [ComImport, Guid("5CDF2C82-841E-4546-9722-0CF74078229A"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IAudioEndpointVolume
    {
        [PreserveSig] int RegisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int UnregisterControlChangeNotify(IntPtr notify);
        [PreserveSig] int GetChannelCount(out uint count);
        [PreserveSig] int SetMasterVolumeLevel(float levelDb, ref Guid eventContext);
        [PreserveSig] int SetMasterVolumeLevelScalar(float level, ref Guid eventContext);
        [PreserveSig] int GetMasterVolumeLevel(out float levelDb);
        [PreserveSig] int GetMasterVolumeLevelScalar(out float level);
    }

    [ComImport, Guid("F8679F50-850A-41CF-9C72-430F290290C8"), InterfaceType(ComInterfaceType.InterfaceIsIUnknown)]
    interface IPolicyConfig
    {
        [PreserveSig] int GetMixFormat([MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr format);
        [PreserveSig] int GetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string name, int isDefault, IntPtr format);
        [PreserveSig] int ResetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string name);
        [PreserveSig] int SetDeviceFormat([MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr endpointFormat, IntPtr mixFormat);
        [PreserveSig] int GetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string name, int isDefault, IntPtr defaultPeriod, IntPtr minimumPeriod);
        [PreserveSig] int SetProcessingPeriod([MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr period);
        [PreserveSig] int GetShareMode([MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr mode);
        [PreserveSig] int SetShareMode([MarshalAs(UnmanagedType.LPWStr)] string name, IntPtr mode);
        [PreserveSig] int GetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string name, int fx, ref PropertyKey key, IntPtr value);
        [PreserveSig] int SetPropertyValue([MarshalAs(UnmanagedType.LPWStr)] string name, int fx, ref PropertyKey key, IntPtr value);
        [PreserveSig] int SetDefaultEndpoint([MarshalAs(UnmanagedType.LPWStr)] string name, int role);
        [PreserveSig] int SetEndpointVisibility([MarshalAs(UnmanagedType.LPWStr)] string name, int visible);
    }

    [ComImport, Guid("870af99c-171d-4f9e-af0d-e63df40c2bc9")]
    class PolicyConfigClientClass { }

    static readonly Guid FmtDevice = new Guid("a45c254e-df1c-4efd-8020-67d146a850e0");
    static readonly Guid FmtInterface = new Guid("b3f8fa53-0004-438e-9003-51a46e139bfc");
    static readonly Guid IidEndpointVolume = new Guid("5CDF2C82-841E-4546-9722-0CF74078229A");

    static string ReadString(IPropertyStore store, Guid fmtid, int pid)
    {
        PropertyKey key = new PropertyKey();
        key.fmtid = fmtid;
        key.pid = pid;
        PropVariant v;
        if (store.GetValue(ref key, out v) != 0) return "";
        string s = (v.vt == 31 && v.p1 != IntPtr.Zero) ? Marshal.PtrToStringUni(v.p1) : "";
        PropVariantClear(ref v);
        return s;
    }

    static IMMDevice Open(string id)
    {
        IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumeratorClass();
        IMMDevice dev;
        int hr = en.GetDevice(id, out dev);
        if (hr != 0) throw new COMException("GetDevice", hr);
        return dev;
    }

    // Active, disabled and unplugged endpoints of one flow (0 = playback, 1 = recording).
    public static List<MtrAudioEndpoint> GetEndpoints(int flow)
    {
        List<MtrAudioEndpoint> list = new List<MtrAudioEndpoint>();
        IMMDeviceEnumerator en = (IMMDeviceEnumerator)new MMDeviceEnumeratorClass();
        IMMDeviceCollection col;
        int hr = en.EnumAudioEndpoints(flow, 11, out col);
        if (hr != 0) throw new COMException("EnumAudioEndpoints", hr);
        uint count;
        col.GetCount(out count);
        for (uint i = 0; i < count; i++)
        {
            IMMDevice dev;
            if (col.Item(i, out dev) != 0) continue;
            MtrAudioEndpoint ep = new MtrAudioEndpoint();
            dev.GetId(out ep.Id);
            dev.GetState(out ep.State);
            ep.Flow = flow == 0 ? "Render" : "Capture";
            IPropertyStore store;
            if (dev.OpenPropertyStore(0, out store) == 0)
            {
                ep.FriendlyName = ReadString(store, FmtDevice, 14);
                ep.Desc = ReadString(store, FmtDevice, 2);
                ep.Adapter = ReadString(store, FmtInterface, 6);
            }
            list.Add(ep);
        }
        return list;
    }

    public static int SetVisible(string id, bool visible)
    {
        IPolicyConfig pc = (IPolicyConfig)new PolicyConfigClientClass();
        return pc.SetEndpointVisibility(id, visible ? 1 : 0);
    }

    // role: 0 = default device (console), 1 = multimedia, 2 = communications
    public static int SetDefault(string id, int role)
    {
        IPolicyConfig pc = (IPolicyConfig)new PolicyConfigClientClass();
        return pc.SetDefaultEndpoint(id, role);
    }

    public static int SetVolume(string id, float scalar)
    {
        IMMDevice dev = Open(id);
        Guid iid = IidEndpointVolume;
        object o;
        int hr = dev.Activate(ref iid, 23, IntPtr.Zero, out o);
        if (hr != 0) return hr;
        Guid ctx = Guid.Empty;
        return ((IAudioEndpointVolume)o).SetMasterVolumeLevelScalar(scalar, ref ctx);
    }

    public static float GetVolume(string id)
    {
        IMMDevice dev = Open(id);
        Guid iid = IidEndpointVolume;
        object o;
        if (dev.Activate(ref iid, 23, IntPtr.Zero, out o) != 0) return -1f;
        float level;
        if (((IAudioEndpointVolume)o).GetMasterVolumeLevelScalar(out level) != 0) return -1f;
        return level;
    }

    // Writes the endpoint name shown in Sound settings (PKEY_Device_DeviceDesc).
    public static int Rename(string id, string name)
    {
        IMMDevice dev = Open(id);
        IPropertyStore store;
        int hr = dev.OpenPropertyStore(2, out store);
        if (hr != 0) return hr;
        PropertyKey key = new PropertyKey();
        key.fmtid = FmtDevice;
        key.pid = 2;
        PropVariant v = new PropVariant();
        v.vt = 31;
        v.p1 = Marshal.StringToCoTaskMemUni(name);
        hr = store.SetValue(ref key, ref v);
        if (hr == 0) hr = store.Commit();
        PropVariantClear(ref v);
        return hr;
    }
}
'@

function Get-AudioEndpoint {
    param([int]$Flow, [string[]]$Pattern)
    @([MtrAudio]::GetEndpoints($Flow) | Where-Object {
        $ep = $_
        @($Pattern | Where-Object { $ep.Desc -like $_ -or $ep.FriendlyName -like $_ }).Count
    }) | Sort-Object State
}

function Format-Hr { param([int]$Hr) '0x{0:X8}' -f $Hr }

try {
    Add-Type -TypeDefinition $audioSource -ErrorAction Stop
    $audioReady = $true
}
catch {
    $audioReady = $false
    Write-Host "  Audio API                                  = FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Add-Result 'Audio API' 'load' 'FAILED' $_.Exception.Message
}

if ($audioReady) {
    try {
        # The device names come from config\audio.psd1. A re-run finds the devices under
        # the names given on the first run.
        $outPatterns     = @($audioNames.Output)  + 'Room Audio Output*'
        $inPatterns      = @($audioNames.Input)   + 'Room Mics*'
        $contentPatterns = @($audioNames.Content) + 'Content Capture Input*'

        $outDevice = @(Get-AudioEndpoint 0 $outPatterns) | Select-Object -First 1
        $inDevice  = @(Get-AudioEndpoint 1 $inPatterns)  | Select-Object -First 1
        # Generic names (a device Windows only calls "USB Audio Device") are used only when
        # no device with one of the names above is there, so they never win over a real one.
        if (-not $outDevice -and -not $inDevice) {
            if ($audioNames.OutputFallback.Count) { $outDevice = @(Get-AudioEndpoint 0 $audioNames.OutputFallback) | Select-Object -First 1 }
            if ($audioNames.InputFallback.Count)  { $inDevice  = @(Get-AudioEndpoint 1 $audioNames.InputFallback)  | Select-Object -First 1 }
            if ($outDevice) { Add-Result 'Audio output match' $outDevice.FriendlyName 'OK' 'by a generic name (OutputFallback in config\audio.psd1)' }
            if ($inDevice)  { Add-Result 'Audio input match'  $inDevice.FriendlyName  'OK' 'by a generic name (InputFallback in config\audio.psd1)' }
        }
        # Some DSPs name their playback endpoint differently (for example just "DSP"), so
        # when only one side is found as the speakerphone, take the other side from the
        # same device.
        if (-not $outDevice -and $inDevice -and $inDevice.Adapter) {
            $outDevice = @([MtrAudio]::GetEndpoints(0) | Where-Object { $_.Adapter -eq $inDevice.Adapter } | Sort-Object State) | Select-Object -First 1
            if ($outDevice) { Add-Result 'Audio output match' $outDevice.FriendlyName 'OK' "paired with the speakerphone input by device: $($inDevice.Adapter)" }
        }
        if (-not $inDevice -and $outDevice -and $outDevice.Adapter) {
            $inDevice = @([MtrAudio]::GetEndpoints(1) | Where-Object { $_.Adapter -eq $outDevice.Adapter } | Sort-Object State) | Select-Object -First 1
            if ($inDevice) { Add-Result 'Audio input match' $inDevice.FriendlyName 'OK' "paired with the speakerphone output by device: $($outDevice.Adapter)" }
        }
        $content   = @(Get-AudioEndpoint 1 $contentPatterns | Where-Object { $_.Id -ne $inDevice.Id })

        if (-not $outDevice -and -not $inDevice) {
            Write-Host ("  {0,-42} = not found, audio left as it is" -f 'Echo Cancelling Speakerphone') -ForegroundColor DarkGray
            $audioSeen = @(@([MtrAudio]::GetEndpoints(0)) + @([MtrAudio]::GetEndpoints(1)) | Where-Object { $_.State -eq 1 } | ForEach-Object { $_.FriendlyName } | Select-Object -Unique) -join '; '
            Add-Result 'Audio devices' 'no Echo Cancelling Speakerphone' 'SKIP' "nothing changed - no device matches Output/Input in config\audio.psd1. Active devices: $audioSeen"
        }

        # --- Output: the speakerphone only ---
        if ($outDevice) {
            if ($outDevice.State -eq 2) {
                $hr = [MtrAudio]::SetVisible($outDevice.Id, $true)
                Add-Result 'Audio output enabled' $outDevice.FriendlyName $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "hr $(Format-Hr $hr)"
                Start-Sleep -Milliseconds 800
            }
            $hr = [MtrAudio]::Rename($outDevice.Id, 'Room Audio Output')
            Write-Host ("  {0,-42} = Room Audio Output" -f 'Output name')
            Add-Result 'Audio output name' 'Room Audio Output' $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "$($outDevice.Adapter) - hr $(Format-Hr $hr)"

            $hr = [MtrAudio]::SetVolume($outDevice.Id, [single]0.6)
            $now = [math]::Round([MtrAudio]::GetVolume($outDevice.Id) * 100)
            Write-Host ("  {0,-42} = {1}" -f 'Output volume', $now)
            Add-Result 'Audio output volume' "$now" $(if ($hr -eq 0 -and $now -eq 60) { 'OK' } else { 'FAILED' }) "wanted 60 - hr $(Format-Hr $hr)"

            foreach ($role in 0, 1, 2) { $hr = [MtrAudio]::SetDefault($outDevice.Id, $role); if ($hr -ne 0) { break } }
            Write-Host ("  {0,-42} = default" -f 'Output role')
            Add-Result 'Audio output default' 'default device' $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "hr $(Format-Hr $hr)"

            $others = @([MtrAudio]::GetEndpoints(0) | Where-Object { $_.Id -ne $outDevice.Id -and ($_.State -eq 1 -or $_.State -eq 8) })
            foreach ($o in $others) {
                $hr = [MtrAudio]::SetVisible($o.Id, $false)
                Write-Host ("  {0,-42} = disabled" -f "Output: $($o.FriendlyName)")
                Add-Result 'Audio output disabled' $o.FriendlyName $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "$($o.Adapter) - hr $(Format-Hr $hr)"
            }
            if (-not $others.Count) { Add-Result 'Audio output disabled' 'none to disable' 'OK' '' }
        }
        elseif ($inDevice) {
            Add-Result 'Audio output' 'no Echo Cancelling Speakerphone output' 'SKIP' 'outputs left as they are'
        }

        # --- Input: the speakerphone and the content capture only ---
        if ($inDevice) {
            if ($inDevice.State -eq 2) {
                $hr = [MtrAudio]::SetVisible($inDevice.Id, $true)
                Add-Result 'Audio input enabled' $inDevice.FriendlyName $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "hr $(Format-Hr $hr)"
                Start-Sleep -Milliseconds 800
            }
            $hr = [MtrAudio]::Rename($inDevice.Id, 'Room Mics')
            Write-Host ("  {0,-42} = Room Mics" -f 'Input name')
            Add-Result 'Audio input name' 'Room Mics' $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "$($inDevice.Adapter) - hr $(Format-Hr $hr)"

            $hr = [MtrAudio]::SetVolume($inDevice.Id, [single]1.0)
            $now = [math]::Round([MtrAudio]::GetVolume($inDevice.Id) * 100)
            Write-Host ("  {0,-42} = {1}" -f 'Room Mics volume', $now)
            Add-Result 'Audio input volume' "$now" $(if ($hr -eq 0 -and $now -eq 100) { 'OK' } else { 'FAILED' }) "wanted 100 - hr $(Format-Hr $hr)"

            $hr = [MtrAudio]::SetDefault($inDevice.Id, 2)
            Write-Host ("  {0,-42} = default communications" -f 'Room Mics role')
            Add-Result 'Audio input default' 'default communications device' $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "hr $(Format-Hr $hr)"

            $keep = @($inDevice.Id)
            if ($content.Count) {
                foreach ($c in $content) {
                    $keep += $c.Id
                    if ($c.State -eq 2) { [void][MtrAudio]::SetVisible($c.Id, $true); Start-Sleep -Milliseconds 800 }
                    $hr = [MtrAudio]::SetVolume($c.Id, [single]1.0)
                    $now = [math]::Round([MtrAudio]::GetVolume($c.Id) * 100)
                    Add-Result 'Audio content capture volume' "$now" $(if ($hr -eq 0 -and $now -eq 100) { 'OK' } else { 'FAILED' }) "$($c.FriendlyName) - wanted 100 - hr $(Format-Hr $hr)"
                }
                $hr = 0
                foreach ($role in 0, 1) { $hr = [MtrAudio]::SetDefault($content[0].Id, $role); if ($hr -ne 0) { break } }
                Write-Host ("  {0,-42} = default device" -f "Capture: $($content[0].FriendlyName)")
                Add-Result 'Audio content capture default' $content[0].FriendlyName $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "default device - hr $(Format-Hr $hr)"

                $hr = [MtrAudio]::Rename($content[0].Id, 'Content Capture Input')
                Write-Host ("  {0,-42} = Content Capture Input" -f 'Content capture name')
                Add-Result 'Audio content capture name' 'Content Capture Input' $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "$($content[0].Adapter) - hr $(Format-Hr $hr)"
            } else {
                Add-Result 'Audio content capture' 'not found' 'SKIP' "no input matching $($audioNames.Content -join ', ') (config\audio.psd1)"
            }

            $offIn = @([MtrAudio]::GetEndpoints(1) | Where-Object { $keep -notcontains $_.Id -and ($_.State -eq 1 -or $_.State -eq 8) })
            foreach ($o in $offIn) {
                $hr = [MtrAudio]::SetVisible($o.Id, $false)
                Write-Host ("  {0,-42} = disabled" -f "Input: $($o.FriendlyName)")
                Add-Result 'Audio input disabled' $o.FriendlyName $(if ($hr -eq 0) { 'OK' } else { 'FAILED' }) "$($o.Adapter) - hr $(Format-Hr $hr)"
            }
            if (-not $offIn.Count) { Add-Result 'Audio input disabled' 'none to disable' 'OK' '' }
        }
        elseif ($outDevice) {
            Add-Result 'Audio input' 'no Echo Cancelling Speakerphone input' 'SKIP' 'inputs left as they are'
        }
    }
    catch {
        Write-Host "  Audio                                      = FAILED: $($_.Exception.Message)" -ForegroundColor Red
        Add-Result 'Audio' 'configure' 'FAILED' $_.Exception.Message
    }
}


# ---------------------------------------------------------------------------
# 7. POWER
# ---------------------------------------------------------------------------
Write-Section 7 "Power"

$scheme = [regex]::Match((powercfg /getactivescheme), '[0-9a-fA-F-]{36}').Value
Write-Host "  Active scheme                              = $scheme"

# /change applies to the live scheme immediately
powercfg /change standby-timeout-ac   0
powercfg /change standby-timeout-dc   0
powercfg /change hibernate-timeout-ac 0
powercfg /change hibernate-timeout-dc 0
powercfg /change monitor-timeout-ac   $DisplayTimeoutMinutes
powercfg /change monitor-timeout-dc   $DisplayTimeoutMinutes

Write-Host "  Sleep / hibernate                          = never"
$displayOffText = if ($DisplayTimeoutMinutes -eq 0) { 'never' } else { "$DisplayTimeoutMinutes min" }
Write-Host "  Display off after                          = $displayOffText"
Add-Result 'Sleep (standby)'   'never'          'OK' "scheme $scheme"
Add-Result 'Hibernate'         'never'          'OK' "scheme $scheme"
Add-Result 'Display off after' $displayOffText  'OK' "scheme $scheme"

Set-PowerValue $scheme 'USB selective suspend'      '2a737441-1930-4402-8d77-b2bebba308a3' '48e6b7a6-50f5-4782-a5d4-53bb8f07e226' 0
Set-PowerValue $scheme 'Hybrid sleep'               '238c9fa8-0aad-41ed-83f4-97be242c8f20' '94ac6d29-73ce-41a6-809f-6363ba21b47e' 0
Set-PowerValue $scheme 'PCIe link state power mgmt' '501a4d13-42af-4429-9fd1-a8218c268e20' 'ee12f906-d277-404b-b6da-e5fa1a576df5' 0
Set-PowerValue $scheme 'Unattended sleep timeout'   '238c9fa8-0aad-41ed-83f4-97be242c8f20' '7bc4a2f9-d8fc-4469-b07b-33eb785aaca0' 0

# Required - without this the Set-PowerValue writes above never reach the
# running system.
& powercfg /setactive $scheme | Out-Null
if ($LASTEXITCODE -eq 0) {
    Write-Host "  Scheme re-activated                        = yes"
    Add-Result 'Power scheme activated' 'yes' 'OK' $scheme
} else {
    Write-Host "  Scheme re-activated                        = FAILED" -ForegroundColor Red
    Add-Result 'Power scheme activated' 'no' 'FAILED' "powercfg /setactive $scheme returned $LASTEXITCODE"
}

# Let the Tap's sensors wake the NUC. Not every NUC has both devices. powercfg
# lists a device with an instance suffix when there is more than one of that
# name (e.g. "HID-compliant touch screen (001)") and only accepts that full name.
$wakeProgrammable = @(& powercfg /devicequery wake_programmable 2>&1 | ForEach-Object { "$_".Trim() } | Where-Object { $_ })
foreach ($want in @('HID Human Presence Sensor', 'HID-compliant touch screen')) {
    $names = @($wakeProgrammable | Where-Object { $_ -eq $want -or $_ -like "$want (*)" })
    if (-not $names.Count) {
        Write-Host ("  {0,-42} = not present" -f $want) -ForegroundColor DarkGray
        Add-Result "Wake: $want" 'not present' 'SKIP' 'not in the wake-programmable device list'
        continue
    }
    foreach ($dev in $names) {
        $out = & powercfg /deviceenablewake $dev 2>&1 | ForEach-Object { "$_" }
        if ($LASTEXITCODE -eq 0) {
            Write-Host ("  {0,-42} = wake enabled" -f $dev)
            Add-Result "Wake: $dev" 'enabled' 'OK' ''
        } else {
            Write-Host ("  {0,-42} = FAILED" -f $dev) -ForegroundColor Red
            Add-Result "Wake: $dev" 'enable' 'FAILED' (($out | Where-Object { $_ }) -join ' ')
        }
    }
}
# Stop Windows powering down USB devices - keeps the Tap, camera and mic on the bus
try {
    $powerMgmt = @(Get-CimInstance -ClassName MSPower_DeviceEnable -Namespace root/WMI -ErrorAction Stop)
    $usbDevs   = @(Get-CimInstance -ClassName Win32_PnPEntity -Filter 'PNPClass = "USB"' -ErrorAction Stop)
    $targets   = @($usbDevs | ForEach-Object {
                     $id = $_.PNPDeviceID
                     $powerMgmt | Where-Object InstanceName -Like "*$id*"
                  })
    if ($targets.Count) {
        $targets | Set-CimInstance -Property @{ Enable = $false } -ErrorAction Stop
    }
    Write-Host "  USB power saving disabled on               = $($targets.Count) device(s)"
    Add-Result 'USB power saving' "disabled on $($targets.Count)" 'OK' "$($usbDevs.Count) USB devices enumerated"
}
catch {
    Write-Host "  USB power saving                           = FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Add-Result 'USB power saving' 'disable' 'FAILED' $_.Exception.Message
}

Set-Reg 'HKLM:\System\CurrentControlSet\Control\Power' 'PlatformAoAcOverride' 0   # disable Modern Standby


# ---------------------------------------------------------------------------
# 8. NETWORK CONFIGURATION & REMOTE MANAGEMENT (adapters, WinRM / PS Remoting)
# ---------------------------------------------------------------------------
Write-Section 8 "Network Configuration & Remote Management"

# Network adapters. The wired adapter that holds an IPv4 address is renamed LAN
# (when several do, the one with the default gateway). Wi-Fi is switched off
# when "Disable Wi-Fi" is ticked in the setup prompt - but left on when no wired
# adapter has an address, so a machine that is only on Wi-Fi is not cut off.
$wifiAdapters = @()
$wiredUp      = @()
$wiredGw      = @()
$adaptersRead = $false
try {
    # -Physical leaves out a disabled adapter, so disabled PCI/USB adapters are added:
    # Status Disabled (Network Connections), or hidden with the device disabled in
    # Device Manager (a test MTR: Wi-Fi shows as "Not Present", only with -IncludeHidden).
    $pnpDisabled  = @(Get-PnpDevice -Class Net -PresentOnly -ErrorAction SilentlyContinue | Where-Object { "$($_.ConfigManagerErrorCode)" -in '22', 'CM_PROB_DISABLED' } | ForEach-Object { $_.InstanceId })
    $physical     = @(Get-NetAdapter -Physical -ErrorAction Stop)
    $physIndexes  = @($physical | ForEach-Object { $_.ifIndex })
    $physical    += @(Get-NetAdapter -IncludeHidden -ErrorAction Stop | Where-Object { "$($_.PnPDeviceID)" -match '^(PCI|USB)\\' -and $physIndexes -notcontains $_.ifIndex -and ($_.Status -eq 'Disabled' -or $pnpDisabled -contains $_.PnPDeviceID) })
    $wifiAdapters = @($physical | Where-Object { $_.PhysicalMediaType -match '802\.11' -or $_.Name -like 'Wi-Fi*' })
    $wifiIndexes  = @($wifiAdapters | ForEach-Object { $_.ifIndex })
    $wiredUp      = @($physical | Where-Object { $wifiIndexes -notcontains $_.ifIndex -and $_.Status -eq 'Up' -and
                        @(Get-NetIPAddress -InterfaceIndex $_.ifIndex -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^169\.254\.' }).Count })
    $adaptersRead = $true
    $gwIndexes = @(Get-NetIPConfiguration -ErrorAction SilentlyContinue | Where-Object { $_.IPv4DefaultGateway } | ForEach-Object { $_.InterfaceIndex })
    $wiredGw   = @($wiredUp | Where-Object { $gwIndexes -contains $_.ifIndex })
    $lan = @(if ($wiredUp.Count -gt 1) { $wiredGw } else { $wiredUp })
    if ($lan.Count -ne 1) {
        Write-Host ("  {0,-42} = not renamed ({1} wired adapters have an address)" -f 'LAN adapter', $wiredUp.Count) -ForegroundColor DarkGray
        Add-Result 'LAN adapter' 'not renamed' 'SKIP' "$($wiredUp.Count) wired adapters have an IPv4 address: $(($wiredUp | ForEach-Object { $_.Name }) -join ', ')"
    } elseif ($lan[0].Name -eq 'LAN') {
        Write-Host ("  {0,-42} = LAN (already named)" -f 'LAN adapter')
        Add-Result 'LAN adapter' 'LAN' 'OK' "already named - $($lan[0].InterfaceDescription)"
    } elseif (($lanTaken = @(Get-NetAdapter -Name 'LAN' -IncludeHidden -ErrorAction SilentlyContinue)).Count) {
        Write-Host ("  {0,-42} = not renamed (another adapter is named LAN)" -f 'LAN adapter') -ForegroundColor DarkGray
        Add-Result 'LAN adapter' 'not renamed' 'SKIP' "the name LAN is taken by $($lanTaken[0].InterfaceDescription) ($($lanTaken[0].Status)) - rename that adapter first"
    } else {
        $lanWas = $lan[0].Name
        Rename-NetAdapter -Name $lanWas -NewName 'LAN' -ErrorAction Stop
        Write-Host ("  {0,-42} = {1} -> LAN" -f 'LAN adapter', $lanWas)
        Add-Result 'LAN adapter' "$lanWas -> LAN" 'OK' $lan[0].InterfaceDescription
    }
}
catch {
    Write-Host ("  {0,-42} = FAILED: {1}" -f 'LAN adapter', $_.Exception.Message) -ForegroundColor Red
    Add-Result 'LAN adapter' 'LAN' 'FAILED' $_.Exception.Message
}

if (-not $DisableWifi) {
    Write-Host ("  {0,-42} = left as is" -f 'Wi-Fi')
    Add-Result 'Wi-Fi' 'left as is' 'SKIP' 'Disable Wi-Fi unticked in the setup prompt, or -KeepWifi'
} elseif (-not $adaptersRead) {
    Write-Host ("  {0,-42} = FAILED: network adapters could not be read" -f 'Wi-Fi') -ForegroundColor Red
    Add-Result 'Wi-Fi' 'not changed' 'FAILED' 'network adapters could not be read'
} elseif (-not $wifiAdapters.Count) {
    Write-Host ("  {0,-42} = no Wi-Fi adapter" -f 'Wi-Fi')
    Add-Result 'Wi-Fi' 'no Wi-Fi adapter' 'OK' ''
} elseif (-not $wiredGw.Count) {
    Write-Host ("  {0,-42} = left on (no wired default gateway)" -f 'Wi-Fi') -ForegroundColor Yellow
    Add-Result 'Wi-Fi' 'left on' 'SKIP' 'no wired adapter has an IPv4 address and a default gateway - disabling Wi-Fi would cut the machine off'
} else {
    foreach ($w in $wifiAdapters) {
        try {
            if ($w.Status -eq 'Disabled') {
                Write-Host ("  {0,-42} = already disabled" -f "Wi-Fi: $($w.Name)")
                Add-Result "Wi-Fi: $($w.Name)" 'already disabled' 'OK' $w.InterfaceDescription
            } elseif ($pnpDisabled -contains $w.PnPDeviceID) {
                Write-Host ("  {0,-42} = already disabled (Device Manager)" -f "Wi-Fi: $($w.Name)")
                Add-Result "Wi-Fi: $($w.Name)" 'already disabled (Device Manager)' 'OK' $w.InterfaceDescription
            } else {
                Disable-NetAdapter -Name $w.Name -Confirm:$false -ErrorAction Stop
                Write-Host ("  {0,-42} = disabled" -f "Wi-Fi: $($w.Name)")
                Add-Result "Wi-Fi: $($w.Name)" 'disabled' 'OK' $w.InterfaceDescription
            }
        }
        catch {
            Write-Host ("  {0,-42} = FAILED: {1}" -f "Wi-Fi: $($w.Name)", $_.Exception.Message) -ForegroundColor Red
            Add-Result "Wi-Fi: $($w.Name)" 'disabled' 'FAILED' $_.Exception.Message
        }
    }
}
# IPv6 off on every physical adapter: the "Internet Protocol Version 6 (TCP/IPv6)"
# tick in the adapter's properties. IPv4 is not touched. The adapters were read
# before the LAN rename, so each is found again by its description.
if (-not $adaptersRead) {
    Write-Host ("  {0,-42} = FAILED: network adapters could not be read" -f 'IPv6') -ForegroundColor Red
    Add-Result 'IPv6' 'not changed' 'FAILED' 'network adapters could not be read'
} else {
    foreach ($a in $physical) {
        $aName = (Get-NetAdapter -InterfaceIndex $a.ifIndex -ErrorAction SilentlyContinue).Name
        if (-not $aName) { $aName = $a.Name }
        try {
            $v6 = Get-NetAdapterBinding -InterfaceDescription $a.InterfaceDescription -ComponentID 'ms_tcpip6' -ErrorAction Stop
            if (-not $v6.Enabled) {
                Write-Host ("  {0,-42} = already off" -f "IPv6: $aName")
                Add-Result "IPv6: $aName" 'already off' 'OK' $a.InterfaceDescription
            } else {
                Disable-NetAdapterBinding -InterfaceDescription $a.InterfaceDescription -ComponentID 'ms_tcpip6' -Confirm:$false -ErrorAction Stop
                Write-Host ("  {0,-42} = off" -f "IPv6: $aName")
                Add-Result "IPv6: $aName" 'off' 'OK' $a.InterfaceDescription
            }
        }
        catch {
            Write-Host ("  {0,-42} = FAILED: {1}" -f "IPv6: $aName", $_.Exception.Message) -ForegroundColor Red
            Add-Result "IPv6: $aName" 'off' 'FAILED' $_.Exception.Message
        }
    }
}
# Time (NTP): the client template's NtpServer list, or $DefaultNtpServers when the
# template has none. The Windows Time service is set to start automatically, then
# the clock is synced once. 0x8 = client mode, the usual flag for a manual peer.
$ntpServers = @($SiteProfiles[$Site].NtpServer)
$ntpList    = $ntpServers -join ', '
$ntpSource  = if ($SiteProfiles[$Site].NtpFrom -eq 'template') { "from the $Site template" } else { 'default (no NtpServer in the template)' }
try {
    Set-Service -Name W32Time -StartupType Automatic -ErrorAction Stop
    if ((Get-Service -Name W32Time -ErrorAction Stop).Status -ne 'Running') { Start-Service -Name W32Time -ErrorAction Stop }
    $peers = ($ntpServers | ForEach-Object { "$_,0x8" }) -join ' '
    $out = & w32tm.exe /config "/manualpeerlist:$peers" /syncfromflags:manual /reliable:no /update 2>&1
    if ($LASTEXITCODE -ne 0) { throw "w32tm /config failed (exit $LASTEXITCODE): $((@($out) -join ' ').Trim())" }
    Write-Host ("  {0,-42} = {1}" -f 'NTP server', $ntpList)
    Add-Result 'NTP server' $ntpList 'OK' $ntpSource
    # The service can need a moment after /update before it has time data.
    $synced = $false
    for ($try = 1; $try -le 3 -and -not $synced; $try++) {
        $out = & w32tm.exe /resync 2>&1
        if ($LASTEXITCODE -eq 0) { $synced = $true } else { Start-Sleep -Seconds 3 }
    }
    if ($synced) {
        Write-Host ("  {0,-42} = synced" -f 'Time sync')
        Add-Result 'Time sync' 'synced' 'OK' "w32tm /resync - $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
    } else {
        Write-Host ("  {0,-42} = FAILED: {1}" -f 'Time sync', (@($out) -join ' ').Trim()) -ForegroundColor Red
        Add-Result 'Time sync' 'not synced' 'FAILED' "w32tm /resync: $((@($out) -join ' ').Trim()) - check that UDP 123 to $ntpList is open"
    }
}
catch {
    Write-Host ("  {0,-42} = FAILED: {1}" -f 'NTP server', $_.Exception.Message) -ForegroundColor Red
    Add-Result 'NTP server' $ntpList 'FAILED' $_.Exception.Message
}
# Enable-PSRemoting's firewall rule only opens on Domain/Private profiles.
# These are workgroup machines, so the LAN NIC can default to Public, and
# the Hyper-V "Default Switch" adapter these NUCs also carry almost always
# is Public - -SkipNetworkProfileCheck below lets Enable-PSRemoting proceed
# regardless, but the rule still only takes effect on Private/Domain, so
# fix the category first rather than relying on that flag alone.
try {
    $publicProfiles = @(Get-NetConnectionProfile | Where-Object NetworkCategory -eq 'Public')
    foreach ($p in $publicProfiles) {
        try {
            Set-NetConnectionProfile -InterfaceIndex $p.InterfaceIndex -NetworkCategory Private -ErrorAction Stop
            Write-Host ("  {0,-42} = Public -> Private" -f $p.InterfaceAlias)
            Add-Result "Network category: $($p.InterfaceAlias)" 'Public -> Private' 'OK' "InterfaceIndex $($p.InterfaceIndex)"
        } catch {
            Write-Host ("  {0,-42} = FAILED: {1}" -f $p.InterfaceAlias, $_.Exception.Message) -ForegroundColor Red
            Add-Result "Network category: $($p.InterfaceAlias)" 'Public -> Private' 'FAILED' $_.Exception.Message
        }
    }
    if (-not $publicProfiles.Count) {
        Write-Host "  Network category                           = already Private/Domain"
        Add-Result 'Network category' 'Private/Domain' 'OK' 'no Public-profile interfaces found'
    }
}
catch {
    Write-Host "  Network category                           = FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Add-Result 'Network category' 'Private' 'FAILED' $_.Exception.Message
}

try {
    Enable-PSRemoting -Force -SkipNetworkProfileCheck -ErrorAction Stop | Out-Null
    Write-Host "  WinRM / PS Remoting                         = enabled" -ForegroundColor Green
    Add-Result 'PS Remoting' 'enabled' 'OK' 'Enable-PSRemoting -Force -SkipNetworkProfileCheck'
}
catch {
    Write-Host "  WinRM / PS Remoting                         = FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Add-Result 'PS Remoting' 'enable' 'FAILED' $_.Exception.Message
}

Set-Service -Name WinRM -StartupType Automatic -ErrorAction SilentlyContinue
$winrm = Get-Service -Name WinRM -ErrorAction SilentlyContinue
if ($winrm) {
    Write-Host ("  {0,-42} = {1} ({2})" -f 'WinRM service', $winrm.Status, $winrm.StartType)
    Add-Result 'WinRM service' "$($winrm.Status) ($($winrm.StartType))" 'OK' ''
}

# ICMP echo (ping) - off by default on this build, same as WinRM's rule was.
# Needed so an audit/health-check script can reach the machine at all before
# it even gets to WinRM.
try {
    $icmpRules = @(Get-NetFirewallRule -Name 'FPS-ICMP4-ERQ-In*', 'FPS-ICMP6-ERQ-In*' -ErrorAction Stop)
    if (-not $icmpRules.Count) { throw 'echo request rules (FPS-ICMP4-ERQ-In, FPS-ICMP6-ERQ-In) not found' }
    $icmpRules | Enable-NetFirewallRule -ErrorAction Stop
    Write-Host ("  {0,-42} = enabled ({1} rule(s))" -f 'ICMP (ping)', $icmpRules.Count) -ForegroundColor Green
    Add-Result 'ICMP (ping)' 'enabled' 'OK' (($icmpRules.DisplayName | Select-Object -Unique) -join ', ')
}
catch {
    Write-Host "  ICMP (ping)                                = FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Add-Result 'ICMP (ping)' 'enable' 'FAILED' $_.Exception.Message
}

# TightVNC server settings the fleet wants off, both on the Server tab:
#   RemoveWallpaper=0        "Hide desktop wallpaper" unticked
#   AcceptHttpConnections=0  "Serve Java Viewer to Web clients" unticked
# A fresh install already gets both from the install properties; this covers a
# TightVNC that was already there. The service keeps its settings in memory
# (that is what the Configuration window shows), so a registry change only shows
# once the service restarts - restart it, but only when a value actually had to
# change, so a run never drops a VNC session needlessly. A 64-bit build uses the
# native registry view, a 32-bit build the WOW6432Node one; use whichever exists.
$vncSettings = [ordered]@{ RemoveWallpaper = 0; AcceptHttpConnections = 0 }
$vncSvc = Get-Service -ErrorAction SilentlyContinue | Where-Object { $_.Name -eq 'tvnserver' -or $_.DisplayName -like 'TightVNC*' } | Select-Object -First 1
if (-not $vncSvc) {
    Write-Host ("  {0,-42} = TightVNC not installed, nothing to set" -f 'TightVNC settings')
    Add-Result 'TightVNC settings' 'TightVNC not installed' 'SKIP' $(if ($doVnc) { 'nothing to set' } else { 'unticked in the software prompt' })
}
else {
    $vncKey = @('HKLM:\SOFTWARE\TightVNC\Server', 'HKLM:\SOFTWARE\WOW6432Node\TightVNC\Server') | Where-Object { Test-Path $_ } | Select-Object -First 1
    if (-not $vncKey) { $vncKey = 'HKLM:\SOFTWARE\TightVNC\Server' }
    $vncChanged = $false
    foreach ($name in $vncSettings.Keys) {
        $was = (Get-ItemProperty -Path $vncKey -Name $name -ErrorAction SilentlyContinue).$name
        if ($was -ne $vncSettings[$name]) { $vncChanged = $true }
        Set-Reg $vncKey $name $vncSettings[$name]
    }
    if ($vncChanged -and $vncSvc.Status -eq 'Running') {
        try {
            Restart-Service -Name $vncSvc.Name -Force -ErrorAction Stop
            Write-Host ("  {0,-42} = restarted to load the settings" -f 'TightVNC service') -ForegroundColor Green
            Add-Result 'TightVNC service' 'restarted' 'OK' 'to load the changed settings'
        }
        catch {
            Write-Host ("  {0,-42} = FAILED to restart: {1}" -f 'TightVNC service', $_.Exception.Message) -ForegroundColor Red
            Add-Result 'TightVNC service' 'restart' 'FAILED' $_.Exception.Message
        }
    }
}


# ---------------------------------------------------------------------------
# 9. APPEARANCE - wallpaper and colours
# ---------------------------------------------------------------------------
# Applies to the Windows desktop for the account running this (Admin).
# The MTR console theme is separate and untouched.
Write-Section 9 "Appearance"

# The registry alone only takes effect at next logon; these apply it live.
# SPI_SETDESKWALLPAPER = 0x0014, SPIF_UPDATEINIFILE (0x01) | SPIF_SENDCHANGE (0x02).
# SetSysColors element 1 = COLOR_DESKTOP, the colour behind (or instead of) the picture.
if (-not ('Native.Wallpaper' -as [type])) {
    Add-Type -Namespace Native -Name Wallpaper -MemberDefinition @'
[DllImport("user32.dll", SetLastError = true, CharSet = CharSet.Auto)]
public static extern int SystemParametersInfo(int uAction, int uParam, string lpvParam, int fuWinIni);
[DllImport("user32.dll", SetLastError = true)]
public static extern bool SetSysColors(int cElements, int[] lpaElements, int[] lpaRgbValues);
'@
}

if ($BackgroundColor) {
    # Solid colour, no picture: Settings > Personalization > Background = Solid colour.
    $rgb = @("$BackgroundColor" -split ' ' | ForEach-Object { [int]$_ })
    Set-Reg 'HKCU:\Control Panel\Colors' 'Background' $BackgroundColor 'String'
    Set-Reg 'HKCU:\Control Panel\Desktop' 'Wallpaper' '' 'String'
    Set-Reg 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Wallpapers' 'BackgroundType' 1   # 0 picture, 1 solid colour, 2 slideshow
    $noPicture = [Native.Wallpaper]::SystemParametersInfo(0x0014, 0, '', 0x03)
    $colourSet = [Native.Wallpaper]::SetSysColors(1, [int[]]@(1), [int[]]@($rgb[0] + $rgb[1] * 256 + $rgb[2] * 65536))
    if ($noPicture -ne 0 -and $colourSet) {
        Write-Host "  background = solid colour $BackgroundColor" -ForegroundColor Green
        Add-Result 'Desktop background' "solid colour $BackgroundColor" 'OK' 'no picture, applied live'
    } else {
        Write-Host "  background = solid colour $BackgroundColor set in registry, live apply failed" -ForegroundColor Yellow
        Add-Result 'Desktop background' "solid colour $BackgroundColor" 'OK' 'registry set; applies at next logon'
    }
} else {
    $imgName = [IO.Path]::GetFileName($SourceFile)
    if (Test-Path $SourceFile) {
        try {
            Copy-Item -Path $SourceFile -Destination $workDir -Force -ErrorAction Stop
            Write-Host "  copied $imgName -> $workDir" -ForegroundColor Green
            Add-Result 'Background image' $imgName 'OK' "$SourceFile -> $workDir"
        } catch {
            Write-Warning "Wallpaper copy failed: $($_.Exception.Message)"
            Add-Result 'Background image' $imgName 'FAILED' "copy failed: $($_.Exception.Message)"
        }
    } else {
        Write-Warning "Not found on the share: $SourceFile"
        Add-Result 'Background image' $imgName 'FAILED' "not found: $SourceFile"
    }

    # Point at the local copy - the share is unmapped at the end of the run and the wallpaper
    # path has to stay resolvable at every future logon.
    $localImg = Join-Path $workDir $imgName
    if (Test-Path $localImg) {
        Set-Reg 'HKCU:\Control Panel\Desktop' 'Wallpaper'      $localImg 'String'
        Set-Reg 'HKCU:\Control Panel\Desktop' 'WallpaperStyle' '10'      'String'   # 10 = Fill
        Set-Reg 'HKCU:\Control Panel\Desktop' 'TileWallpaper'  '0'       'String'
        $rc = [Native.Wallpaper]::SystemParametersInfo(0x0014, 0, $localImg, 0x03)
        if ($rc -ne 0) {
            Write-Host "  wallpaper  = $localImg (Fill)" -ForegroundColor Green
            Add-Result 'Desktop wallpaper' $imgName 'OK' "$localImg, style Fill, applied live"
        } else {
            Write-Host "  wallpaper  = set in registry, live apply failed" -ForegroundColor Yellow
            Add-Result 'Desktop wallpaper' $imgName 'OK' "$localImg, registry set; applies at next logon"
        }
    } else {
        Write-Warning "Wallpaper not set - $localImg is missing"
        Add-Result 'Desktop wallpaper' $imgName 'FAILED' "local image missing: $localImg"
    }
}

# Colours last - the automatic accent is derived from the wallpaper, so this
# has to run after the wallpaper is in place to pick up the right one.
$personalize = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Themes\Personalize'
Set-Reg $personalize 'AppsUseLightTheme'    0   # Choose your mode: Dark
Set-Reg $personalize 'SystemUsesLightTheme' 0
Set-Reg 'HKCU:\Control Panel\Desktop' 'AutoColorization' 1   # Accent colour: Automatic


# ---------------------------------------------------------------------------
# 10. CLEANUP
# ---------------------------------------------------------------------------
# Unwanted software found on the fleet gets removed here. TeamViewer and some Store apps so far;
# add more the same way as they turn up.
Write-Section 10 "Cleanup"

# Store apps - Xbox (and its helper packages), WhatsApp, Solitaire and LinkedIn.
# Deprovisioned first, then removed for all users, so a new profile does not get them back.
# A package Windows marks non-removable is recorded SKIP rather than FAILED.
$storeApps = [ordered]@{
    'Xbox'      = @('Microsoft.GamingApp', 'Microsoft.Xbox*')
    'WhatsApp'  = @('*WhatsApp*')
    'Solitaire' = @('Microsoft.MicrosoftSolitaireCollection')
    'LinkedIn'  = @('*LinkedIn*')
}
$provisioned = @()
try { $provisioned = @(Get-AppxProvisionedPackage -Online -ErrorAction Stop) } catch { }
foreach ($app in $storeApps.Keys) {
    $found = 0
    foreach ($pattern in $storeApps[$app]) {
        foreach ($p in @($provisioned | Where-Object { $_.DisplayName -like $pattern })) {
            try {
                Remove-AppxProvisionedPackage -Online -PackageName $p.PackageName -ErrorAction Stop | Out-Null
                Add-Result "$app (provisioned)" $p.DisplayName 'OK' 'deprovisioned'
            }
            catch {
                Add-Result "$app (provisioned)" $p.DisplayName 'FAILED' $_.Exception.Message
            }
        }
        $pkgs = @()
        try { $pkgs = @(Get-AppxPackage -AllUsers -Name $pattern -ErrorAction Stop) } catch { }
        foreach ($pkg in $pkgs) {
            $found++
            if ($pkg.NonRemovable) {
                Write-Host ("  {0,-42} = skipped (non-removable)" -f "$app ($($pkg.Name))") -ForegroundColor DarkGray
                Add-Result "$app app" $pkg.Name 'SKIP' 'package is marked non-removable'
                continue
            }
            try {
                Remove-AppxPackage -Package $pkg.PackageFullName -AllUsers -ErrorAction Stop
                Write-Host ("  {0,-42} = removed" -f "$app ($($pkg.Name))") -ForegroundColor Green
                Add-Result "$app app" $pkg.Name 'OK' "removed $($pkg.PackageFullName)"
            }
            catch {
                Write-Host ("  {0,-42} = FAILED: {1}" -f "$app ($($pkg.Name))", $_.Exception.Message) -ForegroundColor Red
                Add-Result "$app app" $pkg.Name 'FAILED' "$($pkg.PackageFullName) - $($_.Exception.Message)"
            }
        }
    }
    if (-not $found) {
        Write-Host ("  {0,-42} = not installed" -f "$app app")
        Add-Result "$app app" 'not installed' 'OK' 'nothing to remove'
    }
}
# TeamViewer - unmanaged remote-access tool, redundant now that WinRM and
# VNC are the sanctioned remote paths. Some builds register more than one
# Uninstall entry (e.g. a 32-bit view alongside the native one).
try {
    $tvEntries = @(Get-ItemProperty -Path @(
        'HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall\*',
        'HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall\*'
    ) -ErrorAction SilentlyContinue | Where-Object { $_.DisplayName -like '*TeamViewer*' })

    if ($tvEntries.Count) {
        foreach ($tv in $tvEntries) {
            $raw = $tv.UninstallString
            if (-not $raw) {
                Write-Host ("  {0,-42} = FAILED: no UninstallString" -f "TeamViewer ($($tv.DisplayName))") -ForegroundColor Red
                Add-Result 'TeamViewer removal' $tv.DisplayName 'FAILED' 'no UninstallString on this registry entry'
                continue
            }
            try {
                if ($raw -match '(?i)msiexec') {
                    # MSI-registered build - PSChildName under the Uninstall key is the
                    # ProductCode itself, fall back to pulling it out of the string.
                    $code = if ($tv.PSChildName -match '^\{[0-9A-Fa-f-]{36}\}$') { $tv.PSChildName }
                             elseif ($raw -match '(\{[0-9A-Fa-f-]{36}\})') { $Matches[1] }
                             else { $null }
                    if (-not $code) { throw "could not determine ProductCode from '$raw'" }
                    $pr = Start-Process msiexec.exe -ArgumentList @('/x', $code, '/qn', '/norestart') -Wait -PassThru -ErrorAction Stop
                    if ($pr.ExitCode -notin 0, 1605, 3010) { throw "msiexec exit $($pr.ExitCode)" }
                } else {
                    # TeamViewer's own NSIS uninstaller - /S is its documented silent switch.
                    $exe = $raw.Trim('"')
                    $pr = Start-Process -FilePath $exe -ArgumentList '/S' -Wait -PassThru -ErrorAction Stop
                    if ($pr.ExitCode -notin 0, 3010) { throw "uninstaller exit $($pr.ExitCode)" }
                }
                Write-Host ("  {0,-42} = removed" -f "TeamViewer ($($tv.DisplayName))") -ForegroundColor Green
                Add-Result 'TeamViewer removal' $tv.DisplayName 'OK' $raw
            }
            catch {
                Write-Host ("  {0,-42} = FAILED: {1}" -f "TeamViewer ($($tv.DisplayName))", $_.Exception.Message) -ForegroundColor Red
                Add-Result 'TeamViewer removal' $tv.DisplayName 'FAILED' $_.Exception.Message
            }
        }
    } else {
        Write-Host "  TeamViewer                                 = not installed"
        Add-Result 'TeamViewer removal' 'not installed' 'OK' 'nothing to remove'
    }
}
catch {
    Write-Host "  TeamViewer                                 = FAILED: $($_.Exception.Message)" -ForegroundColor Red
    Add-Result 'TeamViewer removal' 'check' 'FAILED' $_.Exception.Message
}

# Explorer restart, last step of the run before the report: applies the taskbar
# layout file. Explorer keeps the pins it already has in Taskband and then ignores
# the layout file, so a re-run (or an image that signed in once) keeps its old pins.
# With Explorer stopped, the saved pins are dropped so the layout file is applied afresh.
$mySession = (Get-Process -Id $PID).SessionId
Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $mySession } | Stop-Process -Force -ErrorAction SilentlyContinue
Start-Sleep -Seconds 2
if ($script:TaskbarPinsSet) {
    $taskband = 'HKCU:\Software\Microsoft\Windows\CurrentVersion\Explorer\Taskband'
    foreach ($v in 'Favorites', 'FavoritesResolve', 'FavoritesChanges', 'FavoritesVersion', 'FavoritesRemovedChanges', 'LayoutXMLLastModified') {
        Remove-ItemProperty -Path $taskband -Name $v -ErrorAction SilentlyContinue
    }
    Write-Host "  Taskbar saved pins cleared (layout file applies on the Explorer start below)"
}
if (-not (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $mySession })) { Start-Process explorer.exe }
$explorerWait = 0
while ($explorerWait -lt 10 -and -not (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $mySession })) { Start-Sleep -Seconds 1; $explorerWait++ }
$explorerDetail = if ($script:TaskbarPinsSet) { 'saved taskbar pins cleared, layout file applied' } else { 'no taskbar layout change' }
if (Get-Process -Name explorer -ErrorAction SilentlyContinue | Where-Object { $_.SessionId -eq $mySession }) {
    Write-Host ("  {0,-42} = restarted" -f 'Explorer restart')
    Add-Result 'Explorer restart' 'restarted' 'OK' $explorerDetail
} else {
    Write-Host ("  {0,-42} = FAILED: Explorer did not start again" -f 'Explorer restart') -ForegroundColor Red
    Add-Result 'Explorer restart' 'not running' 'FAILED' 'explorer.exe did not start again within 10 s - sign out and in to get the desktop back'
}


# ---------------------------------------------------------------------------
# 11. REPORT
# ---------------------------------------------------------------------------
Write-Host "`n[11] Writing report" -ForegroundColor Cyan

$restartReasons = @(Get-PendingRestartReasons)

$os   = Get-CimInstance Win32_OperatingSystem
$cs   = Get-CimInstance Win32_ComputerSystem
$bios = Get-CimInstance Win32_BIOS
$cv   = 'HKLM:\SOFTWARE\Microsoft\Windows NT\CurrentVersion'

$displayVersion = (Get-ItemProperty $cv -Name DisplayVersion -EA SilentlyContinue).DisplayVersion
$ubr            = (Get-ItemProperty $cv -Name UBR            -EA SilentlyContinue).UBR
$winVersion     = "$($os.Caption) $displayVersion (build $($os.BuildNumber).$ubr)"

# The MTR app is installed per-user for the Skype account, so -AllUsers is
# required when running as Admin.
$mtrApp = 'not found'
try {
    $pkg = Get-AppxPackage -AllUsers -Name 'Microsoft.SkypeRoomSystem' -EA Stop |
           Sort-Object Version -Descending | Select-Object -First 1
    if ($pkg) { $mtrApp = "$($pkg.Name) $($pkg.Version)" }
} catch { }
if ($mtrApp -eq 'not found') {
    $legacy = 'C:\Program Files\Skype Room System\SkypeRoomSystem.exe'
    if (Test-Path $legacy) {
        $mtrApp = "SkypeRoomSystem $((Get-Item $legacy).VersionInfo.FileVersion) (legacy install)"
    }
}

# One line per IPv4 address and per MAC, grouped by adapter. MAC lines come from
# physical adapters only (no Hyper-V, VPN or loopback). -Physical leaves out a
# disabled adapter, so disabled PCI/USB ones are added as in section 8: the
# Wi-Fi MAC is listed even when Wi-Fi is off (Network Connections or Device Manager).
$netLines  = @(Get-NetIPAddress -AddressFamily IPv4 -EA SilentlyContinue |
               Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' } |
               ForEach-Object { [pscustomobject]@{ Adapter = $_.InterfaceAlias; Kind = 'IPv4'; Value = "$($_.IPAddress)/$($_.PrefixLength)" } })
if (-not $netLines.Count) { $netLines += [pscustomobject]@{ Adapter = ''; Kind = 'IPv4'; Value = 'none' } }
$macAdapters  = @(Get-NetAdapter -Physical -EA SilentlyContinue)
$macIndexes   = @($macAdapters | ForEach-Object { $_.ifIndex })
$macDisabled  = @(Get-PnpDevice -Class Net -PresentOnly -EA SilentlyContinue | Where-Object { "$($_.ConfigManagerErrorCode)" -in '22', 'CM_PROB_DISABLED' } | ForEach-Object { $_.InstanceId })
$macAdapters += @(Get-NetAdapter -IncludeHidden -EA SilentlyContinue | Where-Object { "$($_.PnPDeviceID)" -match '^(PCI|USB)\\' -and $macIndexes -notcontains $_.ifIndex -and ($_.Status -eq 'Disabled' -or $macDisabled -contains $_.PnPDeviceID) })
# A disabled adapter (Network Connections or Device Manager) is marked after its MAC.
$netLines += @($macAdapters | ForEach-Object { [pscustomobject]@{ Adapter = $_.Name; Kind = 'MAC'; Value = $(if ($_.Status -eq 'Disabled' -or $macDisabled -contains $_.PnPDeviceID) { "$($_.MacAddress) (DISABLED)" } else { $_.MacAddress }) } })
if (-not $macAdapters.Count) { $netLines += [pscustomobject]@{ Adapter = ''; Kind = 'MAC'; Value = 'none' } }
$stamp    = Get-Date
$failed   = @($script:Results | Where-Object Status -eq 'FAILED')
$skipped  = @($script:Results | Where-Object Status -eq 'SKIP')
$logName  = "${ReportHost}_Applied-Settings.log"
$logPath  = Join-Path $workDir $logName

$report = New-Object System.Text.StringBuilder
function Add-Line { param($t = '') [void]$report.AppendLine($t) }

Add-Line '============================================================'
Add-Line ' MTR Windows standardisation'
Add-Line " Script: v$ScriptVersion (network)"
Add-Line " Site:   $Site template$siteNote (share at \\$ShareHost)"
Add-Line " Run:    $($stamp.ToString('yyyy-MM-dd HH:mm:ss'))"
Add-Line " User:   $env:USERDOMAIN\$env:USERNAME"
Add-Line '============================================================'
Add-Line
# MACHINE line: label padded with dots to the value column, then the value.
function Add-Field { param($Label, $Value) Add-Line ("  {0} {1}" -f "$Label ".PadRight(22, '.'), $Value) }

Add-Line '--- MACHINE ------------------------------------------------'
Add-Field 'Hostname' $(if ($hostChangeNote) { "$ReportHost (renamed from $currentHost - restart needed)" } else { $ReportHost })
Add-Field 'Manufacturer' $cs.Manufacturer
Add-Field 'Model' $cs.Model
Add-Field 'Serial' $bios.SerialNumber
Add-Field 'BIOS' $bios.SMBIOSBIOSVersion
Add-Field 'Windows' $winVersion
Add-Field 'MTR app' $mtrApp
Add-Field 'Last boot' $os.LastBootUpTime
Add-Field 'Restart pending' ($(if ($restartReasons.Count) { 'yes - ' + ($restartReasons -join ', ') } else { 'no' }))
foreach ($n in ($netLines | Sort-Object Adapter, Kind, Value)) {
    Add-Field ("$($n.Adapter) $($n.Kind)".TrimStart()) $n.Value
}
Add-Line
Add-Line '--- SETTINGS APPLIED ---------------------------------------'
$lastSection = ''
foreach ($r in $script:Results) {
    if ($r.Section -ne $lastSection) {
        Add-Line
        Add-Line "  [$($r.Section)]"
        $lastSection = $r.Section
    }
    Add-Line ("    {0,-6} {1,-42} = {2}" -f $r.Status, $r.Setting, $r.Value)
    if ($r.Status -eq 'FAILED') { Add-Line ("           -> {0}" -f $r.Detail) }
}
Add-Line
Add-Line '--- SUMMARY ------------------------------------------------'
Add-Line ("  {0,-22} {1}" -f 'Total',   $script:Results.Count)
Add-Line ("  {0,-22} {1}" -f 'OK',      ($script:Results.Count - $failed.Count - $skipped.Count))
Add-Line ("  {0,-22} {1}" -f 'Skipped', $skipped.Count)
Add-Line ("  {0,-22} {1}" -f 'Failed',  $failed.Count)
# Software left unticked is a choice, not something to follow up: it keeps its
# "not selected" line under Software installs and its place in the Skipped count,
# and is left out of this list.
$skippedListed = @($skipped | Where-Object { $_.Detail -ne 'unticked in the software prompt' })
if ($skippedListed.Count) {
    Add-Line
    foreach ($s in $skippedListed) { Add-Line "  SKIP:   $($s.Setting) - $($s.Detail)" }
}
if ($failed.Count) {
    Add-Line
    foreach ($f in $failed) { Add-Line "  FAILED: $($f.Setting) - $($f.Detail)" }
}
Add-Line
Add-Line '--- NOTES --------------------------------------------------'
Add-Line '  The Widgets toggle in Settings still reads On after the'
Add-Line '  package is removed. Check the taskbar, not the toggle.'
Add-Line
Add-Line '  Not verified visually - confirm under Taskbar behaviours:'
Add-Line '    Show flashing, Share any window, Smaller taskbar buttons'
Add-Line
if ($restartReasons.Count) {
    Add-Line "  Restart pending: $($restartReasons -join ', ')."
    Add-Line '  The launcher restarts the MTR after its countdown instead of logging off.'
    Add-Line
}
if ($script:TaskbarPinsSet) {
    Add-Line '  Taskbar pins were applied by the Explorer restart at the end of Cleanup.'
    Add-Line
}
if ($script:DefaultBrowserSet) {
    Add-Line '  Firefox becomes the default browser at the next sign-in of this account'
    Add-Line '  (Windows applies the default associations file when a user signs in).'
    Add-Line
}
Add-Line '  WinRM is enabled on this machine, but it is a workgroup machine'
Add-Line '  (not domain-joined) - connecting from another PC still needs that'
Add-Line '  PC''s own TrustedHosts set first, e.g. from an elevated prompt there:'
Add-Line "    Set-Item WSMan:\localhost\Client\TrustedHosts -Value '$ReportHost' -Concatenate"
Add-Line '  then connect with -Credential using this machine''s local Admin account.'
Add-Line

Set-Content -Path $logPath -Value $report.ToString() -Encoding UTF8
Write-Host "  report     = $logPath"

# Upload to the share. Not recorded via Add-Result - the report is already
# written, so a result added here would not appear in the file it describes.
foreach ($root in $shareRoots) { net use $root /delete /y 2>&1 | Out-Null }
$logShareRoot = ($LogShare -split '\\')[0..3] -join '\'
net use $logShareRoot /user:"$shareLogin" "$SharePass" 2>&1 | Out-Null
try {
    if (-not (Test-Path $LogShare)) { New-Item -Path $LogShare -ItemType Directory -Force -EA Stop | Out-Null }
    Copy-Item -Path $logPath -Destination $LogShare -Force -EA Stop
    Write-Host "  uploaded   = $LogShare\$logName" -ForegroundColor Green
}
catch {
    Write-Warning "Could not upload report to $LogShare - $($_.Exception.Message)"
    Write-Host   "  local copy kept at $logPath" -ForegroundColor Yellow
}
net use $logShareRoot /delete /y 2>&1 | Out-Null

# ---------------------------------------------------------------------------
# 12. DONE
# ---------------------------------------------------------------------------
Write-Host "`nDone. Applied to $ReportHost\$env:USERNAME" -ForegroundColor Green
if ($restartReasons.Count) { Write-Host "Restart pending: $($restartReasons -join ', ')." -ForegroundColor Yellow }

if ($failed.Count) {
    Write-Host "$($failed.Count) of $($script:Results.Count) settings FAILED:" -ForegroundColor Red
    $failed | ForEach-Object { Write-Host "  $($_.Setting) - $($_.Detail)" -ForegroundColor Red }
} else {
    Write-Host "$($script:Results.Count - $skipped.Count) applied, $($skipped.Count) skipped, 0 failed." -ForegroundColor Green
}

Write-Host "`nReport: $logPath`n"

# 3010 (the Windows "restart required" code) tells run-mtr_setup.bat to restart
# the MTR after its countdown instead of logging off.
if ($restartReasons.Count) { exit 3010 }
exit 0
