# KPIs from PmDelivered_<date>.json. Dot-sourced by the page builders.
#   Delivered = moved into RFT or later. Bug velocity: bugs and defects. Development velocity: Tasks and Sub-tasks (not under a bug);
#   Stories are not counted (their estimate is the roll-up of their sub-tasks).
#   Earned hours = sum of the ORIGINAL ESTIMATES of what was delivered. Logged = hours the credited person logged on those tickets.
#   Efficiency = earned / logged (100% = on estimate, above = faster than estimated).
function Get-PmKpi($deliveredPath, $capacityHoursPerDay = 7) {
    $dj = [IO.File]::ReadAllText($deliveredPath, [Text.Encoding]::UTF8) | ConvertFrom-Json
    $gen = [datetime]$dj.generated; $today = $gen.Date
    $d7from = $today.AddDays(-6); $p7from = $today.AddDays(-13); $p7to = $today.AddDays(-7)
    $people = @{}
    foreach ($t in @($dj.tickets)) {
        $n = $t.person; if (-not $people.ContainsKey($n)) { $people[$n] = [ordered]@{ name = $n; d7 = 0; b7 = 0; p7 = 0; d28 = 0; h7 = 0.0
            bugN = 0; bugEarned = 0.0; bugLogged = 0.0; bugEarnedPrev = 0.0; bugEarned28 = 0.0
            devN = 0; devEarned = 0.0; devLogged = 0.0; devEarnedPrev = 0.0; devEarned28 = 0.0 } }
        $d = [datetime]$t.deliveredAt; $p = $people[$n]; $est = [double]$t.estimate; $hrs = [double]$t.hours
        $p.d28++
        if ($t.cat -eq 'bug') { $p.bugEarned28 += $est } elseif ($t.cat -eq 'dev') { $p.devEarned28 += $est }
        if ($d -ge $d7from) {
            $p.d7++; if ($t.bug) { $p.b7++ }; $p.h7 += $hrs
            if ($t.cat -eq 'bug') { $p.bugN++; $p.bugEarned += $est; $p.bugLogged += $hrs } elseif ($t.cat -eq 'dev') { $p.devN++; $p.devEarned += $est; $p.devLogged += $hrs }
        } elseif ($d -ge $p7from -and $d -le $p7to) {
            $p.p7++; if ($t.cat -eq 'bug') { $p.bugEarnedPrev += $est } elseif ($t.cat -eq 'dev') { $p.devEarnedPrev += $est }
        }
    }
    $weeks = [double]$dj.days / 7
    $list = @($people.Values | ForEach-Object {
        $_.avg4 = [math]::Round($_.d28 / $weeks, 1); $_.h7 = [math]::Round($_.h7, 1)
        $_.bugEff = if ($_.bugLogged -gt 0) { [math]::Round(100 * $_.bugEarned / $_.bugLogged) } else { $null }
        $_.devEff = if ($_.devLogged -gt 0) { [math]::Round(100 * $_.devEarned / $_.devLogged) } else { $null }
        $_.bugAvg4 = [math]::Round($_.bugEarned28 / $weeks, 1); $_.devAvg4 = [math]::Round($_.devEarned28 / $weeks, 1)
        foreach ($k in 'bugEarned', 'bugLogged', 'bugEarnedPrev', 'devEarned', 'devLogged', 'devEarnedPrev', 'bugEarned28', 'devEarned28') { $_[$k] = [math]::Round($_[$k], 1) }
        $_.capacityPct = [math]::Round(100 * ($_.bugEarned + $_.devEarned) / (5 * $capacityHoursPerDay))
        [pscustomobject]$_ })
    $sum = { param($k) [math]::Round((($list | Measure-Object $k -Sum).Sum), 1) }
    $team = [ordered]@{ d7 = (& $sum 'd7'); b7 = (& $sum 'b7'); p7 = (& $sum 'p7'); h7 = (& $sum 'h7'); avg4 = [math]::Round((($list | Measure-Object d28 -Sum).Sum) / $weeks, 1)
        bugEarned = (& $sum 'bugEarned'); bugLogged = (& $sum 'bugLogged'); devEarned = (& $sum 'devEarned'); devLogged = (& $sum 'devLogged'); bugEarnedPrev = (& $sum 'bugEarnedPrev'); devEarnedPrev = (& $sum 'devEarnedPrev'); bugAvg4 = (& $sum 'bugAvg4'); devAvg4 = (& $sum 'devAvg4') }
    $team.bugEff = if ($team.bugLogged -gt 0) { [math]::Round(100 * $team.bugEarned / $team.bugLogged) } else { $null }
    $team.devEff = if ($team.devLogged -gt 0) { [math]::Round(100 * $team.devEarned / $team.devLogged) } else { $null }
    foreach ($k in 'd7', 'b7', 'p7') { if ($null -eq $team[$k]) { $team[$k] = 0 } }
    $topBug = @($list | Where-Object { $_.bugEarned -gt 0 } | Sort-Object @{ e = { -$_.bugEarned } }, @{ e = { -$_.b7 } } | Select-Object -First 3 | ForEach-Object { [ordered]@{ name = $_.name; earned = $_.bugEarned; eff = $_.bugEff; n = $_.bugN } })
    $topDev = @($list | Where-Object { $_.devEarned -gt 0 } | Sort-Object @{ e = { -$_.devEarned } }, @{ e = { -$_.devN } } | Select-Object -First 3 | ForEach-Object { [ordered]@{ name = $_.name; earned = $_.devEarned; eff = $_.devEff; n = $_.devN } })
    $top = @($list | Where-Object { $_.d7 -gt 0 } | Sort-Object @{ e = { -$_.d7 } }, @{ e = { -$_.b7 } }, @{ e = { -$_.h7 } } | Select-Object -First 3 | ForEach-Object { [ordered]@{ name = $_.name; d7 = $_.d7; b7 = $_.b7 } })
    [ordered]@{ generated = $dj.generated; days = $dj.days; team = $team; top = $top; topBug = $topBug; topDev = $topDev; people = $list; recent = @($dj.tickets | Where-Object { [datetime]$_.deliveredAt -ge $d7from }) }
}
