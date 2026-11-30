<#
.SYNOPSIS
    Assignment recommendations for the tickets in Amruta's own Backlog (read-only Jira; nothing is changed).

.DESCRIPTION
    Scope: Z10 tickets assigned to the token owner, status in config assignStatuses (Backlog), in an unreleased numbered fixVersion
    (hotfix, sprint or GA release).
    Order: the priority rule in PmRank.ps1 (hotfix release first, then must needed or breaking change, then bugs against a
    story or task, then other bugs, then the rest; Jira priority and newest first inside each tier).
    For every ticket and every eligible person (developers and tech leads of the team that owns the component, not over
    assignMaxQueueDays of queue) the ticket is inserted into that person's ranked queue by the same rule. The recommendation is the
    person for whom it finishes soonest; ties go to the person it displaces least. Tickets are placed in rule order and each
    placement is added to that person's queue, so the same person is not handed everything.
    Needs PmPlan_<date>.json (run Get-PmPlan.ps1 first) and config\leave.json.
    Output: Documents\TeamUtilizationReports\PmAssign_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$LeavePath = (Join-Path $PSScriptRoot '..\config\leave.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ignJql = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
. (Join-Path $PSScriptRoot 'PmRank.ps1')

function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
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
function Clip([string]$s, [int]$n) { if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + ([string][char]0x2026) } else { $s } }

