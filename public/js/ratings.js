// IMDb / Rotten Tomatoes / Metacritic / Letterboxd scores, looked up through the Lumora website
// (its OMDb + MDBList keys) when a title's page is opened, and remembered on this TV.
import { store } from './util.js';
import { remote } from './remote.js';

const KEY = 'extRatings', MAX = 3000, FRESH = 3 * 86400e3; // the website caches for a month, so re-asking is free
let cache = store.get(KEY, {});
let off = 0; // time the website last said "no keys set"

export const ratings = {
  get(id) { return cache[id] || null; },
  /** Best score out of 10 for sorting/badges: IMDb when known, else the provider's (placeholders ignored) */
  score(m) { return cache[m.id]?.imdb ?? (realRating(m.rating) ? realRating(m.rating) * 2 : 0); },
  async load(m, type) {
    const c = cache[m.id];
    if (c && Date.now() - c.at < FRESH) return c;
    if (!remote.enabled || !remote.s?.claimed || Date.now() - off < 3600e3) return c;
    const q = new URLSearchParams({ t: m.name, type });
    if (/^(19|20)\d\d$/.test(String(m.year || ''))) q.set('y', m.year);
    try {
      const r = await fetch(`${remote.portal}/api/device/ratings?${q}`, { headers: { authorization: 'Bearer ' + remote.s.token } });
      if (!r.ok) return c;
      const j = await r.json();
      if (j.configured === false) { off = Date.now(); return c; }
      if (j.error && !j.found) return c;
      const n = (v) => (typeof v === 'number' && v > 0 ? v : null);
      const out = { imdb: n(j.imdb), rt: n(j.rt), rta: n(j.rta), mc: n(j.mc), lb: n(j.lb), at: Date.now() };
      cache[m.id] = out;
      const ids = Object.keys(cache);
      if (ids.length > MAX) { ids.sort((a, b) => cache[a].at - cache[b].at); for (const id of ids.slice(0, ids.length - MAX)) delete cache[id]; }
      store.set(KEY, cache);
      return out;
    } catch { return c; }
  },
};

/** Provider rating (0–5) without the placeholder "5 of 5" many panels use for "no rating" */
export const realRating = (r) => (r > 0 && r < 5 ? +r : 0);

/** The ratings row for a detail page; fills itself in when the scores arrive */
export function ratingsRow(h, m, type) {
  const el = h('div.ext-ratings');
  const fill = (r) => {
    if (!r) return;
    const parts = [];
    if (r.imdb != null) parts.push(`<span class="xr"><b class="imdb">IMDb</b>${r.imdb.toFixed(1)}</span>`);
    if (r.rt != null) parts.push(`<span class="xr">${r.rt >= 60 ? '🍅' : '🟢'} ${Math.round(r.rt)}%<em>${r.rt >= 60 ? 'Fresh' : 'Rotten'}</em></span>`);
    if (r.rta != null) parts.push(`<span class="xr">🍿 ${Math.round(r.rta)}%<em>Audience</em></span>`);
    if (r.mc != null) parts.push(`<span class="xr"><b class="mc ${r.mc >= 61 ? 'good' : r.mc >= 40 ? 'mid' : 'bad'}">${Math.round(r.mc)}</b><em>Metacritic</em></span>`);
    if (r.lb != null) parts.push(`<span class="xr"><em>Letterboxd</em>${r.lb.toFixed(1)}<em>/ 5</em></span>`);
    el.innerHTML = parts.join('');
    el.hidden = !parts.length;
  };
  el.hidden = true;
  fill(ratings.get(m.id));
  ratings.load(m, type).then((r) => { fill(r); el.dispatchEvent(new CustomEvent('ratings', { bubbles: true, detail: r })); });
  return el;
}
