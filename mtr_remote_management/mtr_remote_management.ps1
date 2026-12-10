<#
    mtr_remote_management.ps1
    Author: Matt Llamas

    MTR Remote Management Tool. Pick a site, a room and a device:
      - the device list comes from the client's network register (data\*.csv, made by the
        Import Site Data button, modules\netreg-import.ps1)
      - every device in the room is pinged as soon as the room is picked, and again every
        10 seconds: green dot = replies, red = no reply, grey = still checking
      - picking a device lists which of the common management ports are open on it, and
        whether it answers a Dante name query (Dante is UDP, so a TCP port check cannot see it)
      - the first entry in the Site list, "<Site Template Not Selected>", swaps the room and
        device lists for an address box: type any hostname or IP and it gets the same checks
        and buttons, using the default sign-ins
      - the Site entry "<Scan This Network>" finds the devices on every subnet of this PC's wired
        adapter, or on the subnets typed in the Subnet box (routed ones too: no MAC or maker)
        (the Scan button, modules\network-discovery.ps1). Save Site writes the result to
        data\discovered-<name>.csv (git-ignored) and Export CSV writes it to a folder you pick
      - Update Site File writes what the scans found (hostname, MAC, model, serial, switch port,
        firmware, notes) into the selected site's file and shows what it wrote. A value a
        register file already holds is kept; a saved scan file takes the new value
      - hostname, MAC, model, serial and switch port are also looked up live and shown with
        where they came from: (from device) for a Q-SYS Core's own API, (from NetBIOS) for
        Windows PCs, (from Reverse DNS), (from Dante), (from ARP Lookup) for the MAC.
        With a site selected each is checked against the network register:
            !!! Missing from NetReg   the register has nothing, the lookup found a value
            !!! NetReg Mismatch       the register and the lookup disagree
      - network ports are listed as LAN A and LAN B; LAN B is left out when a device has none
      - devices that will say what they are are asked: Q-SYS Core, Crestron switcher, PJLink
        projector (name, model, serial, firmware), Sony display (model, MAC), Axis camera (model,
        serial, firmware), Sony PTZ camera (model, firmware) and an MTR over WinRM (hostname, model, serial, BIOS, Windows and Teams
        Rooms versions)
      - buttons appear beside the list for what the device offers:
          port 80 / 443   Open Webmin          the device's web page in Firefox
          port 22         Open SSH Connection  PuTTY, signed in with the register's details
          port 23         Open Telnet Connection  PuTTY (telnet has no automatic sign-in)
          Dante answers   Open Dante Controller   Dante Controller on this PC
          port 1710       Open Q-SYS Designer  the installed Designer that matches the Core's firmware
                                               (modules\qsys-core.ps1).
                                               The Core is asked for its firmware (web API, signed in
                                               with the register's details), running design and status.
          port 5900       Open VNC Remote      RealVNC Viewer
          port 5985       Open Logoff Tool     list and sign out an MTR's users (modules\mtr-logoff.ps1)
          port 5985       Run MTR Diagnostic   runs mtr_diag\mtr_diag.ps1 on the MTR over WinRM and brings
                                               its zip back to logs\mtr_diag_logs in this tool's folder (modules\mtr-diag-remote.ps1)
          port 554        Open Camera Feed     the camera's RTSP stream in VLC (modules\rtsp-camera-feed.ps1)
          port 20060      Open TV Control      modules\sony-tv-control.ps1
          port 4352       Open Projector Control  modules\pjlink-projector-control.ps1
          port 3001       Open Screen Control  modules\screentechnics-screen-control.ps1
          Sony PTZ camera    Open Camera Control  power, pan/tilt, zoom, presets and auto framing over
                                               VISCA over IP (UDP 52381). A device with port 80 open is
                                               asked its VISCA version (modules\sony-ptz-camera-control.ps1)
          Epson projector    Open Projector Control  a device with a web page on port 80 that names
                                               SEIKO EPSON as its server; power, source and AV mute
                                               over Web Control (modules\epson-projector-control.ps1)
          Grandview screen   Open Screen Control  a device with port 80 open, none of the other
                                               device ports and no Epson page is asked for
                                               Grandview's status page (modules\grandview-screen-control.ps1)
          Crestron switcher  Open Matrix Control  video routing on an HD-MD 4KZ-E switcher. A device
                                               with port 443 open is asked for Crestron's sign-in page;
                                               if it has one, the model, name, serial and MAC are read
                                               (modules\crestron-matrix-control.ps1)
          Extron switcher    Open Matrix Control  video and audio ties on an Extron matrix switcher. A
                                               device with port 23 open is read for Extron's telnet
                                               greeting (model, firmware), then asked its name, MAC
                                               and ties (modules\extron-matrix-control.ps1)
          LIFX light         Open Light Control   on/off, brightness, white and colour over the LIFX
                                               LAN protocol (UDP 56700, no sign-in). A device with no
                                               open TCP port is asked its LIFX version. Listed as
                                               "LIFX - <LIFX app name> - <model>", saved by Update
                                               Site File (modules\lifx-light-control.ps1)
          port 51443      Open MHI AC Control  MHI air conditioner through its WF-RAC Wi-Fi adapter
                                               (HTTPS): power, mode, set temperature, fan, swing
                                               (modules\mhi-aircon-control.ps1)
        The logoff tool, the MTR diagnostic, the TV, projector, screen and light remotes and the
        matrix windows open as windows of their own: the main window stays usable and several
        can be open at once. Closing the main window closes them.

    Passwords: the one documented for the device in data\<Client>.credentials.csv (git-ignored,
    made by the same import) is used first, then the defaults from remote-settings.psd1. PuTTY, RealVNC
    Viewer, the projector remotes and the matrix windows ask for a password only when the
    ones they were given are refused.
    Before a button is pressed the tool pings, opens TCP connections and sends one Dante name
    query. Selecting a device also asks it what it is (NetBIOS, reverse DNS, ARP and the
    device's own protocol), signed in with the documented or default sign-in where needed.
    Nothing on a device is changed until a button is pressed.

    Run: run-mtr_remote_management.bat
#>
param(
    [string]$DataFolder   = (Join-Path $PSScriptRoot 'data'),
    [string]$FirefoxExe   = 'C:\Program Files\Mozilla Firefox\firefox.exe',
    [string]$PuttyExe     = 'C:\Program Files\PuTTY\putty.exe',
    [string]$VncViewerExe = 'C:\Program Files\RealVNC\VNC Viewer\vncviewer.exe',
    [string]$DanteControllerExe = 'C:\Program Files\Audinate\Dante Controller\DanteController.exe',
    [string]$VlcExe       = 'C:\Program Files\VideoLAN\VLC\vlc.exe',
    [string]$QsysRoot     = 'C:\Program Files\QSC',
    [string]$GitRoot      = 'C:\GIT'
)

$ScriptVersion = '2026.12.11-001'

# Defaults, used when the client's register has nothing for the device. The passwords come from
# remote-settings.psd1 next to this script (git-ignored; copy remote-settings.example.psd1). Without
# that file the tool still runs: SSH, VNC and the device windows then ask for a password.
$DefaultVncPassword       = ''                # VNC on an MTR
$DefaultMtrAdminUser      = 'Admin'           # the local account on an MTR (logoff tool, diagnostic)
$DefaultMtrAdminPassword  = ''                # that account's usual password; tried before the general default below
$DefaultDeviceUsername    = 'admin'           # SSH
$DefaultDevicePassword    = ''                # SSH and other device sign-ins
$DefaultProjectorPassword = ''                # PJLink projectors
$DefaultQsysVersion       = '9.13.2'          # Q-SYS Designer to open when no version is documented or none matches
$remoteSettingsFile = Join-Path $PSScriptRoot 'remote-settings.psd1'
if (Test-Path -LiteralPath $remoteSettingsFile) {
    $remoteSettings = Import-PowerShellDataFile -LiteralPath $remoteSettingsFile
    foreach ($key in 'VncPassword', 'MtrAdminUser', 'MtrAdminPassword', 'DeviceUsername', 'DevicePassword', 'ProjectorPassword', 'QsysVersion') {
        if ($remoteSettings.ContainsKey($key)) { Set-Variable -Name "Default$key" -Value "$($remoteSettings[$key])" }
    }
}

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
[System.Windows.Forms.Application]::EnableVisualStyles()

. (Join-Path $PSScriptRoot 'modules\rtsp-camera-feed.ps1')
. (Join-Path $PSScriptRoot 'modules\qsys-core.ps1')
. (Join-Path $PSScriptRoot 'modules\crestron-matrix-control.ps1')     # for Get-CrestronDevice; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\extron-matrix-control.ps1')       # for Get-ExtronInfo; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\network-discovery.ps1')          # for the <Scan This Network> site entry
# Also loaded here for their scan lookups (Get-PjLinkInfo, Get-SonyDisplayInfo, Get-MtrSystemInfo);
# their windows still open through Start-ModuleWindow.
. (Join-Path $PSScriptRoot 'modules\pjlink-projector-control.ps1')
. (Join-Path $PSScriptRoot 'modules\sony-tv-control.ps1')
. (Join-Path $PSScriptRoot 'modules\sony-ptz-camera-control.ps1')    # for Get-SonyPtzInfo; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\mtr-logoff.ps1')
. (Join-Path $PSScriptRoot 'modules\grandview-screen-control.ps1')    # for Get-GrandviewInfo; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\epson-projector-control.ps1')     # for Get-EpsonInfo; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\lifx-light-control.ps1')          # for Get-LifxInfo; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\mhi-aircon-control.ps1')          # for Get-MhiAirconInfo; its window opens through Start-ModuleWindow
. (Join-Path $PSScriptRoot 'modules\netreg-import.ps1')               # Show-NetRegImport, behind the Import Site Data button
# A device module's window is opened by Start-ModuleWindow, which loads the module again in the
# window's own runspace; screentechnics-screen-control and mtr-diag-remote are loaded only there.
$ModuleFolder = Join-Path $PSScriptRoot 'modules'

# Ports checked on the selected device, in this order.
$Ports = [ordered]@{
    21    = 'FTP'
    22    = 'SSH'
    23    = 'Telnet'
    80    = 'HTTP'
    135   = 'RPC'
    443   = 'HTTPS'
    445   = 'SMB'
    554   = 'RTSP'
    1024  = 'Panasonic projector control'
    1319  = 'AMX ICSP'
    1515  = 'Samsung display (MDC)'
    1702  = 'Q-SYS ECP'
    1710  = 'Q-SYS QRC'
    1883  = 'MQTT'
    2202  = 'Shure control'
    3001  = 'Screen Technics control'
    3002  = 'Christie projector'
    3389  = 'RDP'
    3629  = 'Epson projector'
    4352  = 'PJLink'
    4998  = 'Global Cache iTach'
    5000  = 'Kramer Protocol 3000 / Philips display'
    5900  = 'VNC'
    5960  = 'NDI'
    5961  = 'NDI (control)'
    5985  = 'WinRM'
    5986  = 'WinRM (HTTPS)'
    6107  = 'Lightware LW3'
    7142  = 'NEC display'
    8000  = 'HTTP (alt)'
    8080  = 'HTTP (alt)'
    8081  = 'HTTP (alt)'
    8443  = 'HTTPS (alt)'
    8554  = 'RTSP (alt)'
    8888  = 'HTTP (alt)'
    9761  = 'LG display'
    10001 = 'Lightware LW2'
    10008 = 'Sharp display'
    20060 = 'Sony simple IP control'
    22023 = 'Extron SSH'
    41794 = 'Crestron CIP'
    41795 = 'Crestron console'
    41796 = 'Crestron secure CIP'
    41797 = 'Crestron secure console'
    51443 = 'MHI air conditioner (WF-RAC)'
    53484 = 'Sony projector (SDCP)'
    53595 = 'Sony projector (ADCP)'
}
$PingTimeoutMs  = 1500
$PortTimeoutMs  = 2000
$ScanMinimumMs  = 600     # a scan lasts at least this long, so the Dante answer has time to arrive
$PingEverySecs  = 10

# The tool's own log: logs\yyyy-MM-dd_mtr_remote_management.log in the tool's folder. One line per
# event: start and close, site / room / device picked, each button, status bar messages (not the
# ping counts), each device scan, the network scan, and errors. Module windows write to the same
# file with a tag ([logoff], [diag]), so one file holds the whole run in order. Every line goes
# through [MtrToolWindows]::Log (below), which locks the file, because module windows run on
# threads of their own. A log that cannot be written never stops the tool.
function Write-ToolLog {
    param([string]$Text)
    [MtrToolWindows]::Log($Text)
}
# 'Name (IP)' of a device, for the log.
function Format-LogDevice { param($Device) if (-not $Device) { return '(none)' }; if ("$($Device.Description)" -and "$($Device.Description)" -ne "$($Device.IP)") { "$($Device.Description) ($($Device.IP))" } else { "$($Device.IP)" } }

# One row per device: Client, Room, Description, Model, IP, Hostname, MAC, Notes.
# Sign-ins (Client, Room, Description, IP, Username, Password), local to this PC.
# Read at start and again after Import Site Data writes a site.
function Read-SiteData {
    $script:AllDevices = @()
    $script:AllCredentials = @()
    $script:DiscoveredSites = @()     # sites saved from a network scan (discovered-*.csv), not a client's register
    if (Test-Path -LiteralPath $DataFolder) {
        $script:AllDevices = @(Get-ChildItem -LiteralPath $DataFolder -Filter *.csv | Where-Object { $_.Name -notlike '*.credentials.csv' -and $_.Name -notlike '*.mtr-accounts.csv' } | Sort-Object Name | ForEach-Object {
            $rows = @(Import-Csv -LiteralPath $_.FullName)
            if ($_.Name -like 'discovered-*') { $script:DiscoveredSites += @($rows | ForEach-Object { "$($_.Client)" } | Select-Object -Unique) }
            $rows
        })
        $script:AllCredentials = @(Get-ChildItem -LiteralPath $DataFolder -Filter *.credentials.csv | ForEach-Object { Import-Csv -LiteralPath $_.FullName })
    }
}
Read-SiteData
$script:StartLine = "START v$ScriptVersion as $env:USERNAME on $env:COMPUTERNAME - $(@($script:AllDevices).Count) devices in $(@($script:AllDevices | ForEach-Object { $_.Client } | Select-Object -Unique).Count) site(s)"

$script:Devices   = @()    # devices of the selected room; each has .State and .PingTask
$script:MyAddresses = @([System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() })
$script:Scan      = $null  # port check in progress
$script:LastPing  = [datetime]::MinValue
$script:VncFolder = Join-Path (Get-Item -LiteralPath $env:TEMP).FullName 'mtr_remote_management'

function Start-Pings {
    foreach ($d in $script:Devices) {
        if ($d.PingTask) { continue }
        try { $d.PingTask = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($d.IP, $PingTimeoutMs) }
        catch { $d.State = 'offline' }
    }
    $script:LastPing = Get-Date
}

function Stop-Scan {
    if ($script:Scan) {
        foreach ($p in $script:Scan.Probes) { $p.Client.Close() }
        if ($script:Scan.Dante) { $script:Scan.Dante.Close() }
        if ($script:Scan.NetBios) { $script:Scan.NetBios.Close() }
    }
    $script:Scan = $null
}

# Helpers for the module windows' threads.
#   CloseAll      asks every window this program still has open to close (WM_CLOSE), so each one
#                 runs its own closing steps. Used when the main window closes.
#   GuardThread   a window's timer cannot run once its PowerShell pipeline has been stopped;
#                 Windows Forms would then show a "pipeline has been stopped" error box on every
#                 tick. This ends that window quietly instead. Other errors keep the usual box.
Add-Type -ReferencedAssemblies System.Windows.Forms -TypeDefinition @"
using System; using System.Diagnostics; using System.Runtime.InteropServices; using System.Windows.Forms;
public static class MtrToolWindows {
    delegate bool EnumProc(IntPtr h, IntPtr l);
    [DllImport("user32.dll")] static extern bool EnumWindows(EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern uint GetWindowThreadProcessId(IntPtr h, out uint pid);
    [DllImport("user32.dll")] static extern bool IsWindowVisible(IntPtr h);
    [DllImport("user32.dll")] static extern bool PostMessage(IntPtr h, uint msg, IntPtr w, IntPtr l);
    public static int CloseAll() {
        uint me = (uint)Process.GetCurrentProcess().Id; int n = 0;
        EnumWindows(delegate(IntPtr h, IntPtr l) { uint p; GetWindowThreadProcessId(h, out p); if (p == me && IsWindowVisible(h)) { PostMessage(h, 0x0010, IntPtr.Zero, IntPtr.Zero); n++; } return true; }, IntPtr.Zero);
        return n;
    }
    [DllImport("user32.dll", CharSet = CharSet.Unicode)] static extern IntPtr SendMessage(IntPtr h, int msg, IntPtr w, string l);
    // Grey hint text in an empty TextBox (EM_SETCUEBANNER).
    public static void SetCue(TextBox box, string text) { SendMessage(box.Handle, 0x1501, (IntPtr)1, text); }
    public static string LogDir;
    public static void Log(string text) {
        try {
            if (string.IsNullOrEmpty(LogDir)) return;
            System.IO.Directory.CreateDirectory(LogDir);
            string stamp = DateTime.Now.ToString("yyyy-MM-dd HH:mm:ss");
            string file = System.IO.Path.Combine(LogDir, DateTime.Now.ToString("yyyy-MM-dd") + "_mtr_remote_management.log");
            var lines = new System.Collections.Generic.List<string>();
            foreach (string line in text.Replace("\r\n", "\n").Split('\n')) lines.Add(stamp + "  " + line);
            lock (typeof(MtrToolWindows)) { System.IO.File.AppendAllLines(file, lines, System.Text.Encoding.ASCII); }
        } catch { }
    }
    // Brings a module window to the front: the top visible window of that window's thread (a message
    // box open on it wins, as it is enabled and the window under it is not). False = none shown yet.
    [DllImport("kernel32.dll")] static extern uint GetCurrentThreadId();
    [DllImport("user32.dll")] static extern bool EnumThreadWindows(uint t, EnumProc f, IntPtr l);
    [DllImport("user32.dll")] static extern bool IsWindowEnabled(IntPtr h);
    [DllImport("user32.dll")] static extern bool IsIconic(IntPtr h);
    [DllImport("user32.dll")] static extern bool ShowWindow(IntPtr h, int cmd);
    [DllImport("user32.dll")] static extern bool SetForegroundWindow(IntPtr h);
    public static uint ThreadId() { return GetCurrentThreadId(); }
    public static bool Activate(uint threadId) {
        IntPtr found = IntPtr.Zero, first = IntPtr.Zero;
        EnumThreadWindows(threadId, delegate(IntPtr h, IntPtr l) {
            if (!IsWindowVisible(h)) return true;
            if (first == IntPtr.Zero) first = h;
            if (IsWindowEnabled(h)) { found = h; return false; }
            return true;
        }, IntPtr.Zero);
        if (found == IntPtr.Zero) found = first;
        if (found == IntPtr.Zero) return false;
        if (IsIconic(found)) ShowWindow(found, 9);    // SW_RESTORE
        SetForegroundWindow(found);
        return true;
    }
    public static void GuardThread() {
        Application.ThreadException += delegate(object s, System.Threading.ThreadExceptionEventArgs e) {
            if (e.Exception.GetType().Name == "PipelineStoppedException") { Application.ExitThread(); return; }
            Log("ERROR (unhandled) " + e.Exception.ToString());
            using (var box = new ThreadExceptionDialog(e.Exception)) { if (box.ShowDialog() == DialogResult.Abort) Application.Exit(); }
        };
    }
}
"@
[MtrToolWindows]::LogDir = Join-Path $PSScriptRoot 'logs'
[MtrToolWindows]::GuardThread()
Write-ToolLog $script:StartLine

# Opens a module's window on a thread of its own, so the main window stays usable while it is
# open and several can be open together. $Module is the file in modules\, $Command the Show-...
# function in it, $Arguments its parameters.
# One window per tool per device: when that tool's window for that address is
# still open, it is brought to the front instead. The same tool on another device opens as usual.
$script:ModuleWindows = @()
function Start-ModuleWindow {
    param([string]$Module, [string]$Command, [hashtable]$Arguments)
    $key = "$Command|$($Arguments.Address)"
    $script:ModuleWindows = @($script:ModuleWindows | Where-Object { -not $_.Handle.IsCompleted })
    $open = $script:ModuleWindows | Where-Object { $_.Key -eq $key } | Select-Object -First 1
    if ($open) {
        $shown = $open.Slot.ThreadId -and [MtrToolWindows]::Activate([uint32]$open.Slot.ThreadId)
        Write-ToolLog "WINDOW $Command$(if ($Arguments.Address) { " for $($Arguments.Address)" }) already open - $(if ($shown) { 'brought to the front' } else { 'still opening' })"
        return
    }
    Write-ToolLog "WINDOW $Command ($Module)$(if ($Arguments.Address) { " for $($Arguments.Address)" })"
    $slot = [hashtable]::Synchronized(@{ ThreadId = 0 })
    $runspace = [runspacefactory]::CreateRunspace()
    $runspace.ApartmentState = 'STA'
    $runspace.ThreadOptions  = 'ReuseThread'
    $runspace.Open()
    $shell = [powershell]::Create()
    $shell.Runspace = $runspace
    [void]$shell.AddScript({
        param($File, $Command, $Arguments, $Slot)
        $Slot.ThreadId = [MtrToolWindows]::ThreadId()
        Add-Type -AssemblyName System.Windows.Forms
        Add-Type -AssemblyName System.Drawing
        [System.Windows.Forms.Application]::EnableVisualStyles()
        [MtrToolWindows]::GuardThread()
        try { . $File; & $Command @Arguments }
        catch { [MtrToolWindows]::Log("ERROR $Command could not open: $($_.Exception.Message)"); [void][System.Windows.Forms.MessageBox]::Show("$Command could not open:`n$($_.Exception.Message)", 'MTR Remote Management Tool', 'OK', 'Warning') }
    }).AddArgument((Join-Path $ModuleFolder $Module)).AddArgument($Command).AddArgument($Arguments).AddArgument($slot)
    $script:ModuleWindows = @($script:ModuleWindows) + @([pscustomobject]@{ Key = $key; Slot = $slot; Shell = $shell; Handle = $shell.BeginInvoke() })
}

# Starts a program, or says which one is missing.
function Start-Tool {
    param([string]$Path, [string]$Arguments, [string]$What)
    if (-not (Test-Path -LiteralPath $Path)) {
        Write-ToolLog "ERROR $What not found at $Path"
        [void][System.Windows.Forms.MessageBox]::Show($form, "$What was not found at:`n$Path", $form.Text, 'OK', 'Warning')
        return
    }
    Write-ToolLog "PROGRAM $What - $Path"
    if ($Arguments) { Start-Process -FilePath $Path -ArgumentList $Arguments } else { Start-Process -FilePath $Path }
}

function Get-DeviceCredential {
    param($Device)
    Update-SiteCredentials
    $script:AllCredentials | Where-Object { $_.Client -eq $Device.Client -and $_.IP -eq $Device.IP -and $_.Description -eq $Device.Description } | Select-Object -First 1
}

# Re-reads the sign-in files when one has changed since they were read: the logoff and diagnostic
# windows save a typed sign-in that worked (Save-MtrSignIn in modules\mtr-logoff.ps1).
$script:CredentialStamp = $null
function Update-SiteCredentials {
    $files = @(Get-ChildItem -LiteralPath $DataFolder -Filter *.credentials.csv -ErrorAction SilentlyContinue)
    $stamp = ($files | ForEach-Object { "$($_.Name)/$($_.LastWriteTimeUtc.Ticks)" }) -join '|'
    if ($null -ne $script:CredentialStamp -and $stamp -eq $script:CredentialStamp) { return }
    $script:CredentialStamp = $stamp
    $script:AllCredentials = @($files | ForEach-Object { Import-Csv -LiteralPath $_.FullName })
}

# Where a typed sign-in that worked on a site device is saved: data\<Client>.credentials.csv.
# $null for a device that is not from a site file (a scanned or typed address).
function Get-SignInSaveTarget {
    param($Device)
    if (-not "$($Device.Client)") { return $null }
    @{ File = (Join-Path $DataFolder "$($Device.Client).credentials.csv"); Client = "$($Device.Client)"; Room = "$($Device.Room)"; Description = "$($Device.Description)"; IP = "$($Device.IP)" }
}

# Writes a VNC password file (the 8-byte obfuscated form vncviewer -passwd reads) and returns its path.
# The files are removed when the tool closes.
function New-VncPasswordFile {
    param([string]$Password, [string]$Address)
    if (-not (Test-Path -LiteralPath $script:VncFolder)) { New-Item -ItemType Directory -Path $script:VncFolder | Out-Null }
    [byte[]]$key = 23, 82, 107, 6, 35, 78, 88, 7
    $reversed = foreach ($b in $key) { $r = 0; for ($i = 0; $i -lt 8; $i++) { if ($b -band (1 -shl $i)) { $r = $r -bor (1 -shl (7 - $i)) } }; [byte]$r }
    $plain = New-Object byte[] 8
    $bytes = [System.Text.Encoding]::ASCII.GetBytes($Password)
    [Array]::Copy($bytes, $plain, [math]::Min(8, $bytes.Length))
    $des = New-Object System.Security.Cryptography.DESCryptoServiceProvider
    $des.Mode = 'ECB'; $des.Padding = 'None'; $des.Key = [byte[]]$reversed
    $path = Join-Path $script:VncFolder "$Address.vncpw"
    [System.IO.File]::WriteAllBytes($path, $des.CreateEncryptor().TransformFinalBlock($plain, 0, 8))
    $des.Dispose()
    $path
}

# The buttons a device gets, from its open ports: label + what the click does.
function Get-DeviceActions {
    param($Device, [int[]]$OpenPorts, [bool]$Dante)
    $actions = @()
    if ($OpenPorts -contains 80 -or $OpenPorts -contains 443) {
        $url = if ($OpenPorts -contains 80) { "http://$($Device.IP)/" } else { "https://$($Device.IP)/" }
        $actions += [pscustomobject]@{ Label = 'Open Webmin'; Arg = $url; Run = { param($d, $arg) Start-Tool -Path $FirefoxExe -Arguments $arg -What 'Firefox' } }
    }
    if ($OpenPorts -contains 22) {
        $actions += [pscustomobject]@{ Label = 'Open SSH Connection'; Arg = $null; Run = {
            param($d, $arg)
            $cred = Get-DeviceCredential -Device $d
            $user = if ($cred -and $cred.Username) { $cred.Username } else { $DefaultDeviceUsername }
            $target = "$user@$($d.IP)"
            $password = if ($cred -and $cred.Password) { $cred.Password } else { $DefaultDevicePassword }
            $arguments = if ($password) { '-ssh {0} -pw "{1}"' -f $target, ($password -replace '"', '\"') } else { "-ssh $target" }
            Start-Tool -Path $PuttyExe -Arguments $arguments -What 'PuTTY'
        } }
    }
    if ($OpenPorts -contains 23) {
        $actions += [pscustomobject]@{ Label = 'Open Telnet Connection'; Arg = "-telnet $($Device.IP)"; Run = { param($d, $arg) Start-Tool -Path $PuttyExe -Arguments $arg -What 'PuTTY' } }
    }
    if ($Dante) {
        $actions += [pscustomobject]@{ Label = 'Open Dante Controller'; Arg = $null; Run = { param($d, $arg) Start-Tool -Path $DanteControllerExe -What 'Dante Controller' } }
    }
    if ($OpenPorts -contains 1710) {
        $wanted = Get-QsysVersionWanted -Device $Device
        $designer = Get-QsysDesigner -Wanted $(if ($wanted) { $wanted.Version })
        $path = if ($designer) { $designer.Path } else { Join-Path $QsysRoot 'Q-SYS Designer\Q-Sys Designer.exe' }
        $label = if ($designer) { "Open Q-SYS Designer $($designer.Version)" } else { 'Open Q-SYS Designer' }
        $actions += [pscustomobject]@{ Label = $label; Arg = $path; Run = { param($d, $arg) Start-Tool -Path $arg -What 'Q-SYS Designer' } }
    }
    if ($OpenPorts -contains 5900) {
        $actions += [pscustomobject]@{ Label = 'Open VNC Remote'; Arg = $Device.IP; Run = {
            param($d, $arg)
            $cred = Get-DeviceCredential -Device $d
            $password = if ($cred -and $cred.VncPassword) { $cred.VncPassword } else { $DefaultVncPassword }
            if ($password) {
                $file = New-VncPasswordFile -Password $password -Address $d.IP
                Start-Tool -Path $VncViewerExe -Arguments ('-passwd "{0}" {1}' -f $file, $arg) -What 'RealVNC Viewer'
            }
            else { Start-Tool -Path $VncViewerExe -Arguments $arg -What 'RealVNC Viewer' }
        } }
    }
    if ($OpenPorts -contains 5985) {
        $actions += [pscustomobject]@{ Label = 'Open Logoff Tool'; Arg = $null; Run = {
            param($d, $arg)
            # A sign-in that worked in this run first, then the documented Admin password, then the
            # default; the window asks only if all are refused.
            $cred = Get-DeviceCredential -Device $d
            $known = Get-SessionSignIn -Kind 'winrm' -Device $d
            $user = if ($known -and $known.Username) { $known.Username } elseif ($cred -and $cred.Username) { $cred.Username } else { $DefaultMtrAdminUser }
            $passwords = @($(if ($known) { $known.Password }); $(if ($cred) { $cred.Password }); $DefaultMtrAdminPassword; $DefaultDevicePassword) | Where-Object { $_ }
            Start-ModuleWindow -Module 'mtr-logoff.ps1' -Command 'Show-MtrLogoff' -Arguments @{ Address = $d.IP; Name = $d.Description; Username = $user; Passwords = @($passwords); SaveTo = (Get-SignInSaveTarget -Device $d) }
        } }
    }
    if ($OpenPorts -contains 5985) {
        $actions += [pscustomobject]@{ Label = 'Run MTR Diagnostic'; Arg = $null; Run = {
            param($d, $arg)
            $cred = Get-DeviceCredential -Device $d
            $known = Get-SessionSignIn -Kind 'winrm' -Device $d
            $user = if ($known -and $known.Username) { $known.Username } elseif ($cred -and $cred.Username) { $cred.Username } else { $DefaultMtrAdminUser }
            $passwords = @($(if ($known) { $known.Password }); $(if ($cred) { $cred.Password }); $DefaultMtrAdminPassword; $DefaultDevicePassword) | Where-Object { $_ }
            $diagFolder = Join-Path (Split-Path $PSScriptRoot -Parent) 'mtr_diag'
            Start-ModuleWindow -Module 'mtr-diag-remote.ps1' -Command 'Show-MtrDiagRemote' -Arguments @{ Address = $d.IP; Name = $d.Description; Username = $user; Passwords = @($passwords); DiagScript = (Join-Path $diagFolder 'mtr_diag.ps1'); OutDir = (Join-Path $PSScriptRoot 'logs\mtr_diag_logs'); SaveTo = (Get-SignInSaveTarget -Device $d) }
        } }
    }
    if ($OpenPorts -contains 554) {
        $actions += [pscustomobject]@{ Label = 'Open Camera Feed'; Arg = $null; Run = {
            param($d, $arg)
            # Documented sign-in first, then the defaults; VLC asks only if the camera refuses them all.
            $cred = Get-DeviceCredential -Device $d
            $signIns = @(
                $(if ($cred -and $cred.Username) { [pscustomobject]@{ Username = $cred.Username; Password = $cred.Password } })
                [pscustomobject]@{ Username = 'root'; Password = $DefaultDevicePassword }
                [pscustomobject]@{ Username = $DefaultDeviceUsername; Password = $DefaultDevicePassword }
            ) | Where-Object { $_ }
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $feed = Get-RtspFeed -Address $d.IP -Description $d.Description -Model $d.Model -SignIns $signIns
            $form.Cursor = [System.Windows.Forms.Cursors]::Default
            Start-Tool -Path $VlcExe -Arguments ('{0} "{1}"' -f $RtspVlcOptions, $feed.Url) -What 'VLC'
        } }
    }
    if ($OpenPorts -contains 20060) {
        $actions += [pscustomobject]@{ Label = 'Open TV Control'; Arg = $null; Run = { param($d, $arg) Start-ModuleWindow -Module 'sony-tv-control.ps1' -Command 'Show-SonyTvControl' -Arguments @{ Address = $d.IP; Name = $d.Description } } }
    }
    if ($OpenPorts -contains 4352) {
        $actions += [pscustomobject]@{ Label = 'Open Projector Control'; Arg = $null; Run = {
            param($d, $arg)
            # Documented password first, then the defaults, then none; the window asks only if all are refused.
            $cred = Get-DeviceCredential -Device $d
            $known = Get-SessionSignIn -Kind 'pjlink' -Device $d
            $passwords = @(@($(if ($known) { $known.Password }); $(if ($cred) { $cred.Password }); $DefaultProjectorPassword; $DefaultDevicePassword) | Where-Object { $_ } | Select-Object -Unique) + @('')
            Start-ModuleWindow -Module 'pjlink-projector-control.ps1' -Command 'Show-PjLinkControl' -Arguments @{ Address = $d.IP; Name = $d.Description; Passwords = @($passwords) }
        } }
    }
    if ($OpenPorts -contains 3001) {
        $actions += [pscustomobject]@{ Label = 'Open Screen Control'; Arg = $null; Run = { param($d, $arg) Start-ModuleWindow -Module 'screentechnics-screen-control.ps1' -Command 'Show-ScreenTechnicsControl' -Arguments @{ Address = $d.IP; Name = $d.Description } } }
    }
    if ($OpenPorts -contains 51443) {
        $actions += [pscustomobject]@{ Label = 'Open MHI AC Control'; Arg = $null; Run = { param($d, $arg) Start-ModuleWindow -Module 'mhi-aircon-control.ps1' -Command 'Show-MhiAirconControl' -Arguments @{ Address = $d.IP; Name = $d.Description } } }
    }
    # A Sony PTZ camera found by the scan (it answered the VISCA over IP version inquiry).
    if ($Device.PSObject.Properties['SonyPtz'] -and $Device.SonyPtz) {
        $actions += [pscustomobject]@{ Label = 'Open Camera Control'; Arg = $null; Run = { param($d, $arg) Start-ModuleWindow -Module 'sony-ptz-camera-control.ps1' -Command 'Show-SonyPtzControl' -Arguments @{ Address = $d.IP; Name = $d.Description } } }
    }
    # A Grandview screen controller found by the scan (it answers on port 80 only).
    if ($Device.PSObject.Properties['Grandview'] -and $Device.Grandview) {
        $actions += [pscustomobject]@{ Label = 'Open Screen Control'; Arg = $null; Run = { param($d, $arg) Start-ModuleWindow -Module 'grandview-screen-control.ps1' -Command 'Show-GrandviewControl' -Arguments @{ Address = $d.IP; Name = $d.Description } } }
    }
    # A LIFX light found by the scan (it answered the LIFX version query on UDP 56700).
    if ($Device.PSObject.Properties['Lifx'] -and $Device.Lifx) {
        $actions += [pscustomobject]@{ Label = 'Open Light Control'; Arg = $null; Run = { param($d, $arg) Start-ModuleWindow -Module 'lifx-light-control.ps1' -Command 'Show-LifxControl' -Arguments @{ Address = $d.IP; Name = $d.Description } } }
    }
    # An Epson projector with Web Control found by the scan (port 80, PJLink usually off).
    if ($Device.PSObject.Properties['Epson'] -and $Device.Epson) {
        $actions += [pscustomobject]@{ Label = 'Open Projector Control'; Arg = $null; Run = {
            param($d, $arg)
            # Documented password first, then the defaults; the window asks only if all are refused.
            $cred = Get-DeviceCredential -Device $d
            $passwords = @(@($(if ($cred) { $cred.Password }), $DefaultProjectorPassword, $DefaultDevicePassword) | Where-Object { $_ } | Select-Object -Unique)
            Start-ModuleWindow -Module 'epson-projector-control.ps1' -Command 'Show-EpsonControl' -Arguments @{ Address = $d.IP; Name = $d.Description; Passwords = @($passwords) }
        } }
    }
    # A Crestron web device found by the scan: an HD-MD switcher, or one that refused the sign-ins
    # (the window then asks for one and says what the device is).
    if ($Device.PSObject.Properties['Crestron'] -and $Device.Crestron -and (-not $Device.Crestron.SignedIn -or "$($Device.Crestron.Model)" -like 'HD-MD*')) {
        $actions += [pscustomobject]@{ Label = 'Open Matrix Control'; Arg = $null; Run = {
            param($d, $arg)
            Start-ModuleWindow -Module 'crestron-matrix-control.ps1' -Command 'Show-CrestronMatrix' -Arguments @{ Address = $d.IP; Name = $d.Description; SignIns = @(Get-CrestronSignIns -Device $d) }
        } }
    }
    # An Extron device found by the scan: a matrix switcher, or one that wants a telnet password
    # (the window then asks for it and says whether the device lists ties).
    if ($Device.PSObject.Properties['Extron'] -and $Device.Extron -and ($Device.Extron.IsMatrix -or $Device.Extron.NeedsPassword)) {
        $actions += [pscustomobject]@{ Label = 'Open Matrix Control'; Arg = $null; Run = {
            param($d, $arg)
            # Sent only if the switcher asks: documented password first, then the default.
            $cred = Get-DeviceCredential -Device $d
            $passwords = @(@($(if ($cred) { $cred.Password }), $DefaultDevicePassword) | Where-Object { $_ } | Select-Object -Unique)
            Start-ModuleWindow -Module 'extron-matrix-control.ps1' -Command 'Show-ExtronMatrix' -Arguments @{ Address = $d.IP; Name = $d.Description; Passwords = @($passwords) }
        } }
    }
    $actions
}

# Sign-ins for the scan's device lookups (projector, MTR, Crestron switcher).
# $script:SessionSignIns["<kind>|<address>"] holds, until the tool is closed, the sign-in that
# worked for a device - or 'declined' when the box below was cancelled, so the next scan does not
# ask again (Rescan and Check clear that). Nothing is written to disk.
$script:SessionSignIns = @{}
$script:Asking = $false
function Get-SessionSignIn {
    param([string]$Kind, $Device)
    $known = $script:SessionSignIns["$Kind|$($Device.IP)"]
    if ($known -and $known -isnot [string]) { $known }
}

# The box that asks. -WithUsername adds an editable username. Returns Username + Password, or $null.
function Read-ScanSignIn {
    param($Device, [string]$What, [string]$Username, [switch]$WithUsername)
    $ask = New-Object System.Windows.Forms.Form
    $ask.Text = 'Sign-in needed'
    $ask.StartPosition = 'CenterParent'; $ask.FormBorderStyle = 'FixedDialog'; $ask.MaximizeBox = $false; $ask.MinimizeBox = $false
    $top = if ($WithUsername) { 110 } else { 82 }
    $ask.ClientSize = New-Object System.Drawing.Size(360, ($top + 68))
    $label = New-Object System.Windows.Forms.Label
    $who = if ("$($Device.Description)" -eq "$($Device.IP)") { $Device.IP } else { "$($Device.Description) ($($Device.IP))" }
    $label.Text = "The documented and default sign-ins were refused.`n$What for ${who}:`nCancel skips this lookup."
    $label.Location = New-Object System.Drawing.Point(12, 10); $label.Size = New-Object System.Drawing.Size(336, 62)
    $user = New-Object System.Windows.Forms.TextBox
    $user.Text = $Username; $user.Location = New-Object System.Drawing.Point(12, 78); $user.Size = New-Object System.Drawing.Size(336, 22); $user.Visible = [bool]$WithUsername
    $box = New-Object System.Windows.Forms.TextBox
    $box.UseSystemPasswordChar = $true; $box.Location = New-Object System.Drawing.Point(12, ($top - 4)); $box.Size = New-Object System.Drawing.Size(336, 22)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'; $ok.DialogResult = 'OK'; $ok.Location = New-Object System.Drawing.Point(192, ($top + 32)); $ok.Size = New-Object System.Drawing.Size(75, 24)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.DialogResult = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(273, ($top + 32)); $cancel.Size = New-Object System.Drawing.Size(75, 24)
    $ask.Controls.AddRange(@($label, $user, $box, $ok, $cancel))
    $ask.AcceptButton = $ok; $ask.CancelButton = $cancel
    $ask.Add_Shown({ $box.Focus() })
    $result = $ask.ShowDialog($form)
    $answer = [pscustomobject]@{ Username = $user.Text.Trim(); Password = $box.Text }
    $ask.Dispose()
    if ($result -eq 'OK') { $answer } else { $null }
}

# Runs a lookup with each sign-in in turn; when the device refuses them all, asks, and keeps
# asking until one works or the box is cancelled. $Try gets (username, password, device) and
# returns the result, 'REFUSED', or $null when the device did not answer. The sign-in that worked
# is remembered for this run.
function Resolve-ScanSignIn {
    param($Device, [string]$Kind, [string]$What, $SignIns = @(), [scriptblock]$Try, [switch]$WithUsername)
    $key = "$Kind|$($Device.IP)"
    if ($script:SessionSignIns[$key] -is [string]) { return $null }      # declined earlier
    $refused = $false
    foreach ($signIn in @($SignIns)) {
        $result = & $Try "$($signIn.Username)" "$($signIn.Password)" $Device
        if ($result -is [string] -and $result -eq 'REFUSED') { $refused = $true; continue }
        if ($result) { $script:SessionSignIns[$key] = [pscustomobject]@{ Username = "$($signIn.Username)"; Password = "$($signIn.Password)" } }
        return $result
    }
    if (-not $refused) { return $null }
    $suggest = "$(@($SignIns | Where-Object { $_.Username } | Select-Object -First 1).Username)"
    while ($true) {
        $script:Asking = $true      # the scan timer stands still while the box is up
        $form.Cursor = [System.Windows.Forms.Cursors]::Default
        try { $typed = Read-ScanSignIn -Device $Device -What $What -Username $suggest -WithUsername:$WithUsername } finally { $script:Asking = $false }
        if ($null -eq $typed) { $script:SessionSignIns[$key] = 'declined'; return $null }
        $result = & $Try $typed.Username $typed.Password $Device
        if ($result -is [string] -and $result -eq 'REFUSED') { $suggest = $typed.Username; continue }
        if ($result) { $script:SessionSignIns[$key] = $typed }
        # A Windows sign-in typed here is also saved to the site's sign-in file, as the logoff and
        # diagnostic windows do, so the next run does not ask again.
        if ($result -and $Kind -eq 'winrm') { Save-MtrSignIn -SaveTo (Get-SignInSaveTarget -Device $Device) -Username $typed.Username -Password $typed.Password -Tag scan }
        return $result
    }
}

# Forgets a cancelled sign-in box for one address, so an explicit Rescan or Check asks again.
function Clear-DeclinedSignIn {
    param([string]$Address)
    foreach ($key in @($script:SessionSignIns.Keys)) { if ($key -like "*|$Address" -and $script:SessionSignIns[$key] -is [string]) { $script:SessionSignIns.Remove($key) } }
}

# The sign-ins to try on a Crestron device: one that worked earlier in this run, the documented
# one, then the default.
function Get-CrestronSignIns {
    param($Device)
    $cred = Get-DeviceCredential -Device $Device
    @(
        (Get-SessionSignIn -Kind 'crestron' -Device $Device)
        $(if ($cred -and $cred.Username) { [pscustomobject]@{ Username = $cred.Username; Password = $cred.Password } })
        [pscustomobject]@{ Username = $DefaultDeviceUsername; Password = $DefaultDevicePassword }
    ) | Where-Object { $_ }
}

function Show-Actions {
    param($Device)
    $wanted = @($Device.Actions | ForEach-Object { $_.Label }) -join '|'
    $shown  = @($actionPanel.Controls | ForEach-Object { $_.Text }) -join '|'
    if ($script:ActionsDevice -eq $Device -and $wanted -eq $shown) { return }
    $script:ActionsDevice = $Device
    $actionPanel.Controls.Clear()
    foreach ($a in @($Device.Actions)) {
        $button        = New-Object System.Windows.Forms.Button
        $button.Text   = $a.Label
        $button.Size   = New-Object System.Drawing.Size(170, 28)
        $button.Margin = New-Object System.Windows.Forms.Padding(0, 0, 0, 6)
        $button.Tag    = [pscustomobject]@{ Action = $a; Device = $Device }
        $button.Add_Click({
            param($sender, $e)
            Write-ToolLog "BUTTON '$($sender.Tag.Action.Label)' on $(Format-LogDevice $sender.Tag.Device)"
            try { & $sender.Tag.Action.Run $sender.Tag.Device $sender.Tag.Action.Arg }
            catch { Write-ToolLog "ERROR '$($sender.Tag.Action.Label)' on $(Format-LogDevice $sender.Tag.Device): $($_.Exception.Message)"; throw }
        })
        $actionPanel.Controls.Add($button)
    }
}

# What was looked up live about a device is kept apart from what the network register says:
# $Device.Live[<name>] = Value + Source. Names: Hostname, Model, Serial, Firmware, MAC, SwitchPort (LAN A),
# and MAC_B, SwitchPort_B, Address_B, Link_B (LAN B). A value is replaced only by a better
# source (lower number below).
$FactRank = @{ 'device' = 1; 'NetBIOS' = 2; 'Reverse DNS' = 3; 'Dante' = 4; 'ARP Lookup' = 5 }
function Set-DeviceFact {
    param($Device, [string]$Name, [string]$Value, [string]$Source)
    if (-not "$Value".Trim()) { return }
    $have = $Device.Live[$Name]
    if ($have -and $FactRank[$have.Source] -le $FactRank[$Source]) { return }
    $Device.Live[$Name] = [pscustomobject]@{ Value = "$Value".Trim(); Source = $Source }
}

# One detail as text: the register's value and the live one, with a flag when a site is selected
# and they do not agree.
#   no site:                     <live>  (from <source>)
#   register = live:             <register>
#   register blank, live found:  <live>  (from <source>)   !!! Missing from NetReg
#   both, different:             <register>   !!! NetReg Mismatch: <live>  (from <source>)
# -Kind decides what counts as the same: mac ignores separators and case, host compares the
# first label without case, text ignores case, spaces and hyphens.
# -NoMissingFlag: a value the register lacks is shown as "<live>  (from <source>)" with no flag
# (firmware: registers often leave it out).
function Format-DeviceFact {
    param($Device, [string]$Name, [string]$Kind = 'text', [switch]$LiveOnly, [switch]$NoMissingFlag)
    $register = "$($Device.$Name)".Trim()
    $live = $Device.Live[$Name]
    if (-not $live) { return $register }
    $found = "$($live.Value)  (from $($live.Source))"
    if (-not $Device.Client -or $LiveOnly) { return $found }      # -LiveOnly: a state the register does not record
    if (-not $register) { if ($NoMissingFlag) { return $found } else { return "$found   !!! Missing from NetReg" } }
    $clean = {
        param([string]$Text)
        switch ($Kind) {
            'mac'   { ($Text -replace '[^0-9A-Fa-f]', '').ToUpper() }
            'host'  { ($Text -split '\.')[0].ToLower() }
            default { ($Text -replace '[\s\-_]', '').ToLower() }
        }
    }
    if ((& $clean $register) -eq (& $clean $live.Value)) { return $register }
    "$register   !!! NetReg Mismatch: $found"
}

function Start-Scan {
    param($Device)
    Stop-Scan
    $Device.Live = @{}      # looked up again on every scan
    $probes = foreach ($entry in $Ports.GetEnumerator()) {
        $client = New-Object System.Net.Sockets.TcpClient
        $task = $null
        try { $task = $client.ConnectAsync($Device.IP, [int]$entry.Key) } catch { }
        [pscustomobject]@{ Port = [int]$entry.Key; Name = $entry.Value; Client = $client; Task = $task }
    }
    # Dante: ask the device for its Dante name (UDP 4440). Only a Dante device answers.
    $dante = New-Object System.Net.Sockets.UdpClient
    try {
        [byte[]]$query = 0x27, 0xff, 0x00, 0x0a, 0x00, 0x01, 0x10, 0x02, 0x00, 0x00
        [void]$dante.Send($query, $query.Length, $Device.IP, 4440)
    } catch { $dante.Close(); $dante = $null }
    # NetBIOS: ask for the device's name table (UDP 137). Windows PCs answer with their name and MAC.
    $netBios = New-Object System.Net.Sockets.UdpClient
    try {
        [byte[]]$query = @(0x12, 0x34, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x43, 0x4b) + @(, 0x41 * 30) + @(0x00, 0x00, 0x21, 0x00, 0x01)
        [void]$netBios.Send($query, $query.Length, $Device.IP, 137)
    } catch { $netBios.Close(); $netBios = $null }
    # Reverse DNS can take seconds or time out, so it runs on its own and is collected by the timer.
    if (-not $Device.DnsTask -and $Device.IP -match '^\d{1,3}(\.\d{1,3}){3}$') {
        try { $Device.DnsTask = [System.Net.Dns]::GetHostEntryAsync($Device.IP) } catch { }
    }
    $script:Scan = [pscustomobject]@{ Device = $Device; Probes = @($probes); Dante = $dante; NetBios = $netBios; Started = Get-Date }
}

function Get-DeviceText {
    param($Device, [string]$PortText)
    $ping = switch ($Device.State) { 'online' { 'replies' } 'offline' { 'no reply' } default { 'checking...' } }
    $row = { param([string]$Label, [string]$Value, [string]$Indent = '') $Indent + ('{0,-13}' -f "${Label}:") + $Value }
    $lines = @(
        $Device.Description
        ''
        (& $row 'Hostname' (Format-DeviceFact -Device $Device -Name Hostname -Kind host))
        (& $row 'Model' (Format-DeviceFact -Device $Device -Name Model))
    )
    $serial = Format-DeviceFact -Device $Device -Name Serial
    if ($serial) { $lines += & $row 'Serial' $serial }
    $firmware = Format-DeviceFact -Device $Device -Name Firmware -NoMissingFlag
    if ($firmware) { $lines += & $row 'Firmware' $firmware }
    $lines += & $row 'Ping' $ping
    if ($Device.Notes) { $lines += & $row 'Notes' $Device.Notes }
    # Network ports. A device with one port lists its address, MAC and switch port straight under
    # the details above. LAN A / LAN B headings appear only when the register or the device says
    # there is a second port; LAN A is then the address being checked.
    $macB = Format-DeviceFact -Device $Device -Name MAC_B -Kind mac
    $indent = if ($macB) { '  ' } else { '' }
    $lines += ''
    if ($macB) { $lines += 'LAN A' }
    $lines += & $row 'IP Address' $Device.IP $indent
    $lines += & $row 'MAC' (Format-DeviceFact -Device $Device -Name MAC -Kind mac) $indent
    $switch = Format-DeviceFact -Device $Device -Name SwitchPort
    if ($switch) { $lines += & $row 'Switch Port' $switch $indent }
    if ($macB) {
        $lines += 'LAN B'
        if ($Device.Live['Address_B']) { $lines += & $row 'IP Address' (Format-DeviceFact -Device $Device -Name Address_B -LiveOnly) $indent }
        $lines += & $row 'MAC' $macB $indent
        $switchB = Format-DeviceFact -Device $Device -Name SwitchPort_B
        if ($switchB) { $lines += & $row 'Switch Port' $switchB $indent }
        if ($Device.Live['Link_B']) { $lines += & $row 'Link' (Format-DeviceFact -Device $Device -Name Link_B -LiveOnly) $indent }
    }
    # Line every "!!! ..." flag up into its own column, so the register notes read down the right.
    $flagged = @($lines | Where-Object { $_ -match '\s{2,}!!!' })
    if ($flagged.Count) {
        $width = (@($flagged | ForEach-Object { (($_ -split '\s{2,}!!!', 2)[0]).TrimEnd().Length }) | Measure-Object -Maximum).Maximum
        $lines = @($lines | ForEach-Object {
            if ($_ -match '^(.*?)\s{2,}!!!\s*(.*)$') { ('{0,-' + ($width + 4) + '}!!! {1}') -f $Matches[1].TrimEnd(), $Matches[2] } else { $_ }
        })
    }
    $lines += ''
    $lines += $PortText
    $lines -join "`r`n"
}

# The device being looked at: the one picked in the Device list, or the typed one in no-site mode.
function Get-CurrentDevice {
    if ($script:ManualMode) { if ($script:Devices.Count) { $script:Devices[0] } }
    elseif ($cboDevice.SelectedIndex -ge 0) { $script:Devices[$cboDevice.SelectedIndex] }
}

function Show-Device {
    $d = Get-CurrentDevice
    if (-not $d) { return }
    Show-Actions -Device $d
    if ($script:Scan -and $script:Scan.Device -eq $d) {
        $txt.Text = Get-DeviceText -Device $d -PortText "Checking $($Ports.Count) ports..."
    }
    elseif ($d.PortText) { $txt.Text = Get-DeviceText -Device $d -PortText $d.PortText }
}

# ---------------------------------------------------------------- window
$form = New-Object System.Windows.Forms.Form
$form.Text            = 'MTR Remote Management Tool'
$form.StartPosition   = 'CenterScreen'
$form.FormBorderStyle = 'Sizable'      # can be resized or maximised; the layout stretches (anchors are set below)
$form.ClientSize      = New-Object System.Drawing.Size(666, 470)
$form.MinimumSize     = $form.Size

$banner           = New-Object System.Windows.Forms.Label
$banner.Text      = $form.Text
$banner.Font      = New-Object System.Drawing.Font($form.Font, [System.Drawing.FontStyle]::Bold)
$banner.Location  = New-Object System.Drawing.Point(133, 12)
$banner.Size      = New-Object System.Drawing.Size(400, 18)
$banner.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

$versionLabel           = New-Object System.Windows.Forms.Label
$versionLabel.Text      = "Version $ScriptVersion"
$versionLabel.ForeColor = [System.Drawing.SystemColors]::GrayText
$versionLabel.Location  = New-Object System.Drawing.Point(133, 32)
$versionLabel.Size      = New-Object System.Drawing.Size(400, 16)
$versionLabel.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

function New-Row {
    param([string]$Text, [int]$Top)
    $label          = New-Object System.Windows.Forms.Label
    $label.Text     = $Text
    $label.Location = New-Object System.Drawing.Point(16, ($Top + 4))
    $label.AutoSize = $true
    $combo               = New-Object System.Windows.Forms.ComboBox
    $combo.DropDownStyle = 'DropDownList'
    $combo.Location      = New-Object System.Drawing.Point(80, $Top)
    $combo.Size          = New-Object System.Drawing.Size(570, 24)
    $form.Controls.AddRange(@($label, $combo))
    $combo
}
$cboClient = New-Row -Text 'Site:' -Top 66
$cboRoom   = New-Row -Text 'Room:'   -Top 96
$cboDevice = New-Row -Text 'Device:' -Top 126
$cboDevice.Size = New-Object System.Drawing.Size(484, 24)     # leaves room for the Rescan button
$cboRoom.Enabled   = $false
$cboDevice.Enabled = $false
$cboDevice.DrawMode       = 'OwnerDrawFixed'
$cboRoom.DrawMode         = 'OwnerDrawFixed'
$cboDevice.MaxDropDownItems = 20

# Scan mode: the Room row becomes Subnet. Empty = the subnets of this PC's wired adapter; or one or
# more typed subnets (comma between), including routed ones this PC is not on.
$lblRoom = @($form.Controls | Where-Object { $_ -is [System.Windows.Forms.Label] -and $_.Text -eq 'Room:' })[0]
$txtSubnet          = New-Object System.Windows.Forms.TextBox
$txtSubnet.Location = New-Object System.Drawing.Point(80, 97)
$txtSubnet.Size     = New-Object System.Drawing.Size(570, 22)
$txtSubnet.Visible  = $false

$txt            = New-Object System.Windows.Forms.TextBox
$txt.Multiline  = $true
$txt.ReadOnly   = $true
$txt.ScrollBars = 'Vertical'
$txt.BackColor  = [System.Drawing.SystemColors]::Window
$txt.Font       = New-Object System.Drawing.Font('Consolas', 9)
$txt.Location   = New-Object System.Drawing.Point(16, 160)
$txt.Size       = New-Object System.Drawing.Size(448, 276)

$actionPanel               = New-Object System.Windows.Forms.FlowLayoutPanel
$actionPanel.FlowDirection = 'TopDown'
$actionPanel.WrapContents  = $false
$actionPanel.Location      = New-Object System.Drawing.Point(480, 160)
$actionPanel.Size          = New-Object System.Drawing.Size(170, 276)

$status           = New-Object System.Windows.Forms.Label
$status.ForeColor = [System.Drawing.SystemColors]::GrayText
$status.Location  = New-Object System.Drawing.Point(16, 444)
$status.Size      = New-Object System.Drawing.Size(634, 16)
$status.Text      = if ($AllDevices.Count) { 'Select a site.' } else { "No device data found in $DataFolder" }

# No-site mode: an address box and a Check button sit where the Device list is.
$NoSiteLabel = '<Site Template Not Selected>'
$ScanLabel   = '<Scan This Network>'
$script:ManualMode = $false
$script:ScanMode   = $false
$script:LastScan   = @()
$script:ScanSitePath = ''
$txtAddress          = New-Object System.Windows.Forms.TextBox
$txtAddress.Location = New-Object System.Drawing.Point(80, 127)
$txtAddress.Size     = New-Object System.Drawing.Size(484, 22)
$txtAddress.Visible  = $false
$btnCheck          = New-Object System.Windows.Forms.Button
$btnCheck.Text     = 'Check'
$btnCheck.Location = New-Object System.Drawing.Point(570, 125)
$btnCheck.Size     = New-Object System.Drawing.Size(80, 25)
$btnCheck.Visible  = $false

# Site mode: Rescan sits in the same place and repeats the checks on the device already picked.
$btnRescan          = New-Object System.Windows.Forms.Button
$btnRescan.Text     = 'Rescan'
$btnRescan.Location = New-Object System.Drawing.Point(570, 125)
$btnRescan.Size     = New-Object System.Drawing.Size(80, 25)
$btnRescan.Visible  = $false
$btnRescan.Enabled  = $false
$btnRescan.Add_Click({
    $d = Get-CurrentDevice
    if (-not $d) { return }
    Write-ToolLog "RESCAN $(Format-LogDevice $d)"
    Clear-DeclinedSignIn -Address $d.IP
    Start-Pings
    Start-Scan -Device $d
    Show-Device
})

# <Scan This Network>: find every device on every subnet of the wired adapter this PC is on and fill the Device
# list with them. Selecting one then scans it the same as a register or typed device. The scan
# tries the default PJLink and Crestron passwords so a device's own name reaches the list.
function Invoke-NetworkScan {
    Stop-Scan
    $script:Devices = @()
    $cboDevice.Items.Clear(); $cboDevice.Enabled = $false
    $actionPanel.Controls.Clear(); $txt.Text = ''
    $networks = @(Get-DiscoveryNetworks | Sort-Object { -not $_.Wired })
    Write-ToolLog "SCAN start"
    foreach ($nw in $networks) { Write-ToolLog ("  network {0} on {1}: this PC {2}, {3}, gateway {4}" -f $nw.Network, $nw.Alias, $nw.Address, $(if ($nw.Wired) { 'wired' } else { 'wireless' }), $(if ($nw.Gateway) { $nw.Gateway } else { 'none' })) }
    $typed = @($txtSubnet.Text -split '[,; ]+' | Where-Object { $_.Trim() })
    if ($typed.Count) {
        # Typed subnets: one this PC is on is swept with ARP as usual; any other is routed (no MAC or maker).
        $scanNets = @()
        foreach ($t in $typed) {
            try { $scanNets += ConvertTo-DiscoveryNetwork -Text $t -LocalNetworks $networks }
            catch { Write-ToolLog "  typed subnet refused: $($_.Exception.Message)"; $status.Text = $_.Exception.Message; return }
        }
        $scanNets = @($scanNets | Group-Object Network | ForEach-Object { $_.Group[0] })
        $alias = (@($scanNets | ForEach-Object { $_.Alias } | Select-Object -Unique)) -join ', '
        $netText = ($scanNets | ForEach-Object { $_.Network }) -join ', '
        Write-ToolLog "  scanning typed subnet(s): $(($scanNets | ForEach-Object { '{0} ({1})' -f $_.Network, $_.Alias }) -join ', ')"
    }
    else {
        if (-not $networks.Count) { Write-ToolLog '  no network that can be scanned'; $status.Text = 'This PC is not on a network that can be scanned. Type a subnet to scan a routed one.'; return }
        # The adapter is the first (wired first) one. Every IP set on it is scanned, one subnet at a time;
        # two IPs in the same subnet scan that subnet once.
        $alias = $networks[0].Alias
        $scanNets = @($networks | Where-Object { $_.Alias -eq $alias } | Group-Object Network | ForEach-Object { $_.Group[0] })
        $netText = ($scanNets | ForEach-Object { $_.Network }) -join ', '
        Write-ToolLog "  scanning adapter $alias - $($scanNets.Count) subnet(s): $netText"
    }
    # A subnet bigger than a /22 takes minutes: ask first. Over /20 (4094 addresses) the scan refuses it.
    $big = @($scanNets | Where-Object { $_.HostCount -gt 1022 -and $_.HostCount -le 4094 })
    if ($big.Count) {
        $answer = [System.Windows.Forms.MessageBox]::Show($form, "$(($big | ForEach-Object { '{0} has {1} addresses' -f $_.Network, $_.HostCount }) -join "`n")`n`nA subnet this size takes a few minutes to scan. Scan it?", $form.Text, 'YesNo', 'Question')
        Write-ToolLog "  large subnet(s) $(($big | ForEach-Object { $_.Network }) -join ', '): $answer"
        if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $status.Text = 'Scan cancelled.'; return }
    }
    $btnScan.Enabled = $false
    $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
    $found = @(); $failed = @()
    $crestron = @([pscustomobject]@{ Username = $DefaultDeviceUsername; Password = $DefaultDevicePassword })
    $n = 0
    foreach ($net in $scanNets) {
        $n++
        $prefix = if ($scanNets.Count -gt 1) { "[$n/$($scanNets.Count)] " } else { '' }
        try {
            $part = @(Invoke-NetworkDiscovery -Network $net -Ports $Ports -PjLinkPasswords @($DefaultProjectorPassword) -CrestronSignIns $crestron -Progress { param($text) $status.Text = $prefix + $text; $status.Refresh() })
            $found += $part
            Write-ToolLog "  $($prefix)subnet $($net.Network) done: $($part.Count) devices$(if ($net.PSObject.Properties['Routed'] -and $net.Routed) { ' (routed: no MAC or maker)' } else { ' (this PC included)' })"
        }
        catch {
            $failed += "$($net.Network): $($_.Exception.Message)"
            Write-ToolLog "  $($prefix)FAILED subnet $($net.Network): $($_.Exception.Message)"
        }
    }
    if ($failed.Count -and -not $found.Count) {
        Write-ToolLog '  SCAN FAILED: no subnet could be scanned'
        $status.Text = "Scan failed: $($failed -join ' | ')"
        $btnScan.Enabled = $true; $form.Cursor = [System.Windows.Forms.Cursors]::Default
        return
    }
    # One row per address (this PC's own addresses can show on more than one subnet scan).
    $found = @($found | Group-Object IP | ForEach-Object { @($_.Group | Sort-Object { -not $_.ThisComputer })[0] } | Sort-Object { [version]$_.IP })
    Write-ToolLog "  RESULT $($found.Count) devices on $netText$(if ($failed.Count) { " ($($failed.Count) subnet(s) failed)" })"
    foreach ($f in $found) {
        Write-ToolLog ("    {0,-15} {1,-17} {2,-4} {3} | {4} | {5}{6}" -f $f.IP, "$($f.MAC)", $(if ($f.Ping) { 'ping' } else { '-' }), "$($f.Type)", "$($f.Name)", "$($f.Hostname)", $(if ($f.ThisComputer) { ' (THIS COMPUTER)' }))
    }
    $script:LastScan = $found
    $mine = @([System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() })
    $script:Devices = @($found | ForEach-Object {
        $name = if ("$($_.Name)" -and "$($_.Name)" -ne "$($_.Type)") { "$($_.Name) - $($_.Type)" } else { "$($_.Type)" }
        [pscustomobject]@{ Client = ''; Room = ''; Actions = @(); Type = "$($_.Type)"; Description = $name; Model = "$($_.Model)"; IP = $_.IP; Hostname = "$($_.Hostname)"; MAC = "$($_.MAC)"; MAC_B = ''; Serial = "$($_.Serial)"; SwitchPort = ''; SwitchPort_B = ''; Address_B = ''; Link_B = ''; Live = @{}; DnsTask = $null; Notes = "$($_.Notes)"; Firmware = "$($_.Firmware)"; Repo = ''; QsysLive = $null; State = $(if ($_.Ping) { 'online' } else { 'offline' }); PingTask = $null; PortText = $null }
    })
    foreach ($d in $script:Devices) { [void]$cboDevice.Items.Add(('{0}   ({1}){2}' -f $d.Description, $d.IP, $(if ($mine -contains $d.IP) { '   (THIS COMPUTER)' }))) }
    $cboDevice.Enabled = ($script:Devices.Count -gt 0)
    $btnSaveSite.Enabled = ($script:Devices.Count -gt 0)
    $btnExportCsv.Enabled = ($script:Devices.Count -gt 0)
    $btnUpdateSite.Enabled = ($script:Devices.Count -gt 0 -and [bool]$script:ScanSitePath -and (Test-Path -LiteralPath $script:ScanSitePath))
    Start-Pings
    $btnScan.Enabled = $true
    # If this network was already saved as a site, a rescan writes its findings straight back to
    # that file - no need to pick each device. Only when nothing is selected (which a scan clears),
    # so a device you are reading is never disturbed.
    if ($script:ScanSitePath -and (Test-Path -LiteralPath $script:ScanSitePath) -and $cboDevice.SelectedIndex -lt 0) {
        Update-ScanSiteFile
        $status.Text = "Rescanned $($script:Devices.Count) devices on $netText. " + $status.Text
    }
    else {
        $status.Text = "Found $($script:Devices.Count) devices on $netText ($alias). Select one for details, Save, or Scan again."
    }
    if ($failed.Count) { $status.Text += "  Not scanned: $($failed -join ' | ')" }
    $form.Cursor = [System.Windows.Forms.Cursors]::Default
}

# Scan sits where Check / Rescan do, shown only for <Scan This Network>.
$btnScan          = New-Object System.Windows.Forms.Button
$btnScan.Text     = 'Scan'
$btnScan.Location = New-Object System.Drawing.Point(570, 125)
$btnScan.Size     = New-Object System.Drawing.Size(80, 25)
$btnScan.Visible  = $false
$btnScan.Add_Click({ Invoke-NetworkScan })

# Save Scan As Site: writes the found devices to data\discovered-<name>.csv (git-ignored) in the
# same columns the register importer produces, then adds the new site to the Site list. Shown
# only in scan mode, enabled once a scan has found something.
$btnSaveSite          = New-Object System.Windows.Forms.Button
$btnSaveSite.Text     = 'Save Site'
$btnSaveSite.Location = New-Object System.Drawing.Point(132, 12)
$btnSaveSite.Size     = New-Object System.Drawing.Size(92, 24)
$btnSaveSite.Visible  = $false
$btnSaveSite.Enabled  = $false
$btnSaveSite.Add_Click({
    if (-not $script:LastScan.Count) { return }
    Add-Type -AssemblyName Microsoft.VisualBasic
    $name = [Microsoft.VisualBasic.Interaction]::InputBox("Save these $($script:LastScan.Count) devices as a site.`r`nName it (the client or room):", 'Save Scan As Site', ('Scan {0}' -f (Get-Date -Format 'dd-MM-yyyy')))
    $name = "$name".Trim()
    if (-not $name) { return }
    $safe = ($name -replace '[^A-Za-z0-9 _-]', '').Trim()
    if (-not $safe) { $status.Text = 'That name has no letters or numbers to make a file name from.'; return }
    $path = Join-Path $DataFolder ("discovered-$safe.csv")
    try { Export-DiscoveredSite -Devices $script:LastScan -Site $name -Path $path }
    catch { $status.Text = "Could not save: $($_.Exception.Message)"; return }
    $script:ScanSitePath = $path
    $btnUpdateSite.Enabled = $true
    Read-SiteData
    # Add the new site to the list WITHOUT clearing it: clearing resets the selection, which fires
    # the Site handler and drops us out of scan mode (losing the found devices and the Update button).
    if (-not $cboClient.Items.Contains($name)) { [void]$cboClient.Items.Add($name) }
    $status.Text = "Saved $($script:LastScan.Count) devices to $(Split-Path $path -Leaf). '$name' is now a site. Keep clicking devices, then Update Site File to write what they report."
})

# Export CSV: writes the found devices to a CSV the tech picks the folder for, in the Advanced IP
# Scanner column shape (Status, Name, IP, Manufacturer, MAC address, Comments). No site side effects.
# The chosen folder is remembered (data\last-export-folder.txt, git-ignored); Desktop on first use.
$script:LastExportFile = Join-Path $DataFolder 'last-export-folder.txt'
function Get-LastExportFolder {
    if (Test-Path -LiteralPath $script:LastExportFile) {
        $f = "$(Get-Content -LiteralPath $script:LastExportFile -ErrorAction SilentlyContinue | Select-Object -First 1)".Trim()
        if ($f -and (Test-Path -LiteralPath $f)) { return $f }
    }
    [System.Environment]::GetFolderPath('Desktop')
}
function Set-LastExportFolder {
    param([string]$Folder)
    try { [System.IO.File]::WriteAllText($script:LastExportFile, $Folder, (New-Object System.Text.ASCIIEncoding)) } catch { }
}
$btnExportCsv          = New-Object System.Windows.Forms.Button
$btnExportCsv.Text     = 'Export CSV'
$btnExportCsv.Location = New-Object System.Drawing.Point(230, 12)
$btnExportCsv.Size     = New-Object System.Drawing.Size(100, 24)
$btnExportCsv.Visible  = $false
$btnExportCsv.Enabled  = $false
$btnExportCsv.Add_Click({
    if (-not $script:LastScan.Count) { return }
    $dlg = New-Object System.Windows.Forms.SaveFileDialog
    $dlg.Filter   = 'CSV file (*.csv)|*.csv'
    $dlg.Title    = 'Export network scan to CSV'
    $dlg.FileName = 'Network Scan {0}.csv' -f (Get-Date -Format 'dd-MM-yyyy HH-mm')
    try { $dlg.InitialDirectory = Get-LastExportFolder } catch { }
    if ($dlg.ShowDialog() -ne [System.Windows.Forms.DialogResult]::OK) { return }
    try { Export-DiscoveredScan -Devices $script:LastScan -Path $dlg.FileName }
    catch {
        $status.Text = "Could not export: $($_.Exception.Message)"
        [void][System.Windows.Forms.MessageBox]::Show($form, "Could not export: $($_.Exception.Message)", 'Export CSV', 'OK', 'Warning')
        return
    }
    Set-LastExportFolder -Folder (Split-Path -Parent $dlg.FileName)
    $status.Text = "Exported $($script:LastScan.Count) devices to $(Split-Path $dlg.FileName -Leaf)."
})

# The best value the tool holds for one field of a device: what a scan found (Live) if there is
# one, otherwise what the device was listed with.
function Get-ResolvedFact {
    param($Device, [string]$Name)
    if ($Device.Live -and $Device.Live[$Name] -and "$($Device.Live[$Name].Value)".Trim()) { return "$($Device.Live[$Name].Value)".Trim() }
    "$($Device.$Name)".Trim()
}

# The text drawn for a device in the list: type, then model (unless the type already names it),
# then the hostname in brackets, then the address. Built from the device's current values, so it
# refreshes the moment a scan fills in a model or hostname.
function Get-DeviceListLabel {
    param($Device)
    $type = if ($Device.PSObject.Properties['Type'] -and "$($Device.Type)".Trim()) { "$($Device.Type)".Trim() }
            elseif ("$($Device.Description)".Trim()) { "$($Device.Description)".Trim() }
            else { 'Device' }
    $model    = Get-ResolvedFact -Device $Device -Name Model
    $hostName = Get-ResolvedFact -Device $Device -Name Hostname
    # A LIFX light: "LIFX - <its LIFX app name> - <model>   (<address>)". The name
    # is the light's live answer, else the Description the scan wrote ("<name> - LIFX").
    if ($type -eq 'LIFX') {
        $lifxName = if ($Device.PSObject.Properties['Lifx'] -and $Device.Lifx -and "$($Device.Lifx.Name)".Trim()) { "$($Device.Lifx.Name)".Trim() }
                    elseif ("$($Device.Description)" -like '* - LIFX') { "$($Device.Description)".Substring(0, "$($Device.Description)".Length - 7).Trim() }
                    else { '' }
        $label = (@('LIFX', $lifxName, $model) | Where-Object { $_ }) -join ' - '
        $label += "   ($($Device.IP))"
        if ($script:MyAddresses -contains "$($Device.IP)") { $label += '   (THIS COMPUTER)' }
        return $label
    }
    $label = $type
    if ($model -and $type -notlike "*$model*") { $label += " $model" }
    if ($hostName) { $label += " ($hostName)" }
    $label += "   ($($Device.IP))"
    if ($script:MyAddresses -contains "$($Device.IP)") { $label += '   (THIS COMPUTER)' }
    $label
}

# The data\*.csv a site was loaded from, found by the Client name in its rows.
function Get-SiteFilePath {
    param([string]$Client)
    if (-not (Test-Path -LiteralPath $DataFolder)) { return '' }
    foreach ($file in Get-ChildItem -LiteralPath $DataFolder -Filter *.csv | Where-Object { $_.Name -notlike '*.credentials.csv' -and $_.Name -notlike '*.mtr-accounts.csv' }) {
        try { if (@(Import-Csv -LiteralPath $file.FullName | Where-Object { $_.Client -eq $Client }).Count) { return $file.FullName } } catch { }
    }
    ''
}

# Writes what the per-device scans have gathered (hostname, MAC, model, serial, firmware, switch
# port, notes) back into the saved site file, matching rows by address. A device that has not been
# selected changes nothing, because its listed values and the file already agree.
function Update-ScanSiteFile {
    $script:LastSiteUpdate = $null
    # Scan mode writes the just-saved discovered file; a selected site writes that site's file.
    $path = if ($script:ScanMode) { $script:ScanSitePath } else { Get-SiteFilePath -Client "$($cboClient.SelectedItem)" }
    if (-not $path -or -not (Test-Path -LiteralPath $path)) { $status.Text = 'No site file to update for this selection. Save the scan first, or pick a site.'; return }
    # A discovered file (made by a scan) is overwritten with what later scans find. A register
    # file is hand-curated, so only its blanks are filled - a value already there is left alone.
    $fillBlanksOnly = ((Split-Path $path -Leaf) -notlike 'discovered-*')
    $rows = @(Import-Csv -LiteralPath $path)
    $byIp = @{}; foreach ($d in $script:Devices) { $byIp[$d.IP] = $d }
    $updated = 0; $matched = 0; $kept = 0; $changes = @()
    foreach ($row in $rows) {
        $d = $byIp["$($row.IP)"]
        if (-not $d) { continue }
        $matched++
        $changed = $false
        # A discovered file also takes the name and type a scan gave (MHI aircon rename).
        foreach ($field in @('Hostname', 'MAC', 'Model', 'Serial', 'SwitchPort', 'Firmware', 'Notes') + $(if (-not $fillBlanksOnly) { 'Description', 'Type' })) {
            if (-not $row.PSObject.Properties[$field]) { continue }
            $value = Get-ResolvedFact -Device $d -Name $field
            if (-not $value) { continue }
            $current = "$($row.$field)".Trim()
            if ($value -eq $current) { continue }
            if ($fillBlanksOnly -and $current) { $kept++; continue }
            $changes += '{0}  {1}: {2}' -f $row.IP, $field, $(if ($current) { "$current -> $value" } else { $value })
            $row.$field = $value; $changed = $true
        }
        if ($changed) { $updated++ }
    }
    # UTF-8, as the importer writes a register file (its text can hold characters ASCII has not).
    # The file is left alone when there is nothing new to write.
    try { if ($changes.Count) { $rows | Export-Csv -LiteralPath $path -NoTypeInformation -Encoding UTF8 } }
    catch { $status.Text = "Could not update the site file: $($_.Exception.Message)"; return }
    Read-SiteData
    $how = if ($fillBlanksOnly) { 'Filled blanks for' } else { 'Updated' }
    $status.Text = "$how $updated device(s) in $(Split-Path $path -Leaf) with what the scans found."
    # What the Update Site File button reports in its pop-up.
    $script:LastSiteUpdate = [pscustomobject]@{ File = (Split-Path $path -Leaf); Rows = $rows.Count; Matched = $matched; Updated = $updated; Kept = $kept; Changes = $changes; FillBlanksOnly = $fillBlanksOnly }
}

# The pop-up after Update Site File: which file, how many devices changed, and each value written.
function Get-SiteUpdateReport {
    param($Result, [int]$MaxLines = 25)
    if (-not $Result) { return $status.Text }
    $lines = @("File: $($Result.File)", "$($Result.Matched) of its $($Result.Rows) devices are in the current list.", '')
    if ($Result.Changes.Count) {
        $lines += "$($Result.Changes.Count) value(s) written for $($Result.Updated) device(s):"
        $lines += @($Result.Changes | Select-Object -First $MaxLines)
        if ($Result.Changes.Count -gt $MaxLines) { $lines += "... and $($Result.Changes.Count - $MaxLines) more." }
    }
    else { $lines += 'Nothing new to write: the file already holds everything the scans found.' }
    if ($Result.Kept) { $lines += @('', "$($Result.Kept) value(s) left as they are: the register's value differs from the device's, and the register's is kept.") }
    $lines -join "`r`n"
}

# Update Site File sits in the top-right corner. It is enabled with a site selected, or in scan
# mode once a scan has been saved as a site.
$btnUpdateSite          = New-Object System.Windows.Forms.Button
$btnUpdateSite.Text     = 'Update Site File'
$btnUpdateSite.Location = New-Object System.Drawing.Point(520, 12)
$btnUpdateSite.Size     = New-Object System.Drawing.Size(130, 24)
$btnUpdateSite.Visible  = $false
$btnUpdateSite.Enabled  = $false
$btnUpdateSite.Add_Click({
    Update-ScanSiteFile
    [void][System.Windows.Forms.MessageBox]::Show($form, (Get-SiteUpdateReport -Result $script:LastSiteUpdate), 'Update Site File', 'OK', $(if ($script:LastSiteUpdate) { 'Information' } else { 'Warning' }))
})

$btnImport          = New-Object System.Windows.Forms.Button
$btnImport.Text     = 'Import Site Data'
$btnImport.Location = New-Object System.Drawing.Point(16, 12)
$btnImport.Size     = New-Object System.Drawing.Size(110, 24)
$btnImport.Add_Click({
    # The register picker, then the import window (modules\netreg-import.ps1). It writes the site's
    # files to the data folder; the Site list is then read again and the imported site selected.
    $written = @(Show-NetRegImport -OutDir $DataFolder -GitRoot $GitRoot -Owner $form)
    if (-not $written.Count) { return }
    Read-SiteData
    $keep = $cboClient.SelectedItem
    $imported = @($written | Where-Object { $_ -like '*.csv' -and $_ -notlike '*.credentials.csv' -and $_ -notlike '*.mtr-accounts.csv' } | ForEach-Object { [System.IO.Path]::GetFileNameWithoutExtension($_) }) | Select-Object -Last 1
    $cboClient.Items.Clear()
    [void]$cboClient.Items.Add($NoSiteLabel)
    [void]$cboClient.Items.Add($ScanLabel)
    foreach ($c in ($AllDevices | ForEach-Object { $_.Client } | Sort-Object -Unique)) { [void]$cboClient.Items.Add($c) }
    $cboClient.SelectedIndex = -1
    $cboClient.SelectedItem = if ($imported -and $cboClient.Items.Contains($imported)) { $imported } else { $keep }
})

$form.Controls.AddRange(@($banner, $versionLabel, $txt, $actionPanel, $status, $txtSubnet, $txtAddress, $btnCheck, $btnRescan, $btnScan, $btnImport, $btnSaveSite, $btnExportCsv, $btnUpdateSite))
$btnImport.BringToFront()
$btnSaveSite.BringToFront()
$btnExportCsv.BringToFront()
$btnUpdateSite.BringToFront()

# How each part follows the window when it is resized or maximised.
$anchor = [System.Windows.Forms.AnchorStyles]
$acrossTop = $anchor::Top -bor $anchor::Left -bor $anchor::Right
foreach ($c in $banner, $versionLabel, $cboClient, $cboRoom, $cboDevice, $txtAddress) { $c.Anchor = $acrossTop }
foreach ($c in $btnCheck, $btnRescan, $btnScan, $btnUpdateSite) { $c.Anchor = $anchor::Top -bor $anchor::Right }
$txt.Anchor         = $anchor::Top -bor $anchor::Bottom -bor $anchor::Left -bor $anchor::Right
$actionPanel.Anchor = $anchor::Top -bor $anchor::Bottom -bor $anchor::Right
$status.Anchor      = $anchor::Bottom -bor $anchor::Left -bor $anchor::Right

[void]$cboClient.Items.Add($NoSiteLabel)
[void]$cboClient.Items.Add($ScanLabel)
foreach ($c in ($AllDevices | ForEach-Object { $_.Client } | Sort-Object -Unique)) { [void]$cboClient.Items.Add($c) }

# The Room box: a prompt instead of a blank while a site is chosen but no room is.
$cboRoom.Add_DrawItem({
    param($sender, $e)
    $e.DrawBackground()
    $flags = [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis
    if ($e.Index -lt 0) {
        if (-not $script:ManualMode -and -not $script:ScanMode -and $cboClient.SelectedIndex -ge 0) { [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, '<Please select a room from the drop-down>', $e.Font, $e.Bounds, [System.Drawing.SystemColors]::GrayText, $flags) }
        return
    }
    [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, [string]$cboRoom.Items[$e.Index], $e.Font, $e.Bounds, $e.ForeColor, $flags)
})

# The dot in front of each device: green replies, red no reply, grey still checking.
$cboDevice.Add_DrawItem({
    param($sender, $e)
    $e.DrawBackground()
    if ($e.Index -lt 0) {
        # Nothing picked yet: a prompt in the box instead of a blank.
        $flags = [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis
        [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, '<Please select a device from the drop-down>', $e.Font, $e.Bounds, [System.Drawing.SystemColors]::GrayText, $flags)
        return
    }
    if ($e.Index -ge $script:Devices.Count) { return }
    $d = $script:Devices[$e.Index]
    $colour = switch ($d.State) {
        'online'  { [System.Drawing.Color]::FromArgb(0, 170, 60) }
        'offline' { [System.Drawing.Color]::FromArgb(210, 50, 50) }
        default   { [System.Drawing.Color]::Silver }
    }
    $brush = New-Object System.Drawing.SolidBrush($colour)
    $e.Graphics.SmoothingMode = [System.Drawing.Drawing2D.SmoothingMode]::AntiAlias
    $e.Graphics.FillEllipse($brush, ($e.Bounds.X + 4), ($e.Bounds.Y + [int](($e.Bounds.Height - 9) / 2)), 9, 9)
    $brush.Dispose()
    $textArea = New-Object System.Drawing.Rectangle(($e.Bounds.X + 18), $e.Bounds.Y, ($e.Bounds.Width - 18), $e.Bounds.Height)
    $flags = [System.Windows.Forms.TextFormatFlags]::VerticalCenter -bor [System.Windows.Forms.TextFormatFlags]::EndEllipsis
    [System.Windows.Forms.TextRenderer]::DrawText($e.Graphics, (Get-DeviceListLabel -Device $d), $e.Font, $textArea, $e.ForeColor, $flags)
})

$cboClient.Add_SelectedIndexChanged({
    Write-ToolLog "SITE $($cboClient.SelectedItem)"
    Stop-Scan
    $script:Devices = @()
    $cboDevice.Items.Clear(); $cboDevice.Enabled = $false
    $cboRoom.Items.Clear()
    $txt.Text = ''
    $actionPanel.Controls.Clear()
    $script:ManualMode = ($cboClient.SelectedItem -eq $NoSiteLabel)
    $script:ScanMode   = ($cboClient.SelectedItem -eq $ScanLabel)
    $cboDevice.Visible  = -not $script:ManualMode
    $txtAddress.Visible = $script:ManualMode
    $btnCheck.Visible   = $script:ManualMode
    $btnRescan.Visible  = (-not $script:ManualMode -and -not $script:ScanMode)
    $btnScan.Visible    = $script:ScanMode
    $txtSubnet.Visible  = $script:ScanMode
    $cboRoom.Visible    = -not $script:ScanMode
    $lblRoom.Text       = if ($script:ScanMode) { 'Subnet:' } else { 'Room:' }
    $btnSaveSite.Visible = $script:ScanMode
    $btnExportCsv.Visible = $script:ScanMode
    $btnUpdateSite.Visible = (-not $script:ManualMode)
    $btnUpdateSite.Enabled = $false
    if ($script:ScanMode) { $btnSaveSite.Enabled = $false; $btnExportCsv.Enabled = $false; $btnUpdateSite.Enabled = ([bool]$script:ScanSitePath -and (Test-Path -LiteralPath $script:ScanSitePath)) }
    $btnRescan.Enabled  = $false
    $form.AcceptButton  = if ($script:ManualMode) { $btnCheck } elseif ($script:ScanMode) { $btnScan } else { $null }
    if ($script:ManualMode) {
        $cboRoom.Enabled = $false
        $status.Text = 'Enter a hostname or IP address, then Check.'
        $txtAddress.Focus()
        return
    }
    if ($script:ScanMode) {
        $cboRoom.Enabled = $false
        $cboDevice.Enabled = $false
        [MtrToolWindows]::SetCue($txtSubnet, "Empty = this PC's network. Or type subnets, e.g. 10.20.0.0/22, 10.20.1.0/24")
        $status.Text = 'Press Scan to find the devices on this network, or type a subnet first.'
        return
    }
    $rooms = @($AllDevices | Where-Object { $_.Client -eq $cboClient.SelectedItem } | ForEach-Object { $_.Room } | Select-Object -Unique | Sort-Object { if ($_ -match '^(\d+(\.\d+)?)') { [double]$Matches[1] } else { [double]::MaxValue } }, { $_ })   # room numbers in number order (9.x before 10.x), then by name
    foreach ($r in $rooms) { [void]$cboRoom.Items.Add($r) }
    $cboRoom.Enabled = $true
    $btnUpdateSite.Enabled = $true
    $status.Text = 'Select a room.'
    if ($rooms.Count -eq 1) { $cboRoom.SelectedIndex = 0 }
})

$cboRoom.Add_SelectedIndexChanged({
    Write-ToolLog "ROOM $($cboRoom.SelectedItem)"
    Stop-Scan
    $txt.Text = ''
    $actionPanel.Controls.Clear()
    $cboDevice.Items.Clear()
    $script:Devices = @($AllDevices | Where-Object { $_.Client -eq $cboClient.SelectedItem -and $_.Room -eq $cboRoom.SelectedItem } | ForEach-Object {
        [pscustomobject]@{ Client = $_.Client; Room = $_.Room; Actions = @(); Type = "$($_.Type)"; Description = $_.Description; Model = $_.Model; IP = $_.IP; Hostname = $_.Hostname; MAC = $_.MAC; MAC_B = $_.MAC_B; Serial = $_.Serial; SwitchPort = $_.SwitchPort; SwitchPort_B = ''; Address_B = ''; Link_B = ''; Live = @{}; DnsTask = $null; Notes = $_.Notes; Firmware = $_.Firmware; Repo = $_.Repo; QsysLive = $null; State = 'checking'; PingTask = $null; PortText = $null }
    })
    # The device holding one of this PC's own addresses is flagged in the list.
    $mine = @([System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | ForEach-Object { $_.ToString() })
    foreach ($d in $script:Devices) { [void]$cboDevice.Items.Add(('{0}   ({1}){2}' -f $d.Description, $d.IP, $(if ($mine -contains $d.IP) { '   (THIS COMPUTER)' }))) }
    $cboDevice.Enabled = $true
    Start-Pings
})

# No-site mode: the typed address becomes a one-device list and gets the same ping, port scan and buttons.
$btnCheck.Add_Click({
    $address = $txtAddress.Text.Trim()
    if ($address -notmatch '^[A-Za-z0-9][A-Za-z0-9.\-]*$') { $status.Text = 'Enter a hostname or IP address, then Check.'; return }
    Write-ToolLog "CHECK $address"
    Clear-DeclinedSignIn -Address $address
    Stop-Scan
    $actionPanel.Controls.Clear()
    $script:Devices = @([pscustomobject]@{ Client = ''; Room = ''; Actions = @(); Description = $address; Model = ''; IP = $address; Hostname = ''; MAC = ''; MAC_B = ''; Serial = ''; SwitchPort = ''; SwitchPort_B = ''; Address_B = ''; Link_B = ''; Live = @{}; DnsTask = $null; Notes = ''; Firmware = ''; Repo = ''; QsysLive = $null; State = 'checking'; PingTask = $null; PortText = $null })
    Start-Pings
    Start-Scan -Device $script:Devices[0]
    Show-Device
})

$cboDevice.Add_SelectedIndexChanged({
    $btnRescan.Enabled = ($cboDevice.SelectedIndex -ge 0)
    if ($cboDevice.SelectedIndex -lt 0) { return }
    Write-ToolLog "DEVICE $(Format-LogDevice $script:Devices[$cboDevice.SelectedIndex])"
    Start-Scan -Device $script:Devices[$cboDevice.SelectedIndex]
    Show-Device
})

# Collects finished pings and port checks without blocking the window.
$timer = New-Object System.Windows.Forms.Timer
$timer.Interval = 200
$timer.Add_Tick({
    if ($script:Asking) { return }      # a sign-in box is up
    if (-not $script:Devices.Count) { return }
    $changed = $false
    foreach ($d in $script:Devices) {
        if ($d.PingTask -and $d.PingTask.IsCompleted) {
            $ok = ($d.PingTask.Status -eq 'RanToCompletion') -and ($d.PingTask.Result.Status -eq 'Success')
            $new = if ($ok) { 'online' } else { 'offline' }
            if ($d.State -ne $new) { $d.State = $new; $changed = $true }
            $d.PingTask = $null
        }
        if ($d.DnsTask -and $d.DnsTask.IsCompleted) {
            if ($d.DnsTask.Status -eq 'RanToCompletion' -and $d.DnsTask.Result.HostName -and $d.DnsTask.Result.HostName -ne $d.IP) {
                Set-DeviceFact -Device $d -Name Hostname -Value $d.DnsTask.Result.HostName -Source 'Reverse DNS'
                $changed = $true
            }
            $d.DnsTask = $null
        }
    }
    $pending = @($script:Devices | Where-Object { $_.State -eq 'checking' }).Count
    $online  = @($script:Devices | Where-Object { $_.State -eq 'online' }).Count
    $status.Text = if ($pending) { "Pinging $($script:Devices.Count) devices..." } else { "$online of $($script:Devices.Count) devices reply to ping. Checked $($script:LastPing.ToString('HH:mm:ss'))." }
    if (((Get-Date) - $script:LastPing).TotalSeconds -ge $PingEverySecs) { Start-Pings }

    if ($script:Scan) {
        $waiting = @($script:Scan.Probes | Where-Object { $_.Task -and -not $_.Task.IsCompleted }).Count
        $elapsed = ((Get-Date) - $script:Scan.Started).TotalMilliseconds
        if (($elapsed -ge $ScanMinimumMs -and -not $waiting) -or $elapsed -ge $PortTimeoutMs) {
            $open = @($script:Scan.Probes | Where-Object { $_.Task -and $_.Task.Status -eq 'RanToCompletion' -and $_.Client.Connected })
            $d = $script:Scan.Device
            $d.PortText = if ($open.Count) {
                (@("Open ports ($($open.Count) of $($Ports.Count) checked):") + @($open | ForEach-Object { '  {0,-6} {1}' -f $_.Port, $_.Name })) -join "`r`n"
            } else { "Open ports: none of the $($Ports.Count) checked." }
            $danteName = $null
            if ($script:Scan.Dante -and $script:Scan.Dante.Available -gt 0) {
                try {
                    $from  = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                    $reply = $script:Scan.Dante.Receive([ref]$from)
                    if ($reply.Length -gt 10 -and $reply[0] -eq 0x27) { $danteName = [System.Text.Encoding]::ASCII.GetString($reply, 10, $reply.Length - 10).Trim([char]0) }
                } catch { }
            }
            if ($null -ne $danteName) { $d.PortText += "`r`n`r`nDante (UDP 4440): $danteName" }   # nothing is shown when the device does not answer
            # A Dante name is not always the hostname, so it stands in for one only when no site is selected.
            if ($null -ne $danteName -and -not $d.Client) { Set-DeviceFact -Device $d -Name Hostname -Value $danteName -Source 'Dante' }
            # NetBIOS answer: a count of names, then 18 bytes per name (15 characters, a type byte, 2 flag bytes), then the MAC.
            if ($script:Scan.NetBios -and $script:Scan.NetBios.Available -gt 0) {
                try {
                    $from  = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                    $reply = $script:Scan.NetBios.Receive([ref]$from)
                    $count = $reply[56]
                    for ($i = 0; $i -lt $count; $i++) {
                        $at = 57 + 18 * $i
                        if ($reply[$at + 15] -eq 0x00 -and -not ($reply[$at + 16] -band 0x80)) {      # the computer's own name, not its workgroup
                            Set-DeviceFact -Device $d -Name Hostname -Value ([System.Text.Encoding]::ASCII.GetString($reply, $at, 15).Trim()) -Source 'NetBIOS'
                            break
                        }
                    }
                    $macAt = 57 + 18 * $count
                    $mac = ($reply[$macAt..($macAt + 5)] | ForEach-Object { $_.ToString('X2') }) -join ':'
                    if ($mac -ne '00:00:00:00:00:00') { Set-DeviceFact -Device $d -Name MAC -Value $mac -Source 'NetBIOS' }
                } catch { }
            }
            # This PC's ARP table has the MAC of anything on the same network that has just answered.
            if ($d.IP -match '^\d{1,3}(\.\d{1,3}){3}$') {
                $neighbour = Get-NetNeighbor -IPAddress $d.IP -ErrorAction SilentlyContinue | Where-Object { $_.LinkLayerAddress -and $_.LinkLayerAddress -notmatch '^(00-){5}00$' -and $_.State -ne 'Unreachable' } | Select-Object -First 1
                if ($neighbour) { Set-DeviceFact -Device $d -Name MAC -Value ($neighbour.LinkLayerAddress -replace '-', ':') -Source 'ARP Lookup' }
            }
            if (@($open | Where-Object { $_.Port -eq 1710 }).Count) {
                $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
                $d.QsysLive = Get-QsysLive -Device $d
                $form.Cursor = [System.Windows.Forms.Cursors]::Default
                Set-DeviceFact -Device $d -Name Hostname -Value $d.QsysLive.Hostname -Source 'device'
                Set-DeviceFact -Device $d -Name Model    -Value $d.QsysLive.Model    -Source 'device'
                Set-DeviceFact -Device $d -Name Serial   -Value $d.QsysLive.Serial   -Source 'device'
                Set-DeviceFact -Device $d -Name Firmware -Value $d.QsysLive.Firmware -Source 'device'
                # LAN A is the port holding the address being checked; LAN B is the Core's other port.
                $ports = @($d.QsysLive.Interfaces)
                $lanA = @($ports | Where-Object { $_.Address -eq $d.IP }) + $ports | Select-Object -First 1
                $lanB = $ports | Where-Object { $_ -ne $lanA } | Select-Object -First 1
                if ($lanA) {
                    Set-DeviceFact -Device $d -Name MAC        -Value $lanA.Mac        -Source 'device'
                    Set-DeviceFact -Device $d -Name SwitchPort -Value $lanA.SwitchPort -Source 'device'
                }
                if ($lanB) {
                    Set-DeviceFact -Device $d -Name MAC_B        -Value $lanB.Mac        -Source 'device'
                    Set-DeviceFact -Device $d -Name SwitchPort_B -Value $lanB.SwitchPort -Source 'device'
                    Set-DeviceFact -Device $d -Name Address_B    -Value $(if ($lanB.Address) { $lanB.Address } else { 'not set' }) -Source 'device'
                    Set-DeviceFact -Device $d -Name Link_B       -Value $(if ($lanB.HasLink) { 'connected' } else { 'no link' }) -Source 'device'
                }
                $wanted = Get-QsysVersionWanted -Device $d
                $designer = Get-QsysDesigner -Wanted $(if ($wanted) { $wanted.Version })
                $d.PortText += "`r`n`r`nQ-SYS firmware: " + $(if ($wanted) { "$($wanted.Version) (from $($wanted.Source))" } else { 'not documented' })
                if ($d.QsysLive.Design) { $d.PortText += "`r`nQ-SYS design:   $($d.QsysLive.Design) (running)" }
                if ($d.QsysLive.Status) { $d.PortText += "`r`nQ-SYS status:   $($d.QsysLive.Status)" }
                $d.PortText += "`r`nQ-SYS Designer: " + $(if ($designer) { "$($designer.Version) will open ($($designer.Note))" } else { "none found in $QsysRoot" })
            }
            # Crestron: a device with HTTPS open (and not a Q-SYS Core) is asked for Crestron's sign-in page.
            $crestron = $null
            if (@($open | Where-Object { $_.Port -eq 443 }).Count -and -not @($open | Where-Object { $_.Port -eq 1710 }).Count) {
                $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
                $crestron = Get-CrestronDevice -Address $d.IP -SignIns @()      # is it a Crestron web device at all?
                if ($crestron) {
                    $signed = Resolve-ScanSignIn -Device $d -Kind 'crestron' -What 'Crestron web sign-in' -WithUsername -SignIns @(Get-CrestronSignIns -Device $d) -Try {
                        param($user, $password, $device)
                        $r = Get-CrestronDevice -Address $device.IP -SignIns @([pscustomobject]@{ Username = $user; Password = $password })
                        if ($r -and $r.SignedIn) { $r } elseif ($r) { 'REFUSED' }
                    }
                    if ($signed) { $crestron = $signed }
                }
                $form.Cursor = [System.Windows.Forms.Cursors]::Default
                if ($crestron -and $crestron.SignedIn) {
                    Set-DeviceFact -Device $d -Name Hostname -Value $crestron.Name   -Source 'device'
                    Set-DeviceFact -Device $d -Name Model    -Value $crestron.Model  -Source 'device'
                    Set-DeviceFact -Device $d -Name Serial   -Value $crestron.Serial -Source 'device'
                    Set-DeviceFact -Device $d -Name MAC      -Value $crestron.Mac    -Source 'device'
                    Set-DeviceFact -Device $d -Name Firmware -Value $crestron.Firmware -Source 'device'
                }
                elseif ($crestron) { $d.PortText += "`r`n`r`nCrestron: web sign-in page found; the documented and default sign-ins were refused" }
            }
            Add-Member -InputObject $d -NotePropertyName Crestron -NotePropertyValue $crestron -Force
            # The other devices that will say what they are. Each lookup is short, and runs only
            # when the port that goes with it is open.
            $openPorts = @($open | ForEach-Object { $_.Port })
            $form.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            try {
                $extron = $null
                if ($openPorts -contains 23) {            # Extron device, by its telnet greeting
                    $extron = Get-ExtronInfo -Address $d.IP
                    if ($extron) {
                        Set-DeviceFact -Device $d -Name Hostname -Value $extron.Name     -Source 'device'
                        Set-DeviceFact -Device $d -Name Model    -Value "Extron $($extron.Model)" -Source 'device'
                        Set-DeviceFact -Device $d -Name MAC      -Value $extron.Mac      -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $extron.Firmware -Source 'device'
                        if ($extron.NeedsPassword) { $d.PortText += "`r`n`r`nExtron: telnet asks for a password; name, MAC and ties were not read" }
                    }
                }
                Add-Member -InputObject $d -NotePropertyName Extron -NotePropertyValue $extron -Force
                if ($openPorts -contains 4352) {          # projector, PJLink
                    $cred = Get-DeviceCredential -Device $d
                    $known = Get-SessionSignIn -Kind 'pjlink' -Device $d
                    $passwords = @(@($(if ($known) { $known.Password }); $(if ($cred) { $cred.Password }); $DefaultProjectorPassword; $DefaultDevicePassword) | Where-Object { $_ } | Select-Object -Unique) + @('')
                    $pj = Resolve-ScanSignIn -Device $d -Kind 'pjlink' -What 'PJLink password' -SignIns @($passwords | ForEach-Object { [pscustomobject]@{ Username = ''; Password = $_ } }) -Try {
                        param($user, $password, $device)
                        Get-PjLinkInfo -Address $device.IP -Passwords @($password)
                    }
                    if ($pj) {
                        Set-DeviceFact -Device $d -Name Hostname -Value $pj.Name     -Source 'device'
                        Set-DeviceFact -Device $d -Name Model    -Value $pj.Model    -Source 'device'
                        Set-DeviceFact -Device $d -Name Serial   -Value $pj.Serial   -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $pj.Firmware -Source 'device'
                    }
                }
                if ($openPorts -contains 20060) {         # Sony display
                    $sony = Get-SonyDisplayInfo -Address $d.IP
                    Set-DeviceFact -Device $d -Name Model -Value $sony.Model -Source 'device'
                    Set-DeviceFact -Device $d -Name MAC   -Value $sony.Mac   -Source 'device'
                }
                if ($openPorts -contains 554 -and $openPorts -contains 80) {      # Axis camera
                    $axis = Get-AxisDeviceInfo -Address $d.IP
                    if ($axis) {
                        Set-DeviceFact -Device $d -Name Model    -Value $axis.Model    -Source 'device'
                        Set-DeviceFact -Device $d -Name Serial   -Value $axis.Serial   -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $axis.Firmware -Source 'device'
                    }
                }
                # Sony PTZ camera: a device with a web page on port 80 that answers VISCA over IP (UDP 52381,
                # which a port check cannot see), or whose web page is Sony's. With VISCA off it still gets
                # the button; the window says how to switch VISCA on.
                $sonyPtz = $null
                if ($openPorts -contains 80 -and -not @($openPorts | Where-Object { $_ -in 1710, 3001, 4352, 5985, 20060 }).Count) {
                    $sonyPtz = Get-SonyPtzInfo -Address $d.IP
                    if ($sonyPtz -and $sonyPtz.Note) { $d.PortText += "`r`n`r`nSony camera: $($sonyPtz.Note)" }
                    if ($sonyPtz -and $sonyPtz.Model) {
                        # The register may name a colour variant (SRG-A12W) of the model the camera reports (SRG-A12).
                        $model = if ("$($d.Model)" -like "$($sonyPtz.Model)*") { $d.Model } else { $sonyPtz.Model }
                        Set-DeviceFact -Device $d -Name Model    -Value $model             -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $sonyPtz.Firmware  -Source 'device'
                    }
                }
                Add-Member -InputObject $d -NotePropertyName SonyPtz -NotePropertyValue $sonyPtz -Force
                # Epson projector with Web Control: a web page on port 80 whose Server header is SEIKO EPSON
                # (these answer on 80 with PJLink usually off). Checked before Grandview, which also lives on 80.
                $epson = $null
                if (-not $sonyPtz -and $openPorts -contains 80 -and -not @($openPorts | Where-Object { $_ -in 443, 1710, 3001, 5985, 20060 }).Count) {
                    $epson = Get-EpsonInfo -Address $d.IP
                    if ($epson) {
                        Set-DeviceFact -Device $d -Name Model  -Value $(if ($epson.Model) { $epson.Model } else { 'Epson projector' }) -Source 'device'
                        if ($epson.Serial) { Set-DeviceFact -Device $d -Name Serial -Value $epson.Serial -Source 'device' }
                    }
                }
                Add-Member -InputObject $d -NotePropertyName Epson -NotePropertyValue $epson -Force
                # Grandview screen: a web page on port 80 and none of the other device ports (and not an Epson).
                $grandview = $null
                if (-not $epson -and -not $sonyPtz -and $openPorts -contains 80 -and -not @($openPorts | Where-Object { $_ -in 443, 554, 1710, 3001, 4352, 5985, 20060 }).Count) {
                    $grandview = Get-GrandviewInfo -Address $d.IP
                    if ($grandview) {
                        Set-DeviceFact -Device $d -Name Hostname -Value $grandview.Name     -Source 'device'
                        Set-DeviceFact -Device $d -Name Model    -Value 'Grandview screen'  -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $grandview.Firmware -Source 'device'
                    }
                }
                Add-Member -InputObject $d -NotePropertyName Grandview -NotePropertyValue $grandview -Force
                # LIFX light: no TCP port open; it answers the LIFX version query on UDP 56700. The MAC it
                # reports is one below its Wi-Fi MAC, so the ARP value is kept.
                $lifx = $null
                if (-not $openPorts.Count) {
                    $lifx = Get-LifxInfo -Address $d.IP -TimeoutMs 500
                    if ($lifx) {
                        Set-DeviceFact -Device $d -Name Model    -Value $lifx.Model    -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $lifx.Firmware -Source 'device'
                        $d.PortText += "`r`n`r`nLIFX (UDP 56700): $($lifx.Name) - $(Get-LifxStateText -State $lifx.State)"
                        # Same rule as the MHI aircon rename below: a device of a scan, or with no type or a
                        # MAC-maker type, becomes type LIFX with the light's own name (its LIFX app label) in
                        # the Description. A light already typed LIFX takes a new name. A register's type stays.
                        $oldType = "$($d.Type)".Trim()
                        $fromScan = -not "$($d.Client)" -or $script:DiscoveredSites -contains "$($d.Client)"
                        if (-not $oldType -or $oldType -eq 'LIFX' -or $oldType -like 'Unknown device*' -or ($oldType -like '* device' -and $fromScan)) {
                            $lifxName = "$($lifx.Name)".Trim()
                            $oldDescription = "$($d.Description)"
                            $d.Type = 'LIFX'
                            $d.Description = if ($lifxName) { "$lifxName - LIFX" } else { 'LIFX' }
                            if ($oldDescription -ne $d.Description) { Write-ToolLog "    name: $(if ($oldDescription) { $oldDescription } else { '(none)' }) -> $($d.Description)" }
                        }
                    }
                }
                Add-Member -InputObject $d -NotePropertyName Lifx -NotePropertyValue $lifx -Force
                # MHI air conditioner: its WF-RAC Wi-Fi adapter answers on HTTPS 51443 (read only).
                if ($openPorts -contains 51443) {
                    # A scanned device first listed by its MAC maker (the adapter's MAC reads BroadLink), or
                    # with no type, is renamed: list label and Description. That includes a device of a saved
                    # scan (discovered-*.csv), where Update Site File then keeps the new name. A client
                    # register's own type stays.
                    $oldType = "$($d.Type)".Trim()
                    $fromScan = -not "$($d.Client)" -or $script:DiscoveredSites -contains "$($d.Client)"
                    if (-not $oldType -or $oldType -like 'Unknown device*' -or ($oldType -like '* device' -and $fromScan)) {
                        $d.Type = 'MHI air conditioner'
                        if ($oldType -and "$($d.Description)" -like "* - $oldType") { $d.Description = "$($d.Description)".Substring(0, "$($d.Description)".Length - $oldType.Length) + $d.Type }
                        elseif (-not "$($d.Description)" -or "$($d.Description)" -eq $oldType) { $d.Description = $d.Type }
                        Write-ToolLog "    type: $(if ($oldType) { $oldType } else { '(none)' }) -> $($d.Type)"
                    }
                    # The adapter serves one connection at a time: the port check's open socket to 51443
                    # must be closed first, or the read gets no answer (seen 10-12-2026).
                    foreach ($p in @($open | Where-Object { $_.Port -eq 51443 })) { try { $p.Client.Close() } catch { } }
                    $mhi = Get-MhiAirconInfo -Address $d.IP
                    if (-not $mhi) { Write-ToolLog '    MHI aircon: no answer on HTTPS 51443' }
                    if ($mhi) {
                        Set-DeviceFact -Device $d -Name Model    -Value $mhi.Model    -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $mhi.Firmware -Source 'device'
                        $d.PortText += "`r`n`r`nMHI aircon (HTTPS 51443, $($mhi.FirmType)): $(Get-MhiAirconStateText -State $mhi.Status.State)"
                    }
                }
                # A Windows PC with WinRM open (an MTR), but never this PC itself.
                $mine = @([System.Net.Dns]::GetHostAddresses([System.Net.Dns]::GetHostName()) | ForEach-Object { $_.ToString() })
                if ($openPorts -contains 5985 -and $mine -notcontains $d.IP) {
                    $cred = Get-DeviceCredential -Device $d
                    $user = if ($cred -and $cred.Username) { $cred.Username } else { $DefaultMtrAdminUser }
                    $pc = $null
                    if (Test-MtrLogoffTrustedHost -Target $d.IP) {      # not trusted yet: no lookup, and nothing to ask for
                        $known = Get-SessionSignIn -Kind 'winrm' -Device $d
                        $signIns = @($(if ($known) { $known }); @(@($(if ($cred) { $cred.Password }), $DefaultMtrAdminPassword, $DefaultDevicePassword) | Where-Object { $_ } | Select-Object -Unique | ForEach-Object { [pscustomobject]@{ Username = $user; Password = $_ } }))
                        $pc = Resolve-ScanSignIn -Device $d -Kind 'winrm' -What 'Windows sign-in (WinRM)' -WithUsername -SignIns $signIns -Try {
                            param($user, $password, $device)
                            Get-MtrSystemInfo -Target $device.IP -Username $user -Passwords @($password)
                        }
                    }
                    if ($pc) {
                        Set-DeviceFact -Device $d -Name Hostname -Value $pc.Hostname -Source 'device'
                        Set-DeviceFact -Device $d -Name Model    -Value $pc.Model    -Source 'device'
                        Set-DeviceFact -Device $d -Name Serial   -Value $pc.Serial   -Source 'device'
                        Set-DeviceFact -Device $d -Name Firmware -Value $(if ($pc.Bios) { "BIOS $($pc.Bios)" }) -Source 'device'
                        $d.PortText += "`r`n`r`nWindows:     $($pc.Windows)"
                        if ($pc.TeamsRooms) { $d.PortText += "`r`nTeams Rooms: $($pc.TeamsRooms)" }
                    }
                }
            }
            catch { Write-ToolLog "ERROR device lookup on $(Format-LogDevice $d): $($_.Exception.Message)" }
            finally { $form.Cursor = [System.Windows.Forms.Cursors]::Default }
            $d.Actions = @(Get-DeviceActions -Device $d -OpenPorts @($open | ForEach-Object { $_.Port }) -Dante ($null -ne $danteName))
            Write-ToolLog ("  scanned {0}: {1} | ports {2} | model {3} | firmware {4} | buttons {5}" -f (Format-LogDevice $d), $d.State, $(if ($open.Count) { ($open | ForEach-Object { $_.Port }) -join ',' } else { 'none' }), "$(Get-ResolvedFact -Device $d -Name Model)", "$(Get-ResolvedFact -Device $d -Name Firmware)", $(if ($d.Actions.Count) { ($d.Actions | ForEach-Object { $_.Label }) -join ', ' } else { 'none' }))
            Stop-Scan
            $changed = $true
        }
    }
    if ($changed) {
        $cboDevice.Invalidate()
        if (Get-CurrentDevice) { Show-Device }
    }
})

# Every status bar message goes in the log, except the ping count that the timer refreshes.
$script:LastLoggedStatus = ''
$status.Add_TextChanged({
    $t = "$($status.Text)"
    if (-not $t -or $t -eq $script:LastLoggedStatus -or $t -match '^Pinging \d+ devices|devices reply to ping\. Checked ') { return }
    $script:LastLoggedStatus = $t
    Write-ToolLog "STATUS $t"
})

# Opens on "<Site Template Not Selected>", ready for a typed address.
$form.Add_Shown({ $timer.Start(); $cboClient.SelectedIndex = 0 })
$form.Add_FormClosed({
    Write-ToolLog 'CLOSE'
    $timer.Stop(); Stop-Scan
    if (Test-Path -LiteralPath $script:VncFolder) { foreach ($file in [System.IO.Directory]::GetFiles($script:VncFolder, '*.vncpw')) { [System.IO.File]::Delete($file) } }
})
[void]$form.ShowDialog()

# The main window has closed. Module windows (logoff, diagnostic, remotes, matrix ...) run on
# their own threads and would otherwise be left behind with nothing driving them, and their
# timers then fail with "The pipeline has been stopped". Ask each to close, so it runs its own
# closing steps (ending a diagnostic run, logging out of a device), give them a few seconds,
# then end the program.
$closeBy = (Get-Date).AddSeconds(6)
while (@($script:ModuleWindows | Where-Object { -not $_.Handle.IsCompleted }).Count -and (Get-Date) -lt $closeBy) {
    [void][MtrToolWindows]::CloseAll()
    Start-Sleep -Milliseconds 300
}
[Environment]::Exit(0)
