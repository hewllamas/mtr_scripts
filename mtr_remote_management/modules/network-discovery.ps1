<#
    network-discovery.ps1
    Author: Matt Llamas

    Module for mtr_remote_management.ps1: finds the devices on the network this PC is plugged
    into and works out what each one is, for sites that have no network register imported.
    Plan and reasoning: working_files\network-discovery-plan.md.

    Used by the main tool's <Scan This Network> (Scan button). working_files\network-discovery-test.ps1
    runs it on its own.

    A subnet this PC is on is swept by ping and ARP. A typed subnet this PC is not on (a routed
    VLAN, ConvertTo-DiscoveryNetwork) is swept by ping and a TCP check of common AV ports,
    because ARP does not cross a router: its devices have no MAC or maker.

    What a discovery does, in order:
      1. Sweep     ping every address in the subnet at once, then read this PC's ARP table.
                   The ARP table is the real answer: a device that ignores ping still has to
                   answer ARP, so it is found anyway.
      2. Scan      every address found is port-scanned at the same time (the port list is
                   handed in, so it is always the main tool's own list), with the Dante name
                   query, a NetBIOS name query and reverse DNS alongside.
      3. Identify  each open port that can say what the device is gets one read-only question:
                   web page title, SSH / FTP / Telnet / VNC banner, RTSP server, Q-SYS status,
                   PJLink greeting, Sony power query, MHI aircon status (HTTPS 51443), LIFX
                   version and name (UDP 56700, a LIFX MAC with no open port). The MAC
                   prefix gives the maker.
      4. Name      a type and a display name are worked out from all of that.

    Rules it keeps to:
      - a subnet this PC has an address on, or one the tech typed
      - a scan signs in with the default passwords so a device's own name, model, serial and
        firmware are known before it is even selected: PJLink on a
        projector, the Crestron web sign-in, the Q-SYS web API on a Core, and the Sony IP
        control on a display (no password). SSH and Windows/WinRM are still left for selection,
        because a broad WinRM login risks account lockouts and a TrustedHosts prompt per PC
      - the Screen Technics port (3001) is never questioned, because that unit accepts only two
        connections and the room's Q-SYS Core holds one
      - nothing on any device is changed

    Main entry: Invoke-NetworkDiscovery. Everything else is a step of it.
#>

$NetworkDiscoveryModuleVersion = '2026.12.10-004'

# Crestron sign-in (Get-CrestronDevice) comes from the matrix module. Guarded, so discovery still
# runs without it - just without the Crestron name/model/serial lookup.
$discoveryCrestronModule = Join-Path $PSScriptRoot 'crestron-matrix-control.ps1'
if ((Test-Path -LiteralPath $discoveryCrestronModule) -and -not (Get-Command Get-CrestronDevice -ErrorAction SilentlyContinue)) { . $discoveryCrestronModule }

# Maker from the first three bytes of the MAC. Short on purpose: AV makers and what has been seen
# on site. Entries marked (seen) were read off real devices against a network register.
$DiscoveryMacMakers = @{
    '00:60:74' = 'QSC'                 # (seen) Core 110f, TSC touch panel
    'C4:42:68' = 'Crestron'            # (seen) HD-MD8X8
    '00:10:7F' = 'Crestron'
    '00:05:A6' = 'Extron'
    '00:90:5E' = 'Biamp'
    '00:0E:DD' = 'Shure'
    '00:1B:66' = 'Sennheiser'          # (seen) mic receiver and charger
    '00:1D:C1' = 'Audinate (Dante)'
    '00:60:9F' = 'AMX'
    '00:1D:56' = 'Kramer'              # (seen) VS-88DT
    'B8:A4:4F' = 'Axis'                # (seen) P3265-V
    'AC:CC:8E' = 'Axis'
    '00:40:8C' = 'Axis'
    'B8:20:8E' = 'Panasonic'           # (seen) PT-RZ120
    'F8:4E:17' = 'Sony'                # (seen) FWD-55X80K
    '04:91:62' = 'Microchip module'    # (seen) Screen Technics Connect IP controller
    'A8:2B:DD' = 'Lenovo'              # (seen) ThinkSmart Core
    '00:04:F2' = 'Polycom'
    '00:00:0C' = 'Cisco'               # (seen) 00:00:0C:07:AC:xx is a Cisco HSRP virtual gateway
    '00:08:E3' = 'Cisco'               # (seen) network switch
    '80:5E:C0' = 'Yealink'
    '00:15:65' = 'Yealink'
    '80:1F:12' = 'BirdDog'             # (seen) NDI converter; web dashboard titled BirdDog
}

# Small compiled helper: the read-only questions of step 3, each as a task so that every device
# is asked at the same time. PowerShell script blocks cannot run on those background threads.
Add-Type -TypeDefinition @"
using System; using System.IO; using System.Net; using System.Net.Sockets; using System.Text; using System.Threading.Tasks;
public static class NetDiscoveryProbe {
    // Connects, sends 'send' if given, and returns whatever text arrives (Latin-1), or "".
    public static async Task<string> Banner(string host, int port, byte[] send, int timeoutMs) {
        try {
            using (var client = new TcpClient()) {
                var connect = client.ConnectAsync(host, port);
                if (await Task.WhenAny(connect, Task.Delay(timeoutMs)) != connect || !client.Connected) return "";
                var stream = client.GetStream();
                if (send != null && send.Length > 0) await stream.WriteAsync(send, 0, send.Length);
                var buffer = new byte[2048]; var text = new StringBuilder();
                var until = DateTime.UtcNow.AddMilliseconds(timeoutMs);
                while (DateTime.UtcNow < until && text.Length < 3000) {
                    int left = (int)(until - DateTime.UtcNow).TotalMilliseconds; if (left < 1) break;
                    var read = stream.ReadAsync(buffer, 0, buffer.Length);
                    if (await Task.WhenAny(read, Task.Delay(left)) != read) break;
                    int n = read.Result; if (n <= 0) break;
                    text.Append(Encoding.GetEncoding(28591).GetString(buffer, 0, n));
                    var soon = DateTime.UtcNow.AddMilliseconds(350);       // once something has arrived, wait only briefly for more
                    if (soon < until) until = soon;
                }
                return text.ToString();
            }
        } catch { return ""; }
    }
    // PJLink: reads the greeting; if the projector wants a password, tries each one given (a new
    // connection per try, because the greeting's random number is per connection). Returns the
    // answers to NAME, INF1 and INF2 as the projector sent them, "REFUSED" when every password was
    // refused, or "" when it did not answer. With no passwords it only asks a projector that needs none.
    public static async Task<string> PjLink(string host, string[] passwords, int timeoutMs) {
        var tries = new System.Collections.Generic.List<string>(); tries.Add(null);
        if (passwords != null) tries.AddRange(passwords);
        bool refused = false;
        for (int i = 0; i < tries.Count; i++) {
            try {
                using (var client = new TcpClient()) {
                    var connect = client.ConnectAsync(host, 4352);
                    if (await Task.WhenAny(connect, Task.Delay(timeoutMs)) != connect || !client.Connected) return "";
                    var stream = client.GetStream();
                    string greeting = await ReadUntil(stream, 1, timeoutMs);
                    string prefix = "";
                    if (greeting.StartsWith("PJLINK 1 ")) {
                        if (tries[i] == null) { if (tries.Count == 1) return "REFUSED"; continue; }     // needs a password: go on to the first one
                        string random = greeting.Substring(9).Trim();
                        using (var md5 = System.Security.Cryptography.MD5.Create()) {
                            var hash = md5.ComputeHash(Encoding.ASCII.GetBytes(random + tries[i]));
                            var hex = new StringBuilder(); foreach (byte b in hash) hex.Append(b.ToString("x2"));
                            prefix = hex.ToString();
                        }
                    }
                    else if (!greeting.StartsWith("PJLINK 0")) return "";
                    else if (tries[i] != null) return "";                                              // no password needed and already asked
                    var ask = Encoding.ASCII.GetBytes(prefix + "%1NAME ?\r%1INF1 ?\r%1INF2 ?\r");
                    await stream.WriteAsync(ask, 0, ask.Length);
                    string answer = await ReadUntil(stream, 3, timeoutMs);
                    if (!answer.Contains("ERRA")) return answer;
                    refused = true;
                }
                // Seen on a Panasonic PT-RZ120: the connection straight after a refused password is
                // refused too, even with the right one. One connection that only reads the greeting
                // clears that, so the next password gets a fair try.
                using (var spare = new TcpClient()) {
                    var again = spare.ConnectAsync(host, 4352);
                    if (await Task.WhenAny(again, Task.Delay(timeoutMs)) == again && spare.Connected) await ReadUntil(spare.GetStream(), 1, timeoutMs);
                }
            } catch { }
        }
        return refused ? "REFUSED" : "";
    }
    // Reads until 'lines' carriage returns have arrived or the time is up.
    static async Task<string> ReadUntil(NetworkStream stream, int lines, int timeoutMs) {
        var buffer = new byte[1024]; var text = new StringBuilder(); var until = DateTime.UtcNow.AddMilliseconds(timeoutMs);
        while (DateTime.UtcNow < until) {
            int seen = 0; foreach (char ch in text.ToString()) if (ch == '\r') seen++;
            if (seen >= lines || text.ToString().Contains("ERRA")) break;      // a refusal is a single line: no point waiting for more
            int left = (int)(until - DateTime.UtcNow).TotalMilliseconds; if (left < 1) break;
            var read = stream.ReadAsync(buffer, 0, buffer.Length);
            if (await Task.WhenAny(read, Task.Delay(left)) != read) break;
            int n = read.Result; if (n <= 0) break;
            text.Append(Encoding.GetEncoding(28591).GetString(buffer, 0, n));
        }
        return text.ToString();
    }
    // Fetches a web page without checking the certificate (devices use self-signed ones).
    // Returns status, Server header, WWW-Authenticate header and the start of the page, one per line.
    public static async Task<string> Http(string url, int timeoutMs) {
        try {
            ServicePointManager.SecurityProtocol |= SecurityProtocolType.Tls12;
            var request = (HttpWebRequest)WebRequest.Create(url);
            request.Method = "GET"; request.Timeout = timeoutMs; request.ReadWriteTimeout = timeoutMs; request.Proxy = null;
            request.AllowAutoRedirect = true; request.UserAgent = "mtr-remote-management";
            request.ServerCertificateValidationCallback = delegate { return true; };
            var get = request.GetResponseAsync();
            if (await Task.WhenAny(get, Task.Delay(timeoutMs)) != get) { request.Abort(); return ""; }
            HttpWebResponse response;
            try { response = (HttpWebResponse)get.Result; }
            catch (AggregateException failed) {
                var web = failed.InnerException as WebException;
                if (web == null || web.Response == null) return "";
                response = (HttpWebResponse)web.Response;                   // a 401 or 403 page still tells us the server
            }
            using (response) {
                string body = "";
                using (var reader = new StreamReader(response.GetResponseStream())) {
                    var chars = new char[8192];
                    var read = reader.ReadAsync(chars, 0, chars.Length);
                    if (await Task.WhenAny(read, Task.Delay(timeoutMs)) == read && read.Result > 0) body = new string(chars, 0, read.Result);
                }
                return (int)response.StatusCode + "\n" + (response.Headers["Server"] ?? "") + "\n" + (response.Headers["WWW-Authenticate"] ?? "") + "\n" + body;
            }
        } catch { return ""; }
    }
}
"@

# The IPv4 networks this PC has an address on (not loopback, not self-assigned), wired first.
# Each: Alias, Address, PrefixLength, Network, HostCount, Wired.
# The SNMP read community a scan tries (UDP 161). Change it if a site uses a different one.
$DiscoverySnmpCommunity = 'public'
$SnmpOidSysDescr = @(1, 3, 6, 1, 2, 1, 1, 1, 0)
$SnmpOidSysName  = @(1, 3, 6, 1, 2, 1, 1, 5, 0)

# --- Just enough SNMP v1 to GET a value or two (BER encoded by hand) ---
function ConvertTo-BerLength { param([int]$N)
    if ($N -lt 0x80) { return [byte[]]@($N) }
    $bytes = @(); $v = $N
    while ($v -gt 0) { $bytes = @([byte]($v -band 0xFF)) + $bytes; $v = [int]($v / 256) }
    [byte[]](@([byte](0x80 -bor $bytes.Count)) + $bytes)
}
function New-BerTlv { param([byte]$Tag, [byte[]]$Value) [byte[]](@($Tag) + (ConvertTo-BerLength $Value.Length) + $Value) }
function ConvertTo-BerOid { param([int[]]$Nodes)
    $out = @([byte](40 * $Nodes[0] + $Nodes[1]))
    if ($Nodes.Count -gt 2) {
        foreach ($node in $Nodes[2..($Nodes.Count - 1)]) {
            if ($node -lt 0x80) { $out += [byte]$node }
            else { $stack = @(); $v = $node; while ($v -gt 0) { $stack = @([byte]($v -band 0x7F)) + $stack; $v = $v -shr 7 }; for ($i = 0; $i -lt $stack.Count - 1; $i++) { $stack[$i] = $stack[$i] -bor 0x80 }; $out += $stack }
        }
    }
    New-BerTlv 0x06 ([byte[]]$out)
}
# A SNMP v1 GetRequest for one or more OIDs (each OID an int array).
function New-SnmpGet { param([string]$Community, $Oids)
    $varbinds = @()
    foreach ($oid in $Oids) { $varbinds += (New-BerTlv 0x30 ([byte[]]((ConvertTo-BerOid $oid) + (New-BerTlv 0x05 ([byte[]]@()))))) }
    $vblist = New-BerTlv 0x30 ([byte[]]$varbinds)
    $pdu    = New-BerTlv 0xA0 ([byte[]]((New-BerTlv 0x02 ([byte[]]@(0x01))) + (New-BerTlv 0x02 ([byte[]]@(0x00))) + (New-BerTlv 0x02 ([byte[]]@(0x00))) + $vblist))
    $ver    = New-BerTlv 0x02 ([byte[]]@(0x00))
    $comm   = New-BerTlv 0x04 ([System.Text.Encoding]::ASCII.GetBytes($Community))
    New-BerTlv 0x30 ([byte[]]($ver + $comm + $pdu))
}
# Reads the value that follows an OID in a response. OCTET STRING -> cleaned text; otherwise ''.
function Get-SnmpValue { param([byte[]]$Response, [int[]]$Oid)
    $oidBytes = ConvertTo-BerOid $Oid
    for ($i = 0; $i -le $Response.Length - $oidBytes.Length; $i++) {
        $match = $true
        for ($j = 0; $j -lt $oidBytes.Length; $j++) { if ($Response[$i + $j] -ne $oidBytes[$j]) { $match = $false; break } }
        if (-not $match) { continue }
        $k = $i + $oidBytes.Length
        if ($k + 1 -ge $Response.Length) { return '' }
        $tag = $Response[$k]; $len = [int]$Response[$k + 1]; $valStart = $k + 2
        if ($len -ge 0x80) { $nlen = $len -band 0x7F; $len = 0; for ($m = 0; $m -lt $nlen; $m++) { $len = ($len -shl 8) -bor $Response[$valStart + $m] }; $valStart += $nlen }
        if ($len -le 0 -or $valStart + $len -gt $Response.Length) { return '' }
        $bytes = $Response[$valStart..($valStart + $len - 1)]
        if ($tag -eq 0x04) { return (([System.Text.Encoding]::ASCII.GetString([byte[]]$bytes)) -replace '[^\x20-\x7E]+', ' ').Trim() }
        return ''
    }
    ''
}

function Get-DiscoveryNetworks {
    foreach ($ip in @(Get-NetIPAddress -AddressFamily IPv4 -ErrorAction SilentlyContinue | Where-Object { $_.IPAddress -notmatch '^(127\.|169\.254\.)' -and $_.PrefixLength -ge 16 -and $_.PrefixLength -le 30 })) {
        $adapter = Get-NetAdapter -InterfaceIndex $ip.InterfaceIndex -ErrorAction SilentlyContinue
        if (-not $adapter -or $adapter.Status -ne 'Up') { continue }
        $bytes = [System.Net.IPAddress]::Parse($ip.IPAddress).GetAddressBytes(); [Array]::Reverse($bytes)
        $value = [BitConverter]::ToUInt32($bytes, 0)
        $mask  = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $ip.PrefixLength))
        $net   = [BitConverter]::GetBytes([uint32]($value -band $mask)); [Array]::Reverse($net)
        [pscustomobject]@{
            Alias        = $ip.InterfaceAlias
            Address      = $ip.IPAddress
            PrefixLength = $ip.PrefixLength
            Network      = '{0}/{1}' -f ([System.Net.IPAddress]$net).ToString(), $ip.PrefixLength
            HostCount    = [int]([math]::Pow(2, 32 - $ip.PrefixLength) - 2)
            Gateway      = "$((Get-NetRoute -InterfaceIndex $ip.InterfaceIndex -DestinationPrefix '0.0.0.0/0' -ErrorAction SilentlyContinue | Select-Object -First 1).NextHop)"
            Wired        = ($adapter.PhysicalMediaType -notmatch '802\.11|Wireless|Native 802')
        }
    }
}

