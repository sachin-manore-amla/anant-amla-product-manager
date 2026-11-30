<#
.SYNOPSIS
    Daily velocity history for the manager page Velocity view (read-only Jira).

.DESCRIPTION
    For each working day: every status change made by a roster member in any project (who moved it, ticket, from, to, time; ff = 1 marks
    the ticket's first-ever move into RFT or later, which is what velocity counts) and every hour a roster
    member logged (any project, by the day the work was started). Days are recomputed for the last -Days days and merged into a stored
    history, so the page can show velocity and time logged for any date range. The first run (no history yet) backfills -Backfill days.
    Output: Documents\TeamUtilizationReports\PmVelocityHistory.json  { updated, from, days: { yyyy-MM-dd: { moves: [...], logs: [...] } } }
#>
param(
    [int]$Days = 7,
    [int]$Backfill = 60,
    [int]$KeepDays = 400,
    [switch]$Rebuild,
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
trap { Set-FetchStatus 'Velocity history' $false $_.Exception.Message; break }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ignJql = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
Assert-JiraAuth $BaseUrl $headers
function Invoke-Jira([string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
function Search-Jira([string]$Jql, [string[]]$Fields, [string]$Expand) {
    $all = New-Object System.Collections.Generic.List[object]; $next = $null
    do { $b = @{ jql = $Jql; fields = $Fields; maxResults = 100 }; if ($Expand) { $b.expand = $Expand }; if ($next) { $b.nextPageToken = $next }
        $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $all.Add($i) }; $next = $r.nextPageToken } while ($next -and -not $r.isLast)
    $all.ToArray()
}
function Get-Paged([string]$Path, [string]$Prop) {
    $all = New-Object System.Collections.Generic.List[object]; $start = 0
    do { $r = Invoke-Jira GET "${Path}?startAt=$start&maxResults=100" $null; $items = @($r.$Prop); foreach ($x in $items) { $all.Add($x) }; $start += $items.Count } while ($items.Count -gt 0 -and $start -lt $r.total)
    $all.ToArray()
}
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
function Clip([string]$s, [int]$n) { if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + ([string][char]0x2026) } else { $s } }
# velocityTeams (Performance view) can include teams that are not in the daily plan, such as DB Team
$vt = if (@($pm.velocityTeams).Count) { @($pm.velocityTeams) } else { @($pm.teams) }
$roster = @{}; foreach ($m in $tc.members) { if ($vt -contains $m.team -or $m.team -eq 'Both') { $roster[$m.accountId] = $m.name } }
$ids = ($roster.Keys | ForEach-Object { '"' + $_ + '"' }) -join ', '

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir 'PmVelocityHistory.json'
$store = [ordered]@{}
if (Test-Path $file) { $old = [IO.File]::ReadAllText($file, [Text.Encoding]::UTF8) | ConvertFrom-Json; if ($old -and $old.days) { foreach ($p in $old.days.PSObject.Properties) { $store[$p.Name] = $p.Value } } }
$n = if ($store.Count -and -not $Rebuild) { $Days } else { $Backfill }
$from = $now.Date.AddDays(-($n - 1)); $fromJql = $from.ToString('yyyy-MM-dd')
Write-Host "Velocity history: recomputing $n days from $fromJql" -ForegroundColor Cyan

# Finished = a ticket's first-ever move into RFT or any later board column (or Done / Closed / Resolved in projects without that board)
$finSet = @{ 'done' = $true; 'closed' = $true; 'resolved' = $true }
$bf = Join-Path $PSScriptRoot '..\config\board.json'
if (Test-Path $bf) { $bd = Get-Content $bf -Raw -Encoding UTF8 | ConvertFrom-Json; $ri = -1; $i = 0
    foreach ($c in @($bd.columns)) { if (@($c.statuses) -contains 'RFT') { $ri = $i }; $i++ }
    if ($ri -ge 0) { $i = 0; foreach ($c in @($bd.columns)) { if ($i -ge $ri) { foreach ($s in @($c.statuses)) { $finSet[([string]$s).ToLower()] = $true } }; $i++ } } }
# Status moves made by roster members in any project (one CHANGED BY clause per person: Jira does not take a list there)
$by = ($roster.Keys | ForEach-Object { "status CHANGED BY `"$_`" AFTER `"$fromJql`"" }) -join ' OR '
$mi = @(Search-Jira "($by)$ignJql ORDER BY updated DESC" @('summary', 'issuetype', 'project') $null)
Write-Host "Tickets with moves: $($mi.Count)"
$moves = New-Object System.Collections.Generic.List[object]
foreach ($iss in $mi) {
    $hist = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values')
    # first-ever finish across the whole history, so a reopened ticket is not counted twice
    $first = $null
    foreach ($h in @($hist | Sort-Object { To-Local $_.created })) { foreach ($it in @($h.items)) { if ($it.field -eq 'status' -and $finSet.ContainsKey(([string]$it.toString).ToLower())) { $first = $h.id; break } }; if ($first) { break } }
    foreach ($h in $hist) {
        if (-not $h.author -or -not $roster.ContainsKey($h.author.accountId)) { continue }
        $at = To-Local $h.created; if ($at -lt $from) { continue }
        foreach ($it in @($h.items)) { if ($it.field -eq 'status') {
            $mv = [ordered]@{ d = $at.ToString('yyyy-MM-dd'); p = $roster[$h.author.accountId]; k = $iss.key; s = (Clip $iss.fields.summary 80); ty = $iss.fields.issuetype.name; pr = $iss.fields.project.key; f = $it.fromString; t = $it.toString; at = $at.ToString('HH:mm') }
            if ($h.id -eq $first -and $finSet.ContainsKey(([string]$it.toString).ToLower())) { $mv.ff = 1 }
            $moves.Add($mv) } }
    }
}
# Hours logged by roster members on any project, by the day the work was started
$wi = @(Search-Jira "worklogAuthor in ($ids) AND worklogDate >= `"$fromJql`"" @('summary') $null)
Write-Host "Tickets with worklogs: $($wi.Count)"
$logs = New-Object System.Collections.Generic.List[object]
foreach ($iss in $wi) {
    foreach ($w in @(Get-Paged "/rest/api/3/issue/$($iss.key)/worklog" 'worklogs')) {
        if (-not $w.author -or -not $roster.ContainsKey($w.author.accountId)) { continue }
        $st = To-Local $w.started; if ($st -lt $from) { continue }
        $logs.Add([ordered]@{ d = $st.ToString('yyyy-MM-dd'); p = $roster[$w.author.accountId]; k = $iss.key; s = (Clip $iss.fields.summary 80); h = [math]::Round([double]$w.timeSpentSeconds / 3600, 2) })
    }
}
# Replace the recomputed days, keep older ones, drop days beyond KeepDays
for ($d = $from; $d -le $now.Date; $d = $d.AddDays(1)) {
    $k = $d.ToString('yyyy-MM-dd')
    $store[$k] = [ordered]@{
        moves = @($moves.ToArray() | Where-Object { $_.d -eq $k } | ForEach-Object { $o = [ordered]@{ p = $_.p; k = $_.k; s = $_.s; ty = $_.ty; pr = $_.pr; f = $_.f; t = $_.t; at = $_.at }; if ($_.ff) { $o.ff = 1 }; $o } | Sort-Object { $_.at })
        logs  = @($logs.ToArray() | Where-Object { $_.d -eq $k } | ForEach-Object { [ordered]@{ p = $_.p; k = $_.k; s = $_.s; h = $_.h } })
    }
}
$cut = $now.Date.AddDays(-$KeepDays).ToString('yyyy-MM-dd')
$keys = @($store.Keys | Where-Object { $_ -ge $cut } | Sort-Object)
$out = [ordered]@{}; foreach ($k in $keys) { $out[$k] = $store[$k] }
[ordered]@{ updated = $now.ToString('s'); from = $(if ($keys.Count) { $keys[0] } else { $null }); days = $out } | ConvertTo-Json -Depth 6 -Compress | Out-File $file -Encoding utf8
Write-Host ("Days stored {0} ({1} to {2}) | moves {3} | worklogs {4} in this run" -f $keys.Count, $keys[0], $keys[-1], $moves.Count, $logs.Count)
Write-Host "File: $file"
Set-FetchStatus 'Velocity history' $true
