<#
.SYNOPSIS  Builds the Product Manager page (self-contained HTML) from the latest PmPlan_<date>.json.
#>
param(
    [Parameter(Mandatory)][string]$OutFile,
    [string]$DataDir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports'),
    [string]$Template = (Join-Path $PSScriptRoot '..\dashboard\template.html')
)
$ErrorActionPreference = 'Stop'
$src = Get-ChildItem $DataDir -Filter 'PmPlan_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if (-not $src) { throw 'No PmPlan_*.json found. Run Get-PmPlan.ps1 first.' }
$json = [IO.File]::ReadAllText($src.FullName, [Text.Encoding]::UTF8)
$relSrc = Get-ChildItem $DataDir -Filter 'PmReleases_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($relSrc) { $rj = [IO.File]::ReadAllText($relSrc.FullName, [Text.Encoding]::UTF8).Trim(); $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"releases":' + $rj + '}'; Write-Host "Releases data: $($relSrc.Name)" } else { Write-Host 'No PmReleases_*.json found; Releases tab will show a notice.' }
$asSrc = Get-ChildItem $DataDir -Filter 'PmAssign_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($asSrc) { $aj = [IO.File]::ReadAllText($asSrc.FullName, [Text.Encoding]::UTF8).Trim(); $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"assign":' + $aj + '}'; Write-Host "Assign data: $($asSrc.Name)" } else { Write-Host 'No PmAssign_*.json found; Assign tab will show a notice.' }
$delSrc = Get-ChildItem $DataDir -Filter 'PmDelivered_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($delSrc) { . (Join-Path $PSScriptRoot 'PmKpi.ps1'); $kp = Get-PmKpi $delSrc.FullName
    $vj = ([ordered]@{ generated = $kp.generated; days = $kp.days; team = $kp.team; people = @($kp.people) } | ConvertTo-Json -Depth 5 -Compress)
    $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"velocity":' + $vj + '}'
    $raw = [IO.File]::ReadAllText($delSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $dl = '[' + ((@($raw.tickets) | ForEach-Object { [ordered]@{ key = $_.key; summary = $_.summary; url = $_.url; person = $_.person; bug = [bool]$_.bug; cat = $_.cat; estimate = $_.estimate; hours = $_.hours; deliveredAt = $_.deliveredAt; status = $_.status } | ConvertTo-Json -Compress }) -join ',') + ']'
    $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"deliv":' + $dl + '}'
    Write-Host "Velocity data: $($delSrc.Name) ($(@($raw.tickets).Count) tickets)" }
$vhSrc = Join-Path $DataDir 'PmVelocityHistory.json'
if (Test-Path $vhSrc) {
    $vb = Join-Path $PSScriptRoot '..\config\board.json'
    $vpm = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\config\pm.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $vtc = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\..\team-utilization\config\team.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $vts = if (@($vpm.velocityTeams).Count) { @($vpm.velocityTeams) } else { @($vpm.teams) }
    $vpp = '[' + ((@($vtc.members) | Where-Object { $vts -contains $_.team -or $_.team -eq 'Both' } | ForEach-Object { [ordered]@{ name = $_.name; team = $_.team; role = $_.role } | ConvertTo-Json -Compress }) -join ',') + ']'
    $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"vhist":' + [IO.File]::ReadAllText($vhSrc, [Text.Encoding]::UTF8).Trim() + ',"vpeople":' + $vpp + ',"vteams":' + (ConvertTo-Json @($vts) -Compress) + $(if (Test-Path $vb) { ',"vboard":' + [IO.File]::ReadAllText($vb, [Text.Encoding]::UTF8).Trim() } else { '' }) + '}'
    Write-Host "Velocity history: PmVelocityHistory.json" } else { Write-Host 'No PmVelocityHistory.json yet; the Velocity view shows a notice.' }
