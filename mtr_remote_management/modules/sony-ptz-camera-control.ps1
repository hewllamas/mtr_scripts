<#
    sony-ptz-camera-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): a remote for a Sony PTZ camera
    (SRG-A40/A12, SRG-X, BRC-X, BRC-H) over VISCA over IP (UDP 52381): power, pan/tilt, zoom,
    presets and, on the SRG-A40/A12, PTZ Auto Framing.
    Protocol reference: Sony VISCA Command List (SW 2.10), as used by the Q-SYS plugin
    Sony-PTZ-Camera.qplug.

    A message is an 8-byte header and then the VISCA bytes:
      01 00 = command, 01 10 = inquiry, 01 11 = reply, 02 00 = control command, 02 01 = control reply
      then the VISCA length (2 bytes) and a sequence number (4 bytes), both big-endian.
    The camera answers a command with ACK 90 4y FF and then Completion 90 5y FF, an inquiry with
    90 50 .. FF, and a refused message with 90 6y ee FF (41 = not possible now, for example in standby).
    It checks the sequence number and refuses one that is out of step with control reply 0F 01.
    The window then sends RESET (control command 01), which sets the number back to 0, and sends
    again. Other controllers (the room's Q-SYS Core) share that number, so this is normal.

    The camera sends its answers to UDP port 52381 on this PC, from a port of its own (46760 on an
    SRG-A12), so the socket listens on 52381 and takes any port of the camera's
    address. Two camera windows open at the same time share that port, and one may miss answers.

    VISCA over IP is switched on with DIP switch 3 on the back of an SRG-A40/A12 (Cisco's SRG-A40/A12
    integration guide). With it off the camera still answers RESET but nothing else: the window then
    says so. UDP has no port that a TCP scan can see, so the main tool finds a camera when port 80 is
    open (Get-SonyPtzInfo): by its VISCA version answer, its RESET answer, or its web page title
    "Sony Network Camera".
#>

$SonyPtzModuleVersion = '2026.12.10-002'
$SonyPtzPort = 52381

# Model code (version inquiry) to model name.
$SonyPtzModels = @{
    0x051C = 'BRC-X400';  0x051D = 'BRC-X401';  0x0617 = 'SRG-X400';  0x061C = 'SRG-X402'
    0x0618 = 'SRG-X120';  0x061A = 'SRG-201M2'; 0x061B = 'SRG-HD1M2'; 0x0621 = 'SRG-A40'
    0x0622 = 'SRG-A12';   0x0519 = 'BRC-X1000'; 0x051A = 'BRC-H800';  0x051B = 'BRC-H780'
}
$SonyPtzViscaOff = 'the camera answers RESET but no VISCA command: VISCA over IP is off. Set DIP switch 3 on the back of the camera to ON, then restart the camera.'
$SonyPtzErrors = @{ 0x02 = 'syntax error (not on this model)'; 0x03 = 'command buffer full'; 0x04 = 'cancelled'; 0x05 = 'no socket'; 0x41 = 'not possible now (standby or busy)' }

# One UDP socket for the window: it sends to the camera's port 52381 and listens on this PC's 52381,
# where the camera answers. Another program that holds 52381 alone leaves a free port (no answers).
function New-SonyPtzSession {
    param([string]$Address, [int]$TimeoutMs = 1000)
    $ip = [System.Net.Dns]::GetHostAddresses($Address) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
    if (-not $ip) { throw "$Address has no IPv4 address" }
    $client = New-Object System.Net.Sockets.UdpClient
    try {
        $client.Client.SetSocketOption([System.Net.Sockets.SocketOptionLevel]::Socket, [System.Net.Sockets.SocketOptionName]::ReuseAddress, $true)
        try { $client.Client.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, $SonyPtzPort))) }
        catch { $client.Client.Bind((New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0))) }
        # Windows reports an ICMP "port unreachable" as an error on the next receive. Switch that off.
        try { [void]$client.Client.IOControl(-1744830452, [byte[]](0, 0, 0, 0), $null) } catch { }
    }
    catch { $client.Close(); throw }
    [pscustomobject]@{ Address = $Address; Target = (New-Object System.Net.IPEndPoint($ip, $SonyPtzPort)); Client = $client; Sequence = [int64]0; TimeoutMs = $TimeoutMs }
}

