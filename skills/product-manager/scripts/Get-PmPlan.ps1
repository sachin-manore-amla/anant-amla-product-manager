<#
.SYNOPSIS
    Product Manager data pull (read-only Jira). Builds the ranked work plan for Tech Bridge and Tech Rocket.

.DESCRIPTION
    Per person: every open Z10 ticket (any status except RFT / RFT-HotFix), classified into lanes
    (queue, notready, waiting, blocked, backlog), ranked, with age, time in status, stuck reason, latest
    update (comment + worklog), estimate, readiness and flags. Also: new tickets in the last 24h, unassigned
    new tickets, awaiting-approval stories, blockers, proposed moves.
    Dates (clear-by, at risk) are computed on the page so leave entered there is honoured.
    Output: Documents\TeamUtilizationReports\PmPlan_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
trap { Set-FetchStatus 'Tickets and plan' $false $_.Exception.Message; break }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ignJql = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
. (Join-Path $PSScriptRoot 'PmRank.ps1')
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
    for ($try = 1; ; $try++) {
        try { return Invoke-RestMethod @p }
        catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; if ($code -eq 401) { throw 'Jira 401: check JIRA_EMAIL / JIRA_TOKEN.' }; throw }
    }
}
function Search-Jira([string]$Jql, [string[]]$Fields) {
    $all = New-Object System.Collections.Generic.List[object]; $next = $null
    do { $b = @{ jql = $Jql; fields = $Fields; maxResults = 100 }; if ($next) { $b.nextPageToken = $next }
        $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $all.Add($i) }; $next = $r.nextPageToken
    } while ($next -and -not $r.isLast)
    $all.ToArray()
}
function Get-Paged([string]$Path, [string]$Prop) {
    $all = New-Object System.Collections.Generic.List[object]; $start = 0
    do { $sep = if ($Path -match '\?') { '&' } else { '?' }; $r = Invoke-Jira GET "$Path${sep}startAt=$start&maxResults=100" $null
        $items = @($r.$Prop); foreach ($x in $items) { $all.Add($x) }; $start += $items.Count } while ($items.Count -gt 0 -and $start -lt $r.total)
    $all.ToArray()
}

# ---- time and text helpers ---------------------------------------------------------------
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) {
    if ($null -eq $ts -or $ts -eq '') { return $null }
    if ($ts -is [datetime]) { return [TimeZoneInfo]::ConvertTime([DateTimeOffset]$ts, $tz).DateTime }
    $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'
    [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime
}
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
function Get-Text($node) {
    if ($null -eq $node) { return '' }
    if ($node -is [string]) { return $node }
    $parts = @()
    if ($node.type -eq 'mention') { $parts += [string]$node.attrs.text } elseif ($node.text) { $parts += $node.text }
    foreach ($c in @($node.content)) { if ($c) { $parts += (Get-Text $c) } }
    (($parts -join ' ') -replace '\s+', ' ').Trim()
}
function Clip([string]$s, [int]$n) { if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + ([string][char]0x2026) } else { $s } }
function Days($a, $b) { [math]::Round(([datetime]$b - [datetime]$a).TotalDays, 1) }

# ---- reference data -------------------------------------------------------------------------
$me = Invoke-Jira GET '/rest/api/3/myself' $null
$prio = @(Invoke-Jira GET '/rest/api/3/priority' $null | ForEach-Object { $_ })
$prioIdx = @{}; for ($i = 0; $i -lt $prio.Count; $i++) { $prioIdx[$prio[$i].name] = $i }
$verDate = @{}; foreach ($v in @(Invoke-Jira GET "/rest/api/3/project/$($pm.project)/versions" $null | ForEach-Object { $_ })) { if ($v.releaseDate) { $verDate[$v.name] = $v.releaseDate } }
$members = @($tc.members | Where-Object { @($pm.teams) -contains $_.team -or $_.team -eq 'Both' })
$byAid = @{}; foreach ($m in $members) { $byAid[$m.accountId] = $m }
$archIds = @($members | Where-Object { @($pm.architects) -contains $_.name } | ForEach-Object { $_.accountId })
$podTeam = @{}; foreach ($t in $tc.teams.PSObject.Properties) { if (@($pm.teams) -contains $t.Name) { foreach ($c in @($t.Value.components)) { $podTeam[$c] = $t.Name } } }
$waiting = @($tc.waitingStatuses | Where-Object { @($pm.excludeStatuses) -notcontains $_ })
$activeDev = @($tc.activeDevStatuses)
$dflt = $tc.defaultEstimateHours
$hdrDev = $pm.devCompletionField; $hdrImpact = $pm.impactField
Write-Host "Product Manager plan for $($members.Count) members ($(@($pm.teams) -join ', '))" -ForegroundColor Cyan

