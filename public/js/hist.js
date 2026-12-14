// Shared watch history across devices and playlists, through the Lumora website.
// Each provider has its own ids, so titles are matched by a normalised key:
//   m|<title>               a movie (its year, when known, is checked too)
//   e|<series>|<season>|<n> an episode
//   s|<series>              a series (favourite, last episode watched)
// The same rules are used by the Apple TV app (History.swift): keep them identical.
import { store } from './util.js';
import { lib } from './library.js';
import { remote } from './remote.js';
import { stripLangTag } from './lang.js';

/** "EN - Elsbeth (2024) [4K]" → "elsbeth", year "2024" */
export function normTitle(name) {
  let s = stripLangTag(String(name || ''));
  // provider / quality tags at the start: "|4K| ", "[NF] ", "4K-NF - ", "NF | "
  s = s.replace(/^\s*(?:\|[^|]{1,12}\|\s*|\[[^\]]{1,12}\]\s*|[A-Z0-9]{2,6}(?:[-+ ][A-Z0-9]{1,6})?\s*[-|•:]\s+)+/u, '');
  s = s.replace(/\[[^\]]*\]/gu, ' ');                                   // [4K], [MULTI-SUB] anywhere
  let year = '';
  s = s.replace(/\(\s*((?:19|20)\d\d)\s*\)/u, (_, y) => { year = y; return ' '; });   // (2024)
  if (!year) s = s.replace(/\s[-–]\s*((?:19|20)\d\d)\s*$/u, (_, y) => { year = y; return ' '; });   // " - 2024" at the end
  s = s.replace(/\s+(?:S\d{1,2}|Season\s*\d{1,2})\s*$/iu, '');           // "… S01", "… Season 2"
  s = s.replace(/\(\s*US\s*\)/giu, ' ');                                 // "Elsbeth (US)" is the same show as "Elsbeth"
  s = s.replace(/(?<!\p{L})\p{L}(?:\.\p{L})+\.?(?!\p{L})/gu, (a) => a.replace(/\./g, ''));   // "P.D." = "PD", "S.W.A.T." = "SWAT"
  s = s.toLowerCase().normalize('NFD').replace(/\p{M}/gu, '');   // accents and other marks (same rule as the Apple TV)
  s = s.replace(/&/gu, ' and ').replace(/['’`]/gu, '').replace(/[^\p{L}\p{N}]+/gu, ' ').trim();
  return { title: s, year };
}
export const movieKey = (name) => 'm|' + normTitle(name).title;
export const seriesKey = (name) => 's|' + normTitle(name).title;
export const episodeKey = (series, season, ep) => `e|${normTitle(series).title}|${Number(season) || 0}|${Number(ep) || 0}`;
const yearOf = (m) => normTitle(m.name).year || String(m.year || '').slice(0, 4);

const PULL_MS = 30e3;

class History {
  reg = store.get('histReg', {});          // episode id → key (learned when a series is opened)
  known = store.get('histKnown', {});      // key → newest entry seen (from the website or made here)
  since = store.get('histSince', 0);
  pending = new Map();                     // key → entry waiting to be sent
  #movies = new Map(); #series = new Map(); #idKey = new Map(); #rev = null; #norm = new Map();
  #applying = false; #pushT = 0; #pullT = 0; #busy = false;

  constructor() {
    lib.onHist = (id, kind) => this.changed(id, kind);
    lib.on('change', () => this.#index());
    lib.on('vod', () => this.#index());
    this.#pullT = setTimeout(() => this.pull(), 8000);
    document.addEventListener('visibilitychange', () => { if (!document.hidden) this.pull(); });
  }
  get enabled() { return !!(remote.s?.token && remote.s?.claimed && remote.s?.url); }

  // ---------------------------------------------------------------- indexes
  #index() {
    clearTimeout(this._ix);
    this._ix = setTimeout(() => {
      const mv = new Map(), se = new Map(), idk = new Map();
      for (const s of lib.sources) {
        for (const m of s._cat?.movies || []) {
          let c = this.#norm.get(m.id);
          if (!c || c.name !== m.name) this.#norm.set(m.id, c = { name: m.name, k: movieKey(m.name), y: yearOf(m) });
          const { k, y } = c;
          (mv.get(k) || mv.set(k, []).get(k)).push({ id: m.id, y });
          idk.set(m.id, { k, y, kind: 'm', title: m.name });
        }
        for (const x of s._cat?.series || []) {
          let c = this.#norm.get(x.id);
          if (!c || c.name !== x.name) this.#norm.set(x.id, c = { name: x.name, k: seriesKey(x.name) });
          const { k } = c;
          (se.get(k) || se.set(k, []).get(k)).push(x.id);
          idk.set(x.id, { k, kind: 's', title: x.name });
        }
      }
      this.#movies = mv; this.#series = se; this.#idKey = idk;
      this.#applyAll();
      this.#seedMovies();
      // titles are matched a little more loosely since 1.0.49 ("Elsbeth (US)" = "Elsbeth"): sync everything once
      if (this.enabled && !store.get('histV2', false)) { store.set('histV2', true); this.resync(); }
    }, 400);
  }

  /** Called when a series page has its episodes: learn their keys, apply what other devices did */
  episodes(series, eps) {
    let changed = false;
    for (const e of eps) {
      const k = episodeKey(series.name, e.season, e.episode);
      if (this.reg[e.id] !== k) { this.reg[e.id] = k; changed = true; }
    }
    if (changed) {
      this.#rev = null;
      const ids = Object.keys(this.reg);
      if (ids.length > 30000) for (const id of ids.slice(0, ids.length - 30000)) delete this.reg[id];
      store.set('histReg', this.reg);
    }
    this.#applying = true;
    try {
      for (const e of eps) {
        const k = this.reg[e.id], r = this.known[k];
        if (r) this.#applyTo(e.id, r, { name: e.title, logo: e.img || series.cover, group: series.name });
        else if (lib.watched[e.id] || lib.resume[e.id]) this.#queue(this.#entry(e.id, { k, kind: 'e', title: `${series.name} S${e.season} E${e.episode}` }));   // history from before syncing
      }
    } finally { this.#applying = false; }
    this.#save();
  }

  #keyOf(id) {
    if (this.reg[id]) return { k: this.reg[id], kind: 'e' };
    return this.#idKey.get(id) || null;
  }
  #idsFor(r) {
    if (r.k.startsWith('e|')) {
      if (!this.#rev) { this.#rev = new Map(); for (const [id, k] of Object.entries(this.reg)) (this.#rev.get(k) || this.#rev.set(k, []).get(k)).push(id); }
      return this.#rev.get(r.k) || [];
    }
    if (r.k.startsWith('s|')) return this.#series.get(r.k) || [];
    return (this.#movies.get(r.k) || []).filter((m) => !r.y || !m.y || m.y === r.y).map((m) => m.id);
  }

  // ---------------------------------------------------------------- local changes → website
  changed(id, kind) {
    if (this.#applying) return;
    const info = this.#keyOf(id);
    if (!info) return;                         // a channel, or an episode of a series never opened here
    const e = this.#entry(id, info);
    this.#queue(e);
    // the same title in the other playlists on this device
    this.#applying = true;
    try { for (const other of this.#idsFor(e)) if (other !== id) this.#applyTo(other, e); } finally { this.#applying = false; }
    this.#save();
  }
  #entry(id, info) {
    const t = Date.now();
    if (info.kind === 's') return { k: info.k, t, f: lib.favs.has(id) ? 1 : 0, n: lib.seriesProg[id]?.label || '', title: info.title };
    const r = lib.resume[id];
    const e = { k: info.k, t, w: lib.watched[id] || 0, p: r && !lib.watched[id] ? Math.round(r.pos) : 0, d: r ? Math.round(r.dur) : 0, title: info.title };
    if (info.kind === 'm') { e.f = lib.favs.has(id) ? 1 : 0; if (info.y) e.y = info.y; }
    return e;
  }
  #queue(e) {
    this.known[e.k] = e;
    this.pending.set(e.k, e);
    // watched / favourite: soon; resume positions while playing: at most every 20 s
    const soon = e.w || 'f' in e || e.k.startsWith('s|');
    if (!this.#pushT) this.#pushT = setTimeout(() => this.push(), soon ? 2000 : 20000);
  }
  async push() {
    this.#pushT = 0;
    if (!this.pending.size || !this.enabled) return;
    const items = [...this.pending.values()].slice(0, 500);
    try {
      const r = await fetch(remote.s.url + '/api/device/history', { method: 'POST', headers: { authorization: 'Bearer ' + remote.s.token, 'content-type': 'application/json' }, body: JSON.stringify({ items }) });
      if (!r.ok) throw new Error('HTTP ' + r.status);
      for (const e of items) if (this.pending.get(e.k) === e) this.pending.delete(e.k);
      if (this.pending.size) this.#pushT = setTimeout(() => this.push(), 1000);
    } catch { this.#pushT = setTimeout(() => this.push(), 60000); }
  }

  // ---------------------------------------------------------------- website → this device
  async pull() {
    clearTimeout(this.#pullT);
    this.#pullT = setTimeout(() => this.pull(), PULL_MS);
    if (!this.enabled || this.#busy) return;
    this.#busy = true;
    try {
      let more = true, guard = 0;
      while (more && guard++ < 50) {
        // a little overlap: entries stored in the same instant as the last pull are read again (harmless)
        const since = Math.max(0, this.since - 10e6);
        const r = await fetch(remote.s.url + '/api/device/history?since=' + since, { headers: { authorization: 'Bearer ' + remote.s.token }, cache: 'no-store' });
        if (!r.ok) break;
        const j = await r.json();
        this.#applying = true;
        try {
          for (const e of j.items || []) {
            const cur = this.known[e.k];
            if (cur && cur.t >= e.t) continue;
            this.known[e.k] = e;
            for (const id of this.#idsFor(e)) this.#applyTo(id, e);
          }
        } finally { this.#applying = false; }
        this.since = Math.max(this.since, j.next || 0);
        more = !!j.more && (j.items || []).length > 0;
      }
      this.#save();
    } catch {} finally { this.#busy = false; }
    if (this.pending.size && !this.#pushT) this.push();
  }

  /** "Sync now": read everything on the website again and apply it (newest change wins), then send what this device
   *  has that the website has never heard of. Never overwrites a newer change made on another device.
   *  Returns how many items were sent, or null when the device isn't linked to the website. */
  async resync() {
    if (!this.enabled) return null;
    for (let i = 0; i < 40 && this.#busy; i++) await new Promise((r) => setTimeout(r, 250));
    this.since = 0;
    this.known = {};
    await this.pull();
    let sent = 0;
    const offer = (id, info) => {
      if (this.known[info.k] || this.pending.has(info.k)) return;
      const e = this.#entry(id, info);
      const resume = lib.resume[id];
      if (!(e.w || e.f === 1 || e.p > 0)) return;
      e.t = e.w || (resume?.t) || e.t;
      this.#queue(e); sent++;
    };
    for (const [id, info] of this.#idKey) if (lib.watched[id] || lib.resume[id] || lib.favs.has(id)) offer(id, info);
    for (const [id, k] of Object.entries(this.reg)) if (lib.watched[id] || lib.resume[id]) offer(id, { k, kind: 'e', title: '' });
    this.#save();
    clearTimeout(this.#pushT);
    await this.push();
    return sent;
  }

  /** Makes a local item match an entry, if the entry is newer than what this device has */
  #applyTo(id, e, meta) {
    if (e.k.startsWith('s|')) {
      if (e.f === 1 && !lib.favs.has(id)) lib.favs.add(id);
      if (e.f === 0 && lib.favs.has(id)) lib.favs.delete(id);
      const sp = lib.seriesProg[id];
      if (e.n && (!sp || (sp.t || 0) < e.t)) lib.seriesProg[id] = { ep: sp?.ep ?? null, label: e.n, t: e.t };
      this._dirty = true;
      return;
    }
    const localT = Math.max(lib.watched[id] || 0, lib.resume[id]?.t || 0);
    if (localT < e.t) {
      if (e.w) { lib.watched[id] = e.w; delete lib.resume[id]; }
      else {
        delete lib.watched[id];
        if (e.p > 0 && e.d > 0) lib.resume[id] = { pos: e.p, dur: e.d, t: e.t, meta: meta || lib.resume[id]?.meta || (lib.byId.get(id) ? undefined : { name: e.title }) };
        else delete lib.resume[id];
      }
    }
    if (e.f === 1 && !lib.favs.has(id)) lib.favs.add(id);
    if (e.f === 0 && lib.favs.has(id)) lib.favs.delete(id);
    this._dirty = true;
  }
  #applyAll() {
    this.#applying = true;
    try { for (const e of Object.values(this.known)) for (const id of this.#idsFor(e)) this.#applyTo(id, e); }
    finally { this.#applying = false; }
    this.#save();
  }
  /** First time: send this device's movie history (episodes follow when their series is opened) */
  #seedMovies() {
    if (store.get('histSeeded', false) || !this.enabled) return;
    for (const id of new Set([...Object.keys(lib.watched), ...Object.keys(lib.resume), ...lib.favs])) {
      const info = this.#idKey.get(id);
      if (info && !this.known[info.k]) this.#queue(this.#entry(id, info));
    }
    store.set('histSeeded', true);
  }
  #save() {
    store.set('histKnown', this.known);
    store.set('histSince', this.since);
    if (this._dirty) {
      this._dirty = false;
      store.set('watched', lib.watched); store.set('resume', lib.resume);
      store.set('favs', [...lib.favs]); store.set('seriesProg', lib.seriesProg);
      lib.emit('watched'); lib.emit('favs');
    }
  }
}

export const hist = new History();
