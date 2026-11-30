<#
.SYNOPSIS
    Tickets in code review and whether a pull request exists (read-only Jira, uses Jira's GitHub link, no GitHub token).
.DESCRIPTION
    Finds roster tickets whose status is a code review status, how long they have been there (working time is computed on the page),
    and the pull requests linked to them (status, reviewers, approvals, comments). Pattern watched: ticket in Code Review but no
    pull request raised yet. Output: Documents\TeamUtilizationReports\PmReviewPrs_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
. (Join-Path $PSScriptRoot 'PmFetch.ps1')
trap { Set-FetchStatus 'Code Review PR check' $false $_.Exception.Message; break }
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
Assert-JiraAuth $BaseUrl $headers
function Jira($Method, $Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 6 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) { $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'; [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime }
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
$roster = @{}; foreach ($m in $tc.members) { if ((@($pm.teams) -contains $m.team -or $m.team -eq 'Both') -and $m.role -ne 'BA') { $roster[$m.accountId] = $m.name } }
$ids = ($roster.Keys | ForEach-Object { '"' + $_ + '"' }) -join ', '
$ign = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
$reviewRe = '^(code review|final review|in review)(-hotfix)?$'
$b = @{ jql = "project = $($pm.project)$ign AND assignee in ($ids) AND status in (""Code Review"", ""Code Review-HotFix"", ""In Review"", ""Final Review"") ORDER BY updated DESC"; fields = @('summary', 'status', 'priority', 'assignee', 'components', 'fixVersions', 'issuetype'); expand = 'changelog'; maxResults = 100 }
$r = Jira POST '/rest/api/3/search/jql' $b
$items = New-Object System.Collections.Generic.List[object]
foreach ($i in @($r.issues)) {
    $f = $i.fields
    $since = $null
    foreach ($h in @($i.changelog.histories)) { foreach ($it in @($h.items)) { if ($it.field -eq 'status' -and $it.toString -eq $f.status.name) { $t = To-Local $h.created; if (-not $since -or $t -gt $since) { $since = $t } } } }
    $prs = @(); $count = 0
    try {
        $s = Jira GET "/rest/dev-status/latest/issue/summary?issueId=$($i.id)" $null
        $count = [int]$s.summary.pullrequest.overall.count
        if ($count -gt 0) { foreach ($app in @($s.summary.pullrequest.byInstanceType.PSObject.Properties.Name)) {
            $d = Jira GET "/rest/dev-status/latest/issue/detail?issueId=$($i.id)&applicationType=$([uri]::EscapeDataString($app))&dataType=pullrequest" $null
            foreach ($inst in @($d.detail)) { foreach ($p in @($inst.pullRequests)) {
                $prs += [ordered]@{ id = ([string]$p.id).TrimStart('#'); status = $p.status; author = $p.author.name; comments = [int]$p.commentCount; url = $p.url; repo = $p.repositoryName
                    reviewers = @(@($p.reviewers) | ForEach-Object { [ordered]@{ n = $_.name; a = [bool]$_.approved } }); updated = $p.lastUpdate } } } } }
    } catch { Write-Host "PR check failed for $($i.key): $($_.Exception.Message)" }
    $items.Add([ordered]@{ key = $i.key; url = "$BaseUrl/browse/$($i.key)"; summary = $(if ($f.summary.Length -gt 100) { $f.summary.Substring(0, 99) + ([string][char]0x2026) } else { $f.summary }); status = $f.status.name; priority = $f.priority.name
        assignee = $(if ($f.assignee -and $roster.ContainsKey($f.assignee.accountId)) { $roster[$f.assignee.accountId] } elseif ($f.assignee) { $f.assignee.displayName } else { '' })
        comp = [string](@($f.components | ForEach-Object { $_.name } | Where-Object { $_ -like 'POD_*' } | Select-Object -First 1)); hotfix = [bool](@($f.fixVersions | Where-Object { $_.name -match '\.0\.[1-9]' }).Count); versions = @(@($f.fixVersions) | ForEach-Object { [string]$_.name } | Where-Object { $_ })
        since = $(if ($since) { $since.ToString('s') } else { '' }); prCount = $count; prs = @($prs) })
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmReviewPrs_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); items = @($items.ToArray()) } | ConvertTo-Json -Depth 7 -Compress | Out-File $file -Encoding utf8
Write-Host ("In code review {0} | with no pull request {1}" -f $items.Count, @($items | Where-Object { $_.prCount -eq 0 }).Count)
Write-Host "File: $file"
Set-FetchStatus 'Code Review PR check' $true