$hdrTags = $pm.tagsField
$fields = @('summary', 'status', 'priority', 'components', 'fixVersions', 'labels', 'assignee', 'reporter', 'issuetype', $hdrImpact, $hdrDev, 'timeoriginalestimate', 'timeestimate', 'timespent', 'duedate', 'created', 'updated', 'issuelinks', 'description', 'comment', 'worklog', 'parent') + @($pm.clientField | Where-Object { $_ }) + @($hdrTags | Where-Object { $_ })

# ---- main query --------------------------------------------------------------------------------
$ids = ($members | ForEach-Object { '"' + $_.accountId + '"' }) -join ', '
$excl = (@($pm.excludeStatuses) | ForEach-Object { '"' + $_ + '"' }) -join ', '
$issues = @(Search-Jira "project = $($pm.project)$ignJql AND assignee in ($ids) AND statusCategory != Done AND status not in ($excl) ORDER BY created ASC" $fields)
Write-Host "Open tickets: $($issues.Count)"

function Is-Hotfix($f) {
    if ($f.status.name -match 'hot\s?-?fix') { return $true }
    foreach ($v in @($f.fixVersions)) { if ($v.name -match '^\d+\.\d+\.0\.[1-9]\d*$') { return $true } }
    $false
}

# ---- working-time helpers for the time boxes (team hours 11:00-20:00, Mon-Fri, holidays skipped) ----
$wd0 = [TimeSpan]::Parse($pm.teamHours.start); $wd1 = [TimeSpan]::Parse($pm.teamHours.end)
$holSet = @{}; foreach ($x in @($tc.capacity.holidays)) { $holSet[$x] = $true }
function Is-WorkDay([datetime]$d) { $d.DayOfWeek -ne 'Saturday' -and $d.DayOfWeek -ne 'Sunday' -and -not $holSet[$d.ToString('yyyy-MM-dd')] }
function WorkMin([datetime]$a, [datetime]$b) { if ($b -le $a) { return 0 }; $m = 0.0
    for ($d = $a.Date; $d -le $b.Date; $d = $d.AddDays(1)) { if (Is-WorkDay $d) { $s = $d + $wd0; $e = $d + $wd1; if ($a -gt $s) { $s = $a }; if ($b -lt $e) { $e = $b }; if ($e -gt $s) { $m += ($e - $s).TotalMinutes } } }
    [math]::Round($m) }
$boardFile = Join-Path $PSScriptRoot '..\config\board.json'; $postDev = @{}
if (Test-Path $boardFile) { $bj = [IO.File]::ReadAllText($boardFile, [Text.Encoding]::UTF8) | ConvertFrom-Json; $on = $false
    foreach ($col in @($bj.columns)) { if ($col.name -match '^Available') { $on = $true }; if ($on) { foreach ($s in @($col.statuses)) { $postDev[$s.ToLower()] = $true } } } }
