# Records whether each Jira fetch worked, so the team page can show a warning when one failed.
# Dot-sourced by Get-PmPlan, Get-PmStand, Get-PmLeave, Get-PmMovement and Get-PmReviewPrs.
# Output: Documents\TeamUtilizationReports\PmFetch.json  { updated, items: { <name>: { ok, at, message } } }
# Never write tokens or headers into the message: only the exception text, shortened.
function Set-FetchStatus([string]$Name, [bool]$Ok, [string]$Message = '') {
    try {
        $dir = Join-Path ([Environment]::GetFolderPath('MyDocuments')) 'TeamUtilizationReports'
        if (-not (Test-Path $dir)) { New-Item -ItemType Directory -Force $dir | Out-Null }
        $f = Join-Path $dir 'PmFetch.json'
        $items = [ordered]@{}
        if (Test-Path $f) { $o = [IO.File]::ReadAllText($f, [Text.Encoding]::UTF8) | ConvertFrom-Json; if ($o -and $o.items) { foreach ($p in $o.items.PSObject.Properties) { $items[$p.Name] = $p.Value } } }
        $m = ''
        if (-not $Ok) { $m = ($Message -replace '\s+', ' ').Trim(); if ($m.Length -gt 160) { $m = $m.Substring(0, 160) } }
        $items[$Name] = [ordered]@{ ok = $Ok; at = (Get-Date).ToString('s'); message = $m }
        [ordered]@{ updated = (Get-Date).ToString('s'); items = $items } | ConvertTo-Json -Depth 5 | Set-Content $f -Encoding UTF8
    } catch { }
}

# Jira treats an invalid token as an anonymous user and returns EMPTY search results instead of an error.
# Call this right after the headers are built so a bad or expired token fails loudly before any file is written.
function Assert-JiraAuth($BaseUrl, $Headers) {
    try { $r = Invoke-RestMethod -Uri "$BaseUrl/rest/api/3/myself" -Headers $Headers -Method Get }
    catch { throw "Jira rejected the credentials or could not be reached ($($_.Exception.Message))" }
    if (-not $r.accountId) { throw 'Jira did not return the signed-in user, so the token is probably invalid or expired.' }
}