# ---- inputs -------------------------------------------------------------------------------
$planFile = Get-ChildItem $OutDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $planFile) { throw 'No PmPlan_*.json found. Run Get-PmPlan.ps1 first.' }
$plan = [IO.File]::ReadAllText($planFile.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$leave = @(); if (Test-Path $LeavePath) { $leave = @([IO.File]::ReadAllText($LeavePath, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) }
$today = ([datetime]$plan.generated).Date; $H = [double]$plan.config.hoursPerDay
$hol = @{}; foreach ($x in @($plan.config.holidays)) { $hol[$x] = $true }
$leaveSet = @{}
foreach ($l in $leave) { if (-not $leaveSet.ContainsKey($l.person)) { $leaveSet[$l.person] = @{} }; for ($d = [datetime]$l.from; $d -le [datetime]$(if ($l.to) { $l.to } else { $l.from }); $d = $d.AddDays(1)) { $leaveSet[$l.person][$d.ToString('yyyy-MM-dd')] = $true } }
function Is-Work([datetime]$d, $ls) { $d.DayOfWeek -ne 'Saturday' -and $d.DayOfWeek -ne 'Sunday' -and -not $hol[$d.ToString('yyyy-MM-dd')] -and -not ($ls -and $ls[$d.ToString('yyyy-MM-dd')]) }
function Get-Finishes($hours, $ls) {
    $d = $today; $cap = $H; $res = New-Object System.Collections.Generic.List[datetime]
    foreach ($h in $hours) { $need = [math]::Max([double]$h, 0.5)
        while ($need -gt 1e-6) { if ($cap -le 1e-6) { $d = $d.AddDays(1); $cap = $H }; while (-not (Is-Work $d $ls)) { $d = $d.AddDays(1); $cap = $H }; $u = [math]::Min($cap, $need); $need -= $u; $cap -= $u }
        $res.Add($d) }
    $res.ToArray()
}

# ---- people, teams, simulated queues ----------------------------------------------------------
$podTeam = @{}; foreach ($t in $tc.teams.PSObject.Properties) { if (@($pm.teams) -contains $t.Name) { foreach ($c in @($t.Value.components)) { $podTeam[$c] = $t.Name } } }
$activeDev = @($tc.activeDevStatuses)
$people = @($plan.people | Where-Object { $_.role -match $pm.assignCandidateRoles -and $_.role -notmatch $pm.assignExcludeRoles -and $_.scheduled })
$sim = @{}
foreach ($p in $people) {
    $q = @($p.tickets | Where-Object { $_.lane -eq 'queue' } | Sort-Object { if ($_.rank) { $_.rank } else { 999 } })
    $sim[$p.name] = New-Object System.Collections.ArrayList
    foreach ($t in $q) { [void]$sim[$p.name].Add($t) }
}
$archIds = @($tc.members | Where-Object { @($pm.architects) -contains $_.name } | ForEach-Object { $_.accountId })
$dflt = $tc.defaultEstimateHours

# ---- tickets to place ------------------------------------------------------------------------------
$vers = @(Invoke-Jira GET "/rest/api/3/project/$($pm.project)/versions" $null | ForEach-Object { $_ })
$vnames = @($vers | Where-Object { -not $_.released -and $_.name -match '^\d+\.\d+\.\d+\.\d+$' } | ForEach-Object { '"' + $_.name + '"' })
$statusList = (@($pm.assignStatuses) | ForEach-Object { '"' + $_ + '"' }) -join ', '
$prio = @(Invoke-Jira GET '/rest/api/3/priority' $null | ForEach-Object { $_ }); $prioIdx = @{}; for ($i = 0; $i -lt $prio.Count; $i++) { $prioIdx[$prio[$i].name] = $i }
$fields = @('summary', 'status', 'priority', 'components', 'fixVersions', 'labels', 'issuetype', 'parent', 'created', $pm.impactField, 'timeoriginalestimate', 'timeestimate', 'description', 'comment') + @($pm.tagsField | Where-Object { $_ })
# New development (Story, Task, Sub-task) is recommended only once it is in Ready for Dev; defects can be recommended from Backlog too
$newDev = @($pm.newDevTypes); $newDevReady = if ($pm.newDevReadyStatus) { [string]$pm.newDevReadyStatus } else { 'Ready for Dev' }; $waitReady = New-Object System.Collections.Generic.List[string]
Write-Host "Reading Backlog tickets assigned to the token owner in $($vnames.Count) unreleased versions..." -ForegroundColor Cyan
$issues = @(Search-Jira "project = $($pm.project)$ignJql AND assignee = currentUser() AND status in ($statusList) AND fixVersion in ($($vnames -join ', ')) ORDER BY created DESC" $fields)
Write-Host "Tickets: $($issues.Count)"
$cands = New-Object System.Collections.Generic.List[object]
# a component lead is only recommended tickets in the components they lead (Amruta, 11 Nov: Rohan leads PIM and Customization Framework, not Accounts & Users)
$leadComps = @{}; foreach ($lp in $pm.componentLeads.PSObject.Properties) { $ln = [string]$lp.Value; if (-not $leadComps.ContainsKey($ln)) { $leadComps[$ln] = @() }; $leadComps[$ln] += [string]$lp.Name }
foreach ($iss in $issues) {
    $f = $iss.fields
    if ($newDev -contains $f.issuetype.name -and [string]$f.status.name -ne $newDevReady) { $waitReady.Add($iss.key); continue }
    $comps = @($f.components | ForEach-Object { $_.name })
    $breaking = Test-BreakingLabel @($f.labels); foreach ($x in @($f.($pm.impactField))) { if ($x.value -match $pm.breakingValuePattern) { $breaking = $true } }
    $vn = @($f.fixVersions | ForEach-Object { $_.name })
    $hot = [bool]@($vn | Where-Object { $_ -match '^\d+\.\d+\.0\.[1-9]\d*$' }).Count
    $orig = if ($f.timeoriginalestimate) { [double]$f.timeoriginalestimate / 3600 } else { 0 }
    $remF = if ($f.timeestimate) { [double]$f.timeestimate / 3600 } else { 0 }
    $hasEst = ($orig -gt 0 -or $remF -gt 0)
    $hrs = if ($remF -gt 0) { $remF } elseif ($orig -gt 0) { $orig } else { $d = $dflt.($f.issuetype.name); if (-not $d) { $d = $dflt.default }; [double]$d }
    $archNote = @($f.comment.comments | Where-Object { $archIds -contains $_.author.accountId }).Count -gt 0
    $miss = @(); if (-not $f.description) { $miss += 'Description' }; if ($archIds.Count -and -not $archNote) { $miss += 'Architect approach comment' }
    $row = [ordered]@{
        key = $iss.key; summary = $f.summary; url = "$BaseUrl/browse/$($iss.key)"; type = $f.issuetype.name
        parentKey = if ($f.parent) { $f.parent.key } else { $null }; parentType = if ($f.parent) { $f.parent.fields.issuetype.name } else { $null }
        priority = if ($f.priority) { $f.priority.name } else { '' }; priorityIdx = if ($f.priority -and $prioIdx.ContainsKey($f.priority.name)) { $prioIdx[$f.priority.name] } else { 99 }
        components = $comps; customer = ($comps -contains $pm.customerComponent); breaking = $breaking; mustNeeded = (Test-MustNeeded @($f.labels)); p1 = $(if ($pm.tagsField) { Test-Priority1 ([string]$f.($pm.tagsField)) } else { $false }); hotfix = $hot; status = [string]$f.status.name
        versions = $vn; created = ([DateTimeOffset]::Parse(($f.created -replace '([+-]\d\d)(\d\d)$', '$1:$2'))).DateTime.ToString('s')
        remainingHours = [math]::Round($hrs, 1); estimateKnown = $hasEst; missing = $miss
    }
    Add-RuleKey $row $pm
    $cands.Add([pscustomobject]$row)
}
$ordered = Sort-ByRule $cands.ToArray()
# Medium and Low stay parked (hotfix tickets are never parked); the rest is placed
$parkedList = @($ordered | Where-Object { $_.priority -match '^(Medium|Low|Lowest)$' -and -not $_.hotfix })
$ordered = @($ordered | Where-Object { -not ($_.priority -match '^(Medium|Low|Lowest)$' -and -not $_.hotfix) })
$targetDays = if ($pm.assignTargetDays) { [double]$pm.assignTargetDays } else { 3 }
$baseH = @{}; $baseQ = @{}
foreach ($p in $people) { $baseH[$p.name] = [double](($sim[$p.name] | Measure-Object remainingHours -Sum).Sum)
    $baseQ[$p.name] = @($sim[$p.name] | Select-Object -First 6 | ForEach-Object { [ordered]@{ key = $_.key; summary = (Clip ([string]$_.summary) 70); hours = [double]$_.remainingHours; status = $_.status } }) }

# ---- place each ticket ------------------------------------------------------------------------------
$out = New-Object System.Collections.Generic.List[object]; $id = 0
foreach ($t in $ordered) {
    $id++
    $teams = @($t.components | Where-Object { $podTeam.ContainsKey($_) } | ForEach-Object { $podTeam[$_] } | Select-Object -Unique)
    $primary = @($t.components | Where-Object { $_ -like 'POD_*' } | Select-Object -First 1)
    $primary = if ($primary.Count) { $primary[0] } elseif ($t.components.Count) { $t.components[0] } else { '(no component)' }
    $entry = [ordered]@{ id = $id; key = $t.key; summary = $t.summary; url = $t.url; component = $primary; components = $t.components; team = ($teams -join ' / ')
        versions = $t.versions; status = $t.status; p1 = $t.p1; type = $t.type; priority = $t.priority; rule = $t.rule; ruleTier = $t.ruleTier; hotfix = $t.hotfix; customer = $t.customer; breaking = $t.breaking; mustNeeded = $t.mustNeeded
        parentType = $t.parentType; created = $t.created; hours = $t.remainingHours; estimateKnown = $t.estimateKnown; missing = $t.missing; rec = $null; alts = @(); note = $null }
    if (-not $teams.Count) { $entry.note = "No team in the roster owns $($t.components -join ', ')."; $out.Add($entry); continue }
    $rows = @()
    $eligible = @(); foreach ($cp in $people) { if ($teams -notcontains $cp.team) { continue }; $led = @($leadComps[$cp.name] | Where-Object { $_ }); if ($led.Count -and -not (@($t.components | Where-Object { $led -contains $_ }).Count)) { continue }; $eligible += $cp }
    foreach ($p in $eligible) {
        $q = $sim[$p.name]; $ls = $leaveSet[$p.name]
        $pos = 0; foreach ($x in $q) { if ((Compare-Rule $x $t) -le 0) { $pos++ } else { break } }
        $hours = @(); for ($i = 0; $i -lt $q.Count; $i++) { if ($i -eq $pos) { $hours += $t.remainingHours }; $hours += [double]$q[$i].remainingHours }
        if ($pos -ge $q.Count) { $hours += $t.remainingHours }
        $fin = Get-Finishes $hours $ls
        $totalH = ($q | Measure-Object remainingHours -Sum).Sum; if (-not $totalH) { $totalH = 0 }
        $after = @(); for ($i = $pos; $i -lt $q.Count; $i++) { $after += $q[$i] }
        $dispH = ($after | Measure-Object remainingHours -Sum).Sum; if (-not $dispH) { $dispH = 0 }
        $intr = @($after | Where-Object { $_.started -and $activeDev -contains $_.status } | Select-Object -First 1)
        $rows += [pscustomobject]@{ person = $p.name; role = $p.role; pos = $pos; of = $q.Count + 1; finish = $fin[$pos].ToString('yyyy-MM-dd'); displaced = $after.Count; displacedHours = [double]$dispH
            displacedKeys = @($after | Select-Object -First 3 | ForEach-Object { $_.key }); interrupts = $(if ($intr.Count) { $intr[0].key } else { $null }); interruptsSummary = $(if ($intr.Count) { Clip $intr[0].summary 70 } else { $null })
            queueDays = [math]::Round($totalH / $H, 1); overCap = (($totalH / $H) -gt [double]$pm.assignMaxQueueDays); onLeaveToday = [bool]($ls -and $ls[$today.ToString('yyyy-MM-dd')]) }
    }
    if (-not $rows.Count) { $entry.note = "No developer or tech lead in $($teams -join ' / ') to recommend."; $out.Add($entry); continue }
    $rank = @($rows | Sort-Object @{ e = { $_.overCap } }, @{ e = { $_.finish } }, @{ e = { $_.displacedHours } }, @{ e = { $_.queueDays } }, person)
    $best = $rank[0]
    $entry.rec = $best
    $entry.alts = @($rank | Select-Object -Skip 1 -First 3)
    if ($best.overCap) { $entry.note = "Everyone eligible has more than $($pm.assignMaxQueueDays) working days queued; this is the least loaded." }
    # commit the placement so later tickets see this person's longer queue
    $obj = [pscustomobject]@{ key = $t.key; summary = $t.summary; remainingHours = $t.remainingHours; started = $false; status = 'Backlog'; ruleGroup = $t.ruleGroup; ruleTier = $t.ruleTier; ruleFlags = $t.ruleFlags; ruleKind = $t.ruleKind; priorityIdx = $t.priorityIdx; customer = $t.customer; createdTicks = $t.createdTicks }
    $sim[$best.person].Insert($best.pos, $obj)
    $out.Add($entry)
}

$pplOut = New-Object System.Collections.Generic.List[object]
foreach ($p in $people) {
    $base = [double]$baseH[$p.name]; $gap = [math]::Max(0, $targetDays * $H - $base); $rd = [math]::Round($base / $H, 1)
    $mine = @($out | Where-Object { $_.rec -and $_.rec.person -eq $p.name })
    $acc = 0.0; $readyIds = @(); foreach ($e in $mine) { if (@($e.missing).Count -eq 0 -and $acc -lt $gap) { $readyIds += $e.id; $acc += [double]$e.hours } }
    $acc2 = $acc; $almost = @(); foreach ($e in $mine) { if (@($e.missing).Count -gt 0 -and $acc2 -lt $gap) { $almost += $e.id; $acc2 += [double]$e.hours } }
    $ls = $leaveSet[$p.name]
    $pplOut.Add([ordered]@{ name = $p.name; role = $p.role; team = $p.team; readyHours = [math]::Round($base, 1); readyDays = $rd; gapHours = [math]::Round($gap, 1)
        status = $(if ($rd -lt 1) { 'red' } elseif ($rd -lt $targetDays) { 'amber' } else { 'green' }); onLeaveToday = [bool]($ls -and $ls[$today.ToString('yyyy-MM-dd')])
        queue = @($baseQ[$p.name]); ready = @($readyIds); almost = @($almost) }) }
$byComp = @($out | Group-Object { $_['component'] } | ForEach-Object { [pscustomobject]@{ component = $_.Name; tickets = $_.Count; hotfix = @($_.Group | Where-Object { $_['hotfix'] }).Count; notReady = @($_.Group | Where-Object { @($_['missing']).Count }).Count } } | Sort-Object @{ e = { -$_.hotfix } }, @{ e = { -$_.tickets } })
$now = Get-Date
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmAssign_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); planGenerated = $plan.generated; me = $email; maxQueueDays = $pm.assignMaxQueueDays; leaveEntries = $leave.Count
    target = $targetDays; parked = $parkedList.Count; waitingReadyForDev = @($waitReady.ToArray()); people = @($pplOut.ToArray())
    count = $out.Count; hotfix = @($out | Where-Object hotfix).Count; withRecommendation = @($out | Where-Object { $_.rec }).Count; notReady = @($out | Where-Object { @($_.missing).Count }).Count
    components = $byComp; tickets = @($out.ToArray()) } | ConvertTo-Json -Depth 8 -Compress | Out-File $file -Encoding utf8
Write-Host ("Placed {0} tickets: {1} with a recommendation, {2} hotfix, {3} not ready" -f $out.Count, @($out | Where-Object { $_.rec }).Count, @($out | Where-Object hotfix).Count, @($out | Where-Object { @($_.missing).Count }).Count)
Write-Host "File: $file"
