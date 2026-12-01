// Runtime shim: gives the team page the small `claude` surface it was written against, backed by this site's /api.
(function () {
  var role = null;
  var listeners = [];

  function api(path, opt) {
    opt = opt || {};
    var init = { credentials: 'same-origin', method: opt.method || 'GET', headers: { 'Content-Type': 'application/json' } };
    if (opt.body !== undefined) init.body = JSON.stringify(opt.body);
    return fetch(path, init).then(function (r) {
      return r.json().catch(function () { return {}; }).then(function (j) {
        if (!r.ok) {
          var e = new Error(j.error || 'http ' + r.status);
          e.code = j.code || (r.status === 403 ? 'permission_denied' : 'error');
          throw e;
        }
        return j;
      });
    });
  }

  var ready = api('/api/auth').then(function (j) { role = j.role; addAdminButton(); }).catch(function () {});

  // Fallback when the server has no storage: keep records in this browser only (not shared with the team).
  var localMode = false;
  function lk(name, date) { return 'aps:' + name + ':' + (date || 'all'); }
  function lget(name, date) { try { return JSON.parse(localStorage.getItem(lk(name, date)) || '{}'); } catch (e) { return {}; } }
  function lset(name, id, data) { var m = lget(name, data.date); m[id] = data; try { localStorage.setItem(lk(name, data.date), JSON.stringify(m)); } catch (e) {} }

  function kick() { listeners.forEach(function (l) { l.pull(); }); }

  function mkCol(name, where) {
    return {
      doc: function (id) {
        return {
          set: function (data) {
            if (localMode) { lset(name, id, data); kick(); return Promise.resolve(); }
            return api('/api/db', { method: 'PUT', body: { c: name, id: id, data: data } }).then(function () { kick(); }, function (e) {
              if (e && e.code === 'no_store') { localMode = true; lset(name, id, data); kick(); return; }
              throw e;
            });
          }
        };
      },
      where: function (f, op, v) {
        if (op !== '==') throw new Error('unsupported query');
        var w = Object.assign({}, where);
        w[f] = v;
        return mkCol(name, w);
      },
      onSnapshot: function (ok, err) {
        var last = null, failed = false;
        function pull() {
          var q = '/api/db?c=' + encodeURIComponent(name) + (where.date ? '&date=' + encodeURIComponent(where.date) : '');
          var src = localMode ? Promise.resolve({ docs: Object.values(lget(name, where.date)) }) : api(q);
          return src.then(function (j) {
            var s = JSON.stringify(j.docs);
            if (s === last) return;
            last = s; failed = false;
            ok({ docs: j.docs.map(function (v) { return { id: v.id || '', data: function () { return v; } }; }) });
          }).catch(function (e) {
            if (e && e.code === 'no_store') { localMode = true; return pull(); }
            if (!failed) { failed = true; if (err) err(e); }
          });
        }
        var l = { pull: pull };
        listeners.push(l);
        pull();
        var t = setInterval(function () { if (!document.hidden) pull(); }, 6000);
        return function () { clearInterval(t); listeners = listeners.filter(function (x) { return x !== l; }); };
      }
    };
  }

  var mcp = { callTool: function (server, tool, args) { return api('/api/jira', { method: 'POST', body: { tool: tool, args: args } }); } };
  var db = { collection: function (n) { return mkCol(n, {}); } };
  var user = { isOwner: function () { return role === 'admin'; } };

  window.claude = {
    use: function (what) {
      return ready.then(function () {
        if (what === 'db') return db;
        if (what === 'mcp') return mcp;
        if (what === 'user') return user;
        return null;
      });
    }
  };

  function addAdminButton() {
    if (role === 'admin' || !document.body || document.getElementById('apsAdminBtn')) return;
    var b = document.createElement('button');
    b.id = 'apsAdminBtn';
    b.textContent = 'Admin';
    b.title = 'Admin sign-in (approvals)';
    b.style.cssText = 'position:fixed;right:12px;bottom:12px;z-index:9999;font:12px system-ui;padding:6px 10px;border-radius:8px;border:1px solid #8a94a3;background:transparent;color:inherit;opacity:.55;cursor:pointer';
    b.onclick = function () {
      var pw = prompt('Admin password');
      if (!pw) return;
      api('/api/auth', { method: 'POST', body: { password: pw } }).then(function (j) {
        if (j.role === 'admin') location.reload();
        else alert('That is the team password, not the admin password.');
      }).catch(function () { alert('Wrong password.'); });
    };
    document.body.appendChild(b);
  }
  if (document.readyState === 'loading') document.addEventListener('DOMContentLoaded', function () { ready.then(addAdminButton); });
})();
