import { store, Emitter } from './util.js';

const DEFAULTS = {
  theme: 'azure',            // azure (bright blue) | midnight (dark, uses accent)
  accent: 'aurora',          // aurora | ocean | sunset | emerald | rose | mono
  clock24: true,
  proxyMode: 'auto',         // auto | always | never
  xtreamFormat: 'm3u8',      // m3u8 | ts
  previewAutoplay: false,     // false: scrolling keeps the current video, OK previews, OK again = fullscreen
  previewMuted: false,
  showChannelNumbers: true,
  epgTimeShift: 0,           // hours
  guideHours: 2.5,           // visible hours in guide
  epgAutoRefreshHours: 12,
  playlistAutoRefreshHours: 24,
  lowLatency: false,
  bufferSeconds: 30,
  userAgent: '',
  lastView: 'live',
  parentalPin: '',
  lockedGroups: [],
  hiddenGroups: [],
  vodLang: '',          // (before 1.0.50) show movies & series only in this language
  vodLangPick: 'playlist', // 'playlist' = the languages chosen for each playlist on the website, 'all', or one language
  startOnLastChannel: false,
  autoplayNextEpisode: true,
  liveScores: true,
};

class Settings extends Emitter {
  constructor() {
    super();
    this.v = { ...DEFAULTS, ...store.get('settings', {}) };
    // v2: preview now starts on OK instead of while scrolling (old installs saved `true`)
    if ((this.v.settingsVersion || 1) < 2) { this.v.previewAutoplay = false; this.v.settingsVersion = 2; store.set('settings', this.v); }
    // v3: one active playlist at a time (previously all playlists were merged)
    if (this.v.settingsVersion < 3) { this.v.activeSource = ''; this.v.settingsVersion = 3; store.set('settings', this.v); }
  }
  get(k) { return this.v[k]; }
  set(k, val) {
    this.v[k] = val;
    store.set('settings', this.v);
    this.emit('change', k, val);
    this.emit('change:' + k, val);
  }
  all() { return { ...this.v }; }
  replace(obj) { this.v = { ...DEFAULTS, ...obj }; store.set('settings', this.v); this.emit('change', '*'); }
}
export const settings = new Settings();
