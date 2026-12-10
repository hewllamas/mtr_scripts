<#
    sony-tv-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): a small remote control for a
    Sony BRAVIA display over Simple IP Control (TCP 20060, fixed 24-byte messages).
    Protocol reference: https://pro-bravia.sony.net/remote-display-control/simple-ip-control/

    A message is  *S <type> <4-letter command> <16-character parameter> <LF>
      type C = control, E = enquiry, A = answer, N = notify (sent by the display unasked)
      answer parameter 0000000000000000 = success, FFFFFFFFFFFFFFFF = error

    The display must have Simple IP control switched on:
      Settings > Network & Internet > Home network > IP control > Simple IP control
#>

$SonyTvModuleVersion = '2026.11.13-001'

# Sends one message and returns the display's answer parameter (16 characters),
# or a string starting with ERROR.
function Send-SonyCommand {
    param([string]$Address, [ValidateSet('C', 'E')][string]$Type, [string]$Command, [string]$Parameter = '################', [int]$TimeoutMs = 2500)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $client.BeginConnect($Address, 20060, $null, $null)
        if (-not ($wait.AsyncWaitHandle.WaitOne($TimeoutMs) -and $client.Connected)) { return 'ERROR: no connection on port 20060' }
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $bytes = [System.Text.Encoding]::ASCII.GetBytes("*S$Type$Command$Parameter`n")
        $stream.Write($bytes, 0, $bytes.Length)
        # Answers and notifies share the connection: read 24-byte messages until the answer to this command.
        $buffer = New-Object byte[] 24
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        while ((Get-Date) -lt $deadline) {
            $got = 0
            while ($got -lt 24) {
                $n = $stream.Read($buffer, $got, 24 - $got)
                if ($n -le 0) { return 'ERROR: the display closed the connection' }
                $got += $n
            }
            $message = [System.Text.Encoding]::ASCII.GetString($buffer, 0, 23)
            if ($message.Substring(0, 7) -eq "*SA$Command") { return $message.Substring(7, 16) }
        }
        'ERROR: no answer'
    }
    catch { 'ERROR: ' + ($_.Exception.Message -split "`n")[0].Trim() }
    finally { $client.Close() }
}

# Reads power, input, volume and mute. Returns one line of text.
function Get-SonyStatusText {
    param([string]$Address)
    $power = Send-SonyCommand -Address $Address -Type E -Command POWR
    if ($power -like 'ERROR*') { return $power }
    $powerText = if ($power -eq '0000000000000001') { 'On' } elseif ($power -eq '0000000000000000') { 'Off (standby)' } else { $power }
    $inputAnswer = Send-SonyCommand -Address $Address -Type E -Command INPT
    $kinds = @{ '1' = 'HDMI'; '3' = 'Composite'; '4' = 'Component'; '5' = 'Screen mirroring' }
    $inputText = if ($inputAnswer -match '^0{7}(\d)0{4}(\d{4})$' -and $kinds[$Matches[1]]) { '{0} {1}' -f $kinds[$Matches[1]], [int]$Matches[2] } else { '-' }
    $volume = Send-SonyCommand -Address $Address -Type E -Command VOLU
    $volumeText = if ($volume -match '^\d{16}$') { [string][int64]$volume } else { '-' }
    $mute = Send-SonyCommand -Address $Address -Type E -Command AMUT
    $muteText = if ($mute -eq '0000000000000001') { ' (muted)' } else { '' }
    "Power: $powerText    Input: $inputText    Volume: $volumeText$muteText"
}

