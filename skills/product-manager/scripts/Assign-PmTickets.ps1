<#
.SYNOPSIS
    Assigns approved tickets in Jira. The ONLY thing this changes is the assignee. Dry run unless -Execute is given.

.DESCRIPTION
    Run this only after Amruta has approved in chat, naming ids ("assign 1, 3 and 5"), a component ("assign all for POD_Search")
    or "assign all". It reads the latest PmAssign_<date>.json, and for each selected ticket:
      - skips it unless it is STILL assigned to the token owner and STILL in an assign status (Backlog), so nothing that
        changed since the recommendation is overwritten;
      - sets the assignee with PUT /issue/{key}/assignee. No comment, no status change, no notification override
        (Jira sends its usual assignee notification only).
    Every change is appended to Documents\TeamUtilizationReports\AssignLog_<date>.json.
.EXAMPLE
    .\Assign-PmTickets.ps1 -Ids 1,3,5            # dry run
    .\Assign-PmTickets.ps1 -Ids 1,3,5 -Execute   # after approval
    .\Assign-PmTickets.ps1 -Component POD_Search -Execute
    .\Assign-PmTickets.ps1 -Ids 2 -Override @{ 'Z10-41093' = 'Sonu Kumar' } -Execute
#>
param(
    [int[]]$Ids,
    [string]$Component,
    [switch]$All,
    [hashtable]$Override = @{},
    [switch]$Execute,
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
if (-not $Ids -and -not $Component -and -not $All) { throw 'Say what was approved: -Ids 1,3,5 or -Component <name> or -All.' }
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$headers = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
function Invoke-Jira([string]$Method, [string]$Path, $Body) {
    $p = @{ Method = $Method; Uri = "$BaseUrl$Path"; Headers = $headers }
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 5 -Compress)) }
    Invoke-RestMethod @p
}
$asg = Get-ChildItem $OutDir -Filter 'PmAssign_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
$pln = Get-ChildItem $OutDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $asg -or -not $pln) { throw 'Run Get-PmPlan.ps1 and Get-PmAssign.ps1 first.' }
$a = [IO.File]::ReadAllText($asg.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$plan = [IO.File]::ReadAllText($pln.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
$accountOf = @{}; foreach ($p in $plan.people) { $accountOf[$p.name] = $p.accountId }
$me = Invoke-Jira GET '/rest/api/3/myself' $null
$sel = @($a.tickets | Where-Object { ($All) -or ($Ids -and $Ids -contains $_.id) -or ($Component -and $_.component -eq $Component) })
if (-not $sel.Count) { throw 'No tickets matched what was approved.' }
$log = @(); $changed = 0
foreach ($t in $sel) {
    $who = if ($Override.ContainsKey($t.key)) { [string]$Override[$t.key] } elseif ($t.rec) { $t.rec.person } else { $null }
    if (-not $who) { Write-Host ("SKIP {0}: no recommended person ({1})" -f $t.key, $t.note); continue }
    if (-not $accountOf.ContainsKey($who)) { Write-Host ("SKIP {0}: {1} is not in the roster" -f $t.key, $who); continue }
    $live = Invoke-Jira GET "/rest/api/3/issue/$($t.key)?fields=assignee,status" $null
    $cur = if ($live.fields.assignee) { $live.fields.assignee.accountId } else { $null }
    if ($cur -ne $me.accountId -or @($pm.assignStatuses) -notcontains $live.fields.status.name) {
        Write-Host ("SKIP {0}: changed since the recommendation (assignee {1}, status {2})" -f $t.key, $(if ($live.fields.assignee) { $live.fields.assignee.displayName } else { 'none' }), $live.fields.status.name); continue
    }
    if ($Execute) {
        Invoke-Jira PUT "/rest/api/3/issue/$($t.key)/assignee" @{ accountId = $accountOf[$who] } | Out-Null
        $changed++; Write-Host ("ASSIGNED {0} to {1}" -f $t.key, $who)
        $log += [ordered]@{ at = (Get-Date).ToString('s'); id = $t.id; key = $t.key; from = $me.displayName; to = $who; component = $t.component }
    } else { Write-Host ("DRY RUN  {0} would go to {1}  ({2})" -f $t.key, $who, $t.summary) }
}
if ($Execute -and $log.Count) {
    $lf = Join-Path $OutDir ("AssignLog_" + (Get-Date).ToString('yyyy-MM-dd') + '.json')
    $old = @(); if (Test-Path $lf) { $old = @([IO.File]::ReadAllText($lf, [Text.Encoding]::UTF8) | ConvertFrom-Json | ForEach-Object { $_ }) }
    (@($old) + @($log)) | ConvertTo-Json -Depth 4 | Out-File $lf -Encoding utf8
    Write-Host "Changed $changed ticket(s). Log: $lf"
} elseif (-not $Execute) { Write-Host 'Dry run only. Nothing was changed. Add -Execute after approval.' }
