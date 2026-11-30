<#
.SYNOPSIS
    Status-by-status flow of individual tickets (read-only Jira).

.DESCRIPTION
    Scope: Z10 tickets assigned to the roster that are open or were updated in the last 14 days, plus tickets in numbered fixVersions that are
    open or were updated in the last releaseWindowDays (90). For each ticket: every status change with the exact time and who made it,
    assignee changes, fixVersion changes and worklogs. The pages turn this into time in each status (working time 11:00-20:00 and calendar
    time) and the live movement lists.
    Output: Documents\TeamUtilizationReports\PmFlow_<date>.json (all tickets), PmFlowTeam_<date>.json (roster tickets) and PmFlowIndex_<date>.json; strings are packed into a dictionary.
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
Add-Type -AssemblyName System.Web.Extensions
$jsonSer = New-Object System.Web.Script.Serialization.JavaScriptSerializer; $jsonSer.MaxJsonLength = [int]::MaxValue; $jsonSer.RecursionLimit = 64
function ToJson($o) { $jsonSer.Serialize($o) }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ignJql = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
function Invoke-Jira([string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; if ($code -eq 401) { throw 'Jira 401: check JIRA_EMAIL / JIRA_TOKEN.' }; throw } }
}
function Search-Jira([string]$Jql, [string[]]$Fields, [string]$Expand) {
    $all = New-Object System.Collections.Generic.List[object]; $next = $null
    do { $b = @{ jql = $Jql; fields = $Fields; maxResults = 100 }; if ($Expand) { $b.expand = $Expand }; if ($next) { $b.nextPageToken = $next }
        $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $all.Add($i) }; $next = $r.nextPageToken; Write-Host ("  fetched {0}" -f $all.Count) } while ($next -and -not $r.isLast)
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
$roster = @{}; foreach ($m in $tc.members) { if (@($pm.teams) -contains $m.team -or $m.team -eq 'Both') { $roster[$m.accountId] = $m.name } }
$ids = ($roster.Keys | ForEach-Object { '"' + $_ + '"' }) -join ', '
function Who($u) { if (-not $u) { return '' }; if ($roster.ContainsKey($u.accountId)) { $roster[$u.accountId] } else { $u.displayName } }
function Version-Type([string]$n) { if ($n -notmatch '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') { return $null }; if ([int]$Matches[4] -gt 0) { 'hotfix' } elseif ([int]$Matches[3] -gt 0) { 'sprint' } else { 'ga' } }
$win = [int]$pm.releaseWindowDays; $cut = $now.Date.AddDays(-$win)
$vlist = @(); foreach ($v in @(Invoke-Jira GET "/rest/api/3/project/$($pm.project)/versions" $null | ForEach-Object { $_ })) {
    if (-not (Version-Type $v.name)) { continue }; $rd = if ($v.releaseDate) { [datetime]$v.releaseDate } else { $null }
    if ($v.released -and (-not $rd -or $rd -lt $cut)) { continue }; $vlist += '"' + $v.name + '"' }
