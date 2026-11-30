<#
.SYNOPSIS  Pull request status for tickets in development, review or QA, from Jira's GitHub link (read-only, uses the Jira token only).
.DESCRIPTION
    For tickets whose status is in pm.json prStatuses (RFT-type statuses only when the ticket moved in the last prRecentDays days), reads the
    Development panel data: each linked PR's status, author, reviewers and who approved, comment count, repository, branches and last update.
    "checked" lists every ticket looked at, so the page can tell "no PR linked" from "not checked".
    No GitHub token is needed for this. Output: Documents\TeamUtilizationReports\PmPrs_<date>.json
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
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
function Jira($Method, $Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 6 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
$flowFile = Get-ChildItem $OutDir -Filter 'PmFlowIndex_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $flowFile) { throw 'Run Get-PmFlow.ps1 first.' }
$flow = [IO.File]::ReadAllText($flowFile.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$now = Get-Date; $recent = $now.AddDays(-[int]$pm.prRecentDays)
$set = @{}; foreach ($s in @($pm.prStatuses)) { $set[$s.ToLower()] = $true }
$pick = @($flow.tickets | Where-Object {
    if (-not $set.ContainsKey($_.st.ToLower())) { return $false }
    if ($_.st -match '^RFT') { return ($_.l -and [datetime]$_.l -ge $recent) }
    $true } | ForEach-Object { [pscustomobject]@{ key = $_.k; status = $_.st } })
Write-Host "Tickets to check: $($pick.Count)" -ForegroundColor Cyan
# issue ids for the dev-status API
$idOf = @{}
for ($i = 0; $i -lt $pick.Count; $i += 100) {
    $keys = (@($pick[$i..([math]::Min($i + 99, $pick.Count - 1))]) | ForEach-Object { $_.key }) -join ','
    $r = Jira POST '/rest/api/3/search/jql' @{ jql = "key in ($keys)"; fields = @('summary'); maxResults = 100 }
    foreach ($x in @($r.issues)) { $idOf[$x.key] = $x.id }
}
$prs = [ordered]@{}; $checked = New-Object System.Collections.Generic.List[string]; $n = 0
foreach ($t in $pick) {
    $n++; if ($n % 100 -eq 0) { Write-Host "  checked $n" }
    if (-not $idOf.ContainsKey($t.key)) { continue }
    try {
        $s = Jira GET "/rest/dev-status/latest/issue/summary?issueId=$($idOf[$t.key])" $null
        $checked.Add($t.key)
        if ([int]$s.summary.pullrequest.overall.count -eq 0) { continue }
        $list = @()
        foreach ($app in @($s.summary.pullrequest.byInstanceType.PSObject.Properties.Name)) {
            $d = Jira GET "/rest/dev-status/latest/issue/detail?issueId=$($idOf[$t.key])&applicationType=$([uri]::EscapeDataString($app))&dataType=pullrequest" $null
            foreach ($inst in @($d.detail)) { foreach ($p in @($inst.pullRequests)) {
                $list += [ordered]@{ id = $p.id; name = $(if ($p.name.Length -gt 80) { $p.name.Substring(0, 79) + ([string][char]0x2026) } else { $p.name }); status = $p.status; author = $p.author.name
                    reviewers = @(@($p.reviewers) | ForEach-Object { [ordered]@{ n = $_.name; a = [bool]$_.approved } }); comments = [int]$p.commentCount; url = $p.url; repo = $p.repositoryName
                    src = $p.source.branch; dst = $p.destination.branch; updated = $p.lastUpdate } } }
        }
        if ($list.Count) { $prs[$t.key] = @($list) }
    } catch { }
}
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmPrs_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); checked = @($checked.ToArray()); prs = $prs } | ConvertTo-Json -Depth 7 -Compress | Out-File $file -Encoding utf8
Write-Host ("Checked {0} tickets: {1} with at least one pull request, {2} with none" -f $checked.Count, $prs.Count, ($checked.Count - $prs.Count))
Write-Host "File: $file"
