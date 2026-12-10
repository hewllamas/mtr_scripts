<#
    mtr-diag-remote.ps1
    Author: Matt Llamas

    Module of mtr_remote_management.ps1 (opened in a window of its own): runs the read-only
    diagnostic mtr_diag\mtr_diag.ps1 on an MTR over WinRM and brings its zip back.

    What it does on the MTR, as the local Admin account:
      1. writes a copy of mtr_diag.ps1 to a folder in that account's TEMP
      2. runs it there with powershell.exe, exactly as the launcher does locally; what it prints
         appears in the window as it happens
      3. the zip is copied back to this PC: logs\mtr_diag_logs in the management tool's folder
      4. the TEMP folder is deleted again, also when the run fails or the window is closed.
         Only when the zip cannot be copied back does it stay: the output box says where it is,
         and the next Run asks first, because a new run deletes it
    mtr_diag.ps1 itself changes nothing on the MTR.

    Monitor: after the report it watches camera / USB devices for the number of minutes set
    (default 0 = report only) and each drop or reconnect shows in the window. Locally the
    monitor is stopped with Ctrl+C; here the Stop button does it, by creating the file that
    mtr_diag.ps1 -StopFile watches for. The zip is still written and brought back.

    Sign-in, the TrustedHosts check and the log are shared with the logoff tool (mtr-logoff.ps1); its log lines have the tag [diag].
    The window signs in as it opens (the sign-in box comes up then, when needed), so Run does not ask.
#>

$MtrDiagRemoteModuleVersion = '2026.12.10-006'

. (Join-Path $PSScriptRoot 'mtr-logoff.ps1')

# Opens a WinRM session, trying each password in turn ("Access is denied" moves on), then asking
# for a username and password. A typed sign-in that works is saved to -SaveTo (Save-MtrSignIn).
# "Use my Windows sign-in" in the box connects with no credential (as this tool's own account);
# -CurrentFirst tries that first (it worked on the last Run). Returns Session, Credential (the one
# that worked; $null for the Windows sign-in) and Current, or $null when the sign-in box was cancelled.
function New-MtrDiagSession {
    param([string]$Target, [string]$Username, [string[]]$Passwords, [int]$OperationMinutes, $Owner, [hashtable]$SaveTo, [switch]$CurrentFirst)
    if (-not (Test-MtrLogoffPort -Target $Target -Port 5985)) { throw "WinRM port 5985 is closed or unreachable on $Target (WinRM not enabled, or host off)." }
    Confirm-MtrLogoffTrustedHost -Target $Target
    $opt = New-PSSessionOption -OpenTimeout 10000 -OperationTimeout ($OperationMinutes * 60000) -ProxyAccessType NoProxyServer
    $open = {
        param([string]$Password)
        $cred = New-Object System.Management.Automation.PSCredential($Username, (ConvertTo-SecureString $Password -AsPlainText -Force))
        [pscustomobject]@{ Session = (New-PSSession -ComputerName $Target -Credential $cred -Authentication Negotiate -SessionOption $opt -ErrorAction Stop); Credential = $cred; Current = $false }
    }
    $openCurrent = { [pscustomobject]@{ Session = (New-PSSession -ComputerName $Target -Authentication Negotiate -SessionOption $opt -ErrorAction Stop); Credential = $null; Current = $true } }
    if ($CurrentFirst) {
        try { return (& $openCurrent) }
        catch {
            if ($_.Exception.Message -notmatch 'Access is denied') { throw }
            Write-MtrLogoffLog "ACCESS DENIED on $Target for the Windows sign-in $(Get-MtrCurrentUser) (worked before)" -Tag diag
        }
    }
    foreach ($candidate in @($Passwords | Where-Object { $_ } | Select-Object -Unique)) {
        try { return (& $open $candidate) } catch { if ($_.Exception.Message -notmatch 'Access is denied') { throw } }
    }
    $message = ''      # after a typed sign-in is refused: why, in the box
    while ($true) {
        $typed = Read-MtrLogoffPassword -Target $Target -Username $Username -Message $message -Owner $Owner
        if ($null -eq $typed) { return $null }
        if ($typed.Current) {
            try { $opened = & $openCurrent }
            catch {
                if ($_.Exception.Message -notmatch 'Access is denied') { throw }
                Write-MtrLogoffLog "ACCESS DENIED on $Target for the Windows sign-in $($typed.Username)" -Tag diag
                $message = Get-MtrSignInRefusedText -Target $Target -Username $typed.Username -CurrentUser
                continue
            }
            Write-MtrLogoffLog "SIGNED IN on $Target with the Windows sign-in $($typed.Username)" -Tag diag
            return $opened
        }
        if ($typed.Username -ne $Username) { Write-MtrLogoffLog "USERNAME for $Target changed from $Username to $($typed.Username)" -Tag diag; $Username = $typed.Username }
        try { $opened = & $open $typed.Password }
        catch {
            if ($_.Exception.Message -notmatch 'Access is denied') { throw }
            Write-MtrLogoffLog "ACCESS DENIED on $Target for $Username with the typed password" -Tag diag
            $message = Get-MtrSignInRefusedText -Target $Target -Username $Username
            continue
        }
        Save-MtrSignIn -SaveTo $SaveTo -Username $Username -Password $typed.Password -Tag diag
        return $opened
    }
}

