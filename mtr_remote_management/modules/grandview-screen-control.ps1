<#
    grandview-screen-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): Up / Down / Stop / Status for a
    Grandview projection screen with the built-in network controller (web page on TCP 80).
    The same requests its own web page makes:

      GET /GetDevInfoList.js    the controller's name, version, network settings and status
      GET /Close.js?a=100       screen up (Grandview calls a rolled-up screen "closed")
      GET /Open.js?a=100        screen down
      GET /Stop.js?a=100        stop
      Each answers with JSON; the move requests answer {"status":"..."}.
      Status is one of Opening, Closing, Opened, Closed, Stop.

    The password the web page asks for is only checked by the page itself; the requests above
    are answered without one, so this window never asks for a password.
    One controller can list several screens; this module drives the one at the address given.
#>

$GrandviewModuleVersion = '2026.11.16-001'

$GrandviewStates = @{
    'Opening' = 'Moving down'; 'Closing' = 'Moving up'
    'Opened'  = 'Down';        'Closed'  = 'Up'
    'Stop'    = 'Stopped'
}

# One GET to the controller. Returns the parsed JSON, or $null when it did not answer with any.
function Invoke-GrandviewRequest {
    param([string]$Address, [string]$Path, [int]$TimeoutMs = 2500)
    try {
        $request = [System.Net.WebRequest]::Create("http://$Address/$Path")
        $request.Timeout = $TimeoutMs; $request.Proxy = $null
        $response = $request.GetResponse()
        $reader = New-Object System.IO.StreamReader($response.GetResponseStream()); $text = $reader.ReadToEnd(); $reader.Close(); $response.Close()
        $text | ConvertFrom-Json
    } catch { $null }
}

# For the main tool's scan and for this window: Name, Firmware and Status of the screen at the
# address. $null when the address is not a Grandview controller.
function Get-GrandviewInfo {
    param([string]$Address, [int]$TimeoutMs = 2500)
    $list = Invoke-GrandviewRequest -Address $Address -Path 'GetDevInfoList.js' -TimeoutMs $TimeoutMs
    if (-not $list -or -not $list.PSObject.Properties['devInfo']) { return $null }
    $me = @($list.devInfo | Where-Object { $_.ip -eq $list.currentIp -or $_.ip -eq $Address }) | Select-Object -First 1
    if (-not $me) { $me = @($list.devInfo) | Select-Object -First 1 }
    if (-not $me) { return $null }
    [pscustomobject]@{ Name = "$($me.name)"; Firmware = "$($me.ver)"; Status = "$($me.status)"; Screens = @($list.devInfo).Count }
}

# A status word from the controller as text, for example "Down (Opened)".
function Get-GrandviewStateText {
    param([string]$Status)
    if (-not $Status) { return 'no answer' }
    if ($GrandviewStates.ContainsKey($Status)) { "$($GrandviewStates[$Status]) ($Status)" } else { $Status }
}

function Show-GrandviewControl {
    param([string]$Address, [string]$Name, $Owner)

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "Screen Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(360, 258)

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = "$Name   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(328, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $GrandviewModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(328, 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 50)
    $state.Size      = New-Object System.Drawing.Size(328, 16)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.Text      = 'Reading status...'

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 118)
    $log.Size       = New-Object System.Drawing.Size(328, 124)
    $dialog.Controls.AddRange(@($title, $versionLine, $state, $log))

    $readState = {
        $info = Get-GrandviewInfo -Address $Address
        $state.Text = 'Screen: ' + $(if ($info) { Get-GrandviewStateText -Status $info.Status } else { 'no answer from the controller' })
    }

    $defs = @(@('Up', 'Close.js?a=100'), @('Down', 'Open.js?a=100'), @('Stop', 'Stop.js?a=100'), @('Status', $null))
    for ($i = 0; $i -lt $defs.Count; $i++) {
        $button          = New-Object System.Windows.Forms.Button
        $button.Text     = $defs[$i][0]
        $button.Size     = New-Object System.Drawing.Size(76, 28)
        $button.Location = New-Object System.Drawing.Point((16 + 84 * $i), 80)
        $button.Tag      = $defs[$i]
        $button.Add_Click({
            param($sender, $e)
            $d = $sender.Tag
            if ($d[1]) {
                $reply = Invoke-GrandviewRequest -Address $Address -Path $d[1]
                $result = if ($reply -and $reply.PSObject.Properties['status']) { Get-GrandviewStateText -Status "$($reply.status)" } else { 'ERROR: no answer' }
                $log.AppendText(('{0}  {1,-7} {2}' -f (Get-Date).ToString('HH:mm:ss'), $d[0], $result) + "`r`n")
                if ($reply -and $reply.PSObject.Properties['status']) { $state.Text = "Screen: $result" }
            }
            else {
                & $readState
                $log.AppendText(('{0}  {1,-7} {2}' -f (Get-Date).ToString('HH:mm:ss'), 'Status', $state.Text) + "`r`n")
            }
        })
        $dialog.Controls.Add($button)
    }

    # Follows the screen while the window is open.
    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 3000
    $poll.Add_Tick({ & $readState })
    $dialog.Add_Shown({ & $readState; $poll.Start() })
    $dialog.Add_FormClosed({ $poll.Stop() })
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $dialog.Dispose()
}