# A typed subnet ("10.20.0.0/22", or an address alone = its /24) as a network object for
# Invoke-NetworkDiscovery. When this PC has an address in it, that network is returned (swept
# by ARP as usual). Otherwise Routed = $true. Throws with a reason when the text is not a subnet.
function ConvertTo-DiscoveryNetwork {
    param([string]$Text, $LocalNetworks = @())
    $t = $Text.Trim()
    if ($t -notmatch '^(\d{1,3}(?:\.\d{1,3}){3})(?:/(\d{1,2}))?$') { throw "'$t' is not a subnet. Type it as 10.20.0.0/22." }
    $address = $Matches[1]; $prefix = if ($Matches[2]) { [int]$Matches[2] } else { 24 }
    $ip = $null
    if (-not [System.Net.IPAddress]::TryParse($address, [ref]$ip) -or @($address.Split('.') | Where-Object { [int]$_ -gt 255 }).Count) { throw "'$t' is not a valid address." }
    if ($prefix -lt 16 -or $prefix -gt 30) { throw "'$t': the prefix must be /16 to /30." }
    $bytes = $ip.GetAddressBytes(); [Array]::Reverse($bytes)
    $mask  = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $prefix))
    $net   = [BitConverter]::GetBytes([uint32]([BitConverter]::ToUInt32($bytes, 0) -band $mask)); [Array]::Reverse($net)
    $netText = '{0}/{1}' -f ([System.Net.IPAddress]$net).ToString(), $prefix
    $local = @($LocalNetworks | Where-Object { $_.Network -eq $netText }) | Select-Object -First 1
    if ($local) { return $local }
    [pscustomobject]@{
        Alias = 'routed'; Address = ([System.Net.IPAddress]$net).ToString(); PrefixLength = $prefix; Network = $netText
        HostCount = [int]([math]::Pow(2, 32 - $prefix) - 2); Gateway = ''; Wired = $true; Routed = $true
    }
}

