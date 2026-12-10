<#
    mtr-logoff.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (dot-sourced by it): lists the user sessions on an MTR
    and signs one out, and can restart the PC. This is the former stand-alone tool mtr_remote_logoff\mtr_loggoff_remote.ps1.

    It uses WinRM (Invoke-Command, Negotiate) as the local Admin account on the MTR.
    WinRM setup: mtr_setup_network\working_files\WinRM-Audit-Prerequisites.md.

    Passwords are tried in the order given (documented one first, then defaults). The window
    asks only when every one of them is refused: a sign-in box with Username (filled with Admin,
    can be changed, e.g. a PC with no local Admin) and Password. A typed sign-in that works is
    kept for the window and saved to the site's data\<Client>.credentials.csv (Save-MtrSignIn),
    so the next run uses it without asking. The diag window does the same.

    Before it connects it checks that the MTR is covered by this PC's WinRM TrustedHosts list
    and adds it if not (an administrator prompt appears for that one change).

    If an MTR will not connect, run working_files\test-mtr-connection.ps1 <address>: it checks
    ping, the WinRM port, TrustedHosts and this PC's proxy, and says which one is the problem.

    Every use writes to the main tool's log, logs\yyyy-MM-dd_mtr_remote_management.log, with the
    tag [logoff] (the diag window's lines have [diag]): each action, the raw quser output, and on
    a failure the full error plus a ping/port check of the MTR.
#>

$MtrLogoffModuleVersion = '2026.12.10-005'

function Write-MtrLogoffLog {
    param([string]$Text, [string]$Tag = 'logoff')
    [MtrToolWindows]::Log((@($Text -split "`r?`n") | ForEach-Object { "[$Tag] $_" }) -join "`n")
}

function Test-MtrLogoffPort {
    param([string]$Target, [int]$Port, [int]$TimeoutMs = 3000)
    $tcp = New-Object System.Net.Sockets.TcpClient
    try {
        $wait = $tcp.BeginConnect($Target, $Port, $null, $null)
        $wait.AsyncWaitHandle.WaitOne($TimeoutMs) -and $tcp.Connected
    }
    catch { $false }
    finally { $tcp.Close() }
}

function Write-MtrLogoffError {
    param($ErrorRecord, [string]$Target, [string]$Tag = 'logoff')
    $e = $ErrorRecord.Exception
    Write-MtrLogoffLog ("ERROR on ${Target}: " + $e.GetType().FullName + ': ' + $e.Message) -Tag $Tag
    Write-MtrLogoffLog ('  FullyQualifiedErrorId: ' + $ErrorRecord.FullyQualifiedErrorId) -Tag $Tag
    if ($e.PSObject.Properties['TransportMessage'] -and $e.TransportMessage) { Write-MtrLogoffLog ('  TransportMessage: ' + $e.TransportMessage) -Tag $Tag }
    if ($e.PSObject.Properties['ErrorCode']) { Write-MtrLogoffLog ('  ErrorCode: ' + $e.ErrorCode) -Tag $Tag }
    if ($e.InnerException) { Write-MtrLogoffLog ('  Inner: ' + $e.InnerException.GetType().FullName + ': ' + $e.InnerException.Message) -Tag $Tag }
    $ping  = Test-Connection -ComputerName $Target -Count 1 -Quiet
    $ports = foreach ($p in 135, 445, 3389, 5900, 5985) { '{0}={1}' -f $p, $(if (Test-MtrLogoffPort -Target $Target -Port $p -TimeoutMs 2000) { 'open' } else { 'closed' }) }
    Write-MtrLogoffLog ("  CHECK $Target  ping=$ping  ports: " + ($ports -join '  ')) -Tag $Tag
    Write-MtrLogoffLog ('  CHECK TrustedHosts: ' + (Get-Item WSMan:\localhost\Client\TrustedHosts -ErrorAction SilentlyContinue).Value) -Tag $Tag
}

# True when this PC's WinRM TrustedHosts list already covers the target. Entries
# are comma-separated and may use * (for example 10.3.*).
function Test-MtrLogoffTrustedHost {
    param([string]$Target)
    $list = "$((Get-Item WSMan:\localhost\Client\TrustedHosts -ErrorAction SilentlyContinue).Value)"
    foreach ($entry in ($list -split ',' | ForEach-Object { $_.Trim() } | Where-Object { $_ })) {
        if ($Target -like $entry) { return $true }
    }
    $false
}

# WinRM with Negotiate only talks to a workgroup machine that is in this PC's
# TrustedHosts. If the target is not covered, add it. That needs administrator
# rights, so when this window is not elevated the one change is made by an
# elevated helper (a UAC prompt appears).
function Confirm-MtrLogoffTrustedHost {
    param([string]$Target)
    if (Test-MtrLogoffTrustedHost -Target $Target) { return }
    if ($Target -notmatch '^[A-Za-z0-9][A-Za-z0-9.\-]*$') { throw "Not adding '$Target' to TrustedHosts: not a plain hostname or IP." }
    Write-MtrLogoffLog ("TRUSTEDHOSTS $Target is not covered by: " + (Get-Item WSMan:\localhost\Client\TrustedHosts -ErrorAction SilentlyContinue).Value + ' - adding it')
    $elevated = ([Security.Principal.WindowsPrincipal][Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
    try {
        if ($elevated) {
            Set-Item WSMan:\localhost\Client\TrustedHosts -Value $Target -Concatenate -Force -ErrorAction Stop
        } else {
            $cmd = "Set-Item WSMan:\localhost\Client\TrustedHosts -Value '$Target' -Concatenate -Force"
            Start-Process -FilePath powershell.exe -Verb RunAs -WindowStyle Hidden -Wait -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-Command', $cmd) -ErrorAction Stop
        }
    }
    catch { throw "Could not add $Target to this PC's TrustedHosts ($($_.Exception.Message)). Accept the administrator prompt, or run the tool as administrator." }
    if (-not (Test-MtrLogoffTrustedHost -Target $Target)) { throw "$Target is still not in this PC's TrustedHosts after trying to add it." }
    Write-MtrLogoffLog ('TRUSTEDHOSTS now: ' + (Get-Item WSMan:\localhost\Client\TrustedHosts -ErrorAction SilentlyContinue).Value)
}

# Runs a script block on the MTR with one username and password, or with -CurrentUser as the
# Windows account this tool runs as (no password: the sign-in box's "Use my Windows sign-in").
function Invoke-MtrLogoffCommand {
    param([string]$Target, [string]$Username, [string]$Password, [scriptblock]$Script, [object[]]$ScriptArgs, [switch]$CurrentUser)
    # NoProxyServer: WinRM otherwise goes through this PC's WinHTTP proxy for any address
    # that is not in the proxy bypass list, and fails with "the server name cannot be
    # resolved" when that proxy is unreachable. MTRs are always reached directly.
    $opt  = New-PSSessionOption -OpenTimeout 10000 -OperationTimeout 30000 -ProxyAccessType NoProxyServer
    $auth = @{}
    if (-not $CurrentUser) { $auth.Credential = New-Object System.Management.Automation.PSCredential($Username, (ConvertTo-SecureString $Password -AsPlainText -Force)) }
    Invoke-Command -ComputerName $Target @auth -Authentication Negotiate -SessionOption $opt -ScriptBlock $Script -ArgumentList $ScriptArgs -ErrorAction Stop
}

# The Windows account this tool runs as, DOMAIN\user, for the log and the sign-in box.
function Get-MtrCurrentUser { "$env:USERDOMAIN\$env:USERNAME" }

function ConvertFrom-MtrLogoffQuser {
    param([string[]]$Lines)
    foreach ($line in $Lines) {
        if ($line -match '^[\s>]*(?<user>\S+)\s+(?:(?<sess>\S+)\s+)?(?<id>\d+)\s+(?<state>Active|Disc)\b') {
            if ($Matches.user -eq 'USERNAME') { continue }
            [pscustomobject]@{ User = $Matches.user; Session = $Matches.sess; Id = [int]$Matches.id; State = $Matches.state }
        }
    }
}

# Saves a typed sign-in that worked to the site's sign-in file (data\<Client>.credentials.csv,
# git-ignored, local to this PC), so the tool uses it next time instead of asking again.
# $SaveTo: File, Client, Room, Description and IP of the site device; $null (a scanned or typed
# address, not a site device) saves nothing. The password is never written to the log.
function Save-MtrSignIn {
    param([hashtable]$SaveTo, [string]$Username, [string]$Password, [string]$Tag = 'logoff')
    if (-not $SaveTo -or -not $SaveTo.File) { return }
    try {
        $rows = @(if (Test-Path -LiteralPath $SaveTo.File) { Import-Csv -LiteralPath $SaveTo.File })
        $row = $rows | Where-Object { $_.Client -eq $SaveTo.Client -and $_.IP -eq $SaveTo.IP -and $_.Description -eq $SaveTo.Description } | Select-Object -First 1
        if ($row -and "$($row.Username)" -ceq $Username -and "$($row.Password)" -ceq $Password) { return }
        if (-not $row) {
            $row = [pscustomobject]@{ Client = $SaveTo.Client; Room = $SaveTo.Room; Description = $SaveTo.Description; IP = $SaveTo.IP; Username = ''; Password = ''; VncPassword = '' }
            $rows += $row
        }
        foreach ($pair in @(@('Username', $Username), @('Password', $Password))) {
            if ($row.PSObject.Properties[$pair[0]]) { $row.($pair[0]) = $pair[1] } else { $row | Add-Member -NotePropertyName $pair[0] -NotePropertyValue $pair[1] }
        }
        $rows | Export-Csv -LiteralPath $SaveTo.File -NoTypeInformation -Encoding UTF8
        Write-MtrLogoffLog "SAVED sign-in (user $Username) for $($SaveTo.IP) to $(Split-Path $SaveTo.File -Leaf)" -Tag $Tag
    }
    catch { Write-MtrLogoffLog "ERROR could not save the sign-in for $($SaveTo.IP) to $($SaveTo.File): $($_.Exception.Message)" -Tag $Tag }
}

# The sign-in box's text after a typed sign-in got "Access is denied". Windows UAC strips the admin
# rights from a local account (other than the built-in Administrator) that signs in over the
# network, so WinRM refuses it even with the right password, unless the PC has
# HKLM\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System LocalAccountTokenFilterPolicy = 1.
function Get-MtrSignInRefusedText {
    param([string]$Target, [string]$Username, [switch]$CurrentUser)
    if ($CurrentUser) { return "Access is denied for your Windows sign-in ($Username) on ${Target}.`nThat account is not an administrator there. Type a username and password instead." }
    "Access is denied for $Username on ${Target}.`nCheck the password. A local admin account other than the built-in Administrator is also refused over WinRM unless that PC has LocalAccountTokenFilterPolicy = 1. A domain admin account (DOMAIN\user) works without it."
}

# Small sign-in box: Username (filled with -Username, can be changed, e.g. on a PC with no local
# Admin) and a masked Password. -Message replaces the line above the boxes (used after a typed
# sign-in is refused, to say why). "Use my Windows sign-in" connects as the account this tool runs
# as, with no password (works where that account is an administrator, e.g. a domain PC, or this
# PC itself, where a typed sign-in to its own address is refused). Returns Username, Password and
# Current (true for that button), or $null when cancelled.
function Read-MtrLogoffPassword {
    param([string]$Target, [string]$Username, [string]$Message, $Owner)
    $ask = New-Object System.Windows.Forms.Form
    $ask.Text = 'MTR password'
    $ask.StartPosition = 'CenterParent'; $ask.FormBorderStyle = 'FixedDialog'; $ask.MaximizeBox = $false; $ask.MinimizeBox = $false
    $label = New-Object System.Windows.Forms.Label
    $label.Text = if ($Message) { $Message } else { "The documented and default passwords were refused.`nSign in to ${Target}:" }
    # The label is as tall as its text needs; everything below it moves down with it.
    $high = [System.Windows.Forms.TextRenderer]::MeasureText($label.Text, $ask.Font, (New-Object System.Drawing.Size(336, 0)), [System.Windows.Forms.TextFormatFlags]::WordBreak).Height
    $label.Location = New-Object System.Drawing.Point(12, 10); $label.Size = New-Object System.Drawing.Size(336, ([math]::Max(32, $high)))
    $y = $label.Bottom + 4
    $ask.ClientSize = New-Object System.Drawing.Size(360, ($y + 94))
    $lblUser = New-Object System.Windows.Forms.Label
    $lblUser.Text = 'Username:'; $lblUser.Location = New-Object System.Drawing.Point(12, ($y + 3)); $lblUser.AutoSize = $true
    $user = New-Object System.Windows.Forms.TextBox
    $user.Text = $Username
    $user.Location = New-Object System.Drawing.Point(80, $y); $user.Size = New-Object System.Drawing.Size(268, 22)
    $lblPass = New-Object System.Windows.Forms.Label
    $lblPass.Text = 'Password:'; $lblPass.Location = New-Object System.Drawing.Point(12, ($y + 31)); $lblPass.AutoSize = $true
    $box = New-Object System.Windows.Forms.TextBox
    $box.UseSystemPasswordChar = $true
    $box.Location = New-Object System.Drawing.Point(80, ($y + 28)); $box.Size = New-Object System.Drawing.Size(268, 22)
    $ok = New-Object System.Windows.Forms.Button
    $ok.Text = 'OK'; $ok.DialogResult = 'OK'; $ok.Location = New-Object System.Drawing.Point(192, ($y + 60)); $ok.Size = New-Object System.Drawing.Size(75, 24)
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = 'Cancel'; $cancel.DialogResult = 'Cancel'; $cancel.Location = New-Object System.Drawing.Point(273, ($y + 60)); $cancel.Size = New-Object System.Drawing.Size(75, 24)
    $mine = New-Object System.Windows.Forms.Button
    $mine.Text = 'Use my Windows sign-in'; $mine.DialogResult = 'Yes'; $mine.Location = New-Object System.Drawing.Point(12, ($y + 60)); $mine.Size = New-Object System.Drawing.Size(150, 24)
    (New-Object System.Windows.Forms.ToolTip).SetToolTip($mine, "Connect as $(Get-MtrCurrentUser), with no password")
    # OK (and Enter) only work once both boxes have text: an empty username or password cannot be tried.
    $ok.Enabled = $false
    $check = { $ok.Enabled = ($user.Text.Trim().Length -gt 0 -and $box.Text.Length -gt 0) }
    $user.Add_TextChanged($check); $box.Add_TextChanged($check)
    $ask.Controls.AddRange(@($label, $lblUser, $user, $lblPass, $box, $mine, $ok, $cancel))
    $ask.AcceptButton = $ok; $ask.CancelButton = $cancel
    $ask.ActiveControl = $box
    $result = if ($Owner) { $ask.ShowDialog($Owner) } else { $ask.ShowDialog() }
    $answer = if ($result -eq 'Yes') { [pscustomobject]@{ Username = (Get-MtrCurrentUser); Password = $null; Current = $true } }
              else { [pscustomobject]@{ Username = $user.Text.Trim(); Password = $box.Text; Current = $false } }
    $ask.Dispose()
    if ($result -eq 'OK' -or $result -eq 'Yes') { $answer } else { $null }
}

# -Address / -Name: the MTR the window opens on (its users are listed straight away). The address
# box can be changed to any hostname or IP; the heading then shows that device's own hostname,
# read from it when its users are listed. -Passwords: tried in order for -Username. -SaveTo: where a
# typed sign-in that works on -Address is saved (Save-MtrSignIn); not used for other addresses.
function Show-MtrLogoff {
    param([string]$Address, [string]$Name, [string]$Username = 'Admin', [string[]]$Passwords = @(), [hashtable]$SaveTo, $Owner)

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = 'Windows Remote Logoff Tool'
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'FixedDialog'
    $dialog.MaximizeBox     = $false
    $dialog.MinimizeBox     = $false
    $dialog.ClientSize      = New-Object System.Drawing.Size(440, 318)

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = if ($Name) { $Name } else { $Address }
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(408, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $lblHost          = New-Object System.Windows.Forms.Label
    $lblHost.Text     = 'Hostname or IP:'
    $lblHost.Location = New-Object System.Drawing.Point(16, 48)
    $lblHost.AutoSize = $true

    $txtHost          = New-Object System.Windows.Forms.TextBox
    $txtHost.Location = New-Object System.Drawing.Point(110, 45)
    $txtHost.Size     = New-Object System.Drawing.Size(206, 22)
    $txtHost.Text     = $Address

    $btnList          = New-Object System.Windows.Forms.Button
    $btnList.Text     = 'List users'
    $btnList.Location = New-Object System.Drawing.Point(324, 43)
    $btnList.Size     = New-Object System.Drawing.Size(100, 26)

    $lstSessions          = New-Object System.Windows.Forms.ListBox
    $lstSessions.Location = New-Object System.Drawing.Point(16, 80)
    $lstSessions.Size     = New-Object System.Drawing.Size(408, 160)

    $btnSignOut          = New-Object System.Windows.Forms.Button
    $btnSignOut.Text     = 'Sign out selected'
    $btnSignOut.Location = New-Object System.Drawing.Point(16, 250)
    $btnSignOut.Size     = New-Object System.Drawing.Size(130, 28)

    $btnRestart          = New-Object System.Windows.Forms.Button
    $btnRestart.Text     = 'Restart PC'
    $btnRestart.Location = New-Object System.Drawing.Point(294, 250)
    $btnRestart.Size     = New-Object System.Drawing.Size(130, 28)

    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.ForeColor = [System.Drawing.SystemColors]::GrayText
    $lblStatus.Location  = New-Object System.Drawing.Point(16, 290)
    $lblStatus.Size      = New-Object System.Drawing.Size(408, 18)

    $dialog.Controls.AddRange(@($title, $lblHost, $txtHost, $btnList, $lstSessions, $btnSignOut, $btnRestart, $lblStatus))
    $dialog.AcceptButton = $btnList

    $script:MtrLogoffSessions = @()
    $script:MtrLogoffWorking  = @{}     # target -> the Username and Password that worked
    $script:MtrLogoffListed   = ''      # the address the session list on screen came from

    $setStatus = { param([string]$Text) $lblStatus.Text = $Text; $dialog.Refresh() }

    # The heading: the name the window was opened with while the address is the
    # one it was opened on; otherwise the device's own hostname (once known) and the address typed.
    $setHeading = {
        param([string]$Target, [string]$Hostname)
        $text = if ($Name -and $Target -eq $Address) { $Name } elseif ($Hostname) { "$Hostname   ($Target)" } else { $Target }
        $title.Text = $text
    }

    # Runs a script block on the target: the password that worked before, else each candidate in
    # turn (only "Access is denied" moves on to the next), else asks.
    $run = {
        param([string]$Target, [scriptblock]$Script, [object[]]$ScriptArgs)
        if (-not (Test-MtrLogoffPort -Target $Target -Port 5985)) { throw "WinRM port 5985 is closed or unreachable on $Target (WinRM not enabled, or host off)." }
        if (-not (Test-MtrLogoffTrustedHost -Target $Target)) { & $setStatus "Adding $Target to this PC's TrustedHosts ..." }
        Confirm-MtrLogoffTrustedHost -Target $Target
        $login = $script:MtrLogoffWorking[$Target]
        if ($login -and $login.Current) {
            try { return (Invoke-MtrLogoffCommand -Target $Target -CurrentUser -Script $Script -ScriptArgs $ScriptArgs) }
            catch {
                if ($_.Exception.Message -notmatch 'Access is denied') { throw }
                Write-MtrLogoffLog "ACCESS DENIED on $Target for the Windows sign-in $($login.Username) (worked before)"
                $script:MtrLogoffWorking.Remove($Target); $login = $null
            }
        }
        $user = if ($login) { $login.Username } else { $Username }
        $candidates = if ($login) { @($login.Password) } else { @($Passwords | Where-Object { $_ } | Select-Object -Unique) }
        foreach ($candidate in $candidates) {
            try {
                $result = Invoke-MtrLogoffCommand -Target $Target -Username $user -Password $candidate -Script $Script -ScriptArgs $ScriptArgs
                $script:MtrLogoffWorking[$Target] = [pscustomobject]@{ Username = $user; Password = $candidate }
                return $result
            }
            catch {
                if ($_.Exception.Message -notmatch 'Access is denied') { throw }
                Write-MtrLogoffLog "ACCESS DENIED on $Target for $user with password $([array]::IndexOf(@($candidates), $candidate) + 1) of $(@($candidates).Count)"
            }
        }
        $message = ''      # after a typed sign-in is refused: why, in the box
        while ($true) {
            $typed = Read-MtrLogoffPassword -Target $Target -Username $user -Message $message -Owner $dialog
            if ($null -eq $typed) { throw "No sign-in was accepted on $Target (the sign-in box was cancelled)." }
            if ($typed.Current) {
                try {
                    $result = Invoke-MtrLogoffCommand -Target $Target -CurrentUser -Script $Script -ScriptArgs $ScriptArgs
                    Write-MtrLogoffLog "SIGNED IN on $Target with the Windows sign-in $($typed.Username)"
                    $script:MtrLogoffWorking[$Target] = $typed
                    return $result
                }
                catch {
                    if ($_.Exception.Message -notmatch 'Access is denied') { throw }
                    Write-MtrLogoffLog "ACCESS DENIED on $Target for the Windows sign-in $($typed.Username)"
                    $message = Get-MtrSignInRefusedText -Target $Target -Username $typed.Username -CurrentUser
                    continue
                }
            }
            if ($typed.Username -ne $user) { Write-MtrLogoffLog "USERNAME for $Target changed from $user to $($typed.Username)"; $user = $typed.Username }
            try {
                $result = Invoke-MtrLogoffCommand -Target $Target -Username $user -Password $typed.Password -Script $Script -ScriptArgs $ScriptArgs
                $script:MtrLogoffWorking[$Target] = [pscustomobject]@{ Username = $user; Password = $typed.Password }
                if ($Target -eq $Address) { Save-MtrSignIn -SaveTo $SaveTo -Username $user -Password $typed.Password }
                return $result
            }
            catch {
                if ($_.Exception.Message -notmatch 'Access is denied') { throw }
                Write-MtrLogoffLog "ACCESS DENIED on $Target for $user with the typed password"
                $message = Get-MtrSignInRefusedText -Target $Target -Username $user
            }
        }
    }

    $update = {
        param([string]$Target)
        $lstSessions.Items.Clear()
        $script:MtrLogoffSessions = @()
        $script:MtrLogoffListed   = ''
        & $setHeading $Target ''
        & $setStatus "Querying $Target ..."
        Write-MtrLogoffLog "LIST users on $Target"
        # The first line back is the MTR's hostname, the rest is quser's output.
        $answer = @(& $run $Target { $env:COMPUTERNAME; (quser 2>&1 | Out-String) -split "`r?`n" } @())
        $hostname = "$($answer[0])".Trim()
        $raw = @($answer | Select-Object -Skip 1)
        & $setHeading $Target $hostname
        Write-MtrLogoffLog "hostname of ${Target}: $hostname"
        Write-MtrLogoffLog ('quser output from ' + $Target + ':')
        Write-MtrLogoffLog (($raw | Where-Object { $_ }) -join [Environment]::NewLine)
        $script:MtrLogoffSessions = @(ConvertFrom-MtrLogoffQuser -Lines $raw)
        $script:MtrLogoffListed   = $Target
        foreach ($s in $script:MtrLogoffSessions) {
            $where = if ($s.Session) { $s.Session } else { 'no console' }
            [void]$lstSessions.Items.Add(('{0}   (session {1}, {2}, {3})' -f $s.User, $s.Id, $s.State, $where))
        }
        Write-MtrLogoffLog ('parsed ' + $script:MtrLogoffSessions.Count + ' session(s) on ' + $Target)
        if ($script:MtrLogoffSessions.Count -eq 0) { & $setStatus "No users signed in on $Target." }
        else { & $setStatus "$($script:MtrLogoffSessions.Count) session(s) on $Target." }
    }

    $fail = {
        param($ErrorRecord, [string]$Target)
        Write-MtrLogoffError -ErrorRecord $ErrorRecord -Target $Target
        & $setStatus ("Failed on ${Target}: " + $ErrorRecord.Exception.Message + '  (see log)')
    }

    # A different address in the box: the list and heading on screen belong to another PC, so they go.
    # Sign out then needs a new List users, and Restart asks about the address typed, nothing else.
    $txtHost.Add_TextChanged({
        $t = $txtHost.Text.Trim()
        if ($t -eq $script:MtrLogoffListed) { return }
        $lstSessions.Items.Clear()
        $script:MtrLogoffSessions = @()
        $script:MtrLogoffListed   = ''
        & $setHeading $t ''
        $lblStatus.Text = if ($t) { "Address changed. List users to see who is signed in on $t." } else { '' }
    })

    $btnList.Add_Click({
        $t = $txtHost.Text.Trim()
        if (-not $t) { & $setStatus 'Enter a hostname or IP first.'; return }
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try { & $update $t } catch { & $fail $_ $t } finally { $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
    })

    $btnSignOut.Add_Click({
        $t = $txtHost.Text.Trim()
        if (-not $t) { & $setStatus 'Enter a hostname or IP first.'; return }
        if ($t -ne $script:MtrLogoffListed) { & $setStatus "List users on $t first."; return }
        $i = $lstSessions.SelectedIndex
        if ($i -lt 0) { & $setStatus 'Select a session first.'; return }
        $s = $script:MtrLogoffSessions[$i]
        $answer = [System.Windows.Forms.MessageBox]::Show($dialog, "Sign out $($s.User) (session $($s.Id)) on ${t}?", 'Confirm sign-out', 'YesNo', 'Question')
        if ($answer -ne 'Yes') { return }
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            Write-MtrLogoffLog ('LOGOFF ' + $s.User + ' (session ' + $s.Id + ') on ' + $t)
            [void](& $run $t { param($id) logoff $id } @($s.Id))
            Write-MtrLogoffLog 'logoff sent'
            & $update $t
        }
        catch { & $fail $_ $t }
        finally { $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
    })

    # Restarts the PC at the address in the box. The restart is given a 5 second delay so the
    # command comes back over WinRM before the PC goes down; /f closes programs without waiting.
    $btnRestart.Add_Click({
        $t = $txtHost.Text.Trim()
        if (-not $t) { & $setStatus 'Enter a hostname or IP first.'; return }
        $signedIn = if ($t -eq $script:MtrLogoffListed -and $script:MtrLogoffSessions.Count) { "`n`n$($script:MtrLogoffSessions.Count) user session(s) on it will be closed without saving." } else { '' }
        $what = if ($title.Text.Contains($t)) { $title.Text } else { "$($title.Text) ($t)" }
        $answer = [System.Windows.Forms.MessageBox]::Show($dialog, "Restart $what now?$signedIn", 'Confirm restart', 'YesNo', 'Warning', 'Button2')
        if ($answer -ne 'Yes') { return }
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        try {
            Write-MtrLogoffLog "RESTART $t"
            $out = @(& $run $t { (shutdown.exe /r /f /t 5 2>&1 | Out-String).Trim(); $LASTEXITCODE } @())
            $code = "$($out[-1])"
            Write-MtrLogoffLog "shutdown.exe exit code $code  $($out[0])"
            if ($code -ne '0') { throw "The PC refused the restart (exit code $code): $($out[0])" }
            $lstSessions.Items.Clear()
            $script:MtrLogoffSessions = @()
            $script:MtrLogoffListed   = ''
            & $setStatus "Restart sent to $t. It will be back in a few minutes."
        }
        catch { & $fail $_ $t }
        finally { $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
    })

    Write-MtrLogoffLog ("OPEN v$MtrLogoffModuleVersion as $env:USERNAME on $env:COMPUTERNAME for '$Name' $Address (passwords to try: $(@($Passwords | Where-Object { $_ } | Select-Object -Unique).Count))")
    $dialog.Add_Shown({ if ($txtHost.Text.Trim()) { $btnList.PerformClick() } })
    # Version line under the heading, like the main window; everything below it moves down to make room.
    foreach ($control in @($dialog.Controls)) { if ($control.Top -ge 30) { $control.Top += 18 } }
    $dialog.ClientSize = New-Object System.Drawing.Size($dialog.ClientSize.Width, ($dialog.ClientSize.Height + 18))
    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $MtrLogoffModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(($dialog.ClientSize.Width - 32), 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $dialog.Controls.Add($versionLine)
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $dialog.Dispose()
}

# For the main tool's scan: asks a Windows PC about itself over WinRM. Only when the address is
# already in this PC's TrustedHosts (a scan never raises the administrator prompt). Tries each
# password; returns Hostname, Maker, Model, Serial, Bios, Windows, TeamsRooms and Password (the one
# that worked); the string 'REFUSED' when every password got "Access is denied"; $null otherwise.
function Get-MtrSystemInfo {
    param([string]$Target, [string]$Username = 'Admin', [string[]]$Passwords = @())
    if (-not (Test-MtrLogoffTrustedHost -Target $Target)) { return $null }
    foreach ($candidate in @($Passwords | Where-Object { $_ } | Select-Object -Unique)) {
        try {
            $opt  = New-PSSessionOption -OpenTimeout 6000 -OperationTimeout 15000 -ProxyAccessType NoProxyServer
            $cred = New-Object System.Management.Automation.PSCredential($Username, (ConvertTo-SecureString $candidate -AsPlainText -Force))
            $r = Invoke-Command -ComputerName $Target -Credential $cred -Authentication Negotiate -SessionOption $opt -ErrorAction Stop -ScriptBlock {
                $cs = Get-CimInstance Win32_ComputerSystem; $bios = Get-CimInstance Win32_BIOS; $os = Get-CimInstance Win32_OperatingSystem
                $app = Get-AppxPackage -AllUsers -Name 'Microsoft.SkypeRoomSystem' -ErrorAction SilentlyContinue | Select-Object -First 1
                [pscustomobject]@{ Hostname = $env:COMPUTERNAME; Maker = $cs.Manufacturer; Model = $cs.Model; Serial = $bios.SerialNumber; Bios = $bios.SMBIOSBIOSVersion; Windows = "$($os.Caption) $($os.Version)" -replace '^Microsoft ', ''; TeamsRooms = "$($app.Version)" }
            }
            return [pscustomobject]@{ Hostname = "$($r.Hostname)"; Maker = "$($r.Maker)"; Model = "$($r.Model)"; Serial = "$($r.Serial)"; Bios = "$($r.Bios)"; Windows = "$($r.Windows)"; TeamsRooms = "$($r.TeamsRooms)"; Password = $candidate }
        }
        catch { if ($_.Exception.Message -notmatch 'Access is denied') { return $null }; $refused = $true }
    }
    if ($refused) { 'REFUSED' } else { $null }
}
