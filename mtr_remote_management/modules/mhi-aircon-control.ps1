<#
    mhi-aircon-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): power, mode, set temperature, fan
    speed, up/down swing and status for a Mitsubishi Heavy Industries (MHI) air conditioner,
    locally through its WF-RAC Wi-Fi adapter (the Smart M-Air app's adapter), on HTTPS port 51443.
    No cloud account. The adapter's certificate is self-signed: it is accepted for these requests
    only (per request, not for the whole tool).

    Requests: HTTPS POST to https://<ip>:51443/beaver/command/<command> with JSON
    {apiVer, command, deviceId, operatorId, timestamp, contents}:
      getDeviceInfo      airconId (= the adapter's MAC)                  reads only
      getAirconStat      the state as a base64 frame, firmware, timezone  reads only
      setAirconStat      a new state frame                               CHANGES the aircon
      updateAccountInfo  registers this PC's operator id on the adapter  CHANGES the adapter
      deleteAccountInfo  removes it again                                CHANGES the adapter
    setAirconStat is refused (result 2) until the operator id is registered. The window then asks
    before it registers (one of the adapter's account slots, as a phone with the app takes one);
    the timezone sent is the one the adapter already has. A write gives this PC a 60 s write lock:
    the app's own changes are refused (result 1/11/12) until it ends, and so are ours after one of
    the app's.
    The operator id and device id are made from this PC's MachineGuid, so they stay the same
    between runs without a file.

    The state frame: a command block then a receive block, each 18 bytes + a segment list
    (count + 4-byte segments) + CRC16-CCITT (0x1021, init 0xFFFF, little-endian). The receive
    block carries the state; its segments carry the room and outdoor temperature as indexes
    into the thermistor tables below. Byte layout, masks and tables from the open-source pywfrac
    library (MIT, github.com/blues-sechseck/pywfrac, parser.py and utils.py), which was
    reverse-engineered from the Smart M-Air app.
    Newer adapter firmware (MCU 140-199 or 220-299, or a ZT unit with wireless 40+) uses account
    format V2 (apiVer 2.0, the adapter's MAC as the account); that path is from pywfrac and has not
    been tried on such a unit.
#>

$MhiAirconModuleVersion = '2026.12.10-016'
$MhiAirconPort          = 51443
# Set temperature range in the window: 8-32 C, the list and the modes without a limit of their own. Doubles:
# [math]::Min with whole numbers rounds a half degree away.
$MhiTempMin = 8.0
$MhiTempMax = 32.0
# Own range per mode: Auto 10-32, Cool 10-28, Heat 12-32, Dry fixed at 23 C (low
# = high: - / + and the list are greyed out). Cool 10 and Heat 12 are the lowest set points the unit
# really regulates on (internal set point, read live). A mode not listed: $MhiTempMin-$MhiTempMax.
$MhiTempRange = @{ 0 = @(10.0, 32.0); 1 = @(10.0, 28.0); 2 = @(12.0, 32.0); 4 = @(23.0, 23.0) }
function Get-MhiTempMin {
    param([int]$Mode)
    if ($MhiTempRange.ContainsKey($Mode)) { [double]$MhiTempRange[$Mode][0] } else { [double]$MhiTempMin }
}
function Get-MhiTempMax {
    param([int]$Mode)
    if ($MhiTempRange.ContainsKey($Mode)) { [double]$MhiTempRange[$Mode][1] } else { [double]$MhiTempMax }
}
# The last set temperature of each mode, per aircon, so a mode change brings back that mode's own
# set point. One line per aircon: "<airconId> <mode>=<temp> ...". Git-ignored:
# local UI state.
$MhiTempsFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\mhi-aircon-temps.txt'

# Mode and fan numbers as the frame uses them.
$MhiModeNames = @('Auto', 'Cool', 'Heat', 'Fan', 'Dry')
$MhiFanNames  = @('Auto', '1', '2', '3', '4')
# Raw model number (receive byte 0) -> model line, from the app's capability tables.
$MhiModelLines = @{ 0 = 'Separate 2021'; 1 = 'Global 2022'; 2 = 'High-end 2023 (JP)'; 3 = 'ZT 2025'; 4 = 'Global 2026'; 5 = 'Separate 2026'; 6 = 'High-end 2026 (JP)' }

# Thermistor tables: a segment's index byte -> degrees C (pywfrac utils.py).
$MhiOutdoorTemps = [double[]]@(
    -50, -50, -50, -50, -50, -48.9, -46, -44, -42, -41, -39, -38, -37, -36, -35, -34,
    -33, -32, -31, -30, -29, -28.5, -28, -27, -26, -25.5, -25, -24, -23.5, -23, -22.5, -22,
    -21.5, -21, -20.5, -20, -19.5, -19, -18.5, -18, -17.5, -17, -16.5, -16, -15.5, -15, -14.6, -14.3,
    -14, -13.5, -13, -12.6, -12.3, -12, -11.5, -11, -10.6, -10.3, -10, -9.6, -9.3, -9, -8.6, -8.3,
    -8, -7.6, -7.3, -7, -6.6, -6.3, -6, -5.6, -5.3, -5, -4.6, -4.3, -4, -3.7, -3.5, -3.2,
    -3, -2.6, -2.3, -2, -1.7, -1.5, -1.2, -1, -0.6, -0.3, 0, 0.2, 0.5, 0.7, 1, 1.3,
    1.6, 2, 2.2, 2.5, 2.7, 3, 3.2, 3.5, 3.7, 4, 4.2, 4.5, 4.7, 5, 5.2, 5.5,
    5.7, 6, 6.2, 6.5, 6.7, 7, 7.2, 7.5, 7.7, 8, 8.2, 8.5, 8.7, 9, 9.2, 9.5,
    9.7, 10, 10.2, 10.5, 10.7, 11, 11.2, 11.5, 11.7, 12, 12.2, 12.5, 12.7, 13, 13.2, 13.5,
    13.7, 14, 14.2, 14.4, 14.6, 14.8, 15, 15.2, 15.5, 15.7, 16, 16.2, 16.5, 16.7, 17, 17.2,
    17.5, 17.7, 18, 18.2, 18.5, 18.7, 19, 19.2, 19.4, 19.6, 19.8, 20, 20.2, 20.5, 20.7, 21,
    21.2, 21.5, 21.7, 22, 22.2, 22.5, 22.7, 23, 23.2, 23.5, 23.7, 24, 24.2, 24.5, 24.7, 25,
    25.2, 25.5, 25.7, 26, 26.2, 26.5, 26.7, 27, 27.2, 27.5, 27.7, 28, 28.2, 28.5, 28.7, 29,
    29.2, 29.5, 29.7, 30, 30.2, 30.5, 30.7, 31, 31.3, 31.6, 32, 32.2, 32.5, 32.7, 33, 33.2,
    33.5, 33.7, 34, 34.3, 34.6, 35, 35.2, 35.5, 35.7, 36, 36.3, 36.6, 37, 37.2, 37.5, 37.7,
    38, 38.3, 38.6, 39, 39.3, 39.6, 40, 40.3, 40.6, 41, 41.3, 41.6, 42, 42.3, 42.6, 43
)
$MhiIndoorTemps = [double[]]@(
    -30, -30, -30, -30, -30, -30, -30, -30, -30, -30, -30, -30, -30, -30, -30, -30,
    -29, -28, -27, -26, -25, -24, -23, -22.5, -22, -21, -20, -19.5, -19, -18, -17.5, -17,
    -16.5, -16, -15, -14.5, -14, -13.5, -13, -12.5, -12, -11.5, -11, -10.5, -10, -9.5, -9, -8.6,
    -8.3, -8, -7.5, -7, -6.5, -6, -5.6, -5.3, -5, -4.5, -4, -3.6, -3.3, -3, -2.6, -2.3,
    -2, -1.6, -1.3, -1, -0.5, 0, 0.3, 0.6, 1, 1.3, 1.6, 2, 2.3, 2.6, 3, 3.2,
    3.5, 3.7, 4, 4.3, 4.6, 5, 5.3, 5.6, 6, 6.3, 6.6, 7, 7.2, 7.5, 7.7, 8,
    8.3, 8.6, 9, 9.2, 9.5, 9.7, 10, 10.3, 10.6, 11, 11.2, 11.5, 11.7, 12, 12.3, 12.6,
    13, 13.2, 13.5, 13.7, 14, 14.2, 14.5, 14.7, 15, 15.3, 15.6, 16, 16.2, 16.5, 16.7, 17,
    17.2, 17.5, 17.7, 18, 18.2, 18.5, 18.7, 19, 19.2, 19.5, 19.7, 20, 20.2, 20.5, 20.7, 21,
    21.2, 21.5, 21.7, 22, 22.2, 22.5, 22.7, 23, 23.2, 23.5, 23.7, 24, 24.2, 24.5, 24.7, 25,
    25.2, 25.5, 25.7, 26, 26.2, 26.5, 26.7, 27, 27.2, 27.5, 27.7, 28, 28.2, 28.5, 28.7, 29,
    29.2, 29.5, 29.7, 30, 30.2, 30.5, 30.7, 31, 31.3, 31.6, 32, 32.2, 32.5, 32.7, 33, 33.2,
    33.5, 33.7, 34, 34.2, 34.5, 34.7, 35, 35.3, 35.6, 36, 36.2, 36.5, 36.7, 37, 37.2, 37.5,
    37.7, 38, 38.3, 38.6, 39, 39.2, 39.5, 39.7, 40, 40.3, 40.6, 41, 41.2, 41.5, 41.7, 42,
    42.3, 42.6, 43, 43.2, 43.5, 43.7, 44, 44.3, 44.6, 45, 45.3, 45.6, 46, 46.2, 46.5, 46.7,
    47, 47.3, 47.6, 48, 48.3, 48.6, 49, 49.3, 49.6, 50, 50.3, 50.6, 51, 51.3, 51.6, 52
)

# One HTTPS POST. The adapter's self-signed certificate is accepted for this request only
# (ServerCertificateValidationCallback on the request, not ServicePointManager's global one).
if (-not ('MhiAirconHttp' -as [type])) {
    Add-Type -TypeDefinition @"
using System; using System.IO; using System.Net; using System.Text;
public static class MhiAirconHttp {
    public static string Post(string url, string json, int timeoutMs) {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12 | SecurityProtocolType.Tls11 | SecurityProtocolType.Tls;
        HttpWebRequest req = (HttpWebRequest)WebRequest.Create(url);
        req.Method = "POST"; req.ContentType = "application/json";
        req.Timeout = timeoutMs; req.ReadWriteTimeout = timeoutMs; req.KeepAlive = false;
        req.ServerCertificateValidationCallback = delegate { return true; };
        byte[] body = Encoding.UTF8.GetBytes(json);
        req.ContentLength = body.Length;
        using (Stream s = req.GetRequestStream()) s.Write(body, 0, body.Length);
        try {
            using (WebResponse r = req.GetResponse()) using (StreamReader sr = new StreamReader(r.GetResponseStream())) return sr.ReadToEnd();
        } catch (WebException e) {
            if (e.Response == null) throw;
            using (StreamReader sr = new StreamReader(e.Response.GetResponseStream())) return sr.ReadToEnd();
        }
    }
}
"@
}

# This PC's ids for the adapter, the same every run: made from the MachineGuid.
function Get-MhiAirconClientId {
    $guid = try { (Get-ItemProperty -LiteralPath 'HKLM:\SOFTWARE\Microsoft\Cryptography' -Name MachineGuid -ErrorAction Stop).MachineGuid } catch { $env:COMPUTERNAME }
    $md5 = [System.Security.Cryptography.MD5]::Create()
    $op  = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("MGMT Tools WF-RAC operator|$guid"))
    $dev = $md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes("MGMT Tools WF-RAC device|$guid"))
    $md5.Dispose()
    [pscustomobject]@{
        OperatorId = ([guid]::new([byte[]]$op)).ToString()
        DeviceId   = (($dev[0..7] | ForEach-Object { $_.ToString('x2') }) -join '')
    }
}

# One command to the adapter. Returns the parsed answer (result 0 = done), or $null when the
# adapter did not answer. -V2 sends account format V2 (see the header) for the account and set
# commands; $Mac is the adapter's MAC (= airconId) for it.
function Invoke-MhiAirconRequest {
    param([string]$Address, [string]$Command, $Contents, [switch]$V2, [string]$Mac, [int]$TimeoutMs = 6000)
    $ids = Get-MhiAirconClientId
    $v2Now = $V2 -and $Mac -and $Command -in 'setAirconStat', 'updateAccountInfo', 'deleteAccountInfo'
    $body = [ordered]@{
        apiVer     = $(if ($v2Now) { '2.0' } else { '1.0' })
        command    = $Command
        deviceId   = $ids.DeviceId
        operatorId = $(if ($v2Now) { $Mac } else { $ids.OperatorId })
        timestamp  = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds()   # the adapter has no clock of its own: it reads it from here
    }
    if ($v2Now -and $Command -eq 'setAirconStat') { $body.opemode = 0 }
    if ($Contents) { $body.contents = $Contents }
    $json = $body | ConvertTo-Json -Compress -Depth 5
    $text = try { [MhiAirconHttp]::Post("https://${Address}:$MhiAirconPort/beaver/command/$Command", $json, $TimeoutMs) } catch { $null }
    if (-not $text) { return $null }
    try { $text | ConvertFrom-Json } catch { $null }
}

# What a result code means.
function Get-MhiAirconResultText {
    param([string]$Command, $Result)
    if ($null -eq $Result) { return 'no answer' }
    switch ([int]$Result) {
        0  { 'ok' }
        1  { if ($Command -eq 'getAirconStat') { 'no fresh data from the indoor unit' } else { 'refused: another client holds the 60 s write lock, or the indoor unit declined' } }
        2  { if ($Command -eq 'updateAccountInfo') { 'refused: the adapter account slots are full, or the request was rejected' } else { 'refused: this PC is not registered on the adapter' } }
        10 { 'internal error in the air conditioner' }
        11 { 'refused: another client holds the 60 s write lock, or the indoor unit declined' }
        12 { 'refused: another client holds the 60 s write lock, or the indoor unit declined' }
        20 { 'adapter firmware update required' }
        99 { 'the unit did not confirm the command in 30 s' }
        429 { 'too many requests' }
        default { "result $Result" }
    }
}

# CRC16-CCITT (polynomial 0x1021, start 0xFFFF), as the frame uses it.
function Get-MhiAirconCrc {
    param([int[]]$Bytes)
    $crc = 0xFFFF
    foreach ($b in $Bytes) {
        for ($bit = 7; $bit -ge 0; $bit--) {
            $xor = ((($b -shr $bit) -band 1) -eq 1) -xor ((($crc -shr 15) -band 1) -eq 1)
            $crc = ($crc -shl 1) -band 0xFFFF
            if ($xor) { $crc = $crc -bxor 0x1021 }
        }
    }
    $crc
}

# The state in a base64 frame from getAirconStat: Power, Mode (0 Auto, 1 Cool, 2 Heat, 3 Fan,
# 4 Dry), SetTemp, Fan (0 Auto, 1-4; -1 = not known), VaneUD (0 = swing, 1-4), VaneLR (0 = swing,
# 1-7), RoomTemp, OutdoorTemp, ErrorCode, and the fields a new frame must carry back. $null for a
# frame that cannot be read.
function ConvertFrom-MhiAirconStat {
    param([string]$Base64)
    $b = try { [int[]][Convert]::FromBase64String($Base64) } catch { $null }
    if (-not $b -or $b.Count -lt 21) { return $null }
    $start = $b[18] * 4 + 21
    if ($b.Count -lt $start + 19) { return $null }
    $c = $b[$start..($start + 17)]
    $modelRaw = $c[0] -band 127
    $modelNr  = if ($modelRaw -eq 5) { 0 } elseif ($modelRaw -in 3, 4, 6) { 2 } else { [array]::IndexOf([int[]](0, 1, 2), $modelRaw) }
    $code     = $c[6] -band 127
    $state = [pscustomobject]@{
        Power        = (($c[2] -band 3) -eq 1)
        Mode         = [array]::IndexOf([int[]](8, 16, 12, 4), ($c[2] -band 60)) + 1
        SetTemp      = $c[4] / 2
        Fan          = [array]::IndexOf([int[]](7, 0, 1, 2, 6), ($c[3] -band 15))
        VaneUD       = $(if (($c[2] -band 192) -eq 64) { 0 } else { [array]::IndexOf([int[]](0, 16, 32, 48), ($c[3] -band 240)) + 1 })
        VaneLR       = $(if (($c[12] -band 3) -eq 1) { 0 } else { [array]::IndexOf([int[]](0, 1, 2, 3, 4, 5, 6), ($c[11] -band 31)) + 1 })
        Entrust      = (($c[12] -band 12) -eq 4)
        CoolHotJudge = (($c[8] -band 8) -eq 0)
        ModelNrRaw   = $modelRaw
        ModelNr      = $modelNr
        Vacant       = (($c[10] -band 1) -ne 0)
        SelfClean    = ($modelNr -in 1, 2 -and ($c[15] -band 1) -ne 0)
        Compressor   = (($c[9] -band 2) -ne 0)
        ErrorCode    = $(if ($c[6] -ge 128) { 'M{0:00}' -f $code } elseif ($code -eq 0) { '00' } else { "E$code" })
        RoomTemp     = $null
        OutdoorTemp  = $null
    }
    for ($i = $start + 19; $i + 3 -le $b.Count - 2; $i += 4) {
        if ($b[$i] -eq 0x80 -and $b[$i + 1] -eq 0x10) { $state.OutdoorTemp = $MhiOutdoorTemps[$b[$i + 2]] }
        elseif ($b[$i] -eq 0x80 -and $b[$i + 1] -eq 0x20) { $state.RoomTemp = $MhiIndoorTemps[$b[$i + 2]] }
    }
    $state
}

# A frame for setAirconStat from a full state (as ConvertFrom-MhiAirconStat gives it). Every
# value is sent with its set-bit, so the state must be fresh: anything not in it is set back.
function ConvertTo-MhiAirconStat {
    param($State)
    if ($State.Mode -lt 0 -or $State.Mode -gt 4) { throw "no encoding for mode $($State.Mode)" }
    if ($State.Fan -lt 0 -or $State.Fan -gt 4) { throw "no encoding for fan $($State.Fan)" }
    $ud  = [math]::Max(0, [math]::Min(4, [int]$State.VaneUD))
    $lr  = [math]::Max(0, [math]::Min(7, [int]$State.VaneLR))
    $cmd = [int[]](0, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    $rcv = [int[]](0, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)

    # Command block: each value with its set-bit.
    $cmd[2]  = $cmd[2] -bor $(if ($State.Power) { 3 } else { 2 })
    $cmd[2]  = $cmd[2] -bor @(32, 40, 48, 44, 36)[$State.Mode]
    $cmd[3]  = $cmd[3] -bor @(15, 8, 9, 10, 14)[$State.Fan]
    $cmd[2]  = $cmd[2] -bor @(192, 128, 128, 128, 128)[$ud]
    $cmd[3]  = $cmd[3] -bor @(128, 128, 144, 160, 176)[$ud]
    $cmd[12] = $cmd[12] -bor @(3, 2, 2, 2, 2, 2, 2, 2)[$lr]
    $cmd[11] = $cmd[11] -bor @(16, 16, 17, 18, 19, 20, 21, 22)[$lr]
    $cmd[4]  = $cmd[4] -bor ([int][math]::Floor($State.SetTemp / 0.5) + 128)
    $cmd[12] = $cmd[12] -bor $(if ($State.Entrust) { 12 } else { 8 })
    if (-not $State.CoolHotJudge) { $cmd[8] = $cmd[8] -bor 8 }
    if ($State.ModelNr -eq 1 -and $State.Vacant) { $cmd[10] = $cmd[10] -bor 1 }
    if ($State.ModelNr -in 1, 2) { $cmd[12] = $cmd[12] -bor $(if ($State.SelfClean) { 144 } else { 128 }) }

    # Receive block: the same state as the unit reports it.
    if ($State.Power) { $rcv[2] = $rcv[2] -bor 1 }
    $rcv[2] = $rcv[2] -bor @(0, 8, 16, 12, 4)[$State.Mode]
    $rcv[3] = $rcv[3] -bor @(7, 0, 1, 2, 6)[$State.Fan]
    if ($ud -eq 0) { $rcv[2] = $rcv[2] -bor 64 } elseif ($ud -ge 2) { $rcv[3] = $rcv[3] -bor (($ud - 1) * 16) }
    if ($lr -eq 0) { $rcv[12] = $rcv[12] -bor 1 } else { $rcv[11] = $rcv[11] -bor ($lr - 1) }
    $rcv[4] = $rcv[4] -bor [int][math]::Floor($State.SetTemp / 0.5)
    if ($State.Entrust) { $rcv[12] = $rcv[12] -bor 4 }
    if (-not $State.CoolHotJudge) { $rcv[8] = $rcv[8] -bor 8 }
    $rcv[0] = $rcv[0] -bor ([int]$State.ModelNrRaw -band 127)
    if ($State.ModelNr -eq 1 -and $State.Vacant) { $rcv[10] = $rcv[10] -bor 1 }
    if ($State.ModelNr -in 1, 2) { $rcv[12] = $rcv[12] -bor $(if ($State.SelfClean) { 144 } else { 128 }) }

    $frame = New-Object System.Collections.Generic.List[int]
    foreach ($block in @(, $cmd) + @(, $rcv)) {
        $part = [int[]]($block + @(1, 255, 255, 255, 255))      # no segments: count 1 + the FF FF FF FF filler
        $crc  = Get-MhiAirconCrc -Bytes $part
        $frame.AddRange($part); $frame.Add($crc -band 0xFF); $frame.Add(($crc -shr 8) -band 0xFF)
    }
    [Convert]::ToBase64String([byte[]]$frame.ToArray())
}

# The saved set temperature per mode for one aircon, as a hashtable mode -> degrees C (empty
# when there is none or the file cannot be read).
function Get-MhiAirconModeTemps {
    param([string]$AirconId)
    $map = @{}
    try {
        if (-not $AirconId -or -not (Test-Path -LiteralPath $MhiTempsFile)) { return $map }
        foreach ($line in [System.IO.File]::ReadAllLines($MhiTempsFile)) {
            $parts = @($line.Trim() -split '\s+')
            if ($parts.Count -lt 2 -or $parts[0] -ne $AirconId) { continue }
            foreach ($pair in $parts[1..($parts.Count - 1)]) {
                $k, $v = $pair -split '=', 2
                $mode = 0; $temp = 0.0
                if ([int]::TryParse($k, [ref]$mode) -and [double]::TryParse("$v", [System.Globalization.NumberStyles]::Float, [System.Globalization.CultureInfo]::InvariantCulture, [ref]$temp)) { $map[$mode] = $temp }
            }
        }
    } catch { }
    $map
}

function Save-MhiAirconModeTemps {
    param([string]$AirconId, [hashtable]$Temps)
    try {
        if (-not $AirconId -or -not $Temps.Count) { return }
        $lines = @()
        if (Test-Path -LiteralPath $MhiTempsFile) { $lines = @([System.IO.File]::ReadAllLines($MhiTempsFile) | Where-Object { $_.Trim() -and ($_.Trim() -split '\s+')[0] -ne $AirconId }) }
        $lines += "$AirconId " + (($Temps.Keys | Sort-Object | ForEach-Object { '{0}={1}' -f $_, ([double]$Temps[$_]).ToString([System.Globalization.CultureInfo]::InvariantCulture) }) -join ' ')
        [System.IO.File]::WriteAllLines($MhiTempsFile, [string[]]$lines, [System.Text.Encoding]::ASCII)
    } catch { }
}

# Account format V2 or V1 for this adapter (see the header).
function Test-MhiAirconV2 {
    param($Status)
    $num = { param($v) $n = 0; if ([int]::TryParse("$v".Trim(), [ref]$n)) { $n } else { $null } }
    if ($Status.State -and $Status.State.ModelNrRaw -eq 3) { $w = & $num $Status.Wireless; return ($null -ne $w -and $w -ge 40) }
    $m = & $num $Status.Mcu
    $null -ne $m -and (($m -ge 140 -and $m -le 199) -or ($m -ge 220 -and $m -le 299))
}

# The adapter and the aircon now: AirconId (the MAC), FirmType, Wireless and Mcu firmware,
# TimeZone, Accounts, V2, State (ConvertFrom-MhiAirconStat), Result. $null when there is no
# answer; Result not 0 when the adapter answered without a state.
function Get-MhiAirconStatus {
    param([string]$Address, [string]$AirconId, [int]$TimeoutMs = 6000)
    if (-not $AirconId) {
        $info = Invoke-MhiAirconRequest -Address $Address -Command 'getDeviceInfo' -TimeoutMs $TimeoutMs
        if (-not $info -or $info.result -ne 0 -or -not $info.contents.airconId) { return $null }
        $AirconId = $info.contents.airconId
    }
    $r = Invoke-MhiAirconRequest -Address $Address -Command 'getAirconStat' -Contents @{ airconId = $AirconId } -TimeoutMs $TimeoutMs
    if (-not $r) { return $null }
    $status = [pscustomobject]@{
        AirconId = $AirconId
        FirmType = "$($r.contents.firmType)"
        Wireless = "$($r.contents.wireless.firmVer)"
        Mcu      = "$($r.contents.mcu.firmVer)"
        TimeZone = "$($r.contents.timezone)"
        Accounts = $r.contents.numOfAccount
        V2       = $false
        State    = $(if ($r.result -eq 0 -and $r.contents.airconStat) { ConvertFrom-MhiAirconStat -Base64 $r.contents.airconStat })
        Result   = $r.result
    }
    $status.V2 = Test-MhiAirconV2 -Status $status
    $status
}

# For the main tool's scan and for this window: Model (model line, e.g. 'Global 2022 (WF-RAC)'),
# Firmware, Mac, Status.
# $null when the address does not answer as a WF-RAC adapter.
function Get-MhiAirconInfo {
    param([string]$Address, [int]$TimeoutMs = 4000)
    # The adapter serves one connection at a time: a caller must close its own open socket to 51443
    # first (the tool's port check), or this gets no answer.
    $s = Get-MhiAirconStatus -Address $Address -TimeoutMs $TimeoutMs
    if (-not $s) { return $null }
    $line = if ($s.State -and $MhiModelLines.ContainsKey($s.State.ModelNrRaw)) { $MhiModelLines[$s.State.ModelNrRaw] } elseif ($s.State -and ($s.State.ModelNrRaw -band 0x40)) { 'PAC' } else { $null }
    [pscustomobject]@{
        Model    = $(if ($line) { "$line (WF-RAC)" } else { 'WF-RAC' })    # the list shows it after the type 'MHI air conditioner'
        Firmware = $(if ($s.Wireless -or $s.Mcu) { "Wi-Fi $($s.Wireless) / MCU $($s.Mcu)" })
        Mac      = $(if ($s.AirconId -match '^[0-9a-fA-F]{12}$') { ($s.AirconId.ToUpper() -split '(..)' | Where-Object { $_ }) -join ':' })
        FirmType = $s.FirmType
        Status   = $s
    }
}

# The state as one line, for example "On, Cool, 20 C, fan 4 - room 23.2 C, outside 30 C".
function Get-MhiAirconStateText {
    param($State, [switch]$NoTemps)
    if (-not $State) { return 'no answer from the aircon' }
    $fan  = if ($State.Fan -ge 0) { "fan $($MhiFanNames[$State.Fan])".Replace('fan Auto', 'fan auto') } else { 'fan ?' }
    $mode = if ($State.Mode -ge 0) { $MhiModeNames[$State.Mode] } else { 'mode ?' }
    $text = '{0}, {1}, {2}{3}{4}' -f $(if ($State.Power) { 'On' } else { 'Off' }), $mode, $(if ($State.Mode -eq 3) { '' } else { "$($State.SetTemp) C, " }), $fan, $(if ($State.VaneUD -eq 0) { ', swing' } else { '' })
    $temps = @($(if ($null -ne $State.RoomTemp) { "room $($State.RoomTemp) C" }), $(if ($null -ne $State.OutdoorTemp) { "outside $($State.OutdoorTemp) C" })) | Where-Object { $_ }
    if ($temps -and -not $NoTemps) { $text += ' - ' + ($temps -join ', ') }
    if ($State.ErrorCode -ne '00') { $text += "  ERROR $($State.ErrorCode)" }
    $text
}

# Sends a new state. Returns Result (0 = done) and State (what the adapter answered with, when it
# sent one).
function Set-MhiAirconState {
    param([string]$Address, [string]$AirconId, $State, [switch]$V2)
    $frame = ConvertTo-MhiAirconStat -State $State
    $r = Invoke-MhiAirconRequest -Address $Address -Command 'setAirconStat' -Contents ([ordered]@{ airconId = $AirconId; airconStat = $frame }) -V2:$V2 -Mac $AirconId
    [pscustomobject]@{
        Result = $(if ($r) { $r.result } else { $null })
        State  = $(if ($r -and $r.result -eq 0 -and $r.contents.airconStat) { ConvertFrom-MhiAirconStat -Base64 $r.contents.airconStat })
    }
}

# The indoor unit's operation data: current draw,
# compressor speed, humidity, internal set point. Asked as pywfrac does: a setAirconStat whose
# command block has no set-bits (so the unit applies nothing) and a trailer of (code, FF, FF, FF)
# requests; the answer's receive block holds one segment per code. Live 10-12-2026 on the Global
# 2022: result 0, state unchanged. $State is the current state (for the receive block and the
# cool/heat judge bit). Returns Result, CurrentA, CompressorHz, Humidity ($null = no sensor),
# InternalSetTemp; the values are $null when the unit does not answer them.
$MhiOpCodes = @(0x90, 0x11, 0xAD, 0x05)   # current, compressor, humidity, internal set point
function Get-MhiAirconOperationData {
    param([string]$Address, [string]$AirconId, $State, [switch]$V2)
    $full = [Convert]::FromBase64String((ConvertTo-MhiAirconStat -State $State))
    $cmd  = [int[]](0, 0, 0, 0, 0, 255, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0)
    if (-not $State.CoolHotJudge) { $cmd[8] = $cmd[8] -bor 8 }      # no set-bit of its own; carried as usual
    $part = [int[]]($cmd + @($MhiOpCodes.Count) + @($MhiOpCodes | ForEach-Object { $_, 255, 255, 255 }))
    $crc  = Get-MhiAirconCrc -Bytes $part
    $frame = [byte[]]($part + @(($crc -band 0xFF), (($crc -shr 8) -band 0xFF)) + [int[]]$full[25..($full.Count - 1)])
    $r = Invoke-MhiAirconRequest -Address $Address -Command 'setAirconStat' -Contents ([ordered]@{ airconId = $AirconId; airconStat = [Convert]::ToBase64String($frame) }) -V2:$V2 -Mac $AirconId
    $out = [pscustomobject]@{ Result = $(if ($r) { $r.result } else { $null }); CurrentA = $null; CompressorHz = $null; Humidity = $null; InternalSetTemp = $null }
    if (-not $r -or $r.result -ne 0 -or -not $r.contents.airconStat) { return $out }
    $b = [int[]][Convert]::FromBase64String($r.contents.airconStat)
    $start = $b[18] * 4 + 21
    for ($i = $start + 19; $i + 3 -le $b.Count - 2; $i += 4) {
        $op1 = $b[$i + 1]; $op2 = $b[$i + 2]
        switch ($b[$i]) {
            0x90 { $out.CurrentA = [math]::Round($op2 * 14 / 51, 1) }
            0x11 { $out.CompressorHz = [math]::Round(($op1 - 0x10) * 25.6 + 0.1 * $op2, 1) }
            0xAD { if ($op2 -notin 0, 30, 255) { $out.Humidity = $op2 } }       # 30 = no sensor (pywfrac)
            0x05 { if ($op1 -eq 0x13 -and $op2 -ne 255) { $out.InternalSetTemp = $op2 / 2 } }
        }
    }
    $out
}

# The operation data as one line, for example "4.4 A (~1.06 kW) - compressor 74 Hz - humidity 72 %".
# kW = amps x 240 V: an estimate, the unit gives no power factor.
function Get-MhiAirconOperationText {
    param($Data)
    if (-not $Data) { return 'Power: no answer' }
    if ($Data.Result -ne 0) { return "Power: $(Get-MhiAirconResultText -Command 'setAirconStat' -Result $Data.Result)" }
    $parts = @()
    # Compressor at 0 Hz: "Compressor stopped" in place of 0 Hz; the current only
    # when there is some (the fan alone).
    $stopped = ($null -ne $Data.CompressorHz -and $Data.CompressorHz -le 0)
    if ($stopped) { $parts += 'Compressor stopped' }
    if ($null -ne $Data.CurrentA -and -not ($stopped -and $Data.CurrentA -le 0)) { $parts += '{0:0.0} A (~{1:0.00} kW)' -f $Data.CurrentA, ($Data.CurrentA * 240 / 1000) }
    if ($null -ne $Data.CompressorHz -and -not $stopped) { $parts += 'compressor {0:0} Hz' -f $Data.CompressorHz }
    if ($null -ne $Data.Humidity)     { $parts += "humidity $($Data.Humidity) %" }
    if (-not $parts.Count) { return 'Power: the aircon gives no operation data' }
    $parts -join ' - '
}

# Registers this PC on the adapter (one account slot). $TimeZone: the adapter's own, so it is not
# changed. Returns the result code (0 = done) or $null.
function Register-MhiAirconAccount {
    param([string]$Address, [string]$AirconId, [string]$TimeZone, [switch]$V2)
    $account = if ($V2) { $AirconId } else { (Get-MhiAirconClientId).OperatorId }
    $r = Invoke-MhiAirconRequest -Address $Address -Command 'updateAccountInfo' -Contents ([ordered]@{ accountId = $account; airconId = $AirconId; remote = 0; timezone = $TimeZone }) -V2:$V2 -Mac $AirconId
    if ($r) { $r.result } else { $null }
}

# Removes this PC's account from the adapter again. Returns the result code (0 = done) or $null.
function Remove-MhiAirconAccount {
    param([string]$Address, [string]$AirconId, [switch]$V2)
    $account = if ($V2) { $AirconId } else { (Get-MhiAirconClientId).OperatorId }
    $r = Invoke-MhiAirconRequest -Address $Address -Command 'deleteAccountInfo' -Contents ([ordered]@{ accountId = $account; airconId = $AirconId }) -V2:$V2 -Mac $AirconId
    if ($r) { $r.result } else { $null }
}

function Show-MhiAirconControl {
    param([string]$Address, [string]$Name, $Owner)

    $writeLog = { param($Text) try { [MtrToolWindows]::Log("[mhi] $Address $Text") } catch { } }

    $info = Get-MhiAirconInfo -Address $Address -TimeoutMs 6000
    $ctx  = @{ AirconId = $(if ($info) { $info.Status.AirconId }); V2 = $(if ($info) { $info.Status.V2 } else { $false }); TimeZone = $(if ($info) { $info.Status.TimeZone }); State = $(if ($info) { $info.Status.State }) }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "MHI AC Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(360, 490)

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = "$Name   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(328, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $title.AutoEllipsis = $true

    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = $(if ($info) { "MHI $($info.Model -replace ' \(WF-RAC\)$', '')   fw $($info.Status.Wireless)/$($info.Status.Mcu)   -   " } else { '' }) + "Version $MhiAirconModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(328, 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $versionLine.AutoEllipsis = $true

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 50)
    $state.Size      = New-Object System.Drawing.Size(328, 16)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.AutoEllipsis = $true
    $state.Text      = 'Reading status...'

    # Room and outdoor temperature, large.
    $temps           = New-Object System.Windows.Forms.Label
    $temps.Font      = New-Object System.Drawing.Font($dialog.Font.FontFamily, 11, [System.Drawing.FontStyle]::Bold)
    $temps.Location  = New-Object System.Drawing.Point(16, 70)
    $temps.Size      = New-Object System.Drawing.Size(328, 22)
    $temps.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    # Current draw, compressor and humidity (operation data), read every 30 s and on Status.
    $power           = New-Object System.Windows.Forms.Label
    $power.Location  = New-Object System.Drawing.Point(16, 94)
    $power.Size      = New-Object System.Drawing.Size(328, 18)
    $power.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $power.AutoEllipsis = $true
    $power.Text      = 'Power: reading...'

    $mkLabel = {
        param($Text, $Y)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text; $l.Location = New-Object System.Drawing.Point(16, $Y); $l.Size = New-Object System.Drawing.Size(328, 16)
        $l
    }
    $lblMode = & $mkLabel 'Mode' 156
    $lblTemp = & $mkLabel 'Set temperature' 214
    $lblFan  = & $mkLabel 'Fan speed' 272

    $setTemp           = New-Object System.Windows.Forms.Label
    $setTemp.Font      = New-Object System.Drawing.Font($dialog.Font.FontFamily, 12, [System.Drawing.FontStyle]::Bold)
    $setTemp.Location  = New-Object System.Drawing.Point(64, 232)
    $setTemp.Size      = New-Object System.Drawing.Size(84, 28)
    $setTemp.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $setTemp.Text      = '-- C'

    $swing          = New-Object System.Windows.Forms.CheckBox
    $swing.Text     = 'Up/down swing'
    $swing.Location = New-Object System.Drawing.Point(16, 330)
    $swing.Size     = New-Object System.Drawing.Size(200, 22)

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 362)
    $log.Size       = New-Object System.Drawing.Size(328, 116)
    $dialog.Controls.AddRange(@($title, $versionLine, $state, $temps, $power, $lblMode, $lblTemp, $lblFan, $setTemp, $swing, $log))

    $addLog = {
        param($What, $Result)
        $line = '{0}  {1,-8} {2}' -f (Get-Date).ToString('HH:mm:ss'), $What, $Result
        $log.AppendText($line + "`r`n")
        & $writeLog "$What $Result"
    }

    $modeButtons = @(); $fanButtons = @()
    $regular = $dialog.Font
    $bold    = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $script:mhiShowing = $false
    # Shows a state: status line, temperatures, set point, and the mode and fan in bold.
    $showState = {
        param($s)
        $state.Text = 'Aircon: ' + (Get-MhiAirconStateText -State $s -NoTemps)     # the temperatures have their own line
        if (-not $s) { $temps.Text = ''; return }
        $temps.Text = ('Room {0}     Outside {1}' -f $(if ($null -ne $s.RoomTemp) { "$($s.RoomTemp) C" } else { '--' }), $(if ($null -ne $s.OutdoorTemp) { "$($s.OutdoorTemp) C" } else { '--' }))
        # Fan mode has no set point: '----' and no - / +.
        $fanOnly = ($s.Mode -eq 3)
        $setTemp.Text = if ($fanOnly) { '----' } elseif ($null -ne $ctx.PendingTemp) { '{0:0.0} C' -f $ctx.PendingTemp } else { '{0:0.0} C' -f $s.SetTemp }
        # A mode with a fixed set point (Dry, 23 C) shows it, with - / + and the list greyed out.
        $fixed = ($s.Mode -ge 0 -and (Get-MhiTempMin -Mode $s.Mode) -eq (Get-MhiTempMax -Mode $s.Mode))
        foreach ($b in $tempButtons) { $b.Enabled = -not ($fanOnly -or $fixed) }
        $shown = if ($null -ne $ctx.PendingTemp) { [double]$ctx.PendingTemp } else { [double]$s.SetTemp }
        $index = [int][math]::Round(($MhiTempMax - $shown) / 0.5)
        $tempList.SelectedIndex = if ($fanOnly -or $index -lt 0 -or $index -ge $tempList.Items.Count) { -1 } else { $index }
        for ($i = 0; $i -lt $modeButtons.Count; $i++) { $modeButtons[$i].Font = if ($i -eq $s.Mode) { $bold } else { $regular } }
        for ($i = 0; $i -lt $fanButtons.Count; $i++) { $fanButtons[$i].Font = if ($i -eq $s.Fan) { $bold } else { $regular } }
        $script:mhiShowing = $true
        $swing.Checked = ($s.VaneUD -eq 0)
        $script:mhiShowing = $false
    }
    # Keeps the set point of the mode the aircon is in (read from it, or confirmed by a command),
    # so a later change back to that mode restores it. Fan mode has no set point.
    $ctx.ModeTemps = Get-MhiAirconModeTemps -AirconId $ctx.AirconId
    $remember = {
        param($s)
        if (-not $s -or -not $ctx.AirconId -or $s.Mode -lt 0 -or $s.Mode -eq 3) { return }
        if ($ctx.ModeTemps.ContainsKey($s.Mode) -and $ctx.ModeTemps[$s.Mode] -eq [double]$s.SetTemp) { return }
        $ctx.ModeTemps[$s.Mode] = [double]$s.SetTemp
        Save-MhiAirconModeTemps -AirconId $ctx.AirconId -Temps $ctx.ModeTemps
    }
    # Operation data into the power line. No state yet, or not registered: says so, asks nothing.
    $readPower = {
        if (-not $ctx.State -or -not $ctx.AirconId) { $power.Text = 'Power: no status from the aircon'; return $null }
        $p = try { Get-MhiAirconOperationData -Address $Address -AirconId $ctx.AirconId -State $ctx.State -V2:$ctx.V2 } catch { $null }
        $power.Text = Get-MhiAirconOperationText -Data $p
        $p
    }
    $readState = {
        $s = Get-MhiAirconStatus -Address $Address -AirconId $ctx.AirconId
        if ($s) { $ctx.AirconId = $s.AirconId; $ctx.V2 = $s.V2; $ctx.TimeZone = $s.TimeZone }
        $ctx.State = if ($s) { $s.State } else { $null }
        $ctx.ReadAt = if ($ctx.State) { Get-Date } else { $null }
        & $remember $ctx.State
        & $showState $ctx.State
        $s
    }

    # One change. Every frame carries the whole state, so an old state would set back what the
    # remote or the app changed: the state is read first, unless this window read it (or got it back
    # from a command) in the last 11 s (the poll reads every 10 s, so a command rarely waits for a read). $Change edits that state; the window shows the result at
    # once, then sends it. Not registered (result 2): asks, registers this PC with the adapter's own
    # timezone, sends again. The log line has the time the command took and the state after it.
    $send = {
        param($What, [scriptblock]$Change)
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $clock = [System.Diagnostics.Stopwatch]::StartNew()
        try {
            if (-not ($ctx.State -and $ctx.ReadAt -and ((Get-Date) - $ctx.ReadAt).TotalSeconds -lt 11)) {
                $s = & $readState
                if (-not $s -or -not $s.State) { & $addLog $What 'ERROR: no status from the aircon, nothing sent'; return }
            }
            $new = $ctx.State.PSObject.Copy()
            & $Change $new
            & $showState $new
            $dialog.Refresh()
            $r = Set-MhiAirconState -Address $Address -AirconId $ctx.AirconId -State $new -V2:$ctx.V2
            if ($r.Result -eq 2) {
                $ask = [System.Windows.Forms.MessageBox]::Show($dialog, "This PC is not registered on the aircon's Wi-Fi adapter, so the aircon refuses commands from it.`n`nRegister this PC? It takes one of the adapter's account slots, as a phone with the Smart M-Air app does. The aircon's settings and the app's accounts are not changed.", $dialog.Text, 'YesNo', 'Question')
                if ($ask -ne 'Yes') { & $addLog $What 'not sent: this PC is not registered'; return }
                $tz = if ($ctx.TimeZone) { $ctx.TimeZone } else { 'UTC' }
                $reg = Register-MhiAirconAccount -Address $Address -AirconId $ctx.AirconId -TimeZone $tz -V2:$ctx.V2
                & $addLog 'Register' (Get-MhiAirconResultText -Command 'updateAccountInfo' -Result $reg)
                if ($reg -ne 0) { return }
                $r = Set-MhiAirconState -Address $Address -AirconId $ctx.AirconId -State $new -V2:$ctx.V2
            }
            if ($r.Result -eq 0) {
                # The answer carries the state the unit took; the temperatures come with the next read.
                if ($r.State) { $r.State.RoomTemp = $ctx.State.RoomTemp; $r.State.OutdoorTemp = $ctx.State.OutdoorTemp; $ctx.State = $r.State; $ctx.ReadAt = Get-Date; & $remember $r.State; & $showState $r.State }
                else { & $readState | Out-Null }
                & $addLog $What "done ($($clock.ElapsedMilliseconds) ms) -> $(Get-MhiAirconStateText -State $ctx.State)"
            }
            else {
                & $addLog $What ("ERROR: $(Get-MhiAirconResultText -Command 'setAirconStat' -Result $r.Result) ($($clock.ElapsedMilliseconds) ms)")
                & $readState | Out-Null          # show the real state again, not the one shown before sending
            }
        }
        catch { & $addLog $What "ERROR: $($_.Exception.Message)" }
        finally { $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
    }

    $mkButton = {
        param($Text, $X, $Y, $W, [scriptblock]$Click, $Tag)
        $b = New-Object System.Windows.Forms.Button
        $b.Text = $Text; $b.Tag = $Tag
        $b.Location = New-Object System.Drawing.Point($X, $Y); $b.Size = New-Object System.Drawing.Size($W, 28)
        $b.Add_Click($Click)
        $dialog.Controls.Add($b)
        $b
    }

    [void](& $mkButton 'On'     16  118 76 { & $send 'On'  { param($s) $s.Power = $true } })
    [void](& $mkButton 'Off'    100 118 76 { & $send 'Off' { param($s) $s.Power = $false } })
    [void](& $mkButton 'Status' 268 118 76 {
        $s = & $readState
        & $addLog 'Status' $(if ($s -and $s.State) { Get-MhiAirconStateText -State $s.State } elseif ($s) { Get-MhiAirconResultText -Command 'getAirconStat' -Result $s.Result } else { 'no answer from the aircon' })
        if ($s -and $s.State) { & $addLog 'Power' (Get-MhiAirconOperationText -Data (& $readPower)) }
    })

    # Mode: also turns the AC on when it is off, brings back that mode's last set
    # point (none kept yet = the current one stays), and keeps it inside
    # that mode's range (Get-MhiTempMin - Get-MhiTempMax; Dry: always 23 C).
    for ($i = 0; $i -lt $MhiModeNames.Count; $i++) {
        $modeButtons += & $mkButton $MhiModeNames[$i] (16 + 66 * $i) 174 62 {
            param($sender, $e)
            $m = [int]$sender.Tag
            $lo = Get-MhiTempMin -Mode $m; $hi = Get-MhiTempMax -Mode $m   # locals: the closure below cannot see the module's variables
            $memo = if ($m -ne 3 -and $ctx.ModeTemps.ContainsKey($m)) { [double]$ctx.ModeTemps[$m] } else { $null }
            $what = "Mode $($MhiModeNames[$m])" + $(if ($null -ne $memo) { " ($memo C)" } else { '' }) + $(if ($ctx.State -and -not $ctx.State.Power) { ' + On' } else { '' })
            & $send $what { param($s) $s.Mode = $m; $s.Power = $true; if ($null -ne $memo) { $s.SetTemp = $memo }; $s.SetTemp = [math]::Max($lo, [math]::Min($hi, [double]$s.SetTemp)) }.GetNewClosure()
        } $i
    }

    # - / + change the shown set point at once; the command goes 600 ms after the last press, so
    # several presses make one command.
    $ctx.PendingTemp = $null
    $tempTimer = New-Object System.Windows.Forms.Timer
    $tempTimer.Interval = 600
    $tempTimer.Add_Tick({
        $tempTimer.Stop()
        $t = $ctx.PendingTemp
        if ($null -eq $t) { return }
        $ctx.PendingTemp = $null
        & $send "Temp $t C" { param($x) $x.SetTemp = $t }.GetNewClosure()
    })
    $stepTemp = {
        param([double]$Step)
        $s = $ctx.State
        if (-not $s) { & $addLog 'Temp' 'ERROR: no status from the aircon, nothing sent'; return }
        if ($s.Mode -eq 3) { & $addLog 'Temp' 'not sent: Fan mode has no set temperature'; return }
        $base = if ($null -ne $ctx.PendingTemp) { [double]$ctx.PendingTemp } else { [double]$s.SetTemp }
        # Doubles on purpose: [math]::Min(30, 20.5) is the whole-number Min and gives 20.
        $lo = Get-MhiTempMin -Mode $s.Mode; $hi = Get-MhiTempMax -Mode $s.Mode
        if ($lo -eq $hi) { & $addLog 'Temp' "not sent: $($MhiModeNames[$s.Mode]) mode is fixed at $lo C"; return }
        $t = [math]::Max($lo, [math]::Min($hi, $base + $Step))
        if ($t -eq $base) { & $addLog 'Temp' "already at the limit ($lo-$hi C)"; return }
        $ctx.PendingTemp = $t
        $setTemp.Text = '{0:0.0} C' -f $t
        $tempList.SelectedIndex = [int][math]::Round(($MhiTempMax - $t) / 0.5)
        $tempTimer.Stop(); $tempTimer.Start()
    }
    # A pick from the list sends that set point at once, for a big jump.
    $tempList               = New-Object System.Windows.Forms.ComboBox
    $tempList.DropDownStyle = 'DropDownList'
    $tempList.Location      = New-Object System.Drawing.Point(212, 235)
    $tempList.Size          = New-Object System.Drawing.Size(132, 24)
    $tempList.MaxDropDownItems = 12
    # Warm at the top, cold at the bottom: index 0 = $MhiTempMax.
    for ($v = $MhiTempMax; $v -ge $MhiTempMin; $v -= 0.5) { [void]$tempList.Items.Add(('{0:0.0} C' -f $v)) }
    $tempList.Add_SelectionChangeCommitted({          # the user's pick only, not the window's own updates
        $t = $MhiTempMax - 0.5 * $tempList.SelectedIndex
        $s = $ctx.State
        if (-not $s) { & $addLog 'Temp' 'ERROR: no status from the aircon, nothing sent'; return }
        # The list holds $MhiTempMin-$MhiTempMax; a pick outside this mode's own range is moved to its limit.
        $lo = Get-MhiTempMin -Mode $s.Mode; $hi = Get-MhiTempMax -Mode $s.Mode
        if ($t -lt $lo) { & $addLog 'Temp' "$t C is below the $($MhiModeNames[$s.Mode]) limit: $lo C sent"; $t = $lo }
        elseif ($t -gt $hi) { & $addLog 'Temp' "$t C is above the $($MhiModeNames[$s.Mode]) limit: $hi C sent"; $t = $hi }
        if ($t -eq [double]$s.SetTemp -and $null -eq $ctx.PendingTemp) { & $showState $s; return }
        $tempTimer.Stop(); $ctx.PendingTemp = $null
        & $send "Temp $t C" { param($x) $x.SetTemp = $t }.GetNewClosure()
    })
    $dialog.Controls.Add($tempList)
    $tempButtons = @(
        (& $mkButton '-' 16  232 40 { & $stepTemp -0.5 }),
        (& $mkButton '+' 156 232 40 { & $stepTemp 0.5 }),
        $tempList
    )

    for ($i = 0; $i -lt $MhiFanNames.Count; $i++) {
        $fanButtons += & $mkButton $MhiFanNames[$i] (16 + 66 * $i) 290 62 {
            param($sender, $e)
            $f = [int]$sender.Tag
            & $send "Fan $($MhiFanNames[$f])" { param($s) $s.Fan = $f }.GetNewClosure()
        } $i
    }

    # Swing on = up/down vane swing; off = the vane stops at position 1 (top), or where it was
    # before the swing if this window saw that.
    $ctx.LastVane = 1
    $swing.Add_CheckedChanged({
        if ($script:mhiShowing) { return }
        if ($swing.Checked) { & $send 'Swing on'  { param($s) if ($s.VaneUD -ge 1) { $ctx.LastVane = $s.VaneUD }; $s.VaneUD = 0 } }
        else                { & $send 'Swing off' { param($s) $s.VaneUD = [int]$ctx.LastVane } }
    })

    & $writeLog $(if ($info) { "opened: $($info.Model), $($info.FirmType), firmware $($info.Firmware), MAC $($info.Mac), account format $(if ($ctx.V2) { 'V2' } else { 'V1' })" } else { 'opened: no answer on HTTPS 51443' })

    # Follows the aircon while the window is open (the remote or the app may change it).
    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 10000
    $poll.Add_Tick({ if ($null -eq $ctx.PendingTemp) { & $readState | Out-Null } })
    # Operation data every 30 s, not with every 10 s read: it goes through setAirconStat, which
    # may hold the adapter's 60 s write lock against the app.
    $powerPoll = New-Object System.Windows.Forms.Timer
    $powerPoll.Interval = 30000
    $powerPoll.Add_Tick({ if ($null -eq $ctx.PendingTemp) { & $readPower | Out-Null } })
    $dialog.Add_Shown({
        & $remember $ctx.State; & $showState $ctx.State
        if ($ctx.State -and $ctx.State.VaneUD -ge 1) { $ctx.LastVane = $ctx.State.VaneUD }
        $poll.Start()
        $dialog.Refresh()
        $p = & $readPower
        & $writeLog "power: $(Get-MhiAirconOperationText -Data $p)"
        $powerPoll.Start()
    })
    $dialog.Add_FormClosed({ $poll.Stop(); $powerPoll.Stop(); $tempTimer.Stop() })
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $powerPoll.Dispose()
    $dialog.Dispose()
}
