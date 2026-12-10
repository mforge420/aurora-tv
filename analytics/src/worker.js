// Visitor Stats: self-hosted website analytics (Cloudflare Worker + D1).
//   /t.js          tracking script that sites embed
//   /c             collect endpoint the tracker posts to (CORS, no cookies)
//   /api/auth/*    admin login (one password, created once with the SETUP_KEY secret)
//   /api/*         dashboard API (cookie session)
import { PAGES } from './pages.js'; // generated from ../public by build.mjs
import { SCHEMA } from './schema.js'; // generated from ../schema.sql by build.mjs

const SECURITY_HEADERS = {
  'x-content-type-options': 'nosniff', 'referrer-policy': 'no-referrer', 'x-frame-options': 'DENY',
  'content-security-policy': "default-src 'self'; style-src 'self' 'unsafe-inline'; img-src 'self' data:; connect-src 'self'; frame-ancestors 'none'",
};
const CORS = { 'access-control-allow-origin': '*', 'access-control-allow-methods': 'POST, OPTIONS', 'access-control-allow-headers': 'content-type' };
const json = (data, status = 200, headers = {}) =>
  new Response(JSON.stringify(data), { status, headers: { 'content-type': 'application/json', 'cache-control': 'no-store', ...headers } });
const err = (status, message) => json({ error: message }, status);