$fields = @('summary', 'status', 'priority', 'components', 'fixVersions', 'assignee', 'created', 'issuetype', 'worklog')
Write-Host 'Reading roster tickets with history...' -ForegroundColor Cyan
$a = @(Search-Jira "project = $($pm.project)$ignJql AND assignee in ($ids) AND (statusCategory != Done OR updated >= -14d) ORDER BY updated DESC" $fields 'changelog')
Write-Host 'Reading release tickets with history...' -ForegroundColor Cyan
$b = @(Search-Jira "project = $($pm.project)$ignJql AND fixVersion in ($($vlist -join ', ')) AND (statusCategory != Done OR updated >= `"$($cut.ToString('yyyy-MM-dd'))`") ORDER BY updated DESC" $fields 'changelog')
$seen = @{}; $issues = New-Object System.Collections.Generic.List[object]
foreach ($i in @($a) + @($b)) { if (-not $seen.ContainsKey($i.key)) { $seen[$i.key] = $true; $issues.Add($i) } }
Write-Host "Tickets: $($issues.Count)"
$dict = New-Object System.Collections.Generic.List[string]; $ix = @{}
function Ix([string]$s) { if (-not $ix.ContainsKey($s)) { $ix[$s] = $dict.Count; $dict.Add($s) }; return [int]$ix[$s] }
function T16([string]$s) { if ($s.Length -gt 16) { $s.Substring(0, 16) } else { $s } }
$rosterNames = @{}; foreach ($v in $roster.Values) { $rosterNames[$v] = $true }
$all = New-Object System.Collections.Generic.List[object]; $team = New-Object System.Collections.Generic.List[object]; $index = New-Object System.Collections.Generic.List[object]; $n = 0
foreach ($iss in $issues) {
    $n++; if ($n % 300 -eq 0) { Write-Host "  processed $n" }
    $f = $iss.fields
    $hist = @($iss.changelog.histories); if ($iss.changelog.total -gt $hist.Count) { $hist = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values') }
    $wls = @($f.worklog.worklogs); if ($f.worklog.total -gt $wls.Count) { $wls = @(Get-Paged "/rest/api/3/issue/$($iss.key)/worklog" 'worklogs') }
    $flow = New-Object System.Collections.Generic.List[object]; $asg = New-Object System.Collections.Generic.List[object]; $ver = New-Object System.Collections.Generic.List[object]; $lastAt = $null
    foreach ($h in ($hist | Sort-Object { [datetime]$_.created })) {
        $at = T16 ((To-Local $h.created).ToString('s')); $by = Ix (Who $h.author)
        foreach ($it in @($h.items)) {
            if ($it.field -eq 'status') { $flow.Add(@($at, (Ix ([string]$it.fromString)), (Ix ([string]$it.toString)), $by)); $lastAt = $at }
            elseif ($it.field -eq 'assignee') { $asg.Add(@($at, (Ix ([string]$it.fromString)), (Ix ([string]$it.toString)), $by)) }
            elseif ($it.field -eq 'Fix Version') { $ver.Add(@($at, (Ix ([string]$it.fromString)), (Ix ([string]$it.toString)), $by)) }
        }
    }
    $wl = New-Object System.Collections.Generic.List[object]
    foreach ($w in ($wls | Sort-Object { [datetime]$_.started })) { $wl.Add(@((T16 ((To-Local $w.started).ToString('s'))), (Ix (Who $w.author)), [math]::Round([double]$w.timeSpentSeconds / 3600, 2))) }
    $comps = @($f.components | ForEach-Object { $_.name }); $pod = @($comps | Where-Object { $_ -like 'POD_*' } | Select-Object -First 1)
    $asgName = if ($f.assignee) { Who $f.assignee } else { '' }
    $o = [ordered]@{ k = $iss.key; s = (Clip $f.summary 90); ty = (Ix $f.issuetype.name); p = (Ix $(if ($f.priority) { $f.priority.name } else { '' })); a = (Ix $asgName); st = (Ix $f.status.name)
        c = (T16 ((To-Local $f.created).ToString('s'))); cp = (Ix $(if ($pod.Count) { $pod[0] } elseif ($comps.Count) { $comps[0] } else { '' })); cu = [int]($comps -contains $pm.customerComponent)
        v = (@($f.fixVersions | ForEach-Object { $_.name }) -join ','); f = @($flow.ToArray()); g = @($asg.ToArray()); r = @($ver.ToArray()); w = @($wl.ToArray()) }
    $all.Add($o); if ($rosterNames.ContainsKey($asgName)) { $team.Add($o) }
    $index.Add([ordered]@{ k = $iss.key; st = $f.status.name; l = $lastAt })
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$stamp = $now.ToString('yyyy-MM-dd'); $gen = $now.ToString('s')
$file = Join-Path $OutDir "PmFlow_$stamp.json"
[IO.File]::WriteAllText($file, (ToJson ([ordered]@{ generated = $gen; teamHours = [ordered]@{ start = $pm.teamHours.start; end = $pm.teamHours.end }; dict = $dict.ToArray(); tickets = $all.ToArray() })), (New-Object Text.UTF8Encoding($false)))
$tfile = Join-Path $OutDir "PmFlowTeam_$stamp.json"
[IO.File]::WriteAllText($tfile, (ToJson ([ordered]@{ generated = $gen; teamHours = [ordered]@{ start = $pm.teamHours.start; end = $pm.teamHours.end }; dict = $dict.ToArray(); tickets = $team.ToArray() })), (New-Object Text.UTF8Encoding($false)))
[IO.File]::WriteAllText((Join-Path $OutDir "PmFlowIndex_$stamp.json"), (ToJson ([ordered]@{ generated = $gen; tickets = $index.ToArray() })), (New-Object Text.UTF8Encoding($false)))
Write-Host ("Flow for {0} tickets ({1} KB); roster subset {2} tickets ({3} KB); dictionary {4} entries" -f $all.Count, [int]((Get-Item $file).Length / 1KB), $team.Count, [int]((Get-Item $tfile).Length / 1KB), $dict.Count)
Write-Host "File: $file"