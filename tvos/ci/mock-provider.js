// Tiny Xtream-style test provider for the tvOS simulator run in CI (port 9191).
const http = require('http'), fs = require('fs'), path = require('path'), zlib = require('zlib');
const B = 'http://127.0.0.1:9191';
const groups = { 'UK | Entertainment': ['BBC One HD', 'ITV 1 HD', 'Channel 4', 'Sky Showcase', 'Comedy Central'], News: ['World News 24', 'Business Daily', 'Metro News'], Sports: ['Sport One', 'Sport Two', 'Arena Live', 'Goal TV'], Kids: ['Toon Town', 'Little Ones'], Movies: ['Cinema Max', 'Classic Films', 'Action Plus'] };
const cats = Object.keys(groups).map((g, i) => ({ category_id: String(i + 1), category_name: g, parent_id: 0 }));
const streams = []; let n = 0;
for (const [i, g] of Object.keys(groups).entries()) for (const name of groups[g]) { n++; streams.push({ num: n, name, stream_id: 100 + n, stream_icon: n % 3 ? `${B}/media/logo${n % 4}.png` : '', epg_channel_id: name.toLowerCase().replace(/\W+/g, '') + '.uk', category_id: String(i + 1) }); }
const titles = ['Morning Briefing', 'The Big Match', 'Nature’s Wonders', 'Late Night Show', 'Cooking with Fire', 'Space Frontier'];
const b64 = (s) => Buffer.from(s).toString('base64');
const SPORTS_SCHED = {
  'Sport One': [['Premier League: Arsenal v Chelsea', 120], ['Premier League Highlights', 60], ['La Liga: Barcelona v Sevilla', 120], ['Champions League: Real Madrid v Bayern Munich', 120]],
  'Sport Two': [['The Ashes: England v Australia - 1st Test, Day 2', 240], ['Cricket Highlights', 60], ['IPL: Mumbai Indians v Chennai Super Kings', 210]],
  'Arena Live': [['F1 Show', 90], ['Formula 1: Las Vegas Grand Prix - Race', 150], ['Serie A: Inter v Juventus', 120]],
};
const VODCATS = ['Action', 'Drama', 'Comedy'], SERCATS = ['Drama Series', 'Kids Series'];
const MOVIES = ['The Long Night', 'Ocean Run', 'City of Echoes', 'Paper Planes', 'Northern Lights', 'The Quiet Hour', 'Last Signal', 'Silver Lake', 'Runaway Train', 'Glass Garden', 'Midnight Market', 'Blue Horizon'];
const SERIES = ['Harbour Street', 'The Inventors', 'Little Explorers', 'Crown & Country', 'Night Shift'];
// MP4 with byte ranges (Apple's player needs them to start and seek)
function sendFile(req, res, f, type) {
  const size = fs.statSync(f).size, m = /bytes=(\d*)-(\d*)/.exec(req.headers.range || '');
  if (!m) { res.writeHead(200, { 'content-type': type, 'content-length': size, 'accept-ranges': 'bytes' }); return fs.createReadStream(f).pipe(res); }
  const start = m[1] ? +m[1] : 0, end = m[2] ? Math.min(+m[2], size - 1) : size - 1;
  res.writeHead(206, { 'content-type': type, 'content-length': end - start + 1, 'content-range': `bytes ${start}-${end}/${size}`, 'accept-ranges': 'bytes' });
  fs.createReadStream(f, { start, end }).pipe(res);
}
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
    const sched = SPORTS_SCHED[c.name];
    if (sched) {   // sports channels: one fixture on now, the rest later
      let t = Math.floor(Date.now() / 1800e3) * 1800e3 - 1800e3;
      for (const [title, mins] of sched) { x += `<programme start="${fmt(t)}" stop="${fmt(t + mins * 60e3)}" channel="${ids[i]}"><title>${esc(title)}</title><desc>Live coverage.</desc></programme>\n`; t += mins * 60e3; }
      return;
    }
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
    if (a === 'get_vod_categories') return json(VODCATS.map((n, i) => ({ category_id: String(10 + i), category_name: n })));
    if (a === 'get_vod_streams') return json(MOVIES.map((m, i) => ({ num: i + 1, name: m, stream_id: 500 + i, stream_icon: `${B}/media/still${i % 2}.jpg`, rating: String(5 + (i % 5)), added: String(1700000000 + i * 86400), category_id: String(10 + (i % VODCATS.length)), container_extension: 'mp4' })));
    if (a === 'get_vod_info') { const i = +u.searchParams.get('vod_id') - 500; return json({ info: { plot: `${MOVIES[i] || 'A film'} — a gripping story of courage, friendship and one very long night.`, genre: 'Drama, Thriller', cast: 'Alex Morgan, Sam Rivera, Jo Chen', director: 'Pat Lee', duration: '1h 52m', releasedate: '2023-05-01', rating: '7.4', backdrop_path: [`${B}/media/still1.jpg`] }, movie_data: { stream_id: 500 + i } }); }
    if (a === 'get_series_categories') return json(SERCATS.map((n, i) => ({ category_id: String(20 + i), category_name: n })));
    if (a === 'get_series') return json(SERIES.map((n, i) => ({ num: i + 1, name: n, series_id: 700 + i, cover: `${B}/media/still${(i + 1) % 2}.jpg`, plot: `${n}: secrets, rivalries and big decisions.`, rating: '8.1', releaseDate: '2022-09-10', last_modified: String(1700000000 + i * 3600), category_id: String(20 + (i % SERCATS.length)) })));
    if (a === 'get_series_info') {
      const sid = +u.searchParams.get('series_id'); const eps = {};
      [[1, 4], [2, 3]].forEach(([season, n]) => { eps[season] = Array.from({ length: n }, (_, k) => ({ id: String(sid * 100 + season * 10 + k + 1), episode_num: k + 1, season, title: `Chapter ${k + 1}`, container_extension: 'mp4', info: { movie_image: `${B}/media/still${k % 2}.jpg`, plot: `Episode ${k + 1} of season ${season}: nothing is what it seems.`, duration: '00:42:00' } })); });
      return json({ info: { name: SERIES[sid - 700], plot: 'A family drama across two seasons.', genre: 'Drama', backdrop_path: [`${B}/media/still0.jpg`], releaseDate: '2022-09-10', rating: '8.1' }, episodes: eps });
    }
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
  // movie 500 (and even ids) is H.264 4:4:4, which Apple's player can't decode (→ VLC); the others are normal 4:2:0
  if (/^\/(movie|series)\/.+\.mp4$/.test(u.pathname)) { const id = +path.basename(u.pathname, '.mp4'); return sendFile(req, res, path.join(__dirname, 'media', id % 2 ? 'movie420.mp4' : 'movie.mp4'), 'video/mp4'); }
  if (/^\/live\/.+\.ts$/.test(u.pathname)) {   // raw MPEG-TS (what VLC asks for)
    const f = path.join(__dirname, 'media', 'seg.ts');
    res.writeHead(200, { 'content-type': 'video/mp2t', 'content-length': fs.statSync(f).size });
    return fs.createReadStream(f).pipe(res);
  }
  if (u.pathname.startsWith('/media/')) {
    const f = path.join(__dirname, 'media', path.basename(u.pathname));
    if (!fs.existsSync(f)) { res.writeHead(404); return res.end(); }
    res.writeHead(200, { 'content-type': f.endsWith('.ts') ? 'video/mp2t' : f.endsWith('.jpg') ? 'image/jpeg' : 'image/png', 'content-length': fs.statSync(f).size });
    return fs.createReadStream(f).pipe(res);
  }
  res.writeHead(404); res.end();
}).listen(9191, '127.0.0.1', () => console.log('mock provider on', B));
