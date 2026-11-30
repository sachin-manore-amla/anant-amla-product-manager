# Anant: Amla Product Manager

Anant is the Product Manager agent for the Tech Bridge, Tech Rocket and DB Team (Jira project Z10). It builds two claude.ai artifacts from Jira (read-only, apart from approved comments and assignments):

- **Manager page** ("Amla Product Manager", private to the owner): decisions, people, queue, customer tickets, releases, roadmap, notes.
- **Team page** ("Amla Team Plan", shared with the team): My day, board, live movement, daily standup guide and standup room, POD move requests.

## Layout

| Path | What it is |
|---|---|
| `agents/anant.md` | The Claude Code agent definition (name `anant`). |
| `routines/*/SKILL.md` | The scheduled tasks (routines) that keep the pages fresh: `daily-product-manager-plan`, `team-board-refresh`, `manager-customer-hourly`, `pm-flow-daily`, `anant-daily-action-record`. |
| `skills/product-manager/SKILL.md` | The skill: rules, files and refresh steps. |
| `skills/product-manager/DECISIONS.md` | Standing rules and the decision log. |
| `skills/product-manager/scripts/` | PowerShell: Jira pulls (`Get-Pm*.ps1`), page builders (`Build-PmPage.ps1`, `Build-PmTeamPage.ps1`), ranking (`PmRank.ps1`), assignment and comment posting (approval only). |
| `skills/product-manager/dashboard/` | HTML templates of the two pages (`template.html` = manager, `team-template.html` = team). The data is embedded at build time. |
| `skills/product-manager/config/` | `pm.example.json`, `pod-knowledge.example.json`, `board.json`, empty `leave`/`notes` examples. |

## What is NOT in this repo (on purpose)

- Secrets: Jira credentials come from the user environment variables `JIRA_TOKEN` and `JIRA_EMAIL`. Nothing is stored in files.
- People data: the real `pm.json` and `pod-knowledge.json` carry Atlassian account IDs; here they are replaced by `<ATLASSIAN_ACCOUNT_ID>`. Copy the example to `config/pm.json` and fill the IDs.
- Shared roster: scripts read `../team-utilization/config/team.json` (roster, holidays, default estimates). It belongs to the separate team-utilization skill.
- Runtime data and learned notes (`PmPlan_*.json`, journals, `briefs.json`, `notes.json`, `mukul-style.json`, `mine-seen.json`), and the built pages (they embed Jira data).
- Other agents and routines of the same owner (utilization, priority briefing, inbox, backup, delivery report).

## Also in this repo

- Roadmap tab: Q1 2027 section (scripts/Get-PmQ1Roadmap.ps1, label Q1-2027 by team) and Turnaround tab (scripts/Get-PmTurnaround.ps1, Dev Start to QA Closure per month, run on demand).
- Client tier badge (Znode Client field) in config/pm.json (clientField, clientTiers).
- Standup guide fixes, Fix version columns and the Tech Lead badge in dashboard/team-template.html.

## Rebuild a page

```powershell
& skills\product-manager\scripts\Get-PmPlan.ps1          # about 2 minutes
& skills\product-manager\scripts\Build-PmPage.ps1 -OutFile product-manager.html
& skills\product-manager\scripts\Build-PmTeamPage.ps1 -OutFile team-plan.html
```

Publish the HTML with the Artifact tool to the page URLs in `pm.json` (`pageUrl`, `teamPageUrl`). Nothing is sent to anyone without the owner's approval.