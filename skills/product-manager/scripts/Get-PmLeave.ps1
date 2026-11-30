<#
.SYNOPSIS
    Who is on leave, taken from Jira worklogs (read-only).
.DESCRIPTION
    A roster person is on leave on a day when the hours they logged that day on leave tickets add up to at least
    pm.json leaveHours (default 8). Leave tickets are the AINBA26 tickets whose summary matches the Leave bucket
    pattern in team-utilization\config\team.json (Holiday, Sick Day, Vacation, Birthday Leave, Early Leaving, Late Joining, Leave).
    Window: 3 days back to 30 days ahead, so leave logged in advance is picked up.
    Consecutive days are merged into one entry {person, from, to}. Leave typed on the manager page stays in config\leave.json and is added on top.
    Output: Documents\TeamUtilizationReports\PmLeave_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports'),
    [int]$DaysBack = 3,
    [int]$DaysAhead = 30
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
trap { Set-FetchStatus 'Leave from worklogs' $false $_.Exception.Message; break }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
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
function Search-Jira([string]$Jql, [string[]]$Fields) {
    $all = New-Object System.Collections.Generic.List[object]; $next = $null
    do { $b = @{ jql = $Jql; fields = $Fields; maxResults = 100 }; if ($next) { $b.nextPageToken = $next }
        $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $all.Add($i) }; $next = $r.nextPageToken } while ($next -and -not $r.isLast)
    $all.ToArray()
}
function Get-Worklogs([string]$Key) { $all = New-Object System.Collections.Generic.List[object]; $at = 0; do { $r = Invoke-Jira GET "/rest/api/3/issue/$Key/worklog?startAt=$at&maxResults=1000" $null; foreach ($w in @($r.worklogs)) { $all.Add($w) }; $at += @($r.worklogs).Count } while (@($r.worklogs).Count -gt 0 -and $at -lt [int]$r.total); $all.ToArray() }
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
$plan = Get-ChildItem $OutDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $plan) { throw 'No PmPlan_*.json found.' }
$pj = [IO.File]::ReadAllText($plan.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$roster = @{}; foreach ($p in @($pj.people)) { $roster[([string]$p.name).ToLower()] = [string]$p.name }
$leaveRx = ($tc.buckets | Where-Object { $_.bucket -eq 'Leave' } | Select-Object -First 1).match
if (-not $leaveRx) { $leaveRx = 'Holiday|Sick Day|Vacation|Birthday Leave|Early Leaving|Late Joining|\bLeave\b' }
$need = if ($pm.leaveHours) { [double]$pm.leaveHours } else { 8.0 }
$from = $now.Date.AddDays(-$DaysBack); $to = $now.Date.AddDays($DaysAhead)
$proj = (@($tc.jira.inScopeProjects) | Where-Object { $_ -ne $pm.project } | Select-Object -First 1); if (-not $proj) { $proj = 'AINBA26' }
$byDay = @{}
foreach ($i in @(Search-Jira "project = $proj AND worklogDate >= `"$($from.ToString('yyyy-MM-dd'))`" AND worklogDate <= `"$($to.ToString('yyyy-MM-dd'))`"" @('summary'))) {
    if (([string]$i.fields.summary) -notmatch $leaveRx) { continue }
    foreach ($w in @(Get-Worklogs ([string]$i.key))) {
        $nm = $roster[([string]$w.author.displayName).ToLower()]; if (-not $nm) { continue }
        $dk = (To-Local $w.started).ToString('yyyy-MM-dd'); if ($dk -lt $from.ToString('yyyy-MM-dd') -or $dk -gt $to.ToString('yyyy-MM-dd')) { continue }
        if (-not $byDay.ContainsKey($nm)) { $byDay[$nm] = @{} }
        $byDay[$nm][$dk] = [double]$byDay[$nm][$dk] + [double]$w.timeSpentSeconds / 3600 } }
$entries = New-Object System.Collections.Generic.List[object]
foreach ($nm in @($byDay.Keys | Sort-Object)) {
    $days = @($byDay[$nm].Keys | Where-Object { $byDay[$nm][$_] -ge $need } | Sort-Object)
    $start = $null; $prev = $null
    foreach ($dk in $days) {
        $d = [datetime]$dk
        if ($start -and $prev) {
            $gap = $prev.AddDays(1); while (($gap.DayOfWeek -eq 'Saturday' -or $gap.DayOfWeek -eq 'Sunday') -and $gap -lt $d) { $gap = $gap.AddDays(1) }
            if ($gap -ne $d) { $entries.Add([ordered]@{ person = $nm; from = $start.ToString('yyyy-MM-dd'); to = $prev.ToString('yyyy-MM-dd') }); $start = $d }
        } else { $start = $d }
        $prev = $d }
    if ($start -and $prev) { $entries.Add([ordered]@{ person = $nm; from = $start.ToString('yyyy-MM-dd'); to = $prev.ToString('yyyy-MM-dd') }) } }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force $OutDir | Out-Null }
$out = Join-Path $OutDir ("PmLeave_{0}.json" -f $now.ToString('yyyy-MM-dd'))
[ordered]@{ generated = $now.ToString('s'); hoursNeeded = $need; window = @($from.ToString('yyyy-MM-dd'), $to.ToString('yyyy-MM-dd')); entries = @($entries.ToArray()) } | ConvertTo-Json -Depth 6 | Set-Content $out -Encoding UTF8
Write-Host ("Leave from worklogs: {0} entries, {1} people with leave-type time. {2}" -f $entries.Count, $byDay.Count, $out)
Set-FetchStatus 'Leave from worklogs' $true
