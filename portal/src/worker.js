// Lumora TV remote-management backend (Cloudflare Worker + D1).
import { PAGES } from './pages.js'; // generated from ../public by build.mjs
const SECURITY_HEADERS = {
  'x-content-type-options': 'nosniff', 'referrer-policy': 'no-referrer', 'x-frame-options': 'DENY',
  'content-security-policy': "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'",
};
// Admin API (cookie session) for the portal, device API (bearer token) for TVs.

const json = (data, status = 200, headers = {}) =>
  new Response(JSON.stringify(data), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store', ...headers } });
const err = (status, message) => json({ error: message }, status);

const now = () => Date.now();
const b64url = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const randomToken = (bytes = 32) => b64url(crypto.getRandomValues(new Uint8Array(bytes)));
const newId = () => randomToken(9);
async function sha256(s) { return b64url(await crypto.subtle.digest('SHA-256', new TextEncoder().encode(s))); }
async function hashPassword(password, salt) {
  // 10k iterations keeps us inside the free plan's CPU budget; logins are rate limited.
  const key = await crypto.subtle.importKey('raw', new TextEncoder().encode(password), 'PBKDF2', false, ['deriveBits']);
  const bits = await crypto.subtle.deriveBits({ name: 'PBKDF2', hash: 'SHA-256', salt: new TextEncoder().encode(salt), iterations: 10000 }, key, 256);
  return b64url(bits);
}
function safeEqual(a, b) {
  if (typeof a !== 'string' || typeof b !== 'string' || a.length !== b.length) return false;
  let r = 0; for (let i = 0; i < a.length; i++) r |= a.charCodeAt(i) ^ b.charCodeAt(i);
  return r === 0;
}
const CODE_ALPHABET = 'ABCDEFGHJKMNPQRSTUVWXYZ23456789';
function pairCode() {
  const r = crypto.getRandomValues(new Uint8Array(6));
  return [...r].map((x) => CODE_ALPHABET[x % CODE_ALPHABET.length]).join('');
}
async function body(req) { try { return await req.json(); } catch { return {}; } }
const str = (v, max = 500) => (v == null ? '' : String(v).trim().slice(0, max));

// ------------------------------------------------------------------ admin auth
const COOKIE = 'lt_s';
async function adminSession(req, env) {
  const m = (req.headers.get('cookie') || '').match(/(?:^|;\s*)lt_s=([^;]+)/);
  if (!m) return false;
  const row = await env.DB.prepare('SELECT expires FROM sessions WHERE hash = ?').bind(await sha256(m[1])).first();
  return !!row && row.expires > now();
}
function sessionCookie(token, maxAge) {
  return `${COOKIE}=${token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAge}`;
}

async function handleAuth(req, env, path) {
  const ip = req.headers.get('cf-connecting-ip') || 'local';
  if (path === '/api/auth/state') {
    const admin = await env.DB.prepare('SELECT 1 FROM admin WHERE id = 1').first();
    return json({ setup: !admin, loggedIn: await adminSession(req, env) });
  }
  if (req.method !== 'POST') return err(405, 'Method not allowed');
  if (path === '/api/auth/logout') {
    const m = (req.headers.get('cookie') || '').match(/(?:^|;\s*)lt_s=([^;]+)/);
    if (m) await env.DB.prepare('DELETE FROM sessions WHERE hash = ?').bind(await sha256(m[1])).run();
    return json({ ok: true }, 200, { 'set-cookie': sessionCookie('', 0) });
  }
  // brute-force protection for setup + login: 10 tries / 15 min / IP
  const since = now() - 15 * 60e3;
  const tries = await env.DB.prepare('SELECT COUNT(*) AS n FROM login_attempts WHERE ip = ? AND ts > ?').bind(ip, since).first();
  if (tries.n >= 10) return err(429, 'Too many attempts. Try again in 15 minutes.');
  const b = await body(req);
  const password = str(b.password, 200);
  if (path === '/api/auth/setup') {
    const admin = await env.DB.prepare('SELECT 1 FROM admin WHERE id = 1').first();
    if (admin) return err(409, 'Already set up');
    if (!env.SETUP_KEY || !safeEqual(str(b.setupKey, 200), env.SETUP_KEY)) {
      await env.DB.prepare('INSERT INTO login_attempts (ip, ts) VALUES (?, ?)').bind(ip, now()).run();
      return err(403, 'Wrong setup key');
    }
    if (password.length < 10) return err(400, 'Use at least 10 characters');
    const salt = randomToken(16);
    await env.DB.prepare('INSERT INTO admin (id, pass_hash, salt, created) VALUES (1, ?, ?, ?)').bind(await hashPassword(password, salt), salt, now()).run();
  } else if (path === '/api/auth/login') {
    const admin = await env.DB.prepare('SELECT pass_hash, salt FROM admin WHERE id = 1').first();
    if (!admin || !safeEqual(await hashPassword(password, admin.salt), admin.pass_hash)) {
      await env.DB.prepare('INSERT INTO login_attempts (ip, ts) VALUES (?, ?)').bind(ip, now()).run();
      return err(401, 'Wrong password');
    }
  } else return err(404, 'Not found');
  const token = randomToken();
  const maxAge = 30 * 86400;
  await env.DB.batch([
    env.DB.prepare('INSERT INTO sessions (hash, expires) VALUES (?, ?)').bind(await sha256(token), now() + maxAge * 1000),
    env.DB.prepare('DELETE FROM sessions WHERE expires < ?').bind(now()),
    env.DB.prepare('DELETE FROM login_attempts WHERE ts < ?').bind(since),
  ]);
  return json({ ok: true }, 200, { 'set-cookie': sessionCookie(token, maxAge) });
}


// ------------------------------------------------------------------ schema / migration
// v2: one shared playlist library, assigned to any number of TVs. Old per-TV playlists are
// migrated on first use; identical logins on several TVs merge into one library playlist and
// the old ids are kept as aliases so TVs relink without reloading (favourites survive).
let schemaReady = null;
function ensureSchema(env) {
  return (schemaReady ||= (async () => {
    await env.DB.batch([
      env.DB.prepare(`CREATE TABLE IF NOT EXISTS library (id TEXT PRIMARY KEY, name TEXT, type TEXT NOT NULL, server TEXT, user TEXT, pass TEXT,
        url TEXT, epg_url TEXT, hidden TEXT, categories TEXT, cat_source TEXT, cat_at INTEGER, created INTEGER NOT NULL, updated INTEGER NOT NULL)`),
      env.DB.prepare('CREATE TABLE IF NOT EXISTS assign (playlist_id TEXT NOT NULL, device_id TEXT NOT NULL, PRIMARY KEY (playlist_id, device_id))'),
      env.DB.prepare('CREATE INDEX IF NOT EXISTS assign_device ON assign (device_id)'),
      env.DB.prepare('CREATE TABLE IF NOT EXISTS aliases (old_id TEXT PRIMARY KEY, playlist_id TEXT NOT NULL)'),
      env.DB.prepare('CREATE TABLE IF NOT EXISTS meta (k TEXT PRIMARY KEY, v TEXT)'),
      // shared watch history across TVs and playlists: k = normalised title key, t = when it changed on the TV, u = when stored here
      env.DB.prepare('CREATE TABLE IF NOT EXISTS history (k TEXT PRIMARY KEY, v TEXT NOT NULL, t INTEGER NOT NULL, u INTEGER NOT NULL)'),
      env.DB.prepare('CREATE INDEX IF NOT EXISTS history_u ON history (u)'),
    ]);
    // v3: category order per playlist
    const cols = (await env.DB.prepare('PRAGMA table_info(library)').all()).results;
    if (!cols.some((c) => c.name === 'cat_order')) await env.DB.prepare('ALTER TABLE library ADD COLUMN cat_order TEXT').run();
    // v5: movie & series languages to keep per playlist (JSON array, empty = all)
    if (!cols.some((c) => c.name === 'langs')) await env.DB.prepare('ALTER TABLE library ADD COLUMN langs TEXT').run();
    // v4: uploaded guide file (stored in KV); epg_prev keeps the guide URL it replaced
    if (!cols.some((c) => c.name === 'epg_file')) await env.DB.prepare('ALTER TABLE library ADD COLUMN epg_file TEXT').run();
    if (!cols.some((c) => c.name === 'epg_prev')) await env.DB.prepare('ALTER TABLE library ADD COLUMN epg_prev TEXT').run();
    const v = await env.DB.prepare("SELECT v FROM meta WHERE k = 'schema'").first();
    if (v?.v === '2') return;
    const old = (await env.DB.prepare('SELECT * FROM playlists ORDER BY updated').all().catch(() => ({ results: [] }))).results;
    const lib = (await env.DB.prepare('SELECT * FROM library').all()).results;
    const stmts = [];
    for (const o of old) {
      const twin = lib.find((l) => sameLogin(l, o));
      if (twin) {
        stmts.push(env.DB.prepare('INSERT OR IGNORE INTO assign (playlist_id, device_id) VALUES (?, ?)').bind(twin.id, o.device_id));
        stmts.push(env.DB.prepare('INSERT OR REPLACE INTO aliases (old_id, playlist_id) VALUES (?, ?)').bind(o.id, twin.id));
      } else {
        lib.push(o);
        stmts.push(env.DB.prepare('INSERT INTO library (id, name, type, server, user, pass, url, epg_url, hidden, created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?)')
          .bind(o.id, o.name, o.type, o.server, o.user, o.pass, o.url, o.epg_url, '{}', o.updated, o.updated));
        stmts.push(env.DB.prepare('INSERT OR IGNORE INTO assign (playlist_id, device_id) VALUES (?, ?)').bind(o.id, o.device_id));
      }
    }
    if (old.length) stmts.push(env.DB.prepare('DELETE FROM playlists'));
    stmts.push(env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('schema', '2')"));
    await env.DB.batch(stmts);
  })().catch((e) => { schemaReady = null; throw e; }));
}
const normServer = (s) => String(s || '').trim().toLowerCase().replace(/\/+$/, '').replace(/^https?:\/\//, '');
function sameLogin(a, b) {
  if (a.type !== b.type) return false;
  if (a.type === 'xtream') return normServer(a.server) === normServer(b.server) && (a.user || '') === (b.user || '') && (a.pass || '') === (b.pass || '');
  return String(a.url || '').trim() === String(b.url || '').trim();
}
const parseJson = (s, d) => { try { return s ? JSON.parse(s) : d; } catch { return d; } };
function cleanHidden(h) {
  const out = {};
  for (const k of ['live', 'movies', 'series']) out[k] = [...new Set((Array.isArray(h?.[k]) ? h[k] : []).map((x) => str(x, 200)).filter(Boolean))].slice(0, 5000);
  return out;
}
const cleanLangs = (l) => [...new Set((Array.isArray(l) ? l : []).map((x) => str(x, 40)).filter(Boolean))].slice(0, 40);
const hiddenCount = (h) => (h.live?.length || 0) + (h.movies?.length || 0) + (h.series?.length || 0);

// ------------------------------------------------------------------ admin API
const PL_FIELDS = (p) => ({ id: p.id, name: p.name, type: p.type, server: p.server, user: p.user, pass: p.pass, url: p.url, epgUrl: p.epg_url, updated: p.updated, hidden: cleanHidden(parseJson(p.hidden, {})), order: cleanHidden(parseJson(p.cat_order, {})), langs: cleanLangs(parseJson(p.langs, [])), epgFile: fileInfo(p) });
function validatePlaylist(b) {
  const type = b.type === 'm3u' ? 'm3u' : 'xtream';
  const p = { type, name: str(b.name, 80), server: '', user: '', pass: '', url: '', epg_url: str(b.epgUrl, 1000) };
  if (type === 'xtream') {
    p.server = str(b.server, 300); p.user = str(b.user, 200); p.pass = str(b.pass, 200);
    if (!p.server || !p.user) return [null, 'Server and username are required'];
  } else {
    p.url = str(b.url, 2000);
    if (!/^https?:\/\//i.test(p.url)) return [null, 'Enter a playlist URL starting with http:// or https://'];
  }
  if (p.epg_url && !/^https?:\/\//i.test(p.epg_url)) return [null, 'The guide URL must start with http:// or https://'];
  return [p, null];
}

async function assignStmts(env, playlistId, devices) {
  if (!Array.isArray(devices)) return [];
  const valid = new Set((await env.DB.prepare('SELECT id FROM devices WHERE claimed = 1').all()).results.map((d) => d.id));
  return [
    env.DB.prepare('DELETE FROM assign WHERE playlist_id = ?').bind(playlistId),
    ...[...new Set(devices.map((x) => str(x, 40)))].filter((id) => valid.has(id))
      .map((id) => env.DB.prepare('INSERT INTO assign (playlist_id, device_id) VALUES (?, ?)').bind(playlistId, id)),
  ];
}
/** Xtream category names straight from the provider (small JSON, no streams are opened) */
async function providerCategories(p) {
  let base = String(p.server || '').trim().replace(/\/+$/, '');
  if (!/^https?:\/\//i.test(base)) base = 'http://' + base;
  const q = `username=${encodeURIComponent(p.user)}&password=${encodeURIComponent(p.pass)}`;
  const get = async (action) => {
    const ctl = new AbortController(); const t = setTimeout(() => ctl.abort(), 12000);
    try {
      const r = await fetch(`${base}/player_api.php?${q}&action=${action}`, { signal: ctl.signal, headers: { 'user-agent': 'Lumora TV' } });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      const j = await r.json();
      if (!Array.isArray(j)) throw new Error('unexpected reply');
      return j.map((c) => str(c.category_name, 200)).filter(Boolean);
    } catch (e) { throw new Error(e.name === 'AbortError' ? 'timed out' : e.message); } finally { clearTimeout(t); }
  };
  const [live, movies, series] = await Promise.all([get('get_live_categories'), get('get_vod_categories'), get('get_series_categories')]);
  return { live, movies, series };
}

const MAX_FILE = 25 * 1024 * 1024; // Cloudflare KV value limit
const fileInfo = (p) => { const f = parseJson(p.epg_file, null); return f ? { name: f.name, size: f.size, at: f.at, channels: f.channels, from: f.from, to: f.to } : null; };
const fileUrl = (req, p, f) => `${new URL(req.url).origin}/f/epg/${p.id}/${f.token}.xml${f.gz ? '.gz' : ''}`;

async function handleAdmin(req, env, path) {
  if (!(await adminSession(req, env))) return err(401, 'Not signed in');
  const m = req.method;
  // origin check for state-changing requests (defence in depth on top of SameSite=Strict)
  if (m !== 'GET') {
    const origin = req.headers.get('origin');
    if (origin && new URL(origin).host !== new URL(req.url).host) return err(403, 'Bad origin');
  }
  let r;
  if (path === '/api/devices' && m === 'GET') {
    const devs = (await env.DB.prepare('SELECT * FROM devices WHERE claimed = 1 ORDER BY name').all()).results;
    const pls = (await env.DB.prepare('SELECT * FROM library ORDER BY name').all()).results;
    const asg = (await env.DB.prepare('SELECT * FROM assign').all()).results;
    return json({
      now: now(),
      devices: devs.map((d) => ({
        id: d.id, name: d.name, lastSeen: d.last_seen, appVersion: d.app_version, model: d.model,
        nowPlaying: d.now_playing, report: d.report ? JSON.parse(d.report) : null,
        playlists: pls.filter((p) => asg.some((a) => a.playlist_id === p.id && a.device_id === d.id)).map(PL_FIELDS),
      })),
    });
  }
  // ---- settings (outside ratings key; never sent back, only its last 4 characters)
  if (path === '/api/settings' && m === 'GET') {
    const [k, mk] = await Promise.all([omdbKey(env), mdbKey(env)]);
    const at = async (n) => Number((await env.DB.prepare('SELECT v FROM meta WHERE k = ?').bind(n).first())?.v) || null;
    return json({ omdb: k ? { set: true, hint: k.slice(-4), at: await at('omdb_at') } : { set: false },
      mdblist: mk ? { set: true, hint: mk.slice(-4), at: await at('mdb_at') } : { set: false } });
  }
  if (path === '/api/settings/mdblist' && m === 'PUT') {
    const key = str((await body(req)).key, 80).replace(/\s/g, '');
    if (!/^[\w-]{8,64}$/.test(key)) return err(400, 'That doesn\'t look like an MDBList key');
    const j = await mdbById(key, 'tt0111161', 'movie');
    if (!j) return err(400, 'MDBList didn\'t answer. Try again in a minute.');
    if (j.error) return err(400, j.error);
    await env.DB.batch([
      env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('mdb_key', ?)").bind(key),
      env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('mdb_at', ?)").bind(String(now())),
    ]);
    return json({ ok: true, sample: mdbOut(j) });
  }
  if (path === '/api/settings/mdblist' && m === 'DELETE') {
    await env.DB.prepare("DELETE FROM meta WHERE k IN ('mdb_key', 'mdb_at')").run();
    return json({ ok: true });
  }
  if (path === '/api/settings/omdb' && m === 'PUT') {
    const key = str((await body(req)).key, 64).replace(/\s/g, '');
    if (!/^[A-Za-z0-9]{6,40}$/.test(key)) return err(400, 'That doesn\'t look like an OMDb key');
    const j = await omdbFetch(key, { i: 'tt0111161' });
    if (j.error || j.Response !== 'True') return err(400, j.error === 'Invalid API key!' ? 'OMDb says this key isn\'t valid. Did you click the activation link in their email?' : (j.error || j.Error || 'OMDb didn\'t accept the key'));
    await env.DB.batch([
      env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('omdb_key', ?)").bind(key),
      env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('omdb_at', ?)").bind(String(now())),
    ]);
    return json({ ok: true, sample: omdbOut(j) });
  }
  if (path === '/api/settings/omdb' && m === 'DELETE') {
    await env.DB.prepare("DELETE FROM meta WHERE k IN ('omdb_key', 'omdb_at')").run();
    return json({ ok: true });
  }
  if (path === '/api/ratings' && m === 'GET') {
    const q = Object.fromEntries(new URL(req.url).searchParams);
    return json(await lookupRatings(env, { t: str(q.t, 200), y: str(q.y, 4), type: q.type, imdb: str(q.imdb, 12) }));
  }
  // ---- shared playlist library
  if (path === '/api/library' && m === 'GET') {
    const pls = (await env.DB.prepare('SELECT * FROM library ORDER BY name').all()).results;
    const asg = (await env.DB.prepare('SELECT * FROM assign').all()).results;
    const devs = (await env.DB.prepare('SELECT id, name, last_seen, report FROM devices WHERE claimed = 1 ORDER BY name').all()).results;
    return json({
      now: now(),
      devices: devs.map((d) => ({ id: d.id, name: d.name, lastSeen: d.last_seen, report: parseJson(d.report, null) })),
      playlists: pls.map((p) => {
        const cats = parseJson(p.categories, null), hidden = cleanHidden(parseJson(p.hidden, {}));
        return { ...PL_FIELDS(p), devices: asg.filter((a) => a.playlist_id === p.id).map((a) => a.device_id), hiddenCount: hiddenCount(hidden), epgFile: fileInfo(p),
          catCounts: cats ? { live: cats.live?.length || 0, movies: cats.movies?.length || 0, series: cats.series?.length || 0 } : null };
      }),
    });
  }
  if (path === '/api/library' && m === 'POST') {
    const b = await body(req);
    const [p, e] = validatePlaylist(b);
    if (e) return err(400, e);
    const dup = (await env.DB.prepare('SELECT * FROM library').all()).results.find((x) => sameLogin(x, p));
    if (dup) return err(409, `This login is already saved as “${dup.name || 'a playlist'}”. Tick more TVs on that one instead.`);
    const id = newId();
    const stmts = [env.DB.prepare('INSERT INTO library (id, name, type, server, user, pass, url, epg_url, hidden, created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?)')
      .bind(id, p.name, p.type, p.server, p.user, p.pass, p.url, p.epg_url, '{}', now(), now())];
    stmts.push(...(await assignStmts(env, id, b.devices)));
    await env.DB.batch(stmts);
    return json({ ok: true, id });
  }
  if ((r = path.match(/^\/api\/library\/([\w-]+)$/))) {
    const cur = await env.DB.prepare('SELECT * FROM library WHERE id = ?').bind(r[1]).first();
    if (!cur) return err(404, 'Unknown playlist');
    if (m === 'PUT') {
      const b = await body(req);
      const [p, e] = validatePlaylist(b);
      if (e) return err(400, e);
      const stmts = [env.DB.prepare('UPDATE library SET name=?, type=?, server=?, user=?, pass=?, url=?, epg_url=?, updated=? WHERE id = ?')
        .bind(p.name, p.type, p.server, p.user, p.pass, p.url, p.epg_url, now(), cur.id)];
      if (!sameLogin(cur, p)) stmts.push(env.DB.prepare('UPDATE library SET categories = NULL, cat_source = NULL, cat_at = NULL WHERE id = ?').bind(cur.id));
      if (Array.isArray(b.devices)) stmts.push(...(await assignStmts(env, cur.id, b.devices)));
      await env.DB.batch(stmts);
      return json({ ok: true });
    }
    if (m === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM assign WHERE playlist_id = ?').bind(cur.id),
        env.DB.prepare('DELETE FROM aliases WHERE playlist_id = ?').bind(cur.id),
        env.DB.prepare('DELETE FROM library WHERE id = ?').bind(cur.id),
      ]);
      if (cur.epg_file) await env.FILES.delete('epg:' + cur.id).catch(() => {});
      return json({ ok: true });
    }
  }
  if ((r = path.match(/^\/api\/library\/([\w-]+)\/categories$/)) && m === 'GET') {
    const p = await env.DB.prepare('SELECT * FROM library WHERE id = ?').bind(r[1]).first();
    if (!p) return err(404, 'Unknown playlist');
    return json({ id: p.id, name: p.name, type: p.type, categories: parseJson(p.categories, null), source: p.cat_source, at: p.cat_at, hidden: cleanHidden(parseJson(p.hidden, {})), order: cleanHidden(parseJson(p.cat_order, {})), langs: cleanLangs(parseJson(p.langs, [])) });
  }
  if ((r = path.match(/^\/api\/library\/([\w-]+)\/categories\/fetch$/)) && m === 'POST') {
    const p = await env.DB.prepare('SELECT * FROM library WHERE id = ?').bind(r[1]).first();
    if (!p) return err(404, 'Unknown playlist');
    if (p.type !== 'xtream') return err(400, 'M3U playlists are too large to read here. Open the playlist on any of its TVs and the categories appear here automatically.');
    try {
      const cats = await providerCategories(p);
      await env.DB.prepare("UPDATE library SET categories = ?, cat_source = 'provider', cat_at = ? WHERE id = ?").bind(JSON.stringify(cats), now(), p.id).run();
      return json({ ok: true, categories: cats, source: 'provider', at: now() });
    } catch (e) {
      return err(502, `The provider didn't answer the website (${e.message}). Open the playlist on one of its TVs and its categories will appear here.`);
    }
  }
  if ((r = path.match(/^\/api\/library\/([\w-]+)\/hidden$/)) && m === 'PUT') {
    const b = await body(req);
    const hidden = cleanHidden(b.hidden);
    const res = await env.DB.prepare('UPDATE library SET hidden = ?, updated = ? WHERE id = ?').bind(JSON.stringify(hidden), now(), r[1]).run();
    if (!res.meta?.changes) return err(404, 'Unknown playlist');
    return json({ ok: true, hiddenCount: hiddenCount(hidden) });
  }
  // ---- uploaded guide file
  if ((r = path.match(/^\/api\/library\/([\w-]+)\/epgfile$/))) {
    const p = await env.DB.prepare('SELECT * FROM library WHERE id = ?').bind(r[1]).first();
    if (!p) return err(404, 'Unknown playlist');
    const old = parseJson(p.epg_file, null);
    const ownUrl = old ? fileUrl(req, p, old) : null;
    if (m === 'PUT') {
      const len = Number(req.headers.get('content-length') || 0);
      if (len > MAX_FILE) return err(413, 'The file is larger than 25 MB. Upload the compressed .gz version.');
      const buf = await req.arrayBuffer();
      if (!buf.byteLength) return err(400, 'The file is empty');
      if (buf.byteLength > MAX_FILE) return err(413, 'The file is larger than 25 MB. Upload the compressed .gz version.');
      const b = new Uint8Array(buf, 0, Math.min(64, buf.byteLength));
      const gz = b[0] === 0x1f && b[1] === 0x8b;
      const head = new TextDecoder().decode(b).trimStart();
      if (!gz && !head.startsWith('<')) return err(400, "That doesn't look like a TV guide file (.xml or .xml.gz).");
      const meta = (k, max = 100) => str(req.headers.get('x-' + k), max);
      const f = { token: randomToken(18), gz, size: buf.byteLength, at: now(), name: meta('name', 120) || 'guide.xml.gz',
        channels: Number(meta('channels')) || null, from: Number(meta('from')) || null, to: Number(meta('to')) || null };
      await env.FILES.put('epg:' + p.id, buf, { metadata: { gz } });
      // remember the guide URL this replaces (only once), so removing the file restores it
      const prev = old ? p.epg_prev : (p.epg_url || '');
      await env.DB.prepare('UPDATE library SET epg_file = ?, epg_prev = ?, epg_url = ?, updated = ? WHERE id = ?')
        .bind(JSON.stringify(f), prev, fileUrl(req, p, f), now(), p.id).run();
      return json({ ok: true, file: fileInfo({ epg_file: JSON.stringify(f) }) });
    }
    if (m === 'DELETE') {
      await env.FILES.delete('epg:' + p.id);
      const url = p.epg_url === ownUrl ? (p.epg_prev || '') : p.epg_url; // keep a URL typed in since
      await env.DB.prepare('UPDATE library SET epg_file = NULL, epg_prev = NULL, epg_url = ?, updated = ? WHERE id = ?').bind(url, now(), p.id).run();
      return json({ ok: true, epgUrl: url });
    }
  }
  if ((r = path.match(/^\/api\/library\/([\w-]+)\/langs$/)) && m === 'PUT') {
    const b = await body(req);
    const langs = cleanLangs(b.langs);
    const res = await env.DB.prepare('UPDATE library SET langs = ?, updated = ? WHERE id = ?').bind(JSON.stringify(langs), now(), r[1]).run();
    if (!res.meta?.changes) return err(404, 'Unknown playlist');
    return json({ ok: true, langs });
  }
  if ((r = path.match(/^\/api\/library\/([\w-]+)\/order$/)) && m === 'PUT') {
    const b = await body(req);
    const order = cleanHidden(b.order); // same shape: { live: [names], movies: [...], series: [...] }
    const res = await env.DB.prepare('UPDATE library SET cat_order = ?, updated = ? WHERE id = ?').bind(JSON.stringify(order), now(), r[1]).run();
    if (!res.meta?.changes) return err(404, 'Unknown playlist');
    return json({ ok: true });
  }
  if ((r = path.match(/^\/api\/devices\/([\w-]+)\/playlists$/)) && m === 'PUT') {
    const dev = await env.DB.prepare('SELECT id FROM devices WHERE id = ? AND claimed = 1').bind(r[1]).first();
    if (!dev) return err(404, 'Unknown TV');
    const b = await body(req);
    const ids = new Set((Array.isArray(b.ids) ? b.ids : []).map((x) => str(x, 40)));
    const all = (await env.DB.prepare('SELECT id FROM library').all()).results.map((x) => x.id).filter((id) => ids.has(id));
    // touch the playlists so the TV re-reads them
    await env.DB.batch([
      env.DB.prepare('DELETE FROM assign WHERE device_id = ?').bind(dev.id),
      ...all.map((id) => env.DB.prepare('INSERT INTO assign (playlist_id, device_id) VALUES (?, ?)').bind(id, dev.id)),
    ]);
    return json({ ok: true });
  }
  if (path === '/api/devices/claim' && m === 'POST') {
    const b = await body(req);
    const code = str(b.code, 20).toUpperCase().replace(/[^A-Z0-9]/g, '');
    const d = await env.DB.prepare('SELECT id FROM devices WHERE pair_code = ? AND claimed = 0 AND pair_expires > ?').bind(code, now()).first();
    if (!d) return err(404, 'No TV is showing that code. Codes expire after 15 minutes.');
    await env.DB.prepare('UPDATE devices SET claimed = 1, pair_code = NULL, name = ? WHERE id = ?').bind(str(b.name, 60) || 'TV', d.id).run();
    return json({ ok: true, id: d.id });
  }
  if ((r = path.match(/^\/api\/devices\/([\w-]+)$/))) {
    const id = r[1];
    if (m === 'PATCH') {
      const b = await body(req);
      await env.DB.prepare('UPDATE devices SET name = ? WHERE id = ? AND claimed = 1').bind(str(b.name, 60) || 'TV', id).run();
      return json({ ok: true });
    }
    if (m === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM assign WHERE device_id = ?').bind(id),
        env.DB.prepare('DELETE FROM commands WHERE device_id = ?').bind(id),
        env.DB.prepare('DELETE FROM devices WHERE id = ?').bind(id),
      ]);
      return json({ ok: true });
    }
  }
  if ((r = path.match(/^\/api\/devices\/([\w-]+)\/commands$/)) && m === 'POST') {
    const b = await body(req);
    const type = str(b.type, 30);
    if (!['refresh', 'refreshEpg', 'checkUpdate', 'reload', 'message', 'activate'].includes(type)) return err(400, 'Unknown command');
    await env.DB.prepare('INSERT INTO commands (id, device_id, type, payload, created) VALUES (?,?,?,?,?)')
      .bind(newId(), r[1], type, str(b.payload, 300), now()).run();
    return json({ ok: true });
  }
  return err(404, 'Not found');
}

// ------------------------------------------------------------------ outside ratings (OMDb: IMDb, Rotten Tomatoes, Metacritic)
// The key lives in D1 meta (set on the website's Settings page). Answers are cached in KV for 30 days
// (7 for "not found") and shared by every TV, so each title costs one lookup.
const OMDB = 'https://www.omdbapi.com/';
async function omdbKey(env) { return (await env.DB.prepare("SELECT v FROM meta WHERE k = 'omdb_key'").first())?.v || ''; }
const TAGS = /\b(4k|uhd|fhd|hd|sd|hevc|h\.?26[45]|x26[45]|1080p?|720p?|2160p?|hdr|dolby|atmos|multi[- ]?(sub|audio|lang)s?|sub(bed|s)?|dubbed|vost(fr)?|vf|vo|extended|remastered|imax|unrated|director'?s cut)\b/gi;
function cleanTitle(raw) {
  let t = String(raw || '');
  let year = null;
  const y = t.match(/[([]\s*((?:19|20)\d\d)\s*[)\]]|[\s\-–]((?:19|20)\d\d)\s*$/);
  if (y) year = y[1] || y[2];
  t = t.replace(/\[[^\]]*\]|\{[^}]*\}/g, ' ')                       // [MULTI-SUB] {tags}
    .replace(/\(\s*(?:19|20)\d\d\s*\)/g, ' ')                         // (1999)
    .replace(/^\s*(?:\|[^|]{1,12}\|\s*|[A-Z0-9]{2,6}(?:[-+ ][A-Z0-9]{1,6})?\s*[-|•]\s+|[A-Z]{2,4}\s*\|\s*)+/, ' ') // "EN - ", "|EN| ", "4K-NF - "
    .replace(/\s[-–]\s*(?:19|20)\d\d\s*$/, ' ')
    .replace(TAGS, ' ')
    .replace(/[._]+/g, ' ').replace(/\s*[-–|:]\s*$/, '').replace(/\s+/g, ' ').trim();
  return { title: t, year };
}
function omdbOut(j) {
  const r = Object.fromEntries((j.Ratings || []).map((x) => [x.Source, x.Value]));
  const num = (v) => { const n = parseFloat(String(v || '').replace(/[^\d.]/g, '')); return Number.isFinite(n) ? n : null; };
  return {
    found: true, title: j.Title, year: j.Year, imdbId: j.imdbID,
    imdb: num(j.imdbRating), votes: num(j.imdbVotes), rt: num(r['Rotten Tomatoes']), mc: num(j.Metascore ?? r.Metacritic),
    rated: j.Rated && j.Rated !== 'N/A' ? j.Rated : null,
  };
}
async function omdbFetch(key, params) {
  const u = new URL(OMDB);
  u.searchParams.set('apikey', key);
  for (const [k, v] of Object.entries(params)) if (v) u.searchParams.set(k, v);
  const r = await fetch(u, { headers: { accept: 'application/json' } });
  const j = await r.json().catch(() => ({}));
  if (r.status === 401 || /invalid api key|limit reached/i.test(j.Error || '')) return { error: j.Error || 'OMDb refused the key' };
  return j;
}
async function omdbLookup(env, q, key) {
  const type = q.type === 'series' ? 'series' : 'movie';
  const { title, year: y2 } = cleanTitle(q.t);
  const year = /^(19|20)\d\d$/.test(q.y || '') ? q.y : y2;
  const imdb = /^tt\d{5,10}$/.test(q.imdb || '') ? q.imdb : null;
  if (!title && !imdb) return { configured: true, found: false };
  const ck = 'r1:' + (imdb || `${type}:${title.toLowerCase()}:${year || ''}`);
  const hit = await env.FILES.get(ck, { type: 'json' });
  if (hit) return { configured: true, ...hit };
  let j = await omdbFetch(key, imdb ? { i: imdb } : { t: title, y: year, type });
  if (j.error) return { configured: true, found: false, error: j.error };
  // not found: the year is often off by one, "XX: " may be a provider tag, "(US)" confuses OMDb
  const alts = [];
  if (year) alts.push({ t: title, type });
  const bare = title.replace(/\s*\([^)]*\)\s*/g, ' ').trim();
  if (bare !== title) alts.push({ t: bare, y: year, type });
  const untagged = title.replace(/^[A-Z0-9]{2,4}:\s+/, '');
  if (untagged !== title) alts.push({ t: untagged, y: year, type });
  for (const a of alts) {
    if (imdb || j.Response === 'True' || j.error) break;
    j = await omdbFetch(key, a);
  }
  if (j.error) return { configured: true, found: false, error: j.error };
  const out = j.Response === 'True' ? omdbOut(j) : { found: false, query: title };
  await env.FILES.put(ck, JSON.stringify(out), { expirationTtl: (out.found ? 30 : 7) * 86400 });
  return { configured: true, ...out };
}