# Every host address of a subnet, as strings.
function Get-DiscoverySubnetAddresses {
    param([string]$Address, [int]$PrefixLength)
    $bytes = [System.Net.IPAddress]::Parse($Address).GetAddressBytes(); [Array]::Reverse($bytes)
    $value = [BitConverter]::ToUInt32($bytes, 0)
    $mask  = [uint32]([math]::Pow(2, 32) - [math]::Pow(2, 32 - $PrefixLength))
    [int64]$base  = $value -band $mask
    [int64]$first = $base + 1
    [int64]$last  = $base + [int64][math]::Pow(2, 32 - $PrefixLength) - 2
    for ([int64]$v = $first; $v -le $last; $v++) {
        $b = [BitConverter]::GetBytes([uint32]$v); [Array]::Reverse($b)
        ([System.Net.IPAddress]$b).ToString()
    }
}

# Step 1. Pings every address at once and reads the ARP table. Returns one object per address
# that either replied or has a MAC: IP, Ping (bool), MAC.
function Invoke-DiscoverySweep {
    param($Network, [int]$PingTimeoutMs = 1200, [int]$ConnectTimeoutMs = 1000)
    $addresses = @(Get-DiscoverySubnetAddresses -Address $Network.Address -PrefixLength $Network.PrefixLength)
    $replied = @{}; $alive = @{}
    for ($i = 0; $i -lt $addresses.Count; $i += 512) {              # 512 pings at a time on a large subnet
        $batch = $addresses[$i..([math]::Min($i + 511, $addresses.Count - 1))]
        $tasks = foreach ($a in $batch) {
            try { [pscustomobject]@{ IP = $a; Task = (New-Object System.Net.NetworkInformation.Ping).SendPingAsync($a, $PingTimeoutMs) } } catch { }
        }
        $until = (Get-Date).AddMilliseconds($PingTimeoutMs + 800)
        while (@($tasks | Where-Object { -not $_.Task.IsCompleted }).Count -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 50 }
        foreach ($t in $tasks) { if ($t.Task.Status -eq 'RanToCompletion' -and $t.Task.Result.Status -eq 'Success') { $replied[$t.IP] = $true } }
    }
    $macs = @{}
    if ($Network.PSObject.Properties['Routed'] -and $Network.Routed) {
        # A routed subnet: no ARP. Many AV devices ignore ping, so each silent address is also asked
        # for a TCP connection on common AV ports; any port that connects means a device is there.
        $probePorts = 80, 443, 22, 23, 1710, 4352, 5985, 3389, 554, 41794, 3001, 20060, 51443
        $silent = @($addresses | Where-Object { -not $replied[$_] })
        for ($i = 0; $i -lt $silent.Count; $i += 128) {
            $batch = $silent[$i..([math]::Min($i + 127, $silent.Count - 1))]
            $conns = foreach ($a in $batch) {
                foreach ($port in $probePorts) {
                    $client = New-Object System.Net.Sockets.TcpClient
                    try { [pscustomobject]@{ IP = $a; Client = $client; Task = $client.ConnectAsync($a, $port) } } catch { $client.Close() }
                }
            }
            $until = (Get-Date).AddMilliseconds($ConnectTimeoutMs)
            while (@($conns | Where-Object { -not $_.Task.IsCompleted }).Count -and (Get-Date) -lt $until) { Start-Sleep -Milliseconds 50 }
            foreach ($c in $conns) {
                if ($c.Task.Status -eq 'RanToCompletion' -and $c.Client.Connected) { $alive[$c.IP] = $true }
                $c.Client.Close()
            }
        }
    }
    # Pinging made this PC ask for every address's MAC, so anything alive on this network is now in the ARP table.
    else { foreach ($n in @(Get-NetNeighbor -InterfaceAlias $Network.Alias -AddressFamily IPv4 -ErrorAction SilentlyContinue)) {
        if ($n.State -notin 'Reachable', 'Stale', 'Delay', 'Probe') { continue }
        if ($n.LinkLayerAddress -match '^(FF-FF|01-00-5E|00-00-00-00)') { continue }
        $macs[$n.IPAddress] = ($n.LinkLayerAddress -replace '-', ':').ToUpper()
    } }
    foreach ($a in $addresses) {
        if ($a -eq $Network.Address) { continue }                    # this PC is added by the caller
        if ($replied[$a] -or $macs[$a] -or $alive[$a]) { [pscustomobject]@{ IP = $a; Ping = [bool]$replied[$a]; MAC = "$($macs[$a])" } }
    }
}

