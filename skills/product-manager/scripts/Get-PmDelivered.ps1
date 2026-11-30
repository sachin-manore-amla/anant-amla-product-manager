<#
.SYNOPSIS
    Tickets delivered by Tech Bridge and Tech Rocket members in the last velocityDays days (read-only Jira).
.DESCRIPTION
    Delivered = the ticket moved into RFT or a later stage (config pm.json "stages") from an earlier one. A reopened and redelivered ticket
    counts once, at its latest delivery. Credit goes to the roster member who logged the most hours on it (else the assignee when that
    person is on the roster). Output: Documents\TeamUtilizationReports\PmDelivered_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ignJql = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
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
$days = [int]$pm.velocityDays; $cut = $now.Date.AddDays(-$days)
$stageOf = @{}; $i = 0; $idxRft = -1; foreach ($st in @($pm.stages)) { if ($st.name -eq 'RFT') { $idxRft = $i }; foreach ($s in @($st.statuses)) { $stageOf[$s.ToLower()] = $i }; $i++ }
$late = @(); $i = 0; foreach ($st in @($pm.stages)) { if ($i -ge $idxRft) { $late += @($st.statuses) }; $i++ }
$lateList = ($late | ForEach-Object { '"' + $_ + '"' }) -join ', '
$roster = @{}; foreach ($m in $tc.members) { if (@($pm.teams) -contains $m.team -or $m.team -eq 'Both') { $roster[$m.accountId] = $m.name } }
$bug = @($pm.bugIssueTypes)
Write-Host "Reading tickets that moved to RFT or later in the last $days days..." -ForegroundColor Cyan
$issues = @(Search-Jira "project = $($pm.project)$ignJql AND status changed to ($lateList) AFTER `"$($cut.ToString('yyyy-MM-dd'))`" ORDER BY updated DESC" @('summary', 'status', 'issuetype', 'assignee', 'worklog', 'timeoriginalestimate', 'parent') 'changelog')
Write-Host "Tickets: $($issues.Count)"
$out = New-Object System.Collections.Generic.List[object]
foreach ($iss in $issues) {
    $f = $iss.fields
    $hist = @($iss.changelog.histories); if ($iss.changelog.total -gt $hist.Count) { $hist = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values') }
    $at = $null
    foreach ($h in ($hist | Sort-Object { [datetime]$_.created })) { foreach ($it in @($h.items)) { if ($it.field -ne 'status') { continue }
        $fi = if ($it.fromString -and $stageOf.ContainsKey($it.fromString.ToLower())) { $stageOf[$it.fromString.ToLower()] } else { -1 }
        $ti = if ($it.toString -and $stageOf.ContainsKey($it.toString.ToLower())) { $stageOf[$it.toString.ToLower()] } else { -1 }
        if ($ti -ge $idxRft -and $fi -lt $idxRft) { $at = To-Local $h.created } } }
    if (-not $at -or $at -lt $cut) { continue }
    $wls = @($f.worklog.worklogs); if ($f.worklog.total -gt $wls.Count) { $wls = @(Get-Paged "/rest/api/3/issue/$($iss.key)/worklog" 'worklogs') }
    $hrs = @{}; foreach ($w in $wls) { $a = $w.author.accountId; if ($roster.ContainsKey($a)) { if (-not $hrs.ContainsKey($a)) { $hrs[$a] = 0.0 }; $hrs[$a] += [double]$w.timeSpentSeconds / 3600 } }
    $who = $null; $wh = 0
    if ($hrs.Count) { $top = $hrs.GetEnumerator() | Sort-Object Value -Descending | Select-Object -First 1; $who = $roster[$top.Key]; $wh = [math]::Round($top.Value, 1) }
    elseif ($f.assignee -and $roster.ContainsKey($f.assignee.accountId)) { $who = $roster[$f.assignee.accountId] }
    if (-not $who) { continue }
    $ptype = if ($f.parent) { $f.parent.fields.issuetype.name } else { $null }
    $cat = if ($bug -contains $f.issuetype.name) { 'bug' } elseif ((@('Task', 'Sub-task') -contains $f.issuetype.name) -and ($bug -notcontains $ptype)) { 'dev' } else { 'other' }
    $est = if ($f.timeoriginalestimate) { [math]::Round([double]$f.timeoriginalestimate / 3600, 1) } else { 0 }
    $out.Add([ordered]@{ cat = $cat; estimate = $est; key = $iss.key; summary = $(if ($f.summary.Length -gt 90) { $f.summary.Substring(0, 89) + ([string][char]0x2026) } else { $f.summary }); url = "$BaseUrl/browse/$($iss.key)"
        type = $f.issuetype.name; bug = ($bug -contains $f.issuetype.name); deliveredAt = $at.ToString('yyyy-MM-dd'); person = $who; hours = $wh; status = $f.status.name })
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmDelivered_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); days = $days; tickets = @($out.ToArray()) } | ConvertTo-Json -Depth 5 -Compress | Out-File $file -Encoding utf8
Write-Host ("Delivered tickets credited to the roster: {0} ({1} bugs)" -f $out.Count, @($out | Where-Object { $_['bug'] }).Count)
Write-Host "File: $file"