if (-not $postDev.Count) { foreach ($s in @($pm.postDevStatuses)) { $postDev[$s.ToLower()] = $true } }
$tickets = New-Object System.Collections.Generic.List[object]
$n = 0
foreach ($iss in $issues) {
    $n++; Write-Progress -Activity 'Reading tickets' -Status $iss.key -PercentComplete (100 * $n / [math]::Max(1, $issues.Count))
    $f = $iss.fields; $st = $f.status.name; $aid = $f.assignee.accountId
    $isBacklog = @($pm.backlogStatuses) -contains $st
    $comps = @($f.components | ForEach-Object { $_.name })
    $customer = $comps -contains $pm.customerComponent
    $labels = @($f.labels)
    # breaking change: Impact field or a breaking-change label; labels and Tags ignore case, spaces and dashes
    $breaking = Test-BreakingLabel $labels; foreach ($x in @($f.$hdrImpact)) { if ($x.value -match $pm.breakingValuePattern) { $breaking = $true } }
    $must = Test-MustNeeded $labels
    $p1 = $(if ($hdrTags) { Test-Priority1 ([string]$f.$hdrTags) } else { $false })
    $hotfix = Is-Hotfix $f
    $clientName = $(if ($pm.clientField -and $f.($pm.clientField)) { ([string]$f.($pm.clientField).value).Trim() } else { '' }); $clientTier = [string]$pm.clientTiers.default
    foreach ($tn in @('A', 'B', 'C')) { foreach ($cn in @($pm.clientTiers.$tn)) { if ($clientName -and $clientName -ieq [string]$cn) { $clientTier = $tn } } }
    $created = To-Local $f.created
    $vers = @($f.fixVersions | ForEach-Object { $_.name })
    $relDates = @($vers | Where-Object { $verDate[$_] } | ForEach-Object { $verDate[$_] } | Sort-Object)
    $rel = if ($relDates.Count) { $relDates[0] } else { $null }
    $devDate = if ($f.$hdrDev) { [string]$f.$hdrDev } else { $null }

    # estimate (hours)
    $orig = if ($f.timeoriginalestimate) { [double]$f.timeoriginalestimate / 3600 } else { 0 }
    $remF = if ($null -ne $f.timeestimate -and $f.timeestimate -gt 0) { [double]$f.timeestimate / 3600 } else { 0 }
    $spent = if ($f.timespent) { [double]$f.timespent / 3600 } else { 0 }
    $hasEstimate = ($orig -gt 0 -or $remF -gt 0)
    if ($remF -gt 0) { $rem = $remF; $estSrc = 'remaining' }
    elseif ($orig -gt $spent) { $rem = $orig - $spent; $estSrc = 'original minus logged' }
    elseif ($orig -gt 0) { $rem = 2; $estSrc = 'over estimate' }
    else { $d = $dflt.($f.issuetype.name); if (-not $d) { $d = $dflt.default }; $rem = [double]$d - [math]::Min($spent, [double]$d - 1); $estSrc = 'default' }

    $row = [ordered]@{
        key = $iss.key; summary = $f.summary; url = "$BaseUrl/browse/$($iss.key)"; type = $f.issuetype.name
        assignee = $f.assignee.displayName; assigneeId = $aid; status = $st
        priority = if ($f.priority) { $f.priority.name } else { '' }; priorityIdx = if ($f.priority -and $prioIdx.ContainsKey($f.priority.name)) { $prioIdx[$f.priority.name] } else { 99 }
        components = $comps; client = $clientName; clientTier = $clientTier; customer = $customer; breaking = $breaking; mustNeeded = $must; p1 = $p1; hotfix = $hotfix
        labels = $labels; versions = $vers; releaseDate = $rel; devCompletion = $devDate; dueDate = $f.duedate
        created = $created.ToString('s'); ageDays = Days $created $now
        estimateHours = [math]::Round($orig, 1); remainingHours = [math]::Round($rem, 1); loggedHours = [math]::Round($spent, 1); estimateSource = $estSrc
    }
    $row.parentKey = if ($f.parent) { $f.parent.key } else { $null }; $row.parentType = if ($f.parent) { $f.parent.fields.issuetype.name } else { $null }
    Add-RuleKey $row $pm
    $row.lane = 'backlog'; $row.missing = @(); $row.flags = @(); $row.stuckReason = $null; $row.waitingOn = $null
    $row.daysInStatus = $null; $row.lastComment = $null; $row.lastWorklog = $null; $row.blockers = @(); $row.started = $false

    # blockers from issue links ("is blocked by" and not done)
    $blk = @()
    foreach ($l in @($f.issuelinks)) {
        if ($l.inwardIssue -and ($l.type.inward -match 'blocked by') -and $l.inwardIssue.fields.status.statusCategory.key -ne 'done') {
            $blk += [pscustomobject]@{ key = $l.inwardIssue.key; summary = Clip $l.inwardIssue.fields.summary 80; status = $l.inwardIssue.fields.status.name }
        }
    }
    $row.blockers = $blk

    if ($isBacklog) { $row.lane = 'backlog'; $tickets.Add([pscustomobject]$row); continue }

    # detail: status history, comments, worklogs
    $hist = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values')
    $since = $created
    foreach ($h in $hist) { foreach ($it in $h.items) { if ($it.field -eq 'status' -and $it.toString -eq $st) { $since = To-Local $h.created } } }
    $row.daysInStatus = Days $since $now
    $row.statusSince = $since.ToString('s')
    # first entry to Analysis (the bug clock starts there) and On Hold pauses
    $anStart = $null; $holdStart = $null; $holds = New-Object System.Collections.Generic.List[object]
    foreach ($h in ($hist | Sort-Object { [datetime]$_.created })) { foreach ($it in $h.items) { if ($it.field -ne 'status') { continue }
        $at = To-Local $h.created
        # the bug clock starts when it enters Analysis, restarts after it goes back before Analysis, and ends at Available For QA or later
        $toS = [string]$it.toString
        if (@($pm.preDevStatuses) -contains $toS -or $postDev.ContainsKey($toS.ToLower())) { $anStart = $null }
        if ($toS -ieq 'Analysis' -and -not $anStart) { $anStart = $at }
        if (@($pm.clockPauseStatuses) -contains $it.toString) { $holdStart = $at }
        elseif ($holdStart -and @($pm.clockPauseStatuses) -contains $it.fromString) { $holds.Add(@($holdStart.ToString('s'), $at.ToString('s'))); $holdStart = $null } } }
    if ($holdStart) { $holds.Add(@($holdStart.ToString('s'), $now.ToString('s'))) }
    $row.analysisStart = if ($anStart) { $anStart.ToString('s') } else { $null }
    $row.holds = @($holds.ToArray())
    $boxes = @()
    if ($st -ieq 'Analysis') { $e = WorkMin $since $now; $boxes += [ordered]@{ kind = 'analysis'; label = 'Analysis'; limit = [int]$pm.boxMinutes.analysis; since = $since.ToString('s'); elapsed = $e; breach = ($e -gt [int]$pm.boxMinutes.analysis) } }
    elseif ($st -match '^Code Review(-HotFix)?$') { $e = WorkMin $since $now; $boxes += [ordered]@{ kind = 'review'; label = 'Code review'; limit = [int]$pm.boxMinutes.review; since = $since.ToString('s'); elapsed = $e; breach = ($e -gt [int]$pm.boxMinutes.review) } }
    if (@($pm.bugIssueTypes) -contains $f.issuetype.name -and $anStart -and -not $postDev.ContainsKey($st.ToLower())) {
        $e = WorkMin $anStart $now; foreach ($hp in $holds) { $a2 = [datetime]$hp[0]; $b2 = [datetime]$hp[1]; if ($a2 -lt $anStart) { $a2 = $anStart }; $e -= (WorkMin $a2 $b2) }
        $boxes += [ordered]@{ kind = 'bug'; label = 'Bug to QA'; limit = [int]$pm.boxMinutes.bug; since = $anStart.ToString('s'); elapsed = [math]::Max(0, $e); breach = ($e -gt [int]$pm.boxMinutes.bug) } }
    $roleOk = $byAid.ContainsKey($aid) -and ($byAid[$aid].role -match $pm.boxRoles)
    if (-not $roleOk) { $boxes = @() }
    $row.boxes = @($boxes)
    $cms = @($f.comment.comments); if ($f.comment.total -gt $cms.Count) { $cms = @(Get-Paged "/rest/api/3/issue/$($iss.key)/comment?orderBy=created" 'comments') }
    $wls = @($f.worklog.worklogs); if ($f.worklog.total -gt $wls.Count) { $wls = @(Get-Paged "/rest/api/3/issue/$($iss.key)/worklog" 'worklogs') }
    $lastC = @($cms | Where-Object { $_.author.accountType -ne 'app' -and $_.author.displayName -notmatch 'Automation' } | Sort-Object { [datetime]$_.created } | Select-Object -Last 1)
    $lastW = @($wls | Sort-Object { [datetime]$_.started } | Select-Object -Last 1)
    if ($lastC.Count) { $row.lastComment = [ordered]@{ who = $lastC[0].author.displayName; at = (To-Local $lastC[0].created).ToString('s'); text = Clip (Get-Text $lastC[0].body) 200 } }
    if ($lastW.Count) { $row.lastWorklog = [ordered]@{ who = $lastW[0].author.displayName; at = (To-Local $lastW[0].started).ToString('s'); hours = [math]::Round([double]$lastW[0].timeSpentSeconds / 3600, 1); text = Clip (Get-Text $lastW[0].comment) 120 } }
    $row.blockedNote = $null
    if ($lastC.Count -and ((Get-Text $lastC[0].body) -match '^\s*Blocked\s*:')) { $row.blockedNote = [ordered]@{ who = $lastC[0].author.displayName; at = (To-Local $lastC[0].created).ToString('s'); text = Clip (Get-Text $lastC[0].body) 220 } }
    $archNote = @($cms | Where-Object { $archIds -contains $_.author.accountId })
    $row.architectNote = ($archNote.Count -gt 0)
    $row.hasDescription = [bool]$f.description

    # lane
    $isWaiting = $waiting -contains $st
    $isBlockedStatus = @($pm.blockedStatuses) -contains $st
    $started = ($activeDev -contains $st) -or ($isWaiting) -or ($spent -gt 0 -and @($pm.notStartedStatuses) -notcontains $st)
    $row.started = [bool]$started
    if ($isBlockedStatus -or $blk.Count) { $row.lane = 'blocked' }
    elseif ($isWaiting) { $row.lane = 'waiting' }
    else {
        $miss = @()
        if (-not $f.description) { $miss += 'Description' }
        if (-not $hasEstimate) { $miss += 'Estimate' }
        if ($archIds.Count -and -not $archNote.Count) { $miss += 'Architect approach comment' }
        $row.missing = $miss
        $row.lane = if (-not $started -and $miss.Count) { 'notready' } else { 'queue' }
    }

    # stuck: more than stuckDays in the same status; dev statuses are fine when work was logged in the last day
    $recentW = @($wls | Where-Object { (To-Local $_.started) -ge $now.AddDays(-1) })
    if ($row.daysInStatus -gt $pm.stuckDays -and ($row.lane -in 'queue', 'waiting', 'blocked')) {
        if ($isBlockedStatus) { $row.stuckReason = "On hold in $st"; $row.waitingOn = 'Unblock needed' }
        elseif ($blk.Count) { $row.stuckReason = "Blocked by $($blk[0].key)"; $row.waitingOn = $blk[0].key }
        elseif ($isWaiting) { $row.stuckReason = "Waiting in $st"; $row.waitingOn = if ($st -match 'QA|Test|Stage') { 'QA' } elseif ($st -match 'Review') { 'Reviewer' } else { 'Next stage' } }
        elseif (-not $recentW.Count -and $row.lane -eq 'queue' -and $started) { $row.stuckReason = "No work logged, still in $st"; $row.waitingOn = $f.assignee.displayName }
    }
    # worked but not logged and status not changed
    $recentOwnComment = @($cms | Where-Object { $_.author.accountId -eq $aid -and (To-Local $_.created) -ge $now.AddDays(-$pm.workedNotLoggedDays) })
    $ownW = @($wls | Where-Object { $_.author.accountId -eq $aid -and (To-Local $_.started) -ge $now.AddDays(-$pm.workedNotLoggedDays) })
    if ($row.lane -eq 'queue' -and $recentOwnComment.Count -and -not $ownW.Count -and $row.daysInStatus -ge $pm.workedNotLoggedDays) { $row.flags += 'Worked on, not logged, status unchanged' }
    if ($row.lane -eq 'queue' -and -not $hasEstimate) { $row.flags += 'No estimate (default used)' }
    if ($row.lane -eq 'queue' -and $row.missing.Count -and $started) { $row.flags += ('Missing: ' + ($row.missing -join ', ')) }
    if (-not $rel -and $vers.Count -and -not $devDate) { $row.flags += 'No release or dev completion date' }
    $tickets.Add([pscustomobject]$row)
}
Write-Progress -Activity 'Reading tickets' -Completed