// ---- MDBList: IMDb, Rotten Tomatoes (critics 🍅 + audience 🍿), Metacritic, Letterboxd, TMDB.
// Two API generations exist (api.mdblist.com and the older mdblist.com/api); try the new one first.
async function mdbKey(env) { return (await env.DB.prepare("SELECT v FROM meta WHERE k = 'mdb_key'").first())?.v || ''; }
async function mdbGet(url) {
  try {
    const r = await fetch(url, { headers: { accept: 'application/json' } });
    const j = await r.json().catch(() => null);
    if (r.status === 401 || r.status === 403 || /invalid api key|api key/i.test(j?.error || '')) return { error: j?.error || 'MDBList refused the key' };
    if (r.status === 429 || /limit/i.test(j?.error || '')) return { error: j?.error || 'MDBList daily limit reached' };
    return j && typeof j === 'object' ? j : null;
  } catch { return null; }
}
async function mdbById(key, imdb, type) {
  const k = encodeURIComponent(key);
  let j = await mdbGet(`https://api.mdblist.com/imdb/${type === 'series' ? 'show' : 'movie'}/${imdb}?apikey=${k}`);
  if (j?.error || Array.isArray(j?.ratings)) return j;
  j = await mdbGet(`https://mdblist.com/api/?apikey=${k}&i=${imdb}`);
  return j?.error || Array.isArray(j?.ratings) ? j : null;
}
async function mdbSearch(key, title, year, type) {
  const k = encodeURIComponent(key), q = encodeURIComponent(title), m = type === 'series' ? 'show' : 'movie';
  let j = await mdbGet(`https://api.mdblist.com/search/${m}?query=${q}${year ? `&year=${year}` : ''}&apikey=${k}`);
  if (j?.error) return j;
  const pick = (list) => (Array.isArray(list) ? list : []).map((x) => x.ids?.imdbid || x.imdbid || x.imdb_id).find((v) => /^tt\d+$/.test(v || ''));
  let id = pick(j?.search);
  if (!id) {
    j = await mdbGet(`https://mdblist.com/api/?apikey=${k}&s=${q}${year ? `&y=${year}` : ''}&m=${m}`);
    if (j?.error) return j;
    id = pick(j?.search);
  }
  return id ? { imdbId: id } : null;
}
function mdbOut(j) {
  const r = {};
  for (const x of j.ratings || []) if (x?.source) r[String(x.source).toLowerCase()] = x;
  const num = (v) => { const n = typeof v === 'number' ? v : parseFloat(String(v ?? '').replace(/[^\d.]/g, '')); return Number.isFinite(n) && n > 0 ? n : null; };
  const pct = (x) => { const n = num(x?.value ?? x?.score); return n == null ? null : Math.round(n); };
  return {
    found: true, title: j.title, year: j.year != null ? String(j.year) : null, imdbId: j.ids?.imdb || j.ids?.imdbid || j.imdbid || null,
    imdb: num(r.imdb?.value), votes: num(r.imdb?.votes), rt: pct(r.tomatoes), rta: pct(r.popcorn), mc: pct(r.metacritic),
    lb: num(r.letterboxd?.value), tmdb: pct(r.tmdb), via: 'mdblist',
  };
}
async function mdbLookup(env, key, q, imdbHint) {
  const type = q.type === 'series' ? 'series' : 'movie';
  const { title, year: y2 } = cleanTitle(q.t);
  const year = /^(19|20)\d\d$/.test(q.y || '') ? q.y : y2;
  let imdb = /^tt\d{5,10}$/.test(q.imdb || '') ? q.imdb : imdbHint;
  if (!imdb) {
    const sk = `m1s:${type}:${title.toLowerCase()}:${year || ''}`;
    imdb = await env.FILES.get(sk);
    if (!imdb) {
      if (!title) return { found: false };
      let s = await mdbSearch(key, title, year, type);
      if (!s?.imdbId && !s?.error && year) s = await mdbSearch(key, title, null, type);
      if (s?.error) return { found: false, error: s.error };
      imdb = s?.imdbId || 'none';
      await env.FILES.put(sk, imdb, { expirationTtl: (s?.imdbId ? 30 : 7) * 86400 });
    }
    if (imdb === 'none') return { found: false, query: title };
  }
  const ck = `m1:${type}:${imdb}`;
  const hit = await env.FILES.get(ck, { type: 'json' });
  if (hit) return hit;
  const j = await mdbById(key, imdb, type);
  if (j?.error) return { found: false, error: j.error };
  const out = j ? { ...mdbOut(j), imdbId: imdb } : { found: false, imdbId: imdb };
  await env.FILES.put(ck, JSON.stringify(out), { expirationTtl: (out.found ? 30 : 7) * 86400 });
  return out;
}

