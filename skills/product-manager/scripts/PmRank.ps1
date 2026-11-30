# Priority rule agreed with Amruta (16 Oct 2026, updated 6 Nov 2026). Dot-sourced by Get-PmPlan.ps1, Get-PmAssign.ps1 and Build-PmTeamPage.ps1.
#   1. Release group: hotfix release (fixVersion 4th digit above 0, or a -HotFix status) on top, then sprint or GA release, then tickets
#      with no release (no fix version, or only a Priority Backlog / Wishlist bucket) last.
#   2. Hotfix: customer (ZLMC), breaking change, must needed, Tags Priority 1, the rest; then Jira priority.
#   3. Sprint and no release, defects (Bug / Defect): flagged first, ordered must needed, breaking change, Tags Priority 1 (several flags rank
#      above one); then Jira priority, so a Critical outranks a High with the same flags; then defects raised against a story or task,
#      then other defects, then new development.
#   4. New development (Story, Task, Sub-task) is ranked by release and Jira priority; it is recommended only once it is in Ready for Dev.
#   5. Then customer, then the newest ticket first.
# Labels and Tags are matched without regard to case, spaces or dashes (Must-Needed, must needed and MustNeeded are the same).
function Get-NormTag([string]$s) { ($s.ToLowerInvariant() -replace '[^a-z0-9]', '') }
function Test-MustNeeded($labels) { [bool]@(@($labels) | Where-Object { (Get-NormTag $_) -eq 'mustneeded' }).Count }
function Test-BreakingLabel($labels) { [bool]@(@($labels) | Where-Object { (Get-NormTag $_) -match '^breaking(change|changes)?$' }).Count }
function Test-Priority1([string]$tags) { [bool]@(($tags -split '[,;|]') | Where-Object { (Get-NormTag $_) -in 'priority1', 'p1' }).Count }
function Test-NoRelease($t) { $v = @(@($t.versions) | Where-Object { $_ -and $_ -notmatch '(?i)priority backlog|wishlist' }); -not $t.hotfix -and $v.Count -eq 0 }
function Add-RuleKey($t, $pm) {
    $isBug = @($pm.bugIssueTypes) -contains $t.type
    $underStory = $isBug -and (@($pm.storyParentTypes) -contains $t.parentType)
    $p1 = [bool]$t.p1
    if ($t.hotfix) {
        $tier = if ($t.customer) { 0 } elseif ($t.breaking) { 1 } elseif ($t.mustNeeded) { 2 } elseif ($p1) { 3 } else { 4 }
        $label = @('Hotfix release, customer ticket', 'Hotfix release, breaking change', 'Hotfix release, must needed', 'Hotfix release, Priority 1', 'Hotfix release')[$tier]
        $group = 0; $weight = 0; $kind = 0
    } else {
        $weight = $(if ($isBug) { 4 * [int][bool]$t.mustNeeded + 2 * [int][bool]$t.breaking + [int]$p1 } else { 0 })
        $tier = if ($weight -gt 0) { 0 } else { 1 }
        $kind = if ($weight -gt 0) { 0 } elseif ($underStory) { 0 } elseif ($isBug) { 1 } else { 2 }
        $nr = Test-NoRelease $t
        $what = if ($weight -gt 0) { @(@('must needed', 'breaking change', 'Priority 1') | Where-Object { ($_ -eq 'must needed' -and $t.mustNeeded) -or ($_ -eq 'breaking change' -and $t.breaking) -or ($_ -eq 'Priority 1' -and $p1) }) -join ' + ' } elseif ($underStory) { 'defect against a story or task' } elseif ($isBug) { 'other defect' } else { 'new development' }
        if ($weight -gt 0) { $what += ' defect' }
        $label = $(if ($nr) { 'No release, ' } else { 'Sprint release, ' }) + $what
        $group = $(if ($nr) { 2 } else { 1 })
    }
    $t.ruleGroup = $group; $t.ruleTier = $tier; $t.ruleFlags = $weight; $t.ruleKind = $kind
    $t.createdTicks = ([datetime]$t.created).Ticks / 1e9; $t.rule = $label
}
function Get-RuleKeyArray($t) { @([double]$t.ruleGroup, [double]$t.ruleTier, -[double]$t.ruleFlags, [double]$t.priorityIdx, [double]$t.ruleKind, $(if ($t.customer) { 0.0 } else { 1.0 }), -[double]$t.createdTicks) }
function Compare-Rule($a, $b) { $x = Get-RuleKeyArray $a; $y = Get-RuleKeyArray $b; for ($i = 0; $i -lt $x.Count; $i++) { if ($x[$i] -lt $y[$i]) { return -1 }; if ($x[$i] -gt $y[$i]) { return 1 } }; 0 }
function Sort-ByRule($list) {
    @($list | Sort-Object @{ e = { $_.ruleGroup } }, @{ e = { $_.ruleTier } }, @{ e = { -$_.ruleFlags } }, @{ e = { $_.priorityIdx } }, @{ e = { $_.ruleKind } }, @{ e = { if ($_.customer) { 0 } else { 1 } } }, @{ e = { -$_.createdTicks } })
}
