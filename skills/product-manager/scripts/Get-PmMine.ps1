<#
.SYNOPSIS
    Tickets assigned to Amruta, with who assigned them and when, and which ones are new since she last acknowledged (read-only Jira).
.DESCRIPTION
    JQL: assignee = currentUser() AND resolution = Unresolved (issue type Idea ignored). The changelog gives the last assignee change to her
    (assignedAt, assignedBy). A ticket is "new" when its key is not in config\mine-seen.json (the page lists it until she acknowledges it, and
    seen state is only written with -MarkSeen). -Notify prints one line per new ticket for the scheduled watcher.
    Output: Documents\TeamUtilizationReports\PmMine_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$SeenPath = (Join-Path $PSScriptRoot '..\config\mine-seen.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports'),
    [switch]$MarkSeen
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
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
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
$me = Invoke-Jira GET '/rest/api/3/myself' $null; $myId = $me.accountId
$ign = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
$jql = "assignee = currentUser() AND resolution = Unresolved$ign ORDER BY updated DESC"
$r = Invoke-Jira POST '/rest/api/3/search/jql' @{ jql = $jql; fields = @('summary', 'status', 'priority', 'issuetype', 'components', 'fixVersions', 'reporter', 'created', 'updated', 'labels'); expand = 'changelog'; maxResults = 100 }
$seen = @{}; $seenExists = Test-Path $SeenPath
if ($seenExists) { $sj = [IO.File]::ReadAllText($SeenPath, [Text.Encoding]::UTF8) | ConvertFrom-Json; foreach ($k in @($sj.keys)) { $seen[[string]$k] = $true } }
$items = @()
foreach ($i in @($r.issues)) {
    $f = $i.fields; $at = $null; $by = $null
    foreach ($h in @($i.changelog.histories)) { foreach ($it in @($h.items)) { if ($it.field -eq 'assignee' -and $it.to -eq $myId) { $t = To-Local $h.created; if (-not $at -or $t -gt $at) { $at = $t; $by = [string]$h.author.displayName } } } }
    if (-not $at) { $at = To-Local $f.created; $by = [string]$f.reporter.displayName }
    $items += [pscustomobject][ordered]@{
        key = $i.key; url = "$BaseUrl/browse/$($i.key)"; summary = [string]$f.summary; status = [string]$f.status.name; priority = [string]$f.priority.name
        type = [string]$f.issuetype.name; components = @($f.components | ForEach-Object { $_.name }); fixVersions = @($f.fixVersions | ForEach-Object { $_.name })
        assignedAt = $at.ToString('yyyy-MM-ddTHH:mm:ss'); assignedBy = $by; ageHours = [math]::Round(($now - $at).TotalHours, 1)
        isNew = (-not $seen.ContainsKey($i.key) -and $by -ne [string]$me.displayName)
    }
}
$items = @($items | Sort-Object assignedAt -Descending)

$out = [ordered]@{ generated = $now.ToString('yyyy-MM-ddTHH:mm:ss'); total = $items.Count; newCount = @($items | Where-Object { $_.isNew }).Count; items = $items }
$file = Join-Path $OutDir ('PmMine_{0}.json' -f $now.ToString('yyyy-MM-dd'))
[IO.File]::WriteAllText($file, ($out | ConvertTo-Json -Depth 6), (New-Object Text.UTF8Encoding($false)))
if ($MarkSeen -or -not $seenExists) {
    $keys = if ($MarkSeen) { @($items | ForEach-Object { $_.key }) } else { @($items | Where-Object { $_.ageHours -gt 12 } | ForEach-Object { $_.key }) }
    [IO.File]::WriteAllText($SeenPath, (([ordered]@{ updated = $now.ToString('yyyy-MM-ddTHH:mm:ss'); keys = $keys }) | ConvertTo-Json), (New-Object Text.UTF8Encoding($false)))
}
foreach ($n in @($items | Where-Object { $_.isNew })) { Write-Host ("NEW: {0} [{1}/{2}] {3} - assigned by {4} at {5}" -f $n.key, $n.priority, $n.status, $n.summary, $n.assignedBy, $n.assignedAt) }
Write-Host ("Assigned to you: {0}, new: {1}. {2}" -f $out.total, $out.newCount, $file)
