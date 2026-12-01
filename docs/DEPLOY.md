# Team site on Vercel

Live site: https://anant-team-plan.vercel.app (password gate; passwords are in Vercel env, not in this repo).

## How it works
- `web/` is the Vercel project. `api/page.js` serves `web/data/team-plan.html` only to signed-in users; `api/auth.js` handles the team and admin passwords; `api/db.js` stores check-ins when Redis is configured (otherwise the page keeps them in the browser only); `api/jira.js` is the admin-only Jira write path (comment, component).
- `.github/workflows/refresh-deploy.yml` runs the Jira scripts on a Windows runner (09:20, 10:05 and hourly 11:00-20:00 IST, weekdays), builds `web/data/team-plan.html` and runs `vercel deploy --prebuilt --prod`. The built page holds Jira data, so it is never committed.

## GitHub secrets the workflow needs
Already set: `VERCEL_ORG_ID`, `VERCEL_PROJECT_ID`.
To add (Settings > Secrets and variables > Actions): `VERCEL_TOKEN` (vercel.com/account/tokens), `JIRA_EMAIL`, `JIRA_TOKEN`, `PM_JSON` (contents of the real config/pm.json), `TEAM_JSON` (roster file of the team-utilization skill), optional `POD_KNOWLEDGE_JSON`. Optional variable `LEAVE_JSON` (array of person/from/to).

## Vercel environment (production)
Set: `SITE_PASSWORD`, `ADMIN_PASSWORD`, `SESSION_SECRET`. To add for Jira writes from the page: `JIRA_EMAIL`, `JIRA_TOKEN`. For shared check-ins: add Upstash Redis in the Vercel dashboard (Storage) and connect it to the project.