# Step 2. Port-scans every given address at the same time, with the Dante and NetBIOS name
# queries and reverse DNS alongside. $Ports is an ordered table of port number -> name.
# Returns a table: address -> object with Open (ports), DanteName, NetBiosName, NetBiosMac and DnsTask (the reverse DNS lookup, still running).
function Invoke-DiscoveryScan {
    param([string[]]$Addresses, $Ports, [int]$TimeoutMs = 2000)
    $result = @{}
    foreach ($a in $Addresses) { $result[$a] = [pscustomobject]@{ Open = @(); DanteName = ''; NetBiosName = ''; NetBiosMac = ''; SnmpDescr = ''; SnmpName = ''; DnsTask = $null } }
    if (-not $Addresses.Count) { return $result }

    $dante = New-Object System.Net.Sockets.UdpClient; $netBios = New-Object System.Net.Sockets.UdpClient; $snmp = New-Object System.Net.Sockets.UdpClient
    # One socket asks every device. On Windows a device that refuses the port makes the next read on
    # that socket fail ("connection forcibly closed"), which would hide the real answers behind it.
    # This switches that behaviour off for these two sockets.
    foreach ($socket in $dante, $netBios, $snmp) { try { [void]$socket.Client.IOControl(-1744830452, [byte[]](0, 0, 0, 0), $null) } catch { } }
    [byte[]]$danteQuery = 0x27, 0xff, 0x00, 0x0a, 0x00, 0x01, 0x10, 0x02, 0x00, 0x00
    [byte[]]$netBiosQuery = @(0x12, 0x34, 0x00, 0x00, 0x00, 0x01, 0x00, 0x00, 0x00, 0x00, 0x00, 0x00, 0x20, 0x43, 0x4b) + @(, 0x41 * 30) + @(0x00, 0x00, 0x21, 0x00, 0x01)
    $snmpQuery = New-SnmpGet -Community $DiscoverySnmpCommunity -Oids @($SnmpOidSysDescr, $SnmpOidSysName)
    $probes = New-Object System.Collections.Generic.List[object]
    foreach ($a in $Addresses) {
        try { [void]$dante.Send($danteQuery, $danteQuery.Length, $a, 4440) } catch { }
        try { [void]$netBios.Send($netBiosQuery, $netBiosQuery.Length, $a, 137) } catch { }
        try { [void]$snmp.Send($snmpQuery, $snmpQuery.Length, $a, 161) } catch { }
        try { $result[$a].DnsTask = [System.Net.Dns]::GetHostEntryAsync($a) } catch { }     # collected later: it can take seconds
        foreach ($port in $Ports.Keys) {
            $client = New-Object System.Net.Sockets.TcpClient
            $task = $null
            try { $task = $client.ConnectAsync($a, [int]$port) } catch { }
            $probes.Add([pscustomobject]@{ IP = $a; Port = [int]$port; Client = $client; Task = $task })
        }
    }
    $until = (Get-Date).AddMilliseconds($TimeoutMs)
    while ((Get-Date) -lt $until -and @($probes | Where-Object { $_.Task -and -not $_.Task.IsCompleted }).Count) { Start-Sleep -Milliseconds 50 }
    foreach ($p in $probes) {
        if ($p.Task -and $p.Task.Status -eq 'RanToCompletion' -and $p.Client.Connected) { $result[$p.IP].Open += $p.Port }
        $p.Client.Close()
    }
    $from = New-Object System.Net.IPEndPoint([System.Net.IPAddress]::Any, 0)
    for ($n = 0; $n -lt 2000 -and $dante.Available -gt 0; $n++) {
        try {
            $reply = $dante.Receive([ref]$from); $who = $from.Address.ToString()
            if ($result.ContainsKey($who) -and $reply.Length -gt 10 -and $reply[0] -eq 0x27) { $result[$who].DanteName = [System.Text.Encoding]::ASCII.GetString($reply, 10, $reply.Length - 10).Trim([char]0) }
        } catch { }
    }
    for ($n = 0; $n -lt 2000 -and $netBios.Available -gt 0; $n++) {
        try {
            $reply = $netBios.Receive([ref]$from); $who = $from.Address.ToString()
            if (-not $result.ContainsKey($who) -or $reply.Length -lt 57) { continue }
            $count = $reply[56]
            for ($i = 0; $i -lt $count; $i++) {
                $at = 57 + 18 * $i
                if ($reply[$at + 15] -eq 0x00 -and -not ($reply[$at + 16] -band 0x80)) { $result[$who].NetBiosName = [System.Text.Encoding]::ASCII.GetString($reply, $at, 15).Trim(); break }
            }
            $macAt = 57 + 18 * $count
            if ($reply.Length -ge $macAt + 6) { $result[$who].NetBiosMac = ($reply[$macAt..($macAt + 5)] | ForEach-Object { $_.ToString('X2') }) -join ':' }
        } catch { }
    }
    for ($n = 0; $n -lt 2000 -and $snmp.Available -gt 0; $n++) {
        try {
            $reply = $snmp.Receive([ref]$from); $who = $from.Address.ToString()
            if (-not $result.ContainsKey($who)) { continue }
            $descr = Get-SnmpValue -Response $reply -Oid $SnmpOidSysDescr
            $name  = Get-SnmpValue -Response $reply -Oid $SnmpOidSysName
            if ($descr) { $result[$who].SnmpDescr = $descr }
            if ($name)  { $result[$who].SnmpName  = $name }
        } catch { }
    }
    $dante.Close(); $netBios.Close(); $snmp.Close()
    $result
}

