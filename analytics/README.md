# Visitor Stats

Self-hosted website analytics on a Cloudflare Worker + D1 (free tier). It covers what you'd use a hosted tracker like Clicky for: real-time visitors, a visitor log you can drill into, and the usual reports. All data stays in your own Cloudflare account.

**Dashboard:** https://visitor-stats.dforge.workers.dev

## Add it to a website

1. Open the dashboard. On the first visit, create the admin password with the setup key (the `SETUP_KEY` secret).
2. Under **Sites**, add the website (name + domain; subdomains count too, and several domains can be separated with commas).
3. Paste the tracking code it shows just before `</body>` on every page:

```html
<script async src="https://visitor-stats.dforge.workers.dev/t.js" data-site="YOUR_SITE_ID"></script>
```

Optional:
- Custom events: `vstats.event('signup')`
- Don't count yourself: open `https://yoursite/#stats-ignore` once in each of your browsers (`#stats-track` undoes it), or add your IP under *Sites → Edit*.

## What it tracks

- **Pageviews** (single-page apps too: `history.pushState` / back-forward), **time on page** (counted only while the tab is visible), **outbound links**, **downloads** (pdf, zip, apk, dmg, exe, …) and **custom events**.
- Per visit: location (country, region, city from Cloudflare), IP and network/ISP, browser, OS, device type, screen size, language, referrer, search terms (when the search engine passes them), UTM campaign/source/medium, landing and exit page, and new vs returning visitors.
- **Suspected bots:** visits from cloud-hosting networks (AWS, Google Cloud, Azure, Huawei/Alibaba/Tencent Cloud, DigitalOcean, OVH, Hetzner and others) are kept but marked, and left out of every report unless *Show suspected bots* is ticked. *Tech → Suspected bots* lists them by network. Cloudflare, Akamai and Fastly aren't marked, because iCloud Private Relay and Cloudflare WARP carry real people through them. VPN users who exit through a hosting network can be marked by mistake; turn the switch on to see them.
- A visit ends after 30 minutes of inactivity. Visitors are recognised with a random ID in the site's localStorage (no cookies). Bots, headless browsers and pages on other domains are ignored.

## Dashboard

- **Dashboard:** visitors, visits, actions, actions per visit, average time, bounce rate and returning visitors, each compared with the previous period; a chart per hour/day; top pages, referrers, countries, entrances, browsers, OS, devices, searches, campaigns, outbound links, downloads and events.
- **World map** (dashboard, Locations, Live): countries shaded by visits or, under *Cities*, a dot per location sized by visits; the Live map shows who's online now. Click a country or city to see those visits. Country outlines are Natural Earth (public domain) via `world-atlas`, projected at build time into `/world.json`. Visitor coordinates come from Cloudflare, rounded to about 1 km.
- **Visitors:** a log of every visit. Click a visit to see each page viewed, with times, and that visitor's earlier visits.
- **Live:** who's online now (active in the last 5 minutes) and a live feed of actions, updated every 5 seconds.
- **Content / Links / Locations / Tech:** full reports. Click any row to filter the visitor log (and every other report) to those visits.
- Date ranges: today, yesterday, 7/30/90 days, this/last month, 12 months, or custom.

Data older than 3 years is deleted by a daily cron (`RETENTION` in `src/worker.js`).

### Staying inside the free plan

Cloudflare's free plan allows 5 million D1 row reads and 100,000 row writes a day, shared by every Worker on the account.
To stay well inside that:

- Every finished day is summarised once into the `daily` table (an hourly cron, and on demand when a report needs a day).
  Reports read whole days from there and count only the rest, normally today, from raw visits. Drill-down filters
  ("only visits with …") still count raw visits.
- Over several days, *Visitors* is the sum of each day's unique visitors, so someone who came on two days counts twice.
- The dashboard does not poll. It refreshes itself every 5 minutes only while the range includes today, the tab is visible
  and someone used the page in the last 15 minutes. The Refresh button reloads it at any time.
- The tracker sends time-on-page updates at 20 s, 1 minute and then every 4 minutes, plus a final one when the page is left.
- Each report request logs `rows read: N` in the Worker's logs.

## Import history from Clicky

*Sites → Import from Clicky…* copies Clicky's visitor and action logs (every visit with its location, referrer, search terms, browser, and each page viewed) into Visitor Stats, newest day first, ending the day before Visitor Stats started tracking the site. You need the Clicky site ID and sitekey (Clicky → site *Preferences*). The sitekey goes from your browser to your Worker to Clicky and isn't stored.

- It stops by itself when Clicky has no older logs. How far back that goes depends on your Clicky plan.
- Running it again never counts anything twice, and a stopped import resumes where it left off.
- On Cloudflare's free plan, D1 allows 100,000 row writes a day; a busy site's history can take more than one day to import. The import pauses with a message when the limit is reached.

## Develop / deploy

```bash
npm install
echo 'SETUP_KEY="any-local-key"' > .dev.vars
npm run dev        # http://localhost:8787
npm run deploy     # needs a Cloudflare API token with Workers Scripts + D1 edit
npx wrangler secret put SETUP_KEY   # once, for production
```

Files: `src/worker.js` (collect endpoint, API, auth), `public/t.js` (tracker), `public/app.js` + `style.css` (dashboard), `schema.sql` (tables; the Worker creates them automatically). `build.mjs` bundles `public/` and the schema into the Worker.