/// OMDb finds the title (its search is good with messy names); MDBList adds Rotten Tomatoes & co.
async function lookupRatings(env, q) {
  const [ok, mk] = await Promise.all([omdbKey(env), mdbKey(env)]);
  if (!ok && !mk) return { configured: false };
  const o = ok ? await omdbLookup(env, q, ok) : null;
  if (!mk) return o;
  const m = await mdbLookup(env, mk, q, o?.found ? o.imdbId : null);
  if (!m.found) return o?.found ? { ...o, mdbError: m.error || null } : { configured: true, ...m, error: m.error || o?.error };
  const pick = (a, b) => (a != null ? a : b);
  const base = o?.found ? o : {};
  return { configured: true, ...base, ...m, imdb: pick(m.imdb, base.imdb), mc: pick(m.mc, base.mc), rt: pick(m.rt, base.rt),
    title: base.title || m.title, year: base.year || m.year, via: o?.found ? 'omdb+mdblist' : 'mdblist' };
}

// ------------------------------------------------------------------ device API
async function deviceAuth(req, env) {
  const m = (req.headers.get('authorization') || '').match(/^Bearer ([\w-]+)\.([\w-]+)$/);
  if (!m) return null;
  const d = await env.DB.prepare('SELECT * FROM devices WHERE id = ?').bind(m[1]).first();
  return d && safeEqual(await sha256(m[2]), d.token_hash) ? d : null;
}

