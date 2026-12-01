// Replacement for the Claude artifact database: a few small collections kept in Redis.
import { getRole, sameSite } from '../lib/auth.js';
import { configured, hset, hvals, expire } from '../lib/store.js';

const DATED = new Set(['standup', 'checkin']); // sharded per day (field "date"), kept 21 days
const PLAIN = new Set(['face', 'podmove', 'podmovedec']);
const ADMIN_WRITE = new Set(['podmovedec']); // only the approver records decisions
const ID = /^[\w .@&()+-]{1,160}$/;
const DATE = /^\d{4}-\d{2}-\d{2}$/;
const key = (c, date) => (DATED.has(c) ? `anant:${c}:${date}` : `anant:${c}`);

export default async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  const role = getRole(req);
  if (!role) return res.status(401).json({ error: 'Sign in first.', code: 'unauthenticated' });
  if (!configured()) return res.status(503).json({ error: 'Storage is not configured.', code: 'no_store' });

  try {
    if (req.method === 'GET') {
      const url = new URL(req.url, 'http://x');
      const c = url.searchParams.get('c');
      const date = url.searchParams.get('date') || '';
      if (!DATED.has(c) && !PLAIN.has(c)) return res.status(400).json({ error: 'collection' });
      if (DATED.has(c) && !DATE.test(date)) return res.status(400).json({ error: 'date' });
      const rows = await hvals(key(c, date));
      const docs = [];
      for (const r of rows || []) {
        try {
          docs.push(JSON.parse(r));
        } catch {
          /* skip a bad row */
        }
      }
      return res.status(200).json({ docs });
    }
    if (req.method === 'PUT' || req.method === 'POST') {
      if (!sameSite(req)) return res.status(403).json({ error: 'cross-site' });
      const { c, id, data } = req.body || {};
      if (!DATED.has(c) && !PLAIN.has(c)) return res.status(400).json({ error: 'collection' });
      if (typeof id !== 'string' || !ID.test(id)) return res.status(400).json({ error: 'id' });
      if (!data || typeof data !== 'object' || Array.isArray(data)) return res.status(400).json({ error: 'data' });
      const text = JSON.stringify(data);
      if (text.length > 20000) return res.status(413).json({ error: 'too large' });
      if (ADMIN_WRITE.has(c) && role !== 'admin') return res.status(403).json({ error: 'Admins only.', code: 'permission_denied' });
      if (DATED.has(c) && !DATE.test(String(data.date || ''))) return res.status(400).json({ error: 'date' });
      const k = key(c, data.date);
      await hset(k, id, text);
      if (DATED.has(c)) await expire(k, 21 * 24 * 3600);
      return res.status(200).json({ ok: true });
    }
    return res.status(405).json({ error: 'method' });
  } catch (e) {
    return res.status(502).json({ error: 'Storage error.', code: 'store' });
  }
}
