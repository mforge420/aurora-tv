-- Visitor Stats (Cloudflare D1). The Worker also creates these automatically on first use.
CREATE TABLE IF NOT EXISTS admin (id INTEGER PRIMARY KEY CHECK (id = 1), pass_hash TEXT NOT NULL, salt TEXT NOT NULL, created INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS sessions (hash TEXT PRIMARY KEY, expires INTEGER NOT NULL);
CREATE TABLE IF NOT EXISTS login_attempts (ip TEXT NOT NULL, ts INTEGER NOT NULL);
CREATE INDEX IF NOT EXISTS login_attempts_ip ON login_attempts (ip, ts);
CREATE TABLE IF NOT EXISTS sites (id INTEGER PRIMARY KEY, name TEXT NOT NULL, domain TEXT NOT NULL, created INTEGER NOT NULL, ignore_ips TEXT);
-- one row per visit (session: 30 minutes of inactivity ends it)
CREATE TABLE IF NOT EXISTS visits (
  id TEXT PRIMARY KEY, site_id INTEGER NOT NULL, vid TEXT NOT NULL, start INTEGER NOT NULL, last INTEGER NOT NULL,
  actions INTEGER NOT NULL DEFAULT 0, visit_no INTEGER NOT NULL DEFAULT 1,
  ip TEXT, org TEXT, country TEXT, region TEXT, city TEXT,
  browser TEXT, os TEXT, device TEXT, screen TEXT, lang TEXT,
  referrer TEXT, ref_domain TEXT, search TEXT, utm_source TEXT, utm_medium TEXT, utm_campaign TEXT,
  landing TEXT, exit_page TEXT,
  bot INTEGER NOT NULL DEFAULT 0, -- 1 = suspected bot (visit from a cloud-hosting network)
  lat REAL, lon REAL -- visitor location, rounded to ~1 km
);
CREATE INDEX IF NOT EXISTS visits_site_start ON visits (site_id, start);
CREATE INDEX IF NOT EXISTS visits_site_last ON visits (site_id, last);
CREATE INDEX IF NOT EXISTS visits_vid ON visits (site_id, vid);
-- one row per action (pageview, outbound click, download, custom event)
CREATE TABLE IF NOT EXISTS hits (
  id TEXT PRIMARY KEY, visit_id TEXT NOT NULL, site_id INTEGER NOT NULL, ts INTEGER NOT NULL,
  type TEXT NOT NULL, url TEXT, title TEXT, duration INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS hits_site_ts ON hits (site_id, ts);
CREATE INDEX IF NOT EXISTS hits_visit ON hits (visit_id, ts);
