<#
    qsys-core.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): everything about a Q-SYS Core.

      Get-QsysLive            asks the Core for its firmware (web API, signed in), running design
                              and status (control port 1710, no sign-in)
      Get-QsysVersionWanted   the Q-SYS version to open Designer for: the Core itself, then the
                              design file name in the site's repo, the register, SiteInfo.txt
      Get-QsysDesigner        the installed Q-SYS Designer that fits that version

    It uses these from the main script: Get-DeviceCredential, $DefaultDeviceUsername,
    $DefaultDevicePassword, $DefaultQsysVersion, $QsysRoot and $GitRoot.
#>

$QsysModuleVersion = '2026.11.12-003'
# One HTTPS request to a Q-SYS Core. Cores use a self-signed certificate, so the certificate is
# not checked - for this request only, nothing else in the process is affected.
Add-Type -TypeDefinition @"
using System; using System.IO; using System.Net; using System.Text;
public static class QsysCoreApi {
    public static string Request(string url, string method, string body, string bearer, int timeoutMs) {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;   // Windows PowerShell 5.1 does not offer TLS 1.2 by default
        var req = (HttpWebRequest)WebRequest.Create(url);
        req.Method = method; req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs; req.Proxy = null;
        req.ServerCertificateValidationCallback = delegate { return true; };
        if (!String.IsNullOrEmpty(bearer)) req.Headers["Authorization"] = "Bearer " + bearer;
        if (!String.IsNullOrEmpty(body)) {   // PowerShell hands a null string over as ""
            var bytes = Encoding.UTF8.GetBytes(body);
            req.ContentType = "application/json"; req.ContentLength = bytes.Length;
            using (var s = req.GetRequestStream()) s.Write(bytes, 0, bytes.Length);
        }
        using (var resp = (HttpWebResponse)req.GetResponse())
        using (var reader = new StreamReader(resp.GetResponseStream())) return reader.ReadToEnd();
    }
}
"@

# Asks a Q-SYS Core about itself. Design and Status come from its control port (1710, no sign-in);
# Firmware from its web API, signed in with the register's details and then the defaults.
# The same sign-in also gives its Hostname, Model, Serial, and from its network settings the MAC
# address and the switch port it is plugged into (the interface holding this address).
# Each value is $null when it could not be read.
function Get-QsysLive {
    param($Device)
    $live = [pscustomobject]@{ Firmware = $null; Design = $null; Status = $null; Hostname = $null; Model = $null; Serial = $null; Mac = $null; SwitchPort = $null; Interfaces = @() }
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $client.BeginConnect($Device.IP, 1710, $null, $null)
        if ($wait.AsyncWaitHandle.WaitOne(1500) -and $client.Connected) {
            $stream = $client.GetStream(); $stream.ReadTimeout = 2500
            $bytes = [System.Text.Encoding]::ASCII.GetBytes('{"jsonrpc":"2.0","method":"StatusGet","id":1,"params":0}' + [char]0)
            $stream.Write($bytes, 0, $bytes.Length)
            $text = ''; $buffer = New-Object byte[] 4096
            while ($text -notmatch '"id"\s*:\s*1') { $n = $stream.Read($buffer, 0, $buffer.Length); if ($n -le 0) { break }; $text += [System.Text.Encoding]::ASCII.GetString($buffer, 0, $n) }
            if ($text -match '"DesignName"\s*:\s*"([^"]*)"') { $live.Design = $Matches[1] }
            if ($text -match '"String"\s*:\s*"([^"]*)"') { $live.Status = $Matches[1] }
        }
    } catch { } finally { $client.Close() }

    $cred = Get-DeviceCredential -Device $Device
    $user = if ($cred -and $cred.Username) { $cred.Username } else { $DefaultDeviceUsername }
    $bearer = ''      # a Core without access control answers with no sign-in
    foreach ($password in @(@($(if ($cred) { $cred.Password }), $DefaultDevicePassword) | Where-Object { $_ } | Select-Object -Unique) + @($null)) {
        try {
            if ($null -ne $password) {
                $logon = [QsysCoreApi]::Request("https://$($Device.IP)/api/v0/logon", 'POST', (@{ username = $user; password = $password } | ConvertTo-Json -Compress), $null, 4000)
                $bearer = ($logon | ConvertFrom-Json).token
            }
            $self = [QsysCoreApi]::Request("https://$($Device.IP)/api/v0/cores/self", 'GET', $null, $bearer, 4000) | ConvertFrom-Json
            if ($self.firmware.name) {
                $live.Firmware = $self.firmware.name
                $live.Hostname = $self.hostname
                $live.Model    = $self.modelName
                $live.Serial   = $self.serialNo
                try {
                    $network = [QsysCoreApi]::Request("https://$($Device.IP)/api/v0/cores/self/config/network", 'GET', $null, $bearer, 4000) | ConvertFrom-Json
                    $lan = @($network.interfaces | Where-Object { $_.ipAddress -eq $Device.IP }) + @($network.interfaces) | Select-Object -First 1
                    if ($lan) { $live.Mac = "$($lan.macAddress)".ToUpper(); $live.SwitchPort = $lan.port }
                    # Every network port the Core has (LAN A, LAN B, ...), in its own order.
                    $live.Interfaces = @($network.interfaces | ForEach-Object { [pscustomobject]@{ Name = $_.name; Address = $_.ipAddress; Mac = "$($_.macAddress)".ToUpper(); SwitchPort = $_.port; HasLink = [bool]$_.hasLink } })
                } catch { }
                break
            }
        } catch { }
    }
    $live
}

