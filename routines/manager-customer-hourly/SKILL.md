---
name: manager-customer-hourly
description: Weekdays hourly 11:00-20:00: refresh customer (ZLMC/Z10LMC) data and code-review PR check on the manager page
---

Quiet refresh of Amruta's private manager page "Amla Product Manager" so the Customer tab and the code-review pull request check are current. Reply with one line. Jira is READ-ONLY: never create, edit, assign, transition or comment on Jira or Z10LMC issues. Never post anything to Z10LMC. Do not touch the team page, the Z10 Team Utilization dashboard or My Jira Inbox.

Manager page: https://claude.ai/artifact/KXxo8E1xTL9Ro3QoiLYops

Steps (the scripts read JIRA_TOKEN and JIRA_EMAIL from the user environment; never print or inspect the token):
1. & "$HOME\.claude\skills\product-manager\scripts\Get-PmCustomer.ps1"   (about 35 seconds)
2. & "$HOME\.claude\skills\product-manager\scripts\Get-PmReviewPrs.ps1"   (about 30 seconds)
3. & "$HOME\.claude\skills\product-manager\scripts\Build-PmPage.ps1" -OutFile (Join-Path (Get-Location) 'product-manager.html')
4. Read the manager artifact with the Artifact tool (action "read"), then publish product-manager.html with url = the manager page link. No capabilities, no icon, no new artifact, do not change sharing. If the publish is refused because a newer version exists, check the diff shows only the data lines differ, then publish again unchanged.
5. Reply with one line: refresh time (IST), number of customer tickets needing a reply, number of High/Critical tickets in code review with no pull request. If a step fails (for example Jira 401/403), say the error and the likely fix. Do not work around authentication.