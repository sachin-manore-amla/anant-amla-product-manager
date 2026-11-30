<#
.SYNOPSIS
    Anant's learning store (local file only, never touches Jira, Outlook or Teams).
.DESCRIPTION
    File: Documents\TeamUtilizationReports\Journal\Learned.json  { patterns: [...], decisions: [...] }
    Actions:
      -Action Show
      -Action AddPattern    -Text "one generic line"                 (status starts as 'proposed'; duplicates are skipped)
      -Action SetPattern    -Id <n> -Status confirmed|rejected|proposed   (only after Amruta says so in chat)
      -Action AddDecision   -Topic "..." -Proposed "..." -Outcome approved|changed|declined [-Note "..."]
    Stores no email text, no names outside the roster, no files.
#>
param([Parameter(Mandatory)][ValidateSet('Show', 'AddPattern', 'SetPattern', 'AddDecision')][string]$Action,
      [string]$Text, [int]$Id, [ValidateSet('proposed', 'confirmed', 'rejected')][string]$Status,
      [string]$Topic, [string]$Proposed, [ValidateSet('approved', 'changed', 'declined')][string]$Outcome, [string]$Note = '',
      [string]$Dir = (Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports\Journal'))
$ErrorActionPreference = 'Stop'
New-Item -ItemType Directory -Force -Path $Dir | Out-Null
$f = Join-Path $Dir 'Learned.json'
$d = if (Test-Path $f) { Get-Content $f -Raw -Encoding UTF8 | ConvertFrom-Json } else { [pscustomobject]@{ patterns = @(); decisions = @() } }
$pat = New-Object System.Collections.Generic.List[object]; foreach ($p in @($d.patterns)) { if ($p) { $pat.Add($p) } }
$dec = New-Object System.Collections.Generic.List[object]; foreach ($x in @($d.decisions)) { if ($x) { $dec.Add($x) } }
$today = (Get-Date).ToString('yyyy-MM-dd')
switch ($Action) {
    'AddPattern' { if (-not $Text) { throw 'Text required' }
        if (@($pat | Where-Object { $_.text -eq $Text }).Count) { Write-Host 'Already noted.' } else {
            $n = if ($pat.Count) { ($pat | Measure-Object id -Maximum).Maximum + 1 } else { 1 }
            $pat.Add([pscustomobject]@{ id = $n; text = $Text; status = 'proposed'; noted = $today; decided = '' }); Write-Host "Added pattern $n (proposed)." } }
    'SetPattern' { $p = $pat | Where-Object { $_.id -eq $Id } | Select-Object -First 1; if (-not $p) { throw "No pattern $Id" }
        $p.status = $Status; $p.decided = $today; Write-Host "Pattern $Id is now $Status." }
    'AddDecision' { if (-not $Topic -or -not $Proposed -or -not $Outcome) { throw 'Topic, Proposed, Outcome required' }
        $dec.Add([pscustomobject]@{ at = $today; topic = $Topic; proposed = $Proposed; outcome = $Outcome; note = $Note }); Write-Host 'Decision logged.' }
    'Show' { }
}
$out = [pscustomobject]@{ patterns = @($pat.ToArray()); decisions = @($dec.ToArray()) }
if ($Action -ne 'Show') { ($out | ConvertTo-Json -Depth 5) | Out-File $f -Encoding utf8 }
Write-Host ("Patterns {0} (confirmed {1}, proposed {2}) | decisions {3}" -f $pat.Count, @($pat | Where-Object status -eq 'confirmed').Count, @($pat | Where-Object status -eq 'proposed').Count, $dec.Count)
