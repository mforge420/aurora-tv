import { h, esc, store } from '../util.js';
import { lib } from '../library.js';
import { settings } from '../settings.js';
import { icon, toast, confirmDialog, choose, pinDialog, modal } from '../ui.js';
import { addSourceDialog } from './addsource.js';
import { nav } from '../nav.js';
import { isNative, nativeApi } from '../native.js';
import { currentVersion, manualCheck } from '../updater.js';
import { remote } from '../remote.js';
import { vpn } from '../vpn.js';
import { hist } from '../hist.js';
import { onNative } from '../native.js';

const SECTIONS = [
  ['playlists', 'Playlists', 'list'], ['remote', 'Remote management', 'server'], ...(vpn.available ? [['vpn', 'VPN', 'shield']] : []), ['appearance', 'Appearance', 'sparkle'], ['player', 'Playback', 'play'],
  ['guide', 'TV Guide', 'guide'], ['groups', 'Groups & parental', 'lock'], ['backup', 'Backup', 'upload'], ['about', 'About', 'info'],
];
const ACCENTS = [['aurora', 'Aurora'], ['ocean', 'Ocean'], ['emerald', 'Emerald'], ['sunset', 'Sunset'], ['rose', 'Rose'], ['mono', 'Mono']];

export default function settingsView(root, { go }) {
  let sec = 'playlists';
  const side = h('nav.set-nav', { 'data-navgroup': '' });
  const content = h('div.set-content', { 'data-navgroup': '' });
  root.append(h('div.settings-layout', h('div.set-side', h('h1', 'Settings'), side), content));

  // Section buttons are created once and only their state changes: replacing them
  // while one had focus dropped the focus, and the next key press went to the side menu.
  side.replaceChildren(...SECTIONS.map(([k, l, ic]) => h('button.set-tab', { dataset: { sec: k }, onclick: () => { if (sec !== k) { sec = k; draw(); } nav.focusFirst(content); }, onfocus: () => { if (sec !== k) { sec = k; draw(); } }, html: icon(ic) + `<span>${l}</span>` })));
  function drawNav() {
    for (const b of side.children) b.classList.toggle('active', b.dataset.sec === sec);
  }
  function draw() {
    drawNav();
    // keep focus on the same control when the content re-renders (e.g. after a toggle)
    const ae = document.activeElement;
    const idx = content.contains(ae) ? [...content.querySelectorAll('button,input,select,label.btn')].indexOf(ae) : -1;
    content.replaceChildren(...(SECTION_RENDER[sec]?.() || []).filter(Boolean));
    if (idx > -1) {
      const all = content.querySelectorAll('button,input,select,label.btn');
      (all[Math.min(idx, all.length - 1)] || side.querySelector('.active'))?.focus({ preventScroll: true });
    }
  }

  // ---------- helpers ----------
  const row = (title, desc, control) => h('div.set-row', h('div.set-text', h('b', title), desc && h('small.muted', desc)), control);
  const toggle = (k, onChange) => {
    const b = h('button.switch' + (settings.get(k) ? '.on' : ''), { role: 'switch', 'aria-checked': String(!!settings.get(k)), onclick: () => { settings.set(k, !settings.get(k)); b.classList.toggle('on', settings.get(k)); b.setAttribute('aria-checked', String(settings.get(k))); onChange?.(); } }, h('i'));
    return b;
  };
  const select = (k, options, onChange) => {
    const label = () => options.find((o) => o[0] === settings.get(k))?.[1] ?? settings.get(k);
    const b = h('button.select', { onclick: async () => { const c = await choose('', options.map(([id, l]) => ({ id, label: l, active: id === settings.get(k) }))); if (c) { settings.set(k, c.id); b.firstChild.textContent = label(); onChange?.(); } } }, h('span', label()), h('span', { html: icon('fwd') }));
    return b;
  };
  const ago = (t) => { if (!t) return 'never'; const m = Math.round((Date.now() - t) / 60000); return m < 1 ? 'just now' : m < 60 ? `${m} min ago` : m < 1440 ? `${Math.round(m / 60)} h ago` : `${Math.round(m / 1440)} d ago`; };

  const SECTION_RENDER = {
    playlists: () => [
      h('div.sec-head', h('h2', 'Playlists'), h('button.btn.primary', { onclick: async () => { if (await addSourceDialog()) draw(); }, html: icon('plus') + '<span>Add playlist</span>' })),
      ...(lib.sources.length ? lib.sources.map((s) => {
        const c = s.counts || { live: 0, movies: 0, series: 0 };
        const exp = s.account?.exp ? new Date(s.account.exp).toLocaleDateString() : null;
        return h('div.source-card',
          h('div.src-icon', { html: icon(s.type === 'xtream' ? 'server' : s.local ? 'upload' : 'link') }),
          h('div.src-main',
            h('b', s.name), h('small.muted', s.type === 'xtream' ? `Xtream · ${s.server}` : s.local ? 'Local file' : s.url),
            h('div.src-stats', h('span', `${c.live.toLocaleString()} channels`), h('span', `${c.movies.toLocaleString()} movies`), h('span', `${c.series.toLocaleString()} series`),
              h('span', `${lib.maxStreams(s)} screen${lib.maxStreams(s) > 1 ? 's' : ''} at once`),
              h('span', `Updated ${ago(s.updated)}`), exp && h('span', `Expires ${exp}`), s.remoteId && h('span.managed', 'Managed online'), vpn.uses(s) && h('span.managed', 'VPN'), s.remoteId && (s.hidden?.live?.length || s.hidden?.movies?.length || s.hidden?.series?.length) && h('span', `${(s.hidden.live?.length || 0) + (s.hidden.movies?.length || 0) + (s.hidden.series?.length || 0)} categories hidden online`)),
            h('div.src-stats', h('span', s.epgUrl ? `Guide: ${s.epgCount ? s.epgCount.toLocaleString() + ' channels · ' : ''}${ago(s.epgUpdated)}` : 'No guide URL'), s.epgError && h('span.err', 'Guide error: ' + s.epgError))),
          h('div.src-actions',
            lib.sources.length > 1 && (lib.activeId() === s.id
              ? h('span.active-pill', { html: icon('check') + 'Active' })
              : h('button.btn.ghost.sm-use', { onclick: () => { lib.setActive(s.id); draw(); toast(`Now watching: ${s.name}`, { icon: 'check', type: 'ok' }); }, html: icon('play') + '<span>Use this playlist</span>' })),
            !s.local && h('button.icon-btn', { title: 'Refresh playlist', onclick: async (e) => { const b = e.currentTarget; b.classList.add('spin'); try { await lib.refreshSource(s); lib.rebuild(); toast('Playlist refreshed', { type: 'ok', icon: 'check' }); } catch (er) { toast(er.message, { type: 'error' }); } b.classList.remove('spin'); draw(); }, html: icon('refresh') }),
            !s.remoteId && h('button.icon-btn', { title: 'Edit guide URL', onclick: () => editEpg(s), html: icon('guide') }),
            h('button.icon-btn', { title: 'Screens allowed at once', onclick: async () => {
              const prov = Number(s.account?.maxConn) || 0;
              const c = await choose('Streams allowed at once', [1, 2, 3, 4, 5].map((n) => ({ id: n, label: `${n} screen${n > 1 ? 's' : ''}`, hint: n === prov ? 'Your provider\'s limit' : '', active: n === lib.maxStreams(s) })));
              if (c) { s.maxConn = c.id; lib.saveSources(); draw(); }
            }, html: icon('grid') }),
            !s.remoteId && h('button.icon-btn.danger', { title: 'Remove', onclick: async () => { if (await confirmDialog('Remove playlist?', `“${s.name}” and its guide data will be removed from this device.`, { ok: 'Remove', danger: true })) { await lib.removeSource(s.id); draw(); } }, html: icon('trash') })));
      }) : [h('div.empty-state', { html: `${icon('list')}<span>No playlists yet</span>` })]),
      row('Refresh everything', 'Reload all playlists and guide data now', h('button.btn.ghost', { onclick: async (e) => { const b = e.currentTarget; b.disabled = true; b.lastChild.textContent = 'Refreshing…'; await lib.refreshAll(); b.disabled = false; draw(); toast('All sources refreshed', { type: 'ok', icon: 'check' }); }, html: icon('refresh') + '<span>Refresh</span>' })),
      row('Auto-refresh playlists', null, select('playlistAutoRefreshHours', [[0, 'Never'], [6, 'Every 6 hours'], [12, 'Every 12 hours'], [24, 'Daily'], [72, 'Every 3 days']])),
    ],
    remote: () => {
      const st = remote.status;
      const head = h('div.sec-head', h('h2', 'Remote management'));
      const intro = h('p.muted', 'Let someone manage this TV from the Lumora web portal (add or change playlists, refresh, update) from anywhere.');
      if (!remote.enabled) {
        const url = h('input.text', { value: remote.portal, placeholder: 'https://your-portal.workers.dev', 'data-enter': 'nav' });
        const msg = h('p.form-status');
        if (st.note) { msg.className = 'form-status error'; msg.textContent = st.note; }
        return [head, intro,
          row('Portal address', 'Given to you by whoever manages your TVs', url),
          row('Turn on', 'Shows a pairing code to enter on the portal', h('button.btn.primary', { onclick: async (e) => {
            const b = e.currentTarget; b.disabled = true; msg.className = 'form-status'; msg.textContent = 'Connecting…';
            try { await remote.enable(url.value); draw(); } catch (er) { msg.className = 'form-status error'; msg.textContent = er.message; b.disabled = false; }
          }, html: icon('link') + '<span>Turn on</span>' })), msg];
      }
      if (st.state === 'paired' || remote.s?.claimed) {
        return [head,
          h('div.remote-paired', h('span.remote-ok', { html: icon('check') }), h('div', h('b', `Managed as “${st.name || remote.s?.name || 'TV'}”`), h('small.muted', `Portal: ${remote.portal}${st.lastSync ? ' · last checked in ' + new Date(st.lastSync).toLocaleTimeString([], { hour: '2-digit', minute: '2-digit' }) : ''}`))),
          st.error ? h('p.form-status.error', `Can't reach the portal right now: ${st.error}`) : null,
          h('p.muted.small', 'Playlists added from the portal appear here automatically. Changes arrive within about 30 seconds.'),
          row('Turn off', 'Stop remote management. Your playlists stay on this TV.', h('button.btn.ghost', { onclick: async () => { if (await confirmDialog('Turn off remote management?', 'Playlists stay on this TV, but the portal can no longer change them.', { ok: 'Turn off', danger: true })) { remote.disable(); draw(); } }, html: icon('x') + '<span>Turn off</span>' }))];
      }
      return [head,
        h('div.remote-code', h('small.muted', 'Pairing code'), h('div.code', st.code || '······'),
          h('p', 'On your phone or computer, open ', h('b', remote.portal.replace(/^https?:\/\//, '')), ', choose ', h('b', 'Add a TV'), ' and enter this code.'),
          h('small.muted', 'The code changes every 15 minutes. This screen updates by itself once paired.')),
        st.error ? h('p.form-status.error', st.error) : null,
        row('Not now', 'You can turn this on again anytime', h('button.btn.ghost', { onclick: () => { remote.disable(); draw(); }, html: icon('x') + '<span>Cancel pairing</span>' }))];
    },
    vpn: () => {
      const st = vpn.refresh();
      const bytes = (n) => n >= 1073741824 ? (n / 1073741824).toFixed(1) + ' GB' : n >= 1048576 ? (n / 1048576).toFixed(0) + ' MB' : Math.round((n || 0) / 1024) + ' KB';
      const used = lib.sources.filter((s) => vpn.uses(s));
      let line, action = null;
      if (!st.configured) line = 'No VPN config yet. Add your WireGuard config from your phone to start.';
      else if (st.state === 'on') {
        const hs = st.handshake ? Math.round((Date.now() - st.handshake) / 1000) : null;
        line = `Connected to ${st.endpoint || 'the VPN'}` + (hs != null ? ` · last contact ${hs < 120 ? hs + ' s' : Math.round(hs / 60) + ' min'} ago` : ' · waiting for the server to answer') + ` · ↓ ${bytes(st.rx)} ↑ ${bytes(st.tx)}`;
      } else if (st.state === 'connecting') line = 'Connecting…';
      else if (st.state === 'permission') { line = 'Android needs your permission to start the VPN.'; action = h('button.btn.primary', { onclick: () => vpn.allow(), html: icon('check') + '<span>Allow VPN</span>' }); }
      else if (st.state === 'error') { line = 'VPN problem: ' + (st.error || 'it could not connect'); action = h('button.btn.primary', { onclick: () => vpn.reconnect(), html: icon('refresh') + '<span>Try again</span>' }); }
      else line = used.length ? 'Off' : 'Not in use. Turn on “Use VPN” for a playlist below.';
      return [
        h('h2', 'VPN (WireGuard)'),
        h('p.muted', 'Send chosen playlists through your WireGuard VPN, for example when your internet provider blocks or slows them. Only Lumora uses this VPN: other apps on this device are not affected, and playlists without “Use VPN” connect normally.'),
        h('div.remote-paired', h('span.remote-ok', { html: icon(st.state === 'on' ? 'check' : 'shield') }), h('div', h('b', st.configured ? `WireGuard · ${st.endpoint || 'config saved'}` : 'Not set up'), h('small.muted', line))),
        action && row('', null, action),
        row(st.configured ? 'Replace VPN config' : 'Add VPN config', 'Send the WireGuard .conf file from your VPN provider using your phone', h('button.btn' + (st.configured ? '.ghost' : '.primary'), { onclick: phoneConfig, html: icon('link') + '<span>From phone</span>' })),
        h('h3', 'Use VPN for'),
        ...(lib.sources.length ? lib.sources.map((s) => row(s.name, s.type === 'xtream' ? s.server : (s.local ? 'Local file' : s.url),
          (() => { const b = h('button.switch' + (vpn.uses(s) ? '.on' : ''), { role: 'switch', 'aria-checked': String(vpn.uses(s)), onclick: () => {
            const on = !vpn.uses(s); vpn.set(s, on); b.classList.toggle('on', on); b.setAttribute('aria-checked', String(on));
            if (on && !vpn.status.configured) toast('Add your VPN config first: this playlist will use the VPN once it is set up', { icon: 'shield' });
          } }, h('i')); return b; })())) : [h('p.muted', 'No playlists yet')]),
        st.configured && h('h3', 'Manage'),
        st.configured && row('Reconnect', 'Restart the VPN connection', h('button.btn.ghost', { onclick: () => { vpn.reconnect(); toast('Reconnecting…', { icon: 'refresh' }); }, html: icon('refresh') + '<span>Reconnect</span>' })),
        st.configured && row('Remove VPN config', 'Deletes the WireGuard config from this device', h('button.btn.danger', { onclick: async () => { if (await confirmDialog('Remove the VPN config?', 'Playlists marked “Use VPN” will connect normally until you add a config again.', { ok: 'Remove', danger: true })) { vpn.clear(); setTimeout(draw, 300); } }, html: icon('trash') + '<span>Remove</span>' })),
      ];
    },
    appearance: () => [
      h('h2', 'Appearance'),
      row('Theme', 'Azure is bright blue; Midnight is dark with your choice of accent', h('div.theme-pick', [['azure', 'Azure'], ['midnight', 'Midnight']].map(([k, l]) => h('button.btn' + (settings.get('theme') === k ? '.primary' : '.ghost'), { dataset: { theme: k }, onclick: () => { settings.set('theme', k); draw(); } }, h('i.theme-dot'), h('span', l))))),
      settings.get('theme') === 'azure' ? null : row('Accent', 'Colour used for focus and highlights', h('div.swatches', ACCENTS.map(([k, l]) => h('button.swatch' + (settings.get('accent') === k ? '.on' : ''), { title: l, dataset: { accent: k }, onclick: () => { settings.set('accent', k); draw(); } })))),
      row('24-hour clock', null, toggle('clock24')),
      row('Show channel numbers', null, toggle('showChannelNumbers')),
    ],
    player: () => [
      h('h2', 'Playback'),
      row('Clear recently watched', lib.recents.length ? `${lib.recents.length} channel${lib.recents.length === 1 ? '' : 's'} in the list` : 'The list is empty', h('button.btn.ghost', { disabled: !lib.recents.length, onclick: async () => { if (await confirmDialog('Clear recently watched?', 'Removes every channel from the recently watched list. Favorites are not affected.', { ok: 'Clear' })) { lib.clearRecents(); draw(); toast('Recently watched cleared', { icon: 'check' }); } }, html: icon('trash') + '<span>Clear</span>' })),
      row('Preview while scrolling', 'Off: the current channel keeps playing while you browse; OK previews, OK again goes fullscreen', toggle('previewAutoplay')),
      row('Mute previews', null, toggle('previewMuted')),
      row('Resume last channel on start', null, toggle('startOnLastChannel')),
      row('Auto-play next episode', null, toggle('autoplayNextEpisode')),
      row('Movie & series language', 'Which movies and series show (in search, lists and categories). Choose the languages for each playlist on the Lumora website, or override it on this TV. Titles without a language label always show.', select('vodLangPick', [['playlist', 'Use playlist setting (website)'], ['all', 'All languages'], ...(lib.vodLangs || []).filter(([l]) => l !== settings.get('vodLangPick')).concat(!['playlist', 'all'].includes(settings.get('vodLangPick')) ? [[settings.get('vodLangPick'), 0]] : []).sort((a, b) => b[1] - a[1]).map(([l, n]) => [l, n ? `${l} only · ${n.toLocaleString()} titles` : `${l} only`])], () => lib.rebuildVod())),
      row('Sync watch history now', 'Watched episodes, resume points and favourites are shared with your other TVs automatically. Use this if something is missing: it reads everything again and sends what only this TV has.', h('button.btn.ghost', { onclick: async (e) => {
        const b = e.currentTarget; b.disabled = true; b.lastChild.textContent = 'Syncing…';
        const n = await hist.resync();
        b.disabled = false; b.lastChild.textContent = 'Sync now';
        if (n === null) toast('Link this TV to the Lumora website first (Settings → Remote)', { type: 'error' });
        else toast(n ? `Synced · sent ${n} item${n === 1 ? '' : 's'} from this TV` : 'Synced · everything was already up to date', { type: 'ok', icon: 'check' });
      }, html: icon('refresh') + '<span>Sync now</span>' })),
      row('Xtream live format', 'HLS works everywhere; MPEG-TS often starts faster', select('xtreamFormat', [['m3u8', 'HLS (.m3u8)'], ['ts', 'MPEG-TS (.ts)']], () => lib.rebuild())),
      row('Low-latency mode', 'Stay closer to the live edge (may rebuffer more)', toggle('lowLatency')),
      row('Buffer size', null, select('bufferSeconds', [[10, '10 seconds'], [30, '30 seconds'], [60, '60 seconds'], [120, '2 minutes']])),
      row('Network proxy', 'Routes requests through the Aurora server to bypass CORS and set custom User-Agents', select('proxyMode', [['auto', 'Automatic'], ['always', 'Always'], ['never', 'Never']])),
      row('User-Agent', 'Some providers require a specific player identity', (() => { const i = h('input.text', { value: settings.get('userAgent'), placeholder: 'Default', 'data-enter': 'nav', onchange: () => settings.set('userAgent', i.value.trim()) }); return i; })()),
    ],
    guide: () => [
      h('h2', 'TV Guide'),
      row('Update guide now', lib.epgLoading ? 'Updating…' : `${Object.keys(lib.epg.progs).length.toLocaleString()} channels with programme data · ${lib.epgIndex.size.toLocaleString()} matched`, h('button.btn.ghost', { onclick: async (e) => { const b = e.currentTarget; b.disabled = true; await lib.refreshEpg(true, (p) => { b.lastChild.textContent = `${(p.loaded / 1048576).toFixed(1)} MB · ${p.count.toLocaleString()}`; }); draw(); toast('Guide updated', { type: 'ok', icon: 'check' }); }, html: icon('refresh') + '<span>Update</span>' })),
      row('Live scores', 'Show scores in Sports and in the channel banner. Turn off to avoid spoilers.', toggle('liveScores')),
      row('Auto-update guide', null, select('epgAutoRefreshHours', [[6, 'Every 6 hours'], [12, 'Every 12 hours'], [24, 'Daily']])),
      row('Time shift', 'Correct providers whose guide is off by some hours', select('epgTimeShift', [-5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5].map((n) => [n, (n > 0 ? '+' : '') + n + ' h']), () => lib.emit('epg'))),
      row('Visible hours', 'How much time the guide grid shows at once', select('guideHours', [[1.5, '1.5 hours'], [2, '2 hours'], [2.5, '2.5 hours'], [3, '3 hours'], [4, '4 hours']])),
    ],
    groups: () => {
      const hidden = new Set(settings.get('hiddenGroups'));
      const locked = new Set(settings.get('lockedGroups'));
      const pin = settings.get('parentalPin');
      const groups = lib.allLiveGroups || [];
      return [
        h('h2', 'Groups & parental control'),
        row('Parental PIN', pin ? 'PIN is set — locked groups require it' : 'Set a 4-digit PIN to lock groups', h('button.btn.ghost', { onclick: async () => {
          if (pin) { const p = await pinDialog('Current PIN'); if (p !== pin) return p && toast('Wrong PIN', { type: 'error' }); settings.set('parentalPin', ''); toast('PIN removed'); }
          else { const p = await pinDialog('New PIN'); if (!p) return; const p2 = await pinDialog('Confirm PIN'); if (p !== p2) return toast('PINs did not match', { type: 'error' }); settings.set('parentalPin', p); toast('PIN set', { type: 'ok', icon: 'lock' }); }
          draw();
        }, html: icon('lock') + `<span>${pin ? 'Remove PIN' : 'Set PIN'}</span>` })),
        h('p.muted.small', `${groups.length} live groups · ${hidden.size} hidden${pin ? ` · ${locked.size} locked` : ''}`),
        h('div.group-table', groups.map((g) => h('div.group-row',
          h('span.gname', g),
          h('button.icon-btn' + (hidden.has(g) ? '.off' : ''), { title: hidden.has(g) ? 'Show' : 'Hide', onclick: () => { hidden.has(g) ? hidden.delete(g) : hidden.add(g); settings.set('hiddenGroups', [...hidden]); lib.rebuild(); draw(); }, html: icon(hidden.has(g) ? 'eyeoff' : 'eye') }),
          pin && h('button.icon-btn' + (locked.has(g) ? '.on' : ''), { title: locked.has(g) ? 'Unlock' : 'Lock', onclick: async () => { if (locked.has(g)) { const p = await pinDialog(); if (p !== pin) return; locked.delete(g); } else locked.add(g); settings.set('lockedGroups', [...locked]); draw(); }, html: icon('lock') }))))];
    },
    backup: () => [
      h('h2', 'Backup & restore'),
      h('p.muted', 'Export your playlists, favourites and settings to move them to another device.'),
      row('Export', 'Download a backup file (contains your provider credentials)', h('button.btn.ghost', { onclick: exportBackup, html: icon('upload') + '<span>Export</span>' })),
      row('Import', 'Restore from a backup file', h('label.btn.ghost', { html: icon('refresh') + '<span>Import</span>' }, h('input', { type: 'file', accept: '.json', hidden: true, onchange: (e) => importBackup(e.target.files[0]) }))),
      row('Reset app', 'Remove all playlists and settings from this device', h('button.btn.danger', { onclick: async () => { if (await confirmDialog('Reset Lumora TV?', 'Everything stored on this device will be erased.', { ok: 'Erase', danger: true })) { localStorage.clear(); indexedDB.deleteDatabase('aurora-tv'); location.reload(); } }, html: icon('trash') + '<span>Reset</span>' })),
    ],
    about: () => [
      isNative && row('App version', `Lumora TV ${currentVersion().name}`, h('button.btn.primary', { onclick: manualCheck, html: icon('refresh') + '<span>Check for updates</span>' })),
      h('div.about', h('img', { src: '/icons/icon.svg', alt: '' }), h('h2', 'Lumora TV'), h('p.muted', 'A fast, remote-friendly IPTV player for M3U and Xtream Codes playlists with XMLTV guide, catch-up and multi-view.'),
        h('div.kbd-help', h('h3', 'Shortcuts'),
          ...[['▲ ▼ / PgUp PgDn', 'Change channel (fullscreen)'], ['◀', 'Channel list (fullscreen)'], ['▶ / Menu', 'Player options'], ['0–9', 'Jump to channel number'], ['G', 'TV guide'], ['/', 'Search'], ['M', 'Mute'], ['F', 'Fullscreen window'], ['I', 'Info'], ['Esc / Back', 'Back']].map(([k, d]) => h('div', h('kbd', k), h('span', d)))),
        h('p.muted.small', 'Lumora TV does not provide any content. Only use playlists you are entitled to.')),
    ],
  };

  // QR code to a page on this TV where the phone sends the WireGuard config (straight to the app, not to the page)
  async function phoneConfig() {
    let info;
    try { info = JSON.parse(nativeApi.remoteStart()); } catch { info = { error: 'Not available' }; }
    if (info.error) return toast(info.error, { type: 'error' });
    const link = `${info.url}vpn?pin=${info.pin}`;
    const qrBox = h('div.qr');
    const startedAt = vpn.status.configuredAt || 0;
    const m = modal([h('h2', 'Send your VPN config'),
      h('div.phone-grid', qrBox, h('div.phone-steps',
        h('ol', h('li', 'Connect your phone to the same Wi-Fi as this TV'), h('li', 'Scan the code with your camera'), h('li', 'Choose the WireGuard .conf file (or paste it) and tap ', h('b', 'Send to TV'))),
        h('p.muted.small', 'Or open ', h('b.mono', info.url + 'vpn'), ' and enter code'),
        h('div.phone-pin', info.pin))),
      h('div.row.end', h('button.btn.ghost', { onclick: () => m.close() }, 'Close'))], { onClose: () => { off(); try { nativeApi.remoteStop(); } catch {} } });
    const off = onNative((type, data) => {
      if (type !== 'vpn') return;
      let d; try { d = JSON.parse(data); } catch { return; }
      if (d.configured && (d.configuredAt || 0) > startedAt) { m.close(); toast('VPN config received', { type: 'ok', icon: 'shield' }); draw(); }
    });
    try {
      if (!window.qrcode) await new Promise((res, rej) => { const sc = document.createElement('script'); sc.src = '/vendor/qrcode.js'; sc.onload = res; sc.onerror = rej; document.head.append(sc); });
      const qr = window.qrcode(0, 'M'); qr.addData(link); qr.make();
      qrBox.innerHTML = qr.createSvgTag({ cellSize: 6, margin: 2, scalable: true });
    } catch { qrBox.textContent = info.url + 'vpn'; }
  }

  function editEpg(s) {
    const i = h('input.text', { value: s.epgUrl || '', placeholder: 'https://…/epg.xml.gz', 'data-enter': 'nav' });
    const m = modal([h('h2', 'Guide (XMLTV) URL'), h('p.muted', s.name), i, h('div.row.end', h('button.btn.ghost', { onclick: () => m.close() }, 'Cancel'), h('button.btn.primary', { onclick: async () => { s.epgUrl = i.value.trim(); s.epgUpdated = 0; lib.saveSources(); m.close(); toast('Updating guide…', { icon: 'guide' }); await lib.refreshEpg(true); draw(); } }, 'Save'))], { className: 'small' });
  }
  function exportBackup() {
    const data = { app: 'aurora-tv', v: 1, at: Date.now(), settings: settings.all(), sources: lib.sources.map(({ _cat, ...s }) => s), favs: [...lib.favs], recents: lib.recents, resume: lib.resume };
    const fname = `aurora-backup-${new Date().toISOString().slice(0, 10)}.json`;
    if (isNative) { const where = nativeApi.saveFile(fname, JSON.stringify(data, null, 1)); toast(where ? 'Saved to ' + where : 'Could not save backup', { type: where ? 'ok' : 'error' }); return; }
    const a = h('a', { href: URL.createObjectURL(new Blob([JSON.stringify(data, null, 1)], { type: 'application/json' })), download: fname });
    document.body.append(a); a.click(); a.remove();
  }
  async function importBackup(f) {
    if (!f) return;
    try {
      const d = JSON.parse(await f.text());
      if (d.app !== 'aurora-tv') throw new Error('Not an Lumora TV backup');
      settings.replace(d.settings || {});
      store.set('favs', d.favs || []); store.set('recents', d.recents || []); store.set('resume', d.resume || {});
      store.set('sources', (d.sources || []).map((s) => ({ ...s, updated: 0, epgUpdated: 0 })));
      toast('Backup restored — reloading…', { type: 'ok' });
      setTimeout(() => location.reload(), 900);
    } catch (e) { toast(e.message, { type: 'error' }); }
  }

  // Left from the settings content goes back to the settings sections, not the side menu;
  // Up/Down never leave the content.
  content.__keys = (k) => {
    const ae = document.activeElement;
    if (k === 'left' && !nav.find(ae, 'left', content)) { side.querySelector('.active')?.focus(); return true; }
    if ((k === 'up' || k === 'down') && !nav.find(ae, k, content)) {
      if (k === 'up') content.scrollTo({ top: 0, behavior: 'smooth' });
      return true;
    }
    return false;
  };
  side.__keys = (k) => {
    const ae = document.activeElement;
    if (k === 'right') { nav.focusFirst(content); return true; }
    if ((k === 'up' || k === 'down') && !nav.find(ae, k, side)) return true;
    return false;
  };

  draw();
  const off = lib.on('change', () => { if (sec === 'playlists') draw(); });
  const offRemote = remote.on('status', () => { if (sec === 'remote' && document.activeElement?.tagName !== 'INPUT') draw(); });
  const offVpn = vpn.on('status', () => { if (sec === 'vpn' && !document.querySelector('.modal')) draw(); });
  const vpnTick = setInterval(() => { if (sec === 'vpn' && vpn.status.state === 'on' && !document.querySelector('.modal')) draw(); }, 5000);
  return { focus: () => nav.focus(side.querySelector('.active')), destroy: () => { off(); offRemote(); offVpn(); clearInterval(vpnTick); }, back: () => { if (content.contains(document.activeElement)) { side.querySelector('.active')?.focus(); return true; } return false; } };
}