# Step 3. One read-only question per telling port, for every device at the same time.
# $Scan is the table from Invoke-DiscoveryScan. Returns a table: address -> table of answers.
function Invoke-DiscoveryIdentify {
    param($Scan, [string[]]$PjLinkPasswords = @(), $CrestronSignIns = @(), [int]$TimeoutMs = 3000, $Macs = @{})
    $ascii = [System.Text.Encoding]::ASCII
    $tasks = New-Object System.Collections.Generic.List[object]
    foreach ($a in $Scan.Keys) {
        $open = $Scan[$a].Open
        $ask = { param($what, $task) $tasks.Add([pscustomobject]@{ IP = $a; What = $what; Task = $task }) }
        if ($open -contains 80)      { & $ask 'http'  ([NetDiscoveryProbe]::Http("http://$a/", $TimeoutMs)) }
        elseif ($open -contains 443) { & $ask 'http'  ([NetDiscoveryProbe]::Http("https://$a/", $TimeoutMs)) }
        if ($open -contains 22)   { & $ask 'ssh'    ([NetDiscoveryProbe]::Banner($a, 22, $null, 1500)) }
        if ($open -contains 21)   { & $ask 'ftp'    ([NetDiscoveryProbe]::Banner($a, 21, $null, 1500)) }
        if ($open -contains 23)   { & $ask 'telnet' ([NetDiscoveryProbe]::Banner($a, 23, $null, 1500)) }
        if ($open -contains 5900) { & $ask 'vnc'    ([NetDiscoveryProbe]::Banner($a, 5900, $null, 1500)) }
        if ($open -contains 4352) { & $ask 'pjlinkinfo' ([NetDiscoveryProbe]::PjLink($a, [string[]]@($PjLinkPasswords | Where-Object { $_ }), 2000)) }
        if ($open -contains 554)  { & $ask 'rtsp'   ([NetDiscoveryProbe]::Banner($a, 554, $ascii.GetBytes("OPTIONS rtsp://$a/ RTSP/1.0`r`nCSeq: 1`r`nUser-Agent: mtr-remote-management`r`n`r`n"), 1500)) }
        if ($open -contains 1710) { & $ask 'qsys'   ([NetDiscoveryProbe]::Banner($a, 1710, $ascii.GetBytes('{"jsonrpc":"2.0","method":"StatusGet","id":1,"params":0}' + [char]0), 2000)) }
        if ($open -contains 20060) { & $ask 'sony'  ([NetDiscoveryProbe]::Banner($a, 20060, $ascii.GetBytes("*SEPOWR################`n"), 1500)) }
        # Grandview screen controller: a web page and nothing else that says what it is (the main tool's rule).
        if ($open -contains 80 -and -not @($open | Where-Object { $_ -in 443, 554, 1710, 3001, 4352, 5985, 20060 }).Count) { & $ask 'grandview' ([NetDiscoveryProbe]::Http("http://$a/GetDevInfoList.js", $TimeoutMs)) }
    }
    $until = (Get-Date).AddMilliseconds($TimeoutMs + 1500)
    while ((Get-Date) -lt $until -and @($tasks | Where-Object { -not $_.Task.IsCompleted }).Count) { Start-Sleep -Milliseconds 50 }
    $answers = @{}
    foreach ($a in $Scan.Keys) { $answers[$a] = @{} }
    foreach ($t in $tasks) { if ($t.Task.Status -eq 'RanToCompletion' -and $t.Task.Result) { $answers[$t.IP][$t.What] = $t.Task.Result } }

    # Crestron devices: sign in with the default(s) to read model, name and serial. A Crestron
    # device is one with the Crestron control port, or whose SSH / web server says Crestron.
    # One at a time (there are only a few), and only if the sign-in helper loaded.
    if (@($CrestronSignIns).Count -and (Get-Command Get-CrestronDevice -ErrorAction SilentlyContinue)) {
        foreach ($a in $Scan.Keys) {
            $open = $Scan[$a].Open
            $looksCrestron = ($open -contains 41794) -or ("$($answers[$a]['ssh'])" -match 'Crestron') -or ("$($answers[$a]['http'])" -match 'Crestron')
            if (-not $looksCrestron -or ($open -notcontains 443 -and $open -notcontains 80)) { continue }
            try { $crestron = Get-CrestronDevice -Address $a -SignIns $CrestronSignIns } catch { $crestron = $null }
            if ($crestron) { $answers[$a]['crestron'] = $crestron }
        }
    }

    # Q-SYS Cores: the web API (default sign-in) adds firmware, serial, hostname, model and MAC.
    # Uses the main tool's Get-QsysLive, so it is skipped when discovery runs on its own.
    if (Get-Command Get-QsysLive -ErrorAction SilentlyContinue) {
        foreach ($a in $Scan.Keys) {
            if ($Scan[$a].Open -notcontains 1710) { continue }
            try { $qsysLive = Get-QsysLive -Device ([pscustomobject]@{ IP = $a; Client = ''; Description = '' }) } catch { $qsysLive = $null }
            if ($qsysLive) { $answers[$a]['qsyslive'] = $qsysLive }
        }
    }
    # Extron devices: the telnet greeting names them; Get-ExtronInfo adds name, MAC and firmware
    # (no password) from the matrix module.
    if (Get-Command Get-ExtronInfo -ErrorAction SilentlyContinue) {
        foreach ($a in $Scan.Keys) {
            if ("$($answers[$a]['telnet'])" -notmatch 'Extron Electronics') { continue }
            try { $extron = Get-ExtronInfo -Address $a } catch { $extron = $null }
            if ($extron) { $answers[$a]['extron'] = $extron }
        }
    }
    # Sony PTZ cameras: the VISCA over IP version inquiry gives model and firmware. Asked only of a
    # device with a web page whose MAC maker is Sony or whose page is a Sony camera's, one at a time
    # (the camera answers to UDP 52381 on this PC).
    if (Get-Command Get-SonyPtzInfo -ErrorAction SilentlyContinue) {
        foreach ($a in $Scan.Keys) {
            $open = $Scan[$a].Open
            if ($open -notcontains 80 -or $open -contains 20060) { continue }
            $sonyCam = ("$($answers[$a]['http'])" -match '(?i)<title>\s*Sony Network Camera') -or ((Get-DiscoveryMaker -Mac "$($Macs[$a])") -match '(?i)sony')
            if (-not $sonyCam) { continue }
            try { $ptz = Get-SonyPtzInfo -Address $a } catch { $ptz = $null }
            if ($ptz) { $answers[$a]['sonyptz'] = $ptz }
        }
    }
    # Sony displays: the Simple IP Control port gives model and MAC with no password.
    if (Get-Command Get-SonyDisplayInfo -ErrorAction SilentlyContinue) {
        foreach ($a in $Scan.Keys) {
            if ($Scan[$a].Open -notcontains 20060) { continue }
            try { $sonyInfo = Get-SonyDisplayInfo -Address $a } catch { $sonyInfo = $null }
            if ($sonyInfo) { $answers[$a]['sonyinfo'] = $sonyInfo }
        }
    }
    # MHI air conditioners: the WF-RAC Wi-Fi adapter on HTTPS 51443 gives the model line, firmware
    # and MAC (read only, no sign-in). Uses Get-MhiAirconInfo from the aircon module.
    if (Get-Command Get-MhiAirconInfo -ErrorAction SilentlyContinue) {
        foreach ($a in $Scan.Keys) {
            if ($Scan[$a].Open -notcontains 51443) { continue }
            try { $mhi = Get-MhiAirconInfo -Address $a } catch { $mhi = $null }
            if ($mhi) { $answers[$a]['mhi'] = $mhi }
        }
    }
    # LIFX lights: no TCP port open and a LIFX MAC (maker LIFI LABS). The LIFX version query on UDP
    # 56700 gives the light's own name (its label in the LIFX app), model and firmware. Uses
    # Get-LifxInfo from the light module.
    if (Get-Command Get-LifxInfo -ErrorAction SilentlyContinue) {
        foreach ($a in $Scan.Keys) {
            if (@($Scan[$a].Open).Count -or (Get-DiscoveryMaker -Mac "$($Macs[$a])") -notmatch '(?i)LIFI LABS') { continue }
            try { $lifx = Get-LifxInfo -Address $a -TimeoutMs 500 } catch { $lifx = $null }
            if ($lifx) { $answers[$a]['lifx'] = $lifx }
        }
    }
    $answers
}

