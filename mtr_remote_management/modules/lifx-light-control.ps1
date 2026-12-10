<#
    lifx-light-control.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): On / Off, brightness, white
    temperature and colour for a LIFX light, locally over the LIFX LAN protocol (UDP 56700).
    No cloud account and no sign-in. The light opens no TCP port, so the main tool's port
    check finds nothing; the scan asks a device with no open ports for its LIFX version.

    Messages used (36-byte header, little-endian; type numbers from LIFX's LAN protocol):
      32  GetVersion        -> 33  StateVersion       vendor (1 = LIFX), product id
      14  GetHostFirmware   -> 15  StateHostFirmware  firmware major.minor
      101 LightGet          -> 107 LightState         hue, saturation, brightness, kelvin, power, label
      117 LightSetPower     -> 45  Acknowledgement    on (65535) / off (0), with a fade time
      102 LightSetColor     -> 45  Acknowledgement    hue, saturation, brightness, kelvin, fade time
    The product id gives the model name, whether the light does colour, and its white range
    (from LIFX's public products.json, vendor 1).
#>

$LifxModuleVersion = '2026.12.10-012'
$LifxPort          = 56700
$LifxFadeMs        = 300
# The colour picker's 16 custom colours, kept between picker opens and tool runs (all lights share
# them). One line of 16 numbers (Windows' 0x00BBGGRR form). Git-ignored: local UI state.
$LifxCustomColorsFile = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\lifx-custom-colours.txt'

# Product id = name | colour (1/0) | kelvin min | kelvin max. Switches (no light) are left out.
$LifxProducts = @{}
@'
1|Original|1|2500|9000
2|Original 1000|1|2500|9000
3|Color 650|1|2500|9000
10|LIFX White 800|0|2700|6500
11|LIFX White 800|0|2700|6500
12|LIFX LCMv4 White OEM (A19 LV)|0|2700|2700
13|LIFX LCMv4 White OEM (A19 HV)|0|2700|2700
14|LIFX Carbon Prototype|1|2500|9000
15|LIFX LCMv4 Color (A21)|1|2700|6500
18|LIFX White 900 (BR30)|0|2700|6500
19|LIFX White 900 (BR30)|0|2700|6500
20|LIFX Color 1000 (BR30)|1|2500|9000
21|LIFX LCMv4 Color (GU10)|1|2500|9000
22|LIFX Color 1000|1|2500|9000
23|LIFX (A19)|1|2500|9000
24|LIFX (BR30)|1|2500|9000
25|LIFX+ (A19)|1|2500|9000
26|LIFX+ (BR30)|1|2500|9000
27|LIFX (A19)|1|2500|9000
28|LIFX (BR30)|1|2500|9000
29|LIFX+ (A19)|1|2500|9000
30|LIFX+ (BR30)|1|2500|9000
31|LIFX Z|1|2500|9000
32|LIFX Z|1|2500|9000
33|LIFX Downlight|1|2500|9000
36|LIFX DL|1|2500|9000
37|LIFX DL|1|2500|9000
38|LIFX Beam|1|2500|9000
39|LIFX Downlight White to Warm|0|2500|9000
40|LIFX Downlight Colour|1|2500|9000
43|LIFX (A19)|1|2500|9000
44|LIFX (BR30)|1|2500|9000
45|LIFX+ (A19)|1|2500|9000
46|LIFX+ (BR30)|1|2500|9000
49|LIFX Color|1|2500|9000
50|LIFX White to Warm|0|1500|4000
51|LIFX White|0|2700|2700
52|LIFX GU10|1|2500|9000
53|LIFX GU10|1|2500|9000
54|LIFX GU10 White|0|2700|2700
55|LIFX Tile|1|2500|9000
56|LIFX Beam|1|2500|9000
57|LIFX Candle Color|1|2500|9000
59|LIFX Color|1|2500|9000
60|LIFX White to Warm|0|1500|4000
61|LIFX White|0|2700|2700
62|LIFX (A19)|1|2500|9000
63|LIFX (BR30)|1|2500|9000
64|LIFX+ (A19)|1|2500|9000
65|LIFX+ (BR30)|1|2500|9000
66|LIFX White|0|2700|2700
67|LIFX Candle White to Warm|0|2200|6500
68|LIFX Candle Color|1|2500|9000
72|LIFX A19|1|1500|9000
81|LIFX Candle White to Warm|0|2200|6500
82|LIFX Filament Clear|0|2200|2200
85|LIFX Filament Amber|0|2000|2000
86|LIFX Filament Smokey|0|2200|2200
87|LIFX White|0|2700|2700
88|LIFX White|0|2700|2700
90|LIFX Clean A19 1100lm|1|2500|9000
91|LIFX Color 800lm|1|2500|9000
92|LIFX Colour 1000lm|1|2500|9000
93|LIFX Color A19 1100lm|1|2500|9000
94|LIFX Color BR30 1100lm|1|2500|9000
96|LIFX Candle White to Warm|0|2200|6500
97|LIFX Colour A19 1200lm|1|2500|9000
98|LIFX Colour BR30 1100lm|1|2500|9000
99|LIFX Clean A19 1200lm|1|2500|9000
100|LIFX Filament Clear|0|2200|2200
101|LIFX Filament Amber|0|2000|2000
102|LIFX Filament Smokey|0|2200|2200
109|LIFX Nightvision A19|1|2500|9000
110|LIFX Nightvision BR30|1|2500|9000
111|LIFX Nightvision A19|1|2500|9000
112|LIFX Nightvision BR30|1|2500|9000
113|LIFX White to Warm 800lm|0|1500|4000
114|LIFX White to Warm 1000lm|0|1500|4000
117|LIFX Z|1|1500|9000
118|LIFX Z|1|1500|9000
119|LIFX Beam|1|1500|9000
120|LIFX Beam|1|1500|9000
121|LIFX Downlight|1|1500|9000
122|LIFX Downlight|1|1500|9000
123|LIFX Mini Color|1|1500|9000
124|LIFX Mini Colour|1|1500|9000
125|LIFX Mini White to Warm|0|1500|9000
126|LIFX Mini White to Warm|0|1500|9000
127|LIFX Mini White|0|2700|2700
128|LIFX Mini White|0|2700|2700
129|LIFX Color 800|1|1500|9000
130|LIFX Colour 1000|1|1500|9000
131|LIFX White to Warm 800|0|1500|9000
132|LIFX White to Warm 1000|0|1500|9000
133|LIFX White 650|0|2700|2700
134|LIFX White 800|0|2700|2700
135|LIFX GU10 Color|1|1500|9000
136|LIFX GU10 Colour|1|1500|9000
137|LIFX Candle Color|1|1500|9000
138|LIFX Candle Colour|1|1500|9000
141|LIFX Neon|1|1500|9000
142|LIFX Neon|1|1500|9000
143|LIFX String|1|1500|9000
144|LIFX String|1|1500|9000
151|LIFX Neon Outdoor|1|1500|9000
152|LIFX Neon Outdoor|1|1500|9000
153|LIFX PAR38|1|1500|9000
154|LIFX PAR38|1|1500|9000
155|LIFX Sunshine|1|1500|9000
156|LIFX A21|1|1500|9000
161|LIFX Neon Outdoor|1|1500|9000
162|LIFX Neon Outdoor|1|1500|9000
163|LIFX A19|1|1500|9000
164|LIFX BR30|1|1500|9000
165|LIFX A19|1|1500|9000
166|LIFX BR30|1|1500|9000
167|LIFX Downlight|1|1500|9000
168|LIFX Downlight|1|1500|9000
169|LIFX A21|1|1500|9000
170|LIFX A21|1|1500|9000
171|LIFX Spot|1|1500|9000
172|LIFX Spot|1|1500|9000
173|LIFX Path|1|1500|9000
174|LIFX Path|1|1500|9000
175|LIFX PAR38|1|1500|9000
176|LIFX Ceiling|1|1500|9000
177|LIFX Ceiling|1|1500|9000
178|LIFX Downlight|1|1500|9000
179|LIFX Downlight|1|1500|9000
180|LIFX Downlight|1|1500|9000
181|LIFX Color A19|1|1500|9000
182|LIFX Color A19|1|1500|9000
185|LIFX Candle Color|1|1500|9000
186|LIFX Candle Colour|1|1500|9000
187|LIFX Candle|1|1500|9000
188|LIFX Candle|1|1500|9000
191|LIFX Everyday A19|1|2700|6500
192|LIFX Everyday A19|1|2700|6500
201|LIFX Ceiling 13x26|1|1500|9000
202|LIFX Ceiling 33x66cm|1|1500|9000
203|LIFX String|1|1500|9000
204|LIFX String|1|1500|9000
205|LIFX Neon|1|1500|9000
206|LIFX Neon|1|1500|9000
207|LIFX Everyday Lightstrip|1|2500|6500
208|LIFX Everyday Lightstrip|1|2500|6500
211|LIFX Everyday Permanent Outdoor|1|2700|6500
213|LIFX Permanent Outdoor|1|1500|9000
214|LIFX Permanent Outdoor|1|1500|9000
215|LIFX Candle Color|1|1500|9000
216|LIFX Candle Colour|1|1500|9000
217|LIFX Tube|1|1500|9000
218|LIFX Tube|1|1500|9000
219|LIFX Luna|1|1500|9000
220|LIFX Luna|1|1500|9000
221|LIFX Spot|1|1500|9000
222|LIFX Path|1|1500|9000
223|LIFX Downlight|1|1500|9000
224|LIFX Downlight|1|1500|9000
225|LIFX PAR38|1|1500|9000
229|LIFX Path|1|1000|10000
259|LIFX Path SuperColor (Round)|1|1500|9000
260|LIFX Path SuperColor (Round)|1|1500|9000
261|LIFX Spot SuperColor|1|1500|9000
262|LIFX Spot SuperColor|1|1500|9000
263|LIFX Ultra Trio Floor Lamp|1|1500|9000
264|LIFX Ultra Trio Floor Lamp|1|1500|9000
265|LIFX Ceiling 13in|1|1500|9000
266|LIFX Ceiling 33cm|1|1500|9000
267|LIFX Mirror|1|1500|9000
268|LIFX Mirror|1|1500|9000
269|LIFX Color|1|1500|9000
270|LIFX Color|1|1500|9000
271|LIFX Color|1|1500|9000
272|LIFX Color|1|1500|9000
273|LIFX Color|1|1500|9000
274|LIFX Color|1|1500|9000
275|LIFX Luna|1|1500|9000
276|LIFX Luna|1|1500|9000
279|LIFX Permanent Outdoor Intl|1|1500|9000
280|LIFX SuperColor A21|1|1500|9000
281|LIFX SuperColor A21|1|1500|9000
282|LIFX SuperColor PAR38|1|1500|9000
283|LIFX SuperColor PAR38|1|1500|9000
300|LIFX Everyday Permanent Outdoor|1|2700|6500
317|LIFX Ultra Color 800lm|1|1000|10000
318|LIFX Ultra Colour 800lm|1|1000|10000
'@ -split "`r?`n" | Where-Object { $_ } | ForEach-Object {
    $f = $_ -split '\|'
    $LifxProducts[[int]$f[0]] = [pscustomobject]@{ Name = $f[1]; Color = ($f[2] -eq '1'); KelvinMin = [int]$f[3]; KelvinMax = [int]$f[4] }
}

# One request to the light. Sends message $Type and waits for a reply of type $ReplyType.
# Returns the reply bytes, or $null when the light did not answer in time.
function Invoke-LifxRequest {
    param([string]$Address, [int]$Type, [byte[]]$Payload = @(), [int]$ReplyType, [int]$TimeoutMs = 800)
    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse($Address, [ref]$ip)) {
        try { $ip = [System.Net.Dns]::GetHostAddresses($Address) | Where-Object { $_.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1 } catch { return $null }
        if (-not $ip) { return $null }
    }
    $size   = 36 + $Payload.Length
    $packet = New-Object byte[] $size
    [BitConverter]::GetBytes([uint16]$size).CopyTo($packet, 0)
    [BitConverter]::GetBytes([uint16](1024 -bor 0x1000 -bor 0x2000)).CopyTo($packet, 2)   # protocol 1024, addressable, tagged (any light)
    $source = Get-Random -Minimum 2 -Maximum 0x7FFFFFFF
    [BitConverter]::GetBytes([uint32]$source).CopyTo($packet, 4)
    $packet[22] = if ($ReplyType -eq 45) { 0x02 } else { 0x01 }                         # ack_required / res_required
    $packet[23] = [byte](Get-Random -Minimum 0 -Maximum 256)
    [BitConverter]::GetBytes([uint16]$Type).CopyTo($packet, 32)
    if ($Payload.Length) { $Payload.CopyTo($packet, 36) }

    $udp = New-Object System.Net.Sockets.UdpClient(0)
    try {
        $endPoint = New-Object System.Net.IPEndPoint($ip, $LifxPort)
        $deadline = (Get-Date).AddMilliseconds($TimeoutMs)
        $sends = 0
        while ((Get-Date) -lt $deadline) {
            if ($sends -lt 3) { [void]$udp.Send($packet, $packet.Length, $endPoint); $sends++ }   # UDP: send again if the first is lost
            $wait = [math]::Min(250, [int]($deadline - (Get-Date)).TotalMilliseconds)
            if ($wait -le 0) { break }
            if (-not $udp.Client.Poll($wait * 1000, [System.Net.Sockets.SelectMode]::SelectRead)) { continue }
            $from  = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
            $reply = $udp.Receive([ref]$from)
            while ($reply) {
                if ($reply.Length -ge 36 -and [BitConverter]::ToUInt32($reply, 4) -eq $source -and [BitConverter]::ToUInt16($reply, 32) -eq $ReplyType) { return , $reply }
                $reply = $null
                if ($udp.Available -gt 0) { $reply = $udp.Receive([ref]$from) }
            }
        }
        $null
    }
    catch { $null }
    finally { $udp.Close() }
}

# The light's colour and power now: Hue 0-360, Saturation / Brightness 0-100, Kelvin, Power,
# Label and the MAC it reports. $null when it does not answer.
function Get-LifxState {
    param([string]$Address, [int]$TimeoutMs = 800)
    $r = Invoke-LifxRequest -Address $Address -Type 101 -ReplyType 107 -TimeoutMs $TimeoutMs
    if (-not $r -or $r.Length -lt 80) { return $null }
    [pscustomobject]@{
        Hue        = [math]::Round([BitConverter]::ToUInt16($r, 36) * 360 / 65535)
        Saturation = [math]::Round([BitConverter]::ToUInt16($r, 38) * 100 / 65535)
        Brightness = [math]::Round([BitConverter]::ToUInt16($r, 40) * 100 / 65535)
        Kelvin     = [int][BitConverter]::ToUInt16($r, 42)
        Power      = ([BitConverter]::ToUInt16($r, 46) -gt 0)
        Label      = [System.Text.Encoding]::UTF8.GetString($r, 48, 32).Trim([char]0).Trim()
        Mac        = ($r[8..13] | ForEach-Object { $_.ToString('X2') }) -join ':'
    }
}

# For the main tool's scan and for this window: Name, Model, Firmware, MAC and what the light can
# do. $null when the address is not a LIFX light.
function Get-LifxInfo {
    param([string]$Address, [int]$TimeoutMs = 800)
    $v = Invoke-LifxRequest -Address $Address -Type 32 -ReplyType 33 -TimeoutMs $TimeoutMs
    if (-not $v -or $v.Length -lt 48 -or [BitConverter]::ToUInt32($v, 36) -ne 1) { return $null }
    $productId = [int][BitConverter]::ToUInt32($v, 40)
    $product   = $LifxProducts[$productId]
    $fw = Invoke-LifxRequest -Address $Address -Type 14 -ReplyType 15 -TimeoutMs $TimeoutMs
    $state = Get-LifxState -Address $Address -TimeoutMs $TimeoutMs
    [pscustomobject]@{
        Name      = $(if ($state) { $state.Label })
        Model     = $(if ($product) { $product.Name } else { "LIFX product $productId" })
        ProductId = $productId
        Firmware  = $(if ($fw -and $fw.Length -ge 56) { '{0}.{1}' -f [BitConverter]::ToUInt16($fw, 54), [BitConverter]::ToUInt16($fw, 52) })
        Mac       = $(if ($state) { $state.Mac })
        Color     = $(if ($product) { $product.Color } else { $true })
        KelvinMin = $(if ($product) { $product.KelvinMin } else { 1500 })
        KelvinMax = $(if ($product) { $product.KelvinMax } else { 9000 })
        State     = $state
    }
}

# On or off, with a fade. $true when the light acknowledged it.
function Set-LifxPower {
    param([string]$Address, [bool]$On, [int]$FadeMs = $LifxFadeMs)
    $payload = New-Object byte[] 6
    [BitConverter]::GetBytes([uint16]$(if ($On) { 65535 } else { 0 })).CopyTo($payload, 0)
    [BitConverter]::GetBytes([uint32]$FadeMs).CopyTo($payload, 2)
    $null -ne (Invoke-LifxRequest -Address $Address -Type 117 -Payload $payload -ReplyType 45)
}

# Colour: Hue 0-360, Saturation and Brightness 0-100, Kelvin (used when Saturation is 0).
# $true when the light acknowledged it.
function Set-LifxColor {
    param([string]$Address, [double]$Hue, [double]$Saturation, [double]$Brightness, [int]$Kelvin, [int]$FadeMs = $LifxFadeMs)
    $payload = New-Object byte[] 13
    [BitConverter]::GetBytes([uint16][math]::Round(($Hue % 360) * 65535 / 360)).CopyTo($payload, 1)
    [BitConverter]::GetBytes([uint16][math]::Round([math]::Max(0.0, [math]::Min(100.0, $Saturation)) * 655.35)).CopyTo($payload, 3)
    [BitConverter]::GetBytes([uint16][math]::Round([math]::Max(0.0, [math]::Min(100.0, $Brightness)) * 655.35)).CopyTo($payload, 5)
    [BitConverter]::GetBytes([uint16][math]::Max(1000, [math]::Min(10000, $Kelvin))).CopyTo($payload, 7)
    [BitConverter]::GetBytes([uint32]$FadeMs).CopyTo($payload, 9)
    $null -ne (Invoke-LifxRequest -Address $Address -Type 102 -Payload $payload -ReplyType 45)
}

# The Windows colour picker, called directly. Windows Forms' ColorDialog gives the custom colours
# back only on OK, so colours added and then closed with Cancel were lost. Windows itself writes
# them into the list it is given, so Show copies that list back on OK and on Cancel.
# Show returns the picked colour as 0x00BBGGRR, or -1 for Cancel; $Custom (16 colours) is updated.
if (-not ('LifxColorPicker' -as [type])) {
    Add-Type -TypeDefinition @"
using System; using System.Runtime.InteropServices;
public static class LifxColorPicker {
    [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
    struct CHOOSECOLOR {
        public int lStructSize; public IntPtr hwndOwner; public IntPtr hInstance; public int rgbResult;
        public IntPtr lpCustColors; public int Flags; public IntPtr lCustData; public IntPtr lpfnHook; public IntPtr lpTemplateName;
    }
    [DllImport("comdlg32.dll", CharSet = CharSet.Unicode)] static extern bool ChooseColorW(ref CHOOSECOLOR cc);
    public static int Show(IntPtr owner, int initial, int[] custom) {
        IntPtr list = Marshal.AllocCoTaskMem(16 * 4);
        try {
            Marshal.Copy(custom, 0, list, 16);
            CHOOSECOLOR cc = new CHOOSECOLOR();
            cc.lStructSize = Marshal.SizeOf(typeof(CHOOSECOLOR));
            cc.hwndOwner = owner; cc.rgbResult = initial; cc.lpCustColors = list;
            cc.Flags = 0x1 | 0x2;     // CC_RGBINIT (start on 'initial') | CC_FULLOPEN (custom colour part open)
            bool ok = ChooseColorW(ref cc);
            Marshal.Copy(list, custom, 0, 16);
            return ok ? cc.rgbResult : -1;
        }
        finally { Marshal.FreeCoTaskMem(list); }
    }
}
"@
}

# The saved custom colours for the colour picker, or $null when there are none (or the file is bad).
function Get-LifxCustomColors {
    try {
        if (-not (Test-Path -LiteralPath $LifxCustomColorsFile)) { return $null }
        $values = @(([System.IO.File]::ReadAllText($LifxCustomColorsFile)).Trim() -split ',' | ForEach-Object { [int]$_.Trim() })
        if ($values.Count -ne 16) { return $null }
        , [int[]]$values
    } catch { $null }
}

function Save-LifxCustomColors {
    param([int[]]$Colors)
    try {
        if (-not $Colors -or $Colors.Count -ne 16) { return }
        [System.IO.File]::WriteAllText($LifxCustomColorsFile, ($Colors -join ','), [System.Text.Encoding]::ASCII)
    } catch { }
}

# The state as one line, for example "On, 80 %, white 4000 K" or "Off, 50 %, colour hue 240, sat 100 %".
function Get-LifxStateText {
    param($State)
    if (-not $State) { return 'no answer from the light' }
    $what = if ($State.Saturation -gt 0) { "colour hue $($State.Hue), sat $($State.Saturation) %" } else { "white $($State.Kelvin) K" }
    '{0}, {1} %, {2}' -f $(if ($State.Power) { 'On' } else { 'Off' }), $State.Brightness, $what
}

# The light's colour as RGB, for the window's colour square and the colour picker. HSV to RGB;
# a white light (saturation 0) is drawn from its kelvin: warm = yellow, cool = blue-white.
function ConvertTo-LifxRgb {
    param([double]$Hue, [double]$Saturation, [double]$Brightness, [int]$Kelvin)
    $v = [math]::Max(0.0, [math]::Min(1.0, $Brightness / 100))      # 1.0, not 1: [math]::Min(1, 0.7) is the whole-number Min and gives 1
    if ($Saturation -gt 0) {
        $h = ($Hue % 360) / 60; $c = $v * $Saturation / 100; $x = $c * (1 - [math]::Abs(($h % 2) - 1)); $m = $v - $c
        $rgb = switch ([math]::Floor($h) % 6) { 0 { $c, $x, 0 } 1 { $x, $c, 0 } 2 { 0, $c, $x } 3 { 0, $x, $c } 4 { $x, 0, $c } default { $c, 0, $x } }
        return [System.Drawing.Color]::FromArgb([int](($rgb[0] + $m) * 255), [int](($rgb[1] + $m) * 255), [int](($rgb[2] + $m) * 255))
    }
    $t = [math]::Max(0.0, [math]::Min(1.0, ($Kelvin - 2000) / 5000))
    [System.Drawing.Color]::FromArgb([int](255 * $v), [int]((190 + 65 * $t) * $v), [int]((120 + 135 * $t) * $v))
}

function Show-LifxControl {
    param([string]$Address, [string]$Name, $Owner)

    $writeLog = { param($Text) try { [MtrToolWindows]::Log("[lifx] $Address $Text") } catch { } }

    $info = Get-LifxInfo -Address $Address
    $canColor  = if ($info) { $info.Color } else { $true }
    $kelvinMin = if ($info) { $info.KelvinMin } else { 1500 }
    $kelvinMax = if ($info) { $info.KelvinMax } else { 9000 }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = "Light Control - $Name"
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(360, 444)

    $title           = New-Object System.Windows.Forms.Label
    # The light's own name (its LIFX label) when it answered; the register / scan name is in the title bar.
    $title.Text      = $(if ($info -and $info.Name) { $info.Name } else { $Name }) + "   ($Address)"
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(328, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $title.AutoEllipsis = $true

    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = $(if ($info) { "$($info.Model)   firmware $($info.Firmware)   -   " } else { '' }) + "Version $LifxModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(328, 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $state           = New-Object System.Windows.Forms.Label
    $state.ForeColor = [System.Drawing.SystemColors]::GrayText
    $state.Location  = New-Object System.Drawing.Point(16, 50)
    $state.Size      = New-Object System.Drawing.Size(296, 16)
    $state.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $state.Text      = 'Reading status...'

    # The light's colour as a small square beside the status line.
    $swatch             = New-Object System.Windows.Forms.Panel
    $swatch.Location    = New-Object System.Drawing.Point(320, 48)
    $swatch.Size        = New-Object System.Drawing.Size(24, 20)
    $swatch.BorderStyle = 'FixedSingle'

    $lblBright          = New-Object System.Windows.Forms.Label
    $lblBright.Location = New-Object System.Drawing.Point(16, 120)
    $lblBright.Size     = New-Object System.Drawing.Size(328, 16)
    $barBright               = New-Object System.Windows.Forms.TrackBar
    $barBright.Location      = New-Object System.Drawing.Point(10, 138)
    $barBright.Size          = New-Object System.Drawing.Size(340, 45)
    $barBright.Minimum       = 1
    $barBright.Maximum       = 100
    $barBright.TickFrequency = 10
    $barBright.SmallChange   = 1
    $barBright.LargeChange   = 10

    $lblKelvin          = New-Object System.Windows.Forms.Label
    $lblKelvin.Location = New-Object System.Drawing.Point(16, 186)
    $lblKelvin.Size     = New-Object System.Drawing.Size(328, 16)
    $barKelvin               = New-Object System.Windows.Forms.TrackBar
    $barKelvin.Location      = New-Object System.Drawing.Point(10, 204)
    $barKelvin.Size          = New-Object System.Drawing.Size(340, 45)
    $barKelvin.Minimum       = $kelvinMin
    $barKelvin.Maximum       = [math]::Max($kelvinMin + 1, $kelvinMax)
    $barKelvin.TickFrequency = 500
    $barKelvin.SmallChange   = 100
    $barKelvin.LargeChange   = 500
    $barKelvin.Enabled       = ($kelvinMax -gt $kelvinMin)

    $log            = New-Object System.Windows.Forms.TextBox
    $log.Multiline  = $true
    $log.ReadOnly   = $true
    $log.ScrollBars = 'Vertical'
    $log.BackColor  = [System.Drawing.SystemColors]::Window
    $log.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $log.Location   = New-Object System.Drawing.Point(16, 326)
    $log.Size       = New-Object System.Drawing.Size(328, 106)
    $dialog.Controls.AddRange(@($title, $versionLine, $state, $swatch, $lblBright, $barBright, $lblKelvin, $barKelvin, $log))

    # The last colour read from the light (or set here), so a slider change keeps the rest.
    $now = @{ Hue = 0; Saturation = 0; Brightness = 100; Kelvin = [math]::Max($kelvinMin, [math]::Min($kelvinMax, 3500)) }

    $addLog = {
        param($What, $Result)
        $line = '{0}  {1,-7} {2}' -f (Get-Date).ToString('HH:mm:ss'), $What, $Result
        $log.AppendText($line + "`r`n")
        & $writeLog "$What $Result"
    }
    $setLabels = {
        $lblBright.Text = "Brightness: $($barBright.Value) %"
        $lblKelvin.Text = if ($barKelvin.Enabled) { "White: $($barKelvin.Value) K   ($kelvinMin - $kelvinMax K)" } else { "White: $kelvinMin K (fixed)" }
    }
    $showState = {
        param($s)
        $state.Text = 'Light: ' + (Get-LifxStateText -State $s)
        if (-not $s) { $swatch.BackColor = [System.Drawing.SystemColors]::Control; return }
        $swatch.BackColor = if ($s.Power) { ConvertTo-LifxRgb -Hue $s.Hue -Saturation $s.Saturation -Brightness 100 -Kelvin $s.Kelvin } else { [System.Drawing.Color]::Black }   # full value: only Off is black
    }
    # Reads the light; with $Sliders the brightness and white sliders follow it too.
    $readState = {
        param([bool]$Sliders)
        $s = Get-LifxState -Address $Address
        & $showState $s
        if ($s) {
            $now.Hue = $s.Hue; $now.Saturation = $s.Saturation; $now.Brightness = $s.Brightness; $now.Kelvin = $s.Kelvin; $now.Power = $s.Power
            if ($Sliders) {
                $barBright.Value = [math]::Max(1, [math]::Min(100, [int]$s.Brightness))
                $barKelvin.Value = [math]::Max($barKelvin.Minimum, [math]::Min($barKelvin.Maximum, [int]$s.Kelvin))
                & $setLabels
            }
        }
        $s
    }
    # The light reports the level part-way through a fade, so a read straight after a command shows the
    # old state; this waits for the fade to end first.
    $readAfterFade = { Start-Sleep -Milliseconds ($LifxFadeMs + 150); & $readState $false | Out-Null }
    # With $TurnOn (the colour and white buttons, not the sliders) the light is also switched on, after
    # the colour is set so it fades in at the new colour. Sent every time: the window's last read of the
    # power may be up to 3 s old. The log says "turned on" when that read had the light off.
    $applyColor = {
        param($What, [bool]$TurnOn)
        $ok = Set-LifxColor -Address $Address -Hue $now.Hue -Saturation $now.Saturation -Brightness $now.Brightness -Kelvin $now.Kelvin
        $wasOff = -not $now.Power
        if ($ok -and $TurnOn) { $ok = Set-LifxPower -Address $Address -On $true }
        & $addLog $What $(if (-not $ok) { 'ERROR: no answer' } elseif ($TurnOn -and $wasOff) { 'done, turned on' } else { 'done' })
        if ($ok) { & $readAfterFade }
    }

    $buttons = @(
        # On: an off light is switched on at its brightness. A light that is already on goes to 100 %
        # (same colour or white), so a second press gives full light. The light is read
        # first, as the window's last read may be up to 3 s old.
        @('On',     {
            $s = Get-LifxState -Address $Address
            if ($s -and $s.Power) {
                $now.Hue = $s.Hue; $now.Saturation = $s.Saturation; $now.Kelvin = $s.Kelvin; $now.Brightness = 100
                $barBright.Value = 100
                & $applyColor 'On (was on) 100 %'
                return
            }
            $ok = Set-LifxPower -Address $Address -On $true
            & $addLog 'On' $(if ($ok) { 'done' } else { 'ERROR: no answer' }); & $readAfterFade
        }),
        @('Off',    { $ok = Set-LifxPower -Address $Address -On $false; & $addLog 'Off' $(if ($ok) { 'done' } else { 'ERROR: no answer' }); & $readAfterFade }),
        @('Colour', {
            $start = ConvertTo-LifxRgb -Hue $now.Hue -Saturation $now.Saturation -Brightness 100 -Kelvin $now.Kelvin
            [int[]]$custom = Get-LifxCustomColors
            if (-not $custom) { [int[]]$custom = @(16777215) * 16 }       # 16 white slots, as Windows starts them
            $picked = [LifxColorPicker]::Show($dialog.Handle, ([int]$start.R -bor ([int]$start.G -shl 8) -bor ([int]$start.B -shl 16)), $custom)
            Save-LifxCustomColors -Colors $custom                         # kept on OK and on Cancel
            if ($picked -ge 0) {
                # RGB to HSV: hue and saturation from the pick; brightness stays the slider's.
                $c = [System.Drawing.Color]::FromArgb($picked -band 0xFF, ($picked -shr 8) -band 0xFF, ($picked -shr 16) -band 0xFF)
                $max = [math]::Max($c.R, [math]::Max($c.G, $c.B)); $min = [math]::Min($c.R, [math]::Min($c.G, $c.B))
                $now.Hue = [math]::Round($c.GetHue())
                $now.Saturation = if ($max -gt 0) { [math]::Round(100 * ($max - $min) / $max) } else { 0 }
                & $applyColor ("Colour #{0:X2}{1:X2}{2:X2}" -f $c.R, $c.G, $c.B) $true
            }
        }),
        @('Status', { $s = & $readState $true; & $addLog 'Status' (Get-LifxStateText -State $s) })
    )
    for ($i = 0; $i -lt $buttons.Count; $i++) {
        $button          = New-Object System.Windows.Forms.Button
        $button.Text     = $buttons[$i][0]
        $button.Size     = New-Object System.Drawing.Size(76, 28)
        $button.Location = New-Object System.Drawing.Point((16 + 84 * $i), 80)
        $button.Add_Click($buttons[$i][1])
        if ($buttons[$i][0] -eq 'Colour' -and -not $canColor) { $button.Enabled = $false }
        $dialog.Controls.Add($button)
    }

    $tips = New-Object System.Windows.Forms.ToolTip

    # White presets under the white slider, warm to cool, at the slider's brightness; each moves the
    # white slider too. The kelvin is held to the light's own range; on a light with one fixed white
    # they are greyed out.
    $whitePresets = @(@('Warm White', 2700), @('Neutral', 4000), @('Daylight', 5500), @('Cool White', 6500))
    for ($i = 0; $i -lt $whitePresets.Count; $i++) {
        $button          = New-Object System.Windows.Forms.Button
        $button.Text     = $whitePresets[$i][0]
        $button.Size     = New-Object System.Drawing.Size(76, 28)
        $button.Location = New-Object System.Drawing.Point((16 + 84 * $i), 254)
        $button.Tag      = $whitePresets[$i]
        $button.Enabled  = $barKelvin.Enabled
        $tips.SetToolTip($button, "$($whitePresets[$i][1]) K")
        $button.Add_Click({
            param($sender, $e)
            $k = [math]::Max($barKelvin.Minimum, [math]::Min($barKelvin.Maximum, [int]$sender.Tag[1]))
            $barKelvin.Value = $k
            $now.Saturation = 0; $now.Kelvin = $k; $now.Brightness = $barBright.Value
            & $applyColor "$($sender.Tag[0]) $k K" $true
        })
        $dialog.Controls.Add($button)
    }

    # Colour presets on the row below: one coloured square each (name on hover), at the slider's
    # brightness. Greyed out on a white-only light.
    $colorPresets = @(
        @('Red', 0, 100), @('Orange', 30, 100), @('Yellow', 55, 100), @('Green', 120, 100),
        @('Cyan', 180, 100), @('Blue', 240, 100), @('Purple', 275, 100), @('Pink', 330, 60)
    )
    for ($i = 0; $i -lt $colorPresets.Count; $i++) {
        $p = $colorPresets[$i]
        $button           = New-Object System.Windows.Forms.Button
        $button.Size      = New-Object System.Drawing.Size(36, 28)
        $button.Location  = New-Object System.Drawing.Point((16 + 41 * $i), 288)
        $button.FlatStyle = 'Flat'
        $button.FlatAppearance.BorderColor = [System.Drawing.SystemColors]::ControlDark
        $button.BackColor = if ($canColor) { ConvertTo-LifxRgb -Hue $p[1] -Saturation $p[2] -Brightness 100 -Kelvin 3500 } else { [System.Drawing.SystemColors]::Control }
        $button.Tag       = $p
        $button.Enabled   = $canColor
        $tips.SetToolTip($button, $p[0])
        $button.Add_Click({
            param($sender, $e)
            $now.Hue = $sender.Tag[1]; $now.Saturation = $sender.Tag[2]; $now.Brightness = $barBright.Value
            & $applyColor $sender.Tag[0] $true
        })
        $dialog.Controls.Add($button)
    }

    # A slider sends when it is let go (mouse or keys), not on every step of the drag.
    $barBright.Add_ValueChanged({ & $setLabels })
    $barKelvin.Add_ValueChanged({ & $setLabels })
    # A click on the handle that does not move it sends nothing.
    $sendBright = {
        if ($barBright.Value -eq $now.Brightness) { return }
        $now.Brightness = $barBright.Value; & $applyColor "Bright $($barBright.Value) %"
    }
    $sendKelvin = {
        if ($now.Saturation -eq 0 -and $barKelvin.Value -eq $now.Kelvin) { return }
        $now.Saturation = 0; $now.Kelvin = $barKelvin.Value; & $applyColor "White $($barKelvin.Value) K"
    }
    $barBright.Add_MouseUp($sendBright); $barBright.Add_KeyUp($sendBright)
    $barKelvin.Add_MouseUp($sendKelvin); $barKelvin.Add_KeyUp($sendKelvin)

    & $setLabels
    & $writeLog $(if ($info) { "opened: $($info.Model) (product $($info.ProductId)), firmware $($info.Firmware), MAC $($info.Mac)" } else { 'opened: no answer to the LIFX version query' })

    # Follows the light while the window is open (the LIFX app or a switch may change it).
    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 3000
    $poll.Add_Tick({ & $readState $false | Out-Null })
    $dialog.Add_Shown({ & $readState $true | Out-Null; $poll.Start() })
    $dialog.Add_FormClosed({ $poll.Stop() })
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $dialog.Dispose()
}
