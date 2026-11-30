<#
.SYNOPSIS
    Customer tickets (component ZLMC) with their Z10LMC twin, and which ones need a reply (read-only Jira).
.DESCRIPTION
    Z10 tickets with the customer component that are open, or finished in the last 14 days, plus the linked Z10LMC ticket
    (status, assignee, last comment author and time). A reply is due when the Z10 ticket moved after the last comment on
    the Z10LMC ticket, or the Z10LMC ticket has no comment from Amla staff since the Z10 clone was created.
    A draft reply is generated from the Z10 status. Drafts are suggestions only: nothing is posted anywhere.
    Output: Documents\TeamUtilizationReports\PmCustomer_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$know = $null; $kp = Join-Path $PSScriptRoot '..\config\pod-knowledge.json'; if (Test-Path $kp) { $know = [IO.File]::ReadAllText($kp, [Text.Encoding]::UTF8) | ConvertFrom-Json }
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
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
$plan = Get-ChildItem $OutDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$holSet = @{}; if ($plan) { foreach ($x in @(([IO.File]::ReadAllText($plan.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json).config.holidays)) { $holSet[[string]$x] = $true } }
$ws = [int]($pm.teamHours.start.Split(':')[0]) * 60 + [int]($pm.teamHours.start.Split(':')[1]); $we = [int]($pm.teamHours.end.Split(':')[0]) * 60 + [int]($pm.teamHours.end.Split(':')[1])
function Is-Work([datetime]$d) { $d.DayOfWeek -ne 'Saturday' -and $d.DayOfWeek -ne 'Sunday' -and -not $holSet.ContainsKey($d.ToString('yyyy-MM-dd')) }
function Work-Min([datetime]$a, [datetime]$b) { if ($b -le $a) { return 0 }; $m = 0.0
    for ($d = $a.Date; $d -le $b.Date; $d = $d.AddDays(1)) { if (-not (Is-Work $d)) { continue }; $s = $d.AddMinutes($ws); $e = $d.AddMinutes($we); $x = if ($a -gt $s) { $a } else { $s }; $y = if ($b -lt $e) { $b } else { $e }; if ($y -gt $x) { $m += ($y - $x).TotalMinutes } }
    [int][math]::Round($m) }
function Reply-Deadline([datetime]$start) { $d = $start.Date; if ((Is-Work $d) -and $start -lt $d.AddMinutes($we)) { return $d.AddMinutes($we) }; $d = $d.AddDays(1); while (-not (Is-Work $d)) { $d = $d.AddDays(1) }; $d.AddMinutes($we) }
function Clip([string]$s, [int]$n) { if ($s.Length -gt $n) { $s.Substring(0, $n - 1) + ([string][char]0x2026) } else { $s } }
$staff = @{}; foreach ($m in $tc.members) { $staff[$m.name.ToLower()] = $true }; $staff['amruta pardeshi'] = $true; foreach ($x in @($pm.extraStaff)) { $staff[([string]$x).ToLower()] = $true }
$archIds = @($tc.members | Where-Object { @($pm.architects) -contains $_.name } | ForEach-Object { $_.accountId })
$baByTeam = @{}; foreach ($m in $tc.members) { if ($m.role -eq 'BA') { $baByTeam[[string]$m.team] = [string]$m.name } }
$podTeam = @{}; foreach ($tn in @($tc.teams.PSObject.Properties.Name)) { if ($tn -eq 'DB Team') { continue }; foreach ($c in @($tc.teams.$tn.components)) { if (-not $podTeam.ContainsKey($c)) { $podTeam[$c] = $tn } } }
function Adf-Text($n) { if ($null -eq $n) { return '' }; if ($n.type -eq 'text') { return [string]$n.text }; if ($n.type -eq 'mention') { return [string]$n.attrs.text }; $s = ''; foreach ($c in @($n.content)) { $s += (Adf-Text $c) }; if ($n.type -in 'paragraph', 'heading', 'listItem') { $s += ' ' }; $s }
function Adf-Mentions($n) { $r = @(); if ($null -eq $n) { return $r }; if ($n.type -eq 'mention' -and $n.attrs.id) { $r += [pscustomobject]@{ id = [string]$n.attrs.id; name = ([string]$n.attrs.text -replace '^@', '') } }; foreach ($c in @($n.content)) { $r += @(Adf-Mentions $c) }; $r }
$ign = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
$me = Invoke-Jira GET '/rest/api/3/myself' $null; $myId = $me.accountId
function Get-Tag($comments) {
    # latest comment that tags me and is newer than my own last comment on that ticket; returns @{by; at} or $null
    $mine = @($comments | Where-Object { $_.author.accountId -eq $myId } | Select-Object -Last 1)
    $mineAt = if ($mine.Count) { To-Local $mine[0].created } else { $null }
    $tag = $null
    foreach ($c in @($comments)) { if ($c.author.accountId -eq $myId) { continue }
        if (($c.body | ConvertTo-Json -Depth 30 -Compress) -match [regex]::Escape($myId)) { $at = To-Local $c.created; if (-not $mineAt -or $at -gt $mineAt) { $tag = @{ by = [string]$c.author.displayName; byId = [string]$c.author.accountId; at = $at; text = (Clip ((Adf-Text $c.body).Trim() -replace '\s+', ' ') 200) } } } }
    $tag
}
Write-Host 'Reading customer tickets...' -ForegroundColor Cyan
$podList = (@($pm.customerPods) | ForEach-Object { '"' + $_ + '"' }) -join ', '
$z = @(Search-Jira "project = $($pm.project) AND component = $($pm.customerComponent) AND component in ($podList)$ign AND (statusCategory != Done OR statusCategoryChangedDate >= -14d) ORDER BY updated DESC" @('summary', 'status', 'assignee', 'priority', 'issuetype', 'fixVersions', 'issuelinks', 'created', 'components', 'labels', 'comment', 'timeoriginalestimate', 'duedate', $pm.devCompletionField) 'changelog')
Write-Host "Customer tickets: $($z.Count)"
$twinKeys = New-Object System.Collections.Generic.List[string]; $map = @{}
foreach ($i in $z) { $tk = $null
    foreach ($l in @($i.fields.issuelinks)) { $o = if ($l.outwardIssue) { $l.outwardIssue.key } elseif ($l.inwardIssue) { $l.inwardIssue.key } else { $null }; if ($o -and $o -like 'Z10LMC-*') { $tk = $o; break } }
    if (-not $tk -and $i.fields.summary -match '(Z10LMC-\d+)') { $tk = $Matches[1] }
    if ($tk) { $map[$i.key] = $tk; if (-not $twinKeys.Contains($tk)) { $twinKeys.Add($tk) } } }
$twins = @{}; $twinCm = @{}; $twinCreated = @{}
for ($n = 0; $n -lt $twinKeys.Count; $n += 50) { $chunk = $twinKeys.GetRange($n, [math]::Min(50, $twinKeys.Count - $n))
    foreach ($t in @(Search-Jira ('key in (' + ($chunk -join ',') + ')') @('summary', 'status', 'assignee', 'reporter', 'updated', 'comment', 'created', 'labels', 'priority') $null)) {
        $cm = @($t.fields.comment.comments); if ($t.fields.comment.total -gt $cm.Count) { $cm = @((Invoke-Jira GET "/rest/api/3/issue/$($t.key)/comment?startAt=$([math]::Max(0, $t.fields.comment.total - 12))&maxResults=12" $null).comments) }
        $cm = @($cm | Where-Object { $_.author.displayName -ne 'Automation for Jira' })
        $last = if ($cm.Count) { $cm[$cm.Count - 1] } else { $null }
        $twTag = Get-Tag $cm
        $twinCm[$t.key] = @($cm | ForEach-Object { [pscustomobject]@{ by = [string]$_.author.displayName; byId = [string]$_.author.accountId; at = (To-Local $_.created); staff = $staff.ContainsKey((([string]$_.author.displayName).ToLower())); text = (Clip ((Adf-Text $_.body).Trim() -replace '\s+', ' ') 320); id = [string]$_.id; men = @(Adf-Mentions $_.body); q = [bool]((Adf-Text $_.body) -match '\?') } })
        $twinCreated[$t.key] = To-Local $t.fields.created
        $lastStaff = @($cm | Where-Object { $staff.ContainsKey(([string]$_.author.displayName).ToLower()) } | Select-Object -Last 1)
        $twins[$t.key] = [ordered]@{ key = $t.key; url = "$BaseUrl/browse/$($t.key)"; status = $t.fields.status.name; done = ($t.fields.status.statusCategory.key -eq 'done'); assignee = $(if ($t.fields.assignee) { $t.fields.assignee.displayName } else { '' }); updated = (To-Local $t.fields.updated).ToString('s')
            comments = $t.fields.comment.total; lastBy = $(if ($last) { $last.author.displayName } else { '' }); lastAt = $(if ($last) { (To-Local $last.created).ToString('s') } else { '' }); lastByStaff = [bool]($last -and $staff.ContainsKey(([string]$last.author.displayName).ToLower()))
            labels = @($t.fields.labels); priority = $t.fields.priority.name; reporter = [string]$t.fields.reporter.displayName; reporterId = [string]$t.fields.reporter.accountId
            tagBy = $(if ($twTag) { $twTag.by } else { '' }); tagAt = $(if ($twTag) { $twTag.at.ToString('s') } else { '' })
            lastStaffAt = $(if ($lastStaff.Count) { (To-Local $lastStaff[0].created).ToString('s') } else { '' }) } } }
$doneRe = '^(rft|verified|ready to deploy|available on production|done|on stage|on production)'
function Draft($status, $fix, $req, $zKey) {
    $to = if ($req) { "Hello @$req, " } else { 'Hello, ' }
    $cc = ' cc: ' + ((@($pm.replyCc) | ForEach-Object { '@' + $_.name }) -join ' ') + ' Thanks!'
    $v = if ($fix) { " in $fix" } else { '' }
    if ($status -match '^(done|available on production)') { return $to + "the issue is fixed under $zKey$v. Please verify and let us know if you still see it." + $cc }
    if ($status -match '^(rft|verified|ready to deploy|on stage|stage in progress|qa )') { return $to + "the fix under $zKey$v is built and has passed our testing. We will confirm once it is deployed." + $cc }
    if ($status -match '^(available for qa|code review|in review|final review)') { return $to + "the fix under $zKey$v is built and is going through review and testing. We will confirm once it is deployed." + $cc }
    if ($status -match '^(dev in progress|analysis|in progress)') { return $to + "the team is working on this now under $zKey. It is planned$v. We will update you when it moves to testing." + $cc }
    if ($status -match '^ready for dev') { return $to + "we have prioritized this$v under $zKey. It is next in the development queue." + $cc }
    if ($status -match '^on hold') { return $to + "we are scoping the lowest-impact solution under $zKey and will share the plan as soon as it is agreed." + $cc }
    return $to + "we have picked this up under $zKey and are analysing it. We will share an update soon." + $cc
}
function DraftZ($by, $h, $fix) {
    $to = "Hello @$by, noted."; $pre = if ($h.name -and $h.name -ne $by) { " @$($h.name), please" } else { " Please" }; $v = if ($fix) { " It is planned in $fix." } else { '' }
    switch ($h.role) {
        'Architect' { return "$to$pre add the approach and analysis here so we can prioritise this.$v Thanks!" }
        'Lead' { return "$to$pre confirm the owner and the plan for this.$v Thanks!" }
        'BA' { return "$to$pre confirm the scope and update here.$v Thanks!" }
        default { if ($h.name) { return "$to$pre share the current status and the expected completion.$v Thanks!" } else { return "$to We will look into this and update here.$v Thanks!" } }
    }
}
$memId = @{}; foreach ($m in $tc.members) { $memId[[string]$m.name] = [string]$m.accountId }
$vers = @(Invoke-Jira GET "/rest/api/3/project/$($pm.project)/versions" $null | ForEach-Object { $_ })
$an = $pm.sprintAnchor; $av = [version]$an.version; $k = [math]::Max(0, [int][math]::Floor(($now.Date - [datetime]$an.start).TotalDays / [double]$an.days))
$sprV = @("$($av.Major).$($av.Minor).$($av.Build + $k).0")
$hotV = @($vers | Where-Object { -not $_.released -and $_.name -match "^$($av.Major)\.$($av.Minor)\.0\.[1-9]\d*$" } | ForEach-Object { $_.name })
$weekV = @($hotV) + @($sprV)
Write-Host "This week's versions: $($weekV -join ', ')"
$ccDefault = @($pm.replyCc | ForEach-Object { [ordered]@{ name = $_.name; id = $_.accountId } }); $ccEsc = @($pm.replyCcEscalation | ForEach-Object { [ordered]@{ name = $_.name; id = $_.accountId } })
$nameById = @{}; foreach ($m in $tc.members) { $nameById[[string]$m.accountId] = [string]$m.name }
$fu = New-Object System.Collections.Generic.List[object]; $trk = @{ tracked = 0; answered = 0; waiting = 0; due = 0 }
function Ask-By { $d = $now; if ((Is-Work $d.Date) -and $d.TimeOfDay.TotalMinutes -lt 15 * 60 -and $d.TimeOfDay.TotalMinutes -ge $ws) { return 'by 5:30 PM IST today' }; $n = $d.Date.AddDays(1); while (-not (Is-Work $n)) { $n = $n.AddDays(1) }; 'by 12:00 PM IST on ' + $n.ToString('d MMM') }
function Add-Fu($i, $f, $holder, $tkey, $isTwin, $cs, $other) {
    $srcs = @()
    $topSev = ([string]$f.priority.name -match '^(Blocker|Critical)$') -or [bool](@($f.labels) -match '^priority1$')
    foreach ($c in @($cs)) {
        if ($c.at -lt $now.AddDays(-14)) { continue }
        $isStaff = $staff.ContainsKey(([string]$c.by).ToLower())
        $core = [string]$c.text; foreach ($m in @($c.men)) { $core = $core.Replace('@' + $m.name, '') }
        if (-not $c.q -and $core -match '^[\s\W]*(noted|thanks|thank you|ok|okay|done|sure|got it|will do|welcome|yes)\b') { continue }
        $tg = @($c.men | Where-Object { $_.id -and $_.id -ne $c.byId -and $_.id -ne $myId -and $nameById.ContainsKey($_.id) } | Sort-Object -Property id -Unique)
        $mode = ''
        if ($isTwin -and -not $isStaff) { if ($c.q -or @($c.men).Count) { $mode = 'customer' } }
        elseif ($tg.Count) { $mode = 'tag' }
        elseif ($c.q -and $isStaff) { $mode = 'holder' }
        # a comment by Amruta that tags someone who still owes an answer is a follow-up, not a new item to chase
        $mIds = @($c.men | ForEach-Object { $_.id })
        if ($c.byId -eq $myId -and @($srcs | Where-Object { @($_.ids | Where-Object { $mIds -contains $_ }).Count }).Count) { continue }
        if (-not $mode) { continue }
        $later = @($cs | Where-Object { $_.at -gt $c.at }); $laterO = @($other | Where-Object { $_.at -gt $c.at })
        if ($mode -eq 'tag') { $resp = @($later | Where-Object { @($tg.id) -contains $_.byId }).Count -gt 0 }
        elseif ($mode -eq 'holder') { $resp = @($later | Where-Object { $_.byId -ne $c.byId -and $staff.ContainsKey(([string]$_.by).ToLower()) }).Count -gt 0 }
        else { $resp = @(@($later) + @($laterO) | Where-Object { $staff.ContainsKey(([string]$_.by).ToLower()) }).Count -gt 0 }
        $trk.tracked++
        if ($resp) { $trk.answered++; continue }
        $when = $c.at.ToString('d MMM HH:mm'); $post = $tkey; $men = @()
        if ($mode -eq 'tag') { foreach ($t in $tg) { $men += [ordered]@{ name = $nameById[$t.id]; id = $t.id } } }
        else { if (-not $holder -or -not $holder.name) { continue }; $post = $i.key; $hid = [string]$memId[[string]$holder.name]; if ($hid -and $hid -ne $c.byId) { $men += [ordered]@{ name = [string]$holder.name; id = $hid } } else { continue } }
        $srcs += [pscustomobject]@{ ids = @($men | ForEach-Object { $_.id }) }
        # follow-ups already made by Amruta on this comment, and the clock since the last one
        $tid = @($men | ForEach-Object { $_.id })
        $my = @($cs | Where-Object { $_.at -gt $c.at -and $_.byId -eq $myId -and @($_.men | Where-Object { $tid -contains $_.id }).Count } | Sort-Object -Property at)
        $round = $my.Count
        $lastRef = if ($round) { $my[$round - 1].at } else { $c.at }
        $mins = Work-Min $c.at $now; $sinceLast = Work-Min $lastRef $now
        $thr = if ($round) { if ($topSev) { 240 } else { 540 } } else { 120 }
        $tagsTxt = (@($men | ForEach-Object { '@' + $_.name }) -join ' ')
        $fixTxt = (@($f.fixVersions) | ForEach-Object { $_.name }) -join ', '; $q2 = if ($fixTxt) { "2. The expected completion, and whether $fixTxt holds." } else { '2. The expected completion.' }
        $whose = if ($c.byId -eq $myId) { 'my comment' } else { "the comment from $($c.by)" }
        $esc = ''
        if ($round -ge 2) {
            $lead3 = [string]$pm.componentLeads.($pod); $mk0 = @($pm.replyCc)[0]; $escN = @()
            if ($lead3 -and $lead3 -ne [string]$f.assignee.displayName -and @($men | Where-Object { $_.name -eq $lead3 }).Count -eq 0 -and $memId.ContainsKey($lead3)) { $men += [ordered]@{ name = $lead3; id = [string]$memId[$lead3] }; $escN += $lead3 }
            if ($mk0 -and @($men | Where-Object { $_.name -eq [string]$mk0.name }).Count -eq 0) { $men += [ordered]@{ name = [string]$mk0.name; id = [string]$mk0.accountId }; $escN += [string]$mk0.name }
            if ($escN.Count) { $esc = ' cc: ' + (($escN | ForEach-Object { '@' + $_ }) -join ' ') }
        }
        if ($round -ge 1) {
            $ord = @('second', 'third', 'fourth', 'fifth')[[math]::Min($round - 1, 3)]
            $lead1 = if ($mode -eq 'tag') { "$tagsTxt following up again (this is the $ord follow-up) on $whose ($when), still no update." } elseif ($mode -eq 'holder') { "$tagsTxt following up again (this is the $ord follow-up) on the question from $($c.by) ($when), still no answer." } else { "$tagsTxt following up again (this is the $ord follow-up): the customer commented on $tkey ($when) and there is still no reply." }
            $draft = "$lead1 Please confirm $(Ask-By): 1. Your update on the point raised. $q2$esc"
        } else {
            $draft = if ($mode -eq 'tag') { "$tagsTxt following up on $whose ($when). Please confirm $(Ask-By): 1. Your update on the point raised. $q2" } elseif ($mode -eq 'holder') { "$tagsTxt following up on the question from $($c.by) ($when). Please confirm $(Ask-By): 1. The answer, or what is blocking it. $q2" } else { "$tagsTxt the customer commented on $tkey ($when) and there is no reply yet. Please confirm $(Ask-By): 1. What we can tell the customer. $q2" }
        }
        $isDue = ($sinceLast -ge $thr); if ($isDue) { $trk.due++ } else { $trk.waiting++ }
        $fu.Add([ordered]@{ id = "$tkey|$($c.id)"; post = $post; z10 = $i.key; src = $tkey; side = $(if ($isTwin) { 'lmc' } else { 'z10' }); mode = $mode; by = [string]$c.by; at = $c.at.ToString('s'); text = [string]$c.text; targets = @($men | ForEach-Object { $_.name }); elapsed = $mins; due = $isDue; left = [math]::Max(0, $thr - $sinceLast); nudges = $round; lastNudgeAt = $(if ($round) { $lastRef.ToString('s') } else { '' }); summary = Clip ([string]$f.summary).Trim() 80; pod = [string]$pod; status = [string]$f.status.name; draft = $draft; mentions = @($men) })
    }
}
$out = New-Object System.Collections.Generic.List[object]
foreach ($i in $z) { $f = $i.fields
    $zl = $null; $at = $null
    foreach ($h in @($i.changelog.histories)) { foreach ($it in @($h.items)) { if (($it.field -eq 'status' -and [string]$it.toString -match '^(Dev In Progress|In Progress|RFT|Verified|QA Done|Ready to Deploy|Done|Available on|On Stage|Stage|On Hold)') -or ($it.field -eq 'Fix Version' -and $it.toString)) { $t = To-Local $h.created; if (-not $at -or $t -gt $at) { $at = $t; $zl = "$($it.field): $($it.fromString) -> $($it.toString)" } } } }
    $tw = if ($map.ContainsKey($i.key) -and $twins.ContainsKey($map[$i.key])) { $twins[$map[$i.key]] } else { $null }
    $fix = (@($f.fixVersions) | ForEach-Object { $_.name }) -join ', '
    $isDone = ($f.status.statusCategory.key -eq 'done')
    $due = $false; $why = ''; $tagOn = ''
    $zc = @($f.comment.comments); $zTag = Get-Tag $zc
    $zcl = @($zc | Where-Object { $_.author.displayName -ne 'Automation for Jira' }); $zlast = if ($zcl.Count) { $zcl[$zcl.Count - 1] } else { $null }
    $archC = @($zcl | Where-Object { $archIds -contains $_.author.accountId } | Select-Object -Last 1)
    if ($zTag -and $zTag.by -eq 'Automation for Jira' -and $tw -and -not $isDone -and $zTag.at -gt $now.AddDays(-30)) { $due = $true; $tagOn = 'lmc'; $why = "Customer message relayed to $($i.key) on $($zTag.at.ToString('d MMM')), not answered." }
    elseif ($zTag -and -not $isDone -and $zTag.at -gt $now.AddDays(-30)) { $due = $true; $tagOn = 'z10'; $why = "You were tagged by $($zTag.by) on $($i.key) ($($zTag.at.ToString('d MMM'))), not answered." }
    elseif ($tw -and $tw.tagAt -and -not $tw.done -and ([datetime]$tw.tagAt) -gt $now.AddDays(-30)) { $due = $true; $tagOn = 'lmc'; $why = "You were tagged by $($tw.tagBy) on $($tw.key) ($(([datetime]$tw.tagAt).ToString('d MMM'))), not answered." }
    if (-not $due -and $tw -and -not $tw.done) {
        $ref = if ($tw.lastStaffAt) { [datetime]$tw.lastStaffAt } else { To-Local $f.created }
        if ($at -and $at -gt $ref -and $at -gt $now.AddDays(-14)) { $due = $true; $why = "Z10 changed ($zl) after the last reply on $($tw.key)." }
        elseif (-not $tw.lastStaffAt -and $f.status.name -notmatch '^(Backlog|Open|To Do|Reopened|On Hold)$') { $due = $true; $why = "No reply from Amla yet on $($tw.key)." }
        elseif (-not $tw.lastByStaff -and $tw.lastAt -and [datetime]$tw.lastAt -gt $now.AddDays(-14)) { $due = $true; $why = "Last comment on $($tw.key) is from $($tw.lastBy), not answered." }
    }
    elseif (-not $tw -and -not $due) { $why = 'No Z10LMC link found.' }
    $ackBy = ''; $ackAt = ''; $ackMin = $null; $ackOk = $null; $pend = $null; $pendKind = ''; $dl = ''; $zDel = $null; $leadMin = $null
    if ($tw -and $twinCm.ContainsKey($tw.key)) {
        $cmts = @($twinCm[$tw.key]); $created = $twinCreated[$tw.key]
        $fs = @($cmts | Where-Object { $_.staff } | Sort-Object at | Select-Object -First 1)
        $ls = @($cmts | Where-Object { $_.staff } | Sort-Object at | Select-Object -Last 1)
        if ($fs.Count) { $ackBy = [string]$fs[0].by; $ackAt = $fs[0].at.ToString('s'); $ackMin = Work-Min $created $fs[0].at; $ackOk = ($fs[0].at -le (Reply-Deadline $created)) }
        $un = @($cmts | Where-Object { -not $_.staff -and (-not $ls.Count -or $_.at -gt $ls[0].at) } | Sort-Object at | Select-Object -First 1)
        if (-not $tw.done) {
            if ($un.Count -and $un[0].at -gt $now.AddDays(-14)) { $pend = $un[0].at; $pendKind = 'New comment, no reply yet' }
            elseif (-not $fs.Count -and $created -gt $now.AddDays(-30)) { $pend = $created; $pendKind = 'New ticket, not acknowledged' }
            elseif ($tw.tagAt -and ([datetime]$tw.tagAt) -gt $now.AddDays(-30) -and $tw.tagBy) { $pend = [datetime]$tw.tagAt; $pendKind = 'You were tagged' }
        }
        if ($pend) { $dl = (Reply-Deadline $pend).ToString('s') }
    }
    foreach ($h in @($i.changelog.histories)) { foreach ($it in @($h.items)) { if ($it.field -eq 'status' -and [string]$it.toString -match '^(RFT|Verified|Done|Available on)') { $tt = To-Local $h.created; if (-not $zDel -or $tt -lt $zDel) { $zDel = $tt } } } }
    if ($zDel) { $leadMin = Work-Min (To-Local $f.created) $zDel }
    $zSince = $null; foreach ($h in @($i.changelog.histories)) { foreach ($it in @($h.items)) { if ($it.field -eq 'status') { $tt = To-Local $h.created; if (-not $zSince -or $tt -gt $zSince) { $zSince = $tt } } } }
    $req = $null; $reqId = $null
    if ($tw -and $twinCm.ContainsKey($tw.key)) { $ccIds = @(@($pm.replyCc) + @($pm.replyCcEscalation) | ForEach-Object { $_.accountId }); $nc = @($twinCm[$tw.key] | Where-Object { -not $_.staff -and $ccIds -notcontains $_.byId } | Sort-Object at | Select-Object -Last 1); if ($nc.Count) { $req = $nc[0].by; $reqId = $nc[0].byId } }
    if (-not $req -and $tw) { $req = $tw.reporter; $reqId = $tw.reporterId }
    $p1 = [bool](@($f.labels) -match '^priority1$' -or ($tw -and @($tw.labels) -match '^priority1$'))
    $isWeek = [bool](@($f.fixVersions | Where-Object { $weekV -contains $_.name }).Count)
    $pod = (@($f.components) | ForEach-Object { $_.name } | Where-Object { @($pm.customerPods) -contains $_ } | Select-Object -First 1); if (-not $pod) { $pod = (@($f.components) | ForEach-Object { $_.name } | Where-Object { $_ -like 'POD_*' } | Select-Object -First 1) }
    $cand = @(); if ($zlast) { $cand += [pscustomobject]@{ src = $i.key; by = [string]$zlast.author.displayName; at = (To-Local $zlast.created); text = (Clip ((Adf-Text $zlast.body).Trim() -replace '\s+', ' ') 160) } }
    if ($tw -and $twinCm.ContainsKey($tw.key) -and @($twinCm[$tw.key]).Count) { $tl = @($twinCm[$tw.key])[-1]; $cand += [pscustomobject]@{ src = $tw.key; by = $tl.by; at = $tl.at; text = $tl.text } }
    $lc = $null; if ($cand.Count) { $c0 = @($cand | Sort-Object at -Descending)[0]; $lc = [ordered]@{ src = $c0.src; by = $c0.by; at = $c0.at.ToString('s'); text = $c0.text } }
    $asg = if ($f.assignee -and $f.assignee.displayName -ne 'Amruta Pardeshi') { [string]$f.assignee.displayName } else { '' }
    $st = [string]$f.status.name; $lead = [string]$pm.componentLeads.$pod; $baN = [string]$baByTeam[[string]$podTeam[[string]$pod]]; $pk = if ($know -and $pod) { $know.pods.($pod) } else { $null }; if ($pk) { $baN = [string]$pk.ba }; $arch0 = if ($pk) { [string]$pk.architect } else { [string]@($pm.architects)[0] }; $archId = [string]$memId[$arch0]; if (-not $archId -and $know) { $archId = [string]$know.accountIds.($arch0) }; $archC = @($zcl | Where-Object { $archId -and $_.author.accountId -eq $archId } | Select-Object -Last 1); $holder = $null
    if (-not $isDone) {
        if ($st -match '^(Backlog|Open|To Do|Future|Parking lot|Deferred|Needs Design|Watch|On Deck)$') { $holder = if ($archC.Count) { [ordered]@{ role = 'Lead'; name = $lead; note = 'Approach is in. Lead to assign or approve.' } } else { [ordered]@{ role = 'Architect'; name = $arch0; note = 'Needs approach and analysis.' } } }
        elseif ($st -match '^(Analysis|Feedback|Awaiting for Clarification|On Hold)$') { $holder = [ordered]@{ role = 'BA'; name = $baN; note = 'Scope or clarification.' } }
        elseif ($st -match '^(Ready for Dev|Ready for Development|Selected for Development|Reopened)$') { $holder = if ($asg) { [ordered]@{ role = 'Dev'; name = $asg; note = 'Ready, waiting to start.' } } else { [ordered]@{ role = 'Lead'; name = $lead; note = 'Ready, needs an owner.' } } }
        else { $holder = if ($asg) { [ordered]@{ role = 'Team'; name = $asg; note = $st } } else { [ordered]@{ role = 'Lead'; name = $lead; note = 'No owner.' } } }
    }
    $zcs = @($zcl | Where-Object { (To-Local $_.created) -gt $now.AddDays(-14) } | ForEach-Object { [pscustomobject]@{ id = [string]$_.id; by = [string]$_.author.displayName; byId = [string]$_.author.accountId; at = (To-Local $_.created); text = (Clip ((Adf-Text $_.body).Trim() -replace '\s+', ' ') 160); men = @(Adf-Mentions $_.body); q = [bool]((Adf-Text $_.body) -match '\?') } })
    $tcs = if ($tw -and $twinCm.ContainsKey($tw.key)) { @($twinCm[$tw.key]) } else { @() }
    if (-not $isDone) { Add-Fu $i $f $holder $i.key $false $zcs $tcs; if ($tw) { Add-Fu $i $f $holder $tw.key $true $tcs $zcs } }
    if (-not $isDone -and $asg -and $st -match '^(Dev In Progress|In Progress|Code Review|In Review|Final Review|QA In Progress)') {
        $aid = [string]$f.assignee.accountId
        $la = $zSince; $lcm = @($zcl | Where-Object { $_.author.accountId -ne $myId } | Select-Object -Last 1); if ($lcm.Count) { $t2 = To-Local $lcm[0].created; if (-not $la -or $t2 -gt $la) { $la = $t2 } }
        if ($la) { $qm = Work-Min $la $now
            if ($qm -ge ([int]$pm.quietWorkingDays * ($we - $ws)) -and @($fu | Where-Object { $_.z10 -eq $i.key }).Count -eq 0) {
                $myN = @($zcl | Where-Object { $_.author.accountId -eq $myId -and (To-Local $_.created) -gt $la -and (@(Adf-Mentions $_.body | ForEach-Object { $_.id }) -contains $aid) })
                $lastN = if ($myN.Count) { To-Local $myN[$myN.Count - 1].created } else { $null }
                $sinceN = if ($lastN) { Work-Min $lastN $now } else { $qm }
                $thrQ = if ($lastN) { 540 } else { 0 }; $isDueQ = ($sinceN -ge $thrQ)
                $qd = [math]::Round($qm / ($we - $ws), 1); $fixQ = (@($f.fixVersions) | ForEach-Object { $_.name }) -join ', '; $q2 = if ($fixQ) { "2. The expected completion, and whether $fixQ holds." } else { '2. The expected completion.' }
                $ordQ = @('second', 'third', 'fourth', 'fifth')[[math]::Min([math]::Max($myN.Count - 1, 0), 3)]
                $drQ = if ($myN.Count) { "@$asg following up again (this is the $ordQ follow-up): this ticket has had no update for $qd working days (in $st). Please confirm $(Ask-By): 1. The current status and any blocker. $q2" } else { "@$asg please share the current status of this ticket (in $st, no update for $qd working days). Please confirm $(Ask-By): 1. The current status and any blocker. $q2" }
                $fu.Add([ordered]@{ id = "$($i.key)|quiet|$($now.ToString('yyyyMMdd'))"; post = $i.key; z10 = $i.key; src = $i.key; side = 'z10'; mode = 'quiet'; by = 'Anant'; at = $la.ToString('s'); text = "No comment or status change for $qd working days (in $st)."; targets = @($asg); elapsed = $qm; due = $isDueQ; left = [math]::Max(0, $thrQ - $sinceN); nudges = $myN.Count; lastNudgeAt = $(if ($lastN) { $lastN.ToString('s') } else { '' }); summary = Clip ([string]$f.summary).Trim() 80; pod = [string]$pod; status = $st
                        draft = $drQ; mentions = @([ordered]@{ name = $asg; id = $aid }) })
                $trk.tracked++; if ($isDueQ) { $trk.due++ } else { $trk.waiting++ } } } }
    $dCx = if ($tw -and -not $isDone) { Draft $f.status.name $fix $req $i.key } else { '' }
    $zh = @($zc | Select-Object -Last 25 | ForEach-Object { [ordered]@{ by = [string]$_.author.displayName; at = (To-Local $_.created).ToString('s'); auto = ($_.author.displayName -eq 'Automation for Jira'); text = (Clip ((Adf-Text $_.body).Trim() -replace '\s+', ' ') 420) } })
    $th = @($tcs | Select-Object -Last 15 | ForEach-Object { [ordered]@{ by = [string]$_.by; at = $_.at.ToString('s'); staff = [bool]$_.staff; text = [string]$_.text } })
    $vh = @(); $sh = @()
    foreach ($hh in @($i.changelog.histories)) { foreach ($it2 in @($hh.items)) {
            if ($it2.field -eq 'Fix Version') { $vh += [ordered]@{ at = (To-Local $hh.created).ToString('s'); by = [string]$hh.author.displayName; from = [string]$it2.fromString; to = [string]$it2.toString } }
            elseif ($it2.field -eq 'status') { $sh += [ordered]@{ at = (To-Local $hh.created).ToString('s'); by = [string]$hh.author.displayName; from = [string]$it2.fromString; to = [string]$it2.toString } } } }
    $vh = @($vh | Sort-Object { $_.at }); $sh = @($sh | Sort-Object { $_.at } | Select-Object -Last 10)
    $fixInfo = @(@($f.fixVersions) | ForEach-Object { $vn = [string]$_.name; $vo = @($vers | Where-Object { $_.name -eq $vn } | Select-Object -First 1); [ordered]@{ name = $vn; released = [bool]($vo.Count -and $vo[0].released); releaseDate = $(if ($vo.Count -and $vo[0].releaseDate) { [string]$vo[0].releaseDate } else { '' }); hotfix = [bool]($vn -match '\.0\.[1-9]'); current = [bool]($weekV -contains $vn) } })
    $promised = $null
    $allc = @(@($zh | ForEach-Object { [pscustomobject]@{ at = $_.at; by = $_.by; src = [string]$i.key; text = $_.text } }) + @($th | ForEach-Object { [pscustomobject]@{ at = $_.at; by = $_.by; src = $(if ($tw) { [string]$tw.key } else { '' }); text = $_.text } })) | Sort-Object { $_.at } -Descending
    foreach ($cc2 in $allc) { if ($cc2.text -match '(\d+\.\d+\.\d+\.\d+)') { $promised = [ordered]@{ v = $Matches[1]; at = $cc2.at; by = $cc2.by; src = $cc2.src; text = $cc2.text }; break } }
    $sevName = if ($tw -and $tw.priority) { [string]$tw.priority } else { [string]$f.priority.name }
    $zSev = [string]$f.priority.name
    $sevTop = [bool]($p1 -or $sevName -match '^(Blocker|Critical)$' -or $zSev -match '^(Blocker|Critical)$')
    $sevHi = [bool]($sevTop -or $sevName -match '^High$' -or $zSev -match '^High$')
    $mukul = @($pm.replyCc)[0]; $mukulN = [string]$mukul.name; $mukulId = [string]$mukul.accountId
    $recs = New-Object System.Collections.Generic.List[object]
    $ageD = if ($tw -and $twinCreated.ContainsKey($tw.key)) { [int]($now - $twinCreated[$tw.key]).TotalDays } else { [int]($now - (To-Local $f.created)).TotalDays }
    $rv = if ($sevTop) { 'high' } elseif ($sevHi) { 'med' } else { 'low' }
    $mk = @([ordered]@{ name = $mukulN; id = $mukulId })
    $lead2 = [string]$pm.componentLeads.($pod); $leadId = [string]$memId[$lead2]
    $sprName = [string]@($sprV)[0]; $hotName = [string]@($hotV | Sort-Object)[0]
    if ($tw -and -not $isDone -and -not $ackAt -and $ageD -le 14) { $recs.Add([ordered]@{ kind = 'ack'; side = 'lmc'; sev = $(if ($sevHi) { 'high' } else { 'med' }); title = 'The customer ticket is not acknowledged'; why = "No Amla comment on $($tw.key) yet ($ageD days old). Mukul normally acknowledges. Acknowledge it today or ask him."; tags = @($mukulN); draft = ''; mentions = @() }) }
    if ($tw -and $due -and $tagOn -ne 'z10' -and $pendKind -in @('New comment, no reply yet', 'You were tagged')) { $recs.Add([ordered]@{ kind = 'reply'; side = 'lmc'; sev = $(if ($sevHi) { 'high' } else { 'med' }); title = 'The customer is waiting for a reply'; why = $why; tags = @(); draft = [string]$dCx; mentions = @() }) }
    foreach ($fx in @($fu | Where-Object { $_.z10 -eq $i.key })) {
        $nt = if ([int]$fx.nudges -gt 0) { "Followed up $($fx.nudges) time(s), last on $(([datetime]$fx.lastNudgeAt).ToString('d MMM HH:mm')). " } else { '' }
        $wt = if ($fx.mode -eq 'quiet') { [string]$fx.text } else { "Comment from $($fx.by) on $($fx.src) has had no reply for $([math]::Round($fx.elapsed / 540, 1)) working days." }
        $recs.Add([ordered]@{ kind = 'chase'; side = $(if ($fx.side -eq 'lmc') { 'lmc' } else { 'z10' }); sev = $(if (-not $fx.due) { 'low' } elseif ($fx.elapsed -gt 1080 -or $sevTop -or [int]$fx.nudges -ge 2) { 'high' } else { 'med' }); due = [bool]$fx.due; left = [int]$fx.left; nudges = [int]$fx.nudges
                title = $(if (-not $fx.due) { "Next follow-up with $($fx.targets -join ', ') is due in $([math]::Round($fx.left / 60, 1)) working hours" } elseif ([int]$fx.nudges -gt 0) { "Follow up again with $($fx.targets -join ', ')" } elseif ($fx.mode -eq 'quiet') { "Ask $($fx.targets -join ', ') for a status update" } else { "Follow up with $($fx.targets -join ', ')" })
                why = ($nt + $wt + $(if ([int]$fx.nudges -ge 2) { ' Escalate to the lead and Mukul.' } else { '' })); tags = @($fx.targets); draft = [string]$fx.draft; mentions = @($fx.mentions); post = [string]$fx.post }) }
    $fixFirst = [string]@($f.fixVersions | ForEach-Object { $_.name })[0]
    if (-not $isDone -and -not $fixFirst -and ($sevHi -or $st -notmatch '^(Backlog|Open|To Do|Reopened|On Hold)')) {
        $sg = if ($sevTop -and $hotName) { $hotName } else { $sprName }
        $recs.Add([ordered]@{ kind = 'version-missing'; side = 'z10'; sev = $rv; title = 'No fix version is set'; why = "This is $sevName and in $st, but no fix version is set. Mukul sets fix versions."; tags = @($mukulN); draft = "@$mukulN this ticket has no fix version ($sevName, $st). Please confirm the target version, I suggest $sg, $(Ask-By)."; mentions = $mk }) }
    foreach ($fi in @($fixInfo)) {
        if ($fi.releaseDate -and -not $fi.released) { $dTo = [int]([datetime]$fi.releaseDate - $now.Date).TotalDays
            if ($dTo -le 3 -and -not $isDone -and $st -notmatch '^(QA Done|RFT|Verified|Ready to|Ready for Deploy|Available on|Stage|On Stage|Done)') {
                $tg2 = @(@($asg, $lead2) | Where-Object { $_ } | Select-Object -Unique); $m2 = @($tg2 | Where-Object { $memId.ContainsKey($_) } | ForEach-Object { [ordered]@{ name = $_; id = $memId[$_] } })
                $recs.Add([ordered]@{ kind = 'version-risk'; side = 'z10'; sev = $(if ($dTo -le 1) { 'high' } else { 'med' }); title = "$($fi.name) releases in $dTo day(s) and the ticket is still $st"; why = "Release date $($fi.releaseDate). The ticket has not reached QA or RFT."; tags = @($tg2); draft = (($tg2 | ForEach-Object { '@' + $_ }) -join ' ') + " $($fi.name) is due to release on $(([datetime]$fi.releaseDate).ToString('d MMM')). This ticket is still in $st. Please confirm $(Ask-By): 1. Whether it will make $($fi.name). 2. If not, the new target, so we can tell the customer."; mentions = @($m2) }) } } }
    if ($promised -and $fixFirst -and ($promised.text -match '(?i)(planned|moved|target|ship|will be|scheduled|release|eta|hotfix)') -and -not (@($fixInfo | ForEach-Object { $_.name }) -contains $promised.v) -and -not $isDone) {
        $recs.Add([ordered]@{ kind = 'version-mismatch'; side = 'z10'; sev = $rv; title = $(if ($vh.Count -and ([datetime]$vh[-1].at) -gt ([datetime]$promised.at)) { "The fix version moved from $($promised.v) to $fixFirst" } else { "The last version mentioned ($($promised.v)) is not the fix version ($fixFirst)" }); why = "$($promised.by) mentioned $($promised.v) on $(([datetime]$promised.at).ToString('d MMM')) ($($promised.src)). The fix version is now $fixFirst, so the customer may have been told a different version."; tags = @($mukulN); draft = "@$mukulN the last version mentioned in the comments is $($promised.v) ($($promised.by), $(([datetime]$promised.at).ToString('d MMM'))), but the fix version is $fixFirst. Please confirm the target and, if it moved, update the customer$(if ($tw) { ' on ' + $tw.key })."; mentions = $mk }) }
    if ($fixFirst -and $fixInfo.Count -and $fixInfo[0].hotfix -and -not $sevHi -and -not $isDone) { $recs.Add([ordered]@{ kind = 'hotfix-check'; side = 'z10'; sev = 'med'; title = "Hotfix version on a $sevName ticket"; why = "$fixFirst is a hotfix, but the severity is $sevName."; tags = @($mukulN); draft = "@$mukulN this ticket is on hotfix $fixFirst but the severity is $sevName. Please confirm it needs the hotfix, or move it to $sprName."; mentions = $mk }) }
    if (($p1 -or $sevName -match '^Blocker$' -or $zSev -match '^Blocker$') -and $fixFirst -and $fixInfo.Count -and -not $fixInfo[0].hotfix -and -not $fixInfo[0].current -and -not $isDone) { $recs.Add([ordered]@{ kind = 'hotfix-check'; side = 'z10'; sev = 'high'; title = "$sevName ticket is not on a hotfix or this sprint"; why = "The fix version is $fixFirst, which is neither a hotfix nor this sprint ($sprName)."; tags = @($mukulN); draft = "@$mukulN this is $sevName and the fix version is $fixFirst. Please confirm whether it needs a hotfix or $sprName $(Ask-By)."; mentions = $mk }) }
    if ($holder -and $holder.role -eq 'Architect' -and $sevHi -and $ageD -gt 7 -and -not $isDone -and $holder.name) { $hid2 = [string]$memId[[string]$holder.name]; if (-not $hid2 -and $know) { $hid2 = [string]$know.accountIds.($holder.name) }
        $recs.Add([ordered]@{ kind = 'approach'; side = 'z10'; sev = $rv; title = "Ask $($holder.name) for the approach"; why = "$sevName, $ageD days old, still waiting for an approach and analysis."; tags = @([string]$holder.name); draft = "@$($holder.name) please add the approach and analysis for this ticket ($sevName, $ageD days old). Please confirm $(Ask-By): 1. The approach. 2. The estimate and the target version."; mentions = @($(if ($hid2) { [ordered]@{ name = [string]$holder.name; id = $hid2 } })) }) }
    if ($st -match '^On Hold' -and $zSince -and ($now - $zSince).TotalDays -gt 7 -and $holder -and $holder.name) { $hid3 = [string]$memId[[string]$holder.name]
        $recs.Add([ordered]@{ kind = 'hold'; side = 'z10'; sev = $rv; title = "On Hold for $([int]($now - $zSince).TotalDays) days"; why = "A decision is needed from $($holder.name) on whether to resume or close it."; tags = @([string]$holder.name); draft = "@$($holder.name) this ticket has been On Hold since $($zSince.ToString('d MMM')). Please confirm $(Ask-By): 1. What we are waiting for. 2. Whether to resume it and the target version."; mentions = @($(if ($hid3) { [ordered]@{ name = [string]$holder.name; id = $hid3 } })) }) }
    $tagL = New-Object System.Collections.Generic.List[object]
    function Add-Tg($nm, $role, $why, $id) { if (-not $nm -or $nm -eq 'Amruta Pardeshi' -or @($tagL | Where-Object { $_.name -eq $nm }).Count) { return }; if (-not $id) { $id = [string]$memId[[string]$nm]; if (-not $id -and $know) { $id = [string]$know.accountIds.($nm) } }; $tagL.Add([ordered]@{ name = [string]$nm; role = $role; why = $why; id = [string]$id }) }
    Add-Tg $asg 'Assignee' 'Owns the Z10 ticket' ''
    Add-Tg $lead2 'Lead' "Lead of $(([string]$pod) -replace '^POD_', '')" ''
    if ($pk) { Add-Tg ([string]$pk.architect) 'Architect' 'Approach and analysis' ''; Add-Tg ([string]$pk.ba) 'BA' 'Scope and clarification' '' }
    Add-Tg $mukulN 'Acknowledgment and fix version' 'Acknowledges Z10LMC, aligns the POD, sets the fix version' $mukulId
    if ($tw -and $req) { Add-Tg ([string]$req) 'Customer' 'Z10LMC only, never on Z10' ([string]$reqId) }
    foreach ($cm3 in @($zh | Select-Object -Last 8)) { if (-not $cm3.auto -and $staff.ContainsKey(([string]$cm3.by).ToLower())) { Add-Tg ([string]$cm3.by) 'In the thread' 'Commented recently on Z10' '' } }
    $dC = if ($tw -and -not $isDone) { Draft $f.status.name $fix $req $i.key } else { '' }
    $dI = ''; $iMen = @()
    if (-not $isDone -and $holder -and $holder.name) {
        $hid = [string]$memId[[string]$holder.name]
        if ($tagOn -eq 'z10' -and $zTag) { $dI = DraftZ $zTag.by $holder $fix; $iMen += [ordered]@{ name = [string]$zTag.by; id = [string]$zTag.byId }; if ($holder.name -ne $zTag.by -and $hid) { $iMen += [ordered]@{ name = [string]$holder.name; id = $hid } } }
        elseif ($hid) { $dI = "Hello @$($holder.name), please share the current status and what we can tell the customer$(if ($tw) { ' on ' + $tw.key }). Thanks!"; $iMen += [ordered]@{ name = [string]$holder.name; id = $hid } }
    }
    $life = New-Object System.Collections.Generic.List[object]; $lmap = @{ 'Fix Version' = 'fix'; 'status' = 'status'; 'Component' = 'comp'; 'assignee' = 'assignee'; 'priority' = 'priority' }
    $zcAll = @($zcl | ForEach-Object { [pscustomobject]@{ by = [string]$_.author.displayName; at = (To-Local $_.created); text = (Clip ((Adf-Text $_.body).Trim() -replace '\s+', ' ') 170) } })
    foreach ($hh in @($i.changelog.histories)) { foreach ($it3 in @($hh.items)) { if (-not $lmap.ContainsKey([string]$it3.field)) { continue }
            $ev = To-Local $hh.created; $by3 = [string]$hh.author.displayName
            $rc = @($zcAll | Where-Object { $_.by -eq $by3 -and [math]::Abs(($_.at - $ev).TotalMinutes) -le 20 } | Sort-Object { [math]::Abs(($_.at - $ev).TotalMinutes) } | Select-Object -First 1)
            $life.Add([ordered]@{ at = $ev.ToString('s'); by = $by3; k = $lmap[[string]$it3.field]; from = [string]$it3.fromString; to = [string]$it3.toString; why = $(if ($rc.Count) { [string]$rc[0].text } else { '' }) }) } }
    $life = @(@($life.ToArray() | Group-Object { $_.at + $_.k + $_.by } | ForEach-Object { $g0 = $_.Group[0]; [ordered]@{ at = $g0.at; by = $g0.by; k = $g0.k; from = ((@($_.Group | ForEach-Object { $_.from } | Where-Object { $_ }) | Select-Object -Unique) -join ", "); to = ((@($_.Group | ForEach-Object { $_.to } | Where-Object { $_ }) | Select-Object -Unique) -join ", "); why = [string]$g0.why } }) | Sort-Object { $_.at })
    $rftEv = @($life | Where-Object { $_.k -eq 'status' -and $_.to -match '^(RFT|Ready for Test|Verified|QA Done)' } | Select-Object -First 1)
    $created3 = To-Local $f.created
    $lifeMeta = [ordered]@{ createdAt = $created3.ToString('s'); rftAt = $(if ($rftEv.Count) { $rftEv[0].at } else { '' }); rftStatus = $(if ($rftEv.Count) { $rftEv[0].to } else { '' }); turnWorkMin = $(if ($rftEv.Count) { Work-Min $created3 ([datetime]$rftEv[0].at) } else { Work-Min $created3 $now }) }
    $myFu = @()
    foreach ($c5 in @($zcl)) { if ($c5.author.accountId -ne $myId) { continue }; $m5 = @(Adf-Mentions $c5.body | Where-Object { $_.id -ne $myId }); if ($m5.Count -and (To-Local $c5.created) -gt $now.AddDays(-30)) { $myFu += [ordered]@{ at = (To-Local $c5.created).ToString('s'); site = [string]$i.key; to = @($m5 | ForEach-Object { $_.name } | Select-Object -Unique) } } }
    foreach ($c5 in @($tcs)) { if ($c5.byId -ne $myId) { continue }; $m5 = @($c5.men | Where-Object { $_.id -ne $myId }); if ($m5.Count -and $c5.at -gt $now.AddDays(-30)) { $myFu += [ordered]@{ at = $c5.at.ToString('s'); site = [string]$tw.key; to = @($m5 | ForEach-Object { $_.name } | Select-Object -Unique) } } }
    $myFu = @($myFu | Sort-Object { $_.at })
    $recent = @(); $wk = $now.AddDays(-7)
    foreach ($g in @(@($zcAll | Where-Object { $_.at -gt $wk } | ForEach-Object { [pscustomobject]@{ site = [string]$i.key; by = $_.by; at = $_.at } }) + @($tcs | Where-Object { $_.at -gt $wk -and $tw } | ForEach-Object { [pscustomobject]@{ site = [string]$tw.key; by = [string]$_.by; at = $_.at } }) | Group-Object { $_.site + '|' + $_.by })) { $recent += [ordered]@{ site = $g.Group[0].site; by = $g.Group[0].by; n = $g.Count; lastAt = (@($g.Group | Sort-Object at -Descending)[0].at).ToString('s') } }
    $estH = if ($f.timeoriginalestimate) { [math]::Round([double]$f.timeoriginalestimate / 3600, 1) } else { 0 }
    $devD = if ($pm.devCompletionField -and $f.($pm.devCompletionField)) { [string]$f.($pm.devCompletionField) } else { '' }
    $out.Add([ordered]@{ key = $i.key; url = "$BaseUrl/browse/$($i.key)"; th = @($th); vh = @($vh); sh = @($sh); fixInfo = @($fixInfo); promised = $promised; recs = @($recs.ToArray()); tagList = @($tagL.ToArray()); sevName = $sevName; draftC = $dC; draftI = $dI; imen = @($iMen); summary = Clip ([string]$f.summary).Trim() 110; type = $f.issuetype.name; priority = $f.priority.name; status = $f.status.name; done = $isDone; lc = $lc; holder = $holder; archAt = $(if ($archC.Count) { (To-Local $archC[0].created).ToString('s') } else { '' })
        assignee = $(if ($f.assignee) { $f.assignee.displayName } else { '' }); pod = [string]$pod; fix = $fix; hotfix = [bool]($fix -match '\.0\.[1-9]'); moved = $(if ($at) { $at.ToString('s') } else { '' }); movedWhat = [string]$zl
        twin = $tw; due = $due; why = $why; tagOn = $tagOn; p1 = $p1; thisWeek = $isWeek; twinPriority = $(if ($tw) { $tw.priority } else { '' }); statusSince = $(if ($zSince) { $zSince.ToString('s') } else { '' }); reqName = [string]$req; reqId = [string]$reqId; reopened = [bool](@($f.labels) -match 'reopen'); twinCreated = $(if ($tw -and $twinCreated.ContainsKey($tw.key)) { $twinCreated[$tw.key].ToString('s') } else { '' }); ackAt = $ackAt; ackBy = $ackBy; ackMin = $ackMin; ackOk = $ackOk; pendSince = $(if ($pend) { $pend.ToString('s') } else { '' }); pendKind = $pendKind; deadline = $dl; deliveredAt = $(if ($zDel) { $zDel.ToString('s') } else { '' }); leadMin = $leadMin; draft = $(if ($due -and $tagOn -ne 'z10') { Draft $f.status.name $fix $req $i.key } elseif ($due -and $tagOn -eq 'z10' -and $zTag) { DraftZ $zTag.by $holder $fix } else { '' })
        tagBy = $(if ($tagOn -eq 'z10' -and $zTag) { $zTag.by } else { '' }); tagById = $(if ($tagOn -eq 'z10' -and $zTag) { $zTag.byId } else { '' }); tagText = $(if ($tagOn -eq 'z10' -and $zTag) { $zTag.text } else { '' }); holderId = $(if ($holder) { [string]$memId[[string]$holder.name] } else { '' })
        life = @($life); lifeMeta = $lifeMeta; myFu = @($myFu); recent = @($recent); estH = $estH; devDate = $devD; dueDate = [string]$f.duedate; created = $created3.ToString('s'); compNames = @(@($f.components) | ForEach-Object { $_.name }) }) }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmCustomer_" + $now.ToString('yyyy-MM-dd') + '.json')
$sorted = @($out.ToArray() | Sort-Object @{ e = { -[int]$_.due } }, @{ e = { -[int]$_.hotfix } }, @{ e = { if ($_.done) { 1 } else { 0 } } }, @{ e = { $_.moved }; Descending = $true })
[ordered]@{ generated = $now.ToString('s'); weekVersions = @($weekV); pods = @($pm.customerPods); cc = @($ccDefault); ccEsc = @($ccEsc); items = $sorted; followups = @($fu.ToArray() | Sort-Object { -[int]$_.elapsed }); track = $trk } | ConvertTo-Json -Depth 6 -Compress | Out-File $file -Encoding utf8
Write-Host ("Customer tickets {0} | with Z10LMC twin {1} | reply due {2}" -f $out.Count, @($out | Where-Object { $_.twin }).Count, @($out | Where-Object { $_.due }).Count)
Write-Host "File: $file"
try { $hg = Get-ChildItem $OutDir -Filter 'PmHygiene_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1; if (-not $hg -or $hg.LastWriteTime -lt (Get-Date).AddMinutes(-50)) { & (Join-Path $PSScriptRoot 'Get-PmReleaseHygiene.ps1') | Out-Null } } catch { }
try { & (Join-Path $PSScriptRoot 'Get-PmMine.ps1') | Out-Null } catch { }
try { & (Join-Path $PSScriptRoot 'Get-PmLeave.ps1') | Out-Null } catch { }