# Full MAC -> manufacturer lookup, used when the curated AV table above has no entry. The data is an
# interval tree: each line "<12-hex interval-end> <manufacturer>", sorted, "<GAP>" for an unassigned
# range. Loaded once per run on the first curated-table miss. Prefers the committed public IEEE file
# (data\oui-lookup.txt); falls back to the installed Advanced IP Scanner database when that is absent.
$script:DiscoveryOuiEnds = $null
$script:DiscoveryOuiVendors = $null
$script:DiscoveryOuiLoaded = $false

function Get-DiscoveryOuiPath {
    $committed = Join-Path (Split-Path -Parent $PSScriptRoot) 'data\oui-lookup.txt'
    if (Test-Path -LiteralPath $committed) { return $committed }
    $ais = 'C:\Program Files (x86)\Advanced IP Scanner\mac_interval_tree.txt'
    if (Test-Path -LiteralPath $ais) { return $ais }
    ''
}

function Initialize-DiscoveryOuiTable {
    if ($script:DiscoveryOuiLoaded) { return }
    $script:DiscoveryOuiLoaded = $true
    $path = Get-DiscoveryOuiPath
    if (-not $path) { return }
    try { $lines = [System.IO.File]::ReadAllLines($path) } catch { return }
    $ends = [System.Collections.Generic.List[uint64]]::new()
    $vendors = [System.Collections.Generic.List[string]]::new()
    foreach ($line in $lines) {
        if ($line.Length -lt 13 -or $line[12] -ne ' ') { continue }
        try { $end = [Convert]::ToUInt64($line.Substring(0, 12), 16) } catch { continue }
        $ends.Add($end); $vendors.Add($line.Substring(13))
    }
    if ($ends.Count) { $script:DiscoveryOuiEnds = $ends.ToArray(); $script:DiscoveryOuiVendors = $vendors.ToArray() }
}

function Get-DiscoveryMaker {
    param([string]$Mac)
    if (-not $Mac) { return '' }
    $key = $Mac.ToUpper()
    if ($key.Length -ge 8 -and $DiscoveryMacMakers.ContainsKey($key.Substring(0, 8))) { return $DiscoveryMacMakers[$key.Substring(0, 8)] }
    Initialize-DiscoveryOuiTable
    if (-not $script:DiscoveryOuiEnds) { return '' }
    $hex = $key -replace '[^0-9A-F]', ''
    if ($hex.Length -lt 6) { return '' }
    $hex = if ($hex.Length -lt 12) { $hex.PadRight(12, '0') } else { $hex.Substring(0, 12) }
    try { $value = [Convert]::ToUInt64($hex, 16) } catch { return '' }
    $idx = [Array]::BinarySearch($script:DiscoveryOuiEnds, [uint64]$value)
    if ($idx -lt 0) { $idx = -$idx - 1 }
    if ($idx -ge $script:DiscoveryOuiEnds.Length) { return '' }
    $vendor = $script:DiscoveryOuiVendors[$idx]
    if ("$vendor".Trim() -in '<GAP>', 'Private', 'IEEE Registration Authority') { return '' }
    "$vendor".Trim()
}

