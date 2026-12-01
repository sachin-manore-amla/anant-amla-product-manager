// Cookie sessions for the team site. Two roles: "member" (team password) and "admin" (admin password).
import crypto from 'node:crypto';

const sha = (s) => crypto.createHash('sha256').update(String(s)).digest();
export const safeEq = (a, b) => crypto.timingSafeEqual(sha(a), sha(b));

function secret() {
  const s = process.env.SESSION_SECRET || '';
  if (s.length < 24) throw new Error('SESSION_SECRET is missing or too short');
  return s;
}
const mac = (p) => crypto.createHmac('sha256', secret()).update(p).digest('base64url');

export function sign(role, ttlSec) {
  const p = Buffer.from(JSON.stringify({ r: role, e: Math.floor(Date.now() / 1000) + ttlSec })).toString('base64url');
  return p + '.' + mac(p);
}

export function verify(tok) {
  if (!tok || typeof tok !== 'string') return null;
  const [p, m] = tok.split('.');
  if (!p || !m) return null;
  let ok = false;
  try { ok = crypto.timingSafeEqual(Buffer.from(m), Buffer.from(mac(p))); } catch { return null; }
  if (!ok) return null;
  try {
    const o = JSON.parse(Buffer.from(p, 'base64url').toString('utf8'));
    if (o.e < Math.floor(Date.now() / 1000)) return null;
    return o.r === 'admin' || o.r === 'member' ? o.r : null;
  } catch { return null; }
}

export function getRole(req) {
  try {
    const m = /(?:^|;\s*)aps=([^;]+)/.exec(req.headers.cookie || '');
    return m ? verify(decodeURIComponent(m[1])) : null;
  } catch { return null; }
}

export const MEMBER_TTL = 60 * 60 * 24 * 30;
export const ADMIN_TTL = 60 * 60 * 24 * 7;

export function sessionCookie(role) {
  const ttl = role === 'admin' ? ADMIN_TTL : MEMBER_TTL;
  return `aps=${encodeURIComponent(sign(role, ttl))}; Path=/; Max-Age=${ttl}; HttpOnly; Secure; SameSite=Lax`;
}
export const clearCookie = 'aps=; Path=/; Max-Age=0; HttpOnly; Secure; SameSite=Lax';

// Writes must come from the site itself (blocks cross-site form posts / fetches).
export function sameSite(req) {
  const s = req.headers['sec-fetch-site'];
  return !s || s === 'same-origin' || s === 'none';
}

export const sleep = (ms) => new Promise((r) => setTimeout(r, ms));
