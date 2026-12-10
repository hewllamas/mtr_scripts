<#
    pjlink-projector-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): a small remote for a projector
    that speaks PJLink class 1 (TCP 4352): power, input, shutter (AV mute) and status.

    PJLink in short: the projector greets with "PJLINK 0" (no password) or "PJLINK 1 <random>".
    With a password, the first command is prefixed with MD5(<random><password>) in hex.
    Commands are %1<CMD> <value> + CR, queries %1<CMD> ? + CR; answers are %1<CMD>=<value>.
    "PJLINK ERRA" means the password was refused.

      POWR 1 / 0   power on / off      POWR ?  0 standby, 1 on, 2 cooling, 3 warming up
      INPT <nn>    select input        INST ?  the inputs this projector has
      AVMT 31 / 30 shutter on / off    ERST ?  fan, lamp, temperature, cover, filter, other
      LAMP ?       light source hours  NAME ? / INF1 ? / INF2 ?  name, maker, model

    Passwords are tried in the order given (documented one first, then defaults). The window
    asks for one only when every one of them is refused, and keeps the one that works.
#>

$PjLinkModuleVersion = '2026.11.13-002'

# Runs the commands on one connection. Returns the answers in order (text after "="),
# 'ERRA' alone when the password is refused, or a string starting with ERROR.
function Invoke-PjLink {
    param([string]$Address, [string]$Password, [string[]]$Commands, [int]$TimeoutMs = 3000, [int]$Class = 1)      # -Class 2 for the class 2 queries (SNUM, SVER, ...)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $client.BeginConnect($Address, 4352, $null, $null)
        if (-not ($wait.AsyncWaitHandle.WaitOne($TimeoutMs) -and $client.Connected)) { return 'ERROR: no connection on port 4352' }
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $readLine = {
            $sb = New-Object System.Text.StringBuilder
            while ($true) { $b = $stream.ReadByte(); if ($b -lt 0 -or $b -eq 13) { break }; [void]$sb.Append([char]$b) }
            $sb.ToString()
        }
        $greeting = & $readLine
        $prefix = ''
        if ($greeting -match '^PJLINK 1 (\S+)') {
            $md5 = [System.Security.Cryptography.MD5]::Create()
            $prefix = -join ($md5.ComputeHash([System.Text.Encoding]::ASCII.GetBytes($Matches[1] + $Password)) | ForEach-Object { $_.ToString('x2') })
            $md5.Dispose()
        }
        elseif ($greeting -notmatch '^PJLINK 0') { return "ERROR: unexpected greeting '$greeting'" }
        foreach ($command in $Commands) {
            $bytes = [System.Text.Encoding]::ASCII.GetBytes("$prefix%$Class$command`r")
            $stream.Write($bytes, 0, $bytes.Length)
            $prefix = ''
            $answer = & $readLine
            if ($answer -match 'ERRA') { return 'ERRA' }
            if ($answer -match '=(.*)$') { $Matches[1] } else { $answer }
        }
    }
    catch { 'ERROR: ' + ($_.Exception.Message -split "`n")[0].Trim() }
    finally { $client.Close() }
}

function ConvertFrom-PjLinkInput {
    param([string]$Code)
    $kinds = @{ '1' = 'RGB'; '2' = 'Video'; '3' = 'Digital'; '4' = 'Storage'; '5' = 'Network' }
    if ($Code -match '^([1-5])(\w)$') { '{0} {1}' -f $kinds[$Matches[1]], $Matches[2] } else { $Code }
}

function ConvertFrom-PjLinkAnswer {
    param([string]$Answer)
    switch ($Answer) { 'OK' { 'OK' } 'ERR1' { 'not supported by this projector' } 'ERR2' { 'value out of range' } 'ERR3' { 'not available right now (standby or busy)' } 'ERR4' { 'projector fault' } default { $Answer } }
}