function New-SonyPtzPacket {
    param([byte]$Type1, [byte]$Type2, [int64]$Sequence, [byte[]]$Payload)
    $packet = New-Object byte[] (8 + $Payload.Length)
    $packet[0] = $Type1; $packet[1] = $Type2
    $packet[2] = [byte](($Payload.Length -shr 8) -band 0xFF); $packet[3] = [byte]($Payload.Length -band 0xFF)
    for ($i = 0; $i -lt 4; $i++) { $packet[4 + $i] = [byte](($Sequence -shr (8 * (3 - $i))) -band 0xFF) }
    [Array]::Copy($Payload, 0, $packet, 8, $Payload.Length)
    , $packet
}

# One datagram from the camera's address (any port) within $TimeoutMs, or $null. Others are dropped.
function Receive-SonyPtz {
    param($Session, [int]$TimeoutMs)
    $deadline = (Get-Date).AddMilliseconds([math]::Max(0, $TimeoutMs))
    try {
        do {
            $left = [int][math]::Max(0, ($deadline - (Get-Date)).TotalMilliseconds)
            if (-not $Session.Client.Client.Poll($left * 1000, [System.Net.Sockets.SelectMode]::SelectRead)) { return $null }
            $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $bytes = $Session.Client.Receive([ref]$from)
            if ($from.Address.Equals($Session.Target.Address)) { return , $bytes }
        } while ((Get-Date) -lt $deadline)
        $null
    } catch { $null }
}

# RESET: the camera's sequence number goes back to 0. Returns $true when the camera confirms it.
function Reset-SonyPtzSequence {
    param($Session)
    $packet = New-SonyPtzPacket 0x02 0x00 0 ([byte[]](0x01))
    [void]$Session.Client.Send($packet, $packet.Length, $Session.Target)
    $Session.Sequence = 0
    $deadline = (Get-Date).AddMilliseconds($Session.TimeoutMs)
    while ((Get-Date) -lt $deadline) {
        $r = Receive-SonyPtz -Session $Session -TimeoutMs ($deadline - (Get-Date)).TotalMilliseconds
        if ($null -eq $r) { break }
        if ($r.Length -ge 9 -and $r[0] -eq 0x02 -and $r[8] -eq 0x01) { return $true }
    }
    $false
}

