export function loginPage(error) {
  const msg = error ? `<p class="err">${error}</p>` : '';
  return `<!doctype html><html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta name="robots" content="noindex"><title>Amla Team Plan</title>
<style>
:root{--bg:#f5f6f8;--surface:#fff;--ink:#16202e;--ink2:#556070;--line:#d3d9e1;--accent:#3340b8;--red:#c8321f}
@media (prefers-color-scheme:dark){:root{--bg:#0f141b;--surface:#171e28;--ink:#e8edf4;--ink2:#a4aebb;--line:#334052;--accent:#a0a9ff;--red:#ff8a78}}
*{box-sizing:border-box}body{margin:0;min-height:100vh;display:grid;place-items:center;background:var(--bg);color:var(--ink);font:15px/1.5 system-ui,-apple-system,"Segoe UI",sans-serif;padding:16px}
form{width:100%;max-width:360px;background:var(--surface);border:1px solid var(--line);border-radius:12px;padding:28px}
h1{font-size:20px;margin:0 0 4px}p{margin:0 0 18px;color:var(--ink2);font-size:14px}
label{display:block;font-size:13px;color:var(--ink2);margin-bottom:6px}
input{width:100%;padding:10px 12px;border:1px solid var(--line);border-radius:8px;background:var(--bg);color:var(--ink);font:inherit}
input:focus{outline:2px solid var(--accent);outline-offset:1px}
button{margin-top:16px;width:100%;padding:10px;border:0;border-radius:8px;background:var(--accent);color:#fff;font:inherit;font-weight:600;cursor:pointer}
.err{color:var(--red);margin:12px 0 0;font-size:13px}
</style></head><body>
<form method="post" action="/api/auth"><h1>Amla Team Plan</h1><p>Internal. Enter the team password to continue.</p>
<label for="pw">Password</label><input id="pw" name="password" type="password" autocomplete="current-password" autofocus required>
<button type="submit">Open</button>${msg}</form></body></html>`;
}
