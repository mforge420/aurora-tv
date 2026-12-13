// Built-in WireGuard VPN (Android app only). The app keeps the config itself; the page only
// says which playlists use the VPN (by their hosts) and shows the status.
import { Emitter } from './util.js';
import { isNative, nativeApi, onNative } from './native.js';
import { lib } from './library.js';

const hostOf = (u) => {
  if (!u) return '';
  try { return new URL(/^[a-z]+:\/\//i.test(u) ? u : 'http://' + u).hostname.toLowerCase(); } catch { return ''; }
};

class Vpn extends Emitter {
  available = isNative && typeof nativeApi?.vpnStatus === 'function';
  status = { configured: false, state: 'off' };
  #last = null;

  constructor() {
    super();
    if (!this.available) return;
    this.refresh();
    onNative((type, data) => {
      if (type !== 'vpn') return;
      try { this.status = JSON.parse(data); } catch { return; }
      this.emit('status', this.status);
    });
    lib.on('change', () => this.sync());
  }

  refresh() {
    if (this.available) try { this.status = JSON.parse(nativeApi.vpnStatus()); } catch {}
    return this.status;
  }

  uses(src) { return !!src?.vpn; }
  set(src, on) {
    if (on) src.vpn = true; else delete src.vpn;
    lib.saveSources();
    this.sync();
  }

  /** Tells the app which hosts belong to playlists that use the VPN. */
  sync() {
    if (!this.available) return;
    const hosts = new Set();
    for (const s of lib.sources) if (s.vpn) for (const u of [s.server, s.url, s.epgUrl]) { const h = hostOf(u); if (h) hosts.add(h); }
    const j = JSON.stringify([...hosts].sort());
    if (j === this.#last) return;
    this.#last = j;
    try { nativeApi.vpnSetHosts(j); } catch {}
  }

  allow() { try { nativeApi.vpnAllow(); } catch {} }
  reconnect() { try { nativeApi.vpnReconnect(); } catch {} }
  clear() { try { nativeApi.vpnClear(); } catch {} }
}

export const vpn = new Vpn();
