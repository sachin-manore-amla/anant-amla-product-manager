<#
.SYNOPSIS  Builds the shared team page ("Amla Team Plan") from the latest PmPlan_<date>.json.
.DESCRIPTION
    Team-safe data only: each person's queue, waiting, blocked and not-ready tickets. No load figures, no
    estimates or logged hours, no flags such as "worked, not logged", no proposed moves, no new-ticket or
    approval lists, no backlog. Leave comes from config\leave.json (copied from the manager page).
#>
param(
    [Parameter(Mandatory)][string]$OutFile,
    [string]$DataDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports'),
    [string]$Template = (Join-Path $PSScriptRoot '..\dashboard\team-template.html'),
    [string]$LeaveFile = (Join-Path $PSScriptRoot '..\config\leave.json')
)
$ErrorActionPreference = 'Stop'
$src = Get-ChildItem $DataDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $src) { throw 'No PmPlan_*.json found. Run Get-PmPlan.ps1 first.' }
$plan = [IO.File]::ReadAllText($src.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$leave = @(); if (Test-Path $LeaveFile) { $leave = @([IO.File]::ReadAllText($LeaveFile, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) }
$lvSrc = Get-ChildItem $DataDir -Filter 'PmLeave_*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1; if ($lvSrc) { $lj = [IO.File]::ReadAllText($lvSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json; foreach ($e in @($lj.entries)) { if (-not (@($leave | Where-Object { $_.person -eq $e.person -and $_.from -eq $e.from -and $_.to -eq $e.to }).Count)) { $leave += [pscustomobject]@{ person = [string]$e.person; from = [string]$e.from; to = [string]$e.to } } } }
. (Join-Path $PSScriptRoot 'PmKpi.ps1')
. (Join-Path $PSScriptRoot 'PmRank.ps1')
$pmCfg = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\config\pm.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
$boardFile = Join-Path $PSScriptRoot '..\config\board.json'
$board = $null; if (Test-Path $boardFile) { $board = [IO.File]::ReadAllText($boardFile, [Text.Encoding]::UTF8) | ConvertFrom-Json }
$delFile = Get-ChildItem $DataDir -Filter 'PmDelivered_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$kpi = $null; $delAll = $null; if ($delFile) { $kpi = Get-PmKpi $delFile.FullName; $delAll = [IO.File]::ReadAllText($delFile.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json }
$mvFile = Get-ChildItem $DataDir -Filter 'PmMovement_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$mov = $null; if ($mvFile) { $mov = [IO.File]::ReadAllText($mvFile.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json }
function Trim-Update($u) { if ($null -eq $u) { return $null }; $o = [ordered]@{}; foreach ($n in 'who', 'at', 'text', 'hours') { if ($u.PSObject.Properties.Name -contains $n) { $o[$n] = $u.$n } }; $o }
# Next in queue also lists tickets Anant suggests for a person (best candidate under the priority rule in PmAssign), not yet assigned
$asFile = Get-ChildItem $DataDir -Filter 'PmAssign_*.json' -ErrorAction SilentlyContinue | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$asg = $null; if ($asFile) { $asg = [IO.File]::ReadAllText($asFile.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json }
$prioMap = @{}; foreach ($pp in $plan.people) { foreach ($t in @($pp.tickets)) { if ($t.priority -and -not $prioMap.ContainsKey([string]$t.priority)) { $prioMap[[string]$t.priority] = [double]$t.priorityIdx } } }
function New-NqItem($src, $key, $summary, $status, $priority, $missing, $hotfix, $customer, $rule, $g, $tier, $flags, $pidx, $ticks, $type, $kind, $vers = @()) {
    [pscustomobject]@{ src = $src; key = $key; summary = $summary; status = $status; priority = $priority; type = $type; missing = @($missing); hotfix = [bool]$hotfix; customer = [bool]$customer; rule = $rule
        ruleGroup = $g; ruleTier = $tier; ruleFlags = $flags; ruleKind = $kind; priorityIdx = $pidx; createdTicks = $ticks; versions = @($vers) }
}
$people = foreach ($p in $plan.people) {
    $ts = foreach ($t in @($p.tickets | Where-Object { $_.lane -ne 'backlog' })) {
        [ordered]@{
            key = $t.key; summary = $t.summary; url = $t.url; type = $t.type; status = $t.status; daysInStatus = $t.daysInStatus; statusSince = $t.statusSince; holds = @($t.holds); boxes = @($t.boxes); blockedNote = $t.blockedNote
            priority = $t.priority; priorityIdx = $t.priorityIdx; components = @($t.components)
            customer = [bool]$t.customer; breaking = [bool]$t.breaking; mustNeeded = [bool]$t.mustNeeded; hotfix = [bool]$t.hotfix
            versions = @($t.versions); releaseDate = $t.releaseDate; devCompletion = $t.devCompletion; dueDate = $t.dueDate
            lane = $t.lane; loggedH = $(if ([string]$t.status -match 'Available For QA|^AFQ$') { [math]::Round([double]$t.loggedHours, 1) } else { $null }); rank = $t.rank; remainingHours = $t.remainingHours; missing = @($t.missing)
            withinEstimate = ([double]$t.estimateHours -gt 0 -and $t.estimateSource -notin 'default','over estimate' -and [double]$t.loggedHours -le [double]$t.estimateHours); stuckReason = $t.stuckReason; waitingOn = $t.waitingOn; blockers = @($t.blockers | ForEach-Object { $_.key })
            lastComment = Trim-Update $t.lastComment; lastWorklog = Trim-Update $t.lastWorklog
        }
    }
    $nxAll = @($p.tickets | Where-Object { [string]$_.status -match '^(Backlog|Ready for Dev)$' -and $_.lane -notin 'blocked', 'waiting' }); $nxReady = @(Sort-ByRule @($nxAll | Where-Object { @($_.missing).Count -eq 0 })); $nxRest = @(Sort-ByRule @($nxAll | Where-Object { @($_.missing).Count -gt 0 })); $nx = @(@($nxReady) + @($nxRest) | Select-Object -First 5 | ForEach-Object { [ordered]@{ key = $_.key; summary = $_.summary; status = $_.status; hotfix = [bool]$_.hotfix; customer = [bool]$_.customer; priority = $_.priority; versions = @($_.versions); missing = @($_.missing) } })
    $ndT = @($pmCfg.newDevTypes); $ndS = if ($pmCfg.newDevReadyStatus) { [string]$pmCfg.newDevReadyStatus } else { 'Ready for Dev' }
    $nqItems = @($nxAll | ForEach-Object { $ms = @($_.missing); if ($ndT -contains $_.type -and [string]$_.status -ne $ndS) { $ms += 'Ready for Dev status' }; $_ | Add-Member -NotePropertyName nqMissing -NotePropertyValue $ms -Force; $_ } | ForEach-Object { New-NqItem 'assigned' $_.key $_.summary $_.status $_.priority $_.nqMissing $_.hotfix $_.customer $_.rule $_.ruleGroup $_.ruleTier $_.ruleFlags $_.priorityIdx $_.createdTicks $_.type $_.ruleKind @($_.versions) })
    if ($asg) { foreach ($a in @($asg.tickets | Where-Object { $_.rec -and $_.rec.person -eq $p.name -and $nqItems.key -notcontains $_.key })) {
        $r = [pscustomobject]@{ type = $a.type; parentType = $a.parentType; versions = @($a.versions); p1 = [bool]$a.p1; ruleKind = 0; mustNeeded = [bool]$a.mustNeeded; breaking = [bool]$a.breaking; hotfix = [bool]$a.hotfix; customer = [bool]$a.customer; created = $a.created; ruleGroup = 0; ruleTier = 0; ruleFlags = 0; createdTicks = 0; rule = '' }
        Add-RuleKey $r $pmCfg
        $pi = if ($prioMap.ContainsKey([string]$a.priority)) { $prioMap[[string]$a.priority] } else { 99 }
        $nqItems += New-NqItem 'suggested' $a.key $a.summary ([string]$(if ($a.status) { $a.status } else { 'Backlog' })) $a.priority $a.missing $a.hotfix $a.customer $r.rule $r.ruleGroup $r.ruleTier $r.ruleFlags $pi $r.createdTicks $a.type $r.ruleKind @($a.versions) } }
    $nq = @(@(Sort-ByRule @($nqItems | Where-Object { @($_.missing).Count -eq 0 })) + @(Sort-ByRule @($nqItems | Where-Object { @($_.missing).Count -gt 0 })) | Select-Object -First 40 | ForEach-Object { [ordered]@{ key = $_.key; summary = $_.summary; status = $_.status; priority = $_.priority; type = $_.type; missing = @($_.missing); hotfix = $_.hotfix; customer = $_.customer; rule = $_.rule; src = $_.src; versions = @($_.versions) } })
    [ordered]@{ name = $p.name; team = $p.team; role = $p.role; scheduled = [bool]$p.scheduled; backlog = @($p.tickets | Where-Object { $_.lane -eq 'backlog' }).Count; tickets = @($ts); next = @($nx); nq = @($nq) }
}
$podOwners = [ordered]@{}; $pkF = Join-Path $PSScriptRoot '..\config\pod-knowledge.json'; if (Test-Path $pkF) { $pk = [IO.File]::ReadAllText($pkF, [Text.Encoding]::UTF8) | ConvertFrom-Json; foreach ($pp in $pk.pods.PSObject.Properties) { $podOwners[$pp.Name] = [ordered]@{ lead = [string]@($pp.Value.leads)[0]; architect = [string]$pp.Value.architect; ba = [string]$pp.Value.ba } } }
$data = [ordered]@{
    generated = $plan.generated; baseUrl = $plan.baseUrl
    config = [ordered]@{ hoursPerDay = $plan.config.hoursPerDay; holidays = @($plan.config.holidays); architects = @($plan.config.architects)
        board = $(if ($board) { [ordered]@{ name = $board.name; columns = @($board.columns | ForEach-Object { [ordered]@{ name = $_.name; statuses = @($_.statuses) } }) } } else { $null })
        statusQuestions = $pmCfg.statusQuestions; componentLeads = $pmCfg.componentLeads; teamHours = $pmCfg.teamHours; boxMinutes = $pmCfg.boxMinutes; podOwners = $podOwners }
    standup = $pmCfg.standup
    leave = @($leave | ForEach-Object { [ordered]@{ person = $_.person; from = $_.from; to = $_.to } })
    people = @($people)
    kpi = $(if ($kpi) {
        $pm = [ordered]@{}; foreach ($x in $kpi.people) { $pm[$x.name] = [ordered]@{ d7 = $x.d7; b7 = $x.b7; p7 = $x.p7; avg4 = $x.avg4; bugN = $x.bugN; bugEarned = $x.bugEarned; bugLogged = $x.bugLogged; bugEff = $x.bugEff; bugAvg4 = $x.bugAvg4; devN = $x.devN; devEarned = $x.devEarned; devLogged = $x.devLogged; devEff = $x.devEff; devAvg4 = $x.devAvg4; capacityPct = $x.capacityPct } }
        [ordered]@{ generated = $kpi.generated; team = $kpi.team; top = @($kpi.top); topBug = @($kpi.topBug); topDev = @($kpi.topDev); people = $pm }
    } else { $null })
    moves = $(if ($mov) {
        $byP = [ordered]@{}; foreach ($p in $plan.people) { $byP[$p.name] = @($mov.events | Where-Object { $_.by -eq $p.name -or $_.assignee -eq $p.name } | Select-Object -First 40) }
        [ordered]@{ generated = $mov.generated; byPerson = $byP; team = @($mov.events | Select-Object -First 80); all = @($mov.events | Where-Object { $_.byRoster -or (@($plan.people | ForEach-Object { $_.name }) -contains $_.assignee) }); nudges = @($mov.nudges) }
    } else { $null })
    deliv = @($(if ($delAll) { $delAll.tickets | ForEach-Object { [ordered]@{ key = $_.key; summary = $_.summary; url = $_.url; person = $_.person; type = $_.type; bug = [bool]$_.bug; cat = $_.cat; estimate = $_.estimate; hours = $_.hours; deliveredAt = $_.deliveredAt; status = $_.status } } }))
}
$json = ($data | ConvertTo-Json -Depth 8 -Compress)
$stSrc = Get-ChildItem $DataDir -Filter 'PmStand_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($stSrc) { $sj = [IO.File]::ReadAllText($stSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json; $typeByKey = @{}; foreach ($pp0 in $plan.people) { foreach ($t0 in @($pp0.tickets)) { if ($t0.key -and $t0.type) { $typeByKey[[string]$t0.key] = [string]$t0.type } } }; if ($delAll) { foreach ($t0 in @($delAll.tickets)) { if ($t0.key -and $t0.type -and -not $typeByKey.ContainsKey([string]$t0.key)) { $typeByKey[[string]$t0.key] = [string]$t0.type } } }; foreach ($pp0 in $sj.people.PSObject.Properties) { foreach ($w0 in @($pp0.Value.worked)) { if ($w0.key -and $w0.type) { $typeByKey[[string]$w0.key] = [string]$w0.type } } }; $skipT = 'Activity', 'Epic', 'Initiative', 'Document', 'Idea'; $sp = [ordered]@{}; foreach ($pp in $sj.people.PSObject.Properties) { $nm = $pp.Name; $fo = $sj.fwdDaily.$nm; $fw = [ordered]@{}; $fin = @(); if ($fo) { foreach ($dd2 in $fo.PSObject.Properties) { $fw[$dd2.Name] = @($dd2.Value) }; if ($fo.PSObject.Properties.Name -contains $sj.prevDay) { $fin = @($fo.($sj.prevDay) | ForEach-Object { $fi = $null; if ($sj.fwdInfo) { $fi = $sj.fwdInfo.([string]$_) }; $ty = $typeByKey[[string]$_]; if ($fi -and $fi.type) { $ty = [string]$fi.type }; [ordered]@{ key = $_; type = $ty; summary = $(if ($fi) { [string]$fi.summary } else { '' }); status = $(if ($fi) { [string]$fi.status } else { '' }) } }) } }; $sp[$nm] = [ordered]@{ hours = $pp.Value.hours; worked = @($pp.Value.worked | Where-Object { $_.type -notin $skipT } | ForEach-Object { [ordered]@{ key = $_.key; summary = $_.summary; h = $_.h; status = $_.status } }); moved = @($pp.Value.moved | ForEach-Object { [ordered]@{ key = $_.key; summary = $_.summary; to = $_.to } }); fin = $fin; fwd = $fw } }; $vhF = Join-Path $DataDir 'PmVelocityHistory.json'; if (Test-Path $vhF) { $vh = [IO.File]::ReadAllText($vhF, [Text.Encoding]::UTF8) | ConvertFrom-Json; $vd = $vh.days.($sj.prevDay); if ($vd) { foreach ($nm2 in @($sp.Keys)) { $seen2 = @{}; $sp[$nm2].fin = @(@($vd.moves) | Where-Object { $_.p -eq $nm2 -and $_.ff -and -not $seen2[$_.k] } | ForEach-Object { $seen2[$_.k] = 1; [ordered]@{ key = $_.k; type = $_.ty; summary = $_.s; status = $_.t } }) } } }; $sw = @($sj.wins | ForEach-Object { [ordered]@{ kind = $_.kind; person = $_.person; key = $_.key } }); $fi = [ordered]@{}; foreach ($pn in @($sp.Keys)) { foreach ($dk in @($sp[$pn].fwd.Keys)) { foreach ($kk in @($sp[$pn].fwd[$dk])) { if (-not $fi.Contains([string]$kk) -and $sj.fwdInfo -and $sj.fwdInfo.([string]$kk)) { $xi = $sj.fwdInfo.([string]$kk); $fi[[string]$kk] = [ordered]@{ s = [string]$xi.summary; st = [string]$xi.status; t = [string]$xi.type } } } } }; $st2 = [ordered]@{ prevDay = $sj.prevDay; people = $sp; wins = $sw; info = $fi } | ConvertTo-Json -Depth 6 -Compress; $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"stand":' + $st2 + '}' }
$ftSrc = Get-ChildItem $DataDir -Filter 'PmFlowTeam_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($ftSrc) {
    $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"flow":' + [IO.File]::ReadAllText($ftSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'
    $prSrc = Get-ChildItem $DataDir -Filter 'PmPrs_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($prSrc) { $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"prs":' + [IO.File]::ReadAllText($prSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}' }
}
$rvSrc = Get-ChildItem $DataDir -Filter 'PmReviewPrs_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($rvSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"reviewprs":' + [IO.File]::ReadAllText($rvSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}' }
$fresh = [ordered]@{ plan = [string]$plan.generated; stand = $(if ($stSrc) { [string]$sj.generated } else { '' }); leave = $(if ($lvSrc) { [string]$lj.generated } else { '' }); pr = $(if ($rvSrc) { [string](([IO.File]::ReadAllText($rvSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json).generated) } else { '' }); moves = $(if ($mov) { [string]$mov.generated } else { '' }) }
$fetchList = @(); $ffile = Join-Path $DataDir 'PmFetch.json'; if (Test-Path $ffile) { $fo = [IO.File]::ReadAllText($ffile, [Text.Encoding]::UTF8) | ConvertFrom-Json; if ($fo -and $fo.items) { foreach ($fp in $fo.items.PSObject.Properties) { if (-not $fp.Value.ok) { $fetchList += [ordered]@{ name = [string]$fp.Name; at = [string]$fp.Value.at; message = [string]$fp.Value.message } } } } }
$json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"fresh":' + (ConvertTo-Json -InputObject $fresh -Compress) + ',"fetch":' + (ConvertTo-Json -InputObject @($fetchList) -Compress) + '}'
$json = $json.Replace('</', '<\/').Replace([string][char]0xFFFD, '�').Replace([string][char]0x2028, ' ').Replace([string][char]0x2029, ' ')
$html = [IO.File]::ReadAllText($Template, [Text.Encoding]::UTF8)
if (-not $html.Contains('/*__DATA__*/null')) { throw 'Template marker not found.' }
[IO.File]::WriteAllText($OutFile, $html.Replace('/*__DATA__*/null', $json), (New-Object Text.UTF8Encoding($false)))
Write-Host ("Built {0} from {1} ({2:N0} KB, {3} people, {4} leave entries)" -f $OutFile, $src.Name, ((Get-Item $OutFile).Length / 1KB), @($people).Count, $leave.Count)