function Show-SonyTvControl {
    param([string]$Address, [string]$Name, $Owner)

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "TV Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(360, 555)

    # Header: the name, centred on its own, then the status line. Refresh Status sits under the log, bottom right.
    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = "$Name   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(328, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $title.AutoEllipsis = $true

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 34)
    $state.Size      = New-Object System.Drawing.Size(328, 16)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.Text      = 'Reading status...'

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 399)
    $log.Size       = New-Object System.Drawing.Size(328, 110)

    $dialog.Controls.AddRange(@($title, $state, $log))

    # Each button: label, x, y, width, message type, command, parameter (no type = refresh only).
    # Layout, top to bottom: power centred; Input then the sources down the left, channel in the
    # middle, volume with Mute between down the right; a one-button gap; the keypad with Return
    # and Menu in its top corners and Home bottom left.
    $ircc = { param($code) '{0:D16}' -f $code }
    $left = 16; $middle = 128; $right = 240; $w = 104
    $row = { param($n) 95 + 33 * $n }
    $buttons = @(
        , @('Refresh Status', $right, 517, $w, $null, $null, $null)
        , @('Display On',  72,      62,         $w, 'C', 'POWR', '0000000000000001')
        , @('Display Off', 184,     62,         $w, 'C', 'POWR', '0000000000000000')
        , @('HDMI 1',    $left,   (& $row 1), $w, 'C', 'INPT', '0000000100000001')
        , @('HDMI 2',    $left,   (& $row 2), $w, 'C', 'INPT', '0000000100000002')
        , @('HDMI 3',    $left,   (& $row 3), $w, 'C', 'INPT', '0000000100000003')
        , @('HDMI 4',    $left,   (& $row 4), $w, 'C', 'INPT', '0000000100000004')
        , @('Input',     $left,   (& $row 0), $w, 'C', 'IRCC', (& $ircc 101))
        , @('Volume +',  $right,  (& $row 0), $w, 'C', 'IRCC', (& $ircc 30))
        , @('Volume -',  $right,  (& $row 2), $w, 'C', 'IRCC', (& $ircc 31))
        , @('Mute',      $right,  (& $row 1), $w, 'C', 'IRCC', (& $ircc 32))
        , @('Channel +', $middle, (& $row 0), $w, 'C', 'IRCC', (& $ircc 33))
        , @('Channel -', $middle, (& $row 2), $w, 'C', 'IRCC', (& $ircc 34))
        , @('Return',    $left,   (& $row 6), $w, 'C', 'IRCC', (& $ircc 8))
        , @('Up',        $middle, (& $row 6), $w, 'C', 'IRCC', (& $ircc 9))
        , @('Menu',      $right,  (& $row 6), $w, 'C', 'IRCC', (& $ircc 7))      # the remote's Options key
        , @('Home',      $left,   (& $row 8), $w, 'C', 'IRCC', (& $ircc 6))
        , @('Left',      $left,   (& $row 7), $w, 'C', 'IRCC', (& $ircc 12))
        , @('OK',        $middle, (& $row 7), $w, 'C', 'IRCC', (& $ircc 13))
        , @('Right',     $right,  (& $row 7), $w, 'C', 'IRCC', (& $ircc 11))
        , @('Down',      $middle, (& $row 8), $w, 'C', 'IRCC', (& $ircc 10))
    )
    $refresh = { $state.Text = Get-SonyStatusText -Address $Address }
    foreach ($def in $buttons) {
        $button          = New-Object System.Windows.Forms.Button
        $button.Text     = $def[0]
        $button.Size     = New-Object System.Drawing.Size($def[3], $(28))
        $button.Location = New-Object System.Drawing.Point($def[1], $def[2])
        $button.Tag      = $def
        $button.Add_Click({
            param($sender, $e)
            $d = $sender.Tag
            $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
            if ($d[4]) {
                $answer = Send-SonyCommand -Address $Address -Type $d[4] -Command $d[5] -Parameter $d[6]
                $result = if ($answer -eq '0000000000000000') { 'OK' } elseif ($answer -eq 'FFFFFFFFFFFFFFFF') { 'the display answered Error' } elseif ($answer -eq 'NNNNNNNNNNNNNNNN') { 'not found on this display' } else { $answer }
                $log.AppendText(('{0}  {1,-12} {2}' -f (Get-Date).ToString('HH:mm:ss'), $d[0], $result) + "`r`n")
                Start-Sleep -Milliseconds 400
                # Seen on a BRAVIA sitting on its home screen: "set input" is answered OK but the picture does
                # not change. If the display is on and not on the input asked for, press the remote's HDMI key.
                if ($d[5] -eq 'INPT' -and $answer -eq '0000000000000000') {
                    Start-Sleep -Milliseconds 1200
                    $now = Send-SonyCommand -Address $Address -Type E -Command INPT
                    if ($now -ne $d[6] -and (Send-SonyCommand -Address $Address -Type E -Command POWR) -eq '0000000000000001') {
                        $key = 123 + [int]$d[6].Substring(12)
                        $again = Send-SonyCommand -Address $Address -Type C -Command IRCC -Parameter ('{0:D16}' -f $key)
                        $log.AppendText(('{0}  {1,-12} {2}' -f (Get-Date).ToString('HH:mm:ss'), $d[0], "not on that input yet, sent the remote's HDMI key: " + $(if ($again -eq '0000000000000000') { 'OK' } else { $again })) + "`r`n")
                        Start-Sleep -Milliseconds 1500
                    }
                }
            }
            $state.Text = Get-SonyStatusText -Address $Address
            $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
        })
        $dialog.Controls.Add($button)
    }

    $dialog.Add_Shown($refresh)
    # Version line under the heading, like the main window; everything below it moves down to make room.
    foreach ($control in @($dialog.Controls)) { if ($control.Top -ge 30) { $control.Top += 18 } }
    $dialog.ClientSize = New-Object System.Drawing.Size($dialog.ClientSize.Width, ($dialog.ClientSize.Height + 18))
    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $SonyTvModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(($dialog.ClientSize.Width - 32), 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $dialog.Controls.Add($versionLine)
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $dialog.Dispose()
}

# For the main tool's scan: Model from the display's REST interface (getInterfaceInformation needs
# no key) and Mac from Simple IP. Serial and firmware need the display's pre-shared key, so they
# are not read. Each value is '' when it could not be read.
function Get-SonyDisplayInfo {
    param([string]$Address, [int]$TimeoutMs = 2500)
    $info = [pscustomobject]@{ Model = ''; Mac = '' }
    $mac = Send-SonyCommand -Address $Address -Type E -Command MADR -Parameter 'eth0############' -TimeoutMs $TimeoutMs
    if ($mac -match '^([0-9A-Fa-f]{12})') { $info.Mac = (($Matches[1].ToUpper() -split '(..)' | Where-Object { $_ }) -join ':') }
    try {
        $request = [System.Net.WebRequest]::Create("http://$Address/sony/system")
        $request.Method = 'POST'; $request.ContentType = 'application/json'; $request.Timeout = $TimeoutMs; $request.Proxy = $null
        $body = [System.Text.Encoding]::ASCII.GetBytes('{"method":"getInterfaceInformation","params":[],"id":1,"version":"1.0"}')
        $stream = $request.GetRequestStream(); $stream.Write($body, 0, $body.Length); $stream.Close()
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream()); $text = $reader.ReadToEnd(); $reader.Close(); $response.Close()
        $info.Model = "$((($text | ConvertFrom-Json).result | Select-Object -First 1).modelName)"
    } catch { }
    $info
}
