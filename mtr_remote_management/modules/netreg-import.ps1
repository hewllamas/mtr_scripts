<#
    netreg-import.ps1
    Author: Matt Llamas

    Reads a network register (.xlsx) and turns it into the site data the remote management
    tool uses. Opened by the main tool's Import Site Data button, which writes to the tool's
    data folder.

    What it understands
      Full template    sheet "Master List": Level, Room Number, Room Name, Item Number, Item Name,
                       Functional name, Network (yes/no), Serial Number, MAC Address, IP Address,
                       Switch Port, Host Name, Username, Password, Notes
      Simple template  sheet "Network": Room Name, Description, Device, Serial Number,
                       MAC Address, IP Address, Host Name, Username, Password, Network Port, Notes
                       Here "Device" is what the item is in the room (VIDEO ENDPOINT 2 (MTR)) and
                       "Description" is the product (QSYS VIDEO ENDPOINT NV21), so Device becomes
                       the device name and Description the model.
      Anything else    the columns can be picked by hand in the window
    The header row is found by what it contains, not by its position.

    What is imported
      - a row needs an IP address; rows without one are left out
      - where the sheet has a yes/no "Network" column, only rows marked yes
      - rows marked DECOM or REMOVED (Network column or Notes) are left out
      - room = "<Room Number> <Room Name>"; device = Description, or "<Item Name> - <Functional name>"
      - a "Location" column is where the device sits inside the room (AV rack, projector left,
        front wall). It is kept as the device's Location; it is not the room.
      - also kept when the sheet has them: Patch Port, VLAN, IPID, a second MAC and IP (LAN B)
      - "New IP" / "New Hostname" win over "Old IP" / "Old Host Name"; the old one is used only
        where the new cell is empty
      - a single "Credentials" column is split into username and password when it can be
      - a Username cell holding two words ("admin qsys") is read as username then password; the
        Password cell, when it has something, still wins as the password
      - an email address in a device's Username cell is a Teams room account, NOT the PC's Windows
        sign-in: it is saved with the Teams room accounts and the device gets no sign-in, so the
        tool falls back to its Admin defaults
      - the same IP address in two different rooms is not a problem (rooms often reuse addresses);
        only a repeat inside one room is listed under "Things to check"
      - a room column is not needed: a sheet for a single room has none, and every row without a
        room goes into the room typed in the window ("Room if none")
      - a "MTR Creds" / "MTR Accounts" sheet, when there is one, is read as Teams room accounts

    What is written (to -OutDir)
      <code>.csv               devices, no sign-ins
      <code>.credentials.csv   device usernames and passwords
      <code>.mtr-accounts.csv  Teams room accounts
    The register itself is only ever read, from a temporary copy.
#>

$NetRegImportModuleVersion = '2026.11.13-017'

Add-Type -AssemblyName System.IO.Compression.FileSystem
Add-Type -AssemblyName System.Xml.Linq

# Each thing the importer wants, and the header texts that mean it, best first.
$NetRegFields = [ordered]@{
    RoomNumber  = @('Room Number', 'Room Number New', 'Room No')
    RoomName    = @('Room Name', 'Room')
    Description = @('Description', 'Item Name', 'Inventory Name', 'Device Description', 'Device')
    Function    = @('Functional name')
    Location    = @('Location')
    Model       = @('Model', 'Device Model number', 'Item Number', 'Part Number', 'Device', 'Type')
    Serial      = @('Serial Number', 'Serial', 'SN')
    MAC         = @('MAC Address', 'MAC Address 1', 'MAC')
    IP          = @('New IP', 'IP Address', 'IP Address 1', 'IP')
    IPOld       = @('Old IP')
    Hostname    = @('New Hostname', 'New Host Name', 'New host', 'Host Name', 'Hostname')
    HostnameOld = @('Old Host Name', 'Old Host Name2', 'Old Hostname', 'Host Name', 'Hostname')
    SwitchPort  = @('Switch Port', 'Network Port')
    PatchPort   = @('Patch Port', 'Field Port Number', 'Field Port')
    Vlan        = @('VLAN', 'Network/VLAN')
    Ipid        = @('IPID', 'IP ID')
    Username    = @('Username', 'User', 'Account Username')
    Password    = @('Password', 'Pass', 'Account Password')
    Credentials = @('Credentials')
    Notes       = @('Notes', 'Comments')
    Networked   = @('Network', 'Networked')
    Firmware    = @('Firmware', 'FW')
    MAC_B       = @('MAC Address 2', 'DANTE MAC')
    IP_B        = @('IP Address 2', 'IP Address LAN B', 'DANTE IP')
}
$NetRegFieldLabels = @{
    RoomNumber = 'Room number'; RoomName = 'Room name'; Description = 'Device description'; Function = 'Functional name'; Location = 'Location in room'
    Model = 'Model'; Serial = 'Serial number'; MAC = 'MAC address'; IP = 'IP address'; Hostname = 'Hostname'
    SwitchPort = 'Switch port'; Username = 'Username'; Password = 'Password'; Notes = 'Notes'
    Networked = 'Networked (yes/no)'; Firmware = 'Firmware'; MAC_B = 'Second port MAC'; IP_B = 'Second port IP'
    IPOld = 'Old IP address'; HostnameOld = 'Old hostname'; PatchPort = 'Patch port'; Vlan = 'VLAN'; Ipid = 'IPID'; Credentials = 'Credentials (combined)'
}

function ConvertTo-NetRegColumnIndex {
    param([string]$Letters)
    $n = 0
    foreach ($ch in $Letters.ToUpper().ToCharArray()) { $n = $n * 26 + ([int]$ch - 64) }
    $n
}

# Opens a temporary copy of the workbook. Returns Zip, Copy (to delete), Sheets (Name, Entry), Strings.
function Open-NetRegWorkbook {
    param([string]$Path)
    $copy = Join-Path (Get-Item -LiteralPath ([System.IO.Path]::GetTempPath())).FullName ("netreg-{0}.xlsx" -f [guid]::NewGuid().ToString('N'))
    Copy-Item -LiteralPath $Path -Destination $copy -ErrorAction Stop
    try {
        try { $zip = [System.IO.Compression.ZipFile]::OpenRead($copy) } catch { throw 'This file is not an Excel workbook (.xlsx). Old .xls files need saving as .xlsx first.' }
        $read = { param($name) $e = $zip.GetEntry($name); if (-not $e) { return $null }; $r = New-Object System.IO.StreamReader($e.Open()); try { $r.ReadToEnd() } finally { $r.Dispose() } }
        [xml]$workbook = & $read 'xl/workbook.xml'
        [xml]$rels     = & $read 'xl/_rels/workbook.xml.rels'
        if (-not $workbook) { throw 'This file is not an Excel workbook.' }
        $sheets = foreach ($s in $workbook.workbook.sheets.sheet) {
            $relId  = $s.GetAttribute('id', 'http://schemas.openxmlformats.org/officeDocument/2006/relationships')
            $target = ($rels.Relationships.Relationship | Where-Object { $_.Id -eq $relId }).Target
            if (-not $target -or $target -notmatch 'worksheets/') { continue }      # chart sheets and the like
            [pscustomobject]@{ Name = $s.name; Entry = $(if ($target.StartsWith('/')) { $target.TrimStart('/') } else { 'xl/' + $target }) }
        }
        # Shared strings, read as a stream so a large workbook does not have to be loaded whole.
        $strings = New-Object System.Collections.Generic.List[string]
        $entry = $zip.GetEntry('xl/sharedStrings.xml')
        if ($entry) {
            $reader = [System.Xml.XmlReader]::Create($entry.Open())
            try {
                [void]$reader.MoveToContent()
                while (-not $reader.EOF) {
                    if ($reader.NodeType -eq 'Element' -and $reader.LocalName -eq 'si') {
                        $si = [System.Xml.Linq.XNode]::ReadFrom($reader)
                        $text = ''
                        foreach ($node in $si.Descendants()) { if ($node.Name.LocalName -eq 't' -and $node.Parent.Name.LocalName -ne 'rPh') { $text += $node.Value } }
                        $strings.Add($text)
                    }
                    else { [void]$reader.Read() }
                }
            } finally { $reader.Dispose() }
        }
        [pscustomobject]@{ Path = $Path; Zip = $zip; Copy = $copy; Sheets = @($sheets); Strings = $strings }
    }
    catch { if ($zip) { $zip.Dispose() }; [System.IO.File]::Delete($copy); throw }
}

function Close-NetRegWorkbook {
    param($Workbook)
    if (-not $Workbook) { return }
    $Workbook.Zip.Dispose()
    [System.IO.File]::Delete($Workbook.Copy)
}

# The non-empty rows of one sheet: Row (its number) and Cells (column letters -> text).
function Read-NetRegSheet {
    param($Workbook, [string]$SheetName, [int]$MaxRows = 20000)
    $sheet = $Workbook.Sheets | Where-Object { $_.Name -eq $SheetName } | Select-Object -First 1
    if (-not $sheet) { throw "The workbook has no sheet named '$SheetName'." }
    $rows = New-Object System.Collections.Generic.List[object]
    $reader = [System.Xml.XmlReader]::Create($Workbook.Zip.GetEntry($sheet.Entry).Open())
    try {
        [void]$reader.MoveToContent()
        while (-not $reader.EOF -and $rows.Count -lt $MaxRows) {
            if ($reader.NodeType -eq 'Element' -and $reader.LocalName -eq 'row') {
                $row = [System.Xml.Linq.XNode]::ReadFrom($reader)
                $cells = @{}
                foreach ($c in $row.Elements()) {
                    $ref = $c.Attribute('r'); if (-not $ref) { continue }
                    $type = $c.Attribute('t')
                    $value = ''
                    foreach ($part in $c.Elements()) {
                        if ($part.Name.LocalName -eq 'v') { $value = $part.Value }
                        elseif ($part.Name.LocalName -eq 'is') { $value = $part.Value }
                    }
                    if ($type -and $type.Value -eq 's' -and $value -match '^\d+$') { $value = $Workbook.Strings[[int]$value] }
                    $value = ("$value" -replace '\s+', ' ').Trim()
                    if ($value) { $cells[($ref.Value -replace '\d', '')] = $value }
                }
                if ($cells.Count) { $rows.Add([pscustomobject]@{ Row = [int]$row.Attribute('r').Value; Cells = $cells }) }
            }
            else { [void]$reader.Read() }
        }
    } finally { $reader.Dispose() }
    , $rows.ToArray()
}

# Index (into $Rows) of the header row: the first row that names an IP address column and at
# least two other things the importer knows. -1 when there is none.
function Find-NetRegHeader {
    param($Rows)
    $known = @{}; $ipNames = @{}
    foreach ($field in $NetRegFields.Keys) { foreach ($alias in $NetRegFields[$field]) { $known[$alias.ToLower()] = $field } }
    foreach ($alias in $NetRegFields['IP']) { $ipNames[$alias.ToLower()] = $true }
    for ($i = 0; $i -lt [math]::Min($Rows.Count, 60); $i++) {
        $texts = @($Rows[$i].Cells.Values | ForEach-Object { $_.ToLower() })
        if (@($texts | Where-Object { $ipNames[$_] }).Count -and @($texts | Where-Object { $known[$_] } | Select-Object -Unique).Count -ge 3) { return $i }
    }
    -1
}

# Field -> column letters, from the header row. A field with no matching header is left out.
function Get-NetRegMapping {
    param($HeaderRow)
    $map = @{}
    $columns = @($HeaderRow.Cells.Keys | Sort-Object { ConvertTo-NetRegColumnIndex $_ })
    foreach ($field in $NetRegFields.Keys) {
        foreach ($alias in $NetRegFields[$field]) {
            $hit = $columns | Where-Object { $HeaderRow.Cells[$_] -eq $alias -and $map.Values -notcontains $_ } | Select-Object -First 1
            if ($hit) { $map[$field] = $hit; break }
        }
    }
    # Simple template: with both a "Description" and a "Device" column and no "Model" column,
    # Device names the item and Description is its model.
    $byHeader = { param([string]$text) $columns | Where-Object { $HeaderRow.Cells[$_] -eq $text } | Select-Object -First 1 }
    $descriptionColumn = & $byHeader 'Description'; $deviceColumn = & $byHeader 'Device'
    if ($descriptionColumn -and $deviceColumn -and -not (& $byHeader 'Model')) { $map['Description'] = $deviceColumn; $map['Model'] = $descriptionColumn }
    $map
}

# Job Name, Location and Opportunity from the block above the header: the value is the cell
# in the column straight after the label.
function Get-NetRegSiteInfo {
    param($Rows, [int]$HeaderIndex)
    $info = @{}
    for ($i = 0; $i -lt $HeaderIndex; $i++) {
        $byIndex = @{}
        foreach ($key in $Rows[$i].Cells.Keys) { $byIndex[(ConvertTo-NetRegColumnIndex $key)] = $Rows[$i].Cells[$key] }
        foreach ($index in @($byIndex.Keys)) {
            $label = $byIndex[$index]
            if ($label -in 'Job Name', 'Location', 'Opportunity' -and -not $info.ContainsKey($label) -and $byIndex.ContainsKey($index + 1)) { $info[$label] = $byIndex[$index + 1] }
        }
    }
    $info
}

# Suggested site code, name, repo and "Room if none".
#
# Name. The file name is split on " - " and the parts that are not a name are taken out
# ("Network Register", "NetReg", the opportunity number, "Level 3", a date, "LIVE SHARED"). When the
# name is written the job-number way - one of its parts is "Network Register" and something is left -
# the first part left is the client and the rest is the project:
#   Network Register - 12345 - Example State School - Sports Hall
#   23456 - Network Register - Example Company Head Office
#   Example Church - 34567 - Network Register
# Otherwise (Network Register_Stadium, ABC Theatre Network Register) the name is left EMPTY for
# the technician to type or pick: NameChoices offers the tidied file name, Job Name and Location.
#
# Repo. The folder under -GitRoot that holds the file's .git (acme\acme-hall), else its first folder.
#
# Code. From the repo folder's own name: its first part when that is short (abc-main-hall -> ABC),
# its initials when it is a word (example-company-head-office -> ECHO). A client folder that
# holds several repos gives each its own site, so the second part is kept (acme\acme-hall -> ACME-HALL,
# acme\acme-gym -> ACME-GYM). With no repo, the initials of the name.
# The repo under $GitRoot whose folder name best matches one of the site names, as a path relative
# to $GitRoot ('example-conference-centre', 'acme\acme-hall'), or '' when none matches or two match equally.
# A match needs two words in common (centre = center), or the folder's first part being the name's
# first word or the end of its initials (bcc-codebase for "Big City Council").
function Find-NetRegRepoByName {
    param([string[]]$Names, [string]$GitRoot = 'C:\GIT')
    $words = { param([string]$text) @($text.ToLower() -replace 'centre', 'center' -split '[^a-z0-9]+' | Where-Object { $_ }) }
    $repos = @()
    foreach ($top in @(Get-ChildItem -LiteralPath $GitRoot -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^[._]' })) {
        if (Test-Path -LiteralPath (Join-Path $top.FullName '.git')) { $repos += $top.Name; continue }
        foreach ($child in @(Get-ChildItem -LiteralPath $top.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^[._]' })) {
            if (Test-Path -LiteralPath (Join-Path $child.FullName '.git')) { $repos += "$($top.Name)\$($child.Name)" }
        }
    }
    $best = ''; $bestScore = 0; $tied = $false
    foreach ($repo in $repos) {
        $repoWords = @(& $words (Split-Path $repo -Leaf))
        if (-not $repoWords.Count) { continue }
        # Words in common with the best-matching name, plus the best match on the folder's first part
        # from any name (the site name may give the words and the client name the initials).
        $shared = 0; $lead = 0
        foreach ($name in @($Names | Where-Object { "$_".Trim() })) {
            $nameWords = @(& $words $name)
            if (-not $nameWords.Count) { continue }
            $s = @($repoWords | Select-Object -Unique | Where-Object { $nameWords -contains $_ }).Count
            if ($s -gt $shared) { $shared = $s }
            $initials = -join ($nameWords | ForEach-Object { $_.Substring(0, 1) })
            $l = 0
            if ($nameWords.Count -gt 1 -and $repoWords[0].Length -ge 2 -and $initials.EndsWith($repoWords[0])) { $l = 2 }
            elseif ($repoWords[0] -eq $nameWords[0]) { $l = 1 }
            if ($l -gt $lead) { $lead = $l }
        }
        $score = $shared + $lead
        if ($score -gt $bestScore) { $best = $repo; $bestScore = $score; $tied = $false }
        elseif ($score -eq $bestScore -and $score -gt 0) { $tied = $true }
    }
    if ($bestScore -ge 2 -and -not $tied) { $best } else { '' }
}

function Get-NetRegSuggestedSite {
    param([string]$Path, $Info, [string]$GitRoot = 'C:\GIT')
    $file = [System.IO.Path]::GetFileNameWithoutExtension($Path)
    $notName = '^(?i)(network register|netreg|net reg|ip register|live shared|\d{4,6}(\s+level\s+\d+)?|\d{1,2}[-.]\d{1,2}[-.]\d{2,4}|template.*)$'
    $allParts = @($file -split '\s+-\s+' | ForEach-Object { $_.Trim(' ', '_') } | Where-Object { $_ })
    $parts = @($allParts | Where-Object { $_ -notmatch $notName } | ForEach-Object { ($_ -replace '^\d{4,6}\s+', '').Trim() } | Where-Object { $_ })
    $gatewayStyle = [bool]@($allParts | Where-Object { $_ -match '^(?i)(network register|netreg|net reg)$' }).Count
    $name = if ($gatewayStyle -and $parts.Count) { $parts[0] } else { '' }
    $tidy = (($file -replace '(?i)copy of', '' -replace '\(\d+\)', '' -replace '(?i)network register|ip register|netreg|net reg|register|network', '' -replace '\b\d{4,6}\b', '' -replace '[_]+', ' ' -replace '\s*-\s*-\s*', ' - ' -replace '\s+', ' ').Trim(' ', '-'))
    $choices = @(@($name, $tidy, $Info['Job Name'], $Info['Location']) | Where-Object { "$_".Trim() } | ForEach-Object { "$_".Trim() } | Select-Object -Unique)

    $repo = ''; $leaf = ''; $siblings = 0; $group = ''
    $full = [System.IO.Path]::GetFullPath($Path)
    $rootPath = [System.IO.Path]::GetFullPath($GitRoot).TrimEnd('\') + '\'
    if ($full.StartsWith($rootPath, [System.StringComparison]::OrdinalIgnoreCase)) {
        $folder = Split-Path $full -Parent
        while ($folder.Length -ge $rootPath.Length -and -not (Test-Path -LiteralPath (Join-Path $folder '.git'))) { $folder = Split-Path $folder -Parent }
        $repo = if ($folder.Length -ge $rootPath.Length) { $folder.Substring($rootPath.Length) } else { ($full.Substring($rootPath.Length) -split '\\')[0] }
    }
    else {
        # A register kept outside the repos (a file share): look for the repo whose folder name matches the site name.
        $repo = Find-NetRegRepoByName -Names $choices -GitRoot $GitRoot
    }
    if ($repo) {
        $leaf = Split-Path $repo -Leaf
        if ($repo -match '\\') { $group = ($repo -split '\\')[0] }
        if ($repo -match '\\') { $siblings = @(Get-ChildItem -LiteralPath (Join-Path $GitRoot (Split-Path $repo -Parent)) -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -notmatch '^[._]' }).Count }
    }
    $initials = { param([string]$from) $w = @($from -split '[^A-Za-z0-9]+' | Where-Object { $_ }); if ($w.Count -gt 1) { (-join ($w | ForEach-Object { $_.Substring(0, 1) })).ToUpper() } else { "$($w[0])".Substring(0, [math]::Min(4, "$($w[0])".Length)).ToUpper() } }
    $tokens = @($leaf -split '[-_ ]+' | Where-Object { $_ })
    $leafIsCode = ($tokens.Count -and $tokens[0].Length -le 5)
    $code = ''
    if ($group) {
        # Inside a client folder (client\..., acme\acme-hall): the client folder's name is the code. When
        # it holds several repos, the next part of this repo's name tells them apart.
        $code = $group
        $rest = @($tokens | Select-Object -Skip $(if ($tokens.Count -and $tokens[0] -eq $group) { 1 } else { 0 }))
        if ($siblings -gt 1 -and $rest.Count) { $code = (@($group, $rest[0]) + $(if ($rest[0].Length -eq 1 -and $rest.Count -gt 1) { $rest[1] })) -join '-' }
        $code = $code.ToUpper()
    }
    elseif ($tokens.Count) {
        $code = $(if ($leafIsCode) { $tokens[0] } else { & $initials $leaf }).ToUpper()
    }
    if (-not $code) { $code = & $initials $(if ($name) { $name } elseif ($choices.Count) { $choices[0] } else { $file }) }

    # The room for rows that have none: the project part of a job-number-style file name, else the
    # rest of a code-style repo folder name (abc-main-hall -> Main Hall), else the site name.
    $room = ''
    if ($gatewayStyle -and $parts.Count -gt 1) { $room = ($parts[1..($parts.Count - 1)] -join ' - ') }
    if (-not $room -and $leafIsCode -and $tokens.Count -gt 1) { $room = (@($tokens[1..($tokens.Count - 1)] | ForEach-Object { if ($_.Length -le 3) { $_.ToUpper() } else { $_.Substring(0, 1).ToUpper() + $_.Substring(1) } }) -join ' ') }
    if (-not $room) { $room = $name }
    [pscustomobject]@{ Name = $name; NameChoices = $choices; Code = $code; Repo = $repo; Room = $room }
}

# The sheet to open first: "Master List", "Network", "NetReg" or "Network register" when it has a
# register header; otherwise the sheet with a recognised header and the most IP addresses under
# it; otherwise the first sheet.
function Get-NetRegDefaultSheet {
    param($Workbook)
    foreach ($wanted in 'Master List', 'Network', 'NetReg', 'Network register') {
        $sheet = $Workbook.Sheets | Where-Object { $_.Name -eq $wanted } | Select-Object -First 1
        if ($sheet -and (Find-NetRegHeader -Rows (Read-NetRegSheet -Workbook $Workbook -SheetName $sheet.Name -MaxRows 80)) -ge 0) { return $sheet.Name }
    }
    $best = ''; $most = -1
    foreach ($sheet in $Workbook.Sheets) {
        try {
            $rows = Read-NetRegSheet -Workbook $Workbook -SheetName $sheet.Name -MaxRows 3000
            $h = Find-NetRegHeader -Rows $rows
            if ($h -lt 0) { continue }
            $ipColumn = (Get-NetRegMapping -HeaderRow $rows[$h])['IP']
            $count = 0
            for ($i = $h + 1; $i -lt $rows.Count; $i++) { if ($rows[$i].Cells[$ipColumn] -match '^\d{1,3}(\.\d{1,3}){3}') { $count++ } }
            if ($count -gt $most) { $most = $count; $best = $sheet.Name }
        } catch { }
    }
    if ($best) { $best } else { $Workbook.Sheets[0].Name }
}
# Turns the rows under the header into devices. Returns:
#   Devices   one per imported row (with Row, the sheet row it came from, and its sign-in)
#   Skipped   reason -> how many rows were left out
#   Problems  things to look at: Row, Device, Field (what a typed value would fill, or ''), Message
# A device's Room is left empty when the sheet gives none; the window fills those in.
function ConvertTo-NetRegSite {
    param($Rows, [int]$HeaderIndex, [hashtable]$Mapping)
    $get = { param($row, [string]$field) if ($Mapping[$field] -and $row.Cells.ContainsKey($Mapping[$field])) { $row.Cells[$Mapping[$field]] } else { '' } }
    $data = @(for ($i = $HeaderIndex + 1; $i -lt $Rows.Count; $i++) { $Rows[$i] })
    # A "Network" column counts as yes/no only when it really holds yes or no somewhere.
    $yesNo = $false
    if ($Mapping['Networked']) { $yesNo = [bool]@($data | Where-Object { (& $get $_ 'Networked') -match '^(yes|no|y|n)$' }).Count }

    $devices = New-Object System.Collections.Generic.List[object]
    $skipped = [ordered]@{}
    $skip = { param([string]$why) if ($skipped.Contains($why)) { $skipped[$why]++ } else { $skipped[$why] = 1 } }
    foreach ($row in $data) {
        $ip          = (& $get $row 'IP')
        if (-not $ip) { $ip = (& $get $row 'IPOld') }                  # not re-addressed yet: the old address still stands
        $description = (& $get $row 'Description')
        $function    = (& $get $row 'Function')
        $notes       = (& $get $row 'Notes')
        $networked   = (& $get $row 'Networked')
        if (-not $ip -and -not $description -and -not $function) { continue }        # a blank template row
        if ($networked -match '^DECOM' -or $notes -match '(?i)\b(DECOM|DECOMMISSIONED|REMOVED)\b') { & $skip 'marked DECOM or REMOVED'; continue }
        if ($yesNo -and $networked -notmatch '^(yes|y)$') { & $skip 'not marked as networked'; continue }
        if ($ip -match '^(\d{1,3}(?:\.\d{1,3}){3})\s+(\S.*)$') { $ip = $Matches[1]; $notes = ("$notes " + $Matches[2]).Trim() }
        if (-not $ip) { & $skip 'no IP address'; continue }
        if ($ip -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { & $skip 'IP column is not an address (DHCP, TBC, ...)'; continue }

        $room = ((& $get $row 'RoomNumber') + ' ' + (& $get $row 'RoomName')).Trim()
        if ($function -and $function -ne $description) { $description = if ($description) { "$description - $function" } else { $function } }
        # A MAC cell may hold one address, two ("aa:.., bb:.." or "LAN A: .. | LAN B: .."), an address
        # with a remark ("aa:.. (Dante)"), or words ("NA", "No POE"). The first address found is the
        # MAC and a second one is LAN B; words are dropped; only something that looks like a mistyped
        # address is listed under "Things to check".
        $mac = (& $get $row 'MAC'); $macB = (& $get $row 'MAC_B')
        $found = @([regex]::Matches($mac, '(?i)(?<![0-9A-F])(?:[0-9A-F]{2}[:\-.]){5}[0-9A-F]{2}(?![0-9A-F])|(?<![0-9A-F])[0-9A-F]{12}(?![0-9A-F])|(?<![0-9A-F])(?:[0-9A-F]{4}\.){2}[0-9A-F]{4}(?![0-9A-F])') | ForEach-Object { (($_.Value -replace '[^0-9A-Fa-f]', '').ToUpper() -replace '(..)(?!$)', '$1:') })
        $macOk = $true
        if ($found.Count) { $mac = $found[0]; if ($found.Count -gt 1 -and -not $macB) { $macB = $found[1] } }
        else {
            $hexDigits = ($mac -replace '[^0-9A-Fa-f]', '').Length
            $looksLikeMac = ($mac -match '^[0-9A-Fa-f:\-. ]+$' -and $hexDigits -ge 8)
            if ($looksLikeMac) { $macOk = $false } else { $mac = '' }
        }
        $macBFound = [regex]::Match($macB, '(?i)(?:[0-9A-F]{2}[:\-.]){5}[0-9A-F]{2}|[0-9A-F]{12}')
        if ($macBFound.Success) { $macB = (($macBFound.Value -replace '[^0-9A-Fa-f]', '').ToUpper() -replace '(..)(?!$)', '$1:') } elseif ($macB -notmatch '\d') { $macB = '' }
        if (-not $macB -and $notes -match '(?i)LAN\s*B\)?\s*:?\s*((?:[0-9A-F]{2}[:-]){5}[0-9A-F]{2})') { $macB = $Matches[1].ToUpper() -replace '-', ':' }
        $vnc = if ($notes -match '(?i)VNC\s*(?:PW|password)\s*[:=]\s*(\S+)') { $Matches[1] } else { '' }
        if ($notes -match '(?i)\b(pw|password|pass)\b') { $notes = '' }      # a note that carries a password stays in the register
        $hostname = (& $get $row 'Hostname'); if (-not $hostname) { $hostname = (& $get $row 'HostnameOld') }
        # A "Network" column that is not yes/no usually names the VLAN or network (AV, Dante, Client).
        $vlan = (& $get $row 'Vlan'); if (-not $vlan -and -not $yesNo) { $vlan = $networked }
        # Sign-in: Username and Password columns, or one "Credentials" cell written "user / password",
        # "user:password" or "user password".
        $user = ((& $get $row 'Username') -replace '^-$', ''); $pass = ((& $get $row 'Password') -replace '^-$', '')
        $combined = ((& $get $row 'Credentials') -replace '^-$', ''); $unsplit = $false
        if ($combined -and -not $user -and -not $pass) {
            if ($combined -match '^\s*(\S+?)\s*(?:/|\||:|,|\s)\s*(\S+)\s*$') { $user = $Matches[1]; $pass = $Matches[2] } else { $unsplit = $true }
        }
        # An email address here is the room's Teams account, not a sign-in for the PC.
        $teamsUser = ''; $teamsPass = ''
        if ($user -match '^\S+@\S+\.\S+$') { $teamsUser = $user; $teamsPass = $pass; $user = ''; $pass = '' }
        # "admin qsys": username, then password.
        $twoWords = ''
        if ($user -match '^(\S+)\s*[ /]\s*(\S+)$') {
            $user = $Matches[1]
            if ($pass) { $twoWords = 'the first is used as the username; the password comes from the Password column' }
            else { $pass = $Matches[2]; $twoWords = 'the first is used as the username and the second as the password' }
        }
        $devices.Add([pscustomobject]@{
            Row = $row.Row; Room = $room; Description = $description; Location = (& $get $row 'Location'); Model = (& $get $row 'Model'); IP = $ip
            Hostname = $hostname; MAC = $mac; MacOk = $macOk; Notes = $notes
            Firmware = (& $get $row 'Firmware'); Serial = ((& $get $row 'Serial') -replace '^-$', ''); SwitchPort = ((& $get $row 'SwitchPort') -replace '^-$', ''); MAC_B = $macB
            PatchPort = ((& $get $row 'PatchPort') -replace '^-$', ''); VLAN = ($vlan -replace '^-$', ''); IPID = ((& $get $row 'Ipid') -replace '^-$', ''); IP_B = ((& $get $row 'IP_B') -replace '^-$', '')
            Username = $user; Password = $pass; VncPassword = $vnc; CredentialsUnsplit = $unsplit; TeamsUsername = $teamsUser; TeamsPassword = $teamsPass; UsernameNote = $twoWords
        })
    }

    $problems = New-Object System.Collections.Generic.List[object]
    $add = { param($device, [string]$field, [string]$message) $problems.Add([pscustomobject]@{ Row = $device.Row; Device = $device; Field = $field; Message = $message }) }
    # The same address in two rooms is normal (rooms reuse addresses); a repeat inside one room is not.
    $byRoomAndAddress = @{}
    foreach ($d in $devices) { $key = "$($d.Room)|$($d.IP)"; if (-not $byRoomAndAddress.ContainsKey($key)) { $byRoomAndAddress[$key] = New-Object System.Collections.Generic.List[object] }; $byRoomAndAddress[$key].Add($d) }
    foreach ($d in $devices) {
        if (-not $d.Description) { & $add $d 'Description' 'No device description. Type one, or skip the row.' }
        if ($d.Username -and -not $d.Password) { & $add $d 'Password' "Username '$($d.Username)' has no password. Type it, or leave it for the tool to ask." }
        if ($d.CredentialsUnsplit) { & $add $d 'Password' 'The Credentials cell could not be split into a username and password. Type the password, or leave it for the tool to ask.' }
        if ($d.UsernameNote) { & $add $d '' "The Username cell held two words: $($d.UsernameNote)." }
        if (-not $d.MacOk) { & $add $d '' "MAC address '$($d.MAC)' is not 12 hex digits." }
        $same = $byRoomAndAddress["$($d.Room)|$($d.IP)"]
        if ($same.Count -gt 1) { & $add $d '' "IP address $($d.IP) is also on row $(@($same | Where-Object { $_ -ne $d } | ForEach-Object { $_.Row }) -join ', ') in the same room." }
    }
    [pscustomobject]@{ Devices = $devices.ToArray(); Skipped = $skipped; Problems = $problems.ToArray() }
}

# Teams room accounts from a sheet named like "MTR Creds" or "MTR Accounts": Room, Username, Password.
function Read-NetRegMtrAccounts {
    param($Workbook)
    $sheet = $Workbook.Sheets | Where-Object { $_.Name -match '(?i)MTR.*(cred|account)' } | Select-Object -First 1
    if (-not $sheet) { return @() }
    $rows = Read-NetRegSheet -Workbook $Workbook -SheetName $sheet.Name -MaxRows 2000
    $headerIndex = -1
    for ($i = 0; $i -lt [math]::Min($rows.Count, 20); $i++) { if (@($rows[$i].Cells.Values | Where-Object { $_ -match '^(?i)password$' }).Count) { $headerIndex = $i; break } }
    if ($headerIndex -lt 0) {
        # No header: each row is an account's email address followed by its password.
        return @(foreach ($r in $rows) {
            $columns = @($r.Cells.Keys | Sort-Object { ConvertTo-NetRegColumnIndex $_ })
            for ($i = 0; $i -lt $columns.Count; $i++) {
                if ($r.Cells[$columns[$i]] -match '^\S+@\S+\.\S+$') {
                    $next = if ($i + 1 -lt $columns.Count) { $r.Cells[$columns[$i + 1]] } else { '' }
                    [pscustomobject]@{ Room = ''; Username = $r.Cells[$columns[$i]]; Password = $(if ($next -notmatch '^\S+@\S+\.\S+$') { $next } else { '' }) }
                    break
                }
            }
        })
    }
    $header = $rows[$headerIndex].Cells
    $find = { param([string[]]$names) foreach ($n in $names) { $hit = $header.Keys | Where-Object { $header[$_] -eq $n } | Select-Object -First 1; if ($hit) { return $hit } } }
    $roomCol = & $find @('Room', 'Account', 'Name'); $userCol = & $find @('Email', 'Username', 'User'); $passCol = & $find @('Password')
    @(for ($i = $headerIndex + 1; $i -lt $rows.Count; $i++) {
        $c = $rows[$i].Cells
        $user = if ($userCol) { $c[$userCol] }; $pass = if ($passCol) { $c[$passCol] }
        if (-not $user -and -not $pass) { continue }
        [pscustomobject]@{ Room = $(if ($roomCol) { $c[$roomCol] }); Username = $user; Password = $pass }
    })
}

# Writes the site's files. Returns the paths written.
function Save-NetRegSite {
    param($Devices, $MtrAccounts, [string]$Code, [string]$Name, [string]$Repo, [string]$OutDir)
    if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
    $written = @()
    $file = Join-Path $OutDir "$Code.csv"
    $Devices | ForEach-Object {
        [pscustomobject]@{ Client = $Code; SiteName = $Name; Room = $_.Room; Description = $_.Description; Location = $_.Location; Model = $_.Model; IP = $_.IP; Hostname = $_.Hostname; MAC = $_.MAC
            Notes = $_.Notes; Firmware = $_.Firmware; Repo = $Repo; Serial = $_.Serial; SwitchPort = $_.SwitchPort; MAC_B = $_.MAC_B
            IP_B = $_.IP_B; PatchPort = $_.PatchPort; VLAN = $_.VLAN; IPID = $_.IPID }
    } | Export-Csv -LiteralPath $file -NoTypeInformation -Encoding UTF8
    $written += $file
    $signIns = @($Devices | Where-Object { $_.Username -or $_.Password -or $_.VncPassword } | ForEach-Object {
        [pscustomobject]@{ Client = $Code; Room = $_.Room; Description = $_.Description; IP = $_.IP; Username = $_.Username; Password = $_.Password; VncPassword = $_.VncPassword } })
    $credFile = Join-Path $OutDir "$Code.credentials.csv"
    if ($signIns.Count) { $signIns | Export-Csv -LiteralPath $credFile -NoTypeInformation -Encoding UTF8; $written += $credFile }
    elseif (Test-Path -LiteralPath $credFile) { [System.IO.File]::Delete($credFile) }
    $mtrFile = Join-Path $OutDir "$Code.mtr-accounts.csv"
    $MtrAccounts = @($MtrAccounts) + @($Devices | Where-Object { $_.TeamsUsername } | ForEach-Object { [pscustomobject]@{ Room = $_.Room; Username = $_.TeamsUsername; Password = $_.TeamsPassword } })
    if (@($MtrAccounts).Count) { @($MtrAccounts) | ForEach-Object { [pscustomobject]@{ Client = $Code; Room = $_.Room; Username = $_.Username; Password = $_.Password } } | Export-Csv -LiteralPath $mtrFile -NoTypeInformation -Encoding UTF8; $written += $mtrFile }
    elseif (Test-Path -LiteralPath $mtrFile) { [System.IO.File]::Delete($mtrFile) }
    $written
}

# The pop-up after an import: what was imported, then "Import Another File" or "Close".
# Returns $true for another file.
function Show-NetRegImportDone {
    param([string]$Message, $Owner)
    $done = New-Object System.Windows.Forms.Form
    $done.Text = 'Import complete'
    $done.StartPosition = 'CenterParent'; $done.FormBorderStyle = 'FixedDialog'; $done.MaximizeBox = $false; $done.MinimizeBox = $false
    $done.ClientSize = New-Object System.Drawing.Size(420, 150)
    $text = New-Object System.Windows.Forms.Label
    $text.Text = $Message
    $text.Location = New-Object System.Drawing.Point(16, 14); $text.Size = New-Object System.Drawing.Size(388, 84)
    $again = New-Object System.Windows.Forms.Button
    $again.Text = 'Import Another File'; $again.DialogResult = 'Retry'
    $again.Location = New-Object System.Drawing.Point(152, 108); $again.Size = New-Object System.Drawing.Size(150, 28)
    $close = New-Object System.Windows.Forms.Button
    $close.Text = 'Close'; $close.DialogResult = 'Cancel'
    $close.Location = New-Object System.Drawing.Point(310, 108); $close.Size = New-Object System.Drawing.Size(94, 28)
    $done.Controls.AddRange(@($text, $again, $close))
    $done.AcceptButton = $again; $done.CancelButton = $close
    $result = if ($Owner) { $done.ShowDialog($Owner) } else { $done.ShowDialog() }
    $done.Dispose()
    $result -eq 'Retry'
}

# The import window. -Path skips the file picker. After an import a pop-up offers another file
# (the picker opens again) or Close. Returns the paths written, or nothing if closed without importing.
function Show-NetRegImport {
    param([string]$Path, [string]$OutDir, [string]$GitRoot = 'C:\GIT', $Owner)

    if (-not $Path) {
        $picker = New-Object System.Windows.Forms.OpenFileDialog
        $picker.Title  = 'Select a network register'
        $picker.Filter = 'Excel workbooks (*.xlsx;*.xltx;*.xlsm)|*.xlsx;*.xltx;*.xlsm'
        if ($picker.ShowDialog() -ne 'OK') { return }
        $Path = $picker.FileName
    }
    try { $workbook = Open-NetRegWorkbook -Path $Path }
    catch { [void][System.Windows.Forms.MessageBox]::Show("Could not open the register:`n$($_.Exception.Message)", 'Import Site Data', 'OK', 'Warning'); return }

    $state = @{ Rows = @(); HeaderIndex = -1; Site = $null; Busy = $false; Written = @(); MtrAccounts = @(); Again = $false; RoomFollowsName = $true }
    try { $state.MtrAccounts = @(Read-NetRegMtrAccounts -Workbook $workbook) } catch { }

    $dialog = New-Object System.Windows.Forms.Form
    $dialog.Text          = 'Import Site Data'
    $dialog.StartPosition = if ($Owner) { 'CenterParent' } else { 'CenterScreen' }
    $dialog.ClientSize    = New-Object System.Drawing.Size(1080, 720)
    $dialog.MinimumSize   = New-Object System.Drawing.Size(900, 600)
    $anchor = [System.Windows.Forms.AnchorStyles]

    $label = {
        param([string]$text, [int]$x, [int]$y, [int]$w = 0)
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $text; $l.Location = New-Object System.Drawing.Point($x, $y)
        if ($w) { $l.Size = New-Object System.Drawing.Size($w, 18); $l.AutoEllipsis = $true } else { $l.AutoSize = $true }
        $dialog.Controls.Add($l); $l
    }
    $fileLabel = & $label "Register:  $Path" 16 12 1048
    $fileLabel.Anchor = $anchor::Top -bor $anchor::Left -bor $anchor::Right

    [void](& $label 'Sheet:' 16 42)
    $cboSheet = New-Object System.Windows.Forms.ComboBox
    $cboSheet.DropDownStyle = 'DropDownList'; $cboSheet.Location = New-Object System.Drawing.Point(110, 38); $cboSheet.Size = New-Object System.Drawing.Size(240, 24)
    foreach ($s in $workbook.Sheets) { [void]$cboSheet.Items.Add($s.Name) }
    $layoutLabel = & $label '' 362 42 300
    $layoutLabel.ForeColor = [System.Drawing.SystemColors]::GrayText
    # The room used for every row that has none: a sheet for one room, or a blank room cell.
    [void](& $label 'Room if none:' 680 42)
    $txtRoom = New-Object System.Windows.Forms.TextBox
    $txtRoom.Location = New-Object System.Drawing.Point(760, 38); $txtRoom.Size = New-Object System.Drawing.Size(200, 22)

    [void](& $label 'Site code:' 16 72)
    $txtCode = New-Object System.Windows.Forms.TextBox
    $txtCode.Location = New-Object System.Drawing.Point(110, 69); $txtCode.Size = New-Object System.Drawing.Size(90, 22)
    [void](& $label 'Site name:' 216 72)
    $txtName = New-Object System.Windows.Forms.ComboBox      # type a name, or pick one of the suggestions
    $txtName.DropDownStyle = 'DropDown'
    $txtName.Location = New-Object System.Drawing.Point(284, 68); $txtName.Size = New-Object System.Drawing.Size(330, 24)
    [void](& $label 'Code repo:' 630 72)
    $cboRepo = New-Object System.Windows.Forms.ComboBox
    $cboRepo.DropDownStyle = 'DropDownList'; $cboRepo.Location = New-Object System.Drawing.Point(700, 68); $cboRepo.Size = New-Object System.Drawing.Size(260, 24)
    [void]$cboRepo.Items.Add('(none)')
    # Repos under the Git folder: a folder that holds .git, or the repos inside a client folder (acme\acme-hall).
    if (Test-Path -LiteralPath $GitRoot) {
        foreach ($folder in Get-ChildItem -LiteralPath $GitRoot -Directory | Where-Object { $_.Name -notmatch '^[_.]' } | Sort-Object Name) {
            if (Test-Path -LiteralPath (Join-Path $folder.FullName '.git')) { [void]$cboRepo.Items.Add($folder.Name); continue }
            $inner = @(Get-ChildItem -LiteralPath $folder.FullName -Directory -ErrorAction SilentlyContinue | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName '.git') } | Sort-Object Name)
            if ($inner.Count) { foreach ($i in $inner) { [void]$cboRepo.Items.Add("$($folder.Name)\$($i.Name)") } } else { [void]$cboRepo.Items.Add($folder.Name) }
        }
    }
    $cboRepo.SelectedIndex = 0

    # Columns: one dropdown per thing the importer wants, listing this sheet's headers.
    $mapBox = New-Object System.Windows.Forms.GroupBox
    $mapBox.Text = 'Columns in this sheet'; $mapBox.Location = New-Object System.Drawing.Point(16, 102); $mapBox.Size = New-Object System.Drawing.Size(334, 470)
    $mapBox.Anchor = $anchor::Top -bor $anchor::Bottom -bor $anchor::Left
    $mapPanel = New-Object System.Windows.Forms.Panel
    $mapPanel.Dock = 'Fill'; $mapPanel.AutoScroll = $true
    $mapBox.Controls.Add($mapPanel)
    $mapCombos = @{}
    $y = 4
    foreach ($field in $NetRegFields.Keys) {
        $l = New-Object System.Windows.Forms.Label
        $l.Text = $NetRegFieldLabels[$field] + $(if ($field -in 'IP', 'Description') { ' *' } else { '' }); $l.Location = New-Object System.Drawing.Point(6, ($y + 4)); $l.Size = New-Object System.Drawing.Size(118, 18)
        $combo = New-Object System.Windows.Forms.ComboBox
        $combo.DropDownStyle = 'DropDownList'; $combo.Location = New-Object System.Drawing.Point(126, $y); $combo.Size = New-Object System.Drawing.Size(178, 24); $combo.Tag = $field
        $mapPanel.Controls.AddRange(@($l, $combo)); $mapCombos[$field] = $combo
        $y += 25
    }

    $summary = New-Object System.Windows.Forms.Label
    $summary.Location = New-Object System.Drawing.Point(362, 102); $summary.Size = New-Object System.Drawing.Size(702, 50)
    $summary.Anchor = $anchor::Top -bor $anchor::Left -bor $anchor::Right

    $grid = {
        param([string[]]$columns)
        $g = New-Object System.Windows.Forms.DataGridView
        $g.AllowUserToAddRows = $false; $g.AllowUserToDeleteRows = $false; $g.RowHeadersVisible = $false
        $g.AutoSizeColumnsMode = 'Fill'; $g.SelectionMode = 'FullRowSelect'; $g.BackgroundColor = [System.Drawing.SystemColors]::Window
        foreach ($c in $columns) { [void]$g.Columns.Add($c, $c) }
        $g
    }
    $devicesLabel = & $label 'Devices that will be imported' 362 156
    $gridDevices = & $grid @('Row', 'Room', 'Device', 'Location', 'Model', 'IP address', 'Hostname', 'MAC', 'Serial', 'Switch port', 'Patch port', 'VLAN', 'IPID', 'Sign-in')
    $gridDevices.ReadOnly = $true
    $gridDevices.Location = New-Object System.Drawing.Point(362, 176); $gridDevices.Size = New-Object System.Drawing.Size(702, 250)
    $gridDevices.Anchor = $anchor::Top -bor $anchor::Bottom -bor $anchor::Left -bor $anchor::Right
    $gridDevices.Columns['Row'].FillWeight = 35; $gridDevices.Columns['Device'].FillWeight = 190; $gridDevices.Columns['Sign-in'].FillWeight = 60

    $problemsLabel = & $label 'Things to check (type a value, or tick Skip to leave the row out)' 362 434
    $problemsLabel.Anchor = $anchor::Bottom -bor $anchor::Left
    $gridProblems = & $grid @('Row', 'Room', 'Device', 'Problem')
    $valueColumn = New-Object System.Windows.Forms.DataGridViewTextBoxColumn; $valueColumn.Name = 'Value'; $valueColumn.HeaderText = 'Type a value'
    $skipColumn  = New-Object System.Windows.Forms.DataGridViewCheckBoxColumn; $skipColumn.Name = 'Skip'; $skipColumn.HeaderText = 'Skip'
    [void]$gridProblems.Columns.Add($valueColumn); [void]$gridProblems.Columns.Add($skipColumn)
    foreach ($c in 'Row', 'Room', 'Device', 'Problem') { $gridProblems.Columns[$c].ReadOnly = $true }
    $gridProblems.Columns['Row'].FillWeight = 35; $gridProblems.Columns['Problem'].FillWeight = 260; $gridProblems.Columns['Skip'].FillWeight = 35
    $gridProblems.Location = New-Object System.Drawing.Point(362, 454); $gridProblems.Size = New-Object System.Drawing.Size(702, 118)
    $gridProblems.Anchor = $anchor::Bottom -bor $anchor::Left -bor $anchor::Right

    $btnImport = New-Object System.Windows.Forms.Button
    $btnImport.Text = 'Import'; $btnImport.Location = New-Object System.Drawing.Point(16, 584); $btnImport.Size = New-Object System.Drawing.Size(110, 28)
    $btnFolder = New-Object System.Windows.Forms.Button
    $btnFolder.Text = 'Open Output Folder'; $btnFolder.Location = New-Object System.Drawing.Point(134, 584); $btnFolder.Size = New-Object System.Drawing.Size(130, 28)
    $status = New-Object System.Windows.Forms.Label
    $status.Location = New-Object System.Drawing.Point(16, 622); $status.Size = New-Object System.Drawing.Size(1048, 86)
    foreach ($c in $btnImport, $btnFolder) { $c.Anchor = $anchor::Bottom -bor $anchor::Left }
    $status.Anchor = $anchor::Bottom -bor $anchor::Left -bor $anchor::Right
    $status.Text = "Output folder: $OutDir"
    $dialog.Controls.AddRange(@($cboSheet, $txtRoom, $txtCode, $txtName, $cboRepo, $mapBox, $summary, $gridDevices, $gridProblems, $btnImport, $btnFolder, $status))

    # Rebuilds the preview from the current sheet and column choices.
    $rebuild = {
        $gridDevices.Rows.Clear(); $gridProblems.Rows.Clear(); $state.Site = $null
        $mapping = @{}
        foreach ($field in $mapCombos.Keys) { $sel = $mapCombos[$field].SelectedItem; if ($sel -and $sel -ne '(none)') { $mapping[$field] = ($sel -split ':')[0] } }
        # A preview column is shown only when a sheet column is chosen for it. Room stays, because
        # rows with no room still show the "Room if none" name.
        $shownBy = @{ 'Location' = @('Location'); 'Model' = @('Model'); 'Hostname' = @('Hostname'); 'MAC' = @('MAC'); 'Serial' = @('Serial'); 'Switch port' = @('SwitchPort'); 'Patch port' = @('PatchPort'); 'VLAN' = @('Vlan'); 'IPID' = @('Ipid'); 'Sign-in' = @('Username', 'Password', 'Credentials') }
        foreach ($column in $shownBy.Keys) { $gridDevices.Columns[$column].Visible = [bool]@($shownBy[$column] | Where-Object { $mapping[$_] }).Count }
        $missing = @()
        if (-not $mapping['IP']) { $missing += 'IP address' }
        if (-not $mapping['Description'] -and -not $mapping['Function']) { $missing += 'Device description' }

        if ($state.HeaderIndex -lt 0 -or $missing.Count) {
            $summary.Text = if ($state.HeaderIndex -lt 0) { 'No header row was recognised on this sheet. Choose another sheet.' } else { 'Choose a column for: ' + ($missing -join ', ') + '.' }
            $btnImport.Enabled = $false
            return
        }
        $site = ConvertTo-NetRegSite -Rows $state.Rows -HeaderIndex $state.HeaderIndex -Mapping $mapping
        $state.Site = $site
        foreach ($d in $site.Devices) {
            $signIn = if ($d.Username -and $d.Password) { 'user + password' } elseif ($d.Password) { 'password' } elseif ($d.Username) { 'user only' } else { '' }
            $i = $gridDevices.Rows.Add($d.Row, $(if ($d.Room) { $d.Room } else { $txtRoom.Text.Trim() }), $d.Description, $d.Location, $d.Model, $d.IP, $d.Hostname, $d.MAC, $d.Serial, $d.SwitchPort, $d.PatchPort, $d.VLAN, $d.IPID, $signIn)
            $gridDevices.Rows[$i].Tag = $d
        }
        foreach ($p in $site.Problems) {
            $i = $gridProblems.Rows.Add($p.Row, $(if ($p.Device.Room) { $p.Device.Room } else { $txtRoom.Text.Trim() }), $p.Device.Description, $p.Message, '', $false)
            $gridProblems.Rows[$i].Tag = $p
            if (-not $p.Field) { $gridProblems.Rows[$i].Cells['Value'].ReadOnly = $true; $gridProblems.Rows[$i].Cells['Value'].Style.BackColor = [System.Drawing.SystemColors]::Control }
        }
        $noRoom = @($site.Devices | Where-Object { -not $_.Room }).Count
        $rooms = @($site.Devices | ForEach-Object { $_.Room } | Where-Object { $_ } | Select-Object -Unique).Count + $(if ($noRoom) { 1 } else { 0 })
        $signIns = @($site.Devices | Where-Object { $_.Username -or $_.Password -or $_.VncPassword }).Count
        $left = if ($site.Skipped.Count) { 'Left out: ' + (($site.Skipped.Keys | ForEach-Object { "$($site.Skipped[$_]) $_" }) -join '; ') + '.' } else { 'No rows left out.' }
        $noRoomText = if ($noRoom) { "  $noRoom with no room go into 'Room if none'." } else { '' }
        $summary.Text = "$($site.Devices.Count) devices in $rooms room$(if ($rooms -ne 1) { 's' }), $signIns with a sign-in, $(@($state.MtrAccounts).Count + @($site.Devices | Where-Object { $_.TeamsUsername }).Count) Teams room accounts.$noRoomText`r`n$left`r`n$($site.Problems.Count) things to check."
        $devicesLabel.Text = "Devices that will be imported ($($site.Devices.Count))"
        $btnImport.Enabled = [bool]$site.Devices.Count
    }

    # Loads a sheet: finds its header, fills the column dropdowns with the template's choices.
    $loadSheet = {
        $dialog.Cursor = [System.Windows.Forms.Cursors]::WaitCursor
        $state.Busy = $true
        try {
            $state.Rows = Read-NetRegSheet -Workbook $workbook -SheetName $cboSheet.SelectedItem
            $state.HeaderIndex = Find-NetRegHeader -Rows $state.Rows
            $mapping = @{}; $choices = @('(none)')
            if ($state.HeaderIndex -ge 0) {
                $header = $state.Rows[$state.HeaderIndex]
                $mapping = Get-NetRegMapping -HeaderRow $header
                $choices += @($header.Cells.Keys | Sort-Object { ConvertTo-NetRegColumnIndex $_ } | ForEach-Object { "${_}: $($header.Cells[$_])" })
                $kind = if ($mapping['Function'] -or $cboSheet.SelectedItem -eq 'Master List') { 'full template' } elseif ($mapping['RoomName'] -and $mapping['Description']) { 'simple template' } else { 'not a known template: check the columns' }
                $layoutLabel.Text = "Header on row $($header.Row), $kind."
            }
            else { $layoutLabel.Text = 'No header row recognised.' }
            foreach ($field in $mapCombos.Keys) {
                $combo = $mapCombos[$field]
                $combo.Items.Clear(); $combo.Items.AddRange([object[]]$choices)
                $want = if ($mapping[$field]) { $choices | Where-Object { $_ -like "$($mapping[$field]):*" } | Select-Object -First 1 } else { '(none)' }
                $combo.SelectedItem = $want
            }
        }
        catch { $layoutLabel.Text = "Could not read this sheet: $($_.Exception.Message)"; $state.HeaderIndex = -1 }
        finally { $state.Busy = $false; $dialog.Cursor = [System.Windows.Forms.Cursors]::Default }
        & $rebuild
    }

    $cboSheet.Add_SelectedIndexChanged({ & $loadSheet })
    # Typing the room shows it straight away on the rows that have none.
    # "Room if none" follows the site name until something else is typed into it.
    $txtName.Add_TextChanged({ if ($state.RoomFollowsName) { $txtRoom.Text = $txtName.Text } })
    $txtRoom.Add_TextChanged({
        $state.RoomFollowsName = ($txtRoom.Text -eq $txtName.Text)
        foreach ($r in $gridDevices.Rows) { if ($r.Tag -and -not $r.Tag.Room) { $r.Cells['Room'].Value = $txtRoom.Text.Trim() } }
        foreach ($r in $gridProblems.Rows) { if ($r.Tag -and -not $r.Tag.Device.Room) { $r.Cells['Room'].Value = $txtRoom.Text.Trim() } }
    })
    foreach ($combo in $mapCombos.Values) { $combo.Add_SelectedIndexChanged({ if (-not $state.Busy) { & $rebuild } }) }
    $btnFolder.Add_Click({
        if (-not (Test-Path -LiteralPath $OutDir)) { New-Item -ItemType Directory -Path $OutDir -Force | Out-Null }
        Start-Process -FilePath explorer.exe -ArgumentList ('"{0}"' -f $OutDir)
    })

    $btnImport.Add_Click({
        if (-not $state.Site) { return }
        $gridProblems.EndEdit()
        $code = $txtCode.Text.Trim(); $name = $txtName.Text.Trim()
        if ($code -notmatch '^[A-Za-z0-9][A-Za-z0-9 _\-]*$') { $status.Text = 'Enter a site code (letters, digits, spaces, - or _).'; return }
        if (-not $name) { $status.Text = 'Enter a site name.'; return }
        # Apply what was typed or ticked in "Things to check". Typed values go onto copies, so the
        # preview is unchanged if the import is cancelled.
        $skipRows = @{}; $typed = @{}
        foreach ($r in $gridProblems.Rows) {
            $p = $r.Tag
            if ($r.Cells['Skip'].Value) { $skipRows[$p.Row] = $true }
            elseif ($p.Field -and "$($r.Cells['Value'].Value)".Trim()) { $typed["$($p.Row)|$($p.Field)"] = "$($r.Cells['Value'].Value)".Trim() }
        }
        $devices = @($state.Site.Devices | Where-Object { -not $skipRows[$_.Row] } | ForEach-Object {
            $copy = $_.PSObject.Copy()
            foreach ($field in 'Description', 'Password') { if ($typed.ContainsKey("$($_.Row)|$field")) { $copy.$field = $typed["$($_.Row)|$field"] } }
            if (-not $copy.Room) { $copy.Room = $txtRoom.Text.Trim() }
            $copy })
        if (@($devices | Where-Object { -not $_.Room }).Count) { $status.Text = "$(@($devices | Where-Object { -not $_.Room }).Count) row(s) have no room. Type a room name in ""Room if none""."; return }
        $unresolved = @($devices | Where-Object { -not $_.Description })
        if ($unresolved.Count) { $status.Text = "$($unresolved.Count) row(s) still have no description (rows $(@($unresolved | ForEach-Object { $_.Row }) -join ', ')). Type a value or tick Skip for each."; return }
        if (-not $devices.Count) { $status.Text = 'Nothing left to import.'; return }
        if (Test-Path -LiteralPath (Join-Path $OutDir "$code.csv")) {
            $answer = [System.Windows.Forms.MessageBox]::Show($dialog, "Site '$code' has already been imported here.`n`nReplace it with this register?", 'Import Site Data', 'YesNo', 'Question')
            if ($answer -ne 'Yes') { $status.Text = 'Import cancelled; the existing site was left as it was.'; return }
        }
        try {
            $repo = if ($cboRepo.SelectedIndex -gt 0) { [string]$cboRepo.SelectedItem } else { '' }
            $state.Written = @(Save-NetRegSite -Devices $devices -MtrAccounts $state.MtrAccounts -Code $code -Name $name -Repo $repo -OutDir $OutDir)
            $status.Text = "Imported $($devices.Count) devices as '$code' ($name) at $((Get-Date).ToString('HH:mm:ss')).`r`n" + (($state.Written | ForEach-Object { "  $_" }) -join "`r`n")
        }
        catch { $status.Text = "Import failed: $($_.Exception.Message)"; return }
        $rooms = @($devices | ForEach-Object { $_.Room } | Select-Object -Unique).Count
        $signIns = @($devices | Where-Object { $_.Username -or $_.Password -or $_.VncPassword }).Count
        $message = "Imported site '$code' - $name.`r`n`r`n$($devices.Count) devices in $rooms room$(if ($rooms -ne 1) { 's' }), $signIns with a sign-in" + $(if (@($state.MtrAccounts).Count + @($devices | Where-Object { $_.TeamsUsername }).Count) { ", $(@($state.MtrAccounts).Count + @($devices | Where-Object { $_.TeamsUsername }).Count) Teams room accounts" } else { '' }) + ".`r`n`r`nImport another register, or close?"
        $state.Again = Show-NetRegImportDone -Message $message -Owner $dialog
        $dialog.Close()
    })

    # First look: the register's sheet, then the suggested code, name, repo and room.
    $dialog.Add_Shown({
        $cboSheet.SelectedItem = Get-NetRegDefaultSheet -Workbook $workbook
        $info = if ($state.HeaderIndex -ge 0) { Get-NetRegSiteInfo -Rows $state.Rows -HeaderIndex $state.HeaderIndex } else { @{} }
        $suggest = Get-NetRegSuggestedSite -Path $Path -Info $info -GitRoot $GitRoot
        $txtName.Items.AddRange([object[]]@($suggest.NameChoices))
        $txtCode.Text = $suggest.Code; $txtName.Text = $suggest.Name; $txtRoom.Text = $suggest.Room
        $state.RoomFollowsName = ($suggest.Room -eq $suggest.Name)
        if ($suggest.Repo) { if ($cboRepo.Items -notcontains $suggest.Repo) { [void]$cboRepo.Items.Add($suggest.Repo) }; $cboRepo.SelectedItem = $suggest.Repo }
        if (-not $suggest.Name) { $status.Text = "The file name does not say whose site this is. Type the site name, or pick one from its list.`r`nOutput folder: $OutDir"; $txtName.Focus() }
    })
    try { if ($Owner) { [void]$dialog.ShowDialog($Owner) } else { [void]$dialog.ShowDialog() } }
    finally { Close-NetRegWorkbook -Workbook $workbook; $dialog.Dispose() }
    $state.Written
    if ($state.Again) { Show-NetRegImport -OutDir $OutDir -GitRoot $GitRoot -Owner $Owner }      # the picker opens for the next file
}