# Step 4. Turns everything known about one address into Type, Model, Hostname, Name and Notes.
function Resolve-DiscoveryDevice {
    param([string]$IP, [bool]$Ping, [string]$Mac, $Scan, $Answers, $Ports, $Network, [bool]$ThisComputer)
    $open = @($Scan.Open | Sort-Object)
    $maker = Get-DiscoveryMaker -Mac $Mac
    $clean = { param($s) ("$s" -replace '[^\x20-\x7E]+', ' ' -replace '\s+', ' ').Trim() }
    $http = "$($Answers['http'])" -split "`n", 4
    $httpServer = if ($http.Count -ge 2) { & $clean $http[1] } else { '' }
    $httpTitle  = if ($http.Count -ge 4 -and $http[3] -match '(?is)<title[^>]*>(.*?)</title>') { & $clean $Matches[1] } else { '' }
    $httpRealm  = if ($http.Count -ge 3 -and $http[2] -match 'realm="([^"]*)"') { $Matches[1] } else { '' }
    $ssh    = & $clean (("$($Answers['ssh'])" -split "`n")[0])
    $rtsp   = if ("$($Answers['rtsp'])" -match '(?im)^Server:\s*(.+)$') { & $clean $Matches[1] } else { '' }
    $qsys   = "$($Answers['qsys'])"
    $qsysPlatform = if ($qsys -match '"Platform"\s*:\s*"([^"]*)"') { $Matches[1] } else { '' }
    $qsysDesign   = if ($qsys -match '"DesignName"\s*:\s*"([^"]*)"') { $Matches[1] } else { '' }
    $pjInfo = "$($Answers['pjlinkinfo'])"
    $pjName  = if ($pjInfo -match '%1NAME=([^\r]*)') { & $clean $Matches[1] } else { '' }
    $pjMaker = if ($pjInfo -match '%1INF1=([^\r]*)') { & $clean $Matches[1] } else { '' }
    $pjModel = if ($pjInfo -match '%1INF2=([^\r]*)') { & $clean $Matches[1] } else { '' }
    $sony = "$($Answers['sony'])" -match '\*SAPOWR'
    $isBirddog = ($maker -eq 'BirdDog') -or ("$($Answers['http'])" -match '(?i)birddog')
    $crestron = $Answers['crestron']
    $qsysLive = $Answers['qsyslive']
    $sonyInfo = $Answers['sonyinfo']
    $extron   = $Answers['extron']
    $sonyPtz  = $Answers['sonyptz']
    $mhi      = $Answers['mhi']
    $lifx     = $Answers['lifx']
    # Epson Web Control: the home page the scan already read says it (Server header or title).
    $httpBody = if ($http.Count -ge 4) { $http[3] } else { '' }
    $epsonModel = ''; $epsonSerial = ''
    $isEpson = ($httpServer -match 'EPSON' -or $httpBody -match 'Epson Web Control')
    if ($isEpson -and $httpBody -match '(?is)<title>(.*?)</title>') {
        $epsonTitle = [regex]::Replace($Matches[1], '&#(\d+);', { param($m) [string][char][int]$m.Groups[1].Value }) -replace '\s+', ' '
        if ($epsonTitle -match '^\s*(\S+)\s*\(\s*([^)]+?)\s*\)') { $epsonModel = $Matches[1].Trim(); $epsonSerial = $Matches[2].Trim() }
    }
    # Grandview screen controller: GetDevInfoList.js answers with JSON naming its screens.
    $grandview = $null
    $gvParts = "$($Answers['grandview'])" -split "`n", 4
    if ($gvParts.Count -ge 4 -and $gvParts[0] -eq '200' -and $gvParts[3] -match 'devInfo') {
        try {
            $gvList = $gvParts[3] | ConvertFrom-Json
            $gvMe = @($gvList.devInfo | Where-Object { $_.ip -eq $gvList.currentIp -or $_.ip -eq $IP }) | Select-Object -First 1
            if (-not $gvMe) { $gvMe = @($gvList.devInfo) | Select-Object -First 1 }
            if ($gvMe) { $grandview = [pscustomobject]@{ Name = "$($gvMe.name)"; Firmware = "$($gvMe.ver)" } }
        } catch { }
    }
    $snmpName = "$($Scan.SnmpName)".Trim()
    $snmpDescr = "$($Scan.SnmpDescr)".Trim()
    $dnsName = ''
    $t = $Scan.DnsTask
    if ($t -and $t.IsCompleted -and $t.Status -eq 'RanToCompletion' -and $t.Result.HostName -and $t.Result.HostName -ne $IP) { $dnsName = $t.Result.HostName }
    # A page title is only worth showing when it says something about the device.
    if ($httpTitle -match '(?i)^\d{3}\b|not found|forbidden|unauthori[sz]ed|error|^(index|home|login|sign in|welcome|web ?server|untitled)$' -or $httpTitle.Length -gt 60) { $httpTitle = '' }

    $type = ''; $model = ''
    if ($qsysPlatform)                { $type = "Q-SYS $qsysPlatform"; $model = $qsysPlatform }
    elseif ($open -contains 1710)     { $type = 'Q-SYS Core' }
    elseif ($maker -eq 'QSC' -and $httpTitle -match 'Peripheral') { $type = 'Q-SYS peripheral' }
    elseif ($Mac -like '00:00:0C:07:AC:*' -or ($Network -and $Network.Gateway -and $IP -eq $Network.Gateway)) { $type = 'Network gateway' }
    elseif ($extron)                  { $type = "Extron $($extron.Model)"; $model = "Extron $($extron.Model)" }
    elseif ("$($Answers['telnet'])" -match 'Extron Electronics,\s*([^,]+),') { $type = "Extron $($Matches[1].Trim())"; $model = $type }
    elseif ($open -contains 3001)     { $type = 'Screen Technics screen controller' }
    elseif ($mhi)                     { $type = 'MHI air conditioner'; $model = "$($mhi.Model)" }   # the WF-RAC adapter answered (its MAC maker reads BroadLink)
    elseif ($open -contains 51443)    { $type = 'MHI air conditioner' }   # MHI Smart M-Air Wi-Fi adapter port, no answer to the status read
    elseif ($lifx)                    { $type = 'LIFX'; $model = "$($lifx.Model)" }   # the light answered the LIFX version query (UDP 56700)
    elseif ($grandview)               { $type = 'Grandview screen controller' }
    elseif ($sonyPtz)                 { $type = 'Sony PTZ camera'; $model = "$($sonyPtz.Model)" }
    elseif ($sony)                    { $type = 'Sony display'; if ($sonyInfo -and $sonyInfo.Model) { $model = "$($sonyInfo.Model)" } }
    elseif ($isBirddog)               { $type = 'BirdDog NDI device' }
    elseif ($open -contains 4352)     { $type = (@($pjMaker, 'projector') | Where-Object { $_ }) -join ' '; if (-not $pjMaker -and $maker) { $type = "$maker projector" }; $model = $pjModel }
    elseif ($isEpson)                 { $type = 'Epson projector'; $model = $epsonModel }
    elseif ($crestron -and $crestron.SignedIn -and $crestron.Model) { $type = "Crestron $($crestron.Model)"; $model = $crestron.Model }
    elseif ($open -contains 41794)    { $type = 'Crestron control processor' }
    elseif ($ssh -match 'Crestron' -or $httpServer -match 'Crestron') { $type = 'Crestron device' }
    elseif ($open -contains 554)      { $type = (@($maker, 'camera') | Where-Object { $_ }) -join ' ' }
    elseif ($open -contains 5985 -and $open -contains 5900) { $type = 'Windows PC (MTR candidate)' }
    elseif ($open -contains 5985 -or $open -contains 3389 -or $open -contains 445 -or $Scan.NetBiosName) { $type = 'Windows PC' }
    elseif ($Scan.DanteName)          { $type = (@($maker, 'Dante device') | Where-Object { $_ }) -join ' ' }
    elseif ($maker)                   { $type = "$maker device"; $makerOnly = $true }
    elseif ($open.Count)              { $type = 'Unknown device' }
    else                              { $type = 'Unknown device (no open ports)' }
    if (-not $model -and $qsysLive -and $qsysLive.Model) { $model = "$($qsysLive.Model)" }
    # A device known only by its MAC maker, or not at all, that answered SNMP: name it from its
    # system description. The MAC maker stays when the description names no maker.
    if (($type -like 'Unknown*' -or $makerOnly) -and $snmpDescr) {
        $snmpMaker = @('Cisco', 'Aruba', 'HPE', 'HP', 'Juniper', 'Netgear', 'Ubiquiti', 'MikroTik', 'Axis', 'Extron', 'Crestron', 'Biamp', 'Shure', 'Sony', 'Panasonic', 'Epson', 'Christie', 'Barco', 'APC', 'Eaton', 'Dell') | Where-Object { $snmpDescr -match "(?i)\b$_\b" } | Select-Object -First 1
        if ($snmpMaker) { $type = "$snmpMaker device (SNMP)" } elseif (-not $makerOnly) { $type = 'SNMP device' }
    }
    if ($ThisComputer) { $type = 'This computer' }

    # Serial, firmware, name and MAC the device reported about itself, from whichever sign-in reached it.
    $crestronOk = ($crestron -and $crestron.SignedIn)
    $serial   = if ($crestronOk -and $crestron.Serial)   { "$($crestron.Serial)" }   elseif ($qsysLive -and $qsysLive.Serial)   { "$($qsysLive.Serial)" }   elseif ($isEpson -and $epsonSerial) { $epsonSerial } else { '' }
    $firmware = if ($crestronOk -and $crestron.Firmware) { "$($crestron.Firmware)" } elseif ($qsysLive -and $qsysLive.Firmware) { "$($qsysLive.Firmware)" } elseif ($extron -and $extron.Firmware) { "$($extron.Firmware)" } elseif ($sonyPtz -and $sonyPtz.Firmware) { "$($sonyPtz.Firmware)" } elseif ($grandview -and $grandview.Firmware) { "$($grandview.Firmware)" } elseif ("$($Answers['telnet'])" -match 'Extron Electronics,[^,]+,\s*V([\d.]+)') { $Matches[1] } else { '' }
    if (-not $firmware -and $mhi -and $mhi.Firmware) { $firmware = "$($mhi.Firmware)" }
    if (-not $firmware -and $lifx -and $lifx.Firmware) { $firmware = "$($lifx.Firmware)" }
    $crestronName = if ($crestronOk) { "$($crestron.Name)" } else { '' }
    $qsysHost     = if ($qsysLive -and $qsysLive.Hostname) { "$($qsysLive.Hostname)" } else { '' }
    foreach ($m in @($(if ($crestronOk) { $crestron.Mac }), $(if ($qsysLive) { $qsysLive.Mac }), $(if ($sonyInfo) { $sonyInfo.Mac }), $(if ($extron) { $extron.Mac }), $(if ($mhi) { $mhi.Mac }))) { if ("$m".Trim()) { $Mac = "$m".Trim(); break } }

    # Hostname: the best name the device itself, or the network, gave.
    $hostname = ''; $hostnameFrom = ''
    foreach ($candidate in @(@($qsysHost, 'device'), @($crestronName, 'device'), @($(if ($extron) { "$($extron.Name)" }), 'device'), @($(if ($grandview) { $grandview.Name }), 'device'), @($Scan.NetBiosName, 'NetBIOS'), @($snmpName, 'SNMP'), @($Scan.DanteName, 'Dante'), @($dnsName, 'Reverse DNS'), @($pjName, 'PJLink'))) {
        if ($candidate[0]) { $hostname = $candidate[0]; $hostnameFrom = $candidate[1]; break }
    }
    if ($ThisComputer -and -not $hostname) { $hostname = $env:COMPUTERNAME; $hostnameFrom = 'this PC' }
    if (-not $Mac -and $Scan.NetBiosMac) { $Mac = $Scan.NetBiosMac }

    $notes = @()
    if ($qsysDesign) { $notes += "design $qsysDesign" }
    if ($httpTitle)  { $notes += "web page '$httpTitle'" }
    if ($httpServer) { $notes += "web server $httpServer" }
    if ($ssh)        { $notes += $ssh }
    if ($rtsp)       { $notes += "RTSP $rtsp" }
    if ($pjInfo -eq 'REFUSED') { $notes += 'PJLink refused the default password' }
    elseif ($pjName -or $pjModel) { $notes += 'PJLink answered' }
    if ($extron -and $extron.NeedsPassword) { $notes += 'Extron telnet asks for a password' }
    if ($sonyPtz -and $sonyPtz.Note) { $notes += "Sony camera: $($sonyPtz.Note)" }
    if ($mhi) { $notes += "aircon: $(Get-MhiAirconStateText -State $mhi.Status.State)" }
    if ($lifx -and $lifx.State) { $notes += "light: $(Get-LifxStateText -State $lifx.State)" }
    if ($snmpDescr) { $notes += 'SNMP: ' + $(if ($snmpDescr.Length -gt 90) { $snmpDescr.Substring(0, 90) + '...' } else { $snmpDescr }) }
    if (-not $Ping)  { $notes += 'does not answer ping' }

    [pscustomobject]@{
        IP = $IP; Ping = $Ping; MAC = $Mac; Maker = $maker; Type = $type; Model = $model
        Serial = $serial; Firmware = $firmware
        Hostname = $hostname; HostnameFrom = $hostnameFrom
        Name  = $(if ($lifx -and "$($lifx.Name)".Trim()) { "$($lifx.Name)".Trim() } elseif ($hostname) { $hostname } elseif ($model) { $model } elseif ($httpTitle -and ($type -like 'Unknown*' -or $makerOnly)) { $httpTitle } else { $type })
        Ports = ($open | ForEach-Object { '{0} {1}' -f $_, $Ports[[object]$_] }) -join ', '
        OpenPorts = $open
        Notes = $notes -join '; '
    }
}

