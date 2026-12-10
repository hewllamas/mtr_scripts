<#
    test-mtr-connection.ps1
    Author: Matt Llamas

    Checks whether this PC can reach an MTR for the logoff tool (modules\mtr-logoff.ps1),
    and says which link in the chain is broken when it cannot. Run it before adding a new
    MTR to the tool, or when the tool reports "Failed on <address>".

    It changes nothing and, unless -Credential is given, signs in to nothing:
      1. Ping
      2. TCP ports (WinRM 5985 is the one the tool needs)
      3. This PC's WinRM TrustedHosts list
      4. This PC's WinHTTP proxy and whether the MTR is in its bypass list
      5. A plain request to the MTR's WinRM port, through the proxy and directly
      6. With -Credential only: a real WinRM sign-in, the way the tool does it

    Usage (from a PowerShell prompt in this folder):
        .\test-mtr-connection.ps1 192.168.1.40
        .\test-mtr-connection.ps1 192.168.1.40 -Credential (Get-Credential Admin)
#>
param(
    [Parameter(Mandatory = $true, Position = 0)]
    [string]$Target,
    [pscredential]$Credential
)

$ScriptVersion = '2026.11.12-002'
$script:Problems = @()

function Write-Check {
    param([string]$Name, [string]$State, [string]$Detail, [string]$Fix)
    $colour = switch ($State) { 'OK' { 'Green' } 'INFO' { 'Gray' } 'WARN' { 'Yellow' } default { 'Red' } }
    Write-Host ("  {0,-5} {1,-28} {2}" -f $State, $Name, $Detail) -ForegroundColor $colour
    if ($Fix) { Write-Host ("        -> {0}" -f $Fix) -ForegroundColor $colour }
    if ($State -eq 'FAIL') { $script:Problems += "$Name - $Fix" }
}

function Test-TcpPort {
    param([string]$Address, [int]$Port, [int]$TimeoutMs = 2000)
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $tcp.BeginConnect($Address, $Port, $null, $null)
        $wait.AsyncWaitHandle.WaitOne($TimeoutMs) -and $tcp.Connected
    }
    catch { $false }
    finally { $tcp.Close() }
}

