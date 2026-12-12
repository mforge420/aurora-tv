'use strict';
// Visitor Stats dashboard. No framework: small DOM helpers, hash routing, fetch JSON.

// ------------------------------------------------------------------ helpers
function h(tag, attrs, ...kids) {
  const el = document.createElement(tag);
  for (const [k, v] of Object.entries(attrs || {})) {
    if (v == null || v === false) continue;
    if (k.startsWith('on')) el.addEventListener(k.slice(2), v);
    else if (k === 'class') el.className = v;
    else el.setAttribute(k, v === true ? '' : v);
  }
  for (const kid of kids.flat(Infinity)) if (kid != null && kid !== false) el.append(kid instanceof Node ? kid : String(kid));
  return el;
}
const svg = (tag, attrs) => { const el = document.createElementNS('http://www.w3.org/2000/svg', tag); for (const [k, v] of Object.entries(attrs || {})) el.setAttribute(k, v); return el; };
const $app = document.getElementById('app');
const tip = document.getElementById('tip');

async function api(path, opts = {}) {
  const res = await fetch(path, { ...opts, headers: { 'content-type': 'application/json' }, credentials: 'same-origin' });
  const data = await res.json().catch(() => ({}));
  if (res.status === 401 && !path.startsWith('/api/auth')) { boot(); throw new Error('Not logged in'); }
  if (!res.ok) throw new Error(data.error || 'Request failed (' + res.status + ')');
  return data;
}
const fmt = new Intl.NumberFormat();
const n = (x) => fmt.format(Math.round(x || 0));
function dur(sec) {
  sec = Math.round(sec || 0);
  if (sec < 60) return sec + 's';
  const m = Math.floor(sec / 60), s = sec % 60;
  if (m < 60) return m + 'm ' + String(s).padStart(2, '0') + 's';
  return Math.floor(m / 60) + 'h ' + String(m % 60).padStart(2, '0') + 'm';
}
const pct = (a, b) => (b ? Math.round((a / b) * 1000) / 10 : 0);
const regionNames = (() => { try { return new Intl.DisplayNames([navigator.language, 'en'], { type: 'region' }); } catch { return null; } })();
const langNames = (() => { try { return new Intl.DisplayNames([navigator.language, 'en'], { type: 'language' }); } catch { return null; } })();
const flag = (cc) => (cc && /^[A-Z]{2}$/.test(cc) && cc !== 'XX' && cc !== 'T1' ? String.fromCodePoint(...[...cc].map((c) => 127397 + c.charCodeAt(0))) + ' ' : '');
const country = (cc) => { if (!cc) return 'Unknown'; try { return regionNames?.of(cc) || cc; } catch { return cc; } };
function where(v) { return flag(v.country) + [v.city, country(v.country)].filter(Boolean).join(', '); }
function timeAgo(ts, ref = Date.now()) {
  const s = Math.max(0, Math.round((ref - ts) / 1000));
  if (s < 60) return s + 's ago';
  if (s < 3600) return Math.floor(s / 60) + 'm ago';
  if (s < 86400) return Math.floor(s / 3600) + 'h ago';
  return new Date(ts).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
}
const clock = (ts) => new Date(ts).toLocaleTimeString(undefined, { hour: '2-digit', minute: '2-digit' });
const dateTime = (ts) => new Date(ts).toLocaleString(undefined, { month: 'short', day: 'numeric', hour: '2-digit', minute: '2-digit' });
function showTip(x, y, ...kids) {
  tip.replaceChildren(...kids); tip.hidden = false;
  const r = tip.getBoundingClientRect();
  tip.style.left = Math.min(window.innerWidth - r.width - 8, Math.max(8, x + 14)) + 'px';
  tip.style.top = Math.max(8, y - r.height - 12) + 'px';
}
const hideTip = () => { tip.hidden = true; };

// ------------------------------------------------------------------ state
const state = {
  sites: [], site: +localStorage.getItem('vs_site') || 0,
  range: JSON.parse(localStorage.getItem('vs_range') || '{"preset":"7d"}'),
  filters: [], // [{ f, op: 'is' | 'not' | 'contains', v: [values] }], all must match
  metric: 'visitors',
  compare: localStorage.getItem('vs_compare') || 'prev', // prev | week | month | year | none
  match: localStorage.getItem('vs_match') || 'weekday', // weekday | date
  cmpCustom: JSON.parse(localStorage.getItem('vs_cmpCustom') || 'null'), // { from, to } as YYYY-MM-DD
  bots: localStorage.getItem('vs_bots') === '1', // include suspected bots in reports
  mapMode: localStorage.getItem('vs_map') || 'countries', // countries | cities
};
let timers = [];
let lastActive = Date.now();
for (const ev of ['pointerdown', 'keydown', 'wheel', 'touchstart']) window.addEventListener(ev, () => { lastActive = Date.now(); }, { passive: true, capture: true });
const clearTimers = () => { timers.forEach(clearInterval); timers = []; };

const DAY = 86400e3;
const startOfDay = (d) => { const x = new Date(d); x.setHours(0, 0, 0, 0); return x.getTime(); };
const addDays = (ts, k) => { const x = new Date(ts); x.setDate(x.getDate() + k); return x.getTime(); };
const PRESETS = [
  ['today', 'Today'], ['yesterday', 'Yesterday'], ['7d', '7 days'], ['30d', '30 days'], ['month', 'This month'], ['lastmonth', 'Last month'], ['90d', '90 days'], ['12m', '12 months'], ['custom', 'Custom'],
];
function rangeBounds() {
  const r = state.range, today = startOfDay(Date.now()), tomorrow = addDays(today, 1);
  switch (r.preset) {
    case 'today': return [today, tomorrow];
    case 'yesterday': return [addDays(today, -1), today];
    case '30d': return [addDays(today, -29), tomorrow];
    case '90d': return [addDays(today, -89), tomorrow];
    case '12m': { const d = new Date(today); d.setFullYear(d.getFullYear() - 1); return [addDays(d.getTime(), 1), tomorrow]; }
    case 'month': { const d = new Date(today); d.setDate(1); return [d.getTime(), tomorrow]; }
    case 'lastmonth': { const d = new Date(today); d.setDate(1); const end = d.getTime(); d.setMonth(d.getMonth() - 1); return [d.getTime(), end]; }
    case 'custom': if (r.from && r.to) return [startOfDay(r.from + 'T00:00'), addDays(startOfDay(r.to + 'T00:00'), 1)]; // fall through
    default: return [addDays(today, -6), tomorrow];
  }
}
function qs(extra = {}) {
  const [from, to] = rangeBounds();
  const p = new URLSearchParams({ site: state.site, from, to, tz: -new Date().getTimezoneOffset() * 60e3, ...extra });
  if (state.filters.length) p.set('flt', JSON.stringify(state.filters));
  if (state.bots) p.set('bots', '1');
  return p.toString();
}
const currentSite = () => state.sites.find((s) => s.id === state.site);

// ------------------------------------------------------------------ dimensions (how each list is labelled)
const DIMS = {
  pages: { title: 'Pages', col: 'Page', link: true }, titles: { title: 'Page titles', col: 'Title' },
  landing: { title: 'Entrances', col: 'Landing page', link: true }, exit_page: { title: 'Exits', col: 'Exit page', link: true },
  outbound: { title: 'Outbound links', col: 'Link', ext: true }, downloads: { title: 'Downloads', col: 'File', link: true }, events: { title: 'Events', col: 'Event' },
  source: { title: 'Traffic sources', col: 'Source' },
  ref_domain: { title: 'Referring sites', col: 'Site' }, referrer: { title: 'Referring pages', col: 'Page', ext: true }, search: { title: 'Searches', col: 'Search terms' },
  utm_campaign: { title: 'Campaigns', col: 'Campaign' }, utm_source: { title: 'Campaign sources', col: 'Source' }, utm_medium: { title: 'Campaign mediums', col: 'Medium' },
  country: { title: 'Countries', col: 'Country', fmt: (k) => flag(k) + country(k) },
  region: { title: 'Regions', col: 'Region', fmt: (k) => { const i = k.lastIndexOf(', '); return flag(k.slice(i + 2)) + k.slice(0, i); } },
  city: { title: 'Cities', col: 'City', fmt: (k) => { const i = k.lastIndexOf(', '); return flag(k.slice(i + 2)) + k.slice(0, i); } },
  lang: { title: 'Languages', col: 'Language', fmt: (k) => { try { return langNames?.of(k) || k; } catch { return k; } } },
  org: { title: 'Networks', col: 'Organization / ISP' },
  browser: { title: 'Browsers', col: 'Browser' }, browser_version: { title: 'Browser versions', col: 'Browser' },
  os: { title: 'Operating systems', col: 'OS' }, os_version: { title: 'OS versions', col: 'OS' },
  device: { title: 'Devices', col: 'Device' }, screen: { title: 'Screen sizes', col: 'Resolution' }, returning: { title: 'New vs returning', col: 'Visitor' },
  bot_network: { title: 'Suspected bots', col: 'Cloud network' },
};
const HIT_KINDS = new Set(['pages', 'titles', 'outbound', 'downloads', 'events']);
const label = (kind, k) => (DIMS[kind]?.fmt ? DIMS[kind].fmt(k) : k);

