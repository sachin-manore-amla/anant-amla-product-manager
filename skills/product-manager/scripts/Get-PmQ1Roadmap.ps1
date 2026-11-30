<#
.SYNOPSIS
    Product roadmap, Q1 2027 section for the manager page: every Jira ticket with the label Q1-2027, grouped by team. Read-only.
.DESCRIPTION
    Rules agreed with Amruta (19 Nov 2026):
      Items    all Jira tickets with the exact label "Q1-2027" (any issue type, any status).
      Team     from the POD_ components on the ticket, using the roster's team-to-component map (team.json). A ticket whose PODs belong to no
               roster team is "No team". Nothing is guessed: a ticket with PODs in two teams is listed under each of them and marked.
      Shown    key, summary, type, status, priority, components, fix version, assignee, parent (key, summary, type).
      Refresh  with the daily plan (daily-product-manager-plan), merged by Build-PmPage.ps1 as D.q1.
    Output: Documents\TeamUtilizationReports\PmQ1Roadmap_<date>.json
#>
param(
    [string]$Label = 'Q1-2027',
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
function Invoke-Jira([string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if (($code -eq 429 -or $code -ge 500) -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
# component -> teams, from the roster (a component can belong to more than one team, e.g. POD_Reports)
$compTeams = @{}
foreach ($t in $tc.teams.PSObject.Properties) { foreach ($c in @($t.Value.components)) { if (-not $compTeams.ContainsKey($c)) { $compTeams[$c] = New-Object System.Collections.Generic.List[string] }; $compTeams[$c].Add($t.Name) } }
$teamOrder = @($tc.teams.PSObject.Properties | ForEach-Object { $_.Name })

$jql = "labels = `"$Label`" ORDER BY priority DESC, created ASC"
$fields = @('summary', 'issuetype', 'status', 'priority', 'components', 'fixVersions', 'assignee', 'parent', 'labels', 'created')
$issues = New-Object System.Collections.Generic.List[object]; $next = $null
do { $b = @{ jql = $jql; fields = $fields; maxResults = 100 }; if ($next) { $b.nextPageToken = $next }
    $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $issues.Add($i) }; $next = $r.nextPageToken } while ($next -and -not $r.isLast)
Write-Host ("Tickets with label {0}: {1}" -f $Label, $issues.Count)

$items = New-Object System.Collections.Generic.List[object]
foreach ($i in $issues) {
    $f = $i.fields; $comps = @($f.components | ForEach-Object { [string]$_.name })
    $teams = @($comps | Where-Object { $compTeams.ContainsKey($_) } | ForEach-Object { $compTeams[$_] } | Select-Object -Unique)
    $items.Add([ordered]@{
        key = [string]$i.key; url = "$BaseUrl/browse/$($i.key)"; summary = ([string]$f.summary).Trim(); type = [string]$f.issuetype.name
        status = [string]$f.status.name; statusCategory = [string]$f.status.statusCategory.name; priority = $(if ($f.priority) { [string]$f.priority.name } else { '' })
        components = $comps; versions = @(@($f.fixVersions) | ForEach-Object { [string]$_.name } | Where-Object { $_ })
        assignee = $(if ($f.assignee) { [string]$f.assignee.displayName } else { '' })
        parent = $(if ($f.parent) { [ordered]@{ key = [string]$f.parent.key; summary = ([string]$f.parent.fields.summary).Trim(); type = [string]$f.parent.fields.issuetype.name } } else { $null })
        teams = @($teams); created = ([string]$f.created).Substring(0, 10) })
}
$groups = New-Object System.Collections.Generic.List[object]
foreach ($tn in @($teamOrder) + @('No team')) {
    $mine = @($items | Where-Object { if ($tn -eq 'No team') { @($_.teams).Count -eq 0 } else { @($_.teams) -contains $tn } })
    if ($mine.Count) { $groups.Add([ordered]@{ team = $tn; keys = @($mine | ForEach-Object { $_.key }) }) }
}
$multi = @($items | Where-Object { @($_.teams).Count -gt 1 })
$out = [ordered]@{ generated = (Get-Date).ToString('s'); label = $Label; jql = "labels = `"$Label`""; baseUrl = $BaseUrl; count = $items.Count; items = @($items.ToArray()); groups = @($groups.ToArray()); multiTeam = @($multi | ForEach-Object { $_.key }) }
if (-not (Test-Path $OutDir)) { New-Item -ItemType Directory -Force $OutDir | Out-Null }
$file = Join-Path $OutDir ("PmQ1Roadmap_{0}.json" -f (Get-Date -Format 'yyyy-MM-dd'))
[IO.File]::WriteAllText($file, ($out | ConvertTo-Json -Depth 8), [Text.UTF8Encoding]::new($false))
Write-Host ("Groups: " + (($groups | ForEach-Object { "$($_.team)=$(@($_.keys).Count)" }) -join ', ') + " | in more than one team: $($multi.Count)")
Write-Host "File: $file"
