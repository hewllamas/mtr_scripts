<#
    epson-projector-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): a small remote for an Epson
    projector through its built-in Web Control (TCP 80): power, source, AV mute and status.

    Why not PJLink: these Epson projectors answer on port 80 as "Epson Web Control" (the Server
    header is SEIKO EPSON CORPORATION) and often have PJLink (4352) turned off, so the tool talks
    to Epson's own Web Control instead. Web Control carries the same ESC/VP21 command set used over
    a serial lead or ESC/VP.net:

      PWR ON / PWR OFF     power            PWR?     00 standby, 01 on, 02 warming, 03 cooling
      SOURCE <hex>         input select     SOURCE?  the current input's code (30 = HDMI1, ...)
      MUTE ON / MUTE OFF   AV mute          MUTE?    ON / OFF
      LAMP?  light hours   SNO?  serial     ERR?     0 = no error, otherwise an Epson error number

    How the commands travel: a GET to /cgi-bin/json_query?jsoncallback=<command>, which returns the
    answer as a tiny JSON reply. The projector protects Web Control with HTTP Digest (realm
    "Web Control"); the fixed Web Control user is EPSONWEB. Passwords are tried in the order given
    (documented one first, then the defaults); the window asks for one only when every one of them
    is refused, and keeps the one that works.

    Standby note: a command only works when the projector's Standby Mode is "Communication On".
    With it off, Web Control answers while the projector is on but not while it is in standby.
#>

$EpsonModuleVersion = '2026.11.16-001'

# The fixed Web Control user name on an Epson projector. The password is what varies.
$EpsonWebUser = 'EPSONWEB'

# Common Epson source codes. The projector reports the current one with SOURCE?; the exact set
# varies by model, so SOURCE? is always shown and this list is just the usual buttons.
$EpsonSources = [ordered]@{
    'HDMI1'           = '30'
    'HDMI2'           = 'A0'
    'HDMI3'           = 'C0'
    'Computer / VGA'  = '11'
    'Video'           = '41'
    'USB'             = '52'
    'LAN'             = '53'
    'Screen Mirror'   = '57'
}

# Runs one ESC/VP21 command over Web Control. Returns an object:
#   Code  = HTTP status (200 ok, 401 password refused, 0 = no connection)
#   Value = the answer after '=' (e.g. PWR=01 -> '01'), or '' when there is none
#   Body  = the raw reply, for the log
function Invoke-EpsonCommand {
    param([string]$Address, [string]$Password, [string]$Command, [int]$TimeoutMs = 5000)
    try {
        $uri = "http://$Address/cgi-bin/json_query?jsoncallback=" + [uri]::EscapeDataString($Command)
        $request = [System.Net.HttpWebRequest]::Create($uri)
        $request.Timeout = $TimeoutMs
        $request.Proxy   = $null
        $request.Referer = "http://$Address/cgi-bin/webconf"
        $cache = New-Object System.Net.CredentialCache
        $cache.Add((New-Object System.Uri("http://$Address/")), 'Digest', (New-Object System.Net.NetworkCredential($EpsonWebUser, $Password)))
        $request.Credentials = $cache
        $response = $request.GetResponse()
        $body = (New-Object System.IO.StreamReader($response.GetResponseStream())).ReadToEnd()
        $code = [int]$response.StatusCode
        $response.Close()
        $value = ''
        if     ($body -match '=\s*([^"\r\n\)\}]+)')         { $value = $Matches[1].Trim() }
        elseif ($body -match '"[^"]*"\s*:\s*"([^"]*)"')      { $value = $Matches[1].Trim() }
        [pscustomobject]@{ Code = $code; Value = $value; Body = ($body -replace '\s+', ' ').Trim() }
    }
    catch [System.Net.WebException] {
        $response = $_.Exception.Response
        [pscustomobject]@{ Code = $(if ($response) { [int]$response.StatusCode } else { 0 }); Value = ''; Body = ($_.Exception.Message -split "`n")[0].Trim() }
    }
    catch {
        [pscustomobject]@{ Code = 0; Value = ''; Body = ($_.Exception.Message -split "`n")[0].Trim() }
    }
}

