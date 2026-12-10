<#
.SYNOPSIS
  MTR / AV room PC diagnostic: USB, camera and audio inventory, USB event logs and power settings.
  READ-ONLY: makes no changes to the PC.

.DESCRIPTION
  Collects what is needed to chase camera and USB drop-outs on a Teams Rooms or house PC:
  system details, cameras with their USB link path, audio devices, USB devices, problem devices,
  USB / PnP event logs, power and USB power-saving settings, restarts, camera access and drivers.

  Nothing on the PC is changed. The only writes are the output folder and the zip made from it.

  Run as administrator where possible. Without it the group policy summary is skipped and Teams
  is checked for the current user only, and the summary says so.

.PARAMETER Days
  How many days of event logs to read. Default 60.

.PARAMETER Monitor
  After the report, watch camera, imaging and USB devices and log every drop, reconnect and status
  change to monitor_log.csv. Stop with Ctrl+C; the zip is written when it stops.

.PARAMETER IntervalSec
  Monitor poll interval in seconds. Default 5.

.PARAMETER MonitorMinutes
  Stop monitoring after this many minutes. Default 0 = until Ctrl+C.

.PARAMETER StopFile
  Monitor only: a file path to watch. When that file appears the monitor stops, as Ctrl+C would,
  and the zip is written. Used when the script is run remotely, where there is no Ctrl+C.

.PARAMETER MaxEvents
  Cap on the events read from each log (newest first). Default 20000.

.PARAMETER OutDir
  Where the zip is saved. Default: the logs folder next to the script.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\mtr_diag.ps1
  Report only, last 60 days of logs.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\mtr_diag.ps1 -Monitor -IntervalSec 5
  Report, then live monitor of camera / USB drops until Ctrl+C.

.EXAMPLE
  powershell -NoProfile -ExecutionPolicy Bypass -File .\mtr_diag.ps1 -Days 14 -OutDir C:\Temp
  Report with 14 days of logs, saved to C:\Temp.

.OUTPUTS
  <OutDir>\mtr_diag_<PC>_<yyyyMMdd-HHmmss>.zip holding summary.txt and the CSV files.

.NOTES
  Windows PowerShell 5.1, no modules, no internet.
  Exit codes: 0 done, 2 output folder could not be created, 3 PowerShell is in Constrained
  Language Mode, 4 zip failed (results left in the folder).
#>

[CmdletBinding()]
param(
    [ValidateRange(1, 3650)][int]$Days = 60,
    [switch]$Monitor,
    [ValidateRange(1, 3600)][int]$IntervalSec = 5,
    [ValidateRange(0, 100000)][int]$MonitorMinutes = 0,
    [ValidateRange(1, 1000000)][int]$MaxEvents = 20000,
    [string]$StopFile,
    [string]$OutDir = $(if ($PSScriptRoot) { Join-Path $PSScriptRoot 'logs' } else { Join-Path ([Environment]::GetFolderPath('Desktop')) 'logs' })
)

$ScriptVersion = '2026.11.12-002'
$ErrorActionPreference = 'Continue'

if ($ExecutionContext.SessionState.LanguageMode -ne 'FullLanguage') {
    Write-Host "PowerShell is in $($ExecutionContext.SessionState.LanguageMode) mode on this PC (AppLocker / WDAC). This diagnostic cannot run here." -ForegroundColor Red
    exit 3
}

$stamp  = Get-Date -Format 'yyyyMMdd-HHmmss'
$pcName = $env:COMPUTERNAME
$out    = [IO.Path]::Combine($OutDir, "mtr_diag_${pcName}_$stamp")
try {
    New-Item -ItemType Directory -Path $out -Force -ErrorAction Stop | Out-Null
} catch {
    Write-Host "Cannot create the output folder $out" -ForegroundColor Red
    Write-Host $_.Exception.Message -ForegroundColor Red
    exit 2
}
$summary = Join-Path $out 'summary.txt'
$since   = (Get-Date).AddDays(-$Days)
$isAdmin = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)

# Device names that mark a camera / capture / AV device (VID_2574 = AVer, VID_2935 = Magewell)
$avDevicePattern = '\bAVer\b|PTC3|\bPTZ\b|Magewell|USB Capture|Lightware|Taurus|\bUCX-|Camera|Webcam|VID_2574|VID_2935|Video|Capture'
# Tighter set for event messages, where "Video" and "Capture" match display-driver noise
$avEventPattern  = '\bAVer\b|PTC3|\bPTZ\b|Magewell|USB Capture|Lightware|Taurus|\bUCX-|Camera|Webcam|VID_2574|VID_2935|usbvideo'

$sumLines = New-Object System.Collections.Generic.List[string]
function Write-Sum {
    param([Parameter(ValueFromPipeline = $true)][AllowEmptyString()][string]$Text = '')
    process {
        $line = $Text.TrimEnd("`r", "`n")
        $sumLines.Add($line)
        Write-Host $line
    }
}
function Save-Summary {
    [IO.File]::WriteAllLines($summary, $sumLines, (New-Object System.Text.UTF8Encoding($true)))
}
function Write-Head {
    param([string]$Text)
    Write-Sum ''
    Write-Sum ('=' * 70)
    Write-Sum $Text
    Write-Sum ('=' * 70)
}
function Export-Diag {
    param($Data, [string]$Name)
    $rows = @($Data | Where-Object { $null -ne $_ })
    if ($rows.Count -eq 0) { Write-Sum "   ($Name not written - no rows)"; return }
    $rows | Export-Csv -LiteralPath (Join-Path $out $Name) -NoTypeInformation -Encoding UTF8
}

