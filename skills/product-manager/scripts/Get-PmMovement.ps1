<#
.SYNOPSIS
    Ticket movement for the individual and team views, and the "log your time" nudges (read-only Jira).

.DESCRIPTION
    Events (last 2 days): status changes (time, ticket, from, to, who) and worklogs (time, ticket, who, hours), for tickets assigned to the roster
    now, plus tickets that moved into Available For QA / RFT / RFT-HotFix in the last 3 days (they are often handed to QA afterwards).
    Nudges: each move into a nudge status (pm.json nudgeStatuses) by a roster member in the last 3 days, and whether that person has since logged
    a worklog WITH a comment on the ticket. The page shows the nudge until they have.
    Output: Documents\TeamUtilizationReports\PmMovement_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
trap { Set-FetchStatus 'Movement feed' $false $_.Exception.Message; break }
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
$roster = @{}; foreach ($m in $tc.members) { if (@($pm.teams) -contains $m.team -or $m.team -eq 'Both') { $roster[$m.accountId] = $m.name } }
$ids = ($roster.Keys | ForEach-Object { '"' + $_ + '"' }) -join ', '
$nudgeSet = @{}; foreach ($s in @($pm.nudgeStatuses)) { $nudgeSet[$s.ToLower()] = $true }
$nudgeList = (@($pm.nudgeStatuses) | ForEach-Object { '"' + $_ + '"' }) -join ', '
$evFrom = $now.AddDays(-2); $nuFrom = $now.AddDays(-3)
$fields = @('summary', 'status', 'assignee', 'worklog')
Write-Host 'Reading recently updated tickets with history...' -ForegroundColor Cyan
$a = @(Search-Jira "project = $($pm.project)$ignJql AND assignee in ($ids) AND updated >= -2d ORDER BY updated DESC" $fields 'changelog')
$b = @(Search-Jira "project = $($pm.project)$ignJql AND status changed to ($nudgeList) AFTER -3d ORDER BY updated DESC" $fields 'changelog')
$seen = @{}; $issues = New-Object System.Collections.Generic.List[object]
foreach ($i in @($a) + @($b)) { if (-not $seen.ContainsKey($i.key)) { $seen[$i.key] = $true; $issues.Add($i) } }
Write-Host "Tickets: $($issues.Count)"
$events = New-Object System.Collections.Generic.List[object]; $nudges = New-Object System.Collections.Generic.List[object]
foreach ($iss in $issues) {
    $f = $iss.fields
    $hist = @($iss.changelog.histories); if ($iss.changelog.total -gt $hist.Count) { $hist = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values') }
    $wls = @($f.worklog.worklogs); if ($f.worklog.total -gt $wls.Count) { $wls = @(Get-Paged "/rest/api/3/issue/$($iss.key)/worklog" 'worklogs') }
    $url = "$BaseUrl/browse/$($iss.key)"; $sum = Clip $f.summary 90
    $asg = if ($f.assignee) { if ($roster.ContainsKey($f.assignee.accountId)) { $roster[$f.assignee.accountId] } else { $f.assignee.displayName } } else { '' }
    foreach ($h in $hist) {
        $at = To-Local $h.created; if ($at -lt $nuFrom) { continue }
        foreach ($it in @($h.items)) {
            if ($it.field -ne 'status') { continue }
            $byId = $h.author.accountId; $byName = $(if ($roster.ContainsKey($h.author.accountId)) { $roster[$h.author.accountId] } else { $h.author.displayName })
            if ($at -ge $evFrom) { $events.Add([ordered]@{ type = 'status'; at = $at.ToString('s'); key = $iss.key; summary = $sum; url = $url; from = $it.fromString; to = $it.toString; by = $byName; byRoster = $roster.ContainsKey($byId); assignee = $asg }) }
            if ($nudgeSet.ContainsKey(([string]$it.toString).ToLower()) -and $roster.ContainsKey($byId)) {
                $logged = @($wls | Where-Object { $_.author.accountId -eq $byId -and (To-Local $_.created) -ge $at.AddHours(-2) -and $_.comment -and ((($_.comment | ConvertTo-Json -Depth 10 -Compress) -match '"text":"[^"]')) }).Count -gt 0
                $anyW = @($wls | Where-Object { $_.author.accountId -eq $byId -and (To-Local $_.created) -ge $at.AddHours(-2) }).Count -gt 0
                $nudges.Add([ordered]@{ person = $roster[$byId]; key = $iss.key; summary = $sum; url = $url; to = $it.toString; at = $at.ToString('s'); logged = $logged; loggedNoComment = ($anyW -and -not $logged) })
            }
        }
    }
    foreach ($w in $wls) {
        $at = To-Local $w.created; if ($at -lt $evFrom) { continue }
        $events.Add([ordered]@{ type = 'worklog'; at = $at.ToString('s'); key = $iss.key; summary = $sum; url = $url; by = $(if ($roster.ContainsKey($w.author.accountId)) { $roster[$w.author.accountId] } else { $w.author.displayName }); byRoster = $roster.ContainsKey($w.author.accountId); hours = [math]::Round([double]$w.timeSpentSeconds / 3600, 1); assignee = $asg })
    }
}
# keep only the latest nudge per ticket and person
$nu = @($nudges.ToArray() | Sort-Object { [datetime]$_.at } -Descending | Group-Object { $_['person'] + '|' + $_['key'] } | ForEach-Object { $_.Group | Select-Object -First 1 })
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmMovement_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); events = @($events.ToArray() | Sort-Object { [datetime]$_.at } -Descending); nudges = $nu } | ConvertTo-Json -Depth 6 -Compress | Out-File $file -Encoding utf8
Write-Host ("Events {0} | nudges {1} ({2} still waiting for a worklog with a comment)" -f $events.Count, $nu.Count, @($nu | Where-Object { -not $_['logged'] }).Count)
Write-Host "File: $file"
Set-FetchStatus 'Movement feed' $true
