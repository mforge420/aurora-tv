// Tiny Xtream-style test provider for the tvOS simulator run in CI (port 9191).
const http = require('http'), fs = require('fs'), path = require('path'), zlib = require('zlib');
const B = 'http://127.0.0.1:9191';
const groups = { 'UK | Entertainment': ['BBC One HD', 'ITV 1 HD', 'Channel 4', 'Sky Showcase', 'Comedy Central'], News: ['World News 24', 'Business Daily', 'Metro News'], Sports: ['Sport One', 'Sport Two', 'Arena Live', 'Goal TV'], Kids: ['Toon Town', 'Little Ones'], Movies: ['Cinema Max', 'Classic Films', 'Action Plus'] };
const cats = Object.keys(groups).map((g, i) => ({ category_id: String(i + 1), category_name: g, parent_id: 0 }));
const streams = []; let n = 0;
for (const [i, g] of Object.keys(groups).entries()) for (const name of groups[g]) { n++; streams.push({ num: n, name, stream_id: 100 + n, stream_icon: n % 3 ? `${B}/media/logo${n % 4}.png` : '', epg_channel_id: name.toLowerCase().replace(/\W+/g, '') + '.uk', category_id: String(i + 1) }); }
const titles = ['Morning Briefing', 'The Big Match', 'Nature’s Wonders', 'Late Night Show', 'Cooking with Fire', 'Space Frontier'];
const b64 = (s) => Buffer.from(s).toString('base64');
// XMLTV guide (gzip). Most channels match by guide id; 3 only by their display name; every 7th has no guide.
function xmltv() {
  const fmt = (t) => { const d = new Date(t), p = (x) => String(x).padStart(2, '0'); return `${d.getUTCFullYear()}${p(d.getUTCMonth() + 1)}${p(d.getUTCDate())}${p(d.getUTCHours())}${p(d.getUTCMinutes())}00 +0000`; };
  const esc = (s) => s.replace(/&/g, '&amp;').replace(/</g, '&lt;');
  let x = '<?xml version="1.0" encoding="UTF-8"?>\n<tv>\n';
  const ids = streams.map((c) => (c.num % 5 === 0 ? 'other-' + c.num + '.xx' : c.epg_channel_id));
  streams.forEach((c, i) => { x += `<channel id="${ids[i]}"><display-name>${esc(c.name.replace(/ HD$/, ''))}</display-name><display-name>UK| ${esc(c.name)}</display-name></channel>\n`; });
  const start = Math.floor(Date.now() / 1800e3) * 1800e3 - 8 * 3600e3;
  streams.forEach((c, i) => {
    if (c.num % 7 === 0) return;
    let t = start + (c.num % 3) * 15 * 60e3, k = c.num;
    while (t < Date.now() + 30 * 3600e3) {
      const dur = [30, 60, 90, 45, 120][k % 5] * 60e3, title = titles[k % titles.length] + (k % 4 ? '' : ' & Friends');
      x += `<programme start="${fmt(t)}" stop="${fmt(t + dur)}" channel="${ids[i]}"><title>${esc(title)}</title><desc>${esc('Episode ' + k + ' of ' + title + '. Join us for great stories & guests.')}</desc></programme>\n`;
      t += dur; k++;
    }
  });
  return zlib.gzipSync(x + '</tv>\n');
}
http.createServer((req, res) => {
  const u = new URL(req.url, B);
  const json = (o) => { res.writeHead(200, { 'content-type': 'application/json' }); res.end(JSON.stringify(o)); };
  if (u.pathname === '/player_api.php') {
    const a = u.searchParams.get('action');
    if (!a) return json({ user_info: { auth: 1, status: 'Active', exp_date: String(Math.floor(Date.now() / 1000) + 90 * 86400), max_connections: '2' }, server_info: {} });
    if (a === 'get_live_categories') return json(cats);
    if (a === 'get_live_streams') return json(streams);
    if (a === 'get_short_epg') {
      const sid = +u.searchParams.get('stream_id'); const start = Math.floor(Date.now() / 1800e3) * 1800 - 1800;
      return json({ epg_listings: [0, 1, 2, 3].map((k) => ({ title: b64(titles[(sid + k) % titles.length]), description: b64('An episode of ' + titles[(sid + k) % titles.length] + ', with guests and surprises.'), start_timestamp: String(start + k * 3600), stop_timestamp: String(start + (k + 1) * 3600) })) });
    }
    return json([]);
  }
  if (u.pathname === '/xmltv.php') { res.writeHead(200, { 'content-type': 'application/gzip' }); return res.end(xmltv()); }
  if (/^\/live\/.+\.m3u8$/.test(u.pathname)) {
    res.writeHead(200, { 'content-type': 'application/vnd.apple.mpegurl' });
    return res.end('#EXTM3U\n#EXT-X-VERSION:3\n#EXT-X-TARGETDURATION:12\n#EXT-X-PLAYLIST-TYPE:VOD\n#EXTINF:10.0,\n/media/seg.ts\n#EXTINF:10.0,\n/media/seg.ts\n#EXT-X-ENDLIST\n');
  }
  if (/^\/live\/.+\.ts$/.test(u.pathname)) {   // raw MPEG-TS (what VLC asks for)
    const f = path.join(__dirname, 'media', 'seg.ts');
    res.writeHead(200, { 'content-type': 'video/mp2t', 'content-length': fs.statSync(f).size });
    return fs.createReadStream(f).pipe(res);
  }
  if (u.pathname.startsWith('/media/')) {
    const f = path.join(__dirname, 'media', path.basename(u.pathname));
    if (!fs.existsSync(f)) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'content-type': f.endsWith('.ts') ? 'video/mp2t' : 'image/png', 'content-length': fs.statSync(f).size });
    return fs.createReadStream(f).pipe(res);
  }
  res.writeHead(404); res.end();
}).listen(9191, '127.0.0.1', () => console.log('mock provider on', B));
