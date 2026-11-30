<#
.SYNOPSIS
    Posts ONE comment on a Z10LMC (customer) or Z10 ticket. The only comment-writing script. Run only after Amruta approved the exact text (28 Oct 2026: Z10 comments allowed for approved 2-hour follow-ups).
.DESCRIPTION
    Default is a DRY RUN: checks the ticket exists, is in project Z10LMC or Z10, that the token owner may add comments, and prints what would be posted.
    Add -Post to really post. Only plain text and mentions, only Z10LMC-<number> or Z10-<number>, one ticket per call. Nothing else is changed on the ticket.
#>
param([Parameter(Mandatory)][ValidatePattern('^Z10(LMC)?-\d+$')][string]$Key, [Parameter(Mandatory)][string]$Text, [switch]$Post, [string]$MentionsJson = '[]',
      [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'))
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$Text = $Text.Trim(); if ($Text.Length -lt 5) { throw 'Comment text is empty.' }; if ($Text.Length -gt 3000) { throw 'Comment text is longer than 3000 characters.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$h = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
$i = Invoke-RestMethod -Uri "$BaseUrl/rest/api/3/issue/${Key}?fields=summary,status,assignee,project" -Headers $h
if (@('Z10LMC', 'Z10') -notcontains $i.fields.project.key) { throw "Refused: $Key is not in project Z10LMC or Z10." }
$perm = Invoke-RestMethod -Uri "$BaseUrl/rest/api/3/mypermissions?permissions=ADD_COMMENTS&issueKey=$Key" -Headers $h
$can = [bool]$perm.permissions.ADD_COMMENTS.havePermission
Write-Host "Ticket:   $Key  $($i.fields.summary)"
Write-Host "Status:   $($i.fields.status.name)   Assignee: $(if ($i.fields.assignee) { $i.fields.assignee.displayName } else { 'unassigned' })"
Write-Host "May comment: $can"
Write-Host "Comment text:"; Write-Host $Text
if (-not $can) { throw "The token owner may not add comments on $Key." }
if (-not $Post) { Write-Host "`nDRY RUN. Nothing was posted. Re-run with -Post after Amruta approves."; return }
$men = @(); try { $men = @($MentionsJson | ConvertFrom-Json) } catch { $men = @() }
function To-Nodes([string]$s) {
    $nodes = New-Object System.Collections.Generic.List[object]; $pos = 0
    $pat = (@($men | Sort-Object { $_.name.Length } -Descending | Where-Object { $_.name -and $_.id } | ForEach-Object { '@' + [regex]::Escape($_.name) }) -join '|')
    if ($pat) { foreach ($m in [regex]::Matches($s, $pat, 'IgnoreCase')) {
            if ($m.Index -gt $pos) { $nodes.Add(@{ type = 'text'; text = $s.Substring($pos, $m.Index - $pos) }) }
            $who = @($men | Where-Object { '@' + $_.name -ieq $m.Value } | Select-Object -First 1)
            $nodes.Add(@{ type = 'mention'; attrs = @{ id = [string]$who[0].id; text = $m.Value } }); $pos = $m.Index + $m.Length } }
    if ($pos -lt $s.Length) { $nodes.Add(@{ type = 'text'; text = $s.Substring($pos) }) }
    $nodes.ToArray()
}
$paras = @(($Text -split "(\r?\n){2,}") | Where-Object { $_.Trim() -and $_ -notmatch '^\r?\n$' })
$content = @($paras | ForEach-Object { @{ type = 'paragraph'; content = @(To-Nodes $_.Trim()) } })
$body = @{ body = @{ type = 'doc'; version = 1; content = $content } } | ConvertTo-Json -Depth 10 -Compress
$r = Invoke-RestMethod -Method Post -Uri "$BaseUrl/rest/api/3/issue/$Key/comment" -Headers $h -ContentType 'application/json; charset=utf-8' -Body ([Text.Encoding]::UTF8.GetBytes($body))
Write-Host "`nPOSTED comment $($r.id) on $Key at $(Get-Date -Format 'yyyy-MM-dd HH:mm')."