# True when $Address matches an entry of a list that may use * (TrustedHosts is comma-separated,
# a proxy bypass list is semicolon-separated).
function Test-ListMatch {
    param([string]$Address, [string]$List, [string]$Separator)
    foreach ($entry in ($List -split $Separator | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        if ($entry -eq '<local>') { if ($Address -notmatch '\.') { return $true } }
        elseif ($Address -like $entry) { return $true }
    }
    $false
}

# One request to the WinRM port without signing in. 401 or 405 means the MTR's WinRM answered.
function Test-WinRmHttp {
    param([string]$Address, [switch]$Direct)
    try {
        $h = New-Object -ComObject WinHttp.WinHttpRequest.5.1
        if ($Direct) { $h.SetProxy(1) }
        $h.SetTimeouts(5000, 5000, 5000, 5000)
        $h.Open('POST', "http://${Address}:5985/wsman", $false)
        $h.Send('')
        "HTTP $($h.Status)"
    }
    catch { 'ERROR: ' + ($_.Exception.Message -split "`n")[0].Trim() }
}

Write-Host "test-mtr-connection.ps1 v$ScriptVersion   target: $Target   from: $env:COMPUTERNAME`n" -ForegroundColor Cyan

# 1. Ping
$ping = Test-Connection -ComputerName $Target -Count 1 -Quiet -ErrorAction SilentlyContinue
if ($ping) { Write-Check 'Ping' 'OK' 'replies' }
else { Write-Check 'Ping' 'WARN' 'no reply' 'The MTR may be off, on another network, or blocking ping. Carry on: the port check below is what matters.' }

# 2. Ports
$winrmOpen = Test-TcpPort -Address $Target -Port 5985
if ($winrmOpen) { Write-Check 'WinRM port 5985' 'OK' 'open' }
else { Write-Check 'WinRM port 5985' 'FAIL' 'closed or unreachable' 'Run the MTR setup script on it (it enables WinRM), or check the MTR is on and on this network.' }
$others = foreach ($p in @(@(5900, 'VNC'), @(3389, 'RDP'), @(445, 'SMB'), @(135, 'RPC'))) { '{0} {1}={2}' -f $p[1], $p[0], $(if (Test-TcpPort -Address $Target -Port $p[0]) { 'open' } else { 'closed' }) }
Write-Check 'Other ports' 'INFO' ($others -join '  ')

# 3. TrustedHosts
$trusted = "$((Get-Item WSMan:\localhost\Client\TrustedHosts -ErrorAction SilentlyContinue).Value)"
if (Test-ListMatch -Address $Target -List $trusted -Separator ',') { Write-Check 'TrustedHosts' 'OK' "covered by: $trusted" }
else { Write-Check 'TrustedHosts' 'WARN' "not covered by: $trusted" 'The sign-out tool adds it on first use (one administrator prompt).' }

# 4. WinHTTP proxy. WinRM uses it for every address that is not in its bypass list.
$netsh  = (& netsh winhttp show proxy) -join "`n"
$proxy  = if ($netsh -match 'Proxy Server\(s\)\s*:\s*(.+)') { $Matches[1].Trim() } else { '' }
$bypass = if ($netsh -match 'Bypass List\s*:\s*(.+)') { $Matches[1].Trim() } else { '' }
$viaProxy = $false
if (-not $proxy) { Write-Check 'WinHTTP proxy' 'OK' 'none (direct access)' }
elseif (Test-ListMatch -Address $Target -List $bypass -Separator ';') { Write-Check 'WinHTTP proxy' 'OK' "$proxy is set, but $Target is in its bypass list ($bypass)" }
else {
    $viaProxy = $true
    Write-Check 'WinHTTP proxy' 'WARN' "$proxy is set and $Target is not in its bypass list ($bypass)" 'WinRM would be sent to that proxy. The sign-out tool bypasses it (NoProxyServer); other WinRM tools on this PC will not.'
}

# 5. Does the MTR's WinRM answer?
if ($winrmOpen) {
    $direct = Test-WinRmHttp -Address $Target -Direct
    if ($direct -match '^HTTP (401|405|200)') { Write-Check 'WinRM answers (direct)' 'OK' "$direct - the MTR's WinRM service is answering" }
    else { Write-Check 'WinRM answers (direct)' 'FAIL' $direct 'Port 5985 is open but did not answer like WinRM. Check the WinRM service on the MTR.' }
    $default = Test-WinRmHttp -Address $Target
    if ($default -match '^HTTP') { Write-Check 'WinRM answers (via proxy)' 'OK' "$default - this PC's default route works too" }
    elseif ($viaProxy) { Write-Check 'WinRM answers (via proxy)' 'WARN' $default "Expected with the proxy above. If you do not need $proxy, 'netsh winhttp reset proxy' (elevated) removes it." }
    else { Write-Check 'WinRM answers (via proxy)' 'WARN' $default 'The default route failed although no proxy applies. The tool connects directly, so this may not matter.' }
}

# 6. Real sign-in, only when asked for
if ($Credential) {
    if (-not (Test-ListMatch -Address $Target -List $trusted -Separator ',')) {
        Write-Check 'Sign-in' 'FAIL' 'not tried' "$Target must be in TrustedHosts first: use the sign-out tool once, or run (elevated) Set-Item WSMan:\localhost\Client\TrustedHosts -Value '$Target' -Concatenate"
    } else {
        try {
            $opt = New-PSSessionOption -OpenTimeout 10000 -OperationTimeout 30000 -ProxyAccessType NoProxyServer
            $who = Invoke-Command -ComputerName $Target -Credential $Credential -Authentication Negotiate -SessionOption $opt -ErrorAction Stop -ScriptBlock { "$env:COMPUTERNAME, $(@(quser 2>$null | Select-Object -Skip 1).Count) user session(s)" }
            Write-Check 'Sign-in' 'OK' "signed in as $($Credential.UserName): $who"
        }
        catch { Write-Check 'Sign-in' 'FAIL' (($_.Exception.Message -split "`n")[0].Trim()) 'Access is denied = wrong account or password for this MTR. Check the client network register.' }
    }
} else {
    Write-Check 'Sign-in' 'INFO' 'not tested (run again with -Credential (Get-Credential Admin) to test it)'
}

Write-Host ''
if ($script:Problems.Count) {
    Write-Host "RESULT: the sign-out tool will not work with $Target yet:" -ForegroundColor Red
    $script:Problems | ForEach-Object { Write-Host "  - $_" -ForegroundColor Red }
    exit 1
}
Write-Host "RESULT: nothing found that stops the sign-out tool reaching $Target." -ForegroundColor Green
exit 0
