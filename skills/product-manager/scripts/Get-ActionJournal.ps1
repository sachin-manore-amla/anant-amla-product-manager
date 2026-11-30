<#
.SYNOPSIS
    Daily action journal for Amruta (read-only Jira). Metadata only: time, ticket key, action type, from/to. No comment text, no descriptions.
.DESCRIPTION
    Finds what the token owner did in Jira on a day: status changes, assignee/priority/fix version changes, comments (count only), worklogs (hours only),
    and tickets created. Output: Documents\TeamUtilizationReports\Journal\Journal_<date>.json and .md. Param -Date defaults to today.
#>
param([datetime]$Date = (Get-Date).Date,
      [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports\Journal'))
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
function Get-EnvValue([string]$Name) { foreach ($s in 'Process','User','Machine') { $v = [Environment]::GetEnvironmentVariable($Name,$s); if ($v) { return $v.Trim().Trim('"',"'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$base = 'https://amla.atlassian.net'
$h = @{ Accept='application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
$me = Invoke-RestMethod -Uri "$base/rest/api/3/myself" -Headers $h
$from = $Date.Date; $to = $from.AddDays(1)
$days = [int]([datetime]::Now.Date - $from).TotalDays + 1
$jql = "updated >= -${days}d AND (reporter = currentUser() OR assignee was currentUser() OR commentedBy = currentUser() OR worklogAuthor = currentUser() OR status changed by currentUser() OR creator = currentUser()) ORDER BY updated DESC"
$items = New-Object System.Collections.Generic.List[object]; $next = $null
do { $b = @{ jql=$jql; fields=@('summary','created','creator','comment','worklog'); expand='changelog'; maxResults=100 }; if ($next) { $b.nextPageToken = $next }
     $r = Invoke-RestMethod -Method Post -Uri "$base/rest/api/3/search/jql" -Headers $h -ContentType 'application/json' -Body ($b | ConvertTo-Json -Depth 6 -Compress)
     foreach ($i in @($r.issues)) { $items.Add($i) }; $next = $r.nextPageToken } while ($next -and -not $r.isLast)
function Loc($s) { [datetime]::Parse(($s -replace '([+-]\d\d)(\d\d)$','$1:$2'), [Globalization.CultureInfo]::InvariantCulture, 'AdjustToUniversal').ToLocalTime() }
$ev = New-Object System.Collections.Generic.List[object]
foreach ($i in $items) {
    $k = $i.key
    if ($i.fields.creator.accountId -eq $me.accountId) { $t = Loc $i.fields.created; if ($t -ge $from -and $t -lt $to) { $ev.Add([ordered]@{ at=$t.ToString('s'); source='jira'; key=$k; action='created' }) } }
    foreach ($hs in @($i.changelog.histories)) { if ($hs.author.accountId -ne $me.accountId) { continue }; $t = Loc $hs.created; if ($t -lt $from -or $t -ge $to) { continue }
        foreach ($it in @($hs.items)) { if (@('status','assignee','priority','Fix Version','Sprint','labels','Component') -contains $it.field) { $ev.Add([ordered]@{ at=$t.ToString('s'); source='jira'; key=$k; action="changed $($it.field)"; from=[string]$it.fromString; to=[string]$it.toString }) } } }
    foreach ($c in @($i.fields.comment.comments)) { if ($c.author.accountId -ne $me.accountId) { continue }; $t = Loc $c.created; if ($t -ge $from -and $t -lt $to) { $ev.Add([ordered]@{ at=$t.ToString('s'); source='jira'; key=$k; action='commented' }) } }
    foreach ($w in @($i.fields.worklog.worklogs)) { if ($w.author.accountId -ne $me.accountId) { continue }; $t = Loc $w.started; if ($t -ge $from -and $t -lt $to) { $ev.Add([ordered]@{ at=$t.ToString('s'); source='jira'; key=$k; action='logged time'; hours=[math]::Round($w.timeSpentSeconds/3600,2) }) } }
}
$sorted = @($ev.ToArray() | Sort-Object at)
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$name = 'Journal_' + $from.ToString('yyyy-MM-dd')
[ordered]@{ date=$from.ToString('yyyy-MM-dd'); generated=(Get-Date).ToString('s'); events=$sorted } | ConvertTo-Json -Depth 5 | Out-File (Join-Path $OutDir "$name.json") -Encoding utf8
$md = @("# Action record $($from.ToString('ddd dd MMM yyyy'))", "", "Metadata only. No comment or message text is stored.", "")
foreach ($e in $sorted) { $line = "- $(([datetime]$e.at).ToString('HH:mm')) [$($e.source)] $($e.key) $($e.action)"; if ($e.from -or $e.to) { $line += ": $($e.from) -> $($e.to)" }; if ($e.hours) { $line += " ($($e.hours) h)" }; $md += $line }
if (-not $sorted.Count) { $md += '- Nothing recorded in Jira.' }
$md | Out-File (Join-Path $OutDir "$name.md") -Encoding utf8
Write-Host "Events: $($sorted.Count). File: $(Join-Path $OutDir "$name.md")"