# ---- rank per person --------------------------------------------------------------------------
$people = New-Object System.Collections.Generic.List[object]
foreach ($m in $members) {
    $mine = @($tickets.ToArray() | Where-Object { $_.assigneeId -eq $m.accountId })
    $queue = Sort-ByRule ($mine | Where-Object lane -eq 'queue')
    $r = 0; foreach ($t in $queue) { $r++; $t | Add-Member -NotePropertyName rank -NotePropertyValue $r -Force }
    $hours = [math]::Round(($queue | Measure-Object remainingHours -Sum).Sum, 1)
    $switch = $null
    $top = if ($queue.Count) { $queue[0] } else { $null }
    $inProg = @($queue | Where-Object { $_.started -and -not $_.hotfix -and $_.lane -eq 'queue' -and $_.status -in $activeDev } | Select-Object -First 1)
    if ($top -and $top.hotfix -and $inProg.Count) { $switch = [ordered]@{ hotfix = $top.key; hotfixSummary = $top.summary; current = $inProg[0].key; currentSummary = $inProg[0].summary } }
    $people.Add([pscustomobject][ordered]@{
        name = $m.name; accountId = $m.accountId; team = $m.team; role = $m.role; focus = $m.focus; scheduled = ($m.role -notmatch 'BA')
        queueHours = $hours; open = $mine.Count; queue = $queue.Count
        notready = @($mine | Where-Object lane -eq 'notready').Count; blocked = @($mine | Where-Object lane -eq 'blocked').Count
        waiting = @($mine | Where-Object lane -eq 'waiting').Count; backlog = @($mine | Where-Object lane -eq 'backlog').Count
        stuck = @($mine | Where-Object { $_.stuckReason }).Count; hotfixes = @($queue | Where-Object hotfix).Count
        switchSuggestion = $switch; tickets = @($mine | Sort-Object @{ e = { switch ($_.lane) { 'queue' { 0 } 'notready' { 1 } 'blocked' { 2 } 'waiting' { 3 } default { 4 } } } }, @{ e = { if ($_.rank) { $_.rank } else { 999 } } }, created)
    })
}