# Sends one VISCA message and waits for its answer. Returns Ok, Data (the VISCA reply bytes of an
# inquiry) and Error (text). A command returns at its ACK or Completion, an inquiry at its 90 50 reply.
function Send-SonyPtz {
    param($Session, [byte[]]$Visca, [switch]$Inquiry, [switch]$NoRetry)
    $result = [pscustomobject]@{ Ok = $false; Data = $null; Error = '' }
    try {
        while ($Session.Client.Available -gt 0) { [void](Receive-SonyPtz -Session $Session -TimeoutMs 0) }     # late answers to earlier messages
        $Session.Sequence = ($Session.Sequence + 1) % 4294967296
        $sequence = $Session.Sequence
        $packet = New-SonyPtzPacket 0x01 $(if ($Inquiry) { 0x10 } else { 0x00 }) $sequence $Visca
        [void]$Session.Client.Send($packet, $packet.Length, $Session.Target)
        $deadline = (Get-Date).AddMilliseconds($Session.TimeoutMs)
        while ((Get-Date) -lt $deadline) {
            $r = Receive-SonyPtz -Session $Session -TimeoutMs ($deadline - (Get-Date)).TotalMilliseconds
            if ($null -eq $r) { break }
            # Control reply 0F 01 = sequence number out of step, 0F 02 = message not understood.
            if ($r.Length -ge 10 -and $r[0] -eq 0x02 -and $r[8] -eq 0x0F) {
                if ($r[9] -eq 0x01 -and -not $NoRetry -and (Reset-SonyPtzSequence -Session $Session)) {
                    return Send-SonyPtz -Session $Session -Visca $Visca -Inquiry:$Inquiry -NoRetry
                }
                $result.Error = if ($r[9] -eq 0x01) { 'sequence number refused' } else { 'message refused' }
                return $result
            }
            if ($r.Length -lt 11 -or $r[0] -ne 0x01 -or $r[1] -ne 0x11) { continue }
            $replySequence = ([int64]$r[4] -shl 24) -bor ([int64]$r[5] -shl 16) -bor ([int64]$r[6] -shl 8) -bor [int64]$r[7]
            if ($replySequence -ne $sequence) { continue }
            $v = [byte[]]$r[8..($r.Length - 1)]
            $kind = $v[1] -band 0xF0
            if ($kind -eq 0x60) {
                $result.Error = if ($SonyPtzErrors.ContainsKey([int]$v[2])) { $SonyPtzErrors[[int]$v[2]] } else { 'error {0:X2}' -f $v[2] }
                return $result
            }
            if ($Inquiry -and $v[1] -eq 0x50) { $result.Ok = $true; $result.Data = $v; return $result }
            if (-not $Inquiry -and ($kind -eq 0x40 -or $kind -eq 0x50)) { $result.Ok = $true; return $result }
        }
        $result.Error = 'no answer on UDP 52381'
    }
    catch { $result.Error = ($_.Exception.Message -split "`n")[0].Trim() }
    $result
}

# Version inquiry reply 90 50 GG GG HH HH JJ JJ KK FF: vendor, model code, ROM version, sockets.
function ConvertFrom-SonyPtzVersion {
    param([byte[]]$Data)
    $vendor = ([int]$Data[2] -shl 8) -bor $Data[3]
    $code = ([int]$Data[4] -shl 8) -bor $Data[5]
    $model = if ($vendor -ne 1) { 'VISCA camera (not Sony)' } elseif ($SonyPtzModels.ContainsKey($code)) { $SonyPtzModels[$code] } else { 'Sony camera (model code {0:X4})' -f $code }
    [pscustomobject]@{ Model = $model; Firmware = ('{0:X}.{1:X2}' -f $Data[6], $Data[7]); Code = $code }
}

# Model, firmware, power, last recalled preset (0 = none) and auto framing ($null = not on this model).
function Get-SonyPtzStatus {
    param($Session)
    $status = [pscustomobject]@{ Model = ''; Firmware = ''; Power = ''; Preset = 0; AutoFraming = $null; Error = '' }
    $version = Send-SonyPtz -Session $Session -Visca ([byte[]](0x81, 0x09, 0x00, 0x02, 0xFF)) -Inquiry
    if (-not $version.Ok -or $version.Data.Length -lt 9) {
        $status.Error = if ($version.Error -like 'no answer*' -and (Reset-SonyPtzSequence -Session $Session)) { $SonyPtzViscaOff } elseif ($version.Error) { $version.Error } else { 'short version answer' }
        return $status
    }
    $info = ConvertFrom-SonyPtzVersion -Data $version.Data
    $status.Model = $info.Model; $status.Firmware = $info.Firmware
    $power = Send-SonyPtz -Session $Session -Visca ([byte[]](0x81, 0x09, 0x04, 0x00, 0xFF)) -Inquiry
    if ($power.Ok) { $status.Power = switch ($power.Data[2]) { 2 { 'On' } 3 { 'Standby' } default { 'unknown ({0:X2})' -f $power.Data[2] } } }
    $preset = Send-SonyPtz -Session $Session -Visca ([byte[]](0x81, 0x09, 0x04, 0x3F, 0xFF)) -Inquiry
    if ($preset.Ok -and $preset.Data[2] -lt 0x7F) { $status.Preset = $preset.Data[2] + 1 }     # 7F = none recalled yet
    $framing = Send-SonyPtz -Session $Session -Visca ([byte[]](0x81, 0x09, 0x7E, 0x04, 0x3A, 0xFF)) -Inquiry
    if ($framing.Ok) { $status.AutoFraming = ($framing.Data[2] -eq 1) }
    $status
}

