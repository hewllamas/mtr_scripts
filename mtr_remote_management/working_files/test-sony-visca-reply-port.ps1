# Read-only check: where does a Sony PTZ camera send its VISCA over IP replies?
#
# Why: an SRG-A12 (VISCA over IP off) sent its
# RESET replies to UDP 52381 on this PC, not to the port the command came from.
# If it does the same with VISCA over IP on, only one program per PC (or one
# Q-SYS plugin per Core) can receive its replies. This check tells which.
#
# Sends only RESET and the version inquiry (81 09 00 02 FF). Moves nothing,
# changes no setting. Another controller of the camera may log one sequence
# error after the RESET and then resets itself.
#
#   Test 1: send from a random local port, listen on that port and on 52381.
#   Test 2: send from local port 52381.
#
# Usage:  powershell -ExecutionPolicy Bypass -File test-sony-visca-reply-port.ps1 -Address 192.168.1.60
# Output: on screen and test-sony-visca-reply-port_<address>_<date-time>.log next to this script.

param(
    [Parameter(Mandatory = $true)][string]$Address,
    [int]$TimeoutMs = 1500
)

$ScriptVersion = '2026.12.10-001'
$ErrorActionPreference = 'Stop'
$here  = Split-Path -Parent $MyInvocation.MyCommand.Path
$stamp = Get-Date -Format 'yyyyMMdd-HHmmss'
$log   = Join-Path $here ("test-sony-visca-reply-port_{0}_{1}.log" -f ($Address -replace '[^0-9A-Za-z.-]', '_'), $stamp)
$out   = New-Object System.Collections.Generic.List[string]
function Out-Line { param($t = '') $out.Add("$t"); Write-Host $t }

$CameraPort = 52381
$ip = $null
if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$ip)) {
    $ip = [System.Net.Dns]::GetHostAddresses($Address) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
}
$target = New-Object System.Net.IPEndPoint($ip, $CameraPort)

function New-Udp {
    param([int]$Port)
    $u = New-Object System.Net.Sockets.UdpClient
    $u.Client.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::Socket, [System.Net.Sockets.SocketOptionName]::ReuseAddress, $true)
    $u.Client.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, $Port)))
    # no ICMP "port unreachable" errors on a later Receive
    [void]$u.Client.IOControl(-1744830452, [byte[]]@(0, 0, 0, 0), $null)
    $u
}

function New-Packet {
    param([byte[]]$Type, [byte[]]$Payload, [uint32]$Seq)
    $p = New-Object byte[] (8 + $Payload.Length)
    $p[0] = $Type[0]; $p[1] = $Type[1]
    $p[2] = [byte](($Payload.Length -shr 8) -band 0xFF); $p[3] = [byte]($Payload.Length -band 0xFF)
    $p[4] = [byte](($Seq -shr 24) -band 0xFF); $p[5] = [byte](($Seq -shr 16) -band 0xFF)
    $p[6] = [byte](($Seq -shr 8) -band 0xFF);  $p[7] = [byte]($Seq -band 0xFF)
    [Array]::Copy($Payload, 0, $p, 8, $Payload.Length)
    $p
}

function Get-Kind {
    param([byte[]]$d)
    if ($d.Length -ge 9 -and $d[0] -eq 2) {
        if ($d[8] -eq 0x01) { return 'control reply (RESET done)' }
        if ($d[8] -eq 0x0F) { return 'control error (sequence / message)' }
        return 'control'
    }
    if ($d.Length -ge 10 -and $d[0] -eq 1 -and $d[1] -eq 0x11) {
        if (($d[9] -band 0xF0) -eq 0x50) { return 'VISCA answer' }
        if (($d[9] -band 0xF0) -eq 0x40) { return 'VISCA ACK' }
        if (($d[9] -band 0xF0) -eq 0x60) { return 'VISCA error' }
        return 'VISCA reply'
    }
    'unknown'
}

# Collect every datagram from the camera's address on the given sockets until the timeout.
function Receive-All {
    param($Sockets, [int]$Ms)
    $got = @()
    $deadline = [DateTime]::UtcNow.AddMilliseconds($Ms)
    while ([DateTime]::UtcNow -lt $deadline) {
        $idle = $true
        foreach ($s in $Sockets) {
            while ($s.Udp.Available -gt 0) {
                $idle = $false
                $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
                $d = $s.Udp.Receive([ref]$from)
                if (-not $from.Address.Equals($ip)) { continue }
                $got += [pscustomobject]@{
                    LocalPort  = $s.Port
                    FromPort   = $from.Port
                    Kind       = Get-Kind $d
                    Bytes      = ($d | ForEach-Object { $_.ToString('X2') }) -join ' '
                }
            }
        }
        if ($idle) { Start-Sleep -Milliseconds 20 }
    }
    $got
}