# Small masked password box. Returns the text, or $null when cancelled.
function Read-PjLinkPassword {
    param([string]$Name, $Owner)
    $ask = New-Object System.Windows.Forms.Form
    $ask.Text = 'Projector password'
    $ask.StartPosition = 'CenterParent'; $ask.FormBorderStyle = 'FixedDialog'; $ask.MaximizeBox = $false; $ask.MinimizeBox = $false
    $ask.ClientSize = New-Object System.Drawing.Size(320, 112)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = "The documented and default passwords were refused.`nPJLink password for ${Name}:"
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

function Show-PjLinkControl {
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

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 182)
    $log.Size       = New-Object System.Drawing.Size(328, 132)
    $dialog.Controls.AddRange(@($title, $state, $inputs, $log))

    $script:PjLinkPassword   = $null    # the password that worked, once one has
    $script:PjLinkInputCodes = @()

    # Runs commands with the working password; on first use (or a refusal) walks the candidates, then asks.
    $run = {
        param([string[]]$Commands)
        if ($null -ne $script:PjLinkPassword) {
            $answers = @(Invoke-PjLink -Address $Address -Password $script:PjLinkPassword -Commands $Commands)
            if ($answers[0] -ne 'ERRA') { return $answers }
        }
        foreach ($candidate in $Passwords) {
            $answers = @(Invoke-PjLink -Address $Address -Password $candidate -Commands $Commands)
            if ($answers[0] -ne 'ERRA') { $script:PjLinkPassword = $candidate; return $answers }
        }
        while ($true) {
            $typed = Read-PjLinkPassword -Name $Name -Owner $dialog
            if ($null -eq $typed) { return @('ERROR: password refused') }
            $answers = @(Invoke-PjLink -Address $Address -Password $typed -Commands $Commands)
            if ($answers[0] -ne 'ERRA') { $script:PjLinkPassword = $typed; return $answers }
        }
    }

    $refresh = {
        $a = @(& $run @('POWR ?', 'INPT ?', 'AVMT ?', 'LAMP ?', 'ERST ?'))
        if ($a[0] -like 'ERROR*') { $state.Text = $a[0]; return }
        $power = switch ($a[0]) { '0' { 'Off (standby)' } '1' { 'On' } '2' { 'Cooling down' } '3' { 'Warming up' } default { $a[0] } }
        $inputText = if ($a[1] -match '^ERR') { '-' } else { ConvertFrom-PjLinkInput $a[1] }
        $shutter = switch ($a[2]) { '31' { 'closed' } '30' { 'open' } '11' { 'video muted' } '21' { 'audio muted' } default { '-' } }
        $hours = if ($a[3] -match '^(\d+)') { $Matches[1] } else { '-' }
        $errors = if ($a[4] -match '^[0-2]{6}$') { if ($a[4] -eq '000000') { 'none' } else { $a[4] } } else { '-' }
        $state.Text = "Power: $power    Input: $inputText    Shutter: $shutter`nLight source hours: $hours    Errors: $errors"
    }

    $defs = @(
        @('Power On', 'POWR 1'), @('Power Off', 'POWR 0'), @('Refresh', $null),
        @('Shutter Close', 'AVMT 31'), @('Shutter Open', 'AVMT 30'), $null
    )
    $click = {
        param($sender, $e)
        $d = $sender.Tag
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $command = if ($d[0] -eq 'Set Input') { if ($inputs.SelectedIndex -lt 0) { $null } else { 'INPT ' + $script:PjLinkInputCodes[$inputs.SelectedIndex] } } else { $d[1] }
        if ($command) {
            $answer = @(& $run @($command))[0]
            $log.AppendText(('{0}  {1,-14} {2}' -f (Get-Date).ToString('HH:mm:ss'), $d[0], (ConvertFrom-PjLinkAnswer $answer)) + "`r`n")
            Start-Sleep -Milliseconds 500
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
    $setInput.Text     = 'Set Input'
    $setInput.Size     = New-Object System.Drawing.Size(104, 28)
    $setInput.Location = New-Object System.Drawing.Point(240, 141)
    $setInput.Tag      = @('Set Input', $null)
    $setInput.Add_Click($click)
    $dialog.Controls.Add($setInput)

    $dialog.Add_Shown({
        # The projector's own list of inputs fills the drop-down.
        $list = @(& $run @('INST ?'))[0]
        if ($list -like 'ERROR*') { $state.Text = $list; return }   # no connection, or the password prompt was cancelled
        if ($list -notlike 'ERR*') {
            $script:PjLinkInputCodes = @($list -split '\s+' | Where-Object { $_ })
            foreach ($code in $script:PjLinkInputCodes) { [void]$inputs.Items.Add((ConvertFrom-PjLinkInput $code)) }
        }
        & $refresh
    })
    # Version line under the heading, like the main window; everything below it moves down to make room.
    foreach ($control in @($dialog.Controls)) { if ($control.Top -ge 30) { $control.Top += 18 } }
    $dialog.ClientSize = New-Object System.Drawing.Size($dialog.ClientSize.Width, ($dialog.ClientSize.Height + 18))
    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $PjLinkModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(($dialog.ClientSize.Width - 32), 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $dialog.Controls.Add($versionLine)
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $dialog.Dispose()
}

# For the main tool's scan: what the projector says about itself. Tries each password in turn and
# returns Name, Maker, Model, Serial, Firmware and Password (the one that worked); the string
# 'REFUSED' when the projector turned every password down; $null when it did not answer.
# Serial and Firmware need a PJLink class 2 projector.
function Get-PjLinkInfo {
    param([string]$Address, [string[]]$Passwords = @(''), [int]$TimeoutMs = 2500)
    foreach ($candidate in $Passwords) {
        $a = @(Invoke-PjLink -Address $Address -Password $candidate -Commands @('NAME ?', 'INF1 ?', 'INF2 ?', 'CLSS ?') -TimeoutMs $TimeoutMs)
        if ($a[0] -eq 'ERRA') { $refused = $true; continue }
        if ("$($a[0])" -like 'ERROR*' -or $a.Count -lt 4) { return $null }
        $clean = { param($v) if ("$v" -match '^ERR\d$') { '' } else { "$v".Trim() } }
        $info = [pscustomobject]@{ Name = (& $clean $a[0]); Maker = (& $clean $a[1]); Model = (& $clean $a[2]); Serial = ''; Firmware = ''; Password = $candidate }
        if ($a[3] -eq '2') {
            $b = @(Invoke-PjLink -Address $Address -Password $candidate -Commands @('SNUM ?', 'SVER ?') -TimeoutMs $TimeoutMs -Class 2)
            if ($b.Count -ge 2 -and "$($b[0])" -notlike 'ERROR*') { $info.Serial = (& $clean $b[0]); $info.Firmware = (& $clean $b[1]) }
        }
        return $info
    }
    if ($refused) { 'REFUSED' } else { $null }
}