function Show-SonyPtzControl {
    param([string]$Address, [string]$Name, $Owner)

    try { $session = New-SonyPtzSession -Address $Address }
    catch {
        [void][System.Windows.Forms.MessageBox]::Show("Could not open UDP to ${Address}:`n$($_.Exception.Message)", 'Camera Control', 'OK', 'Warning')
        return
    }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "Camera Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(380, 590)

    # Header: the name, the version line, then the camera and its status. Refresh Status sits under the log.
    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = "$Name   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(348, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $title.AutoEllipsis = $true

    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $SonyPtzModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(348, 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 50)
    $state.Size      = New-Object System.Drawing.Size(348, 34)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.Text      = 'Reading status...'

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 438)
    $log.Size       = New-Object System.Drawing.Size(348, 104)

    $dialog.Controls.AddRange(@($title, $versionLine, $state, $log))

    # What the handlers share. A handler cannot change a variable of this function, only an entry here.
    $ui = @{ Preset = 0; AutoFraming = $null; Moving = $null; PresetButtons = @() }
    $write = {
        param([string]$What, $Answer)
        $text = if ($Answer -is [string]) { $Answer } elseif ($Answer.Ok) { 'OK' } else { $Answer.Error }
        $log.AppendText(('{0}  {1,-14} {2}' -f (Get-Date).ToString('HH:mm:ss'), $What, $text) + "`r`n")
    }
    $send = { param([byte[]]$Visca) Send-SonyPtz -Session $session -Visca $Visca }

    # Power
    $powerOn = New-Object System.Windows.Forms.Button
    $powerOn.Text = 'Power On'; $powerOn.Location = New-Object System.Drawing.Point(76, 94); $powerOn.Size = New-Object System.Drawing.Size(110, 28)
    $standby = New-Object System.Windows.Forms.Button
    $standby.Text = 'Standby'; $standby.Location = New-Object System.Drawing.Point(194, 94); $standby.Size = New-Object System.Drawing.Size(110, 28)
    $powerOn.Tag = [byte[]](0x81, 0x01, 0x04, 0x00, 0x02, 0xFF)
    $standby.Tag = [byte[]](0x81, 0x01, 0x04, 0x00, 0x03, 0xFF)
    foreach ($b in @($powerOn, $standby)) {
        $b.Add_Click({
            param($sender, $e)
            $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            & $write $sender.Text (& $send $sender.Tag)
            Start-Sleep -Milliseconds 500
            & $refresh
            $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
        })
    }
    $dialog.Controls.AddRange(@($powerOn, $standby))

    # Speed: pan 01-18h; tilt stops at 17h on most models; zoom 0-7.
    $speedLabel = New-Object System.Windows.Forms.Label
    $speedLabel.Text = 'Speed'; $speedLabel.Location = New-Object System.Drawing.Point(16, 300); $speedLabel.Size = New-Object System.Drawing.Size(50, 20)
    $speed = New-Object System.Windows.Forms.TrackBar
    $speed.Minimum = 1; $speed.Maximum = 24; $speed.Value = 8; $speed.TickFrequency = 4; $speed.SmallChange = 1; $speed.LargeChange = 4
    $speed.Location = New-Object System.Drawing.Point(66, 292); $speed.Size = New-Object System.Drawing.Size(258, 45)
    $speedValue = New-Object System.Windows.Forms.Label
    $speedValue.Text = '8'; $speedValue.Location = New-Object System.Drawing.Point(328, 300); $speedValue.Size = New-Object System.Drawing.Size(36, 20)
    $speed.Add_ValueChanged({ $speedValue.Text = "$($speed.Value)" })
    $dialog.Controls.AddRange(@($speedLabel, $speed, $speedValue))

    # Pan/tilt pad, hold to move: 81 01 06 01 VV WW XX YY FF (XX 01 left, 02 right, 03 stop; YY 01 up, 02 down, 03 stop).
    $arrowFont = New-Object System.Drawing.Font('Segoe UI Symbol', 14)
    # Arrow character, column, row, XX, YY, name.
    $pad = @(
        , @(0x2196, 0, 0, 0x01, 0x01, 'Up-left')
        , @(0x2191, 1, 0, 0x03, 0x01, 'Up')
        , @(0x2197, 2, 0, 0x02, 0x01, 'Up-right')
        , @(0x2190, 0, 1, 0x01, 0x03, 'Left')
        , @(0x2192, 2, 1, 0x02, 0x03, 'Right')
        , @(0x2199, 0, 2, 0x01, 0x02, 'Down-left')
        , @(0x2193, 1, 2, 0x03, 0x02, 'Down')
        , @(0x2198, 2, 2, 0x02, 0x02, 'Down-right')
    )
    $stopMove = {
        if (-not $ui.Moving) { return }
        $what = $ui.Moving; $ui.Moving = $null
        $stop = if ($what -like 'Zoom*') { [byte[]](0x81, 0x01, 0x04, 0x07, 0x00, 0xFF) } else { [byte[]](0x81, 0x01, 0x06, 0x01, 0x01, 0x01, 0x03, 0x03, 0xFF) }
        $answer = & $send $stop
        if (-not $answer.Ok) { $answer = & $send $stop }       # UDP: one more try
        if (-not $answer.Ok) { & $write "$what stop" $answer }
    }
    foreach ($p in $pad) {
        $button = New-Object System.Windows.Forms.Button
        $button.Text = [string][char]$p[0]
        $button.Font = $arrowFont
        $button.Location = New-Object System.Drawing.Point((16 + 64 * $p[1]), (136 + 48 * $p[2]))
        $button.Size = New-Object System.Drawing.Size(60, 44)
        $button.Tag = $p
        $button.Add_MouseDown({
            param($sender, $e)
            if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
            $d = $sender.Tag
            $ui.Moving = $d[5]
            $answer = & $send ([byte[]](0x81, 0x01, 0x06, 0x01, [byte]$speed.Value, [byte][math]::Min($speed.Value, 0x17), $d[3], $d[4], 0xFF))
            if ($ui.Preset) { $ui.Preset = 0; & $showPreset }
            & $write $d[5] $answer
        })
        $button.Add_MouseUp({ & $stopMove })
        $dialog.Controls.Add($button)
    }
    $homeButton = New-Object System.Windows.Forms.Button
    $homeButton.Text = 'Home'; $homeButton.Location = New-Object System.Drawing.Point(80, 184); $homeButton.Size = New-Object System.Drawing.Size(60, 44)
    $homeButton.Add_Click({ & $write 'Home' (& $send ([byte[]](0x81, 0x01, 0x06, 0x04, 0xFF))); if ($ui.Preset) { $ui.Preset = 0; & $showPreset } })
    $dialog.Controls.Add($homeButton)

    # Zoom, hold to move: 81 01 04 07 2p FF in, 3p out, 00 stop.
    foreach ($z in @(@('Zoom In', 136, 0x20), @('Zoom Out', 184, 0x30))) {
        $button = New-Object System.Windows.Forms.Button
        $button.Text = $z[0]; $button.Tag = $z
        $button.Location = New-Object System.Drawing.Point(224, $z[1]); $button.Size = New-Object System.Drawing.Size(140, 44)
        $button.Add_MouseDown({
            param($sender, $e)
            if ($e.Button -ne [System.Windows.Forms.MouseButtons]::Left) { return }
            $ui.Moving = $sender.Tag[0]
            $zoomSpeed = [math]::Min(7, [math]::Floor(($speed.Value - 1) / 3))
            & $write $sender.Tag[0] (& $send ([byte[]](0x81, 0x01, 0x04, 0x07, ($sender.Tag[2] + $zoomSpeed), 0xFF)))
        })
        $button.Add_MouseUp({ & $stopMove })
        $dialog.Controls.Add($button)
    }

    # PTZ Auto Framing (SRG-A40/A12): 81 01 7E 04 3A 01 FF on, 00 off. Other models refuse the inquiry.
    $framing = New-Object System.Windows.Forms.Button
    $framing.Location = New-Object System.Drawing.Point(224, 232); $framing.Size = New-Object System.Drawing.Size(140, 44)
    $framing.Text = 'Auto Framing'; $framing.Enabled = $false
    $framing.Add_Click({
        $on = -not $ui.AutoFraming
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        & $write $(if ($on) { 'Framing on' } else { 'Framing off' }) (& $send ([byte[]](0x81, 0x01, 0x7E, 0x04, 0x3A, $(if ($on) { 0x01 } else { 0x00 }), 0xFF)))
        Start-Sleep -Milliseconds 300
        & $refresh
        $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
    })
    $dialog.Controls.Add($framing)

    # Presets 1-12: click = recall (81 01 04 3F 02 pp FF); with Save ticked = store (3F 01). pp = preset - 1.
    $presetLabel = New-Object System.Windows.Forms.Label
    $presetLabel.Text = 'Presets'; $presetLabel.Location = New-Object System.Drawing.Point(16, 346); $presetLabel.Size = New-Object System.Drawing.Size(100, 18)
    $save = New-Object System.Windows.Forms.CheckBox
    $save.Text = 'Save to preset'; $save.Location = New-Object System.Drawing.Point(254, 343); $save.Size = New-Object System.Drawing.Size(110, 22)
    $dialog.Controls.AddRange(@($presetLabel, $save))
    $showPreset = {
        foreach ($b in $ui.PresetButtons) {
            if ($save.Checked) { $b.BackColor = [System.Drawing.Color]::FromArgb(255, 224, 178); $b.Font = $dialog.Font }
            elseif ([int]$b.Tag -eq $ui.Preset) { $b.BackColor = [System.Drawing.Color]::FromArgb(190, 225, 255); $b.Font = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold) }
            else { $b.UseVisualStyleBackColor = $true; $b.Font = $dialog.Font }
        }
    }
    $save.Add_CheckedChanged({ & $showPreset })
    for ($n = 1; $n -le 12; $n++) {
        $button = New-Object System.Windows.Forms.Button
        $button.Text = "$n"; $button.Tag = $n
        $button.Location = New-Object System.Drawing.Point((16 + 59 * (($n - 1) % 6)), (368 + 34 * [math]::Floor(($n - 1) / 6)))
        $button.Size = New-Object System.Drawing.Size(55, 30)
        $button.Add_Click({
            param($sender, $e)
            $n = [int]$sender.Tag
            if ($save.Checked) {
                $sure = [System.Windows.Forms.MessageBox]::Show($dialog, "Save the camera's current position as preset ${n}?`nThis replaces what preset $n holds now.", 'Save preset', 'YesNo', 'Question')
                if ($sure -eq 'Yes') { & $write "Save preset $n" (& $send ([byte[]](0x81, 0x01, 0x04, 0x3F, 0x01, ($n - 1), 0xFF))) }
                $save.Checked = $false
                return
            }
            $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            $answer = & $send ([byte[]](0x81, 0x01, 0x04, 0x3F, 0x02, ($n - 1), 0xFF))
            & $write "Preset $n" $answer
            if ($answer.Ok) { $ui.Preset = $n; & $showPreset }
            $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
        })
        $ui.PresetButtons += $button
        $dialog.Controls.Add($button)
    }

    $refresh = {
        $s = Get-SonyPtzStatus -Session $session
        if ($s.Error) {
            $state.Text = if ($s.Error -eq $SonyPtzViscaOff) { "VISCA over IP is off on this camera.`r`nSet DIP switch 3 on its back to ON, then restart it." } else { "Not responding: $($s.Error)" }
            if (-not $ui.Told) { & $write 'Status' $s.Error; $ui.Told = $true }
            return
        }
        $state.Text = "$($s.Model)   (firmware $($s.Firmware))`r`n" + "Power: $($s.Power)    Last preset: $(if ($s.Preset) { $s.Preset } else { '-' })" + $(if ($null -ne $s.AutoFraming) { "    Auto framing: $(if ($s.AutoFraming) { 'On' } else { 'Off' })" })
        $ui.Preset = $s.Preset; & $showPreset
        $ui.AutoFraming = $s.AutoFraming
        $framing.Enabled = ($null -ne $s.AutoFraming)
        $framing.Text = if ($null -eq $s.AutoFraming) { 'Auto Framing (not on this model)' } elseif ($s.AutoFraming) { 'Auto Framing: On' } else { 'Auto Framing: Off' }
    }
    $refreshButton = New-Object System.Windows.Forms.Button
    $refreshButton.Text = 'Refresh Status'; $refreshButton.Location = New-Object System.Drawing.Point(260, 550); $refreshButton.Size = New-Object System.Drawing.Size(104, 28)
    $refreshButton.Add_Click({ $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor; & $refresh; $dialog.Cursor = [System.Windows.Forms.Cursors]::Default })
    $dialog.Controls.Add($refreshButton)

    $dialog.Add_Shown({ $dialog.Refresh(); & $refresh })
    $dialog.Add_FormClosing({ & $stopMove })
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $dialog.Dispose()
    $session.Client.Close()
}