// ------------------------------------------------------------------ routing + shell
const VIEWS = {
  dashboard: ['Dashboard', viewDashboard], simple: ['Simple', viewSimple], visitors: ['Visitors', viewVisitors], live: ['Live', viewLive],
  content: ['Content', (el) => viewReport(el, ['pages', 'landing', 'exit_page', 'titles', 'outbound', 'downloads', 'events'])],
  links: ['Links', (el) => viewReport(el, ['source', 'ref_domain', 'referrer', 'search', 'utm_campaign', 'utm_source', 'utm_medium'])],
  locations: ['Locations', (el) => viewReport(el, ['country', 'region', 'city', 'lang', 'org'])],
  tech: ['Tech', (el) => viewReport(el, ['browser', 'browser_version', 'os', 'os_version', 'device', 'screen', 'returning', 'bot_network'])],
  sites: ['Sites', viewSites],
};
const route = () => { const [v, sub] = location.hash.replace(/^#\/?/, '').split('/'); return { view: VIEWS[v] ? v : 'dashboard', sub }; };
window.addEventListener('hashchange', () => render());

async function boot() {
  clearTimers();
  const st = await api('/api/auth/state').catch(() => ({}));
  if (!st.loggedIn) return viewLogin(st.setup);
  await loadSites();
  render();
}
async function loadSites() {
  state.sites = (await api('/api/sites')).sites;
  if (!state.sites.some((s) => s.id === state.site)) state.site = state.sites[0]?.id || 0;
}

function render() {
  clearTimers(); hideTip();
  const { view } = route();
  if (!state.sites.length && view !== 'sites') { location.hash = '#/sites'; return; }
  const site = currentSite();
  const online = h('span', { class: 'online', title: 'Visitors active in the last 5 minutes' }, h('span', { class: 'dot' }), h('b', {}, n(site?.online)), 'online');
  const header = h('header', { class: 'top' },
    h('div', { class: 'top-row' },
      h('a', { class: 'brand', href: '#/dashboard' }, h('img', { src: '/icon.svg', alt: '' }), 'Visitor Stats'),
      state.sites.length ? h('select', { class: 'site-pick', 'aria-label': 'Website', onchange: (e) => { state.site = +e.target.value; localStorage.setItem('vs_site', state.site); state.filters = []; render(); } },
        state.sites.map((s) => h('option', { value: s.id, selected: s.id === state.site }, s.name + ' — ' + s.domain))) : null,
      site ? h('a', { href: '#/live', style: 'text-decoration:none' }, online) : null,
      h('span', { class: 'spacer' }),
      h('button', { class: 'btn', onclick: async () => { await api('/api/auth/logout', { method: 'POST' }); boot(); } }, 'Log out')),
    h('nav', { class: 'tabs' }, Object.entries(VIEWS).map(([k, [name]]) => h('a', { href: '#/' + k, class: k === view ? 'on' : '' }, name))));
  const main = h('main');
  $app.replaceChildren(header, main);
  // refresh the online counter every minute while the tab is visible
  const refreshOnline = async () => { if (document.visibilityState !== 'visible') return; try { await loadSites(); online.querySelector('b').textContent = n(currentSite()?.online); } catch {} };
  timers.push(setInterval(refreshOnline, 60e3));
  VIEWS[view][1](main);
}

function filtersRow(onChange, { range = true } = {}) {
  const row = h('div', { class: 'filters' });
  if (range) {
    row.append(h('div', { class: 'seg', role: 'group', 'aria-label': 'Date range' }, PRESETS.map(([k, name]) =>
      h('button', { class: state.range.preset === k ? 'on' : '', onclick: () => {
        state.range = k === 'custom' ? { preset: 'custom', from: state.range.from || isoDay(rangeBounds()[0]), to: state.range.to || isoDay(rangeBounds()[1] - 1) } : { preset: k };
        localStorage.setItem('vs_range', JSON.stringify(state.range)); render();
      } }, name))));
    if (state.range.preset === 'custom') {
      const change = () => { state.range = { preset: 'custom', from: f.value, to: t.value }; localStorage.setItem('vs_range', JSON.stringify(state.range)); onChange(); };
      const f = h('input', { type: 'date', value: state.range.from, onchange: change, 'aria-label': 'From' });
      const t = h('input', { type: 'date', value: state.range.to, onchange: change, 'aria-label': 'To' });
      row.append(f, h('span', { class: 'muted' }, '–'), t);
    } else {
      const [a, b] = rangeBounds();
      const o = { month: 'short', day: 'numeric', year: new Date(a).getFullYear() !== new Date().getFullYear() ? 'numeric' : undefined };
      row.append(h('span', { class: 'range-label' }, b - a <= DAY ? new Date(a).toLocaleDateString(undefined, o) : new Date(a).toLocaleDateString(undefined, o) + ' – ' + new Date(b - 1).toLocaleDateString(undefined, o)));
    }
  }
  row.append(h('span', { class: 'spacer' }), filterButton(), botToggle());
  if (state.filters.length) row.append(h('div', { class: 'chips' }, state.filters.map((x, i) =>
    h('span', { class: 'chip' }, h('button', { class: 'chip-edit', title: 'Change this filter', onclick: () => editFilter(x.f, i) },
      FILTER_NAMES[x.f] || x.f, ' ', h('span', { class: 'muted' }, OP_NAMES[x.op]), ' ', h('b', {}, x.v.map((v) => label(x.f, v)).join(' or '))),
      h('button', { 'aria-label': 'Remove filter', onclick: () => { state.filters.splice(i, 1); render(); } }, '×'))),
    state.filters.length > 1 ? h('button', { class: 'linkish', onclick: () => { state.filters = []; render(); } }, 'Clear all') : null));
  return row;
}

// ------------------------------------------------------------------ filters
const FILTER_GROUPS = [
  ['Page', [['pages', 'Page'], ['landing', 'Entry page'], ['exit_page', 'Exit page'], ['titles', 'Page title']]],
  ['Acquisition', [['source', 'Channel'], ['ref_domain', 'Referrer site'], ['referrer', 'Referrer page'], ['search', 'Search terms'], ['utm_campaign', 'Campaign'], ['utm_source', 'Campaign source'], ['utm_medium', 'Campaign medium']]],
  ['Location', [['country', 'Country'], ['region', 'Region'], ['city', 'City'], ['lang', 'Language'], ['org', 'Network']]],
  ['Device', [['device', 'Device type'], ['browser', 'Browser'], ['os', 'Operating system'], ['screen', 'Screen size']]],
  ['Behaviour', [['events', 'Event'], ['outbound', 'Outbound link'], ['downloads', 'Download'], ['returning', 'New or returning']]],
];
const FILTER_NAMES = Object.fromEntries(FILTER_GROUPS.flatMap(([, x]) => x));
Object.assign(FILTER_NAMES, { bot_network: 'Cloud network', browser_version: 'Browser version', os_version: 'OS version', locale: 'Locale', ip: 'IP address', vid: 'Visitor' });
const OP_NAMES = { is: 'is', not: 'is not', contains: 'contains', not_contains: 'does not contain' };
const CODED = new Set(['country', 'device', 'returning', 'source', 'lang']); // values are fixed codes: no "contains" / "does not contain"
// adds a filter or replaces the one on the same report
function addFilter(kind, values, op = 'is') {
  const i = state.filters.findIndex((x) => x.f === kind);
  const x = { f: kind, op, v: values };
  if (i >= 0) state.filters[i] = x; else state.filters.push(x);
}
function searchIcon() {
  const i = svg('svg', { viewBox: '0 0 16 16', width: 14, height: 14, 'aria-hidden': 'true' });
  i.append(svg('circle', { cx: 7, cy: 7, r: 4.5, fill: 'none', stroke: 'currentColor', 'stroke-width': 1.6 }),
    svg('path', { d: 'M10.5 10.5 14 14', stroke: 'currentColor', 'stroke-width': 1.6, 'stroke-linecap': 'round' }));
  return i;
}
function filterButton() {
  const pop = h('div', { class: 'filter-pop', hidden: true });
  const close = () => { pop.hidden = true; document.removeEventListener('pointerdown', outside, true); };
  const outside = (e) => { if (!wrap.contains(e.target)) close(); };
  const open = async () => {
    if (!pop.hidden) return close();
    pop.hidden = false; document.addEventListener('pointerdown', outside, true);
    const segs = h('div', { class: 'fgroup segs' }, h('div', { class: 'fhead' }, 'Segments'), h('div', { class: 'muted small' }, 'Loading…'));
    pop.replaceChildren(h('div', { class: 'fgrid' }, FILTER_GROUPS.map(([g, items]) => h('div', { class: 'fgroup' }, h('div', { class: 'fhead' }, g),
      items.map(([k, nm]) => h('button', { class: 'fitem', onclick: () => { close(); editFilter(k); } }, nm))))), segs);
    try {
      const { segments } = await api('/api/segments?site=' + state.site);
      segs.replaceChildren(h('div', { class: 'fhead' }, 'Segments'),
        ...segments.map((sg) => h('div', { class: 'seg-item' },
          h('button', { class: 'fitem', title: sg.filters.map((x) => `${FILTER_NAMES[x.f] || x.f} ${OP_NAMES[x.op]} ${x.v.join(' or ')}`).join(' and '),
            onclick: () => { close(); state.filters = sg.filters; render(); } }, sg.name),
          h('button', { class: 'seg-del', 'aria-label': 'Delete segment ' + sg.name, onclick: async () => {
            if (!confirm(`Delete the segment “${sg.name}”?`)) return;
            await api('/api/segments/' + sg.id, { method: 'DELETE' }); close(); open(); } }, '×'))),
        segments.length ? '' : h('div', { class: 'muted small' }, 'None saved yet. Set some filters, then save them here.'),
        state.filters.length ? h('button', { class: 'fitem save', onclick: async () => {
          const name = prompt('Name for this segment (it saves the filters in use now):');
          if (!name) return;
          await api('/api/segments', { method: 'POST', body: JSON.stringify({ site: state.site, name, filters: state.filters }) }); close();
        } }, '+ Save current filters as a segment') : '');
    } catch (e) { segs.replaceChildren(h('div', { class: 'err small' }, e.message)); }
  };
  const wrap = h('div', { class: 'filter-wrap' }, h('button', { class: 'btn filter-btn', 'aria-haspopup': 'true', onclick: open },
    searchIcon(), 'Filter'), pop);
  return wrap;
}
// dialog to pick values for one report; i = index of the filter being changed
async function editFilter(kind, i = state.filters.findIndex((x) => x.f === kind)) {
  const cur = i >= 0 ? state.filters[i] : { f: kind, op: 'is', v: [] };
  const chosen = new Set(cur.v);
  const opSel = h('select', { 'aria-label': 'Match' }, ['is', 'not', ...(CODED.has(kind) ? [] : ['contains', 'not_contains'])].map((o) => h('option', { value: o, selected: o === cur.op }, OP_NAMES[o])));
  const search = h('input', { type: 'search', placeholder: CODED.has(kind) ? 'Search' : 'Search, or type a value and press Enter', autocomplete: 'off' });
  const list = h('div', { class: 'fvalues' }, h('p', { class: 'muted small' }, 'Loading…'));
  const picked = h('div', { class: 'chips' });
  const showPicked = () => picked.replaceChildren(...[...chosen].map((v) => h('span', { class: 'chip' }, label(kind, v), h('button', { 'aria-label': 'Remove', onclick: () => { chosen.delete(v); showPicked(); draw(); } }, '×'))));
  let rows = [];
  const draw = () => {
    const t = search.value.trim().toLowerCase();
    const shown = rows.filter((r) => !t || String(r.k).toLowerCase().includes(t) || String(label(kind, r.k)).toLowerCase().includes(t)).slice(0, 60);
    list.replaceChildren(...shown.map((r) => h('label', { class: 'fvalue' }, h('input', { type: 'checkbox', checked: chosen.has(r.k),
      onchange: (e) => { if (e.target.checked) chosen.add(r.k); else chosen.delete(r.k); showPicked(); } }), h('span', { class: 'lbl' }, label(kind, r.k)), h('span', { class: 'muted' }, n(r.n)))),
      shown.length ? '' : h('p', { class: 'muted small' }, rows.length ? 'No match in this period' + (CODED.has(kind) ? '.' : ': press Enter to use what you typed.') : 'Nothing in this period.'));
  };
  search.addEventListener('input', draw);
  search.addEventListener('keydown', (e) => { if (e.key === 'Enter') { e.preventDefault(); const v = search.value.trim(); if (v && !CODED.has(kind)) { chosen.add(v); search.value = ''; showPicked(); draw(); } } });
  const dlg = h('dialog', { class: 'filter-dialog' });
  const done = (apply) => {
    if (apply) {
      if (search.value.trim() && !CODED.has(kind) && !chosen.size) chosen.add(search.value.trim());
      if (i >= 0 && !chosen.size) state.filters.splice(i, 1);
      else if (chosen.size) { const x = { f: kind, op: opSel.value, v: [...chosen] }; if (i >= 0) state.filters[i] = x; else state.filters.push(x); }
    }
    dlg.close(); dlg.remove(); if (apply) render();
  };
  dlg.append(h('form', { method: 'dialog', onsubmit: (e) => { e.preventDefault(); done(true); } },
    h('h3', {}, 'Filter by ' + (FILTER_NAMES[kind] || kind).toLowerCase()),
    h('div', { class: 'frow' }, h('span', {}, FILTER_NAMES[kind] || kind), opSel), picked, search, list,
    h('div', { class: 'frow end' }, i >= 0 ? h('button', { type: 'button', class: 'btn', onclick: () => { chosen.clear(); done(true); } }, 'Remove filter') : null,
      h('span', { class: 'spacer' }), h('button', { type: 'button', class: 'btn', onclick: () => done(false) }, 'Cancel'), h('button', { type: 'submit', class: 'btn primary' }, 'Apply'))));
  dlg.addEventListener('cancel', () => dlg.remove());
  document.body.append(dlg); dlg.showModal(); search.focus(); showPicked();
  // values seen in this period, most visited first (other filters still apply, this one does not)
  const saved = state.filters; state.filters = state.filters.filter((_, j) => j !== i);
  try { rows = (await api('/api/list?' + qs({ kind, limit: 300 }))).rows; } catch (e) { list.replaceChildren(h('p', { class: 'err small' }, e.message)); }
  finally { state.filters = saved; }
  draw();
}
function botToggle() {
  return h('label', { class: 'bot-toggle', title: 'Visits from cloud-hosting networks (data centres) are usually bots. They are hidden unless this is on.' },
    h('input', { type: 'checkbox', checked: state.bots, onchange: (e) => { state.bots = e.target.checked; localStorage.setItem('vs_bots', state.bots ? '1' : ''); render(); } }),
    ' Show suspected bots');
}
const isoDay = (ts) => { const d = new Date(ts); return d.getFullYear() + '-' + String(d.getMonth() + 1).padStart(2, '0') + '-' + String(d.getDate()).padStart(2, '0'); };
function setFilter(kind, k) {
  addFilter(kind, [k]);
  location.hash = '#/visitors';
  if (route().view === 'visitors') render();
}

// ------------------------------------------------------------------ ranked list
// change against the comparison period, from p (the row's count then)
function change(r) {
  if (!r.p) return r.n ? h('span', { class: 'chg up', title: 'None in the comparison period' }, 'new') : '–';
  const c = Math.round(((r.n - r.p) / r.p) * 100);
  return h('span', { class: 'chg' + (c > 0 ? ' up' : c < 0 ? ' down' : ''), title: 'Was ' + n(r.p) }, (c > 0 ? '+' : c < 0 ? '−' : '') + Math.min(Math.abs(c), 999) + '%');
}
function rankedList(kind, rows, { total, full = false, pick = setFilter } = {}) {
  if (!rows.length) return h('div', { class: 'list-empty' }, 'Nothing yet for this period.');
  const cmp = rows.some((r) => r.p !== undefined);
  const max = Math.max(...rows.map((r) => r.n));
  const hit = HIT_KINDS.has(kind);
  const site = currentSite();
  const head = h('tr', {}, h('th', {}, DIMS[kind]?.col || kind),
    full && hit ? h('th', { class: 'num' }, 'Visits') : null,
    full ? h('th', { class: 'num' }, hit ? 'Avg time' : 'Avg visit') : null,
    full && !hit ? h('th', { class: 'num' }, 'Bounce') : null,
    h('th', { class: 'num' }, hit ? (kind === 'pages' || kind === 'titles' ? 'Views' : 'Clicks') : 'Visits'),
    total ? h('th', { class: 'num' }, h('span', { class: 'sr' }, 'Share')) : null,
    cmp ? h('th', { class: 'num' }, h('span', { class: full ? '' : 'sr' }, 'Change')) : null);
  const body = rows.map((r) => {
    const text = label(kind, r.k);
    let href = null;
    if (DIMS[kind]?.ext && /^https?:/.test(r.k)) href = r.k;
    else if (DIMS[kind]?.link && site && r.k.startsWith('/')) href = 'https://' + site.domain.split(',')[0].trim() + r.k;
    const tr = h('tr', { class: 'click', tabindex: 0, title: pick === setFilter ? 'Show these visits' : 'Filter the page by this', onclick: () => pick(kind, r.k), onkeydown: (e) => { if (e.key === 'Enter') pick(kind, r.k); } },
      h('td', { class: 'k' }, h('span', { class: 'bar', style: `width:calc(${(r.n / max) * 100}% - 6px)` }),
        h('span', { class: 'lbl', title: r.k }, text, href ? h('a', { class: 'ext', href, target: '_blank', rel: 'noopener noreferrer', onclick: (e) => e.stopPropagation(), 'aria-label': 'Open' }, '↗') : null)),
      full && hit ? h('td', { class: 'num' }, n(r.u)) : null,
      full ? h('td', { class: 'num' }, r.t ? dur(hit ? r.t : r.t / 1000) : '–') : null,
      full && !hit ? h('td', { class: 'num' }, pct(r.b, r.n) + '%') : null,
      h('td', { class: 'num' }, n(r.n)),
      total ? h('td', { class: 'num pct' }, pct(r.n, total) + '%') : null,
      cmp ? h('td', { class: 'num chg-cell' }, change(r)) : null);
    return tr;
  });
  return h('table', { class: 'list' }, h('thead', {}, head), h('tbody', {}, body));
}

// ------------------------------------------------------------------ dashboard
async function viewDashboard(main) {
  const body = h('div', {}, h('p', { class: 'loading' }, 'Loading…'));
  main.append(filtersRow(() => render()), body);
  let loadedAt = 0;
  const load = async () => {
    const [from, to] = rangeBounds();
    const cmp = compareInfo(from, to);
    const d = await api('/api/dashboard?' + qs(cmp ? { cfrom: cmp.from, cto: cmp.to } : {}));
    const s = d.summary, p = d.previous;
    const tiles = [
      ['visitors', 'Visitors', s.visitors, p.visitors, n, true], ['visits', 'Visits', s.visits, p.visits, n, true],
      ['pageviews', 'Total pageviews', s.pageviews, p.pageviews, n, true],
      ['vpv', 'Views / visit', s.visits ? s.pageviews / s.visits : 0, p.visits ? p.pageviews / p.visits : 0, (x) => (Math.round(x * 10) / 10).toString(), true],
      ['duration', 'Avg time / visit', s.avg_time / 1000, p.avg_time / 1000, dur, true],
      ['bounce_rate', 'Bounce rate', pct(s.bounces, s.visits), pct(p.bounces, p.visits), (x) => x + '%', false],
      ['returning', 'Returning visits', pct(s.returners, s.visits), pct(p.returners, p.visits), (x) => x + '%', true],
    ].map(([metric, lbl, v, prev, f, upGood]) => {
      let delta = null;
      if (cmp) {
        const was = h('span', { class: 'was' }, ' from ' + f(prev));
        if (!prev) delta = v ? h('span', {}, h('span', { class: 'up good' }, 'new'), was) : h('span', {}, 'no change');
        else {
          const ch = Math.round(((v - prev) / prev) * 100);
          delta = ch === 0 ? h('span', {}, 'no change', was)
            : h('span', {}, h('span', { class: (ch > 0 ? 'up ' : 'down ') + ((ch > 0) === upGood ? 'good' : 'bad') }, Math.abs(ch) + '%'), was);
        }
      }
      // a tile is also the chart's switch: clicking it charts that number
      const el = h('button', { class: 'tile', 'data-metric': metric, onclick: () => { state.metric = metric; drawChart(); },
        title: 'Chart ' + lbl.toLowerCase() + (cmp ? ` · ${cmp.long}${d.compare.partial ? ' (up to the same time)' : ''}: ${f(prev)}` : '') },
        h('div', { class: 'label' }, lbl), h('div', { class: 'value' }, f(v)), delta ? h('div', { class: 'delta' }, delta) : null);
      return el;
    });
    const compareRow = h('div', { class: 'compare-row' },
      compareControls(from, to, cmp, load),
      cmp ? h('span', { class: 'muted' }, d.compare.partial
        ? `${cmp.label} up to ${(to - from) <= DAY + 2 * 3600e3 ? clock(d.compare.cut) : 'the same time'} (${new Date(d.compare.from).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })}${(to - from) > DAY + 2 * 3600e3 ? ' – ' + new Date(d.compare.cut).toLocaleDateString(undefined, { month: 'short', day: 'numeric' }) : ''}), so the numbers are like for like`
        : cmp.key === 'custom' ? `${cmp.label}${cmp.sameLength ? '' : ' (a different length, so compare the totals with care)'}` : `${cmp.label} (${cmp.range})`) : null,
      !state.bots && d.bots ? h('span', { class: 'muted' }, '· ', n(d.bots), ' suspected bot visit' + (d.bots === 1 ? '' : 's') + ' hidden (',
        h('a', { href: '#/tech/bot_network' }, 'see which'), ')') : null,
      h('span', { class: 'spacer' }),
      h('span', { class: 'muted updated' }, 'Updated ' + clock(d.now)),
      h('button', { class: 'btn', title: 'Load the latest numbers', onclick: (e) => { e.target.disabled = true; load().catch(() => {}).finally(() => { e.target.disabled = false; }); } }, 'Refresh'));
    loadedAt = Date.now();
    const chartCard = h('div', { class: 'card chart-card' });
    const drawChart = () => {
      const metricName = Object.fromEntries(Object.entries(METRICS).map(([k, [nm]]) => [k, nm]));
      if (!metricName[state.metric]) state.metric = 'visitors';
      for (const t of tiles) { const on = t.dataset.metric === state.metric; t.classList.toggle('on', on); t.setAttribute('aria-pressed', String(on)); }
      chartCard.replaceChildren(
        h('h3', {}, metricName[state.metric] + (d.bucket < DAY ? ' per hour' : ' per day'), h('span', { class: 'spacer' }),
          h('div', { class: 'seg', role: 'group', 'aria-label': 'Metric' }, Object.entries(metricName).map(([k, nm]) =>
            h('button', { class: state.metric === k ? 'on' : '', onclick: () => { state.metric = k; drawChart(); } }, nm)))),
        lineChart({
          points: fillSeries(d.series, d.bucket, from, to, true), cpoints: cmp && cmp.sameLength ? fillSeries(d.cseries, d.bucket, d.compare.from, d.compare.to) : null,
          axis: fillSeries([], d.bucket, from, to), name: metricName[state.metric], bucket: d.bucket,
          mainLabel: cmp ? cmp.mainLabel : null, cmpLabel: cmp ? cmp.short : null,
        }));
    };
    drawChart();
    const card = (kind, title, rows, view) => h('div', { class: 'card' },
      h('h3', {}, title, h('span', { class: 'spacer' }), view ? h('a', { href: '#/' + view + '/' + kind }, 'More') : null),
      rankedList(kind, rows, { total: HIT_KINDS.has(kind) ? null : s.visits }));
    const L = d.lists;
    const cards = [
      card('source', 'Traffic sources', L.source, 'links'),
      card('pages', 'Top pages', L.pages, 'content'), card('ref_domain', 'Referrers', L.ref_domain, 'links'),
      card('landing', 'Entrances', L.landing, 'content'),
      card('browser', 'Browsers', L.browser, 'tech'), card('os', 'Operating systems', L.os, 'tech'),
      card('device', 'Devices', L.device, 'tech'),
      L.search.length ? card('search', 'Searches', L.search, 'links') : null,
      L.utm_campaign.length ? card('utm_campaign', 'Campaigns', L.utm_campaign, 'links') : null,
      L.outbound.length ? card('outbound', 'Outbound links', L.outbound, 'content') : null,
      L.downloads.length ? card('downloads', 'Downloads', L.downloads, 'content') : null,
      L.events.length ? card('events', 'Events', L.events, 'content') : null,
    ];
    const site = currentSite();
    const hint = !s.visits && !site.last_visit ? h('div', { class: 'card pad', style: 'margin-bottom:14px' },
      h('b', {}, 'No visits recorded yet. '), 'Add the tracking code to your website to start collecting stats. ', h('a', { href: '#/sites' }, 'Get the tracking code')) : null;
    const mapCard = h('div', { class: 'card map-card' });
    body.replaceChildren(hint || '', compareRow, h('div', { class: 'tiles' }, tiles), chartCard, mapCard, h('div', { class: 'grid' }, cards));
    mapPanel(mapCard, { side: rankedList('country', L.country, { total: s.visits }), more: '#/locations/country' });
  };
  await load().catch((e) => body.replaceChildren(h('p', { class: 'err' }, e.message)));
  // Each refresh costs database reads, so it only refreshes on its own when the range includes now,
  // the tab is visible and someone used the page in the last 15 minutes. The Refresh button does it any time.
  timers.push(setInterval(() => {
    const [, to] = rangeBounds();
    if (document.visibilityState === 'visible' && to > Date.now() && Date.now() - lastActive < 15 * 60e3 && Date.now() - loadedAt >= 5 * 60e3) load().catch(() => {});
  }, 60e3));
}

// ------------------------------------------------------------------ simple view
// One calm page: a row of key numbers (each one picks the chart), the chart, and four panels with
// tabs. Clicking a row filters this whole page instead of opening the visitor log.
const SIMPLE_PANELS = [
  ['Sources', 'links', [['source', 'Channels'], ['ref_domain', 'Referrers'], ['search', 'Searches'], ['utm_campaign', 'Campaigns']]],
  ['Pages', 'content', [['pages', 'Top pages'], ['landing', 'Entry pages'], ['exit_page', 'Exit pages']]],
  ['Locations', 'locations', [['map', 'Map'], ['country', 'Countries'], ['region', 'Regions'], ['city', 'Cities']]],
  ['Devices', 'tech', [['browser', 'Browsers'], ['os', 'Systems'], ['device', 'Devices'], ['screen', 'Screens']]],
];
async function viewSimple(main) {
  const tabs = JSON.parse(localStorage.getItem('vs_simple_tabs') || '{}');
  const pick = (kind, k) => { addFilter(kind, [k]); render(); };
  const body = h('div', { class: 'simple' }, h('p', { class: 'loading' }, 'Loading…'));
  main.append(filtersRow(() => render()), body);
  let loadedAt = 0;
  const load = async () => {
    const [from, to] = rangeBounds();
    const cmp = compareInfo(from, to);
    const cq = cmp ? { cfrom: cmp.from, cto: cmp.to } : {};
    const d = await api('/api/dashboard?' + qs(cq));
    const s = d.summary, p = d.previous;
    const chg = (v, prev, upGood = true) => {
      if (!cmp) return null;
      if (!prev) return v ? h('span', { class: 'chg up' }, 'new') : null;
      const c = Math.round(((v - prev) / prev) * 100);
      return h('span', { class: 'chg' + (c === 0 ? '' : (c > 0) === upGood ? ' up' : ' down'), title: cmp.long + ': ' + n(prev) }, (c > 0 ? '▲ ' : c < 0 ? '▼ ' : '') + Math.abs(c) + '%');
    };
    const stats = [
      ['visitors', 'Unique visitors', s.visitors, p.visitors, n],
      ['visits', 'Visits', s.visits, p.visits, n],
      ['pageviews', 'Total pageviews', s.pageviews, p.pageviews, n],
      ['vpv', 'Views per visit', s.visits ? s.pageviews / s.visits : 0, p.visits ? p.pageviews / p.visits : 0, (x) => (Math.round(x * 10) / 10).toString()],
      ['bounce_rate', 'Bounce rate', pct(s.bounces, s.visits), pct(p.bounces, p.visits), (x) => x + '%', false],
      ['duration', 'Visit duration', s.avg_time / 1000, p.avg_time / 1000, dur],
    ];
    const chartBox = h('div');
    const statRow = h('div', { class: 'simple-stats' });
    const draw = () => {
      statRow.replaceChildren(...stats.map(([metric, lbl, v, prev, f, upGood]) => h(metric ? 'button' : 'div', {
        class: 'sstat' + (metric === state.metric ? ' on' : ''), ...(metric ? { onclick: () => { state.metric = metric; draw(); }, 'aria-pressed': String(metric === state.metric) } : {}) },
        h('div', { class: 'slabel' }, lbl), h('div', { class: 'svalue' }, f(v)), h('div', { class: 'schg' }, chg(v, prev, upGood) || ' '))));
      chartBox.replaceChildren(lineChart({
        points: fillSeries(d.series, d.bucket, from, to, true), cpoints: cmp && cmp.sameLength ? fillSeries(d.cseries, d.bucket, d.compare.from, d.compare.to) : null,
        axis: fillSeries([], d.bucket, from, to), name: (METRICS[state.metric] || METRICS.visitors)[0], bucket: d.bucket,
        mainLabel: cmp ? cmp.mainLabel : null, cmpLabel: cmp ? cmp.short : null }));
    };
    draw();
    const head = h('div', { class: 'simple-head' },
      h('a', { class: 'live-now', href: '#/live' }, h('span', { class: 'dot' }), n(d.online) + ' current visitor' + (d.online === 1 ? '' : 's')),
      h('span', { class: 'spacer' }),
      compareControls(from, to, cmp, load),
      h('button', { class: 'btn', onclick: (e) => { e.target.disabled = true; load().catch(() => {}).finally(() => { e.target.disabled = false; }); } }, 'Refresh'));
    const panels = SIMPLE_PANELS.map(([title, view, kinds]) => {
      const box = h('div', { class: 'spanel-body' });
      const tabRow = h('div', { class: 'stabs', role: 'tablist' });
      const show = async () => {
        const kind = kinds.some(([k]) => k === tabs[title]) ? tabs[title] : kinds[0][0];
        tabRow.replaceChildren(...kinds.map(([k, nm]) => h('button', { role: 'tab', 'aria-selected': String(k === kind), class: k === kind ? 'on' : '',
          onclick: () => { tabs[title] = k; localStorage.setItem('vs_simple_tabs', JSON.stringify(tabs)); show(); } }, nm)));
        const details = h('a', { class: 'sdetails', href: '#/' + view + (kind === 'map' ? '' : '/' + kind) }, 'Details');
        if (kind === 'map') { const m = h('div', { class: 'smap' }); box.replaceChildren(m, details); mapPanel(m, { title: '' }); return; }
        const total = HIT_KINDS.has(kind) ? null : s.visits;
        let rows = d.lists[kind];
        if (!rows) {
          box.replaceChildren(h('p', { class: 'loading' }, 'Loading…'));
          try { rows = (await api('/api/list?' + qs({ kind, limit: 9, ...cq }))).rows; }
          catch (e) { box.replaceChildren(h('p', { class: 'err pad' }, e.message)); return; }
        }
        box.replaceChildren(rankedList(kind, rows.slice(0, 9), { total, pick }), details);
      };
      show();
      return h('div', { class: 'card spanel' }, h('div', { class: 'spanel-head' }, h('h3', {}, title), tabRow), box);
    });
    body.replaceChildren(head, h('div', { class: 'card simple-chart' }, statRow, chartBox), h('div', { class: 'simple-grid' }, panels));
    loadedAt = Date.now();
  };
  await load().catch((e) => body.replaceChildren(h('p', { class: 'err' }, e.message)));
  timers.push(setInterval(() => { // same rules as the dashboard: only while in use and the range includes now
    const [, to] = rangeBounds();
    if (document.visibilityState === 'visible' && to > Date.now() && Date.now() - lastActive < 15 * 60e3 && Date.now() - loadedAt >= 5 * 60e3) load().catch(() => {});
  }, 60e3));
}

function fillSeries(rows, bucket, from, to, untilNow = false) {
  const tz = -new Date().getTimezoneOffset() * 60e3;
  const byB = new Map(rows.map((r) => [r.b, r]));
  const out = [];
  const last = untilNow ? Math.min(to, Date.now() + 1) : to; // the current line stops at now instead of dropping to zero
  for (let t = from; t < last; t = bucket < DAY ? t + bucket : addDays(t, 1)) {
    const b = Math.floor((t + tz) / bucket);
    const r = byB.get(b) || {};
    const visits = r.visits || 0, pageviews = r.pageviews || 0;
    out.push({ t, visitors: r.visitors || 0, visits, pageviews,
      vpv: visits ? pageviews / visits : 0, bounce_rate: visits ? pct(r.bounces || 0, visits) : 0, duration: visits ? (r.t || 0) / visits / 1000 : 0,
      returning: visits ? pct(r.r || 0, visits) : 0 });
  }
  return out;
}

// Current period as a solid line; optional comparison period as a dashed line behind it,
// aligned by position (hour 3 vs hour 3, day 2 vs day 2). The x axis always spans the whole range.
// what each chart metric is called and how its values are written
const METRICS = {
  visitors: ['Visitors', (x) => n(x)], visits: ['Visits', (x) => n(x)], pageviews: ['Total pageviews', (x) => n(x)],
  vpv: ['Views per visit', (x) => (Math.round(x * 10) / 10).toString()], bounce_rate: ['Bounce rate', (x) => Math.round(x) + '%'],
  duration: ['Visit duration', (x) => dur(x)], returning: ['Returning visits', (x) => Math.round(x) + '%'],
};
function lineChart({ points, cpoints, axis, name, bucket, mainLabel, cmpLabel }) {
  const wrap = h('div', { class: 'chart' });
  const W = 1000, H = 240, padL = 40, padR = 10, padT = 12, padB = 26;
  const s = svg('svg', { viewBox: `0 0 ${W} ${H}`, preserveAspectRatio: 'none', role: 'img', 'aria-label': `${name} over time` + (cpoints ? `, compared with ${cmpLabel}` : '') });
  const m = METRICS[state.metric] ? state.metric : 'visitors';
  const fmt = METRICS[m][1], counts = ['visitors', 'visits', 'pageviews'].includes(m);
  const N = Math.max(axis.length, 1);
  const cps = cpoints ? cpoints.slice(0, N) : [];
  const max = Math.max(1, ...points.map((p) => p[m]), ...cps.map((p) => p[m]));
  const step = m === 'duration' ? timeStep(max / 4) : niceStep(max / 4), top = Math.ceil(max / step) * step;
  const x = (i) => padL + (N <= 1 ? (W - padL - padR) / 2 : (i / (N - 1)) * (W - padL - padR));
  const y = (v) => padT + (1 - v / top) * (H - padT - padB);
  for (let v = 0; v <= top; v += step) {
    s.append(svg('line', { class: 'gridline', x1: padL, x2: W - padR, y1: y(v), y2: y(v) }));
    const t = svg('text', { class: 'axis', x: padL - 8, y: y(v) + 4, 'text-anchor': 'end' }); t.textContent = counts ? compact(v) : fmt(v); s.append(t);
  }
  const labelEvery = Math.max(1, Math.ceil(N / 8));
  const tickLabel = (t) => bucket < DAY ? new Date(t).toLocaleTimeString(undefined, { hour: 'numeric' }) : new Date(t).toLocaleDateString(undefined, { month: 'short', day: 'numeric' });
  axis.forEach((p, i) => {
    if (i % labelEvery) return;
    const t = svg('text', { class: 'axis', x: x(i), y: H - 6, 'text-anchor': i === 0 ? 'start' : i === N - 1 ? 'end' : 'middle' }); t.textContent = tickLabel(p.t); s.append(t);
  });
  if (!points.some((p) => p[m]) && !cps.some((p) => p[m])) {
    const t = svg('text', { class: 'empty', x: (W + padL) / 2, y: H / 2, 'text-anchor': 'middle' }); t.textContent = 'No visits in this period'; s.append(t);
  }
  const path = (arr) => arr.map((p, i) => (i ? 'L' : 'M') + x(i).toFixed(1) + ',' + y(p[m]).toFixed(1)).join('');
  if (cps.length) s.append(svg('path', { class: 'line cmp', d: path(cps), 'vector-effect': 'non-scaling-stroke' }));
  if (points.length) {
    const d = path(points);
    s.append(svg('path', { class: 'area', d: d + `L${x(points.length - 1)},${y(0)}L${x(0)},${y(0)}Z` }));
    s.append(svg('path', { class: 'line', d, 'vector-effect': 'non-scaling-stroke' }));
  }
  const cross = svg('line', { class: 'cross', y1: padT, y2: H - padB, 'vector-effect': 'non-scaling-stroke', visibility: 'hidden' });
  s.append(cross);
  // markers drawn as HTML so they stay round when the SVG stretches
  const dot = (cls) => h('div', { class: 'mk ' + cls });
  const marker = dot(''), cmarker = dot('cmp');
  const when = (t) => bucket < DAY ? new Date(t).toLocaleString(undefined, { weekday: 'short', hour: 'numeric', minute: '2-digit' }) : new Date(t).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' });
  const place = (mk, i, v, r) => { mk.style.display = 'block'; mk.style.left = (14 + (x(i) / W) * r.width) + 'px'; mk.style.top = ((y(v) / H) * r.height) + 'px'; };
  const move = (e) => {
    const r = s.getBoundingClientRect();
    const fx = ((e.clientX - r.left) / r.width) * W;
    const i = Math.max(0, Math.min(N - 1, Math.round(((fx - padL) / (W - padL - padR)) * (N - 1))));
    const p = points[i], c = cps[i];
    cross.setAttribute('x1', x(i)); cross.setAttribute('x2', x(i)); cross.setAttribute('visibility', 'visible');
    if (p) place(marker, i, p[m], r); else marker.style.display = 'none';
    if (c) place(cmarker, i, c[m], r); else cmarker.style.display = 'none';
    const rows = [];
    if (p) rows.push(h('div', { class: 'tip-row' }, h('b', {}, fmt(p[m])), h('span', {}, h('span', { class: 'key' }), when(p.t))));
    else rows.push(h('div', { class: 'tip-row muted' }, h('b', {}, '–'), h('span', {}, h('span', { class: 'key' }), when(axis[i].t) + ' (not yet)')));
    if (c) rows.push(h('div', { class: 'tip-row' }, h('b', {}, fmt(c[m])), h('span', {}, h('span', { class: 'key cmp' }), when(c.t))));
    showTip(e.clientX, r.top + (y(p ? p[m] : c ? c[m] : 0) / H) * r.height, ...rows, h('div', { class: 'muted' }, name));
  };
  s.addEventListener('pointermove', move);
  s.addEventListener('pointerleave', () => { cross.setAttribute('visibility', 'hidden'); marker.style.display = 'none'; cmarker.style.display = 'none'; hideTip(); });
  const legend = cps.length ? h('div', { class: 'legend' }, h('span', {}, h('span', { class: 'key' }), mainLabel), h('span', {}, h('span', { class: 'key cmp' }), cmpLabel)) : null;
  // table view for screen readers / exact numbers
  const table = h('details', { class: 'small muted', style: 'margin-top:6px' }, h('summary', {}, 'Show as table'),
    h('table', { class: 'data' }, h('thead', {}, h('tr', {}, h('th', {}, 'Time'), h('th', {}, 'Visitors'), h('th', {}, 'Visits'), h('th', {}, 'Total pageviews'),
      counts ? null : h('th', {}, name), cps.length ? h('th', {}, name + ' · ' + cmpLabel) : null)),
      h('tbody', {}, axis.map((a, i) => { const p = points[i]; return h('tr', {}, h('td', {}, tickLabel(a.t)), h('td', {}, p ? n(p.visitors) : '–'), h('td', {}, p ? n(p.visits) : '–'),
        h('td', {}, p ? n(p.pageviews) : '–'), counts ? null : h('td', {}, p ? fmt(p[m]) : '–'),
        cps.length ? h('td', {}, cps[i] ? fmt(cps[i][m]) : '–') : null); }))));
  wrap.append(legend || '', s, marker, cmarker, table);
  return wrap;
}

// ------------------------------------------------------------------ comparison periods
const isOneDay = (from, to) => to - from <= DAY + 2 * 3600e3; // DST days are 23-25 h
// Comparison choices. "Match day of week" shifts by whole weeks so Mondays line up with Mondays
// (previous period, 4 weeks for a month, 52 weeks for a year); "Match exact date" uses the same dates.
const matchable = (key, from, to) => key === 'month' || key === 'year' || (key === 'prev' && !isOneDay(from, to));
function compareWindow(key, from, to, match = state.match) {
  const days = Math.max(1, Math.round((to - from) / DAY)), wk = match === 'weekday';
  const shift = (k) => [addDays(from, -k), addDays(to, -k)];
  const back = (f) => [from, to].map((t) => { const d = new Date(t); f(d); return d.getTime(); });
  if (key === 'prev') return wk && !isOneDay(from, to) ? shift(Math.ceil(days / 7) * 7) : [addDays(from, -days), from];
  if (key === 'week') return shift(7);
  if (key === 'custom') { // whole days chosen by hand; falls back to the previous period until both are set
    const c = state.cmpCustom;
    if (c?.from && c?.to && c.from <= c.to) return [startOfDay(new Date(c.from + 'T12:00')), addDays(startOfDay(new Date(c.to + 'T12:00')), 1)];
    return [addDays(from, -days), from];
  }
  if (key === 'month') return wk ? shift(28) : back((d) => d.setMonth(d.getMonth() - 1));
  return wk ? shift(364) : back((d) => d.setFullYear(d.getFullYear() - 1));
}
function compareOptions(from, to) {
  const one = isOneDay(from, to);
  const first = currentSite()?.first_visit;
  const yearOk = !first || first < compareWindow('year', from, to)[1]; // any data a year back?
  return [
    ['prev', one ? (state.range.preset === 'today' ? 'Yesterday' : 'The day before') : 'Previous period'],
    ['week', one ? 'Same day last week' : '1 week earlier'],
    ['month', one ? 'Same day last month' : '1 month earlier'],
    ['year', (one ? 'Same day last year' : 'Year over year') + (yearOk ? '' : ' (no data yet)'), !yearOk],
    ['custom', 'Custom dates…'],
    ['none', 'Nothing'],
  ];
}
function compareInfo(from, to) {
  const opts = compareOptions(from, to).filter((o) => !o[2]).map(([k]) => k);
  const key = opts.includes(state.compare) ? state.compare : 'prev';
  if (key === 'none') return null;
  const oneDay = isOneDay(from, to);
  const days = Math.max(1, Math.round((to - from) / DAY));
  const [cf, ct] = compareWindow(key, from, to);
  const wk = matchable(key, from, to) && state.match === 'weekday';
  const dayName = (t) => new Date(t).toLocaleDateString(undefined, { weekday: 'long', month: 'short', day: 'numeric', year: new Date(t).getFullYear() !== new Date().getFullYear() ? 'numeric' : undefined });
  const today = startOfDay(Date.now());
  const fmtD = (t) => new Date(t).toLocaleDateString(undefined, { month: 'short', day: 'numeric', year: new Date(t).getFullYear() !== new Date().getFullYear() ? 'numeric' : undefined });
  const sameLength = Math.abs((ct - cf) - (to - from)) < 2 * 3600e3;
  if (key === 'custom') {
    const r = isOneDay(cf, ct) ? fmtD(cf) : fmtD(cf) + ' – ' + fmtD(ct - 1);
    return { key, from: cf, to: ct, short: r, mainLabel: oneDay ? (from === today ? 'Today' : new Date(from).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' })) : 'This period', long: r, label: 'Compared with ' + r, range: r, sameLength };
  }
  const short = oneDay ? (cf === addDays(today, -1) ? 'Yesterday' : new Date(cf).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' }))
    : { prev: `Previous ${days} days`, week: '1 week earlier', month: '1 month earlier', year: 'Last year' }[key];
  const mainLabel = oneDay ? (from === today ? 'Today' : new Date(from).toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric' })) : 'This period';
  const long = (oneDay ? (short === 'Yesterday' ? 'yesterday' : dayName(cf))
    : { prev: `the previous ${days} days`, week: 'one week earlier', month: 'one month earlier', year: 'the same period last year' }[key]) + (wk ? ', matched by day of week' : '');
  return { key, from: cf, to: ct, short, mainLabel, long, label: 'Compared with ' + long, range: oneDay ? fmtD(cf) : fmtD(cf) + ' – ' + fmtD(ct - 1), sameLength };
}
// "Compare with [choice] [match day of week | match exact date]", shared by every view
function compareControls(from, to, cmp, onChange) {
  const set = (k, v) => { state[k] = v; localStorage.setItem('vs_' + k, v); onChange(); };
  return h('span', { class: 'compare-controls' }, h('label', {}, 'Compare with ',
    h('select', { onchange: (e) => set('compare', e.target.value) },
      compareOptions(from, to).map(([k, nm, off]) => h('option', { value: k, disabled: off, selected: k === (cmp ? cmp.key : 'none') }, nm)))),
    cmp && matchable(cmp.key, from, to) ? h('select', { 'aria-label': 'How to line up the dates', onchange: (e) => set('match', e.target.value) },
      h('option', { value: 'weekday', selected: state.match === 'weekday' }, 'Match day of week'),
      h('option', { value: 'date', selected: state.match === 'date' }, 'Match exact date')) : null,
    cmp?.key === 'custom' ? customDates(cmp, onChange) : null);
}
function customDates(cmp, onChange) {
  const save = () => {
    if (!a.value || !z.value) return;
    const [f, t] = a.value <= z.value ? [a.value, z.value] : [z.value, a.value];
    state.cmpCustom = { from: f, to: t }; localStorage.setItem('vs_cmpCustom', JSON.stringify(state.cmpCustom)); onChange();
  };
  const a = h('input', { type: 'date', value: isoDay(cmp.from), max: isoDay(Date.now()), onchange: save, 'aria-label': 'Compare from' });
  const z = h('input', { type: 'date', value: isoDay(cmp.to - 1), max: isoDay(Date.now()), onchange: save, 'aria-label': 'Compare until' });
  return h('span', { class: 'compare-dates' }, a, h('span', { class: 'muted' }, '–'), z);
}

function niceStep(raw) {
  if (raw <= 1) return 1;
  const p = Math.pow(10, Math.floor(Math.log10(raw))), f = raw / p;
  return (f <= 1 ? 1 : f <= 2 ? 2 : f <= 5 ? 5 : 10) * p;
}
// axis steps for times in seconds: 10s, 15s, 30s, 1m, 2m, 5m, …
const timeStep = (raw) => [10, 15, 30, 60, 120, 300, 600, 900, 1800, 3600, 7200].find((x) => x >= raw) || 7200;
const compact = (v) => (v >= 1e6 ? +(v / 1e6).toFixed(1) + 'M' : v >= 1e4 ? +(v / 1e3).toFixed(1) + 'k' : n(v));

// ------------------------------------------------------------------ world map
// Outlines come pre-projected from /world.json (Natural Earth 1 projection); the same projection
// places latitude/longitude dots. Countries: shaded by visits (one-hue sequential ramp, 5 classes).
// Cities: a dot per location, area proportional to visits.
let worldData = null, worldMapCache = null; // promise / loaded data
const loadWorld = () => (worldData ||= fetch('/world.json').then((r) => { if (!r.ok) throw new Error('map'); return r.json(); })
  .then((w) => (worldMapCache = w)).catch((e) => { worldData = null; throw e; }));
function project(W, lat, lon) {
  const l = (lon * Math.PI) / 180, p = (lat * Math.PI) / 180, p2 = p * p, p4 = p2 * p2;
  const x = l * (0.8707 - 0.131979 * p2 + p4 * (-0.013791 + p4 * (0.003971 * p2 - 0.001529 * p4)));
  const y = p * (1.007226 + p2 * (0.015085 + p4 * (-0.044475 + 0.028874 * p2 - 0.005916 * p4)));
  return [W.proj.tx + W.proj.k * x, W.proj.ty - W.proj.k * y];
}
// class breaks on a log scale, so one big country doesn't wash out the rest
function mapBreaks(max) {
  const out = [];
  for (let i = 1; i <= 4; i++) { const b = Math.max(1, Math.round(Math.pow(max, i / 5))); if (!out.length || b > out[out.length - 1]) out.push(b); }
  return out; // value v gets class = number of breaks below it
}
const mapClass = (v, breaks) => { let c = 1; for (const b of breaks) if (v > b) c++; return c; };

async function mapPanel(card, { side, more, title = 'Where visitors are' } = {}) {
  const box = h('div', { class: 'map-box' }, h('p', { class: 'loading' }, 'Loading map…'));
  const modeSeg = h('div', { class: 'seg', role: 'group', 'aria-label': 'Map view' });
  card.replaceChildren(h('h3', {}, title, h('span', { class: 'spacer' }), modeSeg),
    h('div', { class: 'map-wrap' + (side ? ' with-side' : '') }, box, side ? h('div', { class: 'map-side' }, side, more ? h('div', { class: 'more' }, h('a', { href: more }, 'All countries')) : null) : null));
  let data;
  try { [, data] = await Promise.all([loadWorld(), api('/api/map?' + qs())]); }
  catch (e) { box.replaceChildren(h('p', { class: 'err pad' }, 'Map unavailable: ' + e.message)); return; }
  const draw = () => {
    modeSeg.replaceChildren(...[['countries', 'Countries'], ['cities', 'Cities']].map(([k, nm]) => h('button', { class: state.mapMode === k ? 'on' : '', onclick: () => { state.mapMode = k; localStorage.setItem('vs_map', k); draw(); } }, nm)));
    box.replaceChildren(...worldMap(data, state.mapMode));
  };
  draw();
}

function worldMap(data, mode) {
  const W = worldMapCache; // loaded by mapPanel before drawing
  const total = data.countries.reduce((a, r) => a + r.n, 0);
  const byCc = new Map(data.countries.map((r) => [r.k, r.n]));
  const s = svg('svg', { viewBox: `0 0 ${W.w} ${W.h}`, class: 'map', role: 'img', 'aria-label': mode === 'cities' ? 'Map of visitor locations' : 'Map of visits by country' });
  const max = Math.max(1, ...data.countries.map((r) => r.n));
  const breaks = mapBreaks(max);
  const shade = (cc) => (mode === 'countries' && byCc.get(cc) ? `var(--seq-${mapClass(byCc.get(cc), breaks)})` : 'var(--map-empty)');
  const tipCountry = (e, cc) => {
    const v = byCc.get(cc) || 0;
    showTip(e.clientX, e.clientY, h('div', {}, h('b', {}, n(v)), ' visit' + (v === 1 ? '' : 's') + (total ? ` · ${pct(v, total)}%` : '')), h('div', {}, flag(cc) + country(cc)));
  };
  const hookCountry = (el, cc) => {
    el.setAttribute('class', 'country' + (byCc.get(cc) ? ' has' : ''));
    el.addEventListener('pointermove', (e) => tipCountry(e, cc));
    el.addEventListener('pointerleave', hideTip);
    if (byCc.get(cc)) el.addEventListener('click', () => { hideTip(); setFilter('country', cc); });
  };
  for (const [cc, d] of Object.entries(W.countries)) { const p = svg('path', { d, fill: shade(cc) }); hookCountry(p, cc); s.append(p); }
  // countries too small to draw get a marker, shown when they have visits (or always in grey, tiny)
  for (const [cc, [x, y]] of Object.entries(W.dots)) {
    if ((mode === 'cities' || W.countries[cc]) && !byCc.get(cc)) continue; // drawn tiny countries: marker only when they have visits
    const c = svg('circle', { cx: x, cy: y, r: byCc.get(cc) ? 6 : 1.6, fill: shade(cc) }); hookCountry(c, cc); c.classList.add('small'); s.append(c);
  }
  if (mode === 'cities') {
    const pmax = Math.max(1, ...data.points.map((p) => p.n));
    for (const p of [...data.points].sort((a, b) => b.n - a.n)) {
      const [x, y] = project(W, p.lat, p.lon);
      const c = svg('circle', { class: 'city', cx: x.toFixed(1), cy: y.toFixed(1), r: (2.2 + 9 * Math.sqrt(p.n / pmax)).toFixed(1) });
      const name = [p.city, country(p.country)].filter(Boolean).join(', ');
      c.addEventListener('pointermove', (e) => showTip(e.clientX, e.clientY, h('div', {}, h('b', {}, n(p.n)), ' visit' + (p.n === 1 ? '' : 's')), h('div', {}, flag(p.country) + name)));
      c.addEventListener('pointerleave', hideTip);
      if (p.city && p.country) c.addEventListener('click', () => { hideTip(); setFilter('city', p.city + ', ' + p.country); });
      s.append(c);
    }
  }
  const legend = mode === 'countries'
    ? h('div', { class: 'map-legend' }, h('span', { class: 'muted' }, 'Visits'),
      [0, ...breaks].map((b, i) => {
        const hi = i < breaks.length ? breaks[i] : max;
        const lo = i === 0 ? 1 : b + 1;
        if (lo > hi && i) return null;
        return h('span', { class: 'lg' }, h('i', { style: `background:var(--seq-${i + 1})` }), lo === hi ? n(lo) : `${n(lo)}–${n(hi)}`);
      }))
    : h('div', { class: 'map-legend muted' }, data.points.length ? `${n(data.points.length)} locations · dot size shows visits` : 'No location data for this period yet (only visits recorded from now on have coordinates)');
  return [s, legend];
}

async function drawLiveMap(card, online) {
  const W = worldMapCache || await loadWorld();
  const s = svg('svg', { viewBox: `0 0 ${W.w} ${W.h}`, class: 'map live', role: 'img', 'aria-label': 'Map of visitors online now' });
  for (const d of Object.values(W.countries)) s.append(svg('path', { d, fill: 'var(--map-empty)', class: 'country' }));
  for (const v of online) {
    if (v.lat == null || v.lon == null) continue;
    const [x, y] = project(W, v.lat, v.lon);
    const g = svg('g', { class: 'live-dot', transform: `translate(${x.toFixed(1)},${y.toFixed(1)})` });
    g.append(svg('circle', { class: 'pulse', r: 4 }), svg('circle', { class: 'core', r: 4 }));
    g.addEventListener('pointermove', (e) => showTip(e.clientX, e.clientY, h('div', {}, h('b', {}, where(v))), h('div', {}, (v.exit_page || '') + ' · ' + v.browser)));
    g.addEventListener('pointerleave', hideTip);
    g.addEventListener('click', () => { hideTip(); openVisit(v.id); });
    s.append(g);
  }
  card.replaceChildren(h('h3', {}, 'Online now'), h('div', { class: 'map-box' }, s));
}

// ------------------------------------------------------------------ report pages (Content / Links / Locations / Tech)
async function viewReport(main, kinds) {
  let kind = kinds.includes(route().sub) ? route().sub : kinds[0];
  const card = h('div', { class: 'card' });
  const tabs = h('div', { class: 'subtabs' });
  main.append(filtersRow(() => render()));
  if (route().view === 'locations') { const m = h('div', { class: 'card map-card' }); main.append(m); mapPanel(m, {}); }
  main.append(tabs, card);
  const cmpRow = h('div', { class: 'compare-row' });
  main.insertBefore(cmpRow, tabs);
  const load = async () => {
    tabs.replaceChildren(...kinds.map((k) => h('button', { class: k === kind ? 'on' : '', onclick: () => { kind = k; history.replaceState(null, '', '#/' + route().view + '/' + k); load(); } }, DIMS[k].title)));
    card.replaceChildren(h('p', { class: 'loading' }, 'Loading…'));
    const [from, to] = rangeBounds();
    const cmp = compareInfo(from, to);
    try {
      const d = await api('/api/list?' + qs({ kind, limit: 200, ...(cmp ? { cfrom: cmp.from, cto: cmp.to } : {}) }));
      cmpRow.replaceChildren(compareControls(from, to, cmp, load),
        cmp && d.compare ? h('span', { class: 'muted' }, `Change is against ${cmp.long}` + (d.compare.partial ? (to - from <= DAY + 2 * 3600e3 ? ` up to ${clock(d.compare.cut)}` : ' up to the same time') : '') + (cmp.key === 'custom' ? '' : ` (${cmp.range})`)) : null);
      const bots = kind === 'bot_network';
      const total = bots ? d.rows.reduce((a, r) => a + r.n, 0) : d.total.visits;
      card.replaceChildren(h('h3', {}, DIMS[kind].title, h('span', { class: 'muted small' }, HIT_KINDS.has(kind) ? ''
          : bots ? `· ${n(total)} visits from cloud-hosting networks in this period, ${state.bots ? 'included in' : 'left out of'} your other reports` : `· ${n(total)} visits in this period`)),
        rankedList(kind, d.rows, { total: HIT_KINDS.has(kind) ? null : total, full: true }));
    } catch (e) { card.replaceChildren(h('p', { class: 'err pad' }, e.message)); }
  };
  load();
}

// ------------------------------------------------------------------ visitor log
async function viewVisitors(main) {
  const tbody = h('tbody');
  const more = h('div', { class: 'more' });
  main.append(filtersRow(() => render()), h('div', { class: 'card', style: 'overflow-x:auto' },
    h('table', { class: 'log' }, h('thead', {}, h('tr', {}, h('th', {}, 'When'), h('th', {}, 'Visitor'), h('th', { class: 'num' }, 'Actions'),
      h('th', { class: 'num' }, 'Time'), h('th', {}, 'Came from'), h('th', { class: 'hide-sm' }, 'Landing page'), h('th', { class: 'hide-sm' }, 'Browser / OS'))), tbody), more));
  let before = null;
  const load = async () => {
    more.replaceChildren(h('span', { class: 'muted' }, 'Loading…'));
    const d = await api('/api/visitors?' + qs(before ? { before } : {}));
    for (const v of d.visits) tbody.append(visitRow(v, d.now));
    if (!tbody.children.length) tbody.append(h('tr', {}, h('td', { colspan: 7, class: 'muted' }, 'No visits in this period.')));
    before = d.visits.length ? d.visits[d.visits.length - 1].start : null;
    more.replaceChildren(d.visits.length === 50 ? h('button', { class: 'btn', onclick: load }, 'Show more') : '');
  };
  load().catch((e) => more.replaceChildren(h('span', { class: 'err' }, e.message)));
}
function source(v) {
  if (v.search != null && v.ref_domain) return h('span', {}, '🔍 ', v.search ? '“' + v.search + '”' : v.ref_domain);
  if (v.referrer) return h('a', { href: v.referrer, target: '_blank', rel: 'noopener noreferrer', onclick: (e) => e.stopPropagation(), title: v.referrer }, v.ref_domain);
  if (v.ref_domain) return h('span', {}, v.ref_domain);
  return h('span', { class: 'muted' }, 'Direct');
}
function visitRow(v, ref) {
  const live = ref - v.last < 5 * 60e3;
  return h('tr', { class: 'click', tabindex: 0, onclick: () => openVisit(v.id), onkeydown: (e) => { if (e.key === 'Enter') openVisit(v.id); } },
    h('td', { class: 'when' }, dateTime(v.start), live ? h('div', { class: 'small', style: 'color:var(--good)' }, '● online') : h('div', { class: 'small muted' }, timeAgo(v.start, ref))),
    h('td', {}, h('div', {}, where(v)), h('div', { class: 'small muted' }, v.ip || '', v.org ? ' · ' + v.org : '', ' ',
      h('span', { class: 'badge' + (v.visit_no > 1 ? '' : ' new') }, v.visit_no > 1 ? 'visit #' + v.visit_no : 'new'),
      v.bot ? h('span', { class: 'badge bot', title: 'From a cloud-hosting network: probably a bot' }, 'bot?') : null)),
    h('td', { class: 'num' }, n(v.actions)),
    h('td', { class: 'num' }, dur((v.last - v.start) / 1000)),
    h('td', { class: 'ellip' }, source(v), v.utm_campaign ? h('div', { class: 'small muted' }, 'Campaign: ' + v.utm_campaign) : null),
    h('td', { class: 'ellip hide-sm', title: v.landing || '' }, v.landing || '–'),
    h('td', { class: 'hide-sm small' }, v.browser, h('div', { class: 'muted' }, v.os + ' · ' + v.device + (v.screen ? ' · ' + v.screen : ''))));
}

async function openVisit(id) {
  const close = () => { bg.remove(); drawer.remove(); document.removeEventListener('keydown', esc); };
  const esc = (e) => { if (e.key === 'Escape') close(); };
  const bg = h('div', { class: 'drawer-bg', onclick: close });
  const drawer = h('aside', { class: 'drawer', role: 'dialog', 'aria-label': 'Visit details' }, h('p', { class: 'loading' }, 'Loading…'));
  document.body.append(bg, drawer);
  document.addEventListener('keydown', esc);
  try {
    const d = await api('/api/visit?' + new URLSearchParams({ site: state.site, id }));
    const v = d.visit;
    const facts = [
      ['Location', where(v) + (v.region && v.region !== v.city ? ' (' + v.region + ')' : '')], ['IP address', v.ip], ['Network', v.org],
      ['Visit', v.visit_no > 1 ? 'Returning visitor, visit #' + v.visit_no : 'First visit'], ['Started', new Date(v.start).toLocaleString()],
      ['Time on site', dur((v.last - v.start) / 1000)], ['Actions', v.actions], ['Came from', v.referrer || v.ref_domain || 'Direct'],
      ['Search terms', v.search], ['Campaign', [v.utm_campaign, v.utm_source, v.utm_medium].filter(Boolean).join(' / ')],
      ['Browser', v.browser], ['OS', v.os], ['Device', v.device + (v.screen ? ' · ' + v.screen : '')], ['Language', v.lang],
      ['Suspected bot', v.bot ? 'Yes: this visit came from a cloud-hosting network (' + (v.org || 'unknown') + '), where real visitors are rare' : null],
    ].filter(([, val]) => val);
    const icon = { pv: '📄', out: '↗', dl: '⬇', ev: '★' };
    drawer.replaceChildren(
      h('header', {}, h('h2', {}, where(v)), h('button', { class: 'btn', onclick: close }, 'Close')),
      h('section', {}, h('dl', { class: 'facts' }, facts.map(([k, val]) => [h('dt', {}, k), h('dd', {}, String(val))]))),
      h('section', {}, h('h4', {}, 'Actions in this visit'), h('ol', { class: 'path' }, d.hits.map((x) => h('li', {},
        h('span', { class: 't' }, clock(x.ts)),
        h('span', { class: 'u' }, icon[x.type] + ' ', x.url, x.title ? h('small', {}, x.title) : null, x.type === 'out' ? h('small', {}, 'Outbound link') : x.type === 'dl' ? h('small', {}, 'Download') : x.type === 'ev' ? h('small', {}, 'Event') : null),
        h('span', { class: 't' }, x.duration ? dur(x.duration) : ''))))),
      d.history.length > 1 ? h('section', {}, h('h4', {}, 'This visitor’s visits'), h('ol', { class: 'path' }, d.history.map((x) => h('li', {},
        h('span', { class: 't' }, new Date(x.start).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })),
        h('span', { class: 'u' }, x.id === v.id ? h('b', {}, 'This visit') : h('button', { class: 'linkbtn', onclick: () => { close(); openVisit(x.id); } }, dateTime(x.start)),
          h('small', {}, n(x.actions) + ' actions · ' + (x.ref_domain || 'Direct'))),
        h('span', { class: 't' }, dur(x.dur / 1000)))))) : '');
  } catch (e) { drawer.replaceChildren(h('p', { class: 'err pad' }, e.message)); }
}

// ------------------------------------------------------------------ live view
async function viewLive(main) {
  const big = h('span', { class: 'big' }, '–');
  const onlineList = h('tbody');
  const feed = h('ul', { class: 'feed' });
  const liveMap = h('div', { class: 'card map-card' });
  main.append(h('div', { class: 'live-head' }, big, h('span', { class: 'muted' }, 'visitors online now (active in the last 5 minutes) · updates every 5 seconds')), liveMap,
    h('div', { class: 'grid', style: 'grid-template-columns:repeat(auto-fit,minmax(380px,1fr))' },
      h('div', { class: 'card' }, h('h3', {}, 'Live activity'), feed),
      h('div', { class: 'card', style: 'overflow-x:auto' }, h('h3', {}, 'Who’s online'),
        h('table', { class: 'log' }, h('thead', {}, h('tr', {}, h('th', {}, 'Visitor'), h('th', {}, 'On page'), h('th', { class: 'num' }, 'Actions'), h('th', { class: 'num' }, 'Time'))), onlineList))));
  let since = Date.now() - 30 * 60e3;
  const seen = new Set();
  const icon = { pv: '📄', out: '↗', dl: '⬇', ev: '★' };
  const tick = async () => {
    const d = await api('/api/live?' + new URLSearchParams({ site: state.site, since, ...(state.bots ? { bots: '1' } : {}) }));
    big.textContent = n(d.online.length);
    drawLiveMap(liveMap, d.online).catch(() => {});
    onlineList.replaceChildren(...(d.online.length ? d.online.map((v) => h('tr', { class: 'click', onclick: () => openVisit(v.id) },
      h('td', {}, where(v), h('div', { class: 'small muted' }, v.browser + ' · ' + v.device)),
      h('td', { class: 'ellip' }, v.exit_page || '–', h('div', { class: 'small muted' }, v.ref_domain || 'Direct')),
      h('td', { class: 'num' }, n(v.actions)), h('td', { class: 'num' }, dur((d.now - v.start) / 1000)))) : [h('tr', {}, h('td', { colspan: 4, class: 'muted' }, 'Nobody right now.'))]));
    const fresh = d.hits.filter((x) => !seen.has(x.id)).reverse();
    for (const x of fresh) {
      seen.add(x.id);
      feed.prepend(h('li', { onclick: () => openVisit(x.visit_id), 'data-ts': x.ts },
        h('span', { class: 'muted small' }, clock(x.ts)),
        h('div', { class: 'what' }, h('div', {}, icon[x.type] + ' ', x.title || x.url), h('div', { class: 'who' },
          where(x) + ' · ' + x.browser + ' · ' + (x.ref_domain || 'Direct') + (x.visit_no > 1 ? ' · returning' : ' · new')))));
      since = Math.max(since, x.ts);
    }
    while (feed.children.length > 100) feed.lastChild.remove();
    if (!feed.children.length) feed.append(h('li', { class: 'muted', style: 'cursor:default' }, '', 'Waiting for activity…'));
    else feed.querySelector('li:not([data-ts])')?.remove();
    // keep the relative times fresh
  };
  await tick().catch((e) => feed.replaceChildren(h('li', { class: 'err' }, e.message)));
  timers.push(setInterval(() => { if (document.visibilityState === 'visible') tick().catch(() => {}); }, 5000));
}

// ------------------------------------------------------------------ sites / tracking code
function trackingCode(id) {
  return `<script async src="${location.origin}/t.js" data-site="${id}"></script>`;
}
async function viewSites(main) {
  const list = h('div', { class: 'card' });
  const draw = () => {
    list.replaceChildren(h('h3', {}, 'Your websites'), ...(state.sites.length ? state.sites.map((s) => siteBlock(s)) : [h('div', { class: 'list-empty' }, 'No websites yet. Add one below.')]));
  };
  const name = h('input', { required: true, placeholder: 'My website', maxlength: 80 });
  const domain = h('input', { required: true, placeholder: 'example.com', maxlength: 300 });
  const msg = h('div', { class: 'err' });
  const add = h('form', { class: 'card pad', style: 'margin-top:14px', onsubmit: async (e) => {
    e.preventDefault(); msg.textContent = '';
    try {
      const r = await api('/api/sites', { method: 'POST', body: JSON.stringify({ name: name.value, domain: domain.value }) });
      state.site = r.id; localStorage.setItem('vs_site', r.id);
      await loadSites(); render();
    } catch (x) { msg.textContent = x.message; }
  } }, h('h3', { style: 'margin:0 0 10px;font-size:13px' }, 'Add a website'),
    h('div', { class: 'form' }, h('label', {}, 'Name', name), h('label', {}, 'Domain (subdomains are included; separate several with commas)', domain), msg,
      h('div', {}, h('button', { class: 'btn primary' }, 'Add website'))));
  draw();
  main.append(list, add);
}
function siteBlock(s) {
  const box = h('div', { class: 'pad', style: 'border-bottom:1px solid var(--grid)' });
  const show = () => box.replaceChildren(
    h('div', { style: 'display:flex;gap:10px;align-items:center;flex-wrap:wrap' }, h('b', {}, s.name), h('span', { class: 'muted' }, s.domain),
      h('span', { class: 'badge' }, 'Site ID ' + s.id), h('span', { class: 'spacer' }),
      h('span', { class: 'small muted' }, s.last_visit ? 'Last visit ' + timeAgo(s.last_visit) : 'No visits yet'),
      h('button', { class: 'btn', onclick: edit }, 'Edit')),
    h('p', { class: 'small muted', style: 'margin:10px 0 4px' }, 'Paste this just before ', h('code', {}, '</body>'), ' on every page of ', s.domain, ':'),
    h('pre', { class: 'code' }, trackingCode(s.id)),
    h('div', { style: 'display:flex;gap:8px;flex-wrap:wrap' },
      h('button', { class: 'btn', onclick: (e) => { navigator.clipboard.writeText(trackingCode(s.id)); e.target.textContent = 'Copied'; } }, 'Copy code'),
      h('button', { class: 'btn', onclick: () => box.replaceChildren(clickyImporter(s, show)) }, 'Import from Clicky…')),
    h('p', { class: 'small muted', style: 'margin:10px 0 0' }, 'Custom events: ', h('code', {}, "vstats.event('signup')"),
      '. To stop counting your own visits, open ', h('code', {}, 'https://' + s.domain.split(',')[0] + '/#stats-ignore'), ' once in each of your browsers, or add your IP below via Edit.'));
  const edit = () => {
    const name = h('input', { value: s.name, maxlength: 80 }), domain = h('input', { value: s.domain, maxlength: 300 });
    const ips = h('textarea', { rows: 2, placeholder: 'One IP per line' }, s.ignore_ips || '');
    const msg = h('div', { class: 'err' });
    box.replaceChildren(h('form', { class: 'form', onsubmit: async (e) => {
      e.preventDefault();
      try { await api('/api/sites/' + s.id, { method: 'POST', body: JSON.stringify({ name: name.value, domain: domain.value, ignore_ips: ips.value }) }); await loadSites(); render(); }
      catch (x) { msg.textContent = x.message; }
    } }, h('label', {}, 'Name', name), h('label', {}, 'Domain', domain), h('label', {}, 'Ignore visits from these IP addresses', ips), msg,
      h('div', { style: 'display:flex;gap:8px' }, h('button', { class: 'btn primary' }, 'Save'), h('button', { type: 'button', class: 'btn', onclick: show }, 'Cancel'),
        h('span', { class: 'spacer' }), h('button', { type: 'button', class: 'btn danger', onclick: async () => {
          if (!confirm(`Delete ${s.name} and all of its stats? This cannot be undone.`)) return;
          await api('/api/sites/' + s.id, { method: 'DELETE' }); await loadSites(); render();
        } }, 'Delete website'))));
  };
  show();
  return box;
}

// ------------------------------------------------------------------ Clicky import
// Walks back one day at a time from the day before this site's first tracked visit, fetching
// Clicky's visitor log and then its action log page by page. Progress is saved in this browser,
// so an interrupted import (or one stopped by Cloudflare's daily write limit) resumes.
function clickyImporter(site, back) {
  const saveKey = 'vs_import_' + site.id;
  const saved = JSON.parse(localStorage.getItem(saveKey) || 'null');
  const cid = h('input', { value: saved?.clickySite || '', inputmode: 'numeric', placeholder: 'e.g. 12345678', required: true });
  const key = h('input', { type: 'password', autocomplete: 'off', placeholder: 'From Clicky → Preferences → Info', required: true });
  const since = h('input', { type: 'date', value: saved?.since || '' });
  // gap mode: fill hours when tracking was down (for example while Cloudflare's daily limit was reached)
  const gapOn = h('input', { type: 'checkbox', onchange: () => { gapBox.hidden = !gapOn.checked; sinceLbl.hidden = gapOn.checked; } });
  const gapFrom = h('input', { type: 'datetime-local' }), gapTo = h('input', { type: 'datetime-local' });
  const gapBox = h('div', { hidden: true, style: 'display:grid;gap:8px' },
    h('label', {}, 'Missing from', gapFrom), h('label', {}, 'Missing until', gapTo),
    h('p', { class: 'small muted', style: 'margin:0' }, 'Only visits that started in this window are imported, with their actions. Use the times between the last visit recorded before the gap and the first one after it.'));
  const sinceLbl = h('label', {}, 'Go back no further than (optional)', since);
  const status = h('div', { class: 'import-status' });
  const msg = h('div', { class: 'err' });
  const go = h('button', { class: 'btn primary' }, saved?.next ? 'Resume import' : 'Start import');
  const stop = h('button', { type: 'button', class: 'btn', disabled: true }, 'Stop');
  let running = false;
  stop.onclick = () => { running = false; stop.disabled = true; };
  const form = h('form', { class: 'form', onsubmit: async (e) => {
    e.preventDefault(); msg.textContent = '';
    if (running) return;
    if (gapOn.checked) return fillGap();
    running = true; go.disabled = true; stop.disabled = false;
    // newest day to import: the day before Visitor Stats' own first visit (or yesterday)
    const first = saved?.first || isoDay(addDays(startOfDay(site.first_tracked || Date.now()), -1));
    const st = saved && saved.clickySite === cid.value.trim() ? saved : { clickySite: cid.value.trim(), first, next: first, kind: 'visitors', page: 1, visits: 0, actions: 0, empty: 0, since: since.value };
    st.since = since.value;
    const persist = () => localStorage.setItem(saveKey, JSON.stringify(st));
    // two lines: the running total, then what is happening now
    const show = (text) => status.replaceChildren(h('div', {}, h('b', {}, n(st.visits) + ' visits'), ' and ', h('b', {}, n(st.actions) + ' actions'), ' imported so far'), h('div', { class: 'muted' }, text));
    try {
      while (running) {
        if (st.since && st.next < st.since) { show('Done: reached ' + st.since + '.'); localStorage.removeItem(saveKey); break; }
        if (st.empty >= 7) { show(`Done: Clicky has no visitor log before ${st.oldest || st.first}.`); localStorage.removeItem(saveKey); break; }
        show(`Now importing ${new Date(st.next + 'T12:00').toLocaleDateString(undefined, { weekday: 'short', month: 'short', day: 'numeric', year: 'numeric' })} (${st.kind === 'visitors' ? 'visits' : 'actions'}, page ${st.page})`);
        const r = await api('/api/import/clicky', { method: 'POST', body: JSON.stringify({ site: site.id, clickySite: st.clickySite, sitekey: key.value.trim(), date: st.next, kind: st.kind, page: st.page }) });
        if (st.kind === 'visitors') st.visits += r.count; else st.actions += r.count;
        if (r.more) st.page++;
        else if (st.kind === 'visitors' && (st.page > 1 || r.count)) { st.kind = 'actions'; st.page = 1; }
        else {
          if (st.kind === 'visitors' && !r.count) st.empty++; else { st.empty = 0; st.oldest = st.next; }
          st.next = isoDay(addDays(new Date(st.next + 'T12:00').getTime(), -1)); st.kind = 'visitors'; st.page = 1;
        }
        persist();
      }
      if (!running && localStorage.getItem(saveKey)) show('Paused. Press Resume to continue.');
    } catch (x) { msg.textContent = x.message; persist(); }
    running = false; go.disabled = false; stop.disabled = true; go.textContent = localStorage.getItem(saveKey) ? 'Resume import' : 'Start import';
    loadSites().catch(() => {});
  } },
    h('h3', { style: 'margin:0;font-size:14px' }, 'Import history from Clicky into ' + site.name),
    h('p', { class: 'small muted', style: 'margin:0' }, 'Copies Clicky’s visitor and action logs, newest day first, ending the day before Visitor Stats started tracking this site. ',
      'Clicky only keeps these logs for a limited time on most plans, so the import stops when it runs out. Running it again never counts a visit twice. ',
      'Your sitekey is sent to Clicky through your own Worker and isn’t saved.'),
    h('label', {}, 'Clicky site ID', cid), h('label', {}, 'Clicky sitekey', key),
    h('label', { class: 'check' }, gapOn, ' Only fill a gap (hours when tracking was down)'), gapBox,
    sinceLbl,
    status, msg,
    h('div', { style: 'display:flex;gap:8px' }, go, stop, h('span', { class: 'spacer' }), h('button', { type: 'button', class: 'btn', onclick: () => { running = false; back(); } }, 'Close')));
  async function fillGap() {
    const a = new Date(gapFrom.value).getTime(), z = new Date(gapTo.value).getTime();
    if (!(a < z)) { msg.textContent = 'Enter when the gap started and ended.'; return; }
    if (z - a > 7 * DAY) { msg.textContent = 'Use the full import for gaps longer than a week.'; return; }
    running = true; go.disabled = true; stop.disabled = false;
    let visits = 0, actions = 0;
    try {
      // the actions of a visit can run past midnight, so the day after the gap is read for actions too
      for (let day = startOfDay(a); day <= startOfDay(z) + DAY && running; day = addDays(day, 1)) {
        for (const kind of ['visitors', 'actions']) {
          if (kind === 'visitors' && day > startOfDay(z)) continue;
          for (let page = 1; running; page++) {
            status.textContent = `Now importing ${new Date(day).toLocaleDateString(undefined, { month: 'short', day: 'numeric' })} (${kind === 'visitors' ? 'visits' : 'actions'}, page ${page})`;
            const r = await api('/api/import/clicky', { method: 'POST', body: JSON.stringify({ site: site.id, clickySite: cid.value.trim(), sitekey: key.value.trim(),
              date: isoDay(day), kind, page, after: a, before: z }) });
            if (kind === 'visitors') visits += r.count; else actions += r.count;
            if (!r.more) break;
          }
        }
      }
      status.replaceChildren(running ? 'Done. ' : 'Stopped. ', `Read ${n(visits)} visits and ${n(actions)} actions from Clicky for those days; the ones inside the gap were added.`);
    } catch (x) { msg.textContent = x.message; }
    running = false; go.disabled = false; stop.disabled = true;
  }
  if (saved?.next) status.replaceChildren(`Paused at ${saved.next}: ${n(saved.visits)} visits and ${n(saved.actions)} actions imported so far. Enter the sitekey again to resume.`);
  return form;
}

// ------------------------------------------------------------------ login
function viewLogin(setup) {
  const pass = h('input', { type: 'password', required: true, autocomplete: setup ? 'new-password' : 'current-password', minlength: setup ? 10 : null });
  const key = setup ? h('input', { type: 'password', required: true, autocomplete: 'off' }) : null;
  const msg = h('div', { class: 'err' });
  $app.replaceChildren(h('form', { class: 'card login', onsubmit: async (e) => {
    e.preventDefault(); msg.textContent = '';
    try {
      await api(setup ? '/api/auth/setup' : '/api/auth/login', { method: 'POST', body: JSON.stringify({ password: pass.value, setupKey: key?.value }) });
      boot();
    } catch (x) { msg.textContent = x.message; }
  } }, h('h1', {}, h('img', { src: '/icon.svg', alt: '' }), 'Visitor Stats'),
    h('p', { class: 'muted' }, setup ? 'First run: create the admin password. You need the setup key.' : 'Log in to see your stats.'),
    h('div', { class: 'form' }, key ? h('label', {}, 'Setup key', key) : null,
      h('label', {}, setup ? 'New password (10+ characters)' : 'Password', pass), msg,
      h('button', { class: 'btn primary' }, setup ? 'Create password' : 'Log in'))));
  (key || pass).focus();
}

boot();
