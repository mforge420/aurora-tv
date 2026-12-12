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
const RETENTION = 1096 * DAY; // 3 years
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
const dupOk = (e) => { if (!/duplicate column/i.test(String(e.message || e))) throw e; };
async function addColumn(env, table, def) {
  try { await env.DB.prepare(`ALTER TABLE ${table} ADD COLUMN ${def}`).run(); return true; } catch (e) { dupOk(e); return false; }
}
function ensureSchema(env) {
  if (!schemaReady) schemaReady = (async () => {
    await env.DB.batch(SCHEMA.map((s) => env.DB.prepare(s)));
    await addColumn(env, 'visits', 'bot INTEGER NOT NULL DEFAULT 0'); // v2: suspected-bot flag
    for (const col of ['lat', 'lon']) await addColumn(env, 'visits', `${col} REAL`); // v3: map coordinates
    // v4: daily summaries. first_visit / first_tracked are kept on the site so nothing has to scan visits for them.
    await addColumn(env, 'sites', 'tz INTEGER');
    await addColumn(env, 'sites', 'first_visit INTEGER');
    if (await addColumn(env, 'sites', 'first_tracked INTEGER')) {
      await env.DB.prepare(`UPDATE sites SET first_visit = (SELECT MIN(start) FROM visits v WHERE v.site_id = sites.id),
        first_tracked = (SELECT MIN(start) FROM visits v WHERE v.site_id = sites.id AND v.id NOT GLOB '*:ck_*')`).run();
    }
    // the set of summarised reports changed: summarise every day again (the hourly job and reports redo them)
    const roll = await env.DB.prepare("SELECT v FROM meta WHERE k = 'rollup'").first();
    if (roll?.v !== ROLL_VERSION) {
      await env.DB.batch([env.DB.prepare('DELETE FROM daily'), env.DB.prepare('DELETE FROM daily_state'),
        env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('rollup', ?)").bind(ROLL_VERSION)]);
    }
    // pageviews joined the summaries: count them once for days already summarised instead of redoing every day
    if (!(await env.DB.prepare("SELECT v FROM meta WHERE k = 'pv'").first())) {
      const D = `CAST((h.ts + s.tz) / ${DAY} AS INTEGER)`;
      await env.DB.batch([env.DB.prepare(`INSERT OR REPLACE INTO daily (${COLS}) SELECT h.site_id, '_pv', ${D} AS d, COALESCE(v.bot, 0) AS vb, '',
        COUNT(*), 0, 0, 0, 0, 0, 0, NULL FROM hits h JOIN sites s ON s.id = h.site_id AND s.tz IS NOT NULL LEFT JOIN visits v ON v.id = h.visit_id
        WHERE h.type = 'pv' AND EXISTS (SELECT 1 FROM daily_state ds WHERE ds.site_id = h.site_id AND ds.day = ${D}) GROUP BY h.site_id, d, vb`),
        env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('pv', '1')")]);
    }
    // re-flag stored visits whenever the list of hosting networks changes
    const ver = await env.DB.prepare("SELECT v FROM meta WHERE k = 'bot_networks'").first();
    if (ver?.v !== BOT_VERSION) {
      await markBotVisits(env);
      await env.DB.prepare("INSERT OR REPLACE INTO meta (k, v) VALUES ('bot_networks', ?)").bind(BOT_VERSION).run();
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
const BOT_VERSION = String(BOT_NETWORKS.join('|').split('').reduce((h, c) => (h * 31 + c.charCodeAt(0)) | 0, 7));
// flags stored visits (recorded before the flag existed, imported, or before a network joined the list);
// the days they belong to are summarised again
async function markBotVisits(env) {
  const { results } = await env.DB.prepare(`UPDATE visits SET bot = 1 WHERE bot = 0 AND org IS NOT NULL AND ${BOT_SQL} RETURNING site_id, start`).all();
  const bySite = new Map();
  for (const r of results || []) { const x = bySite.get(r.site_id) || [Infinity, -Infinity]; bySite.set(r.site_id, [Math.min(x[0], r.start), Math.max(x[1], r.start)]); }
  for (const [site, [a, z]] of bySite) await invalidate(env, site, a, z);
}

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
  const site = await env.DB.prepare('SELECT id, domain, ignore_ips, first_tracked FROM sites WHERE id = ?').bind(id).first();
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
  if (site.first_tracked == null) { // first tracked visit of this site
    site.first_tracked = t;
    stmts.push(env.DB.prepare('UPDATE sites SET first_tracked = COALESCE(first_tracked, ?1), first_visit = MIN(COALESCE(first_visit, ?1), ?1) WHERE id = ?2').bind(t, siteId));
  }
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
// traffic source groups, worked out from the referrer and campaign tags
const AD_MEDIUMS = ['cpc', 'ppc', 'cpm', 'paid', 'paidsearch', 'paid_search', 'paid-search', 'paidsocial', 'paid_social', 'paid-social', 'display', 'ads', 'ad', 'banner'];
const AD_HOSTS = ['doubleclick', 'googleads', 'googlesyndication', 'syndicatedsearch', 'adservice', 'taboola', 'outbrain', 'mgid', 'criteo', 'adnxs', 'adsterra', 'propellerads'];
const SEARCH_NAMES = ['google', 'bing', 'yahoo', 'duckduckgo', 'yandex', 'baidu', 'ecosia', 'startpage', 'qwant', 'ask', 'naver', 'aol', 'seznam', 'msn'];
const EMAIL_MEDIUMS = ['email', 'e-mail', 'newsletter', 'mail'];
const EMAIL_NAMES = ['beehiiv', 'mailchimp', 'substack', 'convertkit', 'kit', 'mailerlite', 'klaviyo', 'sendinblue', 'brevo', 'aweber', 'getresponse',
  'constantcontact', 'campaign-archive', 'mail', 'outlook', 'newsletter', 'flodesk', 'buttondown', 'ghost', 'moosend', 'omnisend'];
const SOCIAL_NAMES = ['facebook', 'instagram', 'linkedin', 'pinterest', 'reddit', 'youtube', 'tiktok', 'whatsapp', 'telegram', 'snapchat', 'quora', 'tumblr', 'twitter', 'threads', 'messenger'];
const SOCIAL_HOSTS = ['t.co', 'x.com', 'fb.me', 'fb.com', 'lnkd.in', 'youtu.be', 'wa.me', 't.me', 'vk.com', 'ok.ru'];
// a name matches name.tld, sub.name.tld and a campaign-only source "(name…)"; a host matches itself and its subdomains.
// ORs are nested as a balanced tree: a flat chain would pass SQLite's expression depth limit of 100.
const anyOf = (t) => (t.length === 1 ? t[0] : `(${anyOf(t.slice(0, t.length >> 1))} OR ${anyOf(t.slice(t.length >> 1))})`);
const byName = (e) => `(ref_domain LIKE '${e}.%' OR ref_domain LIKE '%.${e}.%' OR ref_domain LIKE '(${e}%')`;
const byHost = (e) => `(ref_domain = '${e}' OR ref_domain LIKE '%.${e}')`;
const SOURCE_SQL = `CASE
  WHEN lower(utm_medium) IN (${AD_MEDIUMS.map((m) => `'${m}'`).join(', ')}) OR ${anyOf(AD_HOSTS.map((e) => `instr(ref_domain, '${e}') > 0`))} THEN 'Advertising'
  WHEN lower(utm_medium) IN (${EMAIL_MEDIUMS.map((m) => `'${m}'`).join(', ')}) OR ${anyOf(EMAIL_NAMES.map(byName))} THEN 'Newsletter'
  WHEN search IS NOT NULL OR ${anyOf([...SEARCH_NAMES.map(byName), byHost('search.brave.com')])} THEN 'Searches'
  WHEN ${anyOf([...SOCIAL_NAMES.map(byName), ...SOCIAL_HOSTS.map(byHost)])} THEN 'Social media'
  WHEN ref_domain IS NOT NULL AND ref_domain <> '' THEN 'Links'
  ELSE 'Direct' END`;
const VISIT_DIMS = {
  source: SOURCE_SQL,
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
// Filters on visits. ?flt=[{"f":"country","op":"is","v":["TT","JM"]},…] (all must match); the older ?f=…&v=… still works.
// op: is (any of the values), not (none of them), contains (any of them, as text), not_contains (none of them, as text). Suspected bots are left out unless ?bots=1.
const FILTER_OPS = new Set(['is', 'not', 'contains', 'not_contains']);
function parseFilters(url) {
  let list = [];
  try { const j = JSON.parse(url.searchParams.get('flt') || '[]'); if (Array.isArray(j)) list = j; } catch {}
  const f = url.searchParams.get('f'), v = url.searchParams.get('v');
  if (f && v != null) list.push({ f, op: 'is', v: [v] });
  return list.slice(0, 8).map((x) => ({ f: String(x?.f || ''), op: FILTER_OPS.has(x?.op) ? x.op : 'is',
    v: (Array.isArray(x?.v) ? x.v : [x?.v]).filter((y) => y != null && y !== '').slice(0, 30).map((y) => String(y).slice(0, 500)) }))
    .filter((x) => x.v.length && (VISIT_DIMS[x.f] || HIT_DIMS[x.f] || x.f === 'vid'));
}
const likeArg = (v) => '%' + v.replace(/[\\%_]/g, (c) => '\\' + c) + '%';
function visitFilter(url) {
  const list = parseFilters(url);
  const bots = url.searchParams.get('bots') === '1' || list.some((x) => x.f === 'bot_network' && (x.op === 'is' || x.op === 'contains')) ? 1 : 0;
  if (!list.length) return { sql: '', args: [], bots };
  const { from, to } = range(url);
  // hits are looked up within the range plus the comparison window, and a day for visits that run past the end
  const lo = Math.min(from, int(url.searchParams.get('cfrom'), from)) - DAY, hi = Math.max(to, int(url.searchParams.get('cto'), to)) + DAY;
  const site = int(url.searchParams.get('site'));
  let sql = '', args = [], pvSql = '', pvArgs = [];
  for (const { f, op, v } of list) {
    const marks = v.map(() => '?').join(', ');
    const like = (e) => '(' + v.map(() => `${e} LIKE ? ESCAPE '\\'`).join(' OR ') + ')';
    if (HIT_DIMS[f]) { // visits that include (or never include) a matching page/link; matching hits are found once (index hits_url)
      const [type, col] = HIT_DIMS[f];
      const text = op === 'contains' || op === 'not_contains', neg = op === 'not' || op === 'not_contains';
      const cond = text ? like(col) : `${col} IN (${marks})`;
      sql += ` AND id ${neg ? 'NOT IN' : 'IN'} (SELECT visit_id FROM hits WHERE site_id = ? AND ${cond} AND type = ? AND ts >= ? AND ts < ?)`;
      args.push(site, ...(text ? v.map(likeArg) : v), type, lo, hi);
      if (type === 'pv') { // pageviews then count only the matching (or the other) pages, as Plausible does
        const hc = text ? like('h.' + col) : `h.${col} IN (${marks})`;
        pvSql += neg ? ` AND (h.${col} IS NULL OR NOT ${hc})` : ` AND ${hc}`;
        pvArgs.push(...(text ? v.map(likeArg) : v));
      }
      continue;
    }
    const e = f === 'vid' ? 'vid' : VISIT_DIMS[f];
    if (op === 'contains') { sql += ' AND ' + like(e); args.push(...v.map(likeArg)); }
    else if (op === 'not_contains') { sql += ` AND (${e} IS NULL OR NOT ${like(e)})`; args.push(...v.map(likeArg)); }
    else if (op === 'not') { sql += ` AND (${e} IS NULL OR ${e} NOT IN (${marks}))`; args.push(...v); }
    else { sql += ` AND ${e} IN (${marks})`; args.push(...v); }
  }
  return { sql, args, bots, on: true, pv: { sql: pvSql, args: pvArgs } };
}

// ------------------------------------------------------------------ daily summaries
// Recounting raw visits for every report is what used up D1's free daily read allowance. Each
// finished day is summarised once (in the site's time zone) into `daily`; reports read whole days
// from there and only count the rest (normally today) from raw visits.
const ROLL_VISIT = Object.keys(VISIT_DIMS).filter((k) => k !== 'ip');
// bump when a summarised report changes (the stored value is what is live; the source grouping was only rewritten, not changed)
const ROLL_VERSION = '3:' + ROLL_VISIT.join(','); // 3: Newsletter channel
const ALL_DIMS = ['_total', '_pt', '_pv', ...ROLL_VISIT, ...Object.keys(HIT_DIMS)];
const DIMS_IN = ALL_DIMS.map((d) => `'${d}'`).join(', ');
const SETTLE = 2 * HOUR; // a day is summarised once its last visits can no longer change
const dayOf = (ms, tz) => Math.floor((ms + tz) / DAY);
const dayStart = (d, tz) => d * DAY - tz;
const COLS = 'site_id, dim, day, bot, k, n, u, t, c, b, a, r, x';

function rollStmts(env, siteId, d, tz) {
  const s = dayStart(d, tz), e = s + DAY;
  const P = (sql) => env.DB.prepare(sql).bind(siteId, d, s, e);
  const V = 'FROM visits WHERE site_id = ?1 AND start >= ?3 AND start < ?4';
  return [
    env.DB.prepare(`DELETE FROM daily WHERE site_id = ? AND dim IN (${DIMS_IN}) AND day = ?`).bind(siteId, d),
    P(`INSERT INTO daily (${COLS}) SELECT ?1, '_total', ?2, bot, '', COUNT(*), COUNT(DISTINCT vid), SUM(last - start), 0,
      SUM(actions <= 1), SUM(actions), SUM(visit_no > 1), NULL ${V} GROUP BY bot`),
    P(`INSERT INTO daily (${COLS}) SELECT ?1, '_pt', ?2, bot, ROUND(lat, 1) || ',' || ROUND(lon, 1) AS pk, COUNT(*), 0, 0, 0, 0, 0, 0,
      COALESCE(MAX(city), '') || '|' || COALESCE(MAX(country), '') ${V} AND lat IS NOT NULL GROUP BY bot, pk`),
    P(`INSERT INTO daily (${COLS}) SELECT ?1, '_pv', ?2, COALESCE(v.bot, 0) AS vb, '', COUNT(*), 0, 0, 0, 0, 0, 0, NULL
      FROM hits h LEFT JOIN visits v ON v.id = h.visit_id WHERE h.site_id = ?1 AND h.ts >= ?3 AND h.ts < ?4 AND h.type = 'pv' GROUP BY vb`),
    ...ROLL_VISIT.map((dim) => P(`INSERT INTO daily (${COLS}) SELECT ?1, '${dim}', ?2, bot, ${VISIT_DIMS[dim]} AS dk, COUNT(*), COUNT(DISTINCT vid),
      SUM(last - start), 0, SUM(actions <= 1), SUM(actions), 0, NULL ${V} AND dk IS NOT NULL AND dk <> '' GROUP BY bot, dk`)),
    ...Object.entries(HIT_DIMS).map(([dim, [type, col]]) => P(`INSERT INTO daily (${COLS}) SELECT ?1, '${dim}', ?2, COALESCE(v.bot, 0) AS vb,
      h.${col} AS dk, COUNT(*), COUNT(DISTINCT h.visit_id), SUM(h.duration), SUM(h.duration > 0), 0, 0, 0, NULL
      FROM hits h LEFT JOIN visits v ON v.id = h.visit_id WHERE h.site_id = ?1 AND h.ts >= ?3 AND h.ts < ?4 AND h.type = '${type}'
      AND h.${col} IS NOT NULL AND h.${col} <> '' GROUP BY vb, dk`)),
    env.DB.prepare('INSERT OR REPLACE INTO daily_state (site_id, day, rolled) VALUES (?, ?, ?)').bind(siteId, d, now()),
  ];
}
const rollDay = (env, siteId, d, tz) => env.DB.batch(rollStmts(env, siteId, d, tz));

// data for [a, z] changed (import, re-flagged bots): those days are summarised again later
async function invalidate(env, siteId, a, z) {
  const site = await env.DB.prepare('SELECT tz FROM sites WHERE id = ?').bind(siteId).first();
  if (site?.tz == null) return;
  const d0 = dayOf(a, site.tz) - 1, d1 = dayOf(z, site.tz) + 1; // visits can straddle midnight
  await env.DB.batch([
    env.DB.prepare('DELETE FROM daily_state WHERE site_id = ? AND day BETWEEN ? AND ?').bind(siteId, d0, d1),
    env.DB.prepare(`DELETE FROM daily WHERE site_id = ? AND dim IN (${DIMS_IN}) AND day BETWEEN ? AND ?`).bind(siteId, d0, d1),
  ]);
}

// days not summarised yet, newest first, from the site's first visit until the last settled day
async function pendingDays(env, site, lo, hi) {
  if (site.tz == null || site.first_visit == null) return [];
  lo = Math.max(lo, dayOf(site.first_visit, site.tz));
  hi = Math.min(hi, dayOf(now() - SETTLE, site.tz) - 1);
  if (hi < lo) return [];
  const { results } = await env.DB.prepare('SELECT day FROM daily_state WHERE site_id = ? AND day BETWEEN ? AND ?').bind(site.id, lo, hi).all();
  const done = new Set(results.map((r) => r.day));
  const out = [];
  for (let d = hi; d >= lo; d--) if (!done.has(d)) out.push(d);
  return out;
}

// Splits [from, to) into summarised whole days and raw intervals. Summarises up to `budget` missing days on the way.
async function plan(env, site, from, to, flt, budget = 3) {
  if (site.first_visit == null) return { days: null, raw: [] }; // no data at all
  // nothing exists before the first visit's day
  from = Math.max(from, site.tz == null ? site.first_visit - DAY : dayStart(dayOf(site.first_visit, site.tz), site.tz));
  if (to <= from) return { days: null, raw: [] };
  if (flt.on || site.tz == null) return { days: null, raw: [[from, to]] }; // drill-downs count raw visits
  const tz = site.tz;
  const lo = Math.ceil((from + tz) / DAY), hi = Math.floor((to + tz) / DAY) - 1; // whole days inside the range
  if (hi < lo) return { days: null, raw: [[from, to]] };
  const pending = await pendingDays(env, site, lo, hi);
  const missing = new Set(pending);
  for (const d of pending.slice(0, budget)) {
    try { await rollDay(env, site.id, d, tz); missing.delete(d); } catch (e) { console.error('roll failed', d, e); break; }
  }
  const settled = dayOf(now() - SETTLE, tz) - 1;
  const firstDay = dayOf(site.first_visit, tz);
  const isRolled = (d) => d < firstDay || (d <= settled && !missing.has(d)); // days before any data count as empty summaries
  const raw = [];
  const add = (a, z) => { if (z <= a) return; const l = raw[raw.length - 1]; if (l && l[1] === a) l[1] = z; else raw.push([a, z]); };
  add(from, dayStart(lo, tz));
  for (let d = lo; d <= hi; d++) if (!isRolled(d)) add(dayStart(d, tz), dayStart(d + 1, tz));
  add(dayStart(hi + 1, tz), to);
  const anyRolled = Array.from({ length: hi - lo + 1 }, (_, i) => lo + i).some((d) => d >= firstDay && isRolled(d));
  return { days: anyRolled ? [Math.max(lo, firstDay), hi] : null, raw };
}
// SQL for "col is inside the raw interval [a, z)"; each interval gets its own statement so the index range stays tight
const within = (col, [a, z]) => ({ sql: `${col} >= ? AND ${col} < ?`, args: [a, z] });

// Each report is built from up to two statements (summaries + raw) that run in one batch, then merged.
function sumRows(rows, keep) { // merges rows by k, adding the counters
  const m = new Map();
  for (const r of rows) {
    const o = m.get(r.k);
    if (!o) { m.set(r.k, { ...r }); continue; }
    for (const f of ['n', 'u', 't', 'c', 'b', 'a', 'r']) o[f] = (o[f] || 0) + (r[f] || 0);
    if (!o.x && r.x) o.x = r.x;
  }
  return [...m.values()].sort((a, b) => b.n - a.n).slice(0, keep);
}
const dailyStmt = (env, site, p, dim, bots, limit) => env.DB.prepare(`SELECT k, SUM(n) AS n, SUM(u) AS u, SUM(t) AS t, SUM(c) AS c, SUM(b) AS b,
  SUM(a) AS a, SUM(r) AS r, MAX(x) AS x FROM daily WHERE site_id = ? AND dim = ? AND day BETWEEN ? AND ? AND bot <= ? GROUP BY k ORDER BY n DESC LIMIT ?`)
  .bind(site.id, dim, p.days[0], p.days[1], bots, limit);

function listQuery(env, site, p, kind, limit, flt) {
  const merging = (p.days ? 1 : 0) + p.raw.length > 1;
  const cap = merging ? Math.max(limit * 5, 500) : limit;
  const stmts = [];
  if (p.days) stmts.push(dailyStmt(env, site, p, kind, flt.bots, cap));
  for (const iv of p.raw) {
    if (VISIT_DIMS[kind]) {
      const e = VISIT_DIMS[kind], w = within('start', iv);
      stmts.push(env.DB.prepare(`SELECT ${e} AS k, COUNT(*) AS n, COUNT(DISTINCT vid) AS u, SUM(last - start) AS t, SUM(actions <= 1) AS b,
        SUM(actions) AS a FROM visits WHERE site_id = ? AND ${w.sql} AND bot <= ?${flt.sql} AND ${e} IS NOT NULL AND ${e} <> '' GROUP BY k ORDER BY n DESC LIMIT ?`)
        .bind(site.id, ...w.args, flt.bots, ...flt.args, cap));
    } else {
      const [type, col] = HIT_DIMS[kind], w = within('h.ts', iv);
      const f = flt.on ? { sql: ` AND h.visit_id IN (SELECT id FROM visits WHERE site_id = ? AND start >= ? AND start < ?${flt.sql})`,
        args: [site.id, iv[0] - DAY, iv[1], ...flt.args] } : { sql: '', args: [] };
      stmts.push(env.DB.prepare(`SELECT h.${col} AS k, COUNT(*) AS n, COUNT(DISTINCT h.visit_id) AS u, SUM(h.duration) AS t, SUM(h.duration > 0) AS c
        FROM hits h LEFT JOIN visits v ON v.id = h.visit_id WHERE h.site_id = ? AND ${w.sql} AND h.type = ? AND COALESCE(v.bot, 0) <= ?${f.sql}
        AND h.${col} IS NOT NULL AND h.${col} <> '' GROUP BY k ORDER BY n DESC LIMIT ?`).bind(site.id, ...w.args, type, flt.bots, ...f.args, cap));
    }
  }
  const hit = !!HIT_DIMS[kind];
  return { stmts, merge: (res) => sumRows(res.flatMap((r) => r.results), limit).map((r) => hit
    ? { k: r.k, n: r.n, u: r.u, t: r.c ? Math.round(r.t / r.c) : null }
    : { k: r.k, n: r.n, t: r.n ? Math.round(r.t / r.n) : 0, b: r.b }) };
}

// pageviews in a raw interval, by bot flag; with filters, only those of the matching visits (and pages)
// bucket: group by time bucket (and leave out bots) instead of by bot flag
function pvStmt(env, site, iv, flt, bucket) {
  const w = within('h.ts', iv);
  const f = flt.on ? { sql: ` AND h.visit_id IN (SELECT id FROM visits WHERE site_id = ? AND start >= ? AND start < ?${flt.sql})${flt.pv.sql}`,
    args: [site.id, iv[0] - DAY, iv[1], ...flt.args, ...flt.pv.args] } : { sql: '', args: [] };
  const from = `FROM hits h LEFT JOIN visits v ON v.id = h.visit_id WHERE h.site_id = ? AND ${w.sql} AND h.type = 'pv'${f.sql}`;
  if (!bucket) return env.DB.prepare(`SELECT COALESCE(v.bot, 0) AS bot, COUNT(*) AS pv ${from} GROUP BY bot`).bind(site.id, ...w.args, ...f.args);
  return env.DB.prepare(`SELECT CAST((h.ts + ?) / ? AS INTEGER) AS b, COUNT(*) AS pageviews ${from} AND COALESCE(v.bot, 0) <= ? GROUP BY b`)
    .bind(bucket.tz, bucket.size, site.id, ...w.args, ...f.args, flt.bots);
}

function summaryQuery(env, site, p, flt) {
  const stmts = [];
  if (p.days) stmts.push(env.DB.prepare(`SELECT bot, SUM(n) AS n, SUM(u) AS u, SUM(t) AS t, SUM(b) AS b, SUM(a) AS a, SUM(r) AS r FROM daily
    WHERE site_id = ? AND dim = '_total' AND day BETWEEN ? AND ? GROUP BY bot`).bind(site.id, p.days[0], p.days[1]));
  if (p.days) stmts.push(env.DB.prepare(`SELECT bot, SUM(n) AS pv FROM daily WHERE site_id = ? AND dim = '_pv' AND day BETWEEN ? AND ? GROUP BY bot`)
    .bind(site.id, p.days[0], p.days[1]));
  for (const iv of p.raw) stmts.push(pvStmt(env, site, iv, flt));
  for (const iv of p.raw) {
    const w = within('start', iv);
    stmts.push(env.DB.prepare(`SELECT bot, COUNT(*) AS n, COUNT(DISTINCT vid) AS u, SUM(last - start) AS t, SUM(actions <= 1) AS b,
      SUM(actions) AS a, SUM(visit_no > 1) AS r FROM visits WHERE site_id = ? AND ${w.sql}${flt.sql} GROUP BY bot`).bind(site.id, ...w.args, ...flt.args));
  }
  return { stmts, merge: (res) => {
    const s = { n: 0, u: 0, t: 0, b: 0, a: 0, r: 0, pv: 0 }; let bots = 0;
    for (const row of res.flatMap((r) => r.results)) {
      if (row.bot) bots += row.n || 0;
      if (row.bot > flt.bots) continue;
      for (const f in s) s[f] += row[f] || 0;
    }
    return { visits: s.n, visitors: s.u, pageviews: s.pv, actions: s.a, avg_time: s.n ? Math.round(s.t / s.n) : 0, bounces: s.b, returners: s.r, bots };
  } };
}

// visitors per hour or per day; bucket number = floor((time + viewer's tz) / bucket)
function seriesQuery(env, site, p, flt, bucket, tz) {
  const stmts = [];
  const useDays = bucket === DAY && p.days;
  if (useDays) stmts.push(env.DB.prepare(`SELECT day, SUM(n) AS visits, SUM(u) AS visitors, SUM(a) AS actions, SUM(b) AS bounces, SUM(t) AS t, SUM(r) AS r FROM daily
    WHERE site_id = ? AND dim = '_total' AND day BETWEEN ? AND ? AND bot <= ? GROUP BY day`).bind(site.id, p.days[0], p.days[1], flt.bots));
  if (useDays) stmts.push(env.DB.prepare(`SELECT day, SUM(n) AS pageviews FROM daily
    WHERE site_id = ? AND dim = '_pv' AND day BETWEEN ? AND ? AND bot <= ? GROUP BY day`).bind(site.id, p.days[0], p.days[1], flt.bots));
  const raw = useDays ? p.raw : p.span;
  for (const iv of raw) stmts.push(pvStmt(env, site, iv, flt, { tz, size: bucket }));
  for (const iv of raw) {
    const w = within('start', iv);
    stmts.push(env.DB.prepare(`SELECT CAST((start + ?) / ? AS INTEGER) AS b, COUNT(DISTINCT vid) AS visitors, COUNT(*) AS visits, SUM(actions) AS actions,
      SUM(actions <= 1) AS bounces, SUM(last - start) AS t, SUM(visit_no > 1) AS r FROM visits WHERE site_id = ? AND ${w.sql} AND bot <= ?${flt.sql} GROUP BY b`).bind(tz, bucket, site.id, ...w.args, flt.bots, ...flt.args));
  }
  return { stmts, merge: (res) => {
    const m = new Map();
    const add = (b, r) => {
      const o = m.get(b) || { b, visitors: 0, visits: 0, pageviews: 0, actions: 0, bounces: 0, t: 0, r: 0 };
      for (const f of ['visitors', 'visits', 'pageviews', 'actions', 'bounces', 't', 'r']) o[f] += r[f] || 0;
      m.set(b, o);
    };
    res.forEach((r, i) => r.results.forEach((row) => (useDays && i < 2 ? add(Math.floor((dayStart(row.day, site.tz) + tz) / DAY), row) : add(row.b, row))));
    return [...m.values()].sort((a, b) => a.b - b.b);
  } };
}

function pointsQuery(env, site, p, flt) {
  const stmts = [];
  if (p.days) stmts.push(dailyStmt(env, site, p, '_pt', flt.bots, 3000));
  for (const iv of p.raw) {
    const w = within('start', iv);
    stmts.push(env.DB.prepare(`SELECT ROUND(lat, 1) || ',' || ROUND(lon, 1) AS k, COUNT(*) AS n, COALESCE(MAX(city), '') || '|' || COALESCE(MAX(country), '') AS x
      FROM visits WHERE site_id = ? AND ${w.sql} AND bot <= ?${flt.sql} AND lat IS NOT NULL GROUP BY k ORDER BY n DESC LIMIT 3000`).bind(site.id, ...w.args, flt.bots, ...flt.args));
  }
  return { stmts, merge: (res) => sumRows(res.flatMap((r) => r.results), 1500).map((r) => {
    const [lat, lon] = r.k.split(',').map(Number), [city, country] = (r.x || '|').split('|');
    return { lat, lon, n: r.n, city: city || null, country: country || null };
  }) };
}

// runs several queries in one D1 batch
async function runQueries(env, queries) {
  const all = queries.flatMap((q) => q.stmts);
  const res = all.length ? await env.DB.batch(all) : [];
  console.log('rows read:', res.reduce((n, r) => n + (r.meta?.rows_read || 0), 0));
  let i = 0;
  return queries.map((q) => { const part = res.slice(i, i += q.stmts.length); return q.merge(part); });
}

async function loadSite(env, siteId, tz) {
  const site = await env.DB.prepare('SELECT id, tz, first_visit FROM sites WHERE id = ?').bind(siteId).first();
  if (site && site.tz == null) { // the owner's time zone decides where summarised days start
    site.tz = tz;
    await env.DB.prepare('UPDATE sites SET tz = ? WHERE id = ? AND tz IS NULL').bind(tz, siteId).run();
  }
  return site;
}

// comparison window (previous day/period, same day last week, …). When the range includes now, the
// comparison stops at the same point in time: today until 3pm vs yesterday until 3pm.
function compareWindow(url, from, to, always) {
  const span = to - from;
  if (!always && !url.searchParams.get('cfrom')) return null;
  let cfrom = int(url.searchParams.get('cfrom'), from - span), cto = int(url.searchParams.get('cto'), from);
  if (cto <= cfrom || cto - cfrom > 367 * DAY) { cfrom = from - span; cto = from; }
  // like for like: a same-length comparison stops at the same point in time; custom dates of another length count in full
  const same = Math.abs((cto - cfrom) - span) < 2 * HOUR;
  const cut = same ? Math.min(cto, cfrom + Math.max(0, Math.min(now(), to) - from)) : cto;
  return { from: cfrom, to: cto, cut, partial: cut < cto };
}
// adds p = the same row's count in the comparison period
const withPrev = (rows, prev) => { const m = new Map(prev.map((r) => [r.k, r.n])); return rows.map((r) => ({ ...r, p: m.get(r.k) || 0 })); };

const DASH_LISTS = ['source', 'pages', 'ref_domain', 'search', 'country', 'browser', 'os', 'device', 'landing', 'outbound', 'downloads', 'events', 'utm_campaign'];

async function handleAdmin(req, env, path, url) {
  if (!(await adminSession(req, env))) return err(401, 'Not logged in');
  const q = (k) => url.searchParams.get(k);

  if (path === '/api/sites' && req.method === 'GET') {
    // index lookups only: this is polled while the dashboard is open
    const { results } = await env.DB.prepare(`SELECT s.id, s.name, s.domain, s.created, s.ignore_ips, s.first_tracked, s.first_visit,
      (SELECT COUNT(*) FROM visits v WHERE v.site_id = s.id AND v.last > ? AND v.bot = 0) AS online,
      (SELECT MAX(start) FROM visits v WHERE v.site_id = s.id) AS last_visit FROM sites s ORDER BY s.name`).bind(now() - ONLINE_WINDOW).all();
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
        env.DB.prepare('DELETE FROM daily WHERE site_id = ?').bind(id),
        env.DB.prepare('DELETE FROM daily_state WHERE site_id = ?').bind(id),
        env.DB.prepare('DELETE FROM sites WHERE id = ?').bind(id),
      ]);
      return json({ ok: true });
    }
  }

  if (path === '/api/import/clicky' && req.method === 'POST') return importClicky(req, env);

  // saved filter sets ("segments")
  if (path === '/api/segments' && req.method === 'GET') {
    const { results } = await env.DB.prepare('SELECT id, name, filters FROM segments WHERE site_id = ? ORDER BY name').bind(int(q('site'))).all();
    return json({ segments: results.map((r) => ({ ...r, filters: JSON.parse(r.filters) })) });
  }
  if (path === '/api/segments' && req.method === 'POST') {
    const b = await body(req);
    const name = str(b.name, 80), site = int(b.site);
    const filters = parseFilters(new URL('http://x/?flt=' + encodeURIComponent(JSON.stringify(b.filters || []))));
    if (!name || !site || !filters.length) return err(400, 'A name and at least one filter are needed');
    await env.DB.prepare('INSERT INTO segments (site_id, name, filters, created) VALUES (?, ?, ?, ?)').bind(site, name, JSON.stringify(filters), now()).run();
    return json({ ok: true });
  }
  if ((m = path.match(/^\/api\/segments\/(\d+)$/)) && req.method === 'DELETE') {
    await env.DB.prepare('DELETE FROM segments WHERE id = ?').bind(int(m[1])).run();
    return json({ ok: true });
  }

  const siteId = int(q('site'));
  if (!siteId) return err(400, 'site is required');
  const { from, to, tz } = range(url);
  const flt = visitFilter(url);
  const needsSite = ['/api/dashboard', '/api/map', '/api/list'].includes(path);
  const site = needsSite && await loadSite(env, siteId, tz);
  if (needsSite && !site) return err(404, 'Unknown site');

  if (path === '/api/dashboard') {
    const span = to - from;
    const bucket = span <= 2 * DAY ? HOUR : DAY;
    const { from: cfrom, to: cto, cut, partial } = compareWindow(url, from, to, true);
    const p = await plan(env, site, from, to, flt);
    const pc = await plan(env, site, cfrom, cut, flt, 1);
    const pcs = await plan(env, site, cfrom, cto, flt, 0);
    p.span = [[from, to]]; pcs.span = [[cfrom, cto]];
    const lists = DASH_LISTS.map((k) => listQuery(env, site, p, k, 10, flt));
    const plists = DASH_LISTS.map((k) => listQuery(env, site, pc, k, 300, flt)); // for each row's change
    const online = { stmts: [env.DB.prepare(`SELECT COUNT(*) AS n FROM visits WHERE site_id = ? AND last > ? AND bot <= ?`).bind(siteId, now() - ONLINE_WINDOW, flt.bots)],
      merge: (r) => r[0].results[0].n };
    const [summary, previous, series, cseries, on, ...lr] = await runQueries(env, [
      summaryQuery(env, site, p, flt), summaryQuery(env, site, pc, flt), seriesQuery(env, site, p, flt, bucket, tz), seriesQuery(env, site, pcs, flt, bucket, tz),
      online, ...lists, ...plists]);
    return json({ summary, previous, series, cseries, bucket, compare: { from: cfrom, to: cto, cut, partial },
      online: on, bots: summary.bots, lists: Object.fromEntries(DASH_LISTS.map((k, i) => [k, withPrev(lr[i], lr[DASH_LISTS.length + i])])), now: now() });
  }
  if (path === '/api/map') {
    const p = await plan(env, site, from, to, flt);
    const [countries, points] = await runQueries(env, [listQuery(env, site, p, 'country', 300, flt), pointsQuery(env, site, p, flt)]);
    return json({ countries: countries.map(({ k, n }) => ({ k, n })), points });
  }
  if (path === '/api/list') {
    const kind = q('kind');
    if (!VISIT_DIMS[kind] && !HIT_DIMS[kind]) return err(400, 'Unknown list');
    const p = await plan(env, site, from, to, kind === 'ip' ? { ...flt, on: true } : flt); // IP addresses are not summarised
    const lflt = kind === 'bot_network' ? { ...flt, bots: 1 } : flt;
    const limit = Math.min(int(q('limit'), 100), 500);
    const cw = compareWindow(url, from, to, false);
    const pc = cw && await plan(env, site, cw.from, cw.cut, kind === 'ip' ? { ...flt, on: true } : flt, 1);
    const [rows, total, prows, ptotal] = await runQueries(env, [listQuery(env, site, p, kind, limit, lflt), summaryQuery(env, site, p, flt),
      ...(pc ? [listQuery(env, site, pc, kind, Math.max(limit * 3, 300), lflt), summaryQuery(env, site, pc, flt)] : [])]);
    return json({ rows: pc ? withPrev(rows, prows) : rows, total, previous: ptotal || null, compare: cw });
  }
  if (path === '/api/visitors') {
    const before = int(q('before'), to);
    const { results } = await env.DB.prepare(`SELECT id, vid, start, last, actions, visit_no, ip, org, country, region, city, browser, os, device,
      screen, lang, referrer, ref_domain, search, utm_source, utm_campaign, landing, exit_page, bot FROM visits
      WHERE site_id = ? AND start >= ? AND start < ? AND bot <= ?${flt.sql} ORDER BY start DESC LIMIT 50`).bind(siteId, from, Math.min(before, to), flt.bots, ...flt.args).all();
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
  // gap mode: only visits that started inside [after, before), e.g. hours when tracking was down
  const after = int(b.after, 0), before = int(b.before, 0), gap = after > 0 && before > after;
  if (!siteId || !/^\d+$/.test(cs) || !/^[A-Za-z0-9]{6,40}$/.test(key) || !/^\d{4}-\d\d-\d\d$/.test(date)) return err(400, 'Clicky site ID, sitekey and date are required');
  if (!(await env.DB.prepare('SELECT 1 FROM sites WHERE id = ?').bind(siteId).first())) return err(404, 'Unknown site');
  const form = new URLSearchParams({ site_id: cs, sitekey: key, type: kind === 'actions' ? 'actions-list' : 'visitors-list', date, limit: String(CLICKY_PAGE), page: String(page), output: 'json' });
  const res = await fetch(env.CLICKY_API || 'https://api.clicky.com/api/stats/4', { method: 'POST', body: form, headers: { 'content-type': 'application/x-www-form-urlencoded', 'user-agent': 'visitor-stats-import' } });
  if (!res.ok) return err(502, `Clicky answered ${res.status}. Try again in a minute.`);
  let items;
  try { items = clickyItems(await res.json()); } catch (e) { return err(400, e.message.startsWith('Clicky') ? e.message : 'Clicky sent something unexpected. Check the site ID and sitekey.'); }
  const stmts = [];
  let tMin = Infinity, tMax = -Infinity;
  const seen = (ms) => { tMin = Math.min(tMin, ms); tMax = Math.max(tMax, ms); };
  if (kind === 'visitors') {
    for (const v of items) {
      if (!v.session_id || !v.time) continue;
      const start = int(v.time) * 1000;
      if (gap && (start < after || start >= before)) continue;
      seen(start);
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
      seen(t * 1000);
      const next = nextTime.get(a.session_id);
      nextTime.set(a.session_id, t);
      const url = type === 'pv' || type === 'dl' ? clickyPath(a.action_url) : str(a.action_url || a.action_title, 500);
      const dur = type === 'pv' && next ? Math.min(1800, Math.max(0, next - t)) : 0;
      const hid = `${siteId}:ck_${a.session_id}:${t}:${type}:${(url || '').slice(-40)}`;
      // in gap mode only actions of the visits imported for the gap are kept
      stmts.push(env.DB.prepare(`INSERT OR IGNORE INTO hits (id, visit_id, site_id, ts, type, url, title, duration) SELECT ?1, ?2, ?3, ?4, ?5, ?6, ?7, ?8
        ${gap ? 'WHERE EXISTS (SELECT 1 FROM visits WHERE id = ?2)' : ''}`)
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
  if (tMin <= tMax) { // imported days are summarised again; reports before the first tracked visit now have data
    await env.DB.prepare('UPDATE sites SET first_visit = MIN(COALESCE(first_visit, ?1), ?1) WHERE id = ?2').bind(tMin, siteId).run();
    await invalidate(env, siteId, tMin, tMax);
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
  // hourly: summarise finished days; once a day also drop data older than 3 years and expired logins
  async scheduled(event, env) {
    await ensureSchema(env);
    const { results: sites } = await env.DB.prepare('SELECT id, tz, first_visit FROM sites').all();
    const daily = new Date(event.scheduledTime || now()).getUTCHours() === 3;
    for (const site of sites) {
      if (daily) {
        const cut = now() - RETENTION;
        await env.DB.batch([
          env.DB.prepare('DELETE FROM hits WHERE site_id = ? AND ts < ?').bind(site.id, cut),
          env.DB.prepare('DELETE FROM visits WHERE site_id = ? AND last < ?').bind(site.id, cut),
          ...(site.tz == null ? [] : [
            env.DB.prepare(`DELETE FROM daily WHERE site_id = ? AND dim IN (${DIMS_IN}) AND day < ?`).bind(site.id, dayOf(cut, site.tz)),
            env.DB.prepare('DELETE FROM daily_state WHERE site_id = ? AND day < ?').bind(site.id, dayOf(cut, site.tz))]),
        ]);
      }
      if (site.tz == null) continue;
      for (const d of (await pendingDays(env, site, -Infinity, Infinity)).slice(0, 10)) await rollDay(env, site.id, d, site.tz);
    }
    if (daily) await env.DB.prepare('DELETE FROM sessions WHERE expires < ?').bind(now()).run();
  },
};