async function handleDevice(req, env, path) {
  if (path === '/api/device/register' && req.method === 'POST') {
    const b = await body(req);
    const id = newId(), token = randomToken();
    // drop abandoned, never-claimed registrations
    await env.DB.prepare('DELETE FROM devices WHERE claimed = 0 AND created < ?').bind(now() - 7 * 86400e3).run();
    let code;
    for (let i = 0; i < 5; i++) {
      code = pairCode();
      if (!(await env.DB.prepare('SELECT 1 FROM devices WHERE pair_code = ?').bind(code).first())) break;
    }
    await env.DB.prepare('INSERT INTO devices (id, token_hash, pair_code, pair_expires, created, last_seen, app_version, model) VALUES (?,?,?,?,?,?,?,?)')
      .bind(id, await sha256(token), code, now() + 15 * 60e3, now(), now(), str(b.version, 30), str(b.model, 80)).run();
    return json({ id, token: `${id}.${token}`, code, expires: now() + 15 * 60e3 });
  }
  const d = await deviceAuth(req, env);
  if (!d) return err(401, 'Unknown device');

  if (path === '/api/device/sync' && req.method === 'GET') {
    if (!d.claimed) {
      let code = d.pair_code, expires = d.pair_expires;
      if (!code || expires < now()) {
        code = pairCode(); expires = now() + 15 * 60e3;
        await env.DB.prepare('UPDATE devices SET pair_code = ?, pair_expires = ?, last_seen = ? WHERE id = ?').bind(code, expires, now(), d.id).run();
      } else await env.DB.prepare('UPDATE devices SET last_seen = ? WHERE id = ?').bind(now(), d.id).run();
      return json({ claimed: false, code, expires });
    }
    await env.DB.prepare('UPDATE devices SET last_seen = ? WHERE id = ?').bind(now(), d.id).run();
    const pls = (await env.DB.prepare('SELECT l.* FROM library l JOIN assign a ON a.playlist_id = l.id WHERE a.device_id = ? ORDER BY l.created').bind(d.id).all()).results;
    const als = (await env.DB.prepare('SELECT * FROM aliases').all()).results;
    const cmds = (await env.DB.prepare('SELECT id, type, payload FROM commands WHERE device_id = ? AND done IS NULL ORDER BY created').bind(d.id).all()).results;
    return json({ claimed: true, name: d.name, playlists: pls.map((p) => ({ ...PL_FIELDS(p), aliases: als.filter((a) => a.playlist_id === p.id).map((a) => a.old_id) })), commands: cmds });
  }

  if (path === '/api/device/report' && req.method === 'POST') {
    const b = await body(req);
    const stmts = [env.DB.prepare('UPDATE devices SET last_seen = ?, app_version = ?, model = ?, now_playing = ?, report = ? WHERE id = ?')
      .bind(now(), str(b.version, 30), str(b.model, 80), str(b.nowPlaying, 200), JSON.stringify(b.report || {}).slice(0, 20000), d.id)];
    for (const cid of (Array.isArray(b.done) ? b.done : []).slice(0, 50)) {
      stmts.push(env.DB.prepare('UPDATE commands SET done = ? WHERE id = ? AND device_id = ?').bind(now(), str(cid, 40), d.id));
    }
    stmts.push(env.DB.prepare('DELETE FROM commands WHERE done IS NOT NULL AND done < ?').bind(now() - 7 * 86400e3));
    await env.DB.batch(stmts);
    return json({ ok: true });
  }

  // First sync after pairing: the TV hands over the playlists it already has so
  // they can be managed from the portal. Returns the new ids to link them.
  if (path === '/api/device/adopt' && req.method === 'POST' && d.claimed) {
    const b = await body(req);
    const lib = (await env.DB.prepare('SELECT * FROM library').all()).results;
    const out = [];
    for (const item of (Array.isArray(b.playlists) ? b.playlists : []).slice(0, 20)) {
      const [p, e] = validatePlaylist(item);
      if (e) continue;
      let id = lib.find((l) => sameLogin(l, p))?.id;
      const stmts = [];
      if (!id) {
        id = newId(); lib.push({ ...p, id });
        stmts.push(env.DB.prepare('INSERT INTO library (id, name, type, server, user, pass, url, epg_url, hidden, created, updated) VALUES (?,?,?,?,?,?,?,?,?,?,?)')
          .bind(id, p.name, p.type, p.server, p.user, p.pass, p.url, p.epg_url, '{}', now(), now()));
      }
      stmts.push(env.DB.prepare('INSERT OR IGNORE INTO assign (playlist_id, device_id) VALUES (?, ?)').bind(id, d.id));
      await env.DB.batch(stmts);
      out.push({ localId: str(item.localId, 40), id });
    }
    return json({ ok: true, linked: out });
  }

  // The TV sends the category names it loaded (fallback for providers that block the website)
  if (path === '/api/device/categories' && req.method === 'POST' && d.claimed) {
    const b = await body(req);
    const id = str(b.id, 40);
    const ok = await env.DB.prepare('SELECT 1 FROM assign WHERE playlist_id = ? AND device_id = ?').bind(id, d.id).first();
    if (!ok) return err(404, 'Not assigned');
    const cats = {};
    for (const k of ['live', 'movies', 'series']) cats[k] = [...new Set((Array.isArray(b.categories?.[k]) ? b.categories[k] : []).map((x) => str(x, 200)).filter(Boolean))].slice(0, 5000);
    const label = 'tv:' + str(d.name, 60);
    await env.DB.prepare('UPDATE library SET categories = ?, cat_source = ?, cat_at = ? WHERE id = ?').bind(JSON.stringify(cats), label, now(), id).run();
    return json({ ok: true });
  }
  // Ratings from IMDb / Rotten Tomatoes / Metacritic (through the website's OMDb key, cached)
  if (path === '/api/device/ratings' && req.method === 'GET' && d.claimed) {
    const q = Object.fromEntries(new URL(req.url).searchParams);
    return json(await lookupRatings(env, { t: str(q.t, 200), y: str(q.y, 4), type: q.type, imdb: str(q.imdb, 12) }));
  }
  // Shared watch history: watched marks, resume positions, favourites and last episode, matched by title
  if (path === '/api/device/history' && d.claimed) {
    if (req.method === 'GET') {
      const since = Number(new URL(req.url).searchParams.get('since')) || 0;
      const LIMIT = 2000;
      const rows = (await env.DB.prepare('SELECT k, v, t, u FROM history WHERE u > ? ORDER BY u LIMIT ?').bind(since, LIMIT).all()).results;
      return json({ items: rows.map((r) => ({ ...parseJson(r.v, {}), k: r.k, t: r.t })), next: rows.length ? rows[rows.length - 1].u : since, more: rows.length === LIMIT });
    }
    if (req.method === 'POST') {
      const b = await body(req);
      const num = (x, max) => { const n = Number(x); return Number.isFinite(n) && n > 0 ? Math.min(n, max) : 0; };
      let u = now() * 1000;      // microsecond-ish order of arrival, for "changes since"
      const stmts = [];
      for (const it of (Array.isArray(b.items) ? b.items : []).slice(0, 500)) {
        const k = str(it?.k, 300), t = Math.min(num(it?.t, 9e15), now() + 60e3);
        if (!k || !/^[mes]\|/.test(k) || !t) continue;
        const v = { w: num(it.w, 9e15), p: num(it.p, 1e6), d: num(it.d, 1e6) };
        if (it.f === 0 || it.f === 1) v.f = it.f;
        if (it.y) v.y = str(it.y, 4);
        if (it.n) v.n = str(it.n, 30);
        if (it.title) v.title = str(it.title, 200);
        stmts.push(env.DB.prepare('INSERT INTO history (k, v, t, u) VALUES (?,?,?,?) ON CONFLICT(k) DO UPDATE SET v = excluded.v, t = excluded.t, u = excluded.u WHERE excluded.t > history.t')
          .bind(k, JSON.stringify(v), t, u++));
      }
      for (let i = 0; i < stmts.length; i += 100) await env.DB.batch(stmts.slice(i, i + 100));
      return json({ ok: true, stored: stmts.length });
    }
  }
  return err(404, 'Not found');
}