$flSrc = Get-ChildItem $DataDir -Filter 'PmFlow_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($flSrc) {
    $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"flow":' + [IO.File]::ReadAllText($flSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'
    $prSrc = Get-ChildItem $DataDir -Filter 'PmPrs_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
    if ($prSrc) { $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"prs":' + [IO.File]::ReadAllText($prSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}' }
    $bf = Join-Path $PSScriptRoot '..\config\board.json'
    if (Test-Path $bf) { $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"board":' + [IO.File]::ReadAllText($bf, [Text.Encoding]::UTF8).Trim() + '}' }
    $pmj = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\config\pm.json'), [Text.Encoding]::UTF8) | ConvertFrom-Json
    $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"leads":' + ($pmj.componentLeads | ConvertTo-Json -Compress) + '}'
    Write-Host "Flow data: $($flSrc.Name)"
}
$cuSrc = Get-ChildItem $DataDir -Filter 'PmCustomer_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($cuSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"customer":' + [IO.File]::ReadAllText($cuSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'; Write-Host "Customer data: $($cuSrc.Name)" } else { Write-Host 'No PmCustomer_*.json found; Customer tab will show a notice.' }
$rvSrc = Get-ChildItem $DataDir -Filter 'PmReviewPrs_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($rvSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"reviewprs":' + [IO.File]::ReadAllText($rvSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}' }
$hgSrc = Get-ChildItem $DataDir -Filter 'PmHygiene_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($hgSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"hygiene":' + [IO.File]::ReadAllText($hgSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'; Write-Host "Hygiene data: $($hgSrc.Name)" }
$ntSrc = Get-ChildItem $DataDir -Filter 'PmNotes_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($ntSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"notes":' + [IO.File]::ReadAllText($ntSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'; Write-Host "Notes data: $($ntSrc.Name)" }
$mnSrc = Get-ChildItem $DataDir -Filter 'PmMine_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($mnSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"mine":' + [IO.File]::ReadAllText($mnSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'; Write-Host "Mine data: $($mnSrc.Name)" }
$sdSrc = Get-ChildItem $DataDir -Filter 'PmStand_*.json' | Sort-Object LastWriteTime -Descending | Select-Object -First 1
if ($sdSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"stand":' + [IO.File]::ReadAllText($sdSrc.FullName, [Text.Encoding]::UTF8).Trim() + '}'; Write-Host "Stand data: $($sdSrc.Name)" }
$brp = Join-Path $PSScriptRoot '..\config\briefs.json'
if (Test-Path $brp) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"briefs":' + [IO.File]::ReadAllText($brp, [Text.Encoding]::UTF8).Trim() + '}' }
$stp = Join-Path $PSScriptRoot '..\config\mukul-style.json'
if (Test-Path $stp) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"style":' + [IO.File]::ReadAllText($stp, [Text.Encoding]::UTF8).Trim() + '}' }
$lf = Join-Path $DataDir 'Journal\Learned.json'
$lj = if (Test-Path $lf) { [IO.File]::ReadAllText($lf, [Text.Encoding]::UTF8).Trim() } else { '{"patterns":[],"decisions":[]}' }
$json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"learned":' + $lj + '}'
$rmSrc = Get-ChildItem $DataDir -Filter 'Roadmap_????-??-??.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
if ($rmSrc) { $rmj = ConvertTo-Json -InputObject ([IO.File]::ReadAllText($rmSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json) -Depth 20 -Compress; $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"roadmap":' + $rmj + '}'; Write-Host "Roadmap data: $($rmSrc.Name) ($([int]($rmj.Length / 1KB)) KB)" }
$q1Src = Get-ChildItem $DataDir -Filter 'PmQ1Roadmap_????-??-??.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
if ($q1Src) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"q1":' + (ConvertTo-Json -InputObject ([IO.File]::ReadAllText($q1Src.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json) -Depth 10 -Compress) + '}'; Write-Host "Q1 roadmap data: $($q1Src.Name)" }
$taSrc = Get-ChildItem $DataDir -Filter 'PmTurnaround_????-??-??.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
if ($taSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"turn":' + (ConvertTo-Json -InputObject ([IO.File]::ReadAllText($taSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json) -Depth 10 -Compress) + '}'; Write-Host "Turnaround data: $($taSrc.Name)" }
$pkf = Join-Path $PSScriptRoot '..\config\pod-knowledge.json'
if (Test-Path $pkf) { $pk = [IO.File]::ReadAllText($pkf, [Text.Encoding]::UTF8) | ConvertFrom-Json; $pods = [ordered]@{}; foreach ($pp in $pk.pods.PSObject.Properties) { $pods[$pp.Name] = [ordered]@{ leads = @($pp.Value.leads); architect = [string]$pp.Value.architect; ba = [string]$pp.Value.ba } }; $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"pods":' + (ConvertTo-Json -InputObject $pods -Depth 5 -Compress) + '}' }
$bfp = Join-Path $env:USERPROFILE '.claude\skills\priority-briefing\state\last-briefing.json'
if (Test-Path $bfp) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"briefing":' + (ConvertTo-Json -InputObject ([IO.File]::ReadAllText($bfp, [Text.Encoding]::UTF8) | ConvertFrom-Json) -Depth 12 -Compress) + '}'; Write-Host "Briefing data: last-briefing.json" }
$tiSrc = Get-ChildItem $DataDir -Filter 'PmTeamInputs_????-??-??.json' -ErrorAction SilentlyContinue | Sort-Object Name | Select-Object -Last 1
if ($tiSrc) { $json = $json.TrimEnd(); $json = $json.Substring(0, $json.LastIndexOf('}')).TrimEnd() + ',"teamin":' + (ConvertTo-Json -InputObject ([IO.File]::ReadAllText($tiSrc.FullName, [Text.Encoding]::UTF8) | ConvertFrom-Json) -Depth 8 -Compress) + '}'; Write-Host "Team inputs: $($tiSrc.Name)" }
$json = $json.Replace('</', '<\/').Replace([string][char]0xFFFD, '�').Replace([string][char]0x2028, ' ').Replace([string][char]0x2029, ' ')
$html = [IO.File]::ReadAllText($Template, [Text.Encoding]::UTF8)
if (-not $html.Contains('/*__DATA__*/null')) { throw 'Template marker /*__DATA__*/null not found.' }
$html = $html.Replace('/*__DATA__*/null', $json)
$frame = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\dashboard\roadmap-frame.html'), [Text.Encoding]::UTF8)
if ($frame.Contains('<!--')) { throw 'roadmap-frame.html must not contain HTML comments (they break the text holder).' }
$html = $html.Replace('/*__RMFRAME__*/', ($frame -replace '</script>', '<\/script>'))
$taFrame = [IO.File]::ReadAllText((Join-Path $PSScriptRoot '..\dashboard\turnaround-frame.html'), [Text.Encoding]::UTF8)
if ($taFrame.Contains('<!--')) { throw 'turnaround-frame.html must not contain HTML comments.' }
$html = $html.Replace('/*__TAFRAME__*/', ($taFrame -replace '</script>', '<\/script>'))
[IO.File]::WriteAllText($OutFile, $html, (New-Object Text.UTF8Encoding($false)))
Write-Host ("Built {0} from {1} ({2:N0} KB)" -f $OutFile, $src.Name, ((Get-Item $OutFile).Length / 1KB))