Write-Sum "MTR / AV PC diagnostic v$ScriptVersion - $(Get-Date -Format 'dd-MM-yyyy HH:mm:ss')"
Write-Sum "Running as admin: $isAdmin   |   Log window: last $Days days (since $($since.ToString('dd-MM-yyyy HH:mm')))"
if (-not $isAdmin) { Write-Sum 'NOT ADMIN: the group policy summary is skipped, Teams is checked for this user only, and some detail may be missing.' }

# ---------------------------------------------------------------- 1. SYSTEM
Write-Head '1. SYSTEM'
$cs   = Get-CimInstance Win32_ComputerSystem -ErrorAction SilentlyContinue
$bios = Get-CimInstance Win32_BIOS -ErrorAction SilentlyContinue
$os   = Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue
$prod = Get-CimInstance Win32_ComputerSystemProduct -ErrorAction SilentlyContinue
$lastBoot    = if ($os) { $os.LastBootUpTime } else { $null }
$fastStartup = (Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Power' -ErrorAction SilentlyContinue).HiberbootEnabled

$sys = [pscustomobject]@{
    ComputerName = $pcName
    Domain       = $cs.Domain
    LoggedOnUser = $cs.UserName
    Manufacturer = $cs.Manufacturer
    Model        = $cs.Model
    SystemSKU    = $cs.SystemSKUNumber
    Serial       = $bios.SerialNumber
    BIOS         = $bios.SMBIOSBIOSVersion
    UUID         = $prod.UUID
    OS           = $os.Caption
    OSVersion    = if ($os) { "$($os.Version) (build $($os.BuildNumber))" } else { $null }
    LastBoot     = $lastBoot
    UptimeHrs    = if ($lastBoot) { [math]::Round(((Get-Date) - $lastBoot).TotalHours, 1) } else { $null }
    RAM_GB       = if ($cs) { [math]::Round($cs.TotalPhysicalMemory / 1GB, 1) } else { $null }
}
$sys | Format-List | Out-String | Write-Sum
Export-Diag $sys 'system.csv'

Write-Sum 'Network (IP-enabled adapters):'
$net = Get-CimInstance Win32_NetworkAdapterConfiguration -Filter 'IPEnabled=True' -ErrorAction SilentlyContinue |
    Select-Object Description, MACAddress,
        @{n='IPv4';e={($_.IPAddress | Where-Object { $_ -match '^\d+\.' }) -join ', '}},
        @{n='Gateway';e={$_.DefaultIPGateway -join ', '}},
        @{n='DNS';e={$_.DNSServerSearchOrder -join ', '}}, DHCPEnabled
$net | Format-Table -AutoSize | Out-String -Width 200 | Write-Sum
Export-Diag $net 'network.csv'

# ---------------------------------------------------------------- 2. CAMERAS
Write-Head '2. CAMERAS / IMAGING / CAPTURE'
$allPnp = @(Get-PnpDevice -ErrorAction SilentlyContinue)
$devById = @{}
foreach ($d in $allPnp) { $devById[$d.InstanceId] = $d }
Export-Diag ($allPnp | Select-Object Status, Class, FriendlyName, Manufacturer, Present, InstanceId | Sort-Object Class, FriendlyName) 'all_pnp_devices.csv'

# One property query per device, cached
$propKeys = 'DEVPKEY_Device_Parent', 'DEVPKEY_Device_ProblemCode', 'DEVPKEY_Device_DriverVersion',
    'DEVPKEY_Device_BusReportedDeviceDesc', 'DEVPKEY_Device_LocationInfo', 'DEVPKEY_Device_LastArrivalDate',
    'DEVPKEY_Device_LastRemovalDate', 'DEVPKEY_Device_HardwareIds', 'DEVPKEY_Device_CompatibleIds'
$propCache = @{}
function Get-DevProps {
    param([string]$InstanceId)
    if (-not $propCache.ContainsKey($InstanceId)) {
        $h = @{}
        $dev = $devById[$InstanceId]
        if ($dev -and $dev.Present) {
            # Asks the device object directly. Get-PnpDeviceProperty re-enumerates every device on each call.
            $r = Invoke-CimMethod -InputObject $dev -MethodName GetDeviceProperties -Arguments @{ devicePropertyKeys = [string[]]$propKeys } -ErrorAction SilentlyContinue
            foreach ($dp in $r.deviceProperties) { $h[$dp.KeyName] = $dp.Data }
        } elseif ($dev) {
            # Devices that are not present are only reachable the slow way
            $dev | Get-PnpDeviceProperty -KeyName $propKeys -ErrorAction SilentlyContinue | ForEach-Object { $h[$_.KeyName] = $_.Data }
        }
        $propCache[$InstanceId] = $h
    }
    $propCache[$InstanceId]
}

function Get-DevDetail {
    param($Dev)
    $iid = $Dev.InstanceId
    $p = Get-DevProps $iid
    $parent = $p['DEVPKEY_Device_Parent']
    [pscustomobject]@{
        Name          = $Dev.FriendlyName
        Class         = $Dev.Class
        Status        = $Dev.Status
        Present       = $Dev.Present
        ProblemCode   = $p['DEVPKEY_Device_ProblemCode']
        Manufacturer  = $Dev.Manufacturer
        Driver        = $p['DEVPKEY_Device_DriverVersion']
        BusDesc       = $p['DEVPKEY_Device_BusReportedDeviceDesc']
        Location      = $p['DEVPKEY_Device_LocationInfo']
        LastArrival   = $p['DEVPKEY_Device_LastArrivalDate']
        LastRemoval   = $p['DEVPKEY_Device_LastRemovalDate']
        ParentDevice  = if ($parent) { $devById[$parent].FriendlyName } else { $null }
        ParentId      = $parent
        InstanceId    = $iid
    }
}

# What kind of hub a device is, from its hardware / compatible IDs (not its name, which is localised)
function Get-HubKind {
    param([string]$InstanceId)
    $p = Get-DevProps $InstanceId
    $ids = (@($InstanceId) + @($p['DEVPKEY_Device_HardwareIds']) + @($p['DEVPKEY_Device_CompatibleIds'])) -join ';'
    if     ($ids -match 'USB\\ROOT_HUB30')              { 'RootHub3' }
    elseif ($ids -match 'USB\\ROOT_HUB')                { 'RootHub2' }
    elseif ($ids -match 'USB\\USB30_HUB')               { 'SuperSpeedHub' }
    elseif ($ids -match 'USB\\USB20_HUB|USB\\Class_09') { 'Usb2Hub' }
    else { $null }
}

# Parents of a device, nearest first, up to (not including) the host controller
function Get-UsbPath {
    param([string]$InstanceId)
    $id = $InstanceId
    for ($i = 0; $i -lt 10; $i++) {
        $p = (Get-DevProps $id)['DEVPKEY_Device_Parent']
        if (-not $p -or $p -like 'PCI\*' -or $p -like 'ACPI*' -or $p -like 'ROOT\*' -or $p -like 'HTREE\*') { break }
        [pscustomobject]@{ InstanceId = $p; Name = $devById[$p].FriendlyName; Hub = (Get-HubKind $p) }
        $id = $p
    }
}

$cams = @($allPnp | Where-Object {
    ($_.Class -in 'Camera', 'Image') -or
    ($_.Class -eq 'Media' -and $_.FriendlyName -match $avDevicePattern) -or
    ($_.FriendlyName -match '\bAVer\b|Magewell|USB Capture|PTC3|\bPTZ\b')
})
$camDetail = @($cams | ForEach-Object { Get-DevDetail $_ } | Sort-Object Present -Descending)
Write-Sum 'Present now:'
$camDetail | Where-Object Present | Format-List Name, Class, Status, ProblemCode, Manufacturer, Driver, BusDesc, Location, LastArrival, LastRemoval, ParentDevice | Out-String -Width 200 | Write-Sum
Write-Sum 'Previously connected but NOT present now (ghost devices - useful history):'
$camDetail | Where-Object { -not $_.Present } | Format-Table Name, Class, LastArrival, LastRemoval -AutoSize | Out-String -Width 200 | Write-Sum
Export-Diag $camDetail 'cameras.csv'

# Boot check + USB link: did each camera come up with the PC at last boot, and what is it plugged into?
Write-Sum ''
Write-Sum "Boot check (last boot $(if ($lastBoot) { $lastBoot.ToString('dd-MM-yyyy HH:mm:ss') } else { 'unknown' })) + USB link path:"
$linkText = @{
    SuperSpeedHub = 'USB 3 (on a SuperSpeed hub)'
    Usb2Hub       = 'USB 2 (on a USB 2 hub, or the USB 2 side of a USB 3 hub)'
    RootHub3      = 'Direct on a USB 3 controller port - USB 2 or USB 3, PnP does not show which'
    RootHub2      = 'USB 2 (direct on a USB 2 controller)'
}
$bootChk = foreach ($c in ($camDetail | Where-Object { $_.Present -and $_.Class -in 'Camera', 'Image' })) {
    $arr  = $c.LastArrival
    $mins = if ($arr -and $lastBoot) { [math]::Round(((Get-Date $arr) - $lastBoot).TotalMinutes, 1) } else { $null }
    $path = @(Get-UsbPath $c.InstanceId)
    $hub  = $path | Where-Object { $_.Hub } | Select-Object -First 1
    [pscustomobject]@{
        Camera         = $c.Name
        LastArrival    = $arr
        MinsAfterBoot  = $mins
        CameUpWithBoot = if ($null -ne $mins) { $mins -le 10 } else { 'unknown' }
        Link           = if ($hub) { $linkText[$hub.Hub] } else { 'Not on a USB hub (built-in or virtual device)' }
        UsbPath        = ($path | ForEach-Object { if ($_.Hub) { "$($_.Name) [$($_.Hub)]" } else { $_.Name } }) -join '  <-  '
    }
}
$bootChk | Format-List | Out-String -Width 250 | Write-Sum
Write-Sum '  CameUpWithBoot False = camera (re)connected well after boot - it was replugged, host-switched, or did not enumerate at boot.'
if ($fastStartup -eq 1) {
    Write-Sum '  Fast startup is ON: a shutdown and power-on may not count as a boot, so CameUpWithBoot False can be a false alarm here.'
}
Export-Diag $bootChk 'camera_boot_check.csv'

# ---------------------------------------------------------------- 3. AUDIO
Write-Head '3. AUDIO DEVICES'
$audio = $allPnp | Where-Object { $_.Class -in 'AudioEndpoint', 'Media', 'AudioProcessingObject' -and $_.Present } |
    ForEach-Object { Get-DevDetail $_ }
$audio | Format-Table Name, Class, Status, Driver, ParentDevice -AutoSize | Out-String -Width 220 | Write-Sum
Export-Diag $audio 'audio.csv'

Write-Sum 'Sound devices (Win32_SoundDevice):'
Get-CimInstance Win32_SoundDevice -ErrorAction SilentlyContinue | Select-Object Name, Manufacturer, Status |
    Format-Table -AutoSize | Out-String -Width 200 | Write-Sum

# ---------------------------------------------------------------- 4. USB
Write-Head '4. USB CONTROLLERS / HUBS / DEVICES (present)'
$usb = $allPnp | Where-Object { $_.Present -and ($_.Class -in 'USB', 'USBDevice' -or $_.InstanceId -like 'USB\*') } |
    ForEach-Object { Get-DevDetail $_ }
$usb | Sort-Object Class, Name | Format-Table Name, Status, BusDesc, Location, ParentDevice -AutoSize | Out-String -Width 240 | Write-Sum
Export-Diag $usb 'usb_devices.csv'

Write-Sum 'USB host controllers:'
Get-CimInstance Win32_USBController -ErrorAction SilentlyContinue | Select-Object Name, Manufacturer, Status |
    Format-Table -AutoSize | Out-String -Width 200 | Write-Sum

# ---------------------------------------------------------------- 5. PROBLEM DEVICES
Write-Head '5. DEVICES WITH PROBLEMS (present, status not OK)'
$prob = @($allPnp | Where-Object { $_.Present -and $_.Status -ne 'OK' } | ForEach-Object { Get-DevDetail $_ })
if ($prob.Count -gt 0) {
    $prob | Format-Table Name, Class, Status, ProblemCode, ParentDevice -AutoSize | Out-String -Width 220 | Write-Sum
    Export-Diag $prob 'problem_devices.csv'
} else { Write-Sum 'None.' }

# ---------------------------------------------------------------- 6. EVENT LOGS
Write-Head "6. USB / PnP EVENT LOGS (last $Days days)"

# Reads one log, newest first, capped at -MaxEvents. Reports why when nothing comes back.
function Get-DiagEvents {
    param([string]$Label, [hashtable]$Filter, [string]$LogName, [string]$XPath)
    try {
        $ev = if ($XPath) { @(Get-WinEvent -LogName $LogName -FilterXPath $XPath -MaxEvents $MaxEvents -ErrorAction Stop) }
              else        { @(Get-WinEvent -FilterHashtable $Filter -MaxEvents $MaxEvents -ErrorAction Stop) }
        if ($ev.Count -ge $MaxEvents) { Write-Sum "${Label}: capped at the newest $MaxEvents events (raise -MaxEvents for more)." }
        $ev
    } catch {
        if ($_.FullyQualifiedErrorId -like 'NoMatchingEventsFound*') { Write-Sum "${Label}: no events in the window." }
        else { Write-Sum "${Label}: not readable - $($_.Exception.Message)" }
    }
}

$events = New-Object System.Collections.Generic.List[object]

# System log: USB / PnP providers at any level, plus any error or warning that names an AV device.
# Filtered in the query so the other System events are never read.
$usbProviders = 'Microsoft-Windows-USB-USBHUB3', 'Microsoft-Windows-USB-USBXHCI', 'Microsoft-Windows-USB-USBHUB',
    'Microsoft-Windows-USB-USBPORT', 'Microsoft-Windows-USB-UCX', 'Microsoft-Windows-Kernel-PnP',
    'Microsoft-Windows-UserPnp', 'Microsoft-Windows-DriverFrameworks-UserMode',
    'USBHUB3', 'USBXHCI', 'usbhub', 'usbehci', 'usbccgp', 'usbvideo', 'USB', 'iusb3xhc', 'iusb3hub'
$sinceUtc   = $since.ToUniversalTime().ToString('yyyy-MM-ddTHH:mm:ss.fffZ')
$provClause = ($usbProviders | ForEach-Object { "@Name='$_'" }) -join ' or '
$sysXPath   = "*[System[TimeCreated[@SystemTime>='$sinceUtc'] and (Provider[$provClause] or Level=1 or Level=2 or Level=3)]]"
Get-DiagEvents -Label 'System log' -LogName 'System' -XPath $sysXPath |
    Where-Object { $usbProviders -contains $_.ProviderName -or $_.Message -match $avEventPattern } |
    ForEach-Object { $events.Add($_) }

# Kernel-PnP Configuration log: 400 configured, 410 started, 411 problem starting, 420 deleted, 430 needs further install
Get-DiagEvents -Label 'Kernel-PnP/Configuration log' -Filter @{ LogName = 'Microsoft-Windows-Kernel-PnP/Configuration'; StartTime = $since } |
    ForEach-Object { $events.Add($_) }

# User-mode driver framework log (USB connect / disconnect) - often disabled by default
Get-DiagEvents -Label 'DriverFrameworks-UserMode log' -Filter @{ LogName = 'Microsoft-Windows-DriverFrameworks-UserMode/Operational'; StartTime = $since } |
    ForEach-Object { $events.Add($_) }

# Device setup log
Get-DiagEvents -Label 'DeviceSetupManager log' -Filter @{ LogName = 'Microsoft-Windows-DeviceSetupManager/Admin'; StartTime = $since } |
    ForEach-Object { $events.Add($_) }

$evOut = @($events | Sort-Object TimeCreated | Select-Object TimeCreated, LogName, ProviderName, Id, Level, LevelDisplayName,
    @{n='AV_Related';e={ [bool]($_.Message -match $avEventPattern) }},
    @{n='Message';e={ ("$($_.Message)" -replace '\s+', ' ').Trim() }})
Export-Diag $evOut 'usb_pnp_events.csv'

$errs = @($evOut | Where-Object { ($_.Level -ge 1 -and $_.Level -le 3) -or ($_.LogName -like '*Kernel-PnP*' -and $_.Id -in 411, 430) })
Write-Sum "Total USB/PnP events: $($evOut.Count)   |   Errors/warnings/problem starts: $($errs.Count)"
Write-Sum ''
Write-Sum 'Errors / warnings / problem starts (latest 40):'
$errs | Select-Object -Last 40 | Format-Table TimeCreated, ProviderName, Id, LevelDisplayName,
    @{n='Message';e={ if ($_.Message.Length -gt 110) { $_.Message.Substring(0,110) + '...' } else { $_.Message } }} -AutoSize -Wrap |
    Out-String -Width 260 | Write-Sum

Write-Sum 'AV-related events - cameras / capture / Lightware (latest 40):'
$evOut | Where-Object AV_Related | Select-Object -Last 40 | Format-Table TimeCreated, ProviderName, Id,
    @{n='Message';e={ if ($_.Message.Length -gt 120) { $_.Message.Substring(0,120) + '...' } else { $_.Message } }} -AutoSize -Wrap |
    Out-String -Width 260 | Write-Sum

# Power and restart events, read once and used here and in section 8
$pwrEvents = @(Get-DiagEvents -Label 'Power / restart events' -Filter @{ LogName = 'System'; StartTime = $since; Id = 1, 41, 42, 107, 1074, 6005, 6006, 6008 })

Write-Sum 'Unexpected shutdowns / sleep-resume (can drop USB):'
$slp = @($pwrEvents | Where-Object { $_.Id -in 1, 41, 42, 107, 6008 -and $_.ProviderName -match 'Kernel-Power|Power-Troubleshooter|EventLog' })
if ($slp.Count -gt 0) {
    $slp | Select-Object TimeCreated, ProviderName, Id -First 30 | Format-Table -AutoSize | Out-String | Write-Sum
} else { Write-Sum '   None found.' }

# ---------------------------------------------------------------- 7. POWER / USB SETTINGS (READ ONLY)
Write-Head '7. POWER / USB SETTINGS (read only - nothing changed)'

$scheme = (powercfg /getactivescheme 2>$null) -join ' '
Write-Sum "Active power plan: $scheme"

# Reads a setting from the active plan (hidden ones included). The last two hex values in the
# output are always the current AC and DC index, whatever the display language.
function Get-PowerSetting {
    param([string]$Sub, [string]$Setting)
    $txt = powercfg /qh SCHEME_CURRENT $Sub $Setting 2>$null
    $hex = @([regex]::Matches(($txt -join "`n"), '0x[0-9a-fA-F]{8}') | ForEach-Object { $_.Value })
    if ($hex.Count -ge 2) {
        [pscustomobject]@{ AC = [Convert]::ToUInt32($hex[-2], 16); DC = [Convert]::ToUInt32($hex[-1], 16) }
    } else { $null }
}

$SUB_USB   = '2a737441-1930-4402-8d77-b2bebba308a3'
$SUB_PCIE  = '501a4d13-42af-4429-9fd1-a8218c268e20'
$SUB_SLEEP = '238c9fa8-0aad-41ed-83f4-97be242c8f20'
$SUB_VIDEO = '7516b95f-f776-4464-8c53-06167f40cc99'

$fmtSeconds = { param($v) if ($v -eq 0) { 'Never' } else { "$v s ($([math]::Round($v / 60)) min)" } }
$psList = @(
    @{ N = 'USB selective suspend';                  S = $SUB_USB;   G = '48e6b7a6-50f5-4782-a5d4-53bb8f07e226'; M = { param($v) switch ($v) { 0 { 'Disabled' } 1 { 'ENABLED (can suspend idle USB)' } default { "$v" } } } },
    @{ N = 'USB hub selective suspend timeout';      S = $SUB_USB;   G = '0853a681-27c8-4100-a2fd-82013e970683'; M = { param($v) "$v ms" } },
    @{ N = 'USB 3 link power management';            S = $SUB_USB;   G = 'd4e98f31-5ffe-4ce1-be31-1b38b384c009'; M = { param($v) switch ($v) { 0 { 'Off' } 1 { 'Minimum power savings' } 2 { 'Moderate power savings' } 3 { 'MAXIMUM power savings' } default { "$v" } } } },
    @{ N = 'USB IOC setting';                        S = $SUB_USB;   G = '498c044a-201b-4631-a522-5c744ed4e678'; M = { param($v) "$v" } },
    @{ N = 'PCI Express link state (ASPM)';          S = $SUB_PCIE;  G = 'ee12f906-d277-404b-b6da-e5fa1a576df5'; M = { param($v) switch ($v) { 0 { 'Off' } 1 { 'Moderate power savings' } 2 { 'MAXIMUM power savings' } default { "$v" } } } },
    @{ N = 'Sleep after';                            S = $SUB_SLEEP; G = '29f6c1db-86da-48c5-9fdb-f2b67b1f44da'; M = $fmtSeconds },
    @{ N = 'Hibernate after';                        S = $SUB_SLEEP; G = '9d7815a6-7ee4-497e-8888-515a05f02364'; M = $fmtSeconds },
    @{ N = 'Turn off display after';                 S = $SUB_VIDEO; G = '3c0bc021-c8a8-4e07-a973-6b14cbcb2b7e'; M = $fmtSeconds }
)
$psOut = foreach ($p in $psList) {
    $v = Get-PowerSetting $p.S $p.G
    [pscustomobject]@{
        Setting = $p.N
        AC      = if ($v) { & $p.M $v.AC } else { 'not readable / not present' }
        DC      = if ($v) { & $p.M $v.DC } else { '' }
        Guid    = $p.G
    }
}
$psOut | Format-Table Setting, AC, DC -AutoSize | Out-String -Width 220 | Write-Sum
Export-Diag $psOut 'power_settings.csv'

Write-Sum 'Registry: HKLM\SYSTEM\CurrentControlSet\Services\USB'
$usbSvc = Get-ItemProperty 'HKLM:\SYSTEM\CurrentControlSet\Services\USB' -ErrorAction SilentlyContinue
Write-Sum ("   DisableSelectiveSuspend = {0}   (1 = selective suspend disabled system-wide, blank = not set)" -f $usbSvc.DisableSelectiveSuspend)

Write-Sum ''
Write-Sum 'Fast startup (HiberbootEnabled, 1 = on):'
Write-Sum "   $fastStartup"
Write-Sum 'Sleep states available (powercfg /a):'
(powercfg /a 2>$null) | ForEach-Object { Write-Sum "   $_" }

# Per-device power management: every xHCI controller and hub, plus each camera / capture device and its USB parents
Write-Sum ''
Write-Sum 'Per-device power saving (Device Manager > Power Management tab + registry Device Parameters):'
$pmRole = @{}
foreach ($d in $allPnp) {
    if (-not $d.Present) { continue }
    if ($d.Service -eq 'USBXHCI') { $pmRole[$d.InstanceId] = 'xHCI controller' }
    elseif ($d.Service -in 'USBHUB3', 'usbhub') { $pmRole[$d.InstanceId] = 'Hub' }
}
foreach ($c in ($cams | Where-Object Present)) {
    if (-not $pmRole.ContainsKey($c.InstanceId)) { $pmRole[$c.InstanceId] = 'Camera / capture' }
    foreach ($n in @(Get-UsbPath $c.InstanceId)) {
        if ($n.InstanceId -like 'USB\*' -and -not $pmRole.ContainsKey($n.InstanceId)) { $pmRole[$n.InstanceId] = 'Camera / capture parent' }
    }
}
$wmiEnable = @(Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceEnable -ErrorAction SilentlyContinue)
$wmiWake   = @(Get-CimInstance -Namespace root\wmi -ClassName MSPower_DeviceWakeEnable -ErrorAction SilentlyContinue)
$pmUnread  = if ($wmiEnable.Count -gt 0) { 'n/a' } else { 'not readable' }
$pmOut = foreach ($iid in $pmRole.Keys) {
    $d  = $devById[$iid]
    $dp = Get-ItemProperty -LiteralPath "HKLM:\SYSTEM\CurrentControlSet\Enum\$iid\Device Parameters" -ErrorAction SilentlyContinue
    $we = $wmiEnable | Where-Object { $_.InstanceName -like "$iid*" } | Select-Object -First 1
    $ww = $wmiWake   | Where-Object { $_.InstanceName -like "$iid*" } | Select-Object -First 1
    [pscustomobject]@{
        Role                           = $pmRole[$iid]
        Device                         = $d.FriendlyName
        BusDesc                        = (Get-DevProps $iid)['DEVPKEY_Device_BusReportedDeviceDesc']
        AllowTurnOffToSavePower        = if ($we) { $we.Enable } else { $pmUnread }
        AllowWake                      = if ($ww) { $ww.Enable } else { $pmUnread }
        EnhancedPowerManagementEnabled = $dp.EnhancedPowerManagementEnabled
        SelectiveSuspendEnabled        = $dp.SelectiveSuspendEnabled
        AllowIdleIrpInD3               = $dp.AllowIdleIrpInD3
        DeviceSelectiveSuspended       = $dp.DeviceSelectiveSuspended
        IdleInWorkingState             = $dp.IdleInWorkingState
        InstanceId                     = $iid
    }
}
$pmOut | Sort-Object Role, Device | Format-Table Role, Device, BusDesc, AllowTurnOffToSavePower, EnhancedPowerManagementEnabled, SelectiveSuspendEnabled, AllowIdleIrpInD3 -AutoSize |
    Out-String -Width 250 | Write-Sum
Write-Sum '   AllowTurnOffToSavePower True = Windows may power the device down when idle. n/a = the device has no such option.'
Write-Sum '   Blank registry values = driver default.'
if ($wmiEnable.Count -eq 0) { Write-Sum "   not readable = Windows returned no per-device power data (running as admin: $isAdmin)." }
Export-Diag $pmOut 'device_power_mgmt.csv'

# Group policy enforced power settings
Write-Sum ''
Write-Sum 'Policy-enforced power settings (HKLM\SOFTWARE\Policies\Microsoft\Power\PowerSettings):'
$polRoot = 'HKLM:\SOFTWARE\Policies\Microsoft\Power\PowerSettings'
if (Test-Path $polRoot) {
    Get-ChildItem $polRoot -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
        $vals = Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue
        $names = if ($vals) { $vals.PSObject.Properties | Where-Object { $_.Name -notmatch '^PS' } | ForEach-Object { "$($_.Name)=$($_.Value)" } }
        if ($names) { Write-Sum ("   {0}  {1}" -f $_.PSChildName, ($names -join '  ')) }
    }
    Write-Sum '   GUID key = power setting GUID (match against power_settings.csv). These override local changes.'
} else { Write-Sum '   None found (power plan not enforced by policy registry).' }
Write-Sum 'Active power plan policy (ActivePowerScheme):'
$aps = (Get-ItemProperty $polRoot -ErrorAction SilentlyContinue).ActivePowerScheme
Write-Sum ("   {0}" -f $(if ($aps) { $aps } else { 'not set by policy' }))

