<#
.SYNOPSIS  Read-only. Joins Amruta's saved notes (config\notes.json) with the Jira ticket, works out whom to tag by component, and lists open tickets with no component.
.DESCRIPTION
    For every note: reads the ticket, finds its POD component, and builds a draft comment that tags the assignee, the component lead and (when the ticket still needs an approach) the architect.
    When the component is missing, there are two PODs, or no lead is mapped, the note gets an "ask" so Anant asks Amruta whom to tag instead of guessing.
    Also lists open Z10 tickets created in the last 14 days that have no component (Sachin Karekar's release housekeeping is counted but hidden).
    Writes Documents\TeamUtilizationReports\PmNotes_<date>.json. Never writes to Jira.
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$NotesPath = (Join-Path $PSScriptRoot '..\config\notes.json'),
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
    if ($null -ne $Body) { $p.ContentType = 'application/json; charset=utf-8'; $p.Body = [Text.Encoding]::UTF8.GetBytes(($Body | ConvertTo-Json -Depth 10 -Compress)) }
    for ($try = 1; ; $try++) { try { return Invoke-RestMethod @p } catch { $code = if ($_.Exception.Response) { [int]$_.Exception.Response.StatusCode } else { 0 }; if ($code -eq 429 -and $try -lt 5) { Start-Sleep -Seconds (2 * $try); continue }; throw } }
}
$memId = @{}; foreach ($m in $tc.members) { $memId[[string]$m.name] = [string]$m.accountId }
$baByTeam = @{}; foreach ($m in $tc.members) { if ($m.role -eq 'BA') { $baByTeam[[string]$m.team] = [string]$m.name } }
$podTeam = @{}; foreach ($tn in @($tc.teams.PSObject.Properties.Name)) { if ($tn -eq 'DB Team') { continue }; foreach ($c in @($tc.teams.$tn.components)) { if (-not $podTeam.ContainsKey($c)) { $podTeam[$c] = $tn } } }
$arch0 = [string]@($pm.architects)[0]
$focus = @($pm.customerPods)
$know = $null; $kp = Join-Path $PSScriptRoot '..\config\pod-knowledge.json'; if (Test-Path $kp) { $know = [IO.File]::ReadAllText($kp, [Text.Encoding]::UTF8) | ConvertFrom-Json; foreach ($q in $know.accountIds.PSObject.Properties) { $memId[$q.Name] = [string]$q.Value } }
$out = New-Object System.Collections.Generic.List[object]
$notes = @(); if (Test-Path $NotesPath) { $notes = @([IO.File]::ReadAllText($NotesPath, [Text.Encoding]::UTF8) | ConvertFrom-Json) }
foreach ($n in $notes) {
    try { $i = Invoke-Jira GET "/rest/api/3/issue/$($n.key)?fields=summary,status,assignee,reporter,components,fixVersions,priority,issuetype,created,comment" $null } catch { continue }
    $f = $i.fields
    $pods = @(@($f.components) | ForEach-Object { $_.name } | Where-Object { $_ -like 'POD_*' })
    $st = [string]$f.status.name; $asg = if ($f.assignee -and $f.assignee.displayName -ne 'Amruta Pardeshi') { [string]$f.assignee.displayName } else { '' }
    $ask = ''; $tags = New-Object System.Collections.Generic.List[string]
    if ($pods.Count -eq 0) { $ask = "This ticket has no component. Which component is it, so I can tag the right lead?" }
    elseif ($pods.Count -gt 1) { $ask = "This ticket has two components ($($pods -join ' and ')). Whom should I tag?" }
    else {
        $lead = [string]$pm.componentLeads.($pods[0]); $pk = if ($know) { $know.pods.($pods[0]) } else { $null }; $arch0 = if ($pk) { [string]$pk.architect } else { [string]@($pm.architects)[0] }
        if ($pk -and $pk.uncertain) { $ask = [string]$pk.uncertain }
        elseif (-not $lead) { $ask = "No lead is mapped for $($pods[0]). Whom should I tag?" }
        else {
            if ($asg) { $tags.Add($asg) }
            if ($lead -ne $asg) { $tags.Add($lead) }
            if ($st -match '^(Backlog|Open|To Do|Reopened|Analysis|Feedback)$' -and $arch0 -and $arch0 -ne $asg -and $arch0 -ne $lead) { $tags.Add($arch0) }
            if (-not $asg) { $ba = if ($pk) { [string]$pk.ba } else { [string]$baByTeam[[string]$podTeam[$pods[0]]] }; if ($ba -and -not $tags.Contains($ba)) { $tags.Add($ba) } }
        }
    }
    $men = @($tags | Where-Object { $memId.ContainsKey($_) } | ForEach-Object { [ordered]@{ name = $_; id = $memId[$_] } })
    $draft = ''
    if (-not $ask -and $men.Count) {
        $ask2 = if ($st -match '^(Backlog|Open|To Do|Reopened|Analysis|Feedback|Ready for Dev)') { 'Please share the approach and the expected completion date so we can plan it in time.' } else { 'Please confirm it will be ready in time.' }
        $draft = "Hello " + (($men | ForEach-Object { '@' + $_.name }) -join ' ') + ", " + [string]$n.msg + " $ask2 Thanks!"
    }
    $out.Add([ordered]@{ key = $n.key; url = "$BaseUrl/browse/$($n.key)"; summary = [string]$f.summary; status = $st; priority = [string]$f.priority.name; type = [string]$f.issuetype.name; pods = @($pods); inFocus = [bool](@($pods | Where-Object { $focus -contains $_ }).Count); assignee = $asg
            fix = ((@($f.fixVersions) | ForEach-Object { $_.name }) -join ', '); created = [string]$f.created; reporter = [string]$f.reporter.displayName; comments = [int]$f.comment.total
            note = [ordered]@{ source = [string]$n.source; date = [string]$n.date; raw = [string]$n.raw; msg = [string]$n.msg }; tags = @($tags.ToArray()); draft = $draft; mentions = @($men); ask = $ask })
}
$jql = 'project = Z10 AND created >= -14d AND component is EMPTY AND issuetype != Idea AND statusCategory != Done ORDER BY created DESC'
$nc = @(); $r = Invoke-Jira POST '/rest/api/3/search/jql' @{ jql = $jql; fields = @('summary', 'issuetype', 'status', 'priority', 'reporter', 'assignee', 'created'); maxResults = 100 }
foreach ($x in @($r.issues)) { $sugL = @(); if ($know -and -not ([string]$x.fields.summary -match ('(?i)(' + $know.outOfScope + ')'))) { foreach ($pn in $know.pods.PSObject.Properties) { if ([string]$x.fields.summary -match ('(?i)(' + $pn.Value.keywords + ')')) { $sugL += $pn.Name } } }; $sug = ($sugL -join ' or '); $nc += [ordered]@{ suggest = $sug; key = $x.key; url = "$BaseUrl/browse/$($x.key)"; summary = [string]$x.fields.summary; type = [string]$x.fields.issuetype.name; status = [string]$x.fields.status.name; priority = [string]$x.fields.priority.name; reporter = [string]$x.fields.reporter.displayName; assignee = $(if ($x.fields.assignee) { [string]$x.fields.assignee.displayName } else { '' }); created = [string]$x.fields.created } }
$hidden = @($nc | Where-Object { $_.reporter -eq 'Sachin Karekar' }); $shown = @($nc | Where-Object { $_.reporter -ne 'Sachin Karekar' -and $_.suggest }); $other = @($nc | Where-Object { $_.reporter -ne 'Sachin Karekar' -and -not $_.suggest })
New-Item -ItemType Directory -Force -Path $OutDir | Out-Null
$file = Join-Path $OutDir ("PmNotes_" + (Get-Date).ToString('yyyy-MM-dd') + '.json')
[ordered]@{ generated = (Get-Date).ToString('s'); notes = @($out.ToArray()); nocomp = @($shown); nocompHidden = $hidden.Count; nocompOther = $other.Count } | ConvertTo-Json -Depth 7 -Compress | Out-File $file -Encoding utf8
Write-Host ("Notes {0} | no-component tickets shown {1}, hidden housekeeping {2}" -f $out.Count, $shown.Count, $hidden.Count)
Write-Host "File: $file"