# Runs a whole discovery on one network (an object from Get-DiscoveryNetworks) and returns the
# devices found, sorted by address. $Ports is the main tool's ordered port table.
# -PjLinkPasswords are the default PJLink passwords to try on a projector that wants one.
# -CrestronSignIns are {Username, Password} objects to try on a Crestron device.
# -Progress is called with a line of text at each step. -MaxHosts guards against a huge subnet.
function Invoke-NetworkDiscovery {
    param($Network, $Ports, [string[]]$PjLinkPasswords = @(), $CrestronSignIns = @(), [scriptblock]$Progress = { }, [int]$MaxHosts = 4094, [int]$DevicesAtOnce = 32)
    if ($Network.HostCount -gt $MaxHosts) { throw "$($Network.Network) has $($Network.HostCount) addresses, more than the limit of $MaxHosts." }
    $clock = [System.Diagnostics.Stopwatch]::StartNew()
    & $Progress "Sweeping $($Network.Network) on $($Network.Alias) ($($Network.HostCount) addresses) ..."
    $routed = ($Network.PSObject.Properties['Routed'] -and $Network.Routed)
    $found = @(Invoke-DiscoverySweep -Network $Network)
    if (-not $routed) { $found += [pscustomobject]@{ IP = $Network.Address; Ping = $true; MAC = ((Get-NetAdapter -Name $Network.Alias -ErrorAction SilentlyContinue).MacAddress -replace '-', ':') } }
    $macs = @{}; foreach ($f in $found) { $macs[$f.IP] = $f.MAC }
    & $Progress ("Sweep done in {0:N1} s: {1} addresses in use ({2} answer ping)." -f $clock.Elapsed.TotalSeconds, $found.Count, @($found | Where-Object Ping).Count)

    $scan = @{}; $answers = @{}
    for ($i = 0; $i -lt $found.Count; $i += $DevicesAtOnce) {
        $group = @($found[$i..([math]::Min($i + $DevicesAtOnce - 1, $found.Count - 1))] | ForEach-Object { $_.IP })
        & $Progress "Scanning $($group.Count) devices at once ($($Ports.Count) ports each) ..."
        $part = Invoke-DiscoveryScan -Addresses $group -Ports $Ports
        foreach ($k in $part.Keys) { $scan[$k] = $part[$k] }
        & $Progress 'Asking each device what it is ...'
        $partAnswers = Invoke-DiscoveryIdentify -Scan $part -PjLinkPasswords $PjLinkPasswords -CrestronSignIns $CrestronSignIns -Macs $macs
        foreach ($k in $partAnswers.Keys) { $answers[$k] = $partAnswers[$k] }
    }
    $devices = foreach ($f in $found) {
        $d = Resolve-DiscoveryDevice -IP $f.IP -Ping $f.Ping -Mac $f.MAC -Scan $scan[$f.IP] -Answers $answers[$f.IP] -Ports $Ports -Network $Network -ThisComputer ((-not $routed) -and $f.IP -eq $Network.Address)
        Add-Member -InputObject $d -NotePropertyName ThisComputer -NotePropertyValue ((-not $routed) -and $f.IP -eq $Network.Address)
        $d
    }
    & $Progress ("Finished in {0:N1} s: {1} devices." -f $clock.Elapsed.TotalSeconds, @($devices).Count)
    $devices | Sort-Object { [version]$_.IP }
}

# Writes discovered devices as a site file in the columns the main tool reads, plus Type.
function Export-DiscoveredSite {
    param($Devices, [string]$Site, [string]$Path, [string]$Room = ("Discovered {0}" -f (Get-Date -Format 'dd-MM-yyyy')))
    $Devices | ForEach-Object {
        [pscustomobject]@{
            Client = $Site; Room = $Room
            Description = $(if ($_.Name -and $_.Name -ne $_.Type) { "$($_.Name) - $($_.Type)" } else { $_.Type })
            Model = $_.Model; IP = $_.IP; Hostname = $_.Hostname; MAC = $_.MAC; Notes = $_.Notes; Firmware = $_.Firmware; Serial = $_.Serial; SwitchPort = ''; Repo = ''; Type = $_.Type
        }
    } | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding ASCII
}

# Writes discovered devices in the Advanced IP Scanner column shape, for a quick export to a folder.
# Reads .Maker straight off the scan objects (Export-DiscoveredSite drops it). Status is "Alive"
# for every row, because the sweep lists only devices that are present (ARP is the truth; AV gear
# often ignores ping). The "does not answer ping" note is left out so good gear does not read as a
# failure; the device type leads the Comments so the row still says what it is.
function Export-DiscoveredScan {
    param($Devices, [string]$Path)
    $Devices | ForEach-Object {
        $notes = ((("$($_.Notes)" -split ';') | ForEach-Object { $_.Trim() }) | Where-Object { $_ -and $_ -notmatch '(?i)does not answer ping' }) -join '; '
        [pscustomobject]@{
            'Status'       = 'Alive'
            'Name'         = $(if ("$($_.Hostname)".Trim()) { "$($_.Hostname)".Trim() } else { "$($_.Name)".Trim() })
            'IP'           = $_.IP
            'Manufacturer' = "$($_.Maker)".Trim()
            'MAC address'  = "$($_.MAC)".Trim()
            'Comments'     = ((@("$($_.Type)".Trim(), $notes) | Where-Object { $_ }) -join ' - ')
        }
    } | Export-Csv -LiteralPath $Path -NoTypeInformation -Encoding ASCII
}
