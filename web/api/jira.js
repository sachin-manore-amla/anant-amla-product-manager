// The three Jira operations the team page needs, admin only, with a fixed allow-list.
// Reads JIRA_EMAIL / JIRA_TOKEN / JIRA_BASE_URL from the project environment; the token never reaches the browser.
import { getRole, sameSite } from '../lib/auth.js';

const BASE = () => (process.env.JIRA_BASE_URL || 'https://amla.atlassian.net').replace(/\/+$/, '');
const PROJECTS = () => (process.env.JIRA_ALLOWED_PROJECTS || 'Z10').split(',').map((s) => s.trim()).filter(Boolean);
const authHeader = () => 'Basic ' + Buffer.from(`${process.env.JIRA_EMAIL}:${process.env.JIRA_TOKEN}`).toString('base64');
const unesc = (s) => s.replace(/&lt;/g, '<').replace(/&gt;/g, '>').replace(/&amp;/g, '&');

function adf(html) {
  const paras = [...String(html).matchAll(/<p>([\s\S]*?)<\/p>/g)].map((m) => m[1]);
  const content = paras.map((p) => {
    const nodes = [];
    p.split('<br>').forEach((t, i) => {
      if (i) nodes.push({ type: 'hardBreak' });
      const x = unesc(t);
      if (x) nodes.push({ type: 'text', text: x });
    });
    return { type: 'paragraph', content: nodes };
  });
  return { type: 'doc', version: 1, content: content.length ? content : [{ type: 'paragraph', content: [{ type: 'text', text: '(empty)' }] }] };
}

async function jira(method, p, body) {
  const r = await fetch(BASE() + p, {
    method,
    headers: { Authorization: authHeader(), Accept: 'application/json', 'Content-Type': 'application/json' },
    body: body ? JSON.stringify(body) : undefined,
  });
  if (!r.ok) {
    const e = new Error('Jira ' + r.status);
    e.status = r.status;
    throw e;
  }
  return r.status === 204 ? {} : r.json().catch(() => ({}));
}

export default async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  if (req.method !== 'POST') return res.status(405).json({ error: 'method' });
  if (getRole(req) !== 'admin') return res.status(403).json({ error: 'Admins only.', code: 'permission_denied' });
  if (!sameSite(req)) return res.status(403).json({ error: 'cross-site' });
  if (!process.env.JIRA_EMAIL || !process.env.JIRA_TOKEN) {
    return res.status(503).json({ error: 'Jira is not configured on the server.', code: 'no_jira' });
  }

  const { tool, args } = req.body || {};
  const key = String((args && args.issueIdOrKey) || '');
  const m = /^([A-Z][A-Z0-9]*)-\d+$/.exec(key);
  if (!m || !PROJECTS().includes(m[1])) return res.status(400).json({ error: 'ticket key not allowed' });

  try {
    if (tool === 'getJiraIssue') {
      const j = await jira('GET', `/rest/api/3/issue/${key}?fields=components`);
      return res.status(200).json({ fields: { components: ((j.fields && j.fields.components) || []).map((c) => ({ name: c.name })) } });
    }
    if (tool === 'addOrEditJiraIssueComment') {
      const text = String(args.commentBody || '');
      if (!text || text.length > 8000) return res.status(400).json({ error: 'comment body' });
      await jira('POST', `/rest/api/3/issue/${key}/comment`, { body: adf(text) });
      return res.status(200).json({ ok: true });
    }
    if (tool === 'editJiraIssue') {
      const f = args.fields || {};
      const keys = Object.keys(f);
      const okShape =
        keys.length === 1 &&
        keys[0] === 'components' &&
        Array.isArray(f.components) &&
        f.components.length <= 20 &&
        f.components.every((c) => c && typeof c.name === 'string' && c.name.length < 120);
      if (!okShape) return res.status(400).json({ error: 'only the components field can be changed' });
      await jira('PUT', `/rest/api/3/issue/${key}`, { fields: { components: f.components.map((c) => ({ name: c.name })) } });
      return res.status(200).json({ ok: true });
    }
    return res.status(400).json({ error: 'tool not allowed' });
  } catch (e) {
    return res.status(502).json({ error: 'Jira request failed (' + (e.status || 'error') + ').', code: 'jira' });
  }
}
