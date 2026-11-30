<#
.SYNOPSIS
    Ticket turnaround time, Dev Start to QA Closure, per month, for Tech Bridge, Tech Rocket and DB Team (read-only).
.DESCRIPTION
    Rules agreed with Amruta (24 Nov 2026):
      Tickets   Z10 Story, Task, Bug and Defect (sub-tasks are not tickets of their own; a Task or Story is measured on its own status history).
                Rejected, Duplicate, Obsolete and Cannot Reproduce are left out.
      Start     the FIRST time the ticket entered Dev In Progress (or Dev In Progress-HotFix).
      End       the FIRST time the ticket entered QA Done (or QA Done-HotFix), even if it was reopened later.
      Month     the month (IST) of the end date.
      Duration  working time between start and end (Mon-Fri, team hours 11:00-20:00 IST, holidays skipped), in working days of 9 hours.
      Team      the team of the developer = the last developer-role owner before QA Done (same rule as the delivery report).
      Component every component on the ticket except ZLMC (a ticket with two components counts in both); none = "(no component)".
    Tickets that cannot be measured are counted by reason, never silently dropped: no Dev In Progress, started after QA Done, developer outside the three teams.
    Output (OutDir, default Documents\TeamUtilizationReports): PmTurnaround_<date>.json, read by Build-PmPage.ps1 for the Turnaround tab of the manager page. About 15 minutes; run on demand.
#>
param([string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports'), [string]$From = '2026-05-01', [int]$Months = 6)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$tc = Get-Content (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json') -Raw -Encoding UTF8 | ConvertFrom-Json
$pmc = Get-Content (Join-Path $PSScriptRoot '..\config\pm.json') -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
Assert-JiraAuth $BaseUrl $headers
function Invoke-Jira([string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if (($code -eq 429 -or $code -ge 500) -and $try -lt 6) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Ist($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
function Get-FullHistories([string]$Key) {
    $all = New-Object System.Collections.Generic.List[object]; $at = 0
    do { $r = Invoke-Jira GET "/rest/api/3/issue/$Key/changelog?startAt=$at&maxResults=100" $null; $vals = @($r.values); foreach ($v in $vals) { $all.Add($v) }; $at += $vals.Count } while ($vals.Count -gt 0 -and -not $r.isLast)
    $all.ToArray()
}
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime; $today = $now.ToString('yyyy-MM-dd')

# ---- teams (same mapping as the delivery report) ----
$MyTeams = @('Tech Bridge', 'Tech Rocket', 'DB Team', 'Both')
$nonDevTeams = @('QA team', 'Product and delivery management', 'Lead BA', 'Unassigned')
$team = @{}
foreach ($m in @($tc.members)) { $team[([string]$m.name).ToLower()] = [string]$m.team }
foreach ($n in 'Grecy Yuvrajsingh Bais', 'Amisha Moreshwar Meharkar', 'Sonu Kumar') { $team[$n.ToLower()] = 'Tech Bridge' }
foreach ($n in 'Piyush Yadav', 'Ravindra Singh', 'Gaurav Anil Churhe', 'Harshal Ingle', 'Swarnima Burande', 'Shantanu Mujumdar', 'Praful P.Talatule', 'Mayuri Lute', 'Bhawna Bansod', 'Shubham Yende', 'Devyani Talatule', 'Akshay Hedaoo', 'Nikheel Bellale', 'Sachin Karekar', 'Vinay Chafle', 'Vaibhav Mundale') { $team[$n.ToLower()] = 'QA team' }
foreach ($n in 'Amruta Pardeshi', 'Mukul Chaudhari', 'Shishir', 'Frank Connelly') { $team[$n.ToLower()] = 'Product and delivery management' }
$team['kapil kimtani'] = 'Lead BA'
foreach ($n in 'Sahil Gaikwad', 'Janhvi Dalal', 'Harsh Joshi') { $team[$n.ToLower()] = 'DevOps' }
$team['saurabh sutone'] = 'IT team'
foreach ($n in 'Suraj Kalbande', 'Gaurav Rambhau Kothe', 'Subrato Dixit') { $team[$n.ToLower()] = 'DB Team' }
foreach ($n in 'Umashankar Pardhi', 'Prajakta Dhote', 'Mayur Mate', 'Akash Kulkarni', 'Vaishnavi Jadhav', 'Rishabh Choudhari', 'Muskan Gupta', 'usha kakde', 'Nidhi Vinod Shende', 'Shamrao Manohar Kumbhare', 'Swapnil Huddar', 'Shrutika Mohod', 'Riya Meshram', 'yashaswi palandure') { $team[$n.ToLower()] = 'Other team' }
function Get-TeamOf($n) { if (-not $n -or $n -eq 'Unassigned') { return 'Unassigned' }; $k = ([string]$n).ToLower(); if ($team.ContainsKey($k)) { return $team[$k] }; 'Not mapped' }

# ---- working time ----
$wd0 = [TimeSpan]::Parse($pmc.teamHours.start); $wd1 = [TimeSpan]::Parse($pmc.teamHours.end); $dayMin = ($wd1 - $wd0).TotalMinutes
$holSet = @{}; foreach ($x in @($tc.capacity.holidays)) { $holSet[[string]$x] = $true }
function Is-WorkDay([datetime]$d) { $d.DayOfWeek -ne 'Saturday' -and $d.DayOfWeek -ne 'Sunday' -and -not $holSet[$d.ToString('yyyy-MM-dd')] }
function WorkDays([datetime]$a, [datetime]$b) {
    if ($b -le $a) { return 0.0 }; $m = 0.0
    for ($d = $a.Date; $d -le $b.Date; $d = $d.AddDays(1)) { if (Is-WorkDay $d) { $s = $d + $wd0; $e = $d + $wd1; if ($a -gt $s) { $s = $a }; if ($b -lt $e) { $e = $b }; if ($e -gt $s) { $m += ($e - $s).TotalMinutes } } }
    [math]::Round($m / $dayMin, 2)
}

function Read-Histories($hs) {
    $o = [pscustomobject]@{ sev = New-Object System.Collections.Generic.List[object]; asg = New-Object System.Collections.Generic.List[object] }
    foreach ($g in $hs) {
        $when = To-Ist $g.created
        foreach ($it in @($g.items)) {
            switch ([string]$it.field) {
                'status' { $o.sev.Add([pscustomobject]@{ when = $when; from = [string]$it.fromString; to = [string]$it.toString }) }
                'assignee' { $o.asg.Add([pscustomobject]@{ when = $when; from = $(if ($it.fromString) { [string]$it.fromString } else { 'Unassigned' }); to = $(if ($it.toString) { [string]$it.toString } else { 'Unassigned' }) }) }
            }
        }
    }
    $o
}
function Get-DevName($curOwner, $asg, $doneDate) {
    $sorted = @($asg | Sort-Object when); $owners = New-Object System.Collections.Generic.List[object]
    $first = if ($sorted.Count) { $sorted[0].from } else { $curOwner }
    $owners.Add([pscustomobject]@{ when = [datetime]'2000-01-01'; who = $first }); foreach ($a in $sorted) { $owners.Add([pscustomobject]@{ when = $a.when; who = $a.to }) }
    $cutoff = $doneDate.AddDays(1)
    $cand = @($owners | Where-Object { $_.when -le $cutoff } | Sort-Object when -Descending)
    $pk = $cand | Where-Object { $nonDevTeams -notcontains (Get-TeamOf $_.who) } | Select-Object -First 1
    if ($pk) { return $pk.who }
    $q = $cand | Where-Object { (Get-TeamOf $_.who) -eq 'QA team' } | Select-Object -First 1; if ($q) { return $q.who }
    ''
}

# ---- population ----
$cut = ([datetime]$From).AddDays(-1).ToString('yyyy-MM-dd')
$jql = "project = Z10 AND issuetype in (Story, Task, Bug, Defect) AND status changed to (`"QA Done`", `"QA Done-HotFix`") AFTER `"$cut`" ORDER BY key"
$issues = New-Object System.Collections.Generic.List[object]; $next = $null
do { $b = @{ jql = $jql; fields = @('summary', 'issuetype', 'status', 'components', 'assignee', 'created'); expand = 'changelog'; maxResults = 100 }; if ($next) { $b.nextPageToken = $next }
    $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $issues.Add($i) }; $next = $r.nextPageToken; if ($issues.Count % 500 -lt 100) { Write-Host ("  fetched {0}" -f $issues.Count) } } while ($next -and -not $r.isLast)
Write-Host ("Tickets that reached QA Done since {0}: {1}" -f $From, $issues.Count)

$exclRx = '^(Cannot Reproduce|Duplicate|Obsolete|Rejected)$'
$rows = New-Object System.Collections.Generic.List[object]
$skip = [ordered]@{ 'Rejected, Duplicate, Obsolete or Cannot Reproduce now' = New-Object System.Collections.Generic.List[string]; 'First QA Done before the period' = New-Object System.Collections.Generic.List[string]
    'Never entered Dev In Progress' = New-Object System.Collections.Generic.List[string]; 'Dev In Progress came after QA Done' = New-Object System.Collections.Generic.List[string]; 'Developer is not in Tech Bridge, Tech Rocket or DB Team' = New-Object System.Collections.Generic.List[string] }
$n = 0; $otherTeams = @{}; $otherDevs = @{}
foreach ($i in $issues) {
    $n++; if ($n % 300 -eq 0) { Write-Host ("  tickets {0}/{1}" -f $n, $issues.Count) }
    $f = $i.fields; $key = [string]$i.key; $st = [string]$f.status.name
    if ($st -match $exclRx) { $skip['Rejected, Duplicate, Obsolete or Cannot Reproduce now'].Add($key); continue }
    $hs = @($i.changelog.histories); if ($i.changelog.total -and [int]$i.changelog.total -gt $hs.Count) { $hs = @(Get-FullHistories $key) }
    $ev = Read-Histories $hs
    $qa = @($ev.sev | Where-Object { $_.to -match '^QA Done' } | Sort-Object when | Select-Object -First 1)
    if (-not $qa.Count) { continue }
    $end = $qa[0].when
    if ($end.Date -lt ([datetime]$From).Date) { $skip['First QA Done before the period'].Add($key); continue }
    $ds = @($ev.sev | Where-Object { $_.to -match '^Dev In Progress' } | Sort-Object when | Select-Object -First 1)
    if (-not $ds.Count) { $skip['Never entered Dev In Progress'].Add($key); continue }
    $start = $ds[0].when
    if ($start -ge $end) { $skip['Dev In Progress came after QA Done'].Add($key); continue }
    $own = if ($f.assignee) { [string]$f.assignee.displayName } else { 'Unassigned' }
    $dev = Get-DevName $own $ev.asg $end; $tm = if ($dev) { Get-TeamOf $dev } else { 'Unassigned' }
    if ($MyTeams -notcontains $tm) { $skip['Developer is not in Tech Bridge, Tech Rocket or DB Team'].Add($key); $otherTeams[$tm] = 1 + [int]$otherTeams[$tm]; $dk = "$tm | $dev"; $otherDevs[$dk] = 1 + [int]$otherDevs[$dk]; continue }
    $comps = @(@($f.components) | ForEach-Object { [string]$_.name } | Where-Object { $_ -and $_ -ne 'ZLMC' })
    $rows.Add([ordered]@{ k = $key; sm = ([string]$f.summary).Trim().Substring(0, [Math]::Min(90, ([string]$f.summary).Trim().Length)); ty = [string]$f.issuetype.name; tm = $tm; dv = $dev
            cm = @($comps); s = $start.ToString('yyyy-MM-dd HH:mm'); e = $end.ToString('yyyy-MM-dd HH:mm'); ym = $end.ToString('yyyy-MM'); wd = (WorkDays $start $end); cd = [math]::Round(($end - $start).TotalDays, 2) })
}
$out = [ordered]@{ generated = $now.ToString('s'); today = $today; from = $From; baseUrl = $BaseUrl; hours = "$($pmc.teamHours.start)-$($pmc.teamHours.end)"; hoursPerDay = $dayMin / 60
    jql = $jql; rows = @($rows.ToArray()); skipped = [ordered]@{}; otherTeams = $otherTeams }
foreach ($k in $skip.Keys) { $out.skipped[$k] = @($skip[$k].ToArray()) }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force $OutDir | Out-Null }
[IO.File]::WriteAllText((Join-Path $OutDir ('PmTurnaround_{0}.json' -f $today)), ($out | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
Write-Host ("Measured tickets: {0}" -f $rows.Count)
foreach ($k in $skip.Keys) { Write-Host ("  not measured, {0}: {1}" -f $k, $skip[$k].Count) }
Write-Host ('  developer team of the skipped: ' + (($otherTeams.GetEnumerator() | Sort-Object Value -Descending | ForEach-Object { "$($_.Key)=$($_.Value)" }) -join ', '))
$rows | Group-Object { $_.ym } | Sort-Object Name | ForEach-Object { $w = @($_.Group | ForEach-Object { [double]$_.wd }); Write-Host ("  {0}: {1} tickets, mean {2} working days" -f $_.Name, $_.Count, [math]::Round(($w | Measure-Object -Average).Average, 2)) }