# global rank across everyone, same rule (used by the manager page)
$g = 0; foreach ($t in (Sort-ByRule ($people | ForEach-Object { $_.tickets } | Where-Object { $_.lane -eq 'queue' }))) { $g++; $t | Add-Member -NotePropertyName grank -NotePropertyValue $g -Force }

# ---- new tickets (24h), unassigned, awaiting approval, blockers, moves ----------------------------------
$newH = [int]$pm.newTicketHours
$allIds = $ids + ', "' + $me.accountId + '"'
$newIssues = @(Search-Jira "project = $($pm.project)$ignJql AND assignee in ($allIds) AND (created >= -${newH}h OR assignee changed AFTER -${newH}h) ORDER BY created DESC" @('summary', 'status', 'priority', 'components', 'assignee', 'reporter', 'issuetype', 'created', 'timeoriginalestimate', 'description', 'fixVersions'))
$newList = foreach ($iss in $newIssues) {
    $f = $iss.fields; $by = ''
    $h2 = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values')
    foreach ($h in $h2) { foreach ($it in $h.items) { if ($it.field -eq 'assignee') { $by = $h.author.displayName } } }
    if (-not $by -and $f.reporter) { $by = $f.reporter.displayName }
    $comps = @($f.components | ForEach-Object { $_.name })
    $land = $null; $p = $people | Where-Object { $_.accountId -eq $f.assignee.accountId }
    if ($p) { $t = @($p.tickets | Where-Object { $_.key -eq $iss.key }); if ($t.Count) { $land = if ($t[0].rank) { "ranked #$($t[0].rank)" } else { "lane: $($t[0].lane)" } } }
    $miss = @(); if (-not $f.description) { $miss += 'Description' }; if (-not $f.timeoriginalestimate) { $miss += 'Estimate' }
    [ordered]@{ key = $iss.key; summary = $f.summary; url = "$BaseUrl/browse/$($iss.key)"; assignee = $f.assignee.displayName; toMe = ($f.assignee.accountId -eq $me.accountId)
        assignedBy = $by; created = (To-Local $f.created).ToString('s'); status = $f.status.name; priority = if ($f.priority) { $f.priority.name } else { '' }
        customer = ($comps -contains $pm.customerComponent); hotfix = (Is-Hotfix $f); components = $comps; landsAt = $land; missing = $miss }
}
$podJql = (@($podTeam.Keys) + $pm.customerComponent | ForEach-Object { '"' + $_ + '"' }) -join ', '
$unIssues = @(Search-Jira "project = $($pm.project)$ignJql AND assignee is EMPTY AND statusCategory != Done AND created >= -${newH}h AND component in ($podJql) ORDER BY created DESC" @('summary', 'status', 'priority', 'components', 'issuetype', 'created', 'timeoriginalestimate'))
$unList = foreach ($iss in $unIssues) {
    $f = $iss.fields; $comps = @($f.components | ForEach-Object { $_.name })
    $teams = @($comps | Where-Object { $podTeam.ContainsKey($_) } | ForEach-Object { $podTeam[$_] } | Select-Object -Unique)
    $cands = @($people | Where-Object { $_.team -in $teams -and $_.role -notmatch 'BA|Architect' } | Sort-Object queueHours)
    [ordered]@{ key = $iss.key; summary = $f.summary; url = "$BaseUrl/browse/$($iss.key)"; created = (To-Local $f.created).ToString('s'); priority = if ($f.priority) { $f.priority.name } else { '' }
        customer = ($comps -contains $pm.customerComponent); components = $comps; suggest = if ($cands.Count) { $cands[0].name } else { $null } }
}
$apLabel = $pm.approvalLabel
$awIssues = @(Search-Jira "project = $($pm.project)$ignJql AND assignee in ($ids) AND issuetype in (Story, Epic) AND statusCategory != Done AND status in (Backlog, Open, `"To Do`", Analysis, Feedback) AND (labels is EMPTY OR labels != `"$apLabel`") AND updated >= -30d ORDER BY priority DESC, updated DESC" @('summary', 'status', 'priority', 'assignee', 'components', 'labels'))
$awList = @($awIssues | Where-Object { @($_.fields.labels) -notcontains $apLabel } | Select-Object -First 20 | ForEach-Object {
    [ordered]@{ key = $_.key; summary = $_.fields.summary; url = "$BaseUrl/browse/$($_.key)"; assignee = $_.fields.assignee.displayName; status = $_.fields.status.name; priority = if ($_.fields.priority) { $_.fields.priority.name } else { '' } } })