Write-Sum 'Computer group policy summary (gpresult):'
if ($isAdmin) {
    $gpTxt = gpresult.exe /scope computer /r 2>$null
    if ($LASTEXITCODE -eq 0 -and $gpTxt) {
        $gpTxt | Out-File -LiteralPath (Join-Path $out 'gpresult_computer.txt') -Encoding utf8
        Write-Sum '   Saved: gpresult_computer.txt'
    } else { Write-Sum "   gpresult failed (exit code $LASTEXITCODE) - not saved." }
} else { Write-Sum '   Skipped - needs admin.' }

# ---------------------------------------------------------------- 8. RESTARTS
Write-Head "8. RESTARTS - who / what triggered them (last $Days days)"
$rb = @($pwrEvents | Where-Object { $_.Id -in 41, 1074, 6005, 6006, 6008 } | Sort-Object TimeCreated -Descending | Select-Object TimeCreated, Id,
    @{n='Event';e={ switch ($_.Id) { 1074 {'Restart/shutdown requested'} 6005 {'Event log started (boot)'} 6006 {'Clean shutdown'} 6008 {'UNEXPECTED shutdown'} 41 {'Kernel-Power: rebooted without clean shutdown'} } }},
    @{n='Detail';e={ if ($_.Id -eq 1074) { $m = ("$($_.Message)" -replace '\s+', ' ').Trim(); $m.Substring(0, [math]::Min(200, $m.Length)) } else { '' } }})
