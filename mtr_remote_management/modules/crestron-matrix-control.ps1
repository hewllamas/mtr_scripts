<#
    crestron-matrix-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1: video and audio routing for a Crestron HD-MD 4KZ-E HDMI switcher
    (HD-MD4X1 / 4X2 / 4X4 / 8X4 / 8X8-4KZ-E), over the switcher's own HTTPS API - the same one
    its web page uses. Ported from the Q-SYS plugin Crestron-HD-MD-Switcher.qplug.

      GET  /userlogin.html, then a form POST   sign-in (TRACKID cookie + XSRF token)
      GET  /Device/DeviceInfo                  model, name, serial, MAC, firmware
      GET  /Device/AvioV2                      input names + sync, output names + display connected
      GET  /Device/AvMatrixRoutingV2           routes: Routes.OutputN.VideoSource = "InputM"
                                               (an output with nothing routed is left out)
      POST /Device                             {"Device":{"AvMatrixRoutingV2":{"Routes":{"OutputN":{"VideoSource":"InputM"}}}}}
                                               "No Source" clears the output
    Audio (the window's Audio tab):
      Routes.OutputN.AudioSource               the audio on HDMI output N, routed apart from its video (breakaway).
                                               Only where AvioV2 ...Outputs.OutputN.Capabilities.IsAudioRoutingSupported
                                               is true. The HD-MD8X8-4KZ-E says false: its HDMI audio always follows
                                               the video, and sending an AudioSource to it cleared the output's video
                                               route (seen 13-11-2026). Those rows are shown but cannot be clicked.
      Routes.AuxN.AudioSource                  the audio on analog AUX output N
      AvioV2 ...Outputs.AuxN...Port1           IsAudioFollowVideoEnabled + AudioFollowVideoSelected ("OutputM"):
                                               the AUX takes its audio from that output's video route, and
                                               cannot then be routed by hand

    Two parts:
      Get-CrestronDevice     used by the main tool's scan: is this a Crestron web device, and
                             if a sign-in works, which model it is
      Show-CrestronMatrix    the routing window (opened on a thread of its own)

    The window shows what the switcher reports, refreshed every few seconds, so changes made at
    the front panel or by the room's control system appear too. A click sends the route, reads
    it back and logs whether the switcher now reports it. Nothing is retried or forced.

    Sign-ins are tried in the order given (documented one first, then defaults). The window asks
    for a password only when every one of them is refused. The switcher's certificate is
    self-signed, so it is not checked.

      AvioV2 ...Outputs.AuxN...Port1.Audio     Mute (true / false) and Volume for the AUX output. The switcher
                                               stores any whole number it is sent; the window offers -80 to 20.
    Route-all (Video tab, "All outputs" row): one POST with the same VideoSource for every OutputN.

    Config (the window's Config tab):
      AvioV2 Inputs.InputN.UserSpecifiedName / Outputs.OutputN / Outputs.AuxN    the names shown on the switcher
      {"Device":{"DeviceOperations":{"Reboot":true}}}                            restarts the switcher (asks first). On the
                                                                                 HD-MD8X8 tested it kept answering for 45 s, was
                                                                                 back 3 min 20 s after the request, and kept
                                                                                 its routes and names (13-11-2026).

    Not here yet: automatic-routing mode.
#>

$CrestronMatrixModuleVersion = '2026.11.13-010'

if (-not ('CrestronWebSession' -as [type])) {
    Add-Type -TypeDefinition @"
using System; using System.IO; using System.Net; using System.Text;
public class CrestronWebSession {
    public string Host; public CookieContainer Cookies = new CookieContainer(); public string Xsrf = ""; public int TimeoutMs = 6000;
    public int LastStatus = 0;
    public CrestronWebSession(string host) { Host = host; }
    HttpWebRequest Make(string path, string method) {
        ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;   // Windows PowerShell 5.1 does not offer TLS 1.2 by default
        var req = (HttpWebRequest)WebRequest.Create("https://" + Host + "/" + path);
        req.Method = method; req.Timeout = TimeoutMs; req.ReadWriteTimeout = TimeoutMs; req.Proxy = null;
        req.CookieContainer = Cookies; req.AllowAutoRedirect = true; req.UserAgent = "mtr-remote-management";
        req.ServerCertificateValidationCallback = delegate { return true; };   // self-signed; this request only
        if (!String.IsNullOrEmpty(Xsrf)) req.Headers["X-CREST-XSRF-TOKEN"] = Xsrf;
        return req;
    }
    string Send(HttpWebRequest req, string body, string contentType) {
        if (!String.IsNullOrEmpty(body)) {
            var bytes = Encoding.UTF8.GetBytes(body); req.ContentType = contentType; req.ContentLength = bytes.Length;
            using (var s = req.GetRequestStream()) s.Write(bytes, 0, bytes.Length);
        }
        HttpWebResponse resp;
        try { resp = (HttpWebResponse)req.GetResponse(); }
        catch (WebException e) { resp = e.Response as HttpWebResponse; if (resp == null) throw; }
        using (resp) {
            LastStatus = (int)resp.StatusCode;
            var token = resp.Headers["CREST-XSRF-TOKEN"]; if (!String.IsNullOrEmpty(token)) Xsrf = token;
            using (var reader = new StreamReader(resp.GetResponseStream())) return reader.ReadToEnd();
        }
    }
    // True when the switcher accepted the sign-in (it answers 403 to a wrong password).
    public bool Login(string user, string password) {
        Send(Make("userlogin.html", "GET"), null, null);
        if (LastStatus != 200) return false;
        var req = Make("userlogin.html", "POST");
        req.Referer = "https://" + Host + "/userlogin.html"; req.Headers["Origin"] = "https://" + Host;
        Send(req, "login=" + Uri.EscapeDataString(user) + "&passwd=" + Uri.EscapeDataString(password), "application/x-www-form-urlencoded");
        if (LastStatus != 200) return false;
        bool track = false;
        foreach (Cookie c in Cookies.GetCookies(new Uri("https://" + Host + "/"))) {
            if (c.Name == "TRACKID") track = true;
            if (String.IsNullOrEmpty(Xsrf) && (c.Name == "CREST-XSRF-TOKEN" || c.Name == "XSRF-TOKEN")) Xsrf = c.Value;
        }
        return track || !String.IsNullOrEmpty(Xsrf);
    }
    public string Get(string path) { return Send(Make(path, "GET"), null, null); }
    public string Post(string path, string json) { return Send(Make(path, "POST"), json, "application/json"); }
    public void Logout() { try { Send(Make("logout", "GET"), null, null); } catch { } }
}
"@
}

# Reads one object of the switcher's API (DeviceInfo, AvioV2, AvMatrixRoutingV2). Returns the
# object, or $null when the answer is not that object (the sign-in page comes back when the
# session has ended).
function Get-CrestronObject {
    param($Session, [string]$Name)
    $text = $Session.Get("Device/$Name")
    if ($Session.LastStatus -ne 200 -or $text -notmatch '^\s*\{') { return $null }
    try { ($text | ConvertFrom-Json).Device.$Name } catch { $null }
}

# For the main tool's scan. $null when the address does not serve Crestron's sign-in page.
# Otherwise IsCrestron = $true, and when one of the sign-ins works: SignedIn, Model, Name,
# Serial, Mac, Firmware. $SignIns: objects with Username and Password, tried in order.
function Get-CrestronDevice {
    param([string]$Address, $SignIns = @(), [int]$TimeoutMs = 3000)
    $found = [pscustomobject]@{ IsCrestron = $true; SignedIn = $false; Model = $null; Name = $null; Serial = $null; Mac = $null; Firmware = $null }
    try {
        $look = New-Object CrestronWebSession $Address
        $look.TimeoutMs = $TimeoutMs
        $page = $look.Get('userlogin.html')
        if ($look.LastStatus -ne 200 -or $page -notmatch '(?is)<title>\s*CRESTRON\s*</title>') { return $null }
    }
    catch { return $null }
    foreach ($signIn in @($SignIns)) {
        if (-not $signIn.Username) { continue }
        try {
            $session = New-Object CrestronWebSession $Address
            $session.TimeoutMs = $TimeoutMs
            if (-not $session.Login($signIn.Username, "$($signIn.Password)")) { continue }
            $info = Get-CrestronObject -Session $session -Name DeviceInfo
            $session.Logout()
            if ($info) {
                $found.SignedIn = $true
                $found.Model    = $info.Model
                $found.Name     = $info.Name
                $found.Serial   = $info.SerialNumber
                $found.Mac      = "$($info.MacAddress)".Replace('.', ':').ToUpper()
                $found.Firmware = $info.DeviceVersion
            }
            break
        }
        catch { }
    }
    $found
}

# Small masked sign-in box. Returns Username and Password, or $null when cancelled.
function Read-CrestronSignIn {
    param([string]$Target, [string]$Username, $Owner)
    $ask = New-Object System.Windows.Forms.Form
    $ask.Text = 'Crestron sign-in'
    $ask.StartPosition = 'CenterParent'; $ask.FormBorderStyle = 'FixedDialog'; $ask.MaximizeBox = $false; $ask.MinimizeBox = $false
    $ask.ClientSize = New-Object System.Drawing.Size(320, 140)
    $label = New-Object System.Windows.Forms.Label
    $label.Text = "The documented and default sign-ins were refused.`nSign-in for ${Target}:"
    $label.Location = New-Object System.Drawing.Point(12, 10); $label.Size = New-Object System.Drawing.Size(296, 32)
    $user = New-Object System.Windows.Forms.TextBox
    $user.Text = $Username
    $user.Location = New-Object System.Drawing.Point(12, 46); $user.Size = New-Object System.Drawing.Size(296, 22)
    $box = New-Object System.Windows.Forms.TextBox
    $box.UseSystemPasswordChar = $true
    $box.Location = New-Object System.Drawing.Point(12, 74); $box.Size = New-Object System.Drawing.Size(296, 22)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'; $ok.DialogResult = 'OK'; $ok.Location = New-Object System.Drawing.Point(152, 106); $ok.Size = New-Object System.Drawing.Size(75, 24)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.DialogResult = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(233, 106); $cancel.Size = New-Object System.Drawing.Size(75, 24)
    $ask.Controls.AddRange(@($label, $user, $box, $ok, $cancel))
    $ask.AcceptButton = $ok; $ask.CancelButton = $cancel
    $ask.Add_Shown({ $box.Focus() })
    $result = if ($Owner) { $ask.ShowDialog($Owner) } else { $ask.ShowDialog() }
    $answer = [pscustomobject]@{ Username = $user.Text.Trim(); Password = $box.Text }
    $ask.Dispose()
    if ($result -eq 'OK') { $answer } else { $null }
}

function Show-CrestronMatrix {
    param([string]$Address, [string]$Name, $SignIns = @(), $Owner)

    $dot   = [string][char]0x25CF
    $green = [System.Drawing.Color]::FromArgb(0, 170, 60)
    $grey  = [System.Drawing.Color]::Silver
    $blue  = [System.Drawing.Color]::FromArgb(0, 106, 182)
    # Buttons and Routes are keyed "<layer>-<row>-<input>" / "<layer>-<row>"; layers: vid (HDMI video),
    # aud (HDMI output audio, breakaway), aux (analog AUX audio outputs).
    $state = @{ Session = $null; SignIn = $null; Inputs = 0; Outputs = 0; Aux = 0; Routes = @{}; Built = $false; Busy = $false
                Buttons = @{}; InDots = @{}; InNames = @{}; OutDots = @{}; RowNames = @{}; AfvBox = @{}; AfvSel = @{}; AfvOn = @{}
                NameBoxes = @{}; Names = @{}       # keyed by the switcher's own port name: Input3, Output8, Aux2
                MuteBox = @{}; VolBox = @{}; AuxMute = @{}; AuxVol = @{} }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = 'Crestron Matrix Control'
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
    $info.Text      = 'Signing in ...'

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

    # Signs in with each sign-in in turn, then asks. Returns $true when a session is open.
    $connect = {
        foreach ($signIn in @($SignIns)) {
            if (-not $signIn.Username) { continue }
            $session = New-Object CrestronWebSession $Address
            if ($session.Login($signIn.Username, "$($signIn.Password)")) { $state.Session = $session; $state.SignIn = $signIn; return $true }
        }
        $suggest = @($SignIns | Where-Object { $_.Username } | Select-Object -First 1).Username
        while ($true) {
            $typed = Read-CrestronSignIn -Target $Address -Username "$suggest" -Owner $dialog
            if ($null -eq $typed) { return $false }
            $session = New-Object CrestronWebSession $Address
            if ($session.Login($typed.Username, $typed.Password)) { $state.Session = $session; $state.SignIn = $typed; return $true }
            $suggest = $typed.Username
        }
    }

    # Reads an API object; when the session has ended, signs in again once with the sign-in that worked.
    $read = {
        param([string]$Object)
        $value = Get-CrestronObject -Session $state.Session -Name $Object
        if ($null -eq $value -and $state.SignIn) {
            $session = New-Object CrestronWebSession $Address
            if ($session.Login($state.SignIn.Username, "$($state.SignIn.Password)")) { $state.Session = $session; $value = Get-CrestronObject -Session $session -Name $Object }
        }
        $value
    }

    # Sends one change to the switcher. Returns the HTTP status.
    $post = {
        param([string]$Json)
        [void]$state.Session.Post('Device', '{"Device":' + $Json + '}')
        $state.Session.LastStatus
    }

    $nameWidth = 150; $cell = 40; $left = 26 + $nameWidth

    $addLabel = {
        param($Parent, [string]$Text, [int]$X, [int]$Y, [int]$Width, [string]$Align = 'MiddleLeft', [bool]$Dim = $false)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $Text; $l.Location = New-Object System.Drawing.Point($X, $Y); $l.Size = New-Object System.Drawing.Size($Width, 18)
        $l.TextAlign = [System.Drawing.ContentAlignment]$Align; $l.AutoEllipsis = $true
        if ($Dim) { $l.ForeColor = [System.Drawing.SystemColors]::GrayText }
        $Parent.Controls.Add($l)
        $l
    }

    # A block of routing rows on a tab page: a header line, then one row per output with a button per
    # input plus "-" (off). $Rows = how many, $Layer = vid / aud / aux. Returns the y below the block.
    $addBlock = {
        param($Parent, [int]$Top, [string]$Heading, [string]$Layer, [int]$Rows, [int]$RowHeight = 30, [bool]$Lamps = $false, [int]$Skip = 0)
        [void](& $addLabel $Parent $Heading 26 $Top $nameWidth 'MiddleLeft' $true)
        [void](& $addLabel $Parent 'Off' $left $Top $cell 'MiddleCenter' $true)
        for ($i = 1; $i -le $state.Inputs; $i++) { [void](& $addLabel $Parent "In $i" ($left + $cell * $i) $Top $cell 'MiddleCenter' $true) }
        for ($r = 1; $r -le $Rows; $r++) {
            $y = $Top + 22 + $Skip + $RowHeight * ($r - 1)
            if ($Lamps) { $lamp = & $addLabel $Parent $dot 0 ($y + 4) 20; $lamp.ForeColor = $grey; $state.OutDots[$r] = $lamp }
            $state.RowNames["$Layer-$r"] = & $addLabel $Parent '' 22 ($y + 5) ($nameWidth + 2)
            for ($i = 0; $i -le $state.Inputs; $i++) {
                $button = New-Object System.Windows.Forms.Button
                $button.Text = if ($i) { "$i" } else { '-' }
                $button.Location = New-Object System.Drawing.Point(($left + $cell * $i + 2), $y); $button.Size = New-Object System.Drawing.Size(($cell - 4), 26)
                $button.FlatStyle = 'Flat'
                $button.Tag = @{ Layer = $Layer; Row = $r; Input = $i }
                $button.Add_Click({ param($sender, $e) & $route $sender.Tag.Layer $sender.Tag.Row $sender.Tag.Input })
                $Parent.Controls.Add($button)
                $state.Buttons["$Layer-$r-$i"] = $button
            }
        }
        $Top + 22 + $Skip + $RowHeight * $Rows
    }

    # Builds both tabs once the input, output and AUX counts are known.
    $build = {
        param($Avio)
        $state.Inputs  = @($Avio.Inputs.PSObject.Properties.Name  | Where-Object { $_ -match '^Input\d+$' }).Count
        $state.Outputs = @($Avio.Outputs.PSObject.Properties.Name | Where-Object { $_ -match '^Output\d+$' }).Count
        $state.Aux     = @($Avio.Outputs.PSObject.Properties.Name | Where-Object { $_ -match '^Aux\d+$' }).Count
        $pageWidth = [math]::Max(608, $left + $cell * ($state.Inputs + 1) + 4)

        # Video tab: the routing grid, then the list of inputs. The grid's first row routes an input
        # to every output at once, or clears them all; the output rows start below it ($Skip).
        $gridBottom = & $addBlock $pageVideo 8 'Output' 'vid' $state.Outputs 30 $true 36
        $y = 8 + 22
        [void](& $addLabel $pageVideo 'All outputs' 22 ($y + 5) ($nameWidth + 2))
        for ($i = 0; $i -le $state.Inputs; $i++) {
            $button = New-Object System.Windows.Forms.Button
            $button.Text = if ($i) { "$i" } else { '-' }
            $button.Location = New-Object System.Drawing.Point(($left + $cell * $i + 2), $y); $button.Size = New-Object System.Drawing.Size(($cell - 4), 26)
            $button.FlatStyle = 'Flat'
            $button.Tag = @{ Layer = 'all'; Row = 0; Input = $i }
            $button.Add_Click({ param($sender, $e) & $routeAll $sender.Tag.Input })
            $pageVideo.Controls.Add($button)
            $state.Buttons["all-0-$i"] = $button
        }
        $y = $gridBottom + 10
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

        # Audio tab: HDMI output audio, then the AUX outputs with their "follows video" setting.
        $y = (& $addBlock $pageAudio 8 'HDMI output audio' 'aud' $state.Outputs 30 $false)
        if ($state.Aux) {
            $y = (& $addBlock $pageAudio ($y + 12) 'AUX audio output' 'aux' $state.Aux 84 $false)
            for ($a = 1; $a -le $state.Aux; $a++) {
                $rowY = $y - 84 * ($state.Aux - $a + 1) + 28
                # third line: mute and volume of the AUX output
                $mute = New-Object System.Windows.Forms.CheckBox
                $mute.Text = 'Mute'; $mute.Location = New-Object System.Drawing.Point($left, ($rowY + 27)); $mute.Size = New-Object System.Drawing.Size(60, 20)
                $mute.Tag = $a
                $mute.Add_Click({ param($sender, $e) & $setMute $sender.Tag $sender.Checked })
                [void](& $addLabel $pageAudio 'Volume' ($left + 70) ($rowY + 28) 46)
                $volume = New-Object System.Windows.Forms.NumericUpDown
                $volume.Minimum = -80; $volume.Maximum = 20; $volume.Location = New-Object System.Drawing.Point(($left + 118), ($rowY + 26)); $volume.Size = New-Object System.Drawing.Size(56, 22)
                $set = New-Object System.Windows.Forms.Button
                $set.Text = 'Set'; $set.Location = New-Object System.Drawing.Point(($left + 180), ($rowY + 25)); $set.Size = New-Object System.Drawing.Size(50, 24)
                $set.Tag = $a
                $set.Add_Click({ param($sender, $e) & $setVolume $sender.Tag ([int]$state.VolBox[$sender.Tag].Value) })
                $pageAudio.Controls.AddRange(@($mute, $volume, $set))
                $state.MuteBox[$a] = $mute; $state.VolBox[$a] = $volume
                $box = New-Object System.Windows.Forms.CheckBox
                $box.Text = 'Follows the video of'; $box.Location = New-Object System.Drawing.Point($left, $rowY); $box.Size = New-Object System.Drawing.Size(132, 20)
                $box.Tag = $a
                $box.Add_Click({ param($sender, $e) & $setAfv $sender.Tag $sender.Checked })
                $pick = New-Object System.Windows.Forms.ComboBox
                $pick.DropDownStyle = 'DropDownList'; $pick.Location = New-Object System.Drawing.Point(($left + 134), ($rowY - 1)); $pick.Size = New-Object System.Drawing.Size(186, 22)
                $pick.Tag = $a
                for ($o = 1; $o -le $state.Outputs; $o++) { [void]$pick.Items.Add("Out $o") }
                $pick.Add_SelectionChangeCommitted({ param($sender, $e) & $setAfvOutput $sender.Tag ($sender.SelectedIndex + 1) })
                $pageAudio.Controls.AddRange(@($box, $pick))
                $state.AfvBox[$a] = $box; $state.AfvSel[$a] = $pick
            }
        }
        [void](& $addLabel $pageAudio 'An AUX output that follows video takes its audio from that output''s video route, so its buttons are greyed out.' 0 ($y + 8) $pageWidth 'MiddleLeft' $true)
        $state.AudNote = & $addLabel $pageAudio '' 0 ($y + 28) $pageWidth 'MiddleLeft' $true
        $audioHeight = $y + 54

        # Config tab: a name box per input and per output (HDMI and AUX), Apply / Undo, and Reboot.
        $nameBox = {
            param([string]$Port, [string]$Label, [int]$X, [int]$Y)
            [void](& $addLabel $pageConfig $Label $X ($Y + 3) 50)
            $box = New-Object System.Windows.Forms.TextBox
            $box.Location = New-Object System.Drawing.Point(($X + 52), $Y); $box.Size = New-Object System.Drawing.Size(226, 22); $box.MaxLength = 60
            $pageConfig.Controls.Add($box)
            $state.NameBoxes[$Port] = $box
        }
        [void](& $addLabel $pageConfig 'Input names' 0 8 280 'MiddleLeft' $true)
        [void](& $addLabel $pageConfig 'Output names' 304 8 280 'MiddleLeft' $true)
        for ($i = 1; $i -le $state.Inputs; $i++)  { & $nameBox "Input$i"  "In $i"  0   (30 + 26 * ($i - 1)) }
        for ($o = 1; $o -le $state.Outputs; $o++) { & $nameBox "Output$o" "Out $o" 304 (30 + 26 * ($o - 1)) }
        for ($a = 1; $a -le $state.Aux; $a++)     { & $nameBox "Aux$a"    "AUX $a" 304 (30 + 26 * ($state.Outputs + $a - 1)) }
        $y = 30 + 26 * [math]::Max($state.Inputs, $state.Outputs + $state.Aux) + 10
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
        [void](& $addLabel $pageConfig 'Names are saved on the switcher. A name you are editing is left alone until you Apply or Undo.' 0 ($y + 34) $pageWidth 'MiddleLeft' $true)
        $configHeight = $y + 60

        $pageHeight = [math]::Max([math]::Max($videoHeight, $audioHeight), $configHeight)
        $tabs.Size = New-Object System.Drawing.Size(($pageWidth + 20), ($pageHeight + 36))
        $log.Location = New-Object System.Drawing.Point(16, ($tabs.Bottom + 8)); $log.Size = New-Object System.Drawing.Size($tabs.Width, 96)
        $lblStatus.Location = New-Object System.Drawing.Point(16, ($log.Bottom + 6)); $lblStatus.Size = New-Object System.Drawing.Size($tabs.Width, 16)
        $title.Size = New-Object System.Drawing.Size($tabs.Width, 18); $info.Size = New-Object System.Drawing.Size($tabs.Width, 16)
        $dialog.ClientSize = New-Object System.Drawing.Size(($tabs.Width + 32), ($lblStatus.Bottom + 10))
        $state.Built = $true
    }

    # Highlights the button of the routed input on one row.
    $showRoute = {
        param([string]$Layer, [int]$Row, [int]$Routed, [bool]$Locked = $false)
        $state.Routes["$Layer-$Row"] = $Routed
        for ($i = 0; $i -le $state.Inputs; $i++) {
            $button = $state.Buttons["$Layer-$Row-$i"]
            $button.Enabled = -not $Locked
            if ($i -eq $Routed) { $button.BackColor = if ($i) { $blue } else { [System.Drawing.Color]::Gainsboro }; $button.ForeColor = if ($i) { [System.Drawing.Color]::White } else { [System.Drawing.SystemColors]::ControlText } }
            else { $button.BackColor = [System.Drawing.SystemColors]::Control; $button.ForeColor = [System.Drawing.SystemColors]::ControlText }
        }
    }
    $sourceNumber = { param($Source) if ("$Source" -match '^Input\s*(\d+)$') { [int]$Matches[1] } else { 0 } }

    # Reads routes and input/output status from the switcher and shows them.
    $refresh = {
        $avio = & $read 'AvioV2'
        if ($null -eq $avio) { $lblStatus.Text = "No answer from $Address  ($((Get-Date).ToString('HH:mm:ss')))"; return $false }
        if (-not $state.Built) { & $build $avio }
        $noBreakaway = $false
        $routing = & $read 'AvMatrixRoutingV2'
        if ($null -eq $routing) { $lblStatus.Text = "No answer from $Address  ($((Get-Date).ToString('HH:mm:ss')))"; return $false }
        for ($i = 1; $i -le $state.Inputs; $i++) {
            $in = $avio.Inputs."Input$i"; $port = $in.InputInfo.Ports.Port1
            $state.InDots[$i].ForeColor = if ($port.IsSyncDetected -eq $true) { $green } else { $grey }
            $resolution = if ($port.IsSyncDetected -eq $true -and "$($port.CurrentResolution)".Trim() -and "$($port.CurrentResolution)" -notmatch '^0x0') { "   $($port.CurrentResolution)" } else { '' }
            $state.InNames[$i].Text = "In $i   $($in.UserSpecifiedName)$resolution"
        }
        for ($o = 1; $o -le $state.Outputs; $o++) {
            $out = $avio.Outputs."Output$o"
            $state.OutDots[$o].ForeColor = if ($out.OutputInfo.Ports.Port1.IsSinkConnected -eq $true) { $green } else { $grey }
            $state.RowNames["vid-$o"].Text = "$o   $($out.UserSpecifiedName)"
            $state.RowNames["aud-$o"].Text = "$o   $($out.UserSpecifiedName)"
            # An output with nothing routed is left out of the reply.
            $entry = $routing.Routes."Output$o"
            & $showRoute 'vid' $o (& $sourceNumber $entry.VideoSource)
            # HDMI audio can be routed apart from video only where the switcher says so for that output.
            $breakaway = ($out.Capabilities.IsAudioRoutingSupported -eq $true)
            if (-not $breakaway) { $noBreakaway = $true }
            & $showRoute 'aud' $o (& $sourceNumber $entry.AudioSource) (-not $breakaway)
        }
        $state.AudNote.Text = if ($noBreakaway) { 'This switcher does not route HDMI audio apart from video: HDMI output audio is shown only, and follows the video route.' } else { '' }
        # "All outputs" lights up only when every output has the same input (or none has one).
        $same = @(1..$state.Outputs | ForEach-Object { $state.Routes["vid-$_"] } | Select-Object -Unique)
        & $showRoute 'all' 0 $(if ($same.Count -eq 1) { [int]$same[0] } else { -1 })
        for ($a = 1; $a -le $state.Aux; $a++) {
            $aux = $avio.Outputs."Aux$a"; $port = $aux.OutputInfo.Ports.Port1
            $state.AuxMute[$a] = ($port.Audio.Mute -eq $true)
            $state.AuxVol[$a]  = [int]$port.Audio.Volume
            $state.MuteBox[$a].Checked = $state.AuxMute[$a]
            $box = $state.VolBox[$a]
            if (-not $box.Focused) {      # a level being typed is left alone
                if ($state.AuxVol[$a] -lt $box.Minimum) { $box.Minimum = $state.AuxVol[$a] }
                if ($state.AuxVol[$a] -gt $box.Maximum) { $box.Maximum = $state.AuxVol[$a] }
                $box.Value = $state.AuxVol[$a]
            }
            $follows = ($port.IsAudioFollowVideoEnabled -eq $true)
            $state.AfvOn[$a] = $follows
            $state.RowNames["aux-$a"].Text = "AUX $a   $($aux.UserSpecifiedName)"
            $state.AfvBox[$a].Checked = $follows
            $selected = if ("$($port.AudioFollowVideoSelected)" -match '^Output(\d+)$') { [int]$Matches[1] } else { 0 }
            if (-not $state.AfvSel[$a].DroppedDown) { $state.AfvSel[$a].SelectedIndex = $selected - 1 }
            & $showRoute 'aux' $a (& $sourceNumber $routing.Routes."Aux$a".AudioSource) $follows
        }
        foreach ($port in @($state.NameBoxes.Keys)) {
            $group = if ($port -like 'Input*') { $avio.Inputs } else { $avio.Outputs }
            $state.Names[$port] = "$($group.$port.UserSpecifiedName)"
            $box = $state.NameBoxes[$port]
            if (-not $box.Modified -and $box.Text -ne $state.Names[$port]) { $box.Text = $state.Names[$port]; $box.Modified = $false }
        }
        $mode = if ($routing.IsAutomaticRoutingEnabled -eq $true) { '   Automatic routing is ON on the switcher: it may change routes itself.' } else { '' }
        $lblStatus.Text = "Green dot beside an output = display connected.   Read $((Get-Date).ToString('HH:mm:ss')).$mode"
        $true
    }

    # Runs one change: send it, read back, log what the switcher now reports. $Check returns $true when it took.
    $change = {
        param([string]$What, [string]$Json, [scriptblock]$Check)
        if ($state.Busy -or -not $state.Session) { return }
        $state.Busy = $true
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            $code = & $post $Json
            Start-Sleep -Milliseconds 500
            [void](& $refresh)
            if ($code -ne 200) { & $note "$What   refused by the switcher (HTTP $code)" }
            elseif (& $Check) { & $note "$What   OK" }
            else { & $note "$What   sent, but the switcher does not report it" }
        }
        catch { & $note "$What   failed: $($_.Exception.Message)" }
        finally { $state.Busy = $false; $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
    }

    # A routing button was clicked.
    $route = {
        param([string]$Layer, [int]$Row, [int]$Number)
        $source = if ($Number) { "Input$Number" } else { 'No Source' }
        $target = switch ($Layer) { 'vid' { "Out $Row video" } 'aud' { "Out $Row audio" } default { "AUX $Row" } }
        $what   = if ($Number) { "$target <- In $Number" } else { "$target cleared" }
        $key    = if ($Layer -eq 'aux') { "Aux$Row" } else { "Output$Row" }
        $field  = if ($Layer -eq 'vid') { 'VideoSource' } else { 'AudioSource' }
        $json   = '{"AvMatrixRoutingV2":{"Routes":{"' + $key + '":{"' + $field + '":"' + $source + '"}}}}'
        $state.Want = @{ Key = "$Layer-$Row"; Value = $Number }
        & $change $what $json { $state.Routes[$state.Want.Key] -eq $state.Want.Value }
    }

    # An "All outputs" button was clicked: the same input (or none) to every output, in one go.
    $routeAll = {
        param([int]$Number)
        $source = if ($Number) { "Input$Number" } else { 'No Source' }
        $routes = @(1..$state.Outputs | ForEach-Object { '"Output' + $_ + '":{"VideoSource":"' + $source + '"}' }) -join ','
        $state.Want = $Number
        $what = if ($Number) { "All outputs <- In $Number" } else { 'All outputs cleared' }
        & $change $what ('{"AvMatrixRoutingV2":{"Routes":{' + $routes + '}}}') { -not @(1..$state.Outputs | Where-Object { $state.Routes["vid-$_"] -ne $state.Want }).Count }
    }

    # Mute was ticked or unticked for an AUX output.
    $setMute = {
        param([int]$Aux, [bool]$On)
        $json = '{"AvioV2":{"Outputs":{"Aux' + $Aux + '":{"OutputInfo":{"Ports":{"Port1":{"Audio":{"Mute":' + $(if ($On) { 'true' } else { 'false' }) + '}}}}}}}}'
        $state.Want = @{ Key = $Aux; Value = $On }
        & $change "AUX $Aux mute $(if ($On) { 'ON' } else { 'OFF' })" $json { $state.AuxMute[$state.Want.Key] -eq $state.Want.Value }
    }

    # Set was pressed beside an AUX output's volume.
    $setVolume = {
        param([int]$Aux, [int]$Level)
        $json = '{"AvioV2":{"Outputs":{"Aux' + $Aux + '":{"OutputInfo":{"Ports":{"Port1":{"Audio":{"Volume":' + $Level + '}}}}}}}}'
        $state.Want = @{ Key = $Aux; Value = $Level }
        $dialog.ActiveControl = $null      # so the read-back can show in the box
        & $change "AUX $Aux volume $Level" $json { $state.AuxVol[$state.Want.Key] -eq $state.Want.Value }
    }

    # "Follows the video of" was ticked or unticked for an AUX output.
    $setAfv = {
        param([int]$Aux, [bool]$On)
        $json = '{"AvioV2":{"Outputs":{"Aux' + $Aux + '":{"OutputInfo":{"Ports":{"Port1":{"IsAudioFollowVideoEnabled":' + $(if ($On) { 'true' } else { 'false' }) + '}}}}}}}'
        $state.Want = @{ Key = $Aux; Value = $On }
        & $change "AUX $Aux follows video $(if ($On) { 'ON' } else { 'OFF' })" $json { $state.AfvOn[$state.Want.Key] -eq $state.Want.Value }
    }

    # The output an AUX follows was picked.
    $setAfvOutput = {
        param([int]$Aux, [int]$Output)
        $json = '{"AvioV2":{"Outputs":{"Aux' + $Aux + '":{"OutputInfo":{"Ports":{"Port1":{"AudioFollowVideoSelected":"Output' + $Output + '"}}}}}}}'
        $state.Want = @{ Key = $Aux; Value = $Output }
        & $change "AUX $Aux follows the video of Out $Output" $json { ($state.AfvSel[$state.Want.Key].SelectedIndex + 1) -eq $state.Want.Value }
    }

    # Apply Names: sends every name that differs from what the switcher has, in one go.
    $applyNames = {
        $inputs = @(); $outputs = @(); $wanted = @{}
        foreach ($port in @($state.NameBoxes.Keys | Sort-Object)) {
            $new = $state.NameBoxes[$port].Text.Trim()
            if ($new -eq "$($state.Names[$port])") { $state.NameBoxes[$port].Modified = $false; continue }
            if (-not $new) { & $note "${port}: a name cannot be empty, left as '$($state.Names[$port])'"; continue }
            $wanted[$port] = $new
            $entry = '"' + $port + '":{"UserSpecifiedName":"' + ($new -replace '\\', '\\' -replace '"', '\"') + '"}'
            if ($port -like 'Input*') { $inputs += $entry } else { $outputs += $entry }
        }
        if (-not $wanted.Count) { & $note 'No names changed.'; return }
        $parts = @()
        if ($inputs)  { $parts += '"Inputs":{' + ($inputs -join ',') + '}' }
        if ($outputs) { $parts += '"Outputs":{' + ($outputs -join ',') + '}' }
        $state.Want = $wanted
        foreach ($port in $wanted.Keys) { $state.NameBoxes[$port].Modified = $false }      # so the read-back shows what the switcher now has
        $list = (@($wanted.Keys | Sort-Object | ForEach-Object { "$_ = '$($wanted[$_])'" }) -join ', ')
        & $change "Rename $list" ('{"AvioV2":{' + ($parts -join ',') + '}}') { -not @($state.Want.Keys | Where-Object { $state.Names[$_] -ne $state.Want[$_] }).Count }
    }

    # Reboot Switcher: asks first. Everything it routes drops until it is back.
    $reboot = {
        if ($state.Busy -or -not $state.Session) { return }
        $answer = [System.Windows.Forms.MessageBox]::Show($dialog, "Reboot the switcher at $Address ?`n`nVideo and Audio will be lost while the device reboots. This may take up to 5 minutes to come back online.", 'Reboot Switcher', 'YesNo', 'Warning', 'Button2')
        if ($answer -ne 'Yes') { return }
        try {
            $code = & $post '{"DeviceOperations":{"Reboot":true}}'
            & $note $(if ($code -eq 200) { 'Reboot   accepted. The switcher goes quiet within a minute; the window shows "No answer" until it is back, then carries on.' } else { "Reboot   refused by the switcher (HTTP $code)" })
        }
        catch { & $note "Reboot   failed: $($_.Exception.Message)" }
    }

    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 3000
    $poll.Add_Tick({ if (-not $state.Busy -and $state.Session) { $state.Busy = $true; try { [void](& $refresh) } catch { $lblStatus.Text = "No answer from $Address (restarting or unreachable).   Tried $((Get-Date).ToString('HH:mm:ss'))." } finally { $state.Busy = $false } } })

    $dialog.Add_Shown({
        $dialog.Refresh()
        try {
            if (-not (& $connect)) { $info.Text = 'Not signed in.'; return }
            $device = & $read 'DeviceInfo'
            if ($device) {
                $info.Text = "$($device.Model)   $($device.Name)   serial $($device.SerialNumber)   firmware $($device.DeviceVersion)"
                if ("$($device.Model)" -notlike 'HD-MD*') { & $note "This is a $($device.Model), not an HD-MD switcher: routing may not work." }
            }
            else { $info.Text = 'Signed in.' }
            if (& $refresh) { $poll.Start() }
        }
        catch { $info.Text = "Could not reach ${Address}: $($_.Exception.Message)" }
    })
    $dialog.Add_FormClosed({ $poll.Stop(); if ($state.Session) { $state.Session.Logout() } })

    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $dialog.Dispose()
}