# blockers that hold the most tickets
$bmap = @{}
foreach ($t in $tickets.ToArray()) { foreach ($b in @($t.blockers)) { if (-not $bmap.ContainsKey($b.key)) { $bmap[$b.key] = [ordered]@{ key = $b.key; summary = $b.summary; status = $b.status; url = "$BaseUrl/browse/$($b.key)"; holds = @(); people = @() } }
        $bmap[$b.key].holds += $t.key; if ($t.assignee -and $bmap[$b.key].people -notcontains $t.assignee) { $bmap[$b.key].people += $t.assignee } } }
$blockers = @($bmap.Values | Sort-Object @{ e = { @($_.people).Count } }, @{ e = { @($_.holds).Count } } -Descending | Select-Object -First 8)

# proposed moves: within a team, from the heaviest queue to the lightest
$moves = New-Object System.Collections.Generic.List[object]
foreach ($tm in @($pm.teams)) {
    $tp = @($people | Where-Object { $_.team -eq $tm -and $_.role -notmatch 'BA|Architect' })
    if ($tp.Count -lt 2) { continue }
    $heavy = @($tp | Sort-Object queueHours -Descending | Select-Object -First 1)[0]
    $light = @($tp | Sort-Object queueHours | Select-Object -First 1)[0]
    $gap = ($heavy.queueHours - $light.queueHours) / $pm.hoursPerDay
    if ($gap -lt $pm.moveGapDays) { continue }
    $cand = @($heavy.tickets | Where-Object { $_.lane -eq 'queue' -and -not $_.started -and -not $_.hotfix -and -not $_.customer } | Sort-Object rank -Descending | Select-Object -First 1)
    if (-not $cand.Count) { $cand = @($heavy.tickets | Where-Object { $_.lane -eq 'queue' -and -not $_.started -and -not $_.hotfix } | Sort-Object rank -Descending | Select-Object -First 1) }
    if (-not $cand.Count) { continue }
    $c = $cand[0]
    $moves.Add([ordered]@{ key = $c.key; summary = $c.summary; url = $c.url; from = $heavy.name; to = $light.name; team = $tm; remainingHours = $c.remainingHours
            reason = ("{0} carries {1} working days of queue, {2} carries {3}. Same team, not started." -f $heavy.name, [math]::Round($heavy.queueHours / $pm.hoursPerDay, 1), $light.name, [math]::Round($light.queueHours / $pm.hoursPerDay, 1)) })
}
$moveArr = @($moves.ToArray() | Select-Object -First $pm.maxMoves)

