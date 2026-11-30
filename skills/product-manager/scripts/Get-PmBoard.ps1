<#
.SYNOPSIS  Reads the column-to-status mapping of the team's Jira board and saves it to config\board.json (read-only).
.DESCRIPTION
    Board: config pm.json "boardId" (7097, Tech Bridge Sprint Board). If Jira cannot be reached, the last saved board.json is kept.
#>
param(
    [string]$ConfigPath = (Join-Path $PSScriptRoot '..\config\pm.json'),
    [string]$TeamConfigPath = (Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'),
    [string]$OutPath = (Join-Path $PSScriptRoot '..\config\board.json')
)
$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$pm = Get-Content $ConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
$tc = Get-Content $TeamConfigPath -Raw -Encoding UTF8 | ConvertFrom-Json
function Get-EnvValue([string]$Name) { foreach ($s in 'Process', 'User', 'Machine') { $v = [Environment]::GetEnvironmentVariable($Name, $s); if ($v) { return $v.Trim().Trim('"', "'") } }; $null }
$token = Get-EnvValue 'JIRA_TOKEN'; $email = Get-EnvValue 'JIRA_EMAIL'
if (-not $token -or -not $email) { throw 'JIRA_TOKEN and JIRA_EMAIL must be set.' }
$BaseUrl = $tc.jira.baseUrl.TrimEnd('/')
$h = @{ Accept = 'application/json'; Authorization = 'Basic ' + [Convert]::ToBase64String([Text.Encoding]::ASCII.GetBytes("${email}:$token")) }
try {
    $board = Invoke-RestMethod -Uri "$BaseUrl/rest/agile/1.0/board/$($pm.boardId)" -Headers $h
    $cfg = Invoke-RestMethod -Uri "$BaseUrl/rest/agile/1.0/board/$($pm.boardId)/configuration" -Headers $h
    $nameOf = @{}; foreach ($s in @(Invoke-RestMethod -Uri "$BaseUrl/rest/api/3/status" -Headers $h | ForEach-Object { $_ })) { $nameOf[[string]$s.id] = $s.name }
    $cols = foreach ($c in @($cfg.columnConfig.columns)) { [ordered]@{ name = $c.name; statuses = @(@($c.statuses) | ForEach-Object { $nameOf[[string]$_.id] } | Where-Object { $_ }) } }
    [ordered]@{ boardId = $pm.boardId; name = $board.name; generated = (Get-Date).ToString('s'); columns = @($cols) } | ConvertTo-Json -Depth 5 | Out-File $OutPath -Encoding utf8
    Write-Host ("Board '{0}' ({1}): {2} columns saved to {3}" -f $board.name, $pm.boardId, @($cols).Count, $OutPath)
} catch {
    if (Test-Path $OutPath) { Write-Host "Board read failed ($($_.Exception.Message)); keeping the saved mapping." } else { throw }
}
