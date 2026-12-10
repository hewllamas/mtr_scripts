<#
    screentechnics-screen-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): Up / Down / Stop / Status for a
    Screen Technics ElectriCinema projection screen (Connect IP, TCP 3001).
    Protocol as used by the Q-SYS plugin (ScreenTechnics-Electricinema.qplug):

      30 <module>   Up            33 <module>   Down          36 <module>   Stop
      67, 3781      state query, answered  167, <state>, ...
      Every command ends with CR. An accepted command is answered with its number + 100.

    The unit takes only two TCP clients and the room's Q-SYS Core normally holds one, so every
    command here opens a connection, sends, reads and closes again.
    A command sent while the screen is moving only stops it ("Stopped manual"): press again.
#>

$ScreenTechnicsModuleVersion = '2026.11.12-003'

$ScreenTechnicsStates = @{
    0 = 'Moving to top'; 1 = 'Moving to bottom'; 2 = 'Moving to preset 1'; 3 = 'Moving to preset 2'
    4 = 'Moving to preset top'; 5 = 'Moving to preset bottom'
    6 = 'At TOP (up)'; 7 = 'At BOTTOM (down)'; 8 = 'At preset 1'; 9 = 'At preset 2'
    10 = 'Stopped manually'; 11 = 'Error'; 13 = 'Fail - timeout'; 14 = 'Fail - current'; 15 = 'Rattle'
    16 = 'At preset top'; 17 = 'At preset bottom'
}

# Sends one command and returns the unit's reply line, or a string starting with ERROR.
function Send-ScreenTechnicsCommand {
    param([string]$Address, [string]$Command, [int]$TimeoutMs = 2500)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $client.BeginConnect($Address, 3001, $null, $null)
        if (-not ($wait.AsyncWaitHandle.WaitOne($TimeoutMs) -and $client.Connected)) { return 'ERROR: no connection on port 3001 (both of its connections may be in use)' }
        $stream = $client.GetStream()
        $stream.ReadTimeout = $TimeoutMs
        $bytes = [System.Text.Encoding]::ASCII.GetBytes("$Command`r")
        $stream.Write($bytes, 0, $bytes.Length)
        $text = ''
        $buffer = New-Object byte[] 512
        while ($text -notmatch "[\r\n]") {
            $n = $stream.Read($buffer, 0, $buffer.Length)
            if ($n -le 0) { break }
            $text += [System.Text.Encoding]::ASCII.GetString($buffer, 0, $n)
        }
        if ($text.Trim()) { ($text -split "[\r\n]+")[0].Trim() } else { 'ERROR: no answer' }
    }
    catch { 'ERROR: ' + ($_.Exception.Message -split "`n")[0].Trim() }
    finally { $client.Close() }
}

# The screen's state as text, for example "At BOTTOM (down)".
function Get-ScreenTechnicsStateText {
    param([string]$Address)
    $reply = Send-ScreenTechnicsCommand -Address $Address -Command '67, 3781'
    if ($reply -match '^\s*167\s*,\s*(\d+)') {
        $code = [int]$Matches[1]
        if ($ScreenTechnicsStates.ContainsKey($code)) { $ScreenTechnicsStates[$code] } else { "State $code" }
    }
    else { $reply }
}

function Show-ScreenTechnicsControl {
    param([string]$Address, [string]$Name, [int]$ModuleId = 1, $Owner)

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "Screen Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(360, 240)

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = "$Name   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(328, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 32)
    $state.Size      = New-Object System.Drawing.Size(328, 16)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.Text      = 'Reading status...'

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 100)
    $log.Size       = New-Object System.Drawing.Size(328, 124)
    $dialog.Controls.AddRange(@($title, $state, $log))

    $defs = @(@('Up', "30 $ModuleId"), @('Down', "33 $ModuleId"), @('Stop', "36 $ModuleId"), @('Status', $null))
    for ($i = 0; $i -lt $defs.Count; $i++) {
        $button          = New-Object System.Windows.Forms.Button
        $button.Text     = $defs[$i][0]
        $button.Size     = New-Object System.Drawing.Size(76, 28)
        $button.Location = New-Object System.Drawing.Point((16 + 84 * $i), 62)
        $button.Tag      = $defs[$i]
        $button.Add_Click({
            param($sender, $e)
            $d = $sender.Tag
            if ($d[1]) {
                $reply = Send-ScreenTechnicsCommand -Address $Address -Command $d[1]
                $number = [int](($d[1] -split ' ')[0]) + 100
                $result = if ($reply -match "^\s*$number\b") { 'OK' } else { $reply }
                $log.AppendText(('{0}  {1,-7} {2}' -f (Get-Date).ToString('HH:mm:ss'), $d[0], $result) + "`r`n")
                Start-Sleep -Milliseconds 400
            }
            $state.Text = 'Screen: ' + (Get-ScreenTechnicsStateText -Address $Address)
            if (-not $d[1]) { $log.AppendText(('{0}  {1,-7} {2}' -f (Get-Date).ToString('HH:mm:ss'), 'Status', $state.Text) + "`r`n") }
        })
        $dialog.Controls.Add($button)
    }

    # Follows the screen while the window is open.
    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 3000
    $poll.Add_Tick({ $state.Text = 'Screen: ' + (Get-ScreenTechnicsStateText -Address $Address) })
    $dialog.Add_Shown({ $state.Text = 'Screen: ' + (Get-ScreenTechnicsStateText -Address $Address); $poll.Start() })
    $dialog.Add_FormClosed({ $poll.Stop() })
    # Version line under the heading, like the main window; everything below it moves down to make room.
    foreach ($control in @($dialog.Controls)) { if ($control.Top -ge 30) { $control.Top += 18 } }
    $dialog.ClientSize = New-Object System.Drawing.Size($dialog.ClientSize.Width, ($dialog.ClientSize.Height + 18))
    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $ScreenTechnicsModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(($dialog.ClientSize.Width - 32), 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $dialog.Controls.Add($versionLine)
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $dialog.Dispose()
}