if ($rb.Count -gt 0) {
    $rb | Select-Object -First 40 | Format-Table -AutoSize -Wrap | Out-String -Width 260 | Write-Sum
    Export-Diag $rb 'restarts.csv'
} else { Write-Sum 'No restart events found.' }

Write-Sum 'Scheduled tasks that restart / shut down the PC:'
Get-ScheduledTask -ErrorAction SilentlyContinue | Where-Object {
    ($_.Actions | ForEach-Object { "$($_.Execute) $($_.Arguments)" }) -match 'shutdown|restart|reboot|Restart-Computer'
} | ForEach-Object {
    $ti = $_ | Get-ScheduledTaskInfo -ErrorAction SilentlyContinue
    Write-Sum ("   {0}{1}  state={2}  next={3}  last={4}" -f $_.TaskPath, $_.TaskName, $_.State, $ti.NextRunTime, $ti.LastRunTime)
}

# ---------------------------------------------------------------- 9. CAMERA ACCESS / SERVICES
Write-Head '9. CAMERA ACCESS / SERVICES'
Write-Sum 'Camera privacy (ConsentStore webcam, machine):'
Write-Sum ("   {0}" -f (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\CapabilityAccessManager\ConsentStore\webcam' -ErrorAction SilentlyContinue).Value)
$camPol = Get-ItemProperty 'HKLM:\SOFTWARE\Policies\Microsoft\Windows\AppPrivacy' -ErrorAction SilentlyContinue
Write-Sum ("   Policy LetAppsAccessCamera = {0}   (blank = not set, 0 user decides, 1 force allow, 2 force deny)" -f $camPol.LetAppsAccessCamera)
Write-Sum 'Camera services:'
Get-Service FrameServer, FrameServerMonitor, Audiosrv, AudioEndpointBuilder -ErrorAction SilentlyContinue |
    Select-Object Name, DisplayName, Status, StartType | Format-Table -AutoSize | Out-String -Width 200 | Write-Sum

$teamsScope = if ($isAdmin) { 'all users' } else { 'current user only - not admin' }
Write-Sum "Teams / Teams Rooms app ($teamsScope):"
$teams = foreach ($n in 'MSTeams', 'Microsoft.SkypeRoomSystem') {
    if ($isAdmin) { Get-AppxPackage -AllUsers -Name $n -ErrorAction SilentlyContinue }
    else          { Get-AppxPackage -Name $n -ErrorAction SilentlyContinue }
}
if ($teams) { $teams | ForEach-Object { Write-Sum ("   {0} {1}" -f $_.Name, $_.Version) } }
else { Write-Sum '   Neither new Teams nor the Teams Rooms app was found.' }

Write-Sum 'Camera / capture drivers installed (pnputil):'
$drv = pnputil /enum-drivers 2>$null
if ($drv) {
    (($drv -join "`n") -split "`n\s*`n") | Where-Object { $_ -match '\bAVer\b|Magewell|Lightware|usbvideo|Camera|Image' } |
        ForEach-Object { Write-Sum ($_ -replace "`n", ' | ') }
} else { Write-Sum '   pnputil returned nothing.' }

# ---------------------------------------------------------------- ZIP
Write-Head 'DONE'
$zip = "$out.zip"
Write-Sum "Output: $zip"
Save-Summary

# Zips the working folder, then removes it so only the zip is left. Returns $true when the zip was written.
function New-DiagZip {
    try {
        Compress-Archive -Path (Join-Path ([WildcardPattern]::Escape($out)) '*') -DestinationPath $zip -Force -ErrorAction Stop
        Remove-Item -LiteralPath $out -Recurse -Force -ErrorAction SilentlyContinue
        Write-Host "Saved: $zip" -ForegroundColor Green
        $true
    } catch {
        Write-Host "Zip failed - results left in folder: $out" -ForegroundColor Yellow
        Write-Host $_.Exception.Message -ForegroundColor Yellow
        $false
    }
}
if (-not $Monitor) {
    if (New-DiagZip) { exit 0 } else { exit 4 }
}

# ---------------------------------------------------------------- MONITOR (optional)
$monCsv = Join-Path $out 'monitor_log.csv'
function Write-Mon {
    param([string]$What, $Dev, [string]$Detail = '')
    [pscustomobject]@{
        Time       = Get-Date -Format 'dd-MM-yyyy HH:mm:ss'
        Event      = $What
        Name       = $Dev.FriendlyName
        Class      = $Dev.Class
        Status     = $Dev.Status
        Detail     = $Detail
        InstanceId = $Dev.InstanceId
    } | Export-Csv -LiteralPath $monCsv -NoTypeInformation -Encoding UTF8 -Append
}
function Get-WatchSet {
    Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object {
        $_.Class -in 'Camera', 'Image' -or $_.FriendlyName -match $avDevicePattern -or $_.InstanceId -like 'USB\*'
    } | Select-Object InstanceId, FriendlyName, Class, Status
}
$prev = @{}; Get-WatchSet | ForEach-Object { $prev[$_.InstanceId] = $_ }
$end  = if ($MonitorMinutes -gt 0) { (Get-Date).AddMinutes($MonitorMinutes) } else { [datetime]::MaxValue }
$nextBeat = (Get-Date).AddHours(1)

Write-Host ''
Write-Host "MONITORING $($prev.Count) USB/camera devices every $IntervalSec s - Ctrl+C to stop" -ForegroundColor Cyan
Write-Host "Logging to $monCsv" -ForegroundColor Cyan
$prev.Values | Where-Object { $_.Class -in 'Camera', 'Image' } | ForEach-Object { Write-Host "  watching camera: $($_.FriendlyName)" -ForegroundColor Gray }
Write-Mon 'START' $null "watching $($prev.Count) devices every $IntervalSec s"

$zipOk = $false
try {
    while ((Get-Date) -lt $end -and -not ($StopFile -and (Test-Path -LiteralPath $StopFile))) {
        Start-Sleep -Seconds $IntervalSec
        $now = @{}; Get-WatchSet | ForEach-Object { $now[$_.InstanceId] = $_ }
        $t = Get-Date -Format 'dd-MM-yyyy HH:mm:ss'
        foreach ($k in $prev.Keys) {
            if (-not $now.ContainsKey($k)) {
                $d = $prev[$k]
                Write-Host "$t  DROPPED    [$($d.Class)] $($d.FriendlyName)" -ForegroundColor Red
                Write-Mon 'DROPPED' $d
            } elseif ($now[$k].Status -ne $prev[$k].Status) {
                $d = $now[$k]
                Write-Host "$t  STATUS     [$($d.Class)] $($d.FriendlyName): $($prev[$k].Status) -> $($d.Status)" -ForegroundColor Yellow
                Write-Mon 'STATUS' $d "$($prev[$k].Status) -> $($d.Status)"
            }
        }
        foreach ($k in $now.Keys) {
            if (-not $prev.ContainsKey($k)) {
                $d = $now[$k]
                Write-Host "$t  CONNECTED  [$($d.Class)] $($d.FriendlyName)" -ForegroundColor Green
                Write-Mon 'CONNECTED' $d
            }
        }
        if ((Get-Date) -ge $nextBeat) {
            Write-Mon 'HEARTBEAT' $null "$($now.Count) devices present"
            $nextBeat = (Get-Date).AddHours(1)
        }
        $prev = $now
    }
} finally {
    Write-Mon 'STOP' $null
    Write-Host 'Monitor stopped. Zipping results...' -ForegroundColor Cyan
    $zipOk = New-DiagZip
}
if ($zipOk) { exit 0 } else { exit 4 }
