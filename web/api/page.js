import fs from 'node:fs';
import path from 'node:path';
import zlib from 'node:zlib';
import { getRole } from '../lib/auth.js';
import { loginPage } from '../lib/loginpage.js';

const file = path.join(process.cwd(), 'data', 'team-plan.html');
const shim = fs.readFileSync(new URL('../lib/shim.js', import.meta.url), 'utf8');

export default async function handler(req, res) {
  res.setHeader('Cache-Control', 'private, no-store');
  res.setHeader('Content-Type', 'text/html; charset=utf-8');
  if (!getRole(req)) {
    res.statusCode = 401;
    return res.end(loginPage());
  }

  let body;
  try {
    body = fs.readFileSync(file, 'utf8');
  } catch {
    res.statusCode = 503;
    return res.end('<p style="font:16px system-ui;padding:24px">The plan has not been published yet. Try again after the next refresh.</p>');
  }

  // The built file is an artifact fragment (it starts with <title>): give it a real document and add the runtime shim.
  const first = body.indexOf('<script>');
  if (first >= 0) body = body.slice(0, first) + '<script>' + shim + '</script>\n' + body.slice(first);
  const html =
    '<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><meta name="robots" content="noindex"></head><body>' +
    body +
    '</body></html>';

  const buf = Buffer.from(html, 'utf8');
  if (/\bgzip\b/.test(String(req.headers['accept-encoding'] || ''))) {
    res.setHeader('Content-Encoding', 'gzip');
    return res.end(zlib.gzipSync(buf, { level: 6 }));
  }
  return res.end(buf);
}