# For the main tool's scan: Model and Firmware from the VISCA version inquiry, or $null when the
# address does not answer VISCA over IP.
function Get-SonyPtzInfo {
    param([string]$Address, [int]$TimeoutMs = 700)
    $session = $null
    try {
        $session = New-SonyPtzSession -Address $Address -TimeoutMs $TimeoutMs
        $answer = Send-SonyPtz -Session $session -Visca ([byte[]](0x81, 0x09, 0x00, 0x02, 0xFF)) -Inquiry
        if ($answer.Ok -and $answer.Data.Length -ge 9) {
            $info = ConvertFrom-SonyPtzVersion -Data $answer.Data
            return [pscustomobject]@{ Model = $info.Model; Firmware = $info.Firmware; Note = '' }
        }
        # No VISCA answer: a Sony camera's web page still says what it is. Anything else is not one.
        $text = ''
        try {
            $request = [System.Net.WebRequest]::Create("http://$Address/")
            $request.Timeout = 2000; $request.Proxy = $null
            $response = $request.GetResponse()
            $reader = New-Object System.IO.StreamReader($response.GetResponseStream()); $text = $reader.ReadToEnd(); $reader.Close(); $response.Close()
        } catch { }
        if ($text -notmatch '<title>\s*Sony Network Camera\s*</title>') { return $null }
        $note = if (Reset-SonyPtzSequence -Session $session) { $SonyPtzViscaOff } else { 'Sony camera web page found, but no answer on UDP 52381. Check that VISCA over IP is on (DIP switch 3 on an SRG-A40/A12).' }
        [pscustomobject]@{ Model = ''; Firmware = ''; Note = $note }
    }
    catch { $null }
    finally { if ($session) { $session.Client.Close() } }
}