const now = () => Date.now();
const MIN = 60e3, HOUR = 60 * MIN, DAY = 24 * HOUR;
const SESSION_GAP = 30 * MIN; // matches the tracker
const ONLINE_WINDOW = 5 * MIN;
const RETENTION = 400 * DAY;
const b64url = (buf) => btoa(String.fromCharCode(...new Uint8Array(buf))).replace(/\+/g, '-').replace(/\//g, '_').replace(/=+$/, '');
const randomToken = (bytes = 32) => b64url(crypto.getRandomValues(new Uint8Array(bytes)));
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
async function body(req) { try { return await req.json(); } catch { return {}; } }
const str = (v, max = 500) => (v == null ? '' : String(v).trim().slice(0, max));
const int = (v, def = 0) => { const n = parseInt(v, 10); return Number.isFinite(n) ? n : def; };

// ------------------------------------------------------------------ schema
let schemaReady = null;
function ensureSchema(env) {
  if (!schemaReady) schemaReady = (async () => {
    await env.DB.batch(SCHEMA.map((s) => env.DB.prepare(s)));
    // v2: suspected-bot flag. Adding the column fails harmlessly once it exists.
    try {
      await env.DB.prepare('ALTER TABLE visits ADD COLUMN bot INTEGER NOT NULL DEFAULT 0').run();
      await markBotVisits(env);
    } catch (e) { if (!/duplicate column/i.test(String(e.message || e))) throw e; }
    // v3: visitor coordinates for the map (rounded to ~1 km)
    for (const col of ['lat', 'lon']) {
      try { await env.DB.prepare(`ALTER TABLE visits ADD COLUMN ${col} REAL`).run(); }
      catch (e) { if (!/duplicate column/i.test(String(e.message || e))) throw e; }
    }
  })().catch((e) => { schemaReady = null; throw e; });
  return schemaReady;
}

// ------------------------------------------------------------------ suspected bots
// Bots that run a real browser and hide their identity still come from cloud servers. Visits from
// hosting networks are kept but flagged, and hidden from reports unless "show suspected bots" is on.
// Cloudflare, Akamai and Fastly are left out on purpose: Apple's iCloud Private Relay and
// Cloudflare WARP send real people through them.
const BOT_NETWORKS = ['amazon', 'google llc', 'google cloud', 'microsoft', 'azure', 'digitalocean', 'ovh', 'hetzner', 'linode', 'vultr',
  'constant company', 'choopa', 'contabo', 'hostinger', 'leaseweb', 'alibaba', 'aliyun', 'tencent', 'aceville', 'huawei cloud', 'huawei-cloud',
  'huawei clouds', 'oracle', 'softlayer', 'ibm cloud', 'scaleway', 'online s.a.s', 'm247', 'datacamp', 'hostwinds', 'colocrossing', 'psychz',
  'quadranet', 'rackspace', 'zenlayer', 'bytedance', 'byteplus', 'yandex', 'baidu', 'kaopu', 'ucloud', 'godaddy', 'ionos', 'netcup', 'kamatera',
  'cdn77', 'g-core', 'gcore', 'servers.com', 'equinix', 'latitude.sh', 'cherry servers', 'interserver', 'hivelocity', 'worldstream', 'ipxo',
  'clouvider', 'tzulo', 'dedipath', 'hostroyale', 'host royale', 'pq hosting', 'aeza', 'stark industries', 'frantech', 'buyvm', 'racknerd',
  'hostpapa', 'a2 hosting', 'bluehost', 'siteground', 'liquid web', 'dreamhost', 'upcloud', 'ovhcloud', 'packethub', 'tier.net', 'serverion'];
const coord = (v, max) => { const x = parseFloat(v); return Number.isFinite(x) && Math.abs(x) <= max && x !== 0 ? Math.round(x * 100) / 100 : null; };
const isBotNetwork = (org) => { const o = String(org || '').toLowerCase(); return !!o && BOT_NETWORKS.some((t) => o.includes(t)); };
const BOT_SQL = '(' + BOT_NETWORKS.map((t) => `instr(lower(org), '${t.replace(/'/g, "''")}') > 0`).join(' OR ') + ')';
// flags older visits (recorded before the flag existed, or imported); runs on upgrade and daily
const markBotVisits = (env) => env.DB.prepare(`UPDATE visits SET bot = 1 WHERE bot = 0 AND org IS NOT NULL AND ${BOT_SQL}`).run();

// ------------------------------------------------------------------ admin auth
const COOKIE = 'vs_s';
const cookieToken = (req) => (req.headers.get('cookie') || '').match(/(?:^|;\s*)vs_s=([^;]+)/)?.[1];
async function adminSession(req, env) {
  const t = cookieToken(req);
  if (!t) return false;
  const row = await env.DB.prepare('SELECT expires FROM sessions WHERE hash = ?').bind(await sha256(t)).first();
  return !!row && row.expires > now();
}
const sessionCookie = (token, maxAge) => `${COOKIE}=${token}; Path=/; HttpOnly; Secure; SameSite=Strict; Max-Age=${maxAge}`;

async function handleAuth(req, env, path) {
  const ip = req.headers.get('cf-connecting-ip') || 'local';
  if (path === '/api/auth/state') {
    const admin = await env.DB.prepare('SELECT 1 FROM admin WHERE id = 1').first();
    return json({ setup: !admin, loggedIn: await adminSession(req, env) });
  }
  if (req.method !== 'POST') return err(405, 'Method not allowed');
  if (path === '/api/auth/logout') {
    const t = cookieToken(req);
    if (t) await env.DB.prepare('DELETE FROM sessions WHERE hash = ?').bind(await sha256(t)).run();
    return json({ ok: true }, 200, { 'set-cookie': sessionCookie('', 0) });
  }
  // brute-force protection for setup + login: 10 tries / 15 min / IP
  const since = now() - 15 * MIN;
  const tries = await env.DB.prepare('SELECT COUNT(*) AS n FROM login_attempts WHERE ip = ? AND ts > ?').bind(ip, since).first();
  if (tries.n >= 10) return err(429, 'Too many attempts. Try again in 15 minutes.');
  const b = await body(req);
  const password = str(b.password, 200);
  const fail = async (status, msg) => { await env.DB.prepare('INSERT INTO login_attempts (ip, ts) VALUES (?, ?)').bind(ip, now()).run(); return err(status, msg); };
  if (path === '/api/auth/setup') {
    if (await env.DB.prepare('SELECT 1 FROM admin WHERE id = 1').first()) return err(409, 'Already set up');
    if (!env.SETUP_KEY || !safeEqual(str(b.setupKey, 200), env.SETUP_KEY)) return fail(403, 'Wrong setup key');
    if (password.length < 10) return err(400, 'Use at least 10 characters');
    const salt = randomToken(16);
    await env.DB.prepare('INSERT INTO admin (id, pass_hash, salt, created) VALUES (1, ?, ?, ?)').bind(await hashPassword(password, salt), salt, now()).run();
  } else if (path === '/api/auth/login') {
    const admin = await env.DB.prepare('SELECT pass_hash, salt FROM admin WHERE id = 1').first();
    if (!admin || !safeEqual(await hashPassword(password, admin.salt), admin.pass_hash)) return fail(401, 'Wrong password');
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

// ------------------------------------------------------------------ user agent / referrer parsing
const BOT_RE = /bot|crawl|spider|slurp|archiver|headless|lighthouse|pagespeed|preview|facebookexternalhit|embedly|curl|wget|python|axios|go-http|java\/|httpclient|phantom|selenium|puppeteer|playwright/i;
function parseUA(ua) {
  let browser = 'Other', m;
  if ((m = ua.match(/Edg(?:A|iOS)?\/(\d+)/))) browser = 'Edge ' + m[1];
  else if ((m = ua.match(/(?:OPR|Opera)\/(\d+)/))) browser = 'Opera ' + m[1];
  else if ((m = ua.match(/SamsungBrowser\/(\d+)/))) browser = 'Samsung Internet ' + m[1];
  else if ((m = ua.match(/(?:Firefox|FxiOS)\/(\d+)/))) browser = 'Firefox ' + m[1];
  else if ((m = ua.match(/(?:Chrome|CriOS)\/(\d+)/))) browser = 'Chrome ' + m[1];
  else if ((m = ua.match(/Version\/(\d+)[.\d]* (?:Mobile\/\S+ )?Safari/))) browser = 'Safari ' + m[1];
  else if (/Safari/.test(ua)) browser = 'Safari';
  let os = 'Other';
  if ((m = ua.match(/(?:iPhone|CPU) OS (\d+)/))) os = (/iPad/.test(ua) ? 'iPadOS ' : 'iOS ') + m[1];
  else if ((m = ua.match(/Android (\d+)/))) os = 'Android ' + m[1];
  else if (/Windows NT 10/.test(ua)) os = 'Windows 10/11';
  else if ((m = ua.match(/Windows NT (\d+\.\d+)/))) os = ({ '6.3': 'Windows 8.1', '6.2': 'Windows 8', '6.1': 'Windows 7' })[m[1]] || 'Windows';
  else if (/CrOS/.test(ua)) os = 'ChromeOS';
  else if (/Mac OS X/.test(ua)) os = 'macOS';
  else if (/Linux/.test(ua)) os = 'Linux';
  const device = /iPad|Tablet|Android(?!.*Mobile)/.test(ua) ? 'Tablet' : /Mobi|iPhone|Android/.test(ua) ? 'Mobile' : 'Desktop';
  return { browser, os, device };
}
const SEARCH_ENGINES = { google: 'q', bing: 'q', yahoo: 'p', duckduckgo: 'q', yandex: 'text', baidu: 'wd', ecosia: 'q', brave: 'q', startpage: 'query', qwant: 'q', ask: 'q', naver: 'query' };
function searchTerms(ref) {
  const host = ref.hostname.replace(/^www\./, '');
  const engine = Object.keys(SEARCH_ENGINES).find((e) => host === e + '.com' || host.startsWith(e + '.') || host.includes('.' + e + '.') || host === 'search.' + e + '.com');
  if (!engine) return null;
  return { engine, terms: ref.searchParams.get(SEARCH_ENGINES[engine]) || '' };
}
const hostOf = (u) => { try { return new URL(u).hostname.replace(/^www\./, '').toLowerCase(); } catch { return ''; } };
function sameSite(host, domain) {
  if (!domain || domain === '*') return true;
  return domain.split(',').map((d) => d.trim().replace(/^www\./, '').toLowerCase()).filter(Boolean)
    .some((d) => host === d || host.endsWith('.' + d));
}
// page path + query, minus campaign/click-tracking parameters so one page stays one row
const TRACKING_PARAMS = /^(utm_\w+|ref|fbclid|gclid|gbraid|wbraid|msclkid|dclid|yclid|mc_cid|mc_eid|_ga|_gl)$/i;
function pathOf(u) {
  try {
    const x = new URL(u);
    for (const k of [...x.searchParams.keys()]) if (TRACKING_PARAMS.test(k)) x.searchParams.delete(k);
    return (x.pathname + x.search).slice(0, 500);
  } catch { return str(u, 500); }
}

// ------------------------------------------------------------------ collect
const siteCache = new Map(); // site id -> { site, at }
async function getSite(env, id) {
  const c = siteCache.get(id);
  if (c && now() - c.at < MIN) return c.site;
  const site = await env.DB.prepare('SELECT id, domain, ignore_ips FROM sites WHERE id = ?').bind(id).first();
  siteCache.set(id, { site, at: now() });
  return site;
}

async function collect(req, env) {
  const raw = await req.text();
  if (raw.length > 8192) return new Response(null, { status: 413, headers: CORS });
  let d; try { d = JSON.parse(raw); } catch { return new Response(null, { status: 400, headers: CORS }); }
  const done = () => new Response(null, { status: 204, headers: CORS });
  // why a hit was not recorded: shows in the Worker's logs (wrangler tail / dashboard → Logs)
  const drop = (why) => { console.log('collect dropped:', why); return done(); };
  const siteId = int(d.s);
  const site = siteId && await getSite(env, siteId);
  if (!site) return drop('unknown site ' + d.s);
  const ua = req.headers.get('user-agent') || '';
  if (!ua || BOT_RE.test(ua)) return drop('bot ' + ua.slice(0, 80));
  const pageUrl = str(d.u, 2000);
  const origin = req.headers.get('origin');
  if (!sameSite(hostOf(origin || pageUrl), site.domain)) return drop(`domain mismatch: ${origin || pageUrl} is not ${site.domain}`); // someone else's page
  const ip = req.headers.get('cf-connecting-ip') || '';
  if (site.ignore_ips && site.ignore_ips.split(/[\s,]+/).includes(ip)) return drop('ignored IP');
  const sid = str(d.i, 40), vid = str(d.v, 40), hid = str(d.h, 40);
  if (!sid || !vid) return drop('missing visitor/session id');
  const visitId = siteId + ':' + sid;
  const t = now();

  if (d.t === 'p') { // heartbeat: time on the current page
    const dur = Math.min(Math.max(int(d.d), 0), 1800);
    await env.DB.batch([
      env.DB.prepare('UPDATE hits SET duration = MAX(duration, ?) WHERE id = ? AND site_id = ?').bind(dur, siteId + ':' + hid, siteId),
      env.DB.prepare('UPDATE visits SET last = MAX(last, ?) WHERE id = ? AND last > ?').bind(t, visitId, t - SESSION_GAP - 5 * MIN),
    ]);
    return done();
  }
  const type = { pv: 'pv', out: 'out', dl: 'dl', ev: 'ev' }[d.t];
  if (!type || !hid) return done();
  const target = type === 'pv' ? pathOf(pageUrl) : str(d.x, 500);
  const stmts = [];
  if (type === 'pv' || !(await env.DB.prepare('SELECT 1 FROM visits WHERE id = ?').bind(visitId).first())) {
    // INSERT OR IGNORE: only the first hit of a visit creates it (safe if two arrive at once)
    const cf = req.cf || {};
    const { browser, os, device } = parseUA(ua);
    let referrer = '', refDomain = '', search = null;
    try {
      const r = new URL(str(d.r, 2000));
      if (/^https?:$/.test(r.protocol) && !sameSite(r.hostname.replace(/^www\./, ''), hostOf(pageUrl) || site.domain)) {
        referrer = r.href.slice(0, 500); refDomain = r.hostname.replace(/^www\./, '').toLowerCase();
        const s = searchTerms(r); if (s) search = s.terms || null;
      }
    } catch {}
    let utm = {};
    try { const p = new URL(pageUrl).searchParams; utm = { s: p.get('utm_source') || p.get('ref') || '', m: p.get('utm_medium') || '', c: p.get('utm_campaign') || '' }; } catch {}
    if (!refDomain && utm.s) refDomain = '(' + str(utm.s, 80).toLowerCase() + ')';
    const sw = int(d.sw), sh = int(d.sh);
    stmts.push(env.DB.prepare(`INSERT OR IGNORE INTO visits (id, site_id, vid, start, last, actions, visit_no, ip, org, country, region, city,
      browser, os, device, screen, lang, referrer, ref_domain, search, utm_source, utm_medium, utm_campaign, landing, exit_page, bot, lat, lon)
      VALUES (?, ?, ?, ?, ?, 0, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`).bind(
      visitId, siteId, vid, t, t, Math.max(1, int(d.n, 1)), ip, str(cf.asOrganization, 120) || null, str(cf.country, 2) || null,
      str(cf.region, 80) || null, str(cf.city, 80) || null, browser, os, device, sw && sh ? `${sw}x${sh}` : null,
      str(d.l, 20) || null, referrer || null, refDomain || null, search, str(utm.s, 120) || null, str(utm.m, 120) || null,
      str(utm.c, 120) || null, type === 'pv' ? target : null, type === 'pv' ? target : null, isBotNetwork(cf.asOrganization) ? 1 : 0,
      coord(cf.latitude, 90), coord(cf.longitude, 180)));
  }
  stmts.push(env.DB.prepare('INSERT OR IGNORE INTO hits (id, visit_id, site_id, ts, type, url, title) VALUES (?, ?, ?, ?, ?, ?, ?)')
    .bind(siteId + ':' + hid, visitId, siteId, t, type, target, type === 'pv' ? str(d.ti, 300) || null : null));
  stmts.push(env.DB.prepare(`UPDATE visits SET last = MAX(last, ?), actions = actions + 1
    ${type === 'pv' ? ', exit_page = ?, landing = COALESCE(landing, ?)' : ''} WHERE id = ? AND changes() > 0`)
    .bind(...(type === 'pv' ? [t, target, target, visitId] : [t, visitId])));
  await env.DB.batch(stmts);
  return done();
}

// ------------------------------------------------------------------ dashboard API
// Every dimension the dashboard can list or filter by. Keys are the only thing clients send;
// SQL comes from this table.
const VISIT_DIMS = {
  country: 'country', city: "city || ', ' || country", region: "region || ', ' || country", org: 'org',
  browser: "rtrim(browser, '0123456789 ')", browser_version: 'browser', os: "rtrim(os, '0123456789/. ')", os_version: 'os',
  device: 'device', screen: 'screen', lang: "lower(substr(lang, 1, 2))", locale: 'lang',
  ref_domain: 'ref_domain', referrer: 'referrer', search: 'search',
  utm_source: 'utm_source', utm_medium: 'utm_medium', utm_campaign: 'utm_campaign',
  landing: 'landing', exit_page: 'exit_page', ip: 'ip',
  returning: "CASE WHEN visit_no > 1 THEN 'Returning' ELSE 'New' END",
  bot_network: "CASE WHEN bot = 1 THEN COALESCE(org, 'Unknown network') END",
};
const HIT_DIMS = { pages: ['pv', 'url'], titles: ['pv', 'title'], outbound: ['out', 'url'], downloads: ['dl', 'url'], events: ['ev', 'url'] };

function range(url) {
  const to = int(url.searchParams.get('to'), now());
  const from = int(url.searchParams.get('from'), to - DAY);
  const tz = Math.max(-14 * HOUR, Math.min(14 * HOUR, int(url.searchParams.get('tz'), 0))); // ms east of UTC
  return { from, to: Math.max(to, from + 1), tz };
}
// optional drill-down filter (?f=country&v=US) on visits
// Suspected bots are left out unless ?bots=1 (or the filter is on a bot network itself).
function visitFilter(url, withBots = false) {
  const f = url.searchParams.get('f'), v = url.searchParams.get('v');
  const base = withBots || url.searchParams.get('bots') === '1' || f === 'bot_network' ? '' : ' AND bot = 0';
  if (!f || v == null) return { sql: base, args: [] };
  if (VISIT_DIMS[f]) return { sql: base + ` AND ${VISIT_DIMS[f]} = ?`, args: [v] };
  if (f === 'vid') return { sql: base + ' AND vid = ?', args: [v] };
  if (HIT_DIMS[f]) return { sql: base + ` AND id IN (SELECT visit_id FROM hits WHERE site_id = visits.site_id AND type = ? AND ${HIT_DIMS[f][1]} = ?)`, args: [HIT_DIMS[f][0], v] };
  return { sql: base, args: [] };
}

function listStmt(env, kind, siteId, from, to, limit, flt = { sql: '', args: [] }) {
  if (VISIT_DIMS[kind]) {
    const e = VISIT_DIMS[kind];
    return env.DB.prepare(`SELECT ${e} AS k, COUNT(*) AS n, ROUND(AVG(last - start)) AS t, SUM(actions <= 1) AS b FROM visits
      WHERE site_id = ? AND start >= ? AND start < ?${flt.sql} AND ${e} IS NOT NULL AND ${e} <> '' GROUP BY k ORDER BY n DESC LIMIT ?`)
      .bind(siteId, from, to, ...flt.args, limit);
  }
  const [type, col] = HIT_DIMS[kind];
  const fsql = flt.sql ? ` AND visit_id IN (SELECT id FROM visits WHERE site_id = ? AND start >= ? AND start < ?${flt.sql})` : '';
  const fargs = flt.sql ? [siteId, from - DAY, to, ...flt.args] : [];
  return env.DB.prepare(`SELECT ${col} AS k, COUNT(*) AS n, COUNT(DISTINCT visit_id) AS u, ROUND(AVG(NULLIF(duration, 0))) AS t FROM hits
    WHERE site_id = ? AND ts >= ? AND ts < ? AND type = ?${fsql} AND ${col} IS NOT NULL AND ${col} <> '' GROUP BY k ORDER BY n DESC LIMIT ?`)
    .bind(siteId, from, to, type, ...fargs, limit);
}

const summaryStmt = (env, siteId, from, to, flt) => env.DB.prepare(`SELECT COUNT(*) AS visits, COUNT(DISTINCT vid) AS visitors,
  COALESCE(SUM(actions), 0) AS actions, COALESCE(ROUND(AVG(last - start)), 0) AS avg_time, COALESCE(SUM(actions <= 1), 0) AS bounces,
  COALESCE(SUM(visit_no > 1), 0) AS returners FROM visits WHERE site_id = ? AND start >= ? AND start < ?${flt.sql}`).bind(siteId, from, to, ...flt.args);

const DASH_LISTS = ['pages', 'ref_domain', 'search', 'country', 'browser', 'os', 'device', 'landing', 'outbound', 'downloads', 'events', 'utm_campaign'];

async function handleAdmin(req, env, path, url) {
  if (!(await adminSession(req, env))) return err(401, 'Not logged in');
  const q = (k) => url.searchParams.get(k);

  if (path === '/api/sites' && req.method === 'GET') {
    const { results } = await env.DB.prepare(`SELECT s.id, s.name, s.domain, s.created, s.ignore_ips,
      (SELECT COUNT(*) FROM visits v WHERE v.site_id = s.id AND v.last > ? AND v.bot = 0) AS online,
      (SELECT MAX(start) FROM visits v WHERE v.site_id = s.id) AS last_visit,
      (SELECT MIN(start) FROM visits v WHERE v.site_id = s.id AND v.id NOT GLOB '*:ck_*') AS first_tracked FROM sites s ORDER BY s.name`).bind(now() - ONLINE_WINDOW).all();
    return json({ sites: results });
  }
  if (path === '/api/sites' && req.method === 'POST') {
    const b = await body(req);
    const name = str(b.name, 80), domain = str(b.domain, 300).toLowerCase().replace(/^https?:\/\//, '').replace(/\/.*$/, '');
    if (!name || !domain) return err(400, 'Name and domain are required');
    const id = 10000000 + (crypto.getRandomValues(new Uint32Array(1))[0] % 89999999); // 8-digit public site id
    await env.DB.prepare('INSERT INTO sites (id, name, domain, created) VALUES (?, ?, ?, ?)').bind(id, name, domain, now()).run();
    return json({ id });
  }
  let m = path.match(/^\/api\/sites\/(\d+)$/);
  if (m) {
    const id = int(m[1]);
    siteCache.delete(id);
    if (req.method === 'POST') {
      const b = await body(req);
      const name = str(b.name, 80), domain = str(b.domain, 300).toLowerCase().replace(/^https?:\/\//, '').replace(/\/.*$/, '');
      if (!name || !domain) return err(400, 'Name and domain are required');
      await env.DB.prepare('UPDATE sites SET name = ?, domain = ?, ignore_ips = ? WHERE id = ?').bind(name, domain, str(b.ignore_ips, 2000) || null, id).run();
      return json({ ok: true });
    }
    if (req.method === 'DELETE') {
      await env.DB.batch([
        env.DB.prepare('DELETE FROM hits WHERE site_id = ?').bind(id),
        env.DB.prepare('DELETE FROM visits WHERE site_id = ?').bind(id),
        env.DB.prepare('DELETE FROM sites WHERE id = ?').bind(id),
      ]);
      return json({ ok: true });
    }
  }

  if (path === '/api/import/clicky' && req.method === 'POST') return importClicky(req, env);

  const siteId = int(q('site'));
  if (!siteId) return err(400, 'site is required');
  const { from, to, tz } = range(url);
  const flt = visitFilter(url);

  if (path === '/api/dashboard') {
    const span = to - from;
    const bucket = span <= 2 * DAY ? HOUR : DAY;
    // Comparison window (client picks: previous day/period, same day last week, …). When the range
    // includes now, the comparison stops at the same point in time: today until 3pm vs yesterday until 3pm.
    let cfrom = int(q('cfrom'), from - span), cto = int(q('cto'), from);
    if (cto <= cfrom || cto - cfrom > 3 * span + 2 * HOUR) { cfrom = from - span; cto = from; }
    const elapsed = Math.max(0, Math.min(now(), to) - from);
    const cut = Math.min(cto, cfrom + elapsed);
    const seriesStmt = (a, z) => env.DB.prepare(`SELECT CAST((start + ?) / ? AS INTEGER) AS b, COUNT(DISTINCT vid) AS visitors, COUNT(*) AS visits, SUM(actions) AS actions
        FROM visits WHERE site_id = ? AND start >= ? AND start < ?${flt.sql} GROUP BY b ORDER BY b`).bind(tz, bucket, siteId, a, z, ...flt.args);
    const stmts = [
      summaryStmt(env, siteId, from, to, flt),
      summaryStmt(env, siteId, cfrom, cut, flt), // comparison, up to the same time
      seriesStmt(from, to),
      env.DB.prepare(`SELECT (SELECT COUNT(*) FROM visits WHERE site_id = ?1 AND last > ?2${flt.sql.includes('bot = 0') ? ' AND bot = 0' : ''}) AS n,
        (SELECT COUNT(*) FROM visits WHERE site_id = ?1 AND start >= ?3 AND start < ?4 AND bot = 1) AS bots`).bind(siteId, now() - ONLINE_WINDOW, from, to),
      seriesStmt(cfrom, cto), // whole comparison window, drawn behind the current line
      ...DASH_LISTS.map((k) => listStmt(env, k, siteId, from, to, 10, flt)),
    ];
    const r = await env.DB.batch(stmts);
    const lists = Object.fromEntries(DASH_LISTS.map((k, i) => [k, r[5 + i].results]));
    return json({ summary: r[0].results[0], previous: r[1].results[0], series: r[2].results, cseries: r[4].results, bucket,
      compare: { from: cfrom, to: cto, cut, partial: cut < cto }, online: r[3].results[0].n, bots: r[3].results[0].bots, lists, now: now() });
  }
  if (path === '/api/map') {
    const [countries, points] = await env.DB.batch([
      env.DB.prepare(`SELECT country AS k, COUNT(*) AS n FROM visits WHERE site_id = ? AND start >= ? AND start < ?${flt.sql}
        AND country IS NOT NULL GROUP BY country ORDER BY n DESC`).bind(siteId, from, to, ...flt.args),
      env.DB.prepare(`SELECT ROUND(lat, 1) AS lat, ROUND(lon, 1) AS lon, COUNT(*) AS n, MAX(city) AS city, MAX(country) AS country FROM visits
        WHERE site_id = ? AND start >= ? AND start < ?${flt.sql} AND lat IS NOT NULL GROUP BY 1, 2 ORDER BY n DESC LIMIT 1500`).bind(siteId, from, to, ...flt.args),
    ]);
    return json({ countries: countries.results, points: points.results });
  }
  if (path === '/api/list') {
    const kind = q('kind');
    if (!VISIT_DIMS[kind] && !HIT_DIMS[kind]) return err(400, 'Unknown list');
    const lflt = kind === 'bot_network' ? visitFilter(url, true) : flt;
    const { results } = await listStmt(env, kind, siteId, from, to, Math.min(int(q('limit'), 100), 500), lflt).all();
    const total = (await summaryStmt(env, siteId, from, to, flt).first());
    return json({ rows: results, total });
  }
  if (path === '/api/visitors') {
    const before = int(q('before'), to);
    const { results } = await env.DB.prepare(`SELECT id, vid, start, last, actions, visit_no, ip, org, country, region, city, browser, os, device,
      screen, lang, referrer, ref_domain, search, utm_source, utm_campaign, landing, exit_page, bot FROM visits
      WHERE site_id = ? AND start >= ? AND start < ?${flt.sql} ORDER BY start DESC LIMIT 50`).bind(siteId, from, Math.min(before, to), ...flt.args).all();
    return json({ visits: results, now: now() });
  }
  if (path === '/api/visit') {
    const id = str(q('id'), 80);
    const visit = await env.DB.prepare('SELECT * FROM visits WHERE id = ? AND site_id = ?').bind(id, siteId).first();
    if (!visit) return err(404, 'Visit not found');
    const [hits, history] = await env.DB.batch([
      env.DB.prepare('SELECT ts, type, url, title, duration FROM hits WHERE visit_id = ? ORDER BY ts').bind(id),
      env.DB.prepare('SELECT id, start, actions, last - start AS dur, ref_domain FROM visits WHERE site_id = ? AND vid = ? ORDER BY start DESC LIMIT 20').bind(siteId, visit.vid),
    ]);
    return json({ visit, hits: hits.results, history: history.results, now: now() });
  }
  if (path === '/api/live') {
    const since = Math.max(int(q('since'), 0), now() - HOUR);
    const nb = q('bots') === '1' ? '' : ' AND bot = 0', nbv = q('bots') === '1' ? '' : ' AND v.bot = 0';
    const [online, hits] = await env.DB.batch([
      env.DB.prepare(`SELECT id, start, last, actions, visit_no, country, city, browser, os, device, ref_domain, exit_page, bot, lat, lon FROM visits
        WHERE site_id = ? AND last > ?${nb} ORDER BY last DESC LIMIT 200`).bind(siteId, now() - ONLINE_WINDOW),
      env.DB.prepare(`SELECT h.id, h.ts, h.type, h.url, h.title, v.id AS visit_id, v.country, v.city, v.browser, v.os, v.device, v.ref_domain,
        v.search, v.visit_no, v.actions, v.start FROM hits h JOIN visits v ON v.id = h.visit_id
        WHERE h.site_id = ? AND h.ts > ?${nbv} ORDER BY h.ts DESC LIMIT 60`).bind(siteId, since),
    ]);
    return json({ online: online.results, hits: hits.results, now: now() });
  }
  return err(404, 'Not found');
}

// ------------------------------------------------------------------ import from Clicky
// The dashboard drives this one Clicky API page at a time (Clicky allows one request at a time
// and 1,000 items per request). Rows get deterministic ids, so re-running an import never
// double-counts. The sitekey is only passed through to Clicky; it is not stored.
const CLICKY_PAGE = 500;
const LANGS = { english: 'en', spanish: 'es', french: 'fr', german: 'de', portuguese: 'pt', italian: 'it', dutch: 'nl', russian: 'ru', chinese: 'zh',
  japanese: 'ja', korean: 'ko', arabic: 'ar', hindi: 'hi', indonesian: 'id', malay: 'ms', filipino: 'fil', tagalog: 'tl', vietnamese: 'vi', thai: 'th',
  turkish: 'tr', polish: 'pl', swedish: 'sv', norwegian: 'no', danish: 'da', finnish: 'fi', greek: 'el', hebrew: 'he', romanian: 'ro', czech: 'cs',
  hungarian: 'hu', ukrainian: 'uk', swahili: 'sw', afrikaans: 'af', zulu: 'zu', bengali: 'bn', urdu: 'ur', tamil: 'ta', persian: 'fa', catalan: 'ca', croatian: 'hr', serbian: 'sr', slovak: 'sk', bulgarian: 'bg' };
const COUNTRY_NAMES = { 'united states': 'US', usa: 'US', 'united kingdom': 'GB', uk: 'GB', canada: 'CA', australia: 'AU', india: 'IN', philippines: 'PH',
  nigeria: 'NG', 'south africa': 'ZA', kenya: 'KE', ghana: 'GH', jamaica: 'JM', 'trinidad and tobago': 'TT', germany: 'DE', france: 'FR', brazil: 'BR', mexico: 'MX', ireland: 'IE', 'new zealand': 'NZ', singapore: 'SG' };
function clickyPath(u) { try { return pathOf(new URL(u, 'https://x.invalid').href); } catch { return str(u, 500); } }
function clickyItems(data) {
  const out = [];
  for (const group of Array.isArray(data) ? data : [data]) {
    if (group && group.error) throw new Error('Clicky: ' + group.error);
    for (const d of group?.dates || []) for (const it of d.items || []) out.push(it);
  }
  return out;
}
async function importClicky(req, env) {
  const b = await body(req);
  const siteId = int(b.site), cs = str(b.clickySite, 20), key = str(b.sitekey, 40), date = str(b.date, 10), page = Math.max(1, int(b.page, 1));
  const kind = b.kind === 'actions' ? 'actions' : 'visitors';
  if (!siteId || !/^\d+$/.test(cs) || !/^[A-Za-z0-9]{6,40}$/.test(key) || !/^\d{4}-\d\d-\d\d$/.test(date)) return err(400, 'Clicky site ID, sitekey and date are required');
  if (!(await env.DB.prepare('SELECT 1 FROM sites WHERE id = ?').bind(siteId).first())) return err(404, 'Unknown site');
  const form = new URLSearchParams({ site_id: cs, sitekey: key, type: kind === 'actions' ? 'actions-list' : 'visitors-list', date, limit: String(CLICKY_PAGE), page: String(page), output: 'json' });
  const res = await fetch(env.CLICKY_API || 'https://api.clicky.com/api/stats/4', { method: 'POST', body: form, headers: { 'content-type': 'application/x-www-form-urlencoded', 'user-agent': 'visitor-stats-import' } });
  if (!res.ok) return err(502, `Clicky answered ${res.status}. Try again in a minute.`);
  let items;
  try { items = clickyItems(await res.json()); } catch (e) { return err(400, e.message.startsWith('Clicky') ? e.message : 'Clicky sent something unexpected. Check the site ID and sitekey.'); }
  const stmts = [];
  if (kind === 'visitors') {
    for (const v of items) {
      if (!v.session_id || !v.time) continue;
      const start = int(v.time) * 1000;
      const geo = str(v.geolocation, 200).split(',').map((x) => x.trim()).filter(Boolean);
      const countryName = geo.length ? geo[geo.length - 1] : '';
      const cc = str(v.country_code, 2).toUpperCase() || COUNTRY_NAMES[countryName.toLowerCase()] || null;
      const os = str(v.operating_system, 60), hw = str(v.hardware, 60);
      const device = /ipad|tablet/i.test(hw + os) ? 'Tablet' : /iphone|ios|android|mobile|phone/i.test(hw + os) ? 'Mobile' : 'Desktop';
      const lang = LANGS[str(v.language, 40).toLowerCase().split(/[ (]/)[0]] || null;
      const refDomain = str(v.referrer_domain, 200).toLowerCase().replace(/^www\./, '') || null;
      const vid = 'ck_' + (str(v.uid, 40) || str(v.first_visit?.session_id, 40) || str(v.ip_address, 60) || v.session_id);
      // a re-run fills in coordinates for visits imported before the map existed
      stmts.push(env.DB.prepare(`INSERT INTO visits (id, site_id, vid, start, last, actions, visit_no, ip, org, country, region, city,
        browser, os, device, screen, lang, referrer, ref_domain, search, utm_campaign, landing, exit_page, bot, lat, lon)
        VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, NULL, ?, ?, ?)
        ON CONFLICT(id) DO UPDATE SET lat = excluded.lat, lon = excluded.lon WHERE visits.lat IS NULL AND excluded.lat IS NOT NULL`).bind(
        `${siteId}:ck_${v.session_id}`, siteId, vid, start, start + Math.max(0, int(v.time_total)) * 1000, Math.max(1, int(v.actions, 1)),
        Math.max(1, int(v.total_visits, 1)), str(v.ip_address, 60) || null, str(v.organization, 120) || null, cc,
        geo.length >= 3 ? geo[1] : null, geo.length >= 2 ? geo[0] : null, str(v.web_browser, 60) || 'Other', os || 'Other', device,
        str(v.screen_resolution, 20) || null, lang, str(v.referrer_url, 500) || null, refDomain,
        v.referrer_search ? str(v.referrer_search, 300) : null, str(v.campaign, 120) || null, v.landing_page ? clickyPath(v.landing_page) : null,
        isBotNetwork(v.organization) ? 1 : 0, coord(v.latitude, 90), coord(v.longitude, 180)));
    }
  } else {
    const TYPES = { pageview: 'pv', outbound: 'out', download: 'dl', click: 'ev' };
    const nextTime = new Map(); // session -> time of the following action (items arrive newest first)
    const exitSet = new Set();
    for (const a of items) {
      const type = TYPES[a.action_type];
      if (!type || !a.session_id || !a.time) continue;
      const t = int(a.time), visitId = `${siteId}:ck_${a.session_id}`;
      const next = nextTime.get(a.session_id);
      nextTime.set(a.session_id, t);
      const url = type === 'pv' || type === 'dl' ? clickyPath(a.action_url) : str(a.action_url || a.action_title, 500);
      const dur = type === 'pv' && next ? Math.min(1800, Math.max(0, next - t)) : 0;
      const hid = `${siteId}:ck_${a.session_id}:${t}:${type}:${(url || '').slice(-40)}`;
      stmts.push(env.DB.prepare('INSERT OR IGNORE INTO hits (id, visit_id, site_id, ts, type, url, title, duration) VALUES (?, ?, ?, ?, ?, ?, ?, ?)')
        .bind(hid, visitId, siteId, t * 1000, type, url || null, type === 'pv' ? str(a.action_title, 300) || null : null, dur));
      if (type === 'pv' && !exitSet.has(visitId)) { // newest page view of the session = exit page
        exitSet.add(visitId);
        stmts.push(env.DB.prepare('UPDATE visits SET exit_page = ? WHERE id = ? AND exit_page IS NULL').bind(url, visitId));
      }
    }
  }
  try {
    for (let i = 0; i < stmts.length; i += 100) await env.DB.batch(stmts.slice(i, i + 100));
  } catch (e) {
    const m = String(e.message || e);
    if (/limit|exceed|quota/i.test(m)) return err(429, 'Cloudflare’s daily database write limit was reached. Run the import again tomorrow; it continues where it stopped.');
    throw e;
  }
  return json({ count: items.length, more: items.length >= CLICKY_PAGE });
}

// ------------------------------------------------------------------ entry
export default {
  async fetch(req, env) {
    const url = new URL(req.url);
    const path = url.pathname;
    try {
      if (path === '/c') {
        if (req.method === 'OPTIONS') return new Response(null, { status: 204, headers: CORS });
        if (req.method !== 'POST') return new Response(null, { status: 405, headers: CORS });
        await ensureSchema(env);
        return await collect(req, env);
      }
      if (path === '/t.js') {
        console.log('t.js requested by', req.headers.get('referer') || '(no referer)');
        return new Response(PAGES['/t.js'][0], { headers: { 'content-type': PAGES['/t.js'][1], 'cache-control': 'public, max-age=3600', 'access-control-allow-origin': '*' } });
      }
      if (path.startsWith('/api/')) {
        await ensureSchema(env);
        if (path.startsWith('/api/auth/')) return await handleAuth(req, env, path);
        return await handleAdmin(req, env, path, url);
      }
      const page = PAGES[path] || (req.method === 'GET' && !path.includes('.') ? PAGES['/'] : null);
      if (!page) return new Response('Not found', { status: 404 });
      return new Response(page[0], { headers: { 'content-type': page[1], 'cache-control': path === '/world.json' ? 'public, max-age=86400' : 'no-cache', ...SECURITY_HEADERS } });
    } catch (e) {
      console.error(e);
      return path === '/c' ? new Response(null, { status: 204, headers: CORS }) : err(500, 'Server error');
    }
  },
  // daily: drop data older than ~13 months and expired logins
  async scheduled(event, env) {
    await ensureSchema(env);
    const cut = now() - RETENTION;
    await env.DB.batch([
      env.DB.prepare('DELETE FROM hits WHERE ts < ?').bind(cut),
      env.DB.prepare('DELETE FROM visits WHERE last < ?').bind(cut),
      env.DB.prepare('DELETE FROM sessions WHERE expires < ?').bind(now()),
    ]);
    await markBotVisits(env);
  },
};
