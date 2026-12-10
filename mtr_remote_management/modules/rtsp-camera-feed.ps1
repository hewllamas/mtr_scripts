<#
    rtsp-camera-feed.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): opens a camera's live RTSP feed
    (TCP 554) in VLC. Windows has no RTSP player of its own.

    Stream address: Axis cameras serve rtsp://<address>/axis-media/media.amp. Anything else is
    opened at rtsp://<address>/ and may need its own path adding to Get-RtspStreamPath.

    Lighter stream: an Axis camera's default stream is its full one (a P3265-V sends
    1080p at 60 frames a second, which VLC plays in fits and starts). Axis lets the viewer ask
    for a different size and frame rate in the address, so $RtspAxisStream below asks for
    720p at 15 frames a second. Nothing on the camera is changed; it only affects this viewer.
    VLC is also told to take the video over the RTSP connection itself (--rtsp-tcp), which
    avoids the dropped packets and slow start of its default UDP transport.

    Sign-in: each username/password it is given is tried against the camera with an RTSP
    DESCRIBE request (Digest or Basic) before VLC is started. The first one the camera accepts
    goes into the address VLC opens. If none is accepted VLC is opened without one and asks.
    The password is then on VLC's command line, visible in this PC's process list while it runs.
#>

$RtspModuleVersion = '2026.11.13-001'

# What an Axis camera is asked to send. Blank = its default (full) stream.
# Other values it accepts include resolution=640x360, fps=10 or 25, and compression=0-100 (higher = smaller, rougher).
$RtspAxisStream = 'videocodec=h264&resolution=1280x720&fps=15'

# Options VLC is started with, before the address.
$RtspVlcOptions = '--rtsp-tcp --network-caching=300'

function Get-RtspStreamPath {
    param([string]$Description, [string]$Model)
    if ("$Description $Model" -match '(?i)\baxis\b') { 'axis-media/media.amp' + $(if ($RtspAxisStream) { "?$RtspAxisStream" }) } else { '' }
}

# One DESCRIBE request. Returns the status code (200 = stream described, 401 = sign-in refused),
# or 0 when the camera did not answer. With a username it answers the camera's Digest or Basic challenge.
function Test-RtspSignIn {
    param([string]$Address, [string]$Path, [string]$Username, [string]$Password, [int]$TimeoutMs = 3000)
    $uri = "rtsp://$Address/$Path"
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $client.BeginConnect($Address, 554, $null, $null)
        if (-not ($wait.AsyncWaitHandle.WaitOne($TimeoutMs) -and $client.Connected)) { return 0 }
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $ask = {
            param([int]$Sequence, [string]$Authorization)
            $request = "DESCRIBE $uri RTSP/1.0`r`nCSeq: $Sequence`r`nAccept: application/sdp`r`nUser-Agent: mtr-remote-management`r`n"
            if ($Authorization) { $request += "Authorization: $Authorization`r`n" }
            $bytes = [System.Text.Encoding]::ASCII.GetBytes($request + "`r`n")
            $stream.Write($bytes, 0, $bytes.Length)
            $text = ''; $buffer = New-Object byte[] 8192
            while ($text -notmatch "`r`n`r`n") { $n = $stream.Read($buffer, 0, $buffer.Length); if ($n -le 0) { break }; $text += [System.Text.Encoding]::ASCII.GetString($buffer, 0, $n) }
            $text
        }
        $first = & $ask 1 ''
        $code = if ($first -match '^RTSP/1\.\d (\d{3})') { [int]$Matches[1] } else { 0 }
        if ($code -ne 401 -or -not $Username) { return $code }
        $authorization = ''
        if ($first -match '(?im)^WWW-Authenticate:\s*Digest\s+(.*)$') {
            $challenge = $Matches[1]
            $realm = if ($challenge -match 'realm="([^"]*)"') { $Matches[1] } else { '' }
            $nonce = if ($challenge -match 'nonce="([^"]*)"') { $Matches[1] } else { '' }
            $md5 = [System.Security.Cryptography.MD5]::Create()
            $hash = { param([string]$s) -join ($md5.ComputeHash([System.Text.Encoding]::UTF8.GetBytes($s)) | ForEach-Object { $_.ToString('x2') }) }
            $response = & $hash ((& $hash "${Username}:${realm}:${Password}") + ":${nonce}:" + (& $hash "DESCRIBE:$uri"))
            $md5.Dispose()
            $authorization = 'Digest username="{0}", realm="{1}", nonce="{2}", uri="{3}", response="{4}"' -f $Username, $realm, $nonce, $uri, $response
        }
        elseif ($first -match '(?im)^WWW-Authenticate:\s*Basic') {
            $authorization = 'Basic ' + [Convert]::ToBase64String([System.Text.Encoding]::UTF8.GetBytes("${Username}:${Password}"))
        }
        else { return $code }
        $second = & $ask 2 $authorization
        if ($second -match '^RTSP/1\.\d (\d{3})') { [int]$Matches[1] } else { 0 }
    }
    catch { 0 }
    finally { $client.Close() }
}

# Works out the address VLC should open. $SignIns is a list of objects with Username and Password,
# tried in order. Returns Url (with the accepted sign-in in it, or none) and Note (what happened).
function Get-RtspFeed {
    param([string]$Address, [string]$Description, [string]$Model, $SignIns = @())
    $path = Get-RtspStreamPath -Description $Description -Model $Model
    $open = Test-RtspSignIn -Address $Address -Path $path
    if ($open -eq 200) { return [pscustomobject]@{ Url = "rtsp://$Address/$path"; Note = 'no sign-in needed' } }
    if ($open -eq 401) {
        foreach ($s in @($SignIns)) {
            if (-not $s.Username) { continue }
            if ((Test-RtspSignIn -Address $Address -Path $path -Username $s.Username -Password $s.Password) -eq 200) {
                $url = 'rtsp://{0}:{1}@{2}/{3}' -f [uri]::EscapeDataString($s.Username), [uri]::EscapeDataString("$($s.Password)"), $Address, $path
                return [pscustomobject]@{ Url = $url; Note = "signed in as $($s.Username)" }
            }
        }
        return [pscustomobject]@{ Url = "rtsp://$Address/$path"; Note = 'no documented or default sign-in was accepted; VLC will ask' }
    }
    [pscustomobject]@{ Url = "rtsp://$Address/$path"; Note = "the camera answered $open to the stream request" }
}

# For the main tool's scan: an Axis camera gives its Model, Serial and Firmware to anyone who asks
# (basicdeviceinfo.cgi, the "unrestricted" properties). $null when the address is not an Axis device.
function Get-AxisDeviceInfo {
    param([string]$Address, [int]$TimeoutMs = 2500)
    try {
        $request = [System.Net.WebRequest]::Create("http://$Address/axis-cgi/basicdeviceinfo.cgi")
        $request.Method = 'POST'; $request.ContentType = 'application/json'; $request.Timeout = $TimeoutMs; $request.Proxy = $null
        $body = [System.Text.Encoding]::ASCII.GetBytes('{"apiVersion":"1.0","method":"getAllUnrestrictedProperties"}')
        $stream = $request.GetRequestStream(); $stream.Write($body, 0, $body.Length); $stream.Close()
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream()); $text = $reader.ReadToEnd(); $reader.Close(); $response.Close()
        $p = ($text | ConvertFrom-Json).data.propertyList
        if (-not $p -or "$($p.Brand)" -notmatch 'AXIS') { return $null }
        [pscustomobject]@{ Model = "$($p.ProdShortName)"; Serial = "$($p.SerialNumber)"; Firmware = "$($p.Version)" }
    } catch { $null }
}
