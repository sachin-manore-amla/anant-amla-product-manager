<#
.SYNOPSIS
    What each roster person did on the previous working day, wins to applaud, defect moves per day and slow stages (read-only Jira).
.DESCRIPTION
    Feeds the Standup tab of the team page and the Yesterday tab of the manager page.
    Previous working day = last weekday before today that is not a holiday (PmPlan config).
    Per person: hours and tickets worked (with spent vs original estimate), status moves.
    wins: finished within original estimate, code review turned around the same day, ticket moved forward two or more stages in one day.
    defectDaily: defects moved to a later stage per person per day for the last 28 days (stage order from pm.json stages).
    stages: median days in each stage for open tickets per team against pm.json stageTargets, slowest tickets listed.
    Output: Documents\TeamUtilizationReports\PmStand_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
trap { Set-FetchStatus 'Standup data (yesterday)' $false $_.Exception.Message; break }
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
function Search-Jira([string]$Jql, [string[]]$Fields, [string]$Expand) {
    $all = New-Object System.Collections.Generic.List[object]; $next = $null
    do { $b = @{ jql = $Jql; fields = $Fields; maxResults = 100 }; if ($Expand) { $b.expand = $Expand }; if ($next) { $b.nextPageToken = $next }
        $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $all.Add($i) }; $next = $r.nextPageToken } while ($next -and -not $r.isLast)
    $all.ToArray()
}
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
$plan = Get-ChildItem $OutDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $plan) { throw 'No PmPlan_*.json found.' }
$pj = [IO.File]::ReadAllText($plan.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$hol = @{}; foreach ($x in @($pj.config.holidays)) { $hol[[string]$x] = $true }
$roster = @{}; foreach ($p in @($pj.people)) { $roster[([string]$p.name).ToLower()] = [string]$p.name }
$d = $now.Date.AddDays(-1); while ($d.DayOfWeek -eq 'Saturday' -or $d.DayOfWeek -eq 'Sunday' -or $hol.ContainsKey($d.ToString('yyyy-MM-dd'))) { $d = $d.AddDays(-1) }
$ds = $d.ToString('yyyy-MM-dd'); $dn = $d.AddDays(1).ToString('yyyy-MM-dd')
$stageIdx = @{}; $stageName = @(); $si = 0
foreach ($sg in @($pm.stages)) { $stageName += [string]$sg.name; foreach ($ss in @($sg.statuses)) { $stageIdx[([string]$ss).ToLower()] = $si }; $si++ }
function Get-Stage([string]$s) { $k = $s.ToLower(); if ($stageIdx.ContainsKey($k)) { [int]$stageIdx[$k] } else { -1 } }
$qaIdx = [array]::IndexOf($stageName, 'QA'); $crIdx = [array]::IndexOf($stageName, 'Code review')
$bugTypes = @($pm.bugIssueTypes)
$tk = @{}; $wins = New-Object System.Collections.Generic.List[object]; $people = @{}
function Note-Tk($i) { $f = $i.fields; $tk[[string]$i.key] = [ordered]@{ summary = ([string]$f.summary).Trim(); estH = $(if ($f.timeoriginalestimate) { [math]::Round([double]$f.timeoriginalestimate / 3600, 1) } else { 0 }); spentH = $(if ($f.timespent) { [math]::Round([double]$f.timespent / 3600, 1) } else { 0 }); status = [string]$f.status.name; type = [string]$f.issuetype.name; assignee = $(if ($f.assignee) { [string]$f.assignee.displayName } else { '' }); versions = @(@($f.fixVersions) | ForEach-Object { [string]$_.name } | Where-Object { $_ }) } }
function Get-P([string]$n) { if (-not $people.ContainsKey($n)) { $people[$n] = [ordered]@{ hours = 0.0; worked = New-Object System.Collections.Generic.List[object]; moved = New-Object System.Collections.Generic.List[object] } }; $people[$n] }
$flds = @('summary', 'timeoriginalestimate', 'timespent', 'status', 'issuetype', 'assignee', 'fixVersions')
Write-Host "Previous working day: $ds" -ForegroundColor Cyan
foreach ($i in @(Search-Jira "project = $($pm.project) AND worklogDate = `"$ds`"" $flds $null)) {
    Note-Tk $i
    $wl = @((Invoke-Jira GET "/rest/api/3/issue/$($i.key)/worklog?maxResults=1000" $null).worklogs)
    foreach ($w in $wl) { $nm = $roster[([string]$w.author.displayName).ToLower()]; if (-not $nm) { continue }
        if ((To-Local $w.started).ToString('yyyy-MM-dd') -ne $ds) { continue }
        $h = [math]::Round([double]$w.timeSpentSeconds / 3600, 2); $pp = Get-P $nm; $pp.hours += $h
        $ex = @($pp.worked | Where-Object { $_.key -eq $i.key }); if ($ex.Count) { $ex[0].h = [math]::Round($ex[0].h + $h, 2) } else { $pp.worked.Add([ordered]@{ key = [string]$i.key; summary = ([string]$i.fields.summary).Trim(); h = $h }) } } }
foreach ($i in @(Search-Jira "project = $($pm.project) AND status changed DURING (`"$ds`", `"$dn`")" $flds 'changelog')) {
    Note-Tk $i; $ev = New-Object System.Collections.Generic.List[object]
    foreach ($hh in @($i.changelog.histories)) { foreach ($it in @($hh.items)) { if ($it.field -ne 'status') { continue }
            $ev.Add([pscustomobject]@{ at = (To-Local $hh.created); by = [string]$hh.author.displayName; from = [string]$it.fromString; to = [string]$it.toString }) } }
    $evs = @($ev.ToArray() | Sort-Object at); $day = @($evs | Where-Object { $_.at.ToString('yyyy-MM-dd') -eq $ds })
    foreach ($e in $day) { $nm = $roster[([string]$e.by).ToLower()]; if ($nm) { $asg0 = $tk[[string]$i.key].assignee; $ownNm = $(if ($asg0) { $roster[$asg0.ToLower()] } else { $null }); (Get-P $nm).moved.Add([ordered]@{ key = [string]$i.key; summary = ([string]$i.fields.summary).Trim(); from = $e.from; to = $e.to; fwd = ((Get-Stage $e.from) -ge 0 -and (Get-Stage $e.to) -gt (Get-Stage $e.from)); own = ($nm -eq $ownNm) }) } }
    $t0 = $tk[[string]$i.key]; $own = if ($t0.assignee) { $roster[$t0.assignee.ToLower()] } else { $null }
    # finished development (moved to QA or later) within the original estimate
    $done = @($day | Where-Object { (Get-Stage $_.to) -ge $qaIdx -and (Get-Stage $_.from) -ge 0 -and (Get-Stage $_.from) -lt $qaIdx })
    if ($done.Count -and $own -and $t0.estH -gt 0 -and $t0.spentH -gt 0 -and $t0.spentH -le $t0.estH) { $wins.Add([ordered]@{ kind = 'est'; person = $own; key = [string]$i.key; summary = $t0.summary; detail = "$($t0.spentH) h of $($t0.estH) h" }) }
    # code review turned around the same day: reviewer moved it out of code review on the day it entered
    foreach ($x in @($day | Where-Object { (Get-Stage $_.from) -eq $crIdx -and (Get-Stage $_.to) -gt $crIdx })) {
        $nm = $roster[([string]$x.by).ToLower()]; if (-not $nm) { continue }
        $ent = @($evs | Where-Object { (Get-Stage $_.to) -eq $crIdx -and $_.at -lt $x.at } | Select-Object -Last 1)
        if ($ent.Count -and $ent[0].at.ToString('yyyy-MM-dd') -eq $x.at.ToString('yyyy-MM-dd') -and $nm -ne $own -and ($x.at - $ent[0].at).TotalMinutes -ge 10) { $mins = [int]($x.at - $ent[0].at).TotalMinutes; $wins.Add([ordered]@{ kind = 'review'; person = $nm; key = [string]$i.key; summary = $t0.summary; detail = "$([math]::Floor($mins / 60)) h $($mins % 60) m" }) } }
    # moved forward two or more stages in one day by the same person
    foreach ($g in @($day | Where-Object { (Get-Stage $_.from) -ge 0 -and (Get-Stage $_.to) -gt (Get-Stage $_.from) } | Group-Object { $_.by })) {
        $nm = $roster[([string]$g.Name).ToLower()]; if ($nm -and $g.Count -ge 2 -and (@($g.Group | Sort-Object at)[-1].at - @($g.Group | Sort-Object at)[0].at).TotalMinutes -ge 30) { $wins.Add([ordered]@{ kind = 'fast'; person = $nm; key = [string]$i.key; summary = $t0.summary; detail = "$($g.Count) stages in one day" }) } } }
foreach ($pn in @($people.Keys)) { foreach ($w in $people[$pn].worked.ToArray()) { $t1 = $tk[[string]$w.key]; if ($t1) { $w.estH = $t1.estH; $w.spentH = $t1.spentH; $w.status = $t1.status; $w.type = $t1.type } } }
# tickets moved forward per person per day, last 28 days: a ticket that started in Backlog / Ready for dev / Analysis reaches a finishing status
$cut = $now.Date.AddDays(-28); $defect = @{}; $seenD = @{}; $fwdInfo = @{}
$startSet = @{}; foreach ($si2 in 0, 1) { foreach ($ss in @($pm.stages[$si2].statuses)) { $startSet[([string]$ss).ToLower()] = 1 } }
$tgtNames = @('Code Review', 'Code Review-HotFix', 'RFT', 'Ready for Testing', 'RFT-HotFix', 'Rejected', 'Done'); $tgtSet = @{}; foreach ($x in $tgtNames) { $tgtSet[$x.ToLower()] = 1 }
$tl = ($tgtNames | ForEach-Object { '"' + $_ + '"' }) -join ', '
foreach ($i in @(Search-Jira "project = $($pm.project) AND status changed to ($tl) AFTER `"$($cut.ToString('yyyy-MM-dd'))`"" @('summary', 'status', 'issuetype', 'fixVersions') 'changelog')) {
    $tr = New-Object System.Collections.Generic.List[object]
    foreach ($hh in @($i.changelog.histories)) { foreach ($it in @($hh.items)) { if ($it.field -eq 'status') { $tr.Add([pscustomobject]@{ at = (To-Local $hh.created); by = [string]$hh.author.displayName; from = [string]$it.fromString; to = [string]$it.toString }) } } }
    $tr = @($tr.ToArray() | Sort-Object at); if (-not $tr.Count) { continue }; $tk[[string]$i.key] = $(if ($tk.ContainsKey([string]$i.key)) { $tk[[string]$i.key] } else { [ordered]@{ versions = @(@($i.fields.fixVersions) | ForEach-Object { [string]$_.name } | Where-Object { $_ }) } }); $fwdInfo[[string]$i.key] = [ordered]@{ summary = ([string]$i.fields.summary).Trim(); status = [string]$i.fields.status.name; type = [string]$i.fields.issuetype.name }
    $started = $startSet.ContainsKey($tr[0].from.ToLower())
    foreach ($x in $tr) { $fl = $x.from.ToLower(); $tt = $x.to.ToLower()
        if ($startSet.ContainsKey($tt)) { $started = $true }
        if ($tgtSet.ContainsKey($tt) -and -not $tgtSet.ContainsKey($fl)) {
            if ($started -and $x.at -ge $cut) { $nm = $roster[([string]$x.by).ToLower()]
                if ($nm) { $dk = $x.at.ToString('yyyy-MM-dd'); $uk = "$nm|$dk|$($i.key)"; if (-not $seenD.ContainsKey($uk)) { $seenD[$uk] = 1; if (-not $defect.ContainsKey($nm)) { $defect[$nm] = @{} }; if (-not $defect[$nm].ContainsKey($dk)) { $defect[$nm][$dk] = New-Object System.Collections.Generic.List[string] }; $defect[$nm][$dk].Add([string]$i.key) } } }
            $started = $false } } }# slow stages per team from the plan
$targets = $pm.stageTargets; $stagesOut = [ordered]@{}
foreach ($tm in @($pj.people | ForEach-Object { $_.team } | Where-Object { $_ -and $_ -ne 'Both' } | Select-Object -Unique)) {
    $rows = @()
    foreach ($sn in @($targets.PSObject.Properties.Name)) {
        $ts = @(); foreach ($p in @($pj.people | Where-Object { $_.team -eq $tm })) { foreach ($t in @($p.tickets)) { if ($t.lane -eq 'backlog' -or $t.lane -eq 'notready') { continue }; if ((Get-Stage ([string]$t.status)) -ge 0 -and $stageName[(Get-Stage ([string]$t.status))] -eq $sn) { $ts += [pscustomobject]@{ key = [string]$t.key; person = [string]$p.name; days = [double]$t.daysInStatus } } } }
        if (-not $ts.Count) { continue }
        $sd = @($ts | Sort-Object days); $med = $sd[[int][math]::Floor(($sd.Count - 1) / 2)].days
        $rows += [ordered]@{ stage = $sn; n = $ts.Count; median = [math]::Round($med, 1); target = [double]$targets.$sn; slow = @($ts | Sort-Object days -Descending | Select-Object -First 3 | ForEach-Object { [ordered]@{ key = $_.key; person = $_.person; days = [math]::Round($_.days, 1) } }) } }
    $stagesOut[$tm] = @($rows)
}
$out = [ordered]@{ generated = $now.ToString('s'); prevDay = $ds; people = [ordered]@{}; wins = @($wins.ToArray() | Sort-Object { @{ est = 0; review = 1; fast = 2 }[$_.kind] } | Select-Object -First 12); fwdDaily = $defect; fwdInfo = $fwdInfo; stages = $stagesOut; vers = [ordered]@{} }
foreach ($kk in @($tk.Keys | Sort-Object)) { if (@($tk[$kk].versions).Count) { $out.vers[$kk] = @($tk[$kk].versions) } }
foreach ($n in @($people.Keys | Sort-Object)) { $v = $people[$n]; $out.people[$n] = [ordered]@{ hours = [math]::Round($v.hours, 1); worked = @($v.worked.ToArray() | Sort-Object { -$_.h } | Select-Object -First 6); moved = @($v.moved.ToArray() | Select-Object -First 6); led = @($v.moved.ToArray() | Where-Object { $_.fwd -and -not $_.own } | ForEach-Object { [string]$_.key } | Select-Object -Unique) } }
$file = Join-Path $OutDir ('PmStand_{0}.json' -f $now.ToString('yyyy-MM-dd'))
[IO.File]::WriteAllText($file, ($out | ConvertTo-Json -Depth 7), (New-Object Text.UTF8Encoding($false)))
Write-Host ("{0}: {1} people with activity, {2} wins, defect moves for {3} people. {4}" -f $ds, $people.Count, $wins.Count, $defect.Count, $file)
Set-FetchStatus 'Standup data (yesterday)' $true
