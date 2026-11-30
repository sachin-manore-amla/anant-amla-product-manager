<#
.SYNOPSIS  Release hygiene for the Releases tab (read-only). Checks that sprint and hotfix versions have release dates and follow the cadence.
.DESCRIPTION
    Sprint versions (10.x.y.0, y >= 1) follow a 14-day cadence anchored on pm.json sprintAnchor (the sprint in progress).
    Hotfix versions (10.x.0.n, n >= 1) only need a release date and must not be overdue.
    Flags: no date, overdue, all tickets done but not released, sprint dates not 14 days apart, hotfix dated before an earlier hotfix, empty open version, released without a date.
    Output: Documents\TeamUtilizationReports\PmHygiene_<date>.json. Never writes to Jira.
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
function Invoke-Jira([string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 6 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
function Count-Jql([string]$jql) { try { [int](Invoke-Jira POST '/rest/api/3/search/approximate-count' @{ jql = $jql }).count } catch { -1 } }
$today = (Get-Date).Date; $now = Get-Date
$an = $pm.sprintAnchor; $av = [version]$an.version; $train = "$($av.Major).$($av.Minor)"; $aStart = [datetime]$an.start; $days = [int]$an.days; $aPatch = $av.Build
$vers = @(Invoke-Jira GET "/rest/api/3/project/$($pm.project)/versions" $null | ForEach-Object { $_ })
function Get-Type([string]$n) { if ($n -match '^\d+\.\d+\.0\.0$') { 'ga' } elseif ($n -match '^\d+\.\d+\.0\.[1-9]\d*$') { 'hotfix' } elseif ($n -match '^\d+\.\d+\.[1-9]\d*\.0$') { 'sprint' } else { 'other' } }
function Get-Vkey([string]$n) { try { [version]$n } catch { [version]'0.0.0.0' } }
$pick = @($vers | Where-Object { $_.name -match '^10\.\d+\.\d+\.\d+$' -and -not $_.archived -and (Get-Type $_.name) -ne 'other' -and ((-not $_.released -and ((Get-Vkey $_.name).Major -eq 10) -and ((Get-Vkey $_.name).Minor -le ($av.Minor + 1))) -or ($_.released -and $_.releaseDate -and [datetime]$_.releaseDate -ge $today.AddDays(-45)) -or ($_.released -and -not $_.releaseDate -and $_.name -like "$train.*")) } | Sort-Object { Get-Vkey $_.name })
$rows = New-Object System.Collections.Generic.List[object]
foreach ($v in $pick) {
    $type = Get-Type $v.name; $kv = Get-Vkey $v.name
    $total = Count-Jql "project = $($pm.project) AND fixVersion = `"$($v.name)`" AND issuetype != Idea"
    $done = if ($total -gt 0) { Count-Jql "project = $($pm.project) AND fixVersion = `"$($v.name)`" AND issuetype != Idea AND statusCategory = Done" } else { 0 }
    $rd = if ($v.releaseDate) { [datetime]$v.releaseDate } else { $null }
    $ws = $null; $we = $null
    if ($type -eq 'sprint' -and "$($kv.Major).$($kv.Minor)" -eq $train) { $ws = $aStart.AddDays($days * ($kv.Build - $aPatch)); $we = $ws.AddDays($days - 1) }
    $rows.Add([ordered]@{ name = $v.name; type = $type; released = [bool]$v.released; releaseDate = $(if ($rd) { $rd.ToString('yyyy-MM-dd') } else { '' }); total = $total; done = $done; open = $(if ($total -ge 0) { $total - $done } else { -1 })
            windowStart = $(if ($ws) { $ws.ToString('yyyy-MM-dd') } else { '' }); windowEnd = $(if ($we) { $we.ToString('yyyy-MM-dd') } else { '' }); inProgress = [bool]($ws -and $today -ge $ws -and $today -le $we); flags = @(); _rd = $rd; _ws = $ws; _we = $we; _k = $kv })
}
function Flag($r, $kind, $sev, $text) { $r.flags += , ([ordered]@{ kind = $kind; sev = $sev; text = $text }) }
foreach ($r in $rows) {
    if ($r.type -eq 'ga') { continue }
    if (-not $r.released) {
        if (-not $r._rd) {
            $sev = 'red'; $ctx = ''
            if ($r._ws -and $r._ws -gt $today.AddDays(1)) { $sev = 'amber'; $ctx = " (sprint starts $($r._ws.ToString('d MMM')))" }
            elseif ($r._we -and $r._we -lt $today) { $ctx = " (sprint window ended $($r._we.ToString('d MMM')), $($r.open) ticket(s) still open)" }
            elseif ($r.inProgress) { $ctx = ' (sprint in progress)' }
            if ($r.total -eq 0) { $sev = 'grey' }
            Flag $r 'no-date' $sev ('No release date' + $ctx)
        } elseif ($r._rd -lt $today) { Flag $r 'overdue' 'red' ("Due $($r._rd.ToString('d MMM')), $([int]($today - $r._rd).TotalDays) day(s) overdue and not released") }
        if ($r.total -gt 0 -and $r.open -eq 0) { Flag $r 'finished' 'amber' "All $($r.total) tickets are done. Mark the version as released." }
        if ($r.total -eq 0) { Flag $r 'empty' 'grey' 'No tickets. Remove or archive it if it is not needed.' }
    } elseif (-not $r._rd) { Flag $r 'released-no-date' 'grey' 'Released without a release date.' }
}
# sprint cadence: consecutive dated sprint versions should be exactly $days apart
$sp = @($rows | Where-Object { $_.type -eq 'sprint' -and $_._rd } | Sort-Object { $_._k })
for ($k = 1; $k -lt $sp.Count; $k++) { $d = [int]($sp[$k]._rd - $sp[$k - 1]._rd).TotalDays; if ($d -ne $days) { Flag $sp[$k] 'cadence' 'amber' "Dated $($sp[$k]._rd.ToString('d MMM')), $d days after $($sp[$k - 1].name) ($($sp[$k - 1]._rd.ToString('d MMM'))). The cadence is $days days." } }
# hotfix order: an open hotfix must not be dated before an earlier hotfix
$hf = @($rows | Where-Object { $_.type -eq 'hotfix' -and $_._rd } | Sort-Object { $_._k })
for ($k = 1; $k -lt $hf.Count; $k++) { if (-not $hf[$k].released -and $hf[$k]._rd -lt $hf[$k - 1]._rd) { Flag $hf[$k] 'order' 'amber' "Dated before $($hf[$k - 1].name) ($($hf[$k - 1]._rd.ToString('d MMM')))." } }
$cur = @($rows | Where-Object { $_.inProgress } | Select-Object -First 1)
$out = @($rows | ForEach-Object { $o = [ordered]@{}; foreach ($kk in $_.Keys) { if ($kk -notlike '_*') { $o[$kk] = $_[$kk] } }; $o })
$sum = [ordered]@{ noDate = @($out | Where-Object { @($_.flags | Where-Object { $_.kind -eq 'no-date' -and $_.sev -ne 'grey' }).Count }).Count; overdue = @($out | Where-Object { @($_.flags | Where-Object { $_.kind -eq 'overdue' }).Count }).Count
    cadence = @($out | Where-Object { @($_.flags | Where-Object { $_.kind -in 'cadence', 'order' }).Count }).Count; finished = @($out | Where-Object { @($_.flags | Where-Object { $_.kind -eq 'finished' }).Count }).Count; ok = @($out | Where-Object { -not @($_.flags | Where-Object { $_.sev -in 'red', 'amber' }).Count -and -not $_.released }).Count }
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmHygiene_" + $now.ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = $now.ToString('s'); today = $today.ToString('yyyy-MM-dd'); train = $train; sprintDays = $days; current = $(if ($cur.Count) { $cur[0].name } else { '' }); currentWindow = $(if ($cur.Count) { "$($cur[0].windowStart) to $($cur[0].windowEnd)" } else { '' }); anchorAssumed = $true; summary = $sum; versions = $out } | ConvertTo-Json -Depth 6 -Compress | Out-File $file -Encoding utf8
Write-Host ("Hygiene: {0} versions | no date {1} | overdue {2} | off cadence {3} | finished not released {4}" -f $out.Count, $sum.noDate, $sum.overdue, $sum.cadence, $sum.finished)
Write-Host "File: $file"