# Small masked password box. Returns the text, or $null when cancelled.
function Read-EpsonPassword {
    param([string]$Name, $Owner)
    $ask = New-Object System.Windows.Forms.Form
    $ask.Text = 'Projector password'
    $ask.StartPosition = 'CenterParent'; $ask.FormBorderStyle = 'FixedDialog'; $ask.MaximizeBox = $false; $ask.MinimizeBox = $false
    $ask.ClientSize = New-Object System.Drawing.Size(320, 112)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = "The documented and default passwords were refused.`nWeb Control password for ${Name}:"
    $label.Location = New-Object System.Drawing.Point(12, 10); $label.Size = New-Object System.Drawing.Size(296, 32)
    $box = New-Object System.Windows.Forms.TextBox
    $box.UseSystemPasswordChar = $true
    $box.Location = New-Object System.Drawing.Point(12, 46); $box.Size = New-Object System.Drawing.Size(296, 22)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'; $ok.DialogResult = 'OK'; $ok.Location = New-Object System.Drawing.Point(152, 78); $ok.Size = New-Object System.Drawing.Size(75, 24)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.DialogResult = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(233, 78); $cancel.Size = New-Object System.Drawing.Size(75, 24)
    $ask.Controls.AddRange(@($label, $box, $ok, $cancel))
    $ask.AcceptButton = $ok; $ask.CancelButton = $cancel
    $result = if ($Owner) { $ask.ShowDialog($Owner) } else { $ask.ShowDialog() }
    $text = $box.Text
    $ask.Dispose()
    if ($result -eq 'OK') { $text } else { $null }
}

function Show-EpsonControl {
    param([string]$Address, [string]$Name, [string[]]$Passwords = @(''), $Owner)

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "Projector Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(360, 330)

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = "$Name   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(328, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 32)
    $state.Size      = New-Object System.Drawing.Size(328, 32)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.Text      = 'Reading status...'

    $inputs               = New-Object System.Windows.Forms.ComboBox
    $inputs.DropDownStyle = 'DropDownList'
    $inputs.Location      = New-Object System.Drawing.Point(16, 143)
    $inputs.Size          = New-Object System.Drawing.Size(216, 24)
    foreach ($key in $EpsonSources.Keys) { [void]$inputs.Items.Add($key) }

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 182)
    $log.Size       = New-Object System.Drawing.Size(328, 132)
    $dialog.Controls.AddRange(@($title, $state, $inputs, $log))

    $script:EpsonPassword = $null    # the password that worked, once one has

    # Runs a command with the working password; on first use (or a refusal) walks the candidates, then asks.
    $run = {
        param([string]$Command)
        if ($null -ne $script:EpsonPassword) {
            $answer = Invoke-EpsonCommand -Address $Address -Password $script:EpsonPassword -Command $Command
            if ($answer.Code -ne 401) { return $answer }
        }
        foreach ($candidate in $Passwords) {
            $answer = Invoke-EpsonCommand -Address $Address -Password $candidate -Command $Command
            if ($answer.Code -ne 401) { if ($answer.Code -eq 200) { $script:EpsonPassword = $candidate }; return $answer }
        }
        while ($true) {
            $typed = Read-EpsonPassword -Name $Name -Owner $dialog
            if ($null -eq $typed) { return [pscustomobject]@{ Code = 0; Value = ''; Body = 'password prompt cancelled' } }
            $answer = Invoke-EpsonCommand -Address $Address -Password $typed -Command $Command
            if ($answer.Code -ne 401) { if ($answer.Code -eq 200) { $script:EpsonPassword = $typed }; return $answer }
        }
    }

    $refresh = {
        $power = & $run 'PWR?'
        if ($power.Code -eq 0) { $state.Text = "No answer from Web Control: $($power.Body)"; return }
        if ($power.Code -eq 401) { $state.Text = 'Password refused.'; return }
        $src  = & $run 'SOURCE?'
        $mute = & $run 'MUTE?'
        $lamp = & $run 'LAMP?'
        $err  = & $run 'ERR?'
        $powerText = switch ($power.Value) { '00' { 'Off (standby)' } '01' { 'On' } '02' { 'Warming up' } '03' { 'Cooling down' } default { "code $($power.Value)" } }
        $srcName = $null
        foreach ($key in $EpsonSources.Keys) { if ($EpsonSources[$key] -eq $src.Value) { $srcName = $key; break } }
        $srcText = if ($srcName) { "$srcName ($($src.Value))" } elseif ($src.Value) { $src.Value } else { '-' }
        $muteText = switch ($mute.Value) { 'ON' { 'on' } 'OFF' { 'off' } default { '-' } }
        $hours = if ($lamp.Value -match '(\d+)') { $Matches[1] } else { '-' }
        $errText = if ($err.Value -eq '00' -or $err.Value -eq '0') { 'none' } elseif ($err.Value) { $err.Value } else { '-' }
        $state.Text = "Power: $powerText    Source: $srcText    AV mute: $muteText`nLight source hours: $hours    Error: $errText"
    }

    $defs = @(
        @('Power On', 'PWR ON'), @('Power Off', 'PWR OFF'), @('Refresh', $null),
        @('AV Mute On', 'MUTE ON'), @('AV Mute Off', 'MUTE OFF'), $null
    )
    $click = {
        param($sender, $e)
        $d = $sender.Tag
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $command = if ($d[0] -eq 'Set Source') { if ($inputs.SelectedIndex -lt 0) { $null } else { 'SOURCE ' + $EpsonSources[[string]$inputs.SelectedItem] } } else { $d[1] }
        if ($command) {
            $answer = & $run $command
            $outcome = switch ($answer.Code) { 200 { if ($answer.Value) { $answer.Value } else { 'OK' } } 401 { 'password refused' } 0 { $answer.Body } default { "HTTP $($answer.Code)" } }
            $log.AppendText(('{0}  {1,-12} {2}' -f (Get-Date).ToString('HH:mm:ss'), $d[0], $outcome) + "`r`n")
            Start-Sleep -Milliseconds 600
        }
        & $refresh
        $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
    }
    for ($i = 0; $i -lt $defs.Count; $i++) {
        if (-not $defs[$i]) { continue }
        $button          = New-Object System.Windows.Forms.Button
        $button.Text     = $defs[$i][0]
        $button.Size     = New-Object System.Drawing.Size(104, 28)
        $button.Location = New-Object System.Drawing.Point((16 + 112 * ($i % 3)), (76 + 33 * [math]::Floor($i / 3)))
        $button.Tag      = $defs[$i]
        $button.Add_Click($click)
        $dialog.Controls.Add($button)
    }
    $setInput          = New-Object System.Windows.Forms.Button
    $setInput.Text     = 'Set Source'
    $setInput.Size     = New-Object System.Drawing.Size(104, 28)
    $setInput.Location = New-Object System.Drawing.Point(240, 141)
    $setInput.Tag      = @('Set Source', $null)
    $setInput.Add_Click($click)
    $dialog.Controls.Add($setInput)

    $dialog.Add_Shown({ & $refresh })

    # Version line under the heading, like the main window; everything below it moves down to make room.
    foreach ($control in @($dialog.Controls)) { if ($control.Top -ge 30) { $control.Top += 18 } }
    $dialog.ClientSize = New-Object System.Drawing.Size($dialog.ClientSize.Width, ($dialog.ClientSize.Height + 18))
    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $EpsonModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(($dialog.ClientSize.Width - 32), 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $dialog.Controls.Add($versionLine)
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $dialog.Dispose()
}