function Show-MtrDiagRemote {
    param([string]$Address, [string]$Name, [string]$Username = 'Admin', [string[]]$Passwords = @(), [string]$DiagScript, [string]$OutDir, [hashtable]$SaveTo, $Owner)

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text            = 'MTR Remote Diagnostic'
    $dialog.StartPosition   = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.FormBorderStyle = 'Sizable'      # can be resized or maximised; the output box grows with it
    $dialog.ClientSize      = New-Object System.Drawing.Size(760, 560)
    $dialog.MinimumSize     = $dialog.Size

    $title           = New-Object System.Windows.Forms.Label
    $title.Text      = if ($Name) { "$Name   ($Address)" } else { $Address }
    $title.Font      = New-Object System.Drawing.Font($dialog.Font, [System.Drawing.FontStyle]::Bold)
    $title.Location  = New-Object System.Drawing.Point(16, 12)
    $title.Size      = New-Object System.Drawing.Size(728, 18)
    $title.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter

    $lblDays          = New-Object System.Windows.Forms.Label
    $lblDays.Text     = 'Days of event logs:'
    $lblDays.Location = New-Object System.Drawing.Point(16, 48)
    $lblDays.AutoSize = $true
    $numDays          = New-Object System.Windows.Forms.NumericUpDown
    $numDays.Minimum  = 1; $numDays.Maximum = 3650; $numDays.Value = 60
    $numDays.Location = New-Object System.Drawing.Point(124, 45)
    $numDays.Size     = New-Object System.Drawing.Size(56, 22)

    $lblMonitor          = New-Object System.Windows.Forms.Label
    $lblMonitor.Text     = 'Monitor camera / USB for (minutes, 0 = report only):'
    $lblMonitor.Location = New-Object System.Drawing.Point(200, 48)
    $lblMonitor.AutoSize = $true
    $numMonitor          = New-Object System.Windows.Forms.NumericUpDown
    $numMonitor.Minimum  = 0; $numMonitor.Maximum = 720; $numMonitor.Value = 0
    $numMonitor.Location = New-Object System.Drawing.Point(466, 45)
    $numMonitor.Size     = New-Object System.Drawing.Size(56, 22)

    $btnRun          = New-Object System.Windows.Forms.Button
    $btnRun.Text     = 'Run Diagnostic'
    $btnRun.Location = New-Object System.Drawing.Point(544, 43)
    $btnRun.Size     = New-Object System.Drawing.Size(110, 26)

    $btnStop          = New-Object System.Windows.Forms.Button
    $btnStop.Text     = 'Stop'
    $btnStop.Location = New-Object System.Drawing.Point(662, 43)
    $btnStop.Size     = New-Object System.Drawing.Size(82, 26)
    $btnStop.Enabled  = $false

    $txt            = New-Object System.Windows.Forms.TextBox
    $txt.Multiline  = $true
    $txt.ReadOnly   = $true
    $txt.ScrollBars = 'Both'
    $txt.WordWrap   = $false
    $txt.BackColor  = [System.Drawing.SystemColors]::Window
    $txt.Font       = New-Object System.Drawing.Font('Consolas', 9)
    $txt.Location   = New-Object System.Drawing.Point(16, 80)
    $txt.Size       = New-Object System.Drawing.Size(728, 430)
    $txt.Text       = "Runs the read-only diagnostic (mtr_diag.ps1) on this MTR over WinRM and brings the zip back.`r`nNothing on the MTR is changed. The report takes under a minute.`r`nMonitor minutes above 0 then watch camera / USB drops.`r`nStop ends the monitor early; the zip is still saved."

    $btnFolder          = New-Object System.Windows.Forms.Button
    $btnFolder.Text     = 'Open Logs Folder'
    $btnFolder.Location = New-Object System.Drawing.Point(16, 522)
    $btnFolder.Size     = New-Object System.Drawing.Size(120, 26)

    $lblStatus           = New-Object System.Windows.Forms.Label
    $lblStatus.ForeColor = [System.Drawing.SystemColors]::GrayText
    $lblStatus.Location  = New-Object System.Drawing.Point(148, 527)
    $lblStatus.Size      = New-Object System.Drawing.Size(596, 18)

    $dialog.Controls.AddRange(@($title, $lblDays, $numDays, $lblMonitor, $numMonitor, $btnRun, $btnStop, $txt, $btnFolder, $lblStatus))

    $anchor = [System.Windows.Forms.AnchorStyles]
    $title.Anchor     = $anchor::Top -bor $anchor::Left -bor $anchor::Right
    $btnRun.Anchor    = $anchor::Top -bor $anchor::Right
    $btnStop.Anchor   = $anchor::Top -bor $anchor::Right
    $txt.Anchor       = $anchor::Top -bor $anchor::Bottom -bor $anchor::Left -bor $anchor::Right
    $btnFolder.Anchor = $anchor::Bottom -bor $anchor::Left
    $lblStatus.Anchor = $anchor::Bottom -bor $anchor::Left -bor $anchor::Right

    # Everything one run needs, shared by the handlers below. Login: the username and password that
    # worked, tried first (and alone) on the next Run in this window.
    $run = @{ Job = $null; Session = $null; Credential = $null; Started = $null; MonitorStarted = $null; Minutes = 0; Result = $null; Stopping = $false; KeptZip = $null; Login = $null }
    $poll = New-Object System.Windows.Forms.Timer
    $poll.Interval = 500

    $clock = { param([timespan]$Span) '{0}:{1:D2}' -f [int][math]::Floor($Span.TotalMinutes), $Span.Seconds }

    $btnFolder.Add_Click({
        if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        Start-Process -FilePath explorer.exe -ArgumentList ('"{0}"' -f $OutDir)
    })

    # Deletes the run's folder on the MTR, first ending a diagnostic that is still running from it
    # (it only reads, so ending it is safe). It does not wait for the delete for more than 8 seconds.
    $cleanRemote = {
        if (-not $run.Session) { return }
        try {
            $clean = Invoke-Command -Session $run.Session -AsJob -ErrorAction Stop -ScriptBlock {
                Get-CimInstance Win32_Process -Filter "Name='powershell.exe'" -ErrorAction SilentlyContinue |
                    Where-Object { $_.CommandLine -like '*mtr_diag_remote*' } |
                    ForEach-Object { Stop-Process -Id $_.ProcessId -Force -ErrorAction SilentlyContinue }
                Start-Sleep -Milliseconds 300
                Remove-Item -LiteralPath (Join-Path $env:TEMP 'mtr_diag_remote') -Recurse -Force -ErrorAction SilentlyContinue
            }
            [void](Wait-Job -Job $clean -Timeout 8)
            Remove-Job -Job $clean -Force -ErrorAction SilentlyContinue
        }
        catch { }
    }

    # Ends a run: fetches the zip, clears up on the MTR, closes the session.
    $finish = {
        param([string]$Failure)
        $poll.Stop()
        $took = if ($run.Started) { [int]((Get-Date) - $run.Started).TotalSeconds } else { 0 }
        $keepRemote = $false      # true when the zip could not be fetched: it then stays on the MTR
        try {
            if ($Failure) { throw $Failure }
            $result = $run.Result
            if (-not $result) { throw 'The diagnostic ended without reporting a result.' }
            if ($result.Zip) {
                if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
                $local = Join-Path $OutDir (Split-Path $result.Zip -Leaf)
                try {
                    Copy-Item -Path $result.Zip -Destination $local -FromSession $run.Session -Force -ErrorAction Stop
                    if (-not (Test-Path -LiteralPath $local)) { throw 'the file did not arrive' }
                }
                catch {
                    $keepRemote = $true
                    $run.KeptZip = $result.Zip
                    # In full in the output box: the status line is too short to show the path.
                    $txt.AppendText("`r`nTHE ZIP WAS NOT COPIED TO THIS PC.`r`nReason: $($_.Exception.Message)`r`nIt is still on the MTR: $($result.Zip)`r`nCopy it from there before the next run on this MTR: a new run deletes it.`r`n")
                    throw "The zip could not be copied to this PC. It is still on the MTR; see the output box."
                }
                $lblStatus.Text = "Done in $took s$(if ($run.Stopping) { ' (monitor stopped early)' }). Saved $(Split-Path $local -Leaf)"
                Write-MtrLogoffLog "DIAG done on $Address ($($result.Hostname)): exit $($result.ExitCode), zip $local" -Tag diag
            }
            else {
                $lblStatus.Text = "Finished in $took s with exit code $($result.ExitCode), no zip."
                Write-MtrLogoffLog "DIAG on $Address ended with exit $($result.ExitCode) and no zip" -Tag diag
            }
        }
        catch {
            Write-MtrLogoffError -ErrorRecord $_ -Target $Address -Tag diag
            $lblStatus.Text = "Failed on ${Address}: $($_.Exception.Message)  (see log)"
        }
        finally {
            if (-not $keepRemote) { & $cleanRemote }
            if ($run.Job) { Remove-Job -Job $run.Job -Force -ErrorAction SilentlyContinue }
            if ($run.Session) { Remove-PSSession $run.Session -ErrorAction SilentlyContinue }
            $run.Job = $null; $run.Session = $null
            $btnRun.Enabled = $true; $btnStop.Enabled = $false; $numDays.Enabled = $true; $numMonitor.Enabled = $true
            $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    }

    # Twice a second: show what the MTR has printed since last time, and notice when it has finished.
    $poll.Add_Tick({
        if (-not $run.Job) { return }
        # The state is read before the output: a run that ends between the two is then picked up
        # on the next tick with its last output (the result) already collected.
        $ended = $run.Job.State -in 'Completed', 'Failed', 'Stopped', 'Disconnected'
        $lines = New-Object System.Collections.Generic.List[string]
        foreach ($item in @(Receive-Job -Job $run.Job -ErrorAction SilentlyContinue)) {
            if ($item -is [string]) {
                $lines.Add($item)
                if (-not $run.MonitorStarted -and $item -match '^MONITORING ') { $run.MonitorStarted = Get-Date }
            }
            elseif ($item.PSObject.Properties['MtrDiagResult']) { $run.Result = $item }
        }
        if ($lines.Count) { $txt.AppendText(($lines -join "`r`n") + "`r`n") }
        if ($ended) {
            $failure = if ($run.Job.State -ne 'Completed') { "The remote run ended as $($run.Job.State): $($run.Job.ChildJobs[0].JobStateInfo.Reason.Message)" } else { '' }
            & $finish $failure
            return
        }
        if ($run.Stopping) { $lblStatus.Text = 'Stopping the monitor and saving the zip ...' }
        elseif ($run.MonitorStarted) { $lblStatus.Text = "Monitoring: $(& $clock ((Get-Date) - $run.MonitorStarted)) of $($run.Minutes):00. Stop ends it early and still saves the zip." }
        else { $lblStatus.Text = "Report running on $Address ... $([int]((Get-Date) - $run.Started).TotalSeconds) s" }
    })

    # Opens a WinRM session with the sign-in that worked before in this window (no box), else the
    # passwords given, else asks. Remembers the sign-in in $run.Login. Returns what
    # New-MtrDiagSession returns, or $null when the box was cancelled.
    $signIn = {
        param([int]$OperationMinutes)
        $typedLogin = $run.Login -and -not $run.Login.Current
        $user  = if ($typedLogin) { $run.Login.Username } else { $Username }
        $tries = if ($typedLogin) { @($run.Login.Password) } else { $Passwords }
        $opened = New-MtrDiagSession -Target $Address -Username $user -Passwords $tries -OperationMinutes $OperationMinutes -Owner $dialog -SaveTo $SaveTo -CurrentFirst:([bool]($run.Login -and $run.Login.Current))
        if ($opened) {
            $run.Login = if ($opened.Current) { [pscustomobject]@{ Username = (Get-MtrCurrentUser); Current = $true } }
                         else { [pscustomobject]@{ Username = $opened.Credential.UserName; Password = $opened.Credential.GetNetworkCredential().Password; Current = $false } }
        }
        $opened
    }

    # Signs in as the window opens, as the logoff window does: the sign-in box (when needed) comes up
    # now, and Run then starts without asking. The session is closed again: Run opens its own, with
    # a time limit that fits the monitor minutes.
    $dialog.Add_Shown({
        $btnRun.Enabled = $false
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $lblStatus.Text = "Signing in to $Address ..."
        $dialog.Refresh()
        try {
            $opened = & $signIn 1
            if ($opened) {
                Remove-PSSession $opened.Session -ErrorAction SilentlyContinue
                $lblStatus.Text = "Signed in to $Address as $($run.Login.Username). Set the options and click Run Diagnostic."
                Write-MtrLogoffLog "DIAG signed in to $Address as $($run.Login.Username)" -Tag diag
            }
            else { $lblStatus.Text = "Not signed in to $Address. Run Diagnostic asks again." }
        }
        catch {
            Write-MtrLogoffError -ErrorRecord $_ -Target $Address -Tag diag
            $lblStatus.Text = "Could not sign in to ${Address}: $($_.Exception.Message)  (see log)"
        }
        finally {
            $btnRun.Enabled = $true
            $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
        }
    })

    $btnRun.Add_Click({
        if (-not (Test-Path -LiteralPath $DiagScript)) { $lblStatus.Text = "The diagnostic script was not found at $DiagScript"; return }
        if ($run.KeptZip) {
            $answer = [System.Windows.Forms.MessageBox]::Show($dialog, "The zip of the last run is still on the MTR and was not copied to this PC:`n$($run.KeptZip)`n`nA new run deletes it. Run anyway?", 'Zip not copied', 'YesNo', 'Warning', 'Button2')
            if ($answer -ne 'Yes') { return }
            $run.KeptZip = $null
        }
        $run.Minutes = [int]$numMonitor.Value
        $run.Result = $null; $run.MonitorStarted = $null; $run.Stopping = $false
        $btnRun.Enabled = $false; $numDays.Enabled = $false; $numMonitor.Enabled = $false
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $lblStatus.Text = "Connecting to $Address ..."
        $txt.Clear()
        $dialog.Refresh()
        try {
            $opened = & $signIn ($run.Minutes + 20)
            if (-not $opened) { throw "No sign-in was accepted (the sign-in box was cancelled). Nothing ran on $Address." }
            $run.Session = $opened.Session; $run.Credential = $opened.Credential
            Write-MtrLogoffLog "DIAG start on $Address (days=$([int]$numDays.Value), monitor minutes=$($run.Minutes))" -Tag diag
            $run.Started = Get-Date
            $run.Job = Invoke-Command -Session $run.Session -AsJob -ArgumentList ([System.IO.File]::ReadAllBytes($DiagScript)), ([int]$numDays.Value), $run.Minutes -ScriptBlock {
                param([byte[]]$Script, [int]$Days, [int]$MonitorMinutes)
                $dir = Join-Path $env:TEMP 'mtr_diag_remote'
                if (Test-Path -LiteralPath $dir) { Remove-Item -LiteralPath $dir -Recurse -Force }
                New-Item -ItemType Directory -Path $dir -Force | Out-Null
                $file = Join-Path $dir 'mtr_diag.ps1'
                [System.IO.File]::WriteAllBytes($file, $Script)
                $arguments = @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $file, '-Days', $Days, '-OutDir', (Join-Path $dir 'logs'))
                if ($MonitorMinutes -gt 0) { $arguments += @('-Monitor', '-MonitorMinutes', $MonitorMinutes, '-StopFile', (Join-Path $dir 'stop.flag')) }
                & powershell.exe @arguments 2>&1 | ForEach-Object { "$_" }
                [pscustomobject]@{
                    MtrDiagResult = $true
                    Hostname      = $env:COMPUTERNAME
                    Dir           = $dir
                    ExitCode      = $LASTEXITCODE
                    Zip           = (Get-ChildItem (Join-Path $dir 'logs') -Filter *.zip -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1).FullName
                }
            }
            $btnStop.Enabled = ($run.Minutes -gt 0)
            $dialog.Cursor = [System.Windows.Forms.Cursors]::Default
            $poll.Start()
        }
        catch { & $finish $_.Exception.Message }
    })

    # Stop: the monitor on the MTR ends at its next check when this file exists, then zips as usual.
    $btnStop.Add_Click({
        if (-not $run.Job -or $run.Stopping) { return }
        $run.Stopping = $true
        $btnStop.Enabled = $false
        $lblStatus.Text = 'Stopping the monitor and saving the zip ...'
        $dialog.Refresh()
        try {
            $opt = New-PSSessionOption -OpenTimeout 10000 -OperationTimeout 30000 -ProxyAccessType NoProxyServer
            $auth = @{}; if ($run.Credential) { $auth.Credential = $run.Credential }      # none: the Windows sign-in
            Invoke-Command -ComputerName $Address @auth -Authentication Negotiate -SessionOption $opt -ErrorAction Stop -ScriptBlock {
                New-Item -ItemType File -Path (Join-Path $env:TEMP 'mtr_diag_remote\stop.flag') -Force | Out-Null
            }
            Write-MtrLogoffLog "DIAG stop requested on $Address" -Tag diag
        }
        catch { $run.Stopping = $false; $btnStop.Enabled = $true; $lblStatus.Text = "Could not send the stop: $($_.Exception.Message)" }
    })

    # Closing the window during a run ends the run on the MTR; no zip is brought back.
    $dialog.Add_FormClosing({
        $poll.Stop()
        if ($run.Job) {
            Stop-Job -Job $run.Job -ErrorAction SilentlyContinue; Remove-Job -Job $run.Job -Force -ErrorAction SilentlyContinue
            Write-MtrLogoffLog "DIAG on $Address abandoned: the window was closed" -Tag diag
            & $cleanRemote
        }
        if ($run.Session) { Remove-PSSession $run.Session -ErrorAction SilentlyContinue }
    })

    # Version line under the heading, like the main window; everything below it moves down to make room.
    # Growing the window first lets the parts anchored to the bottom follow by themselves.
    $dialog.MinimumSize = New-Object System.Drawing.Size(0, 0)
    $dialog.ClientSize  = New-Object System.Drawing.Size($dialog.ClientSize.Width, ($dialog.ClientSize.Height + 18))
    $bottom = [System.Windows.Forms.AnchorStyles]::Bottom; $top = [System.Windows.Forms.AnchorStyles]::Top
    foreach ($control in @($dialog.Controls)) {
        if ($control.Top -lt 30 -or -not ($control.Anchor -band $top)) { continue }
        $control.Top += 18
        if ($control.Anchor -band $bottom) { $control.Height -= 18 }
    }
    $dialog.MinimumSize = $dialog.Size
    $versionLine           = New-Object System.Windows.Forms.Label
    $versionLine.Text      = "Version $MtrDiagRemoteModuleVersion"
    $versionLine.ForeColor = [System.Drawing.SystemColors]::GrayText
    $versionLine.Location  = New-Object System.Drawing.Point(16, 31)
    $versionLine.Size      = New-Object System.Drawing.Size(($dialog.ClientSize.Width - 32), 16)
    $versionLine.TextAlign = [System.Drawing.ContentAlignment]::MiddleCenter
    $versionLine.Anchor    = $top -bor [System.Windows.Forms.AnchorStyles]::Left -bor [System.Windows.Forms.AnchorStyles]::Right
    $dialog.Controls.Add($versionLine)
    if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() }
    $poll.Dispose()
    $dialog.Dispose()
}
