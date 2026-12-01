import { getRole, safeEq, sessionCookie, clearCookie, sameSite, sleep } from '../lib/auth.js';
import { loginPage } from '../lib/loginpage.js';

export default async function handler(req, res) {
  res.setHeader('Cache-Control', 'no-store');
  const url = new URL(req.url, 'http://x');

  if (req.method === 'GET' && url.searchParams.get('logout')) {
    res.setHeader('Set-Cookie', clearCookie);
    res.statusCode = 303;
    res.setHeader('Location', '/');
    return res.end();
  }
  if (req.method === 'GET') {
    if (url.pathname === '/login') {
      res.setHeader('Content-Type', 'text/html; charset=utf-8');
      return res.end(loginPage());
    }
    return res.status(200).json({ role: getRole(req) });
  }
  if (req.method !== 'POST') return res.status(405).json({ error: 'method' });
  if (!sameSite(req)) return res.status(403).json({ error: 'cross-site' });

  const isForm = String(req.headers['content-type'] || '').includes('application/x-www-form-urlencoded');
  const pw = String((req.body && req.body.password) || '');
  const site = process.env.SITE_PASSWORD || '';
  const admin = process.env.ADMIN_PASSWORD || '';
  if (!site || !admin) return res.status(500).json({ error: 'Site passwords are not configured.' });

  let role = null;
  if (pw && safeEq(pw, admin)) role = 'admin';
  else if (pw && safeEq(pw, site)) role = 'member';

  if (!role) {
    await sleep(900);
    if (isForm) {
      res.statusCode = 401;
      res.setHeader('Content-Type', 'text/html; charset=utf-8');
      return res.end(loginPage('That password is not right.'));
    }
    return res.status(401).json({ error: 'Wrong password.', code: 'bad_password' });
  }
  res.setHeader('Set-Cookie', sessionCookie(role));
  if (isForm) {
    res.statusCode = 303;
    res.setHeader('Location', '/');
    return res.end();
  }
  return res.status(200).json({ role });
}