# For the main tool's scan: is this an Epson projector with Web Control? Reads the home page with no
# sign-in (the Server header and page title are enough). Returns Model and Serial from the title
# (e.g. "EB1900B ( XA3D3600018 ) Epson Web Control"), or $null when it is not an Epson Web Control.
function Get-EpsonInfo {
    param([string]$Address, [int]$TimeoutMs = 2500)
    try {
        $request = [System.Net.HttpWebRequest]::Create("http://$Address/")
        $request.Timeout = $TimeoutMs; $request.Proxy = $null; $request.AllowAutoRedirect = $true
        $response = $request.GetResponse()
        $server = "$($response.Headers['Server'])"
        $body = (New-Object System.IO.StreamReader($response.GetResponseStream())).ReadToEnd()
        $response.Close()
        if ($server -notmatch 'EPSON' -and $body -notmatch 'Epson Web Control') { return $null }
        $title = if ($body -match '(?is)<title>(.*?)</title>') { [regex]::Replace($Matches[1], '&#(\d+);', { param($m) [string][char][int]$m.Groups[1].Value }) -replace '\s+', ' ' } else { '' }
        $model = ''; $serial = ''
        if ($title -match '^\s*(\S+)\s*\(\s*([^)]+?)\s*\)') { $model = $Matches[1].Trim(); $serial = $Matches[2].Trim() }
        [pscustomobject]@{ Model = $model; Serial = $serial }
    }
    catch { $null }
}