function Invoke-Test {
    param([string]$Title, $Sender, $Sockets)
    Out-Line "--- $Title (send from local port $($Sender.Port)) ---"
    [void](Receive-All -Sockets $Sockets -Ms 50)      # drop anything stale
    $reset = New-Packet -Type @(2, 0) -Payload @(1) -Seq 0
    $inq   = New-Packet -Type @(1, 0x10) -Payload @(0x81, 0x09, 0x00, 0x02, 0xFF) -Seq 1
    [void]$Sender.Udp.Send($reset, $reset.Length, $target)
    $r = @(Receive-All -Sockets $Sockets -Ms 400)
    [void]$Sender.Udp.Send($inq, $inq.Length, $target)
    $r += @(Receive-All -Sockets $Sockets -Ms $TimeoutMs)
    if ($r.Count -eq 0) { Out-Line '  no reply on any port' }
    foreach ($x in $r) { Out-Line ("  reply to local {0,-5} from camera port {1,-5} {2,-34} {3}" -f $x.LocalPort, $x.FromPort, $x.Kind, $x.Bytes) }
    Out-Line
    $r
}

Out-Line "test-sony-visca-reply-port $ScriptVersion  $env:COMPUTERNAME  $(Get-Date -Format 'yyyy-MM-dd HH:mm:ss')"
Out-Line "Camera $ip, UDP $CameraPort"
Out-Line

$listen = $null; $random = $null
try {
    try {
        $listen = [pscustomobject]@{ Udp = (New-Udp -Port $CameraPort); Port = $CameraPort }
    } catch {
        Out-Line "Cannot listen on local UDP $CameraPort ($($_.Exception.Message)). Close the MTR tool camera window and any other VISCA program, then run again."
        throw
    }
    $u = New-Udp -Port 0
    $random = [pscustomobject]@{ Udp = $u; Port = ([System.Net.IPEndPoint]$u.Client.LocalEndPoint).Port }

    $t1 = @(Invoke-Test -Title 'Test 1: random source port' -Sender $random -Sockets @($random, $listen))
    $t2 = @(Invoke-Test -Title 'Test 2: source port 52381'  -Sender $listen -Sockets @($random, $listen))

    $visca1Src  = @($t1 | Where-Object { $_.Kind -like 'VISCA*' -and $_.LocalPort -eq $random.Port }).Count
    $visca1Fix  = @($t1 | Where-Object { $_.Kind -like 'VISCA*' -and $_.LocalPort -eq $CameraPort }).Count
    $viscaAny   = @($t1 + $t2 | Where-Object { $_.Kind -like 'VISCA*' }).Count
    $ctrlAny    = @($t1 + $t2 | Where-Object { $_.Kind -like 'control*' }).Count

    Out-Line '--- Result ---'
    if ($visca1Src -gt 0) {
        Out-Line 'The camera replies to the SOURCE port. Many programs or Q-SYS plugins can each use their own port.'
        Out-Line 'No shared-port hub is needed.'
    } elseif ($visca1Fix -gt 0) {
        Out-Line 'The camera replies to UDP 52381 whatever the source port. Only one program per PC (one plugin per'
        Out-Line 'Q-SYS Core) can receive its replies. More than one camera per Core needs the shared-port hub.'
    } elseif ($viscaAny -gt 0) {
        Out-Line 'The camera answers VISCA only when the command comes from port 52381. Every controller must send'
        Out-Line 'from 52381: more than one camera per Core needs the shared-port hub.'
    } elseif ($ctrlAny -gt 0) {
        Out-Line 'The camera answers RESET but no VISCA command: VISCA over IP is off.'
        Out-Line 'SRG-A40 / A12: set DIP switch 3 to ON, restart the camera, then run this again.'
    } else {
        Out-Line 'No reply at all. Check the address, the network path and that the camera is on.'
    }
} finally {
    if ($random) { $random.Udp.Close() }
    if ($listen) { $listen.Udp.Close() }
    $out | Set-Content -Path $log -Encoding ASCII
    Write-Host ""
    Write-Host "Log: $log"
}