# The Q-SYS version to open Designer for, from the first source that has one: the firmware the
# Core itself reports, then the version in
# the name of the newest .qsys design file in the site's repo, then the register's Firmware
# column, then "Q-SYS Version:" in the repo's SiteInfo.txt. Returns Version + Source, or $null.
function Get-QsysVersionWanted {
    param($Device)
    if ($Device.QsysLive -and "$($Device.QsysLive.Firmware)" -match '(\d+\.\d+(\.\d+)*)') { return [pscustomobject]@{ Version = $Matches[1]; Source = 'device' } }
    $repo = if ($Device.Repo) { Join-Path $GitRoot $Device.Repo }
    if ($repo -and (Test-Path -LiteralPath $repo)) {
        $design = Get-ChildItem -LiteralPath $repo -Recurse -Filter *.qsys -ErrorAction SilentlyContinue |
            Where-Object { $_.FullName -notmatch '\\_?Archive\\' -and $_.BaseName -match '(\d+\.\d+(\.\d+)*)$' } |
            Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($design -and $design.BaseName -match '(\d+\.\d+(\.\d+)*)$') { return [pscustomobject]@{ Version = $Matches[1]; Source = "the design file $($design.Name)" } }
    }
    if ("$($Device.Firmware)" -match '(\d+\.\d+(\.\d+)*)') { return [pscustomobject]@{ Version = $Matches[1]; Source = 'the register' } }
    if ($repo -and (Test-Path -LiteralPath $repo)) {
        $siteInfo = Join-Path $repo 'SiteInfo.txt'
        if ((Test-Path -LiteralPath $siteInfo) -and ((Get-Content -LiteralPath $siteInfo -Raw) -match '(?im)Q-?SYS[^\r\n:]*Version\s*:\s*(\d+\.\d+(\.\d+)*)')) {
            return [pscustomobject]@{ Version = $Matches[1]; Source = 'SiteInfo.txt' }
        }
    }
    $null
}

# The installed Q-SYS Designer to open for a version: the same version, else the same
# major.minor (a 9.13.2 Designer for a 9.13.1 Core), else the default version
# ($DefaultQsysVersion), else the newest installed.
# Returns Path, Version and Note (how it was chosen), or $null when none is installed.
function Get-QsysDesigner {
    param([string]$Wanted)
    $installed = @(Get-ChildItem -LiteralPath $QsysRoot -Directory -Filter 'Q-SYS Designer*' -ErrorAction SilentlyContinue | ForEach-Object {
        $exe = Join-Path $_.FullName 'Q-Sys Designer.exe'
        if ((Test-Path -LiteralPath $exe) -and ((Get-Item -LiteralPath $exe).VersionInfo.FileVersion -match '^(\d+)\.(\d+)(?:\.(\d+))?')) {
            [pscustomobject]@{ Path = $exe; Version = ('{0}.{1}.{2}' -f $Matches[1], $Matches[2], [int]$Matches[3]); Sort = [version]('{0}.{1}.{2}' -f $Matches[1], $Matches[2], [int]$Matches[3]) }
        }
    } | Sort-Object Sort -Descending)
    if (-not $installed.Count) { return $null }
    $pick = $null; $note = ''
    if ($Wanted -match '^(\d+)\.(\d+)(?:\.(\d+))?') {
        $exact = '{0}.{1}.{2}' -f $Matches[1], $Matches[2], [int]$Matches[3]
        $minor = '{0}.{1}.' -f $Matches[1], $Matches[2]
        $pick = $installed | Where-Object { $_.Version -eq $exact } | Select-Object -First 1
        if ($pick) { $note = 'same version' }
        else {
            $pick = $installed | Where-Object { $_.Version.StartsWith($minor) } | Select-Object -First 1
            if ($pick) { $note = "closest installed to $Wanted" }
        }
        if (-not $pick) { $note = "no $($Matches[1]).$($Matches[2]) Designer installed" }
    }
    else { $note = 'no version documented' }
    if (-not $pick) {
        $pick = $installed | Where-Object { $_.Version -eq $DefaultQsysVersion } | Select-Object -First 1
        if ($pick) { $note += ', default version' } else { $pick = $installed[0]; $note += ', newest installed' }
    }
    [pscustomobject]@{ Path = $pick.Path; Version = $pick.Version; Note = $note }
}
