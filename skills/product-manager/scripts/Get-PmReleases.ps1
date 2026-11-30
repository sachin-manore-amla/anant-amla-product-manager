<#
.SYNOPSIS
    Release movement and lead-time data for the manager page (read-only Jira).

.DESCRIPTION
    Release types from the fixVersion digits (major.minor.sprint.hotfix):
      hotfix = 4th digit above 0 | sprint = 3rd digit above 0 and 4th = 0 | ga = x.y.0.0 (stable baseline, next GA)
    Scope: Z10 tickets in numbered versions that are unreleased or released in the last releaseWindowDays,
    open or updated in that window, plus customer (ZLMC) critical tickets. For each ticket the status history
    is turned into stage transitions (config pm.json "stages"); the page counts forward moves, moves back,
    RFT and closures for any date range, and computes lead times.
    Output: Documents\TeamUtilizationReports\PmReleases_<date>.json
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$ignJql = if (@($pm.ignoreIssueTypes).Count) { ' AND issuetype not in (' + ((@($pm.ignoreIssueTypes) | ForEach-Object { '"' + $_ + '"' }) -join ', ') + ')' } else { '' }
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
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
function Search-Jira([string]$Jql, [string[]]$Fields, [string]$Expand) {
    $all = New-Object System.Collections.Generic.List[object]; $next = $null
    do { $b = @{ jql = $Jql; fields = $Fields; maxResults = 100 }; if ($Expand) { $b.expand = $Expand }; if ($next) { $b.nextPageToken = $next }
        $r = Invoke-Jira POST '/rest/api/3/search/jql' $b; foreach ($i in @($r.issues)) { $all.Add($i) }; $next = $r.nextPageToken
        Write-Host ("  fetched {0}" -f $all.Count)
    } while ($next -and -not $r.isLast)
    $all.ToArray()
}
function Get-Paged([string]$Path, [string]$Prop) {
    $all = New-Object System.Collections.Generic.List[object]; $start = 0
    do { $r = Invoke-Jira GET "${Path}?startAt=$start&maxResults=100" $null
        $items = @($r.$Prop); foreach ($x in $items) { $all.Add($x) }; $start += $items.Count } while ($items.Count -gt 0 -and $start -lt $r.total)
    $all.ToArray()
}
$tz = [TimeZoneInfo]::FindSystemTimeZoneById($tc.capacity.timezone)
function To-Local($ts) {
    if ($null -eq $ts -or $ts -eq '') { return $null }
    $s = ([string]$ts) -replace '([+-]\d\d)(\d\d)$', '$1:$2'
    [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Parse($s, [Globalization.CultureInfo]::InvariantCulture), $tz).DateTime
}
$now = [TimeZoneInfo]::ConvertTime([DateTimeOffset]::Now, $tz).DateTime
$win = [int]$pm.releaseWindowDays
$cut = $now.Date.AddDays(-$win)

# ---- stages and versions ----------------------------------------------------------------
$stageOf = @{}; $stageNames = @(); $i = 0
foreach ($st in @($pm.stages)) { $stageNames += $st.name; foreach ($s in @($st.statuses)) { $stageOf[$s.ToLower()] = $i }; $i++ }
$idxRft = [array]::IndexOf($stageNames, 'RFT'); $idxDone = [array]::IndexOf($stageNames, 'Done'); $idxProd = [array]::IndexOf($stageNames, 'On production')
function Version-Type([string]$n) {
    if ($n -notmatch '^(\d+)\.(\d+)\.(\d+)\.(\d+)$') { return $null }
    if ([int]$Matches[4] -gt 0) { 'hotfix' } elseif ([int]$Matches[3] -gt 0) { 'sprint' } else { 'ga' }
}
$versions = @(Invoke-Jira GET "/rest/api/3/project/$($pm.project)/versions" $null | ForEach-Object { $_ })
$verInfo = @{}
foreach ($v in $versions) {
    $t = Version-Type $v.name; if (-not $t) { continue }
    $rd = if ($v.releaseDate) { [datetime]$v.releaseDate } else { $null }
    if ($v.released -and (-not $rd -or $rd -lt $cut)) { continue }
    $verInfo[$v.name] = [ordered]@{ name = $v.name; type = $t; released = [bool]$v.released; releaseDate = if ($rd) { $rd.ToString('yyyy-MM-dd') } else { $null } }
}
Write-Host "Versions in scope: $($verInfo.Count)" -ForegroundColor Cyan
$vlist = ($verInfo.Keys | ForEach-Object { '"' + $_ + '"' }) -join ', '
$cutS = $cut.ToString('yyyy-MM-dd')
$critList = (@($pm.criticalPriorities) | ForEach-Object { '"' + $_ + '"' }) -join ', '
$fields = @('summary', 'status', 'priority', 'components', 'fixVersions', 'assignee', 'created', 'resolutiondate', 'issuetype')
Write-Host 'Reading release tickets with status history...'
$relIssues = @(Search-Jira "project = $($pm.project)$ignJql AND fixVersion in ($vlist) AND (statusCategory != Done OR updated >= `"$cutS`") ORDER BY created ASC" $fields 'changelog')
Write-Host 'Reading customer critical tickets...'
$custIssues = @(Search-Jira "project = $($pm.project)$ignJql AND component = $($pm.customerComponent) AND priority in ($critList) AND (statusCategory != Done OR updated >= `"$cutS`") ORDER BY created ASC" $fields 'changelog')
$seen = @{}; $issues = New-Object System.Collections.Generic.List[object]
foreach ($iss in @($relIssues) + @($custIssues)) { if (-not $seen.ContainsKey($iss.key)) { $seen[$iss.key] = $true; $issues.Add($iss) } }
Write-Host "Tickets: $($issues.Count)"