# data health
$qAll = @($tickets.ToArray() | Where-Object { $_.lane -in 'queue', 'notready', 'blocked', 'waiting' })
$health = [ordered]@{ activeTickets = $qAll.Count; noEstimate = @($qAll | Where-Object { $_.estimateHours -le 0 -and $_.estimateSource -eq 'default' }).Count
    noDescription = @($qAll | Where-Object { -not $_.hasDescription }).Count; noArchitectNote = @($qAll | Where-Object { -not $_.architectNote }).Count
    noDates = @($qAll | Where-Object { -not $_.releaseDate -and -not $_.devCompletion -and -not $_.dueDate }).Count }

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$out = Join-Path $OutDir ("PmPlan_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{
    generated = $now.ToString('s'); me = $me.displayName; baseUrl = $BaseUrl; project = $pm.project
    config = [ordered]@{ hoursPerDay = $pm.hoursPerDay; holidays = @($tc.capacity.holidays); workDays = @($tc.capacity.workDays); stuckDays = $pm.stuckDays; newTicketHours = $newH; architects = @($pm.architects); customerComponent = $pm.customerComponent; approvalLabel = $apLabel }
    people = @($people.ToArray()); newTickets = @($newList); unassigned = @($unList); awaitingApproval = $awList; blockers = $blockers; moves = $moveArr; health = $health
} | ConvertTo-Json -Depth 10 | Out-File $out -Encoding utf8

Write-Host ("People {0} | active tickets {1} | new 24h {2} | unassigned {3} | awaiting approval {4} | moves {5}" -f $people.Count, $qAll.Count, @($newList).Count, @($unList).Count, @($awList).Count, $moveArr.Count)
Write-Host "File: $out"
try { & (Join-Path $PSScriptRoot 'Get-PmStand.ps1') | Out-Null } catch { }
try { & (Join-Path $PSScriptRoot 'Get-PmLeave.ps1') | Out-Null } catch { }
Set-FetchStatus 'Tickets and plan' $true
