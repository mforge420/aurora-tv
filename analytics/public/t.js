/* Visitor Stats tracker. Embed with:
   <script async src="https://<your-worker>/t.js" data-site="SITE_ID"></script>
   Custom events: window.vstats && vstats.event('signup')
   Exclude yourself: open https://yoursite/#stats-ignore once in each browser (#stats-track undoes it). */
(function () {
  // currentScript is empty when a page builder or optimiser injects the tag; find it by its src instead
  var me = document.currentScript;
  if (!me || !/\/t\.js(\?|$)/.test(me.src || '')) {
    var all = document.querySelectorAll('script[data-site][src*="/t.js"]');
    me = all[all.length - 1];
  }
  if (!me || window.vstats) { if (!me && window.console) console.warn('Visitor Stats: tracking script tag not found (it needs data-site)'); return; }
  var site = me.getAttribute('data-site'), endpoint = new URL(me.src).origin + '/c';
  var store; try { store = window.localStorage; } catch (e) {}
  function get(k) { try { return store.getItem(k); } catch (e) { return null; } }
  function set(k, v) { try { store.setItem(k, v); } catch (e) {} }
  if (location.hash === '#stats-ignore') { set('_vs_ignore', '1'); alert('Visitor Stats: visits from this browser are no longer counted.'); }
  if (location.hash === '#stats-track') { try { store.removeItem('_vs_ignore'); } catch (e) {} alert('Visitor Stats: this browser is counted again.'); }
  if (get('_vs_ignore') || navigator.webdriver || !site) { window.vstats = { event: function () {} }; return; }

  function rid() { return Math.random().toString(36).slice(2, 10) + Date.now().toString(36); }
  var vid = get('_vs_v') || rid(); set('_vs_v', vid);
  var memSid, memN = 0, memLast = 0; // used when storage is blocked
  function session(extend) {
    var t = Date.now(), sid = get('_vs_s') || memSid, last = +(get('_vs_t') || memLast), n = +(get('_vs_n') || memN);
    if (!sid || t - last > 30 * 60e3) { if (!extend) return null; sid = rid(); n++; }
    memSid = sid; memN = n; memLast = t;
    set('_vs_s', sid); set('_vs_n', n); set('_vs_t', t);
    return { i: sid, n: n };
  }
  function send(d, beacon) {
    var s = session(d.t !== 'p'); if (!s) return;
    d.s = site; d.v = vid; d.i = s.i; d.n = s.n;
    var body = JSON.stringify(d);
    if (beacon && navigator.sendBeacon && navigator.sendBeacon(endpoint, body)) return;
    try { fetch(endpoint, { method: 'POST', body: body, keepalive: true, credentials: 'omit', headers: { 'content-type': 'text/plain' } }).catch(function () {}); } catch (e) {}
  }

  // ---- pageviews + time on page (counts only while the tab is visible)
  var hit, seen = 0, visibleSince = 0, timer, lastUrl, ref = document.referrer;
  function elapsed() { return Math.round((seen + (visibleSince ? Date.now() - visibleSince : 0)) / 1000); }
  function ping(beacon) { if (hit && elapsed() > 0) send({ t: 'p', h: hit, d: elapsed() }, beacon); }
  function schedule() {
    clearTimeout(timer);
    var s = elapsed(); if (s >= 1800) return;
    // few updates keep database writes low; the final time is sent when the page is hidden or left
    var next = s < 20 ? 20 : s < 60 ? 60 : (Math.floor(s / 240) + 1) * 240;
    timer = setTimeout(function () { if (document.visibilityState === 'visible') { ping(); schedule(); } }, (next - s) * 1000);
  }
  function pageview() {
    if (location.href === lastUrl) return;
    if (hit) ping(true);
    lastUrl = location.href; hit = rid(); seen = 0;
    visibleSince = document.visibilityState === 'visible' ? Date.now() : 0;
    send({ t: 'pv', h: hit, u: location.href, r: ref, ti: document.title, sw: screen.width, sh: screen.height, l: navigator.language });
    ref = location.href; // later in-site navigations are not new referrers
    schedule();
  }
  document.addEventListener('visibilitychange', function () {
    if (document.visibilityState === 'visible') { visibleSince = Date.now(); session(false); schedule(); }
    else { if (visibleSince) seen += Date.now() - visibleSince; visibleSince = 0; ping(true); }
  });
  window.addEventListener('pagehide', function () { ping(true); });

  // single-page apps
  var push = history.pushState;
  history.pushState = function () { var r = push.apply(this, arguments); setTimeout(pageview, 0); return r; };
  window.addEventListener('popstate', function () { setTimeout(pageview, 0); });

  // ---- outbound links and downloads
  var DL = /\.(pdf|zip|rar|7z|gz|tar|dmg|exe|msi|apk|ipa|pkg|deb|rpm|iso|csv|xlsx?|docx?|pptx?|mp3|mp4|mov|avi|mkv|epub)(\?|#|$)/i;
  document.addEventListener('click', function (e) {
    var a = e.target && e.target.closest ? e.target.closest('a[href]') : null;
    if (!a) return;
    var u; try { u = new URL(a.href, location.href); } catch (x) { return; }
    if (!/^https?:$/.test(u.protocol)) return;
    if (u.hostname !== location.hostname) send({ t: 'out', h: rid(), u: location.href, x: u.href }, true);
    else if (DL.test(u.pathname) || a.hasAttribute('download')) send({ t: 'dl', h: rid(), u: location.href, x: u.pathname }, true);
  }, true);

  window.vstats = { event: function (name) { if (name) send({ t: 'ev', h: rid(), u: location.href, x: String(name).slice(0, 200) }); } };
  pageview();
})();
