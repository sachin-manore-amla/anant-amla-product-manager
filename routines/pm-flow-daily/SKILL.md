---
name: pm-flow-daily
description: Weekdays ~09:20: pull ticket flow history and pull request status (Jira only) so both pages' Live movement is complete at 10:05
---

Run the two slow read-only data pulls for the Amla Product Manager pages. Do NOT build or publish anything; the 10:05 daily plan task builds and publishes. Jira is READ-ONLY: never create, edit, assign, transition or comment on Jira issues. Reply with two lines at most.

Steps (each as a separate command with a 10-minute timeout; the scripts read JIRA_TOKEN and JIRA_EMAIL from the user environment; never print or inspect the token):
1. & "$HOME\.claude\skills\product-manager\scripts\Get-PmFlow.ps1"   (about 9 minutes; ticket status history for flow timelines)
2. & "$HOME\.claude\skills\product-manager\scripts\Get-PmPrs.ps1"   (about 2.5 minutes; pull request status from Jira's GitHub link; needs step 1 first; no GitHub token is used)
3. Reply: finish time (IST) and the last output line of each script. If a step fails (for example Jira 401/403 or a timeout), say the error and the likely fix. If step 1 fails, still try step 2 only if a PmFlowIndex file from today exists. Do not work around authentication.