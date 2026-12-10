<#
    build-oui-lookup.ps1
    Author: Matt Llamas

    Dev tool, run BY HAND (never on the scan path). Builds data\oui-lookup.txt - the public MAC ->
    manufacturer database the network scan reads (network-discovery.ps1, Get-DiscoveryMaker).

    Source: the IEEE public registry (free to redistribute), merged from three blocks:
      MA-L  24-bit OUI  (oui.csv)    a whole 00:xx:xx:*:*:* range
      MA-M  28-bit      (mam.csv)    a /28 slice, carved out of an MA-L block
      MA-S  36-bit      (oui36.csv)  a /36 slice, carved out of an MA-L block

    The three overlap: MA-M and MA-S sit inside an MA-L block that the registry hands to the "IEEE
    Registration Authority". So the merge is a sweep line - the longest matching prefix wins - and
    the whole 48-bit space is tiled with "<GAP>" where nothing is assigned. The result is the same
    sorted interval-tree format Advanced IP Scanner uses:
        <12-hex interval-end> <manufacturer>
    one line per range, ascending, so the loader can binary-search it.

    Usage:
        .\build-oui-lookup.ps1                 # download fresh, build ..\data\oui-lookup.txt
        .\build-oui-lookup.ps1 -Refresh        # re-download even if the CSVs are already cached
        .\build-oui-lookup.ps1 -WorkDir <path> # where to cache the downloaded CSVs

    Writes ASCII, CRLF, no BOM. Validates row count and strict ascending order before it writes.
#>
[CmdletBinding()]
param(
    [string]$OutFile = '',
    [string]$WorkDir = (Join-Path $env:TEMP 'oui-build'),
    [switch]$Refresh
)

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12

# $PSScriptRoot can be empty under some launch wrappers, so resolve the script folder defensively.
$scriptDir = $PSScriptRoot
if (-not $scriptDir -and $MyInvocation.MyCommand.Path) { $scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path }
if (-not $scriptDir) { $scriptDir = (Get-Location).Path }
if (-not $OutFile) { $OutFile = Join-Path (Split-Path -Parent $scriptDir) 'data\oui-lookup.txt' }

$sources = @(
    @{ Name = 'MA-L'; HexLen = 6; Url = 'https://standards-oui.ieee.org/oui/oui.csv' }
    @{ Name = 'MA-M'; HexLen = 7; Url = 'https://standards-oui.ieee.org/oui28/mam.csv' }
    @{ Name = 'MA-S'; HexLen = 9; Url = 'https://standards-oui.ieee.org/oui36/oui36.csv' }
)
# Bytes a block of each prefix length spans, and its 12-bit-aligned span-1.
$multiplier = @{ 6 = [uint64]0x1000000; 7 = [uint64]0x100000; 9 = [uint64]0x1000 }
[uint64]$MAX = 0xFFFFFFFFFFFF

if (-not (Test-Path -LiteralPath $WorkDir)) { New-Item -ItemType Directory -Path $WorkDir -Force | Out-Null }

# 1. Download (cached unless -Refresh), parse to intervals (start, end, prio, vendor).
$intervals = New-Object System.Collections.Generic.List[object]
foreach ($src in $sources) {
    $csv = Join-Path $WorkDir ("{0}.csv" -f $src.Name)
    if ($Refresh -or -not (Test-Path -LiteralPath $csv)) {
        Write-Host ("Downloading {0} ..." -f $src.Name)
        Invoke-WebRequest -Uri $src.Url -OutFile $csv -UseBasicParsing -UserAgent 'oui-lookup-builder' -TimeoutSec 300
    }
    $rows = Import-Csv -LiteralPath $csv
    $prio = $src.HexLen * 4
    $mult = $multiplier[$src.HexLen]
    $count = 0
    foreach ($row in $rows) {
        $assign = ($row.Assignment -replace '[^0-9A-Fa-f]', '').ToUpper()
        if ($assign.Length -ne $src.HexLen) { continue }
        $vendor = (($row.'Organization Name' -replace '[^\x20-\x7E]+', ' ') -replace '\s+', ' ').Trim()
        if (-not $vendor) { $vendor = 'Private' }
        $prefix = [Convert]::ToUInt64($assign, 16)
        $start  = $prefix * $mult
        $end    = $start + ($mult - 1)
        $intervals.Add([pscustomobject]@{ Start = $start; End = $end; Prio = $prio; Vendor = $vendor })
        $count++
    }
    Write-Host ("  {0}: {1} assignments" -f $src.Name, $count)
}
Write-Host ("Total assignments: {0}" -f $intervals.Count)

# 2. Sweep line. Events: +1 at Start, -1 at End+1. Removes before adds at the same coord, so a
#    range that ends exactly where the next begins hands over cleanly. At any address at most one
#    interval per priority is active, so the active set is keyed by priority and the longest prefix
#    (highest priority) wins.
$events = New-Object System.Collections.Generic.List[object]
foreach ($iv in $intervals) {
    $events.Add([pscustomobject]@{ C = $iv.Start; D = 1; P = $iv.Prio; V = $iv.Vendor })
    # End+1 would overflow uint64 only if a range reached the very top of the space (no real OUI
    # does); such a range just stays active to the end, which the tail segment then closes.
    if ($iv.End -lt $MAX) { $events.Add([pscustomobject]@{ C = ($iv.End + 1); D = -1; P = $iv.Prio; V = $iv.Vendor }) }
}
$events = $events | Sort-Object C, D      # D asc => -1 (remove) before +1 (add) at equal C
Write-Host ("Events: {0}; sweeping ..." -f $events.Count)

$active = @{}                              # priority -> vendor
$ends = New-Object System.Collections.Generic.List[uint64]
$vendors = New-Object System.Collections.Generic.List[string]
$lastVendor = $null
$addSeg = {
    param([uint64]$SegEnd, [string]$SegVendor)
    if ($null -ne $lastVendor -and $SegVendor -eq $lastVendor) {
        $ends[$ends.Count - 1] = $SegEnd          # coalesce an equal-vendor run
    } else {
        $ends.Add($SegEnd); $vendors.Add($SegVendor); $script:lastVendor = $SegVendor
    }
}
$winner = { if ($active.Count) { $active[(@($active.Keys) | Sort-Object -Descending)[0]] } else { '<GAP>' } }

[uint64]$cur = 0
$i = 0; $n = $events.Count
while ($i -lt $n) {
    [uint64]$coord = $events[$i].C
    if ($coord -gt $cur) { & $addSeg ($coord - 1) (& $winner); $cur = $coord }
    while ($i -lt $n -and [uint64]$events[$i].C -eq $coord) {
        $e = $events[$i]
        if ($e.D -eq 1) { $active[$e.P] = $e.V } else { $active.Remove($e.P) }
        $i++
    }
}
if ($cur -le $MAX) { & $addSeg $MAX (& $winner) }   # close the space: the last winner, or <GAP>

# 3. Validate: ascending, last end is the top of the space, sane size.
Write-Host ("Rows: {0}; validating ..." -f $ends.Count)
if ($ends.Count -lt 30000) { throw "Too few rows ($($ends.Count)) - a download probably failed." }
for ($k = 1; $k -lt $ends.Count; $k++) { if ($ends[$k] -le $ends[$k - 1]) { throw "Not ascending at row $k ($($ends[$k]) <= $($ends[$k-1]))." } }
if ($ends[$ends.Count - 1] -ne $MAX) { throw "Last end is not FFFFFFFFFFFF." }
$named = 0; foreach ($v in $vendors) { if ($v -ne '<GAP>') { $named++ } }
Write-Host ("Ascending OK. {0} assigned rows, {1} gap rows." -f $named, ($ends.Count - $named))

# 4. Write ASCII, CRLF, no BOM.
$sb = New-Object System.Text.StringBuilder
for ($k = 0; $k -lt $ends.Count; $k++) { [void]$sb.Append(('{0:X12} {1}' -f $ends[$k], $vendors[$k])); [void]$sb.Append("`r`n") }
[System.IO.File]::WriteAllText($OutFile, $sb.ToString(), (New-Object System.Text.ASCIIEncoding))
Write-Host ("Wrote {0} ({1:N0} rows, {2:N1} MB)." -f $OutFile, $ends.Count, ((Get-Item -LiteralPath $OutFile).Length / 1MB))
