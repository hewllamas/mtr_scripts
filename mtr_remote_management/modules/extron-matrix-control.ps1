<#
    extron-matrix-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1: video and audio routing for an Extron matrix switcher
    over SIS on telnet (TCP 23). Written against a DTP CrossPoint 84 4K (firmware 2.02, 8 in,
    4 out, no telnet password) on 27-11-2026; other Extron matrix models that answer the same
    SIS commands should work but have not been tried.

      banner on connect            "(c) Copyright 2021, Extron Electronics, DTPCP84 4K, V2.02, 60-1515-01"
                                   followed by "Password:" when the switcher has one set
      Esc 0*1*1VC                  video ties of outputs 1-16: "03 00 03 00 -- -- ... Vid"  (-- = no such output)
      Esc 0*1*2VC                  audio ties, same layout, ends "Aud"
      0LS                          signal on each input: "01100010"
      Esc OHDCP                    one digit per output connector, 0 = nothing connected. The DTPCP84 gives six
                                   for its four outputs; they are read as 1, 2, 3A, 3B, 4A, 4B (an output is lit
                                   when either of its connectors has a display). Checked against the displays
                                   plugged into the unit on 27-11-2026.
      Esc nNI / Esc nNO            name of input / output n
      in*out%                      tie video:  "Out1 In3 Vid"     (input 0 = untie)
      in*out$                      tie audio:  "Out1 In3 Aud"
      Esc n,name NI / NO           set a name (16 characters at most): "Nmi1,PTZ 1" / "Nmo1,..."
      Esc 1BOOT                    restart the switcher (asks first). NOT TRIED on a real unit yet.
      Esc CN / Esc CH              the switcher's name / MAC

    Two parts:
      Get-ExtronInfo       used by the main tool's scan: is this an Extron device, which model,
                           and is it a matrix switcher
      Show-ExtronMatrix    the routing window (opened on a thread of its own)

    The window shows what the switcher reports, refreshed every few seconds, so changes made at
    the front panel or by the room's control system appear too. A click sends the tie, reads it
    back and logs whether the switcher now reports it. Nothing is retried or forced.

    Passwords are sent only when the switcher asks for one: the ones given are tried in order,
    then the window asks.

    The audio grid has one row per audio output, which can be fewer than the video outputs: a
    DXP 84 HD 4K (firmware 1.06, telnet password set) is 8x4 video and 8x2
    audio, and answers a tie to an audio output it does not have with "0".

    Not here: video mute, audio levels (the DTP CrossPoint's DSP), presets.
#>

$ExtronMatrixModuleVersion = '2026.12.09-002'

if (-not ('ExtronSisSession' -as [type])) {
    Add-Type -TypeDefinition @'
using System; using System.Net.Sockets; using System.Text; using System.Threading; using System.Diagnostics;
public class ExtronSisSession {
    public string Host; public int Port = 23; public int TimeoutMs = 3000; public string Banner = "";
    TcpClient client; NetworkStream stream;
    public ExtronSisSession(string host) { Host = host; }
    public void Open() {
        Close();
        client = new TcpClient();
        var pending = client.BeginConnect(Host, Port, null, null);
        if (!pending.AsyncWaitHandle.WaitOne(TimeoutMs)) { Close(); throw new TimeoutException("no answer from " + Host); }
        client.EndConnect(pending);
        stream = client.GetStream();
        Banner = ReadIdle(500);
    }
    public bool NeedsPassword { get { return Banner.TrimEnd().EndsWith("Password:", StringComparison.OrdinalIgnoreCase); } }
    // Everything that arrives until the line has been quiet for quietMs (or TimeoutMs in all).
    public string ReadIdle(int quietMs) {
        var text = new StringBuilder(); var buffer = new byte[2048];
        var total = Stopwatch.StartNew(); var quiet = Stopwatch.StartNew();
        while (total.ElapsedMilliseconds < TimeoutMs) {
            if (stream.DataAvailable) { int n = stream.Read(buffer, 0, buffer.Length); if (n <= 0) break; text.Append(Encoding.ASCII.GetString(buffer, 0, n)); quiet.Restart(); }
            else { if (text.Length > 0 && quiet.ElapsedMilliseconds >= quietMs) break; Thread.Sleep(20); }
        }
        return text.ToString();
    }
    // Answers the Password: prompt. True when the switcher logged the connection in.
    public bool SignIn(string password) {
        var bytes = Encoding.ASCII.GetBytes(password + "\r"); stream.Write(bytes, 0, bytes.Length);
        var reply = ReadIdle(500);
        if (reply.IndexOf("Login", StringComparison.OrdinalIgnoreCase) >= 0) { Banner = Banner.TrimEnd(); Banner = Banner.Substring(0, Banner.Length - "Password:".Length); return true; }
        return false;
    }
    // Sends one command and returns its one-line reply.
    public string Send(string command) {
        var buffer = new byte[2048];
        while (stream.DataAvailable) stream.Read(buffer, 0, buffer.Length);
        var bytes = Encoding.ASCII.GetBytes(command); stream.Write(bytes, 0, bytes.Length);
        var text = new StringBuilder(); var total = Stopwatch.StartNew();
        while (total.ElapsedMilliseconds < TimeoutMs) {
            if (stream.DataAvailable) {
                int n = stream.Read(buffer, 0, buffer.Length); if (n <= 0) break;
                text.Append(Encoding.ASCII.GetString(buffer, 0, n));
                var soFar = text.ToString(); int end = soFar.IndexOf("\r\n", StringComparison.Ordinal);
                if (end >= 0) return soFar.Substring(0, end).Trim();
            }
            else Thread.Sleep(10);
        }
        throw new TimeoutException("no reply from " + Host);
    }
    // An escape command: Esc + body + carriage return.
    public string Esc(string body) { return Send(((char)27).ToString() + body + "\r"); }
    public void Close() { try { if (stream != null) stream.Close(); } catch { } try { if (client != null) client.Close(); } catch { } stream = null; client = null; }
}
'@
}

# What the switcher's error replies mean.
$ExtronSisErrors = @{ E01 = 'invalid input number'; E10 = 'invalid command'; E11 = 'invalid preset'; E12 = 'invalid output number'; E13 = 'invalid value'
                      E14 = 'not valid for this configuration'; E17 = 'timed out'; E22 = 'busy'; E24 = 'not allowed with this sign-in'; E25 = 'device not present' }

# For the main tool's scan. $null when port 23 does not greet as an Extron device. Otherwise
# Model, Firmware, PartNumber, NeedsPassword, and - when it has no password - Name, Mac, IsMatrix.
function Get-ExtronInfo {
    param([string]$Address, [int]$TimeoutMs = 2000)
    $session = New-Object ExtronSisSession $Address
    $session.TimeoutMs = $TimeoutMs
    try {
        $session.Open()
        if ($session.Banner -notmatch 'Extron Electronics,\s*([^,]+),\s*V([\d.]+),\s*(\S+)') { return $null }
        $found = [pscustomobject]@{ Model = $Matches[1].Trim(); Firmware = $Matches[2]; PartNumber = $Matches[3]; NeedsPassword = $session.NeedsPassword; Name = $null; Mac = $null; IsMatrix = $false }
        if (-not $found.NeedsPassword) {
            # A query the device does not answer leaves that value empty; the device is still listed.
            try {
                $name = $session.Esc('CN'); if ($name -notmatch '^E\d\d$') { $found.Name = $name }
                $mac  = $session.Esc('CH'); if ($mac -match '^([0-9A-Fa-f]{2}-){5}[0-9A-Fa-f]{2}$') { $found.Mac = $mac.Replace('-', ':').ToUpper() }
                $found.IsMatrix = ($session.Esc('0*1*1VC') -match 'Vid$')
            } catch { }
        }
        $found
    }
    catch { $null }
    finally { $session.Close() }
}

# Small masked password box. Returns the password, or $null when cancelled.
function Read-ExtronPassword {
    param([string]$Target, $Owner)
    $ask = New-Object System.Windows.Forms.Form
    $ask.Text = 'Extron password'
    $ask.StartPosition = 'CenterParent'; $ask.FormBorderStyle = 'FixedDialog'; $ask.MaximizeBox = $false; $ask.MinimizeBox = $false
    $ask.ClientSize = New-Object System.Drawing.Size(320, 112)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = "The documented and default passwords were refused.`nTelnet password for ${Target}:"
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
    $answer = $box.Text
    $ask.Dispose()
    if ($result -eq 'OK') { $answer } else { $null }
}

function Show-ExtronMatrix {
    param([string]$Address, [string]$Name, $Passwords = @(), $Owner)

    $dot   = [string][char]0x25CF
    $green = [System.Drawing.Color]::FromArgb(0, 170, 60)
    $grey  = [System.Drawing.Color]::Silver
    $blue  = [System.Drawing.Color]::FromArgb(0, 106, 182)
    # Buttons and Routes are keyed "<layer>-<row>-<input>" / "<layer>-<row>"; layers: vid, aud, all (the all-outputs row).
    $state = @{ Session = $null; Password = $null; HadPassword = $false; Inputs = 0; Outputs = 0; AudioOutputs = 0; Routes = @{}; Built = $false; Busy = $false
                Buttons = @{}; InDots = @{}; InNames = @{}; OutDots = @{}; RowNames = @{}
                NameBoxes = @{}; Names = @{} }      # keyed I3 / O2

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = 'Extron Matrix Control'
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(660, 220)

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = if ($Name) { "$Name   ($Address)" } else { $Address }
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(628, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $info           = New-Object System.Windows.Forms.Label
    $info.ForeColor = [System.Drawing.SystemColors]::GrayText
    $info.Location  = New-Object System.Drawing.Point(16, 32)
    $info.Size      = New-Object System.Drawing.Size(628, 16)
    $info.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $info.Text      = 'Connecting ...'

    $tabs          = New-Object System.Windows.Forms.TabControl
    $tabs.Location = New-Object System.Drawing.Point(16, 56)
    $tabs.Size     = New-Object System.Drawing.Size(628, 40)
    $pageVideo     = New-Object System.Windows.Forms.TabPage
    $pageVideo.Text = 'Video'
    $pageAudio     = New-Object System.Windows.Forms.TabPage
    $pageAudio.Text = 'Audio'
    $pageConfig    = New-Object System.Windows.Forms.TabPage
    $pageConfig.Text = 'Config'
    foreach ($page in $pageVideo, $pageAudio, $pageConfig) { $page.UseVisualStyleBackColor = $true; $tabs.TabPages.Add($page) }

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 104)
    $log.Size       = New-Object System.Drawing.Size(628, 90)

    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.ForeColor = [System.Drawing.SystemColors]::GrayText
    $lblStatus.Location  = New-Object System.Drawing.Point(16, 198)
    $lblStatus.Size      = New-Object System.Drawing.Size(628, 16)

    $dialog.Controls.AddRange(@($title, $info, $tabs, $log, $lblStatus))

    $note = { param([string]$Text) $log.AppendText(('{0}  {1}' -f (Get-Date).ToString('HH:mm:ss'), $Text) + "`r`n") }
    $explain = { param([string]$Reply) if ($ExtronSisErrors.ContainsKey($Reply)) { "$Reply, $($ExtronSisErrors[$Reply])" } else { "'$Reply'" } }

    # Opens the telnet connection and answers the password prompt when there is one. $true when
    # the switcher is ready for commands. $Quiet: never ask (used when the link is re-opened).
    $connect = {
        param([bool]$Quiet = $false)
        $session = New-Object ExtronSisSession $Address
        $session.Open()
        if ($session.NeedsPassword) {
            $state.HadPassword = $true
            $ok = $false
            foreach ($password in @($(if ($null -ne $state.Password) { $state.Password }) ; @($Passwords)) ) {
                if ($null -eq $password -or "$password" -eq '') { continue }
                if ($session.SignIn("$password")) { $state.Password = "$password"; $ok = $true; break }
            }
            while (-not $ok) {
                if ($Quiet) { $session.Close(); return $false }
                $typed = Read-ExtronPassword -Target $Address -Owner $dialog
                if ($null -eq $typed) { $session.Close(); return $false }
                $session.Close(); $session = New-Object ExtronSisSession $Address; $session.Open()
                if ($session.SignIn($typed)) { $state.Password = $typed; $ok = $true }
            }
        }
        if ($state.Session) { $state.Session.Close() }
        $state.Session = $session
        $true
    }

    # Sends a command; when the link has dropped (idle timeout, restart), opens it again once.
    $ask = {
        param([string]$Command, [bool]$Escape = $false)
        try { if ($Escape) { $state.Session.Esc($Command) } else { $state.Session.Send($Command) } }
        catch {
            if (-not (& $connect $true)) { throw }
            if ($Escape) { $state.Session.Esc($Command) } else { $state.Session.Send($Command) }
        }
    }

    $nameWidth = 150; $cell = 40; $left = 26 + $nameWidth

    $addLabel = {
        param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$Width, [string]$Align = 'MiddleLeft', [bool]$Dim = $false)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text; $l.Location = New-Object System.Drawing.Point($X, $Y); $l.Size = New-Object System.Drawing.Size($Width, 18)
        $l.TextAlign = [System.Drawing.ContentAlignment]$Align; $l.AutoEllipsis = $true; $l.UseMnemonic = $false
        if ($Dim) { $l.ForeColor = [System.Drawing.SystemColors]::GrayText }
        $Parent.Controls.Add($l)
        $l
    }

    # A routing grid on a tab page: a header line, an "All outputs" row, then one row per output
    # with a button per input plus "-" (untie). Returns the y below the grid.
    $addGrid = {
        param($Parent, [int]$Top, [string]$Layer, [bool]$Lamps, [int]$Rows)
        [void](& $addLabel $Parent 'Output' 26 $Top $nameWidth 'MiddleLeft' $true)
        [void](& $addLabel $Parent 'Off' $left $Top $cell 'MiddleCenter' $true)
        for ($i = 1; $i -le $state.Inputs; $i++) { [void](& $addLabel $Parent "In $i" ($left + $cell * $i) $Top $cell 'MiddleCenter' $true) }
        for ($r = 0; $r -le $Rows; $r++) {
            $y = $Top + 22 + $(if ($r) { 36 + 30 * ($r - 1) } else { 0 })
            if ($r -and $Lamps) { $lamp = & $addLabel $Parent $dot 0 ($y + 4) 20; $lamp.ForeColor = $grey; $state.OutDots[$r] = $lamp }
            $rowName = & $addLabel $Parent $(if ($r) { '' } else { 'All outputs' }) 22 ($y + 5) ($nameWidth + 2)
            if ($r) { $state.RowNames["$Layer-$r"] = $rowName }
            for ($i = 0; $i -le $state.Inputs; $i++) {
                $button = New-Object System.Windows.Forms.Button
                $button.Text = if ($i) { "$i" } else { '-' }
                $button.Location = New-Object System.Drawing.Point(($left + $cell * $i + 2), $y); $button.Size = New-Object System.Drawing.Size(($cell - 4), 26)
                $button.FlatStyle = 'Flat'
                $button.Tag = @{ Layer = $Layer; Row = $r; Input = $i }
                $button.Add_Click({ param($sender, $e) if ($sender.Tag.Row) { & $route $sender.Tag.Layer $sender.Tag.Row $sender.Tag.Input } else { & $routeAll $sender.Tag.Layer $sender.Tag.Input } })
                $Parent.Controls.Add($button)
                $state.Buttons["$Layer-$r-$i"] = $button
            }
        }
        $Top + 22 + 36 + 30 * $Rows
    }

    # Builds the tabs once the input and output counts are known.
    $build = {
        $pageWidth = [math]::Max(608, $left + $cell * ($state.Inputs + 1) + 4)

        # Video tab: the routing grid, then the list of inputs.
        $y = (& $addGrid $pageVideo 8 'vid' $true $state.Outputs) + 10
        [void](& $addLabel $pageVideo 'Inputs  (green = signal present)' 0 $y 300 'MiddleLeft' $true)
        $perColumn = [int][math]::Ceiling($state.Inputs / 2)
        for ($i = 1; $i -le $state.Inputs; $i++) {
            $x = if ($i -le $perColumn) { 0 } else { 304 }
            $rowY = $y + 20 + 20 * (($i - 1) % $perColumn)
            $lamp = & $addLabel $pageVideo $dot $x ($rowY - 1) 20; $lamp.ForeColor = $grey
            $state.InDots[$i] = $lamp
            $state.InNames[$i] = & $addLabel $pageVideo '' ($x + 22) $rowY 276
        }
        $videoHeight = $y + 20 + 20 * $perColumn + 8

        # Audio tab: the same grid for the audio ties.
        $y = (& $addGrid $pageAudio 8 'aud' $false $state.AudioOutputs)
        $audioNote = if ($state.AudioOutputs -eq $state.Outputs) { 'Audio is tied apart from video here. An output with no audio tie shows "-".' } else { "This switcher has $($state.AudioOutputs) audio output(s) and $($state.Outputs) video outputs. Audio is tied apart from video here." }
        [void](& $addLabel $pageAudio $audioNote 0 ($y + 8) $pageWidth 'MiddleLeft' $true)
        $audioHeight = $y + 34

        # Config tab: a name box per input and output, Apply / Undo, and Reboot.
        $nameBox = {
            param([string]$Port, [string]$Label, [int]$X, [int]$Y)
            [void](& $addLabel $pageConfig $Label $X ($Y + 3) 50)
            $box = New-Object System.Windows.Forms.TextBox
            $box.Location = New-Object System.Drawing.Point(($X + 52), $Y); $box.Size = New-Object System.Drawing.Size(226, 22); $box.MaxLength = 16
            $pageConfig.Controls.Add($box)
            $state.NameBoxes[$Port] = $box
        }
        [void](& $addLabel $pageConfig 'Input names' 0 8 280 'MiddleLeft' $true)
        [void](& $addLabel $pageConfig 'Output names' 304 8 280 'MiddleLeft' $true)
        for ($i = 1; $i -le $state.Inputs; $i++)  { & $nameBox "I$i" "In $i"  0   (30 + 26 * ($i - 1)) }
        for ($o = 1; $o -le $state.Outputs; $o++) { & $nameBox "O$o" "Out $o" 304 (30 + 26 * ($o - 1)) }
        $y = 30 + 26 * [math]::Max($state.Inputs, $state.Outputs) + 10
        $btnApply = New-Object System.Windows.Forms.Button
        $btnApply.Text = 'Apply Names'; $btnApply.Location = New-Object System.Drawing.Point(0, $y); $btnApply.Size = New-Object System.Drawing.Size(110, 26)
        $btnApply.Add_Click({ & $applyNames })
        $btnUndo = New-Object System.Windows.Forms.Button
        $btnUndo.Text = 'Undo Edits'; $btnUndo.Location = New-Object System.Drawing.Point(118, $y); $btnUndo.Size = New-Object System.Drawing.Size(110, 26)
        $btnUndo.Add_Click({ foreach ($port in @($state.NameBoxes.Keys)) { $state.NameBoxes[$port].Text = "$($state.Names[$port])"; $state.NameBoxes[$port].Modified = $false } })
        $btnReboot = New-Object System.Windows.Forms.Button
        $btnReboot.Text = 'Reboot Switcher'; $btnReboot.Location = New-Object System.Drawing.Point(($pageWidth - 130), $y); $btnReboot.Size = New-Object System.Drawing.Size(126, 26)
        $btnReboot.Add_Click({ & $reboot })
        $pageConfig.Controls.AddRange(@($btnApply, $btnUndo, $btnReboot))
        [void](& $addLabel $pageConfig 'Names are saved on the switcher (16 characters at most). A name you are editing is left alone until you Apply or Undo.' 0 ($y + 34) $pageWidth 'MiddleLeft' $true)
        $configHeight = $y + 60

        $pageHeight = [math]::Max([math]::Max($videoHeight, $audioHeight), $configHeight)
        $tabs.Size = New-Object System.Drawing.Size(($pageWidth + 20), ($pageHeight + 36))
        $log.Location = New-Object System.Drawing.Point(16, ($tabs.Bottom + 8)); $log.Size = New-Object System.Drawing.Size($tabs.Width, 96)
        $lblStatus.Location = New-Object System.Drawing.Point(16, ($log.Bottom + 6)); $lblStatus.Size = New-Object System.Drawing.Size($tabs.Width, 16)
        $title.Size = New-Object System.Drawing.Size($tabs.Width, 18); $info.Size = New-Object System.Drawing.Size($tabs.Width, 16)
        $dialog.ClientSize = New-Object System.Drawing.Size(($tabs.Width + 32), ($lblStatus.Bottom + 10))
        $state.Built = $true
    }

    # Highlights the button of the tied input on one row. -1 lights none.
    $showRoute = {
        param([string]$Layer, [int]$Row, [int]$Routed)
        $state.Routes["$Layer-$Row"] = $Routed
        for ($i = 0; $i -le $state.Inputs; $i++) {
            $button = $state.Buttons["$Layer-$Row-$i"]
            if ($i -eq $Routed) { $button.BackColor = if ($i) { $blue } else { [System.Drawing.Color]::Gainsboro }; $button.ForeColor = if ($i) { [System.Drawing.Color]::White } else { [System.Drawing.SystemColors]::ControlText } }
            else { $button.BackColor = [System.Drawing.SystemColors]::Control; $button.ForeColor = [System.Drawing.SystemColors]::ControlText }
        }
    }

    # The ties of one layer as a list of input numbers, one per output; $null when the reply is not a tie list.
    $readTies = {
        param([int]$Plane, [string]$Tag)
        $reply = & $ask "0*1*${Plane}VC" $true
        if ($reply -notmatch "^((\d+|--)\s+)+$Tag$") { return $null }
        ,@($reply -split '\s+' | Where-Object { $_ -match '^\d+$' } | ForEach-Object { [int]$_ })
    }

    # Reads ties, signal, displays and names from the switcher and shows them.
    $refresh = {
        $video = & $readTies 1 'Vid'
        if ($null -eq $video) { $lblStatus.Text = "The switcher did not list its ties  ($((Get-Date).ToString('HH:mm:ss')))"; return $false }
        $audio = & $readTies 2 'Aud'
        if (-not $state.Built) {
            $state.Outputs = $video.Count
            $state.AudioOutputs = if ($null -ne $audio) { @($audio).Count } else { 0 }
            # Inputs: one digit each in the signal reply. The name query is no guide: the DTPCP84
            # answers it for 14 inputs but has 8. It is the fallback when the signal reply is missing.
            $lamps = "$(& $ask '0LS')".Split('*')[0].Trim()
            $count = if ($lamps -match '^[01]+$') { $lamps.Length } else { 0 }
            if (-not $count) { for ($i = 1; $i -le 64; $i++) { if ((& $ask "${i}NI" $true) -match '^E\d\d$') { break }; $count = $i } }
            $state.Inputs = $count
            if (-not $state.Inputs -or -not $state.Outputs) { $lblStatus.Text = 'The switcher reports no inputs or no outputs.'; return $false }
            & $build
        }
        $signal = "$(& $ask '0LS')".Split('*')[0].Trim()
        if ($signal -notmatch '^[01]+$' -or $signal.Length -ne $state.Inputs) { $signal = '' }
        for ($i = 1; $i -le $state.Inputs; $i++) {
            $state.Names["I$i"] = & $ask "${i}NI" $true
            $state.InDots[$i].ForeColor = if ($signal -and $signal[$i - 1] -eq '1') { $green } else { $grey }
            $state.InNames[$i].Text = "In $i   $($state.Names["I$i"])"
        }
        # One digit per output connector; 0 = nothing connected.
        $sinks = "$(& $ask 'OHDCP' $true)"
        if ($sinks -notmatch '^\d+$') { $sinks = '' }
        $connected = @{}
        if ($sinks.Length -eq $state.Outputs) { for ($o = 1; $o -le $state.Outputs; $o++) { $connected[$o] = ($sinks[$o - 1] -ne '0') } }
        elseif ($sinks.Length -eq 6 -and $state.Outputs -eq 4) {      # DTP CrossPoint 84: 1, 2, 3A, 3B, 4A, 4B
            $connected[1] = ($sinks[0] -ne '0'); $connected[2] = ($sinks[1] -ne '0')
            $connected[3] = ($sinks[2] -ne '0' -or $sinks[3] -ne '0'); $connected[4] = ($sinks[4] -ne '0' -or $sinks[5] -ne '0')
        }
        for ($o = 1; $o -le $state.Outputs; $o++) {
            $state.Names["O$o"] = & $ask "${o}NO" $true
            $state.OutDots[$o].ForeColor = if ($connected[$o]) { $green } else { $grey }
            $state.RowNames["vid-$o"].Text = "$o   $($state.Names["O$o"])"
            & $showRoute 'vid' $o $video[$o - 1]
        }
        # Audio rows carry the output's name only when the switcher has an audio output for every video output.
        for ($o = 1; $o -le $state.AudioOutputs; $o++) {
            $state.RowNames["aud-$o"].Text = if ($state.AudioOutputs -eq $state.Outputs) { "$o   $($state.Names["O$o"])" } else { "Audio out $o" }
            & $showRoute 'aud' $o $(if ($null -ne $audio -and @($audio).Count -ge $o) { @($audio)[$o - 1] } else { -1 })
        }
        # "All outputs" lights up only when every output has the same input (or none has one).
        foreach ($layer in 'vid', 'aud') {
            $rows = if ($layer -eq 'vid') { $state.Outputs } else { $state.AudioOutputs }
            if (-not $rows) { continue }
            $same = @(1..$rows | ForEach-Object { $state.Routes["$layer-$_"] } | Select-Object -Unique)
            & $showRoute $layer 0 $(if ($same.Count -eq 1) { [int]$same[0] } else { -1 })
        }
        foreach ($port in @($state.NameBoxes.Keys)) {
            $box = $state.NameBoxes[$port]
            if (-not $box.Modified -and $box.Text -ne $state.Names[$port]) { $box.Text = $state.Names[$port]; $box.Modified = $false }
        }
        $lamps = if ($connected.Count) { 'Green dot beside an output = display connected.   ' } else { '' }
        $lblStatus.Text = "${lamps}Read $((Get-Date).ToString('HH:mm:ss'))."
        $true
    }

    # Runs one change: $Send returns the switcher's replies that were not what a success looks like
    # (none = accepted); then read back, and $Check says whether the switcher now reports it.
    $change = {
        param([string]$What, [scriptblock]$Send, [scriptblock]$Check)
        if ($state.Busy -or -not $state.Session) { return }
        $state.Busy = $true
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            $refused = @(& $Send)
            Start-Sleep -Milliseconds 200
            [void](& $refresh)
            if ($refused.Count) { & $note "$What   refused by the switcher ($(& $explain $refused[0]))" }
            elseif (& $Check) { & $note "$What   OK" }
            else { & $note "$What   sent, but the switcher does not report it" }
        }
        catch { & $note "$What   failed: $($_.Exception.Message)" }
        finally { $state.Busy = $false; $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
    }

    # One tie: "3*1%" (video) or "3*1$" (audio). Returns the reply when it is not the expected "Out1 In3 Vid".
    $tie = {
        param([string]$Layer, [int]$Row, [int]$Number)
        $suffix = if ($Layer -eq 'vid') { '%' } else { '$' }
        $tag    = if ($Layer -eq 'vid') { 'Vid' } else { 'Aud' }
        $reply  = & $ask "$Number*$Row$suffix"
        if ($reply -notmatch "^Out0*$Row\s+In0*$Number\s+$tag$") { $reply }
    }

    # A routing button was clicked.
    $route = {
        param([string]$Layer, [int]$Row, [int]$Number)
        $kind = if ($Layer -eq 'vid') { 'video' } else { 'audio' }
        $what = if ($Number) { "Out $Row $kind <- In $Number" } else { "Out $Row $kind untied" }
        $state.Want = @{ Layer = $Layer; Row = $Row; Value = $Number }
        & $change $what { & $tie $state.Want.Layer $state.Want.Row $state.Want.Value } { $state.Routes["$($state.Want.Layer)-$($state.Want.Row)"] -eq $state.Want.Value }
    }

    # An "All outputs" button was clicked: the same input (or none) to every output, one tie after another.
    $routeAll = {
        param([string]$Layer, [int]$Number)
        $kind = if ($Layer -eq 'vid') { 'video' } else { 'audio' }
        $what = if ($Number) { "All outputs $kind <- In $Number" } else { "All outputs $kind untied" }
        $state.Want = @{ Layer = $Layer; Value = $Number }
        $state.Want.Rows = if ($Layer -eq 'vid') { $state.Outputs } else { $state.AudioOutputs }
        if (-not $state.Want.Rows) { return }
        & $change $what { for ($o = 1; $o -le $state.Want.Rows; $o++) { & $tie $state.Want.Layer $o $state.Want.Value } } { -not @(1..$state.Want.Rows | Where-Object { $state.Routes["$($state.Want.Layer)-$_"] -ne $state.Want.Value }).Count }
    }

    # Apply Names: sends every name that differs from what the switcher has.
    $applyNames = {
        $wanted = @{}
        foreach ($port in @($state.NameBoxes.Keys | Sort-Object)) {
            $new = $state.NameBoxes[$port].Text.Trim()
            if ($new -eq "$($state.Names[$port])") { $state.NameBoxes[$port].Modified = $false; continue }
            if (-not $new) { & $note "${port}: a name cannot be empty, left as '$($state.Names[$port])'"; continue }
            if ($new -match '[^ -~]|[,\x1b]') { & $note "${port}: '$new' has a character the switcher cannot take (a comma or a non-English letter)"; continue }
            $wanted[$port] = $new
        }
        if (-not $wanted.Count) { & $note 'No names changed.'; return }
        $state.Want = $wanted
        foreach ($port in $wanted.Keys) { $state.NameBoxes[$port].Modified = $false }      # so the read-back shows what the switcher now has
        $list = (@($wanted.Keys | Sort-Object | ForEach-Object { "$_ = '$($wanted[$_])'" }) -join ', ')
        & $change "Rename $list" {
            foreach ($port in @($state.Want.Keys | Sort-Object)) {
                $number = $port.Substring(1); $letter = if ($port[0] -eq 'I') { 'I' } else { 'O' }
                $reply = & $ask "$number,$($state.Want[$port])N$letter" $true
                if ($reply -notmatch "^Nm$($letter.ToLower())0*$number,") { $reply }
            }
        } { -not @($state.Want.Keys | Where-Object { $state.Names[$_] -ne $state.Want[$_] }).Count }
    }

    # Reboot Switcher: asks first. Everything it routes drops until it is back.
    $reboot = {
        if ($state.Busy -or -not $state.Session) { return }
        $answer = [System.Windows.Forms.MessageBox]::Show($dialog, "Reboot the switcher at $Address ?`n`nVideo and audio will be lost while the device restarts.", 'Reboot Switcher', 'YesNo', 'Warning', 'Button2')
        if ($answer -ne 'Yes') { return }
        try {
            $reply = & $ask '1BOOT' $true
            & $note $(if ($reply -match '^Boot') { 'Reboot   accepted. The window shows "No answer" until the switcher is back, then carries on.' } else { "Reboot   refused by the switcher ($(& $explain $reply))" })
        }
        catch { & $note "Reboot   sent; the switcher dropped the connection without answering." }
    }

    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 3000
    $poll.Add_Tick({ if (-not $state.Busy -and $state.Session) { $state.Busy = $true; try { [void](& $refresh) } catch { $lblStatus.Text = "No answer from $Address (restarting or unreachable).   Tried $((Get-Date).ToString('HH:mm:ss'))." } finally { $state.Busy = $false } } })

    $dialog.Add_Shown({
        $dialog.Refresh()
        try {
            if (-not (& $connect)) { $info.Text = 'Not signed in.'; return }
            if ($state.Session.Banner -match 'Extron Electronics,\s*([^,]+),\s*V([\d.]+),\s*(\S+)') {
                $model = $Matches[1].Trim(); $firmware = $Matches[2]; $part = $Matches[3]
                $deviceName = & $ask 'CN' $true
                $info.Text = "Extron $model   $(if ($deviceName -notmatch '^E\d\d$') { $deviceName })   part $part   firmware $firmware"
            }
            else { $info.Text = 'Connected, but the device did not greet as an Extron.' }
            if (& $refresh) { $poll.Start() } else { & $note 'This device did not answer the matrix tie query: it may not be a matrix switcher.' }
        }
        catch { $info.Text = "Could not reach ${Address}: $($_.Exception.Message)" }
    })
    $dialog.Add_FormClosed({ $poll.Stop(); if ($state.Session) { $state.Session.Close() } })

    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $dialog.Dispose()
}