function Day([datetime]$d) { $d.ToString('yyyy-MM-dd') }
function Lead($a, $b) { if ($a -and $b) { [math]::Round(([datetime]$b - [datetime]$a).TotalDays, 1) } else { $null } }
$tickets = New-Object System.Collections.Generic.List[object]; $n = 0
foreach ($iss in $issues) {
    $n++; if ($n % 200 -eq 0) { Write-Host "  processed $n" }
    $f = $iss.fields
    $hist = @($iss.changelog.histories)
    if ($iss.changelog.total -gt $hist.Count) { $hist = @(Get-Paged "/rest/api/3/issue/$($iss.key)/changelog" 'values') }
    $created = To-Local $f.created
    $tr = New-Object System.Collections.Generic.List[object]
    foreach ($h in ($hist | Sort-Object { [datetime]$_.created })) {
        foreach ($it in @($h.items)) {
            if ($it.field -ne 'status') { continue }
            $fi = if ($it.fromString -and $stageOf.ContainsKey($it.fromString.ToLower())) { $stageOf[$it.fromString.ToLower()] } else { -1 }
            $ti = if ($it.toString -and $stageOf.ContainsKey($it.toString.ToLower())) { $stageOf[$it.toString.ToLower()] } else { -1 }
            $tr.Add(@((Day (To-Local $h.created)), $fi, $ti))
        }
    }
    $firstTo = { param($min) $x = @($tr.ToArray() | Where-Object { $_[2] -ge $min } | Select-Object -First 1); if ($x.Count) { $x[0][0] } else { $null } }
    $rft = & $firstTo $idxRft
    $prod = & $firstTo $idxProd
    $done = $null; $d = @($tr.ToArray() | Where-Object { $_[2] -eq $idxDone } | Select-Object -First 1); if ($d.Count) { $done = $d[0][0] } elseif ($f.resolutiondate) { $done = Day (To-Local $f.resolutiondate) }
    $vn = @($f.fixVersions | ForEach-Object { $_.name })
    $vt = @($vn | Where-Object { Version-Type $_ })
    $rel = $null; $rtype = 'none'
    foreach ($ty in 'hotfix', 'sprint', 'ga') { $m = @($vt | Where-Object { (Version-Type $_) -eq $ty } | Select-Object -First 1); if ($m.Count) { $rel = $m[0]; $rtype = $ty; break } }
    $comps = @($f.components | ForEach-Object { $_.name })
    $pr = if ($f.priority) { $f.priority.name } else { '' }
    $cur = if ($stageOf.ContainsKey($f.status.name.ToLower())) { $stageOf[$f.status.name.ToLower()] } else { -1 }
    $tickets.Add([ordered]@{
        key = $iss.key; summary = $(if ($f.summary.Length -gt 90) { $f.summary.Substring(0, 89) + ([string][char]0x2026) } else { $f.summary }); url = "$BaseUrl/browse/$($iss.key)"
        priority = $pr; critical = (@($pm.criticalPriorities) -contains $pr); customer = ($comps -contains $pm.customerComponent)
        assignee = if ($f.assignee) { $f.assignee.displayName } else { '' }; status = $f.status.name; stage = $cur
        release = $rel; type = $rtype; versions = $vt; created = (Day $created); rft = $rft; prod = $prod; done = $done
        leadRft = Lead $created $rft; leadDone = Lead $created $(if ($prod) { $prod } else { $done }); open = ($f.status.statusCategory.key -ne 'done')
        moves = @($tr.ToArray() | Where-Object { $_[0] -ge $cutS })
    })
}
$relTypes = @{}; foreach ($t in $tickets) { if ($t.release) { $relTypes[$t.release] = $true } }
$vout = @($verInfo.Values | Where-Object { $relTypes.ContainsKey($_.name) } | Sort-Object { $_.name })

New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$out = Join-Path $OutDir ("PmReleases_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); windowDays = $win; stages = @($stageNames); idx = [ordered]@{ rft = $idxRft; prod = $idxProd; done = $idxDone}
    versions = $vout; tickets = @($tickets.ToArray()) } | ConvertTo-Json -Depth 8 -Compress | Out-File $out -Encoding utf8
Write-Host ("Versions {0} | tickets {1} (hotfix {2}, sprint {3}, GA {4}, none {5}) | customer critical {6}" -f $vout.Count, $tickets.Count,
    @($tickets | Where-Object type -eq 'hotfix').Count, @($tickets | Where-Object type -eq 'sprint').Count, @($tickets | Where-Object type -eq 'ga').Count, @($tickets | Where-Object type -eq 'none').Count, @($tickets | Where-Object { $_.customer -and $_.critical }).Count)
Write-Host "File: $out"
try { & (Join-Path $PSScriptRoot 'Get-PmReleaseHygiene.ps1') | Out-Null } catch { }