// ------------------------------------------------------------------ uploaded guide files
// Public but unguessable URL (new token per upload); TVs fetch it like any XMLTV link.
async function serveGuide(req, env, path) {
  const r = path.match(/^\/f\/epg\/([\w-]+)\/([\w-]+)\.xml(\.gz)?$/);
  if (!r || (req.method !== 'GET' && req.method !== 'HEAD')) return new Response('Not found', { status: 404 });
  await ensureSchema(env);
  const p = await env.DB.prepare('SELECT epg_file FROM library WHERE id = ?').bind(r[1]).first();
  const f = parseJson(p?.epg_file, null);
  if (!f || !safeEqual(f.token, r[2])) return new Response('Not found', { status: 404 });
  const obj = await env.FILES.getWithMetadata('epg:' + r[1], { type: 'stream' });
  if (!obj.value) return new Response('Not found', { status: 404 });
  return new Response(req.method === 'HEAD' ? null : obj.value, { headers: {
    'content-type': f.gz ? 'application/gzip' : 'application/xml', 'content-length': String(f.size),
    'cache-control': 'private, max-age=300', 'last-modified': new Date(f.at).toUTCString(), 'access-control-allow-origin': '*' } });
}

// ------------------------------------------------------------------ entry
const CORS = { 'access-control-allow-origin': '*', 'access-control-allow-headers': 'authorization, content-type', 'access-control-allow-methods': 'GET, POST, OPTIONS' };

export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const path = url.pathname;
    try {
      if (path.startsWith('/api/')) await ensureSchema(env);
      if (path.startsWith('/api/device/')) {
        // TVs call from their app (different origin): allow CORS, bearer auth only (no cookies)
        if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
        const res = await handleDevice(req, env, path);
        for (const [k, v] of Object.entries(CORS)) res.headers.set(k, v);
        return res;
      }
      if (path.startsWith('/f/epg/')) return await serveGuide(req, env, path);
      if (path.startsWith('/api/auth/')) return await handleAuth(req, env, path);
      if (path.startsWith('/api/')) return await handleAdmin(req, env, path);
      const page = PAGES[path] || (req.method === 'GET' && !path.includes('.') ? PAGES['/'] : null);
      if (!page) return new Response('Not found', { status: 404 });
      return new Response(page[0], { headers: { 'content-type': page[1], 'cache-control': 'no-cache', ...SECURITY_HEADERS } });
    } catch (e) {
      console.error(e);
      return err(500, 'Server error');
    }
  },
};
