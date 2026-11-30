import Foundation

/// A score line for a sports-hub card
struct Score: Hashable {
    var state: String          // pre | in | post
    var clock: String
    var homeName = "", homeScore = "", awayName = "", awayScore = ""
    var top: [String] = []     // F1: top 3
    var note = ""
    var isLive: Bool { state == "in" }
}

/// Live scores and team crests from ESPN's public feeds (no key). Unofficial: everything fails soft.
actor ScoreService {
    static let shared = ScoreService()
    private let site = "https://site.api.espn.com/apis/site/v2/sports"
    private let header = "https://site.web.api.espn.com/apis/v2/scoreboard/header?sport="
    private var cache: [String: (Date, Any?)] = [:]
    private var teamLists: [String: [Team]] = [:]
    private var learnedCricket: [String: String] = (UserDefaults.standard.dictionary(forKey: "sports.cricketCrests") as? [String: String]) ?? [:]

    struct Team { var names: [String]; var short: String; var label: String; var score: String; var logo: String? }
    struct Game { var sport: Sport; var start: Date; var state: String; var clock: String; var note: String; var teams: [Team] }

    // MARK: competitions → ESPN slugs, team-name matching
    static let leagues: [(NSRegularExpression, String)] = [
        (#"premier league|\bepl\b"#, "eng.1"), (#"\bchampionship\b"#, "eng.2"), (#"league one"#, "eng.3"), (#"league two"#, "eng.4"),
        (#"fa cup"#, "eng.fa"), (#"carabao|league cup|efl cup"#, "eng.league_cup"),
        (#"champions league"#, "uefa.champions"), (#"conference league"#, "uefa.europa.conf"), (#"europa league"#, "uefa.europa"),
        (#"nations league"#, "uefa.nations"), (#"la ?liga"#, "esp.1"), (#"copa del rey"#, "esp.copa_del_rey"),
        (#"serie a"#, "ita.1"), (#"coppa italia"#, "ita.coppa_italia"), (#"bundesliga"#, "ger.1"), (#"dfb[- ]?pokal"#, "ger.dfb_pokal"),
        (#"ligue 1"#, "fra.1"), (#"eredivisie"#, "ned.1"), (#"primeira liga|liga portugal"#, "por.1"),
        (#"scottish premiership|spfl"#, "sco.1"), (#"\bmls\b"#, "usa.1"), (#"saudi pro league"#, "ksa.1"), (#"\bwsl\b|women'?s super league"#, "eng.w.1"),
    ].map { (try! NSRegularExpression(pattern: $0.0, options: [.caseInsensitive]), $0.1) }
    static let defaultLeagues = ["eng.1", "esp.1", "ita.1", "ger.1", "fra.1", "uefa.champions", "eng.2", "sco.1", "por.1", "ned.1", "usa.1", "ksa.1"]
    static let cricketIds: [String: Int] = ["england": 1, "australia": 2, "south africa": 3, "west indies": 4, "new zealand": 5, "india": 6, "pakistan": 7, "sri lanka": 8, "zimbabwe": 9, "bangladesh": 25, "ireland": 29, "afghanistan": 40]
    static let aliases: [String: String] = [
        "man utd": "manchester united", "man united": "manchester united", "man city": "manchester city", "spurs": "tottenham hotspur",
        "tottenham": "tottenham hotspur", "wolves": "wolverhampton wanderers", "nottm forest": "nottingham forest", "forest": "nottingham forest",
        "villa": "aston villa", "newcastle": "newcastle united", "west ham": "west ham united", "brighton": "brighton hove albion",
        "inter": "internazionale", "inter milan": "internazionale", "psg": "paris saint germain", "paris sg": "paris saint germain",
        "atletico": "atletico madrid", "barca": "barcelona", "juve": "juventus", "bayern": "bayern munich", "leverkusen": "bayer leverkusen",
        "dortmund": "borussia dortmund", "gladbach": "borussia monchengladbach", "sheff utd": "sheffield united", "sheff wed": "sheffield wednesday",
        "qpr": "queens park rangers", "wba": "west bromwich albion", "west brom": "west bromwich albion",
        "rcb": "royal challengers bengaluru", "csk": "chennai super kings", "mi": "mumbai indians", "kkr": "kolkata knight riders", "srh": "sunrisers hyderabad",
        "dc": "delhi capitals", "pbks": "punjab kings", "rr": "rajasthan royals", "lsg": "lucknow super giants", "gt": "gujarat titans",
        "eng": "england", "aus": "australia", "ind": "india", "pak": "pakistan", "sa": "south africa", "nz": "new zealand", "wi": "west indies", "sl": "sri lanka",
    ]

    static func norm(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased().replacingOccurrences(of: "&", with: " ")
        t = t.replacingOccurrences(of: #"\((?:npl|ipl|bbl)\)"#, with: " ", options: .regularExpression)
        t = t.replacingOccurrences(of: #"[^a-z0-9 ]+"#, with: " ", options: .regularExpression)
        return t.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    static func canon(_ s: String) -> String {
        let n = norm(s)
        return norm(aliases[n] ?? n).replacingOccurrences(of: #"\b(fc|afc|cf|sc|ac|ssc|cd|ud|rc|club|de|the|men|mens|cricket|football|team)\b"#, with: " ", options: .regularExpression)
            .replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
    }
    static func isWomen(_ s: String) -> Bool { s.range(of: #"\bwomen|\bwomens|\(w\)|-w\b|\bw\b|\bwbbl\b|\bwpl\b|\bwsl\b|\bwt20"#, options: [.regularExpression, .caseInsensitive]) != nil }
    static func canonTeam(_ n: String) -> String {
        canon(n.replacingOccurrences(of: #"\b(women'?s?|men'?s?|under[- ]?\d+s?|u\d{2}s?|a team|xi)\b"#, with: " ", options: [.regularExpression, .caseInsensitive]))
    }

    /// "Premier League - Liverpool v Manchester City" → ["Liverpool", "Manchester City"]
    static func teams(from title: String) -> [String]? {
        let t = title.replacingOccurrences(of: #"\s+\d{1,2}[:.]\d{2}\s*$"#, with: "", options: .regularExpression)
        guard let re = try? NSRegularExpression(pattern: #"([^:|\-–—]+?)\s+(?:v|vs\.?|versus|x)\s+([^:|\-–—(,]+)"#, options: [.caseInsensitive]),
              let m = re.firstMatch(in: t, range: NSRange(t.startIndex..., in: t)),
              let a = Range(m.range(at: 1), in: t), let b = Range(m.range(at: 2), in: t) else { return nil }
        return [String(t[a]).trimmingCharacters(in: .whitespaces), String(t[b]).trimmingCharacters(in: .whitespaces)]
    }

    static func matches(_ cardName: String, _ team: Team, women: Bool) -> Bool {
        let c = canon(cardName.replacingOccurrences(of: #"\b(women'?s?|w)\b"#, with: "", options: [.regularExpression, .caseInsensitive]))
        if c.isEmpty || women != isWomen(team.names.joined(separator: " ")) { return false }
        for n in team.names {
            let t = canon(n)
            if t.isEmpty { continue }
            if t == c || (c.count >= 4 && t.contains(c)) || (t.count >= 4 && c.contains(t)) { return true }
            let a = Set(c.split(separator: " ").map(String.init)), b = t.split(separator: " ").map(String.init)
            let common = b.filter { $0.count > 2 && a.contains($0) }.count
            if common > 0 && Double(common) >= Double(min(a.count, b.count)) * 0.6 { return true }
        }
        return false
    }

    // MARK: fetching
    private func get(_ url: String, ttl: TimeInterval = 25) async -> Any? {
        if let c = cache[url], Date().timeIntervalSince(c.0) < ttl { return c.1 }
        guard let u = URL(string: url) else { return nil }
        var v: Any? = nil
        if let r = try? await Net.session.data(from: u), ((r.1 as? HTTPURLResponse)?.statusCode ?? 500) < 400 {
            v = try? JSONSerialization.jsonObject(with: r.0)
        }
        cache[url] = (v == nil ? Date().addingTimeInterval(-ttl + 60) : Date(), v)      // failures retried after a minute
        return v
    }

    private static let isoFull: ISO8601DateFormatter = { let f = ISO8601DateFormatter(); f.formatOptions = [.withInternetDateTime]; return f }()
    private static let isoShort: DateFormatter = { let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyy-MM-dd'T'HH:mm'Z'"; return f }()
    static func date(_ v: Any?) -> Date? {
        guard let s = v as? String else { return nil }
        return isoFull.date(from: s) ?? isoShort.date(from: s)
    }
    private static func ymd(_ d: Date) -> String {
        let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = TimeZone(identifier: "UTC"); f.dateFormat = "yyyyMMdd"; return f.string(from: d)
    }

    private func fromHeader(_ d: Any?, _ sport: Sport) -> [Game] {
        guard let root = d as? [String: Any], let sports = root["sports"] as? [[String: Any]], let first = sports.first else { return [] }
        var out: [Game] = []
        for lg in first["leagues"] as? [[String: Any]] ?? [] {
            for e in lg["events"] as? [[String: Any]] ?? [] {
                let fs = e["fullStatus"] as? [String: Any] ?? [:]
                let ty = fs["type"] as? [String: Any] ?? [:]
                let comps = (e["competitors"] as? [[String: Any]] ?? []).sorted { (($0["homeAway"] as? String) == "home" ? 0 : 1) < (($1["homeAway"] as? String) == "home" ? 0 : 1) }
                let teams: [Team] = comps.map { c in
                    let names = [c["displayName"], c["name"], c["location"], c["shortDisplayName"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
                    if sport == .cricket, let logo = c["logo"] as? String, !logo.isEmpty { for n in names { learnedCricket[Self.canonTeam(n)] = logo } }
                    return Team(names: names, short: (c["abbreviation"] as? String) ?? (c["name"] as? String) ?? names.first ?? "",
                                label: (c["shortDisplayName"] as? String) ?? names.first ?? "", score: jstr(c["score"]), logo: c["logo"] as? String)
                }
                out.append(Game(sport: sport, start: Self.date(e["date"]) ?? .distantPast, state: (ty["state"] as? String) ?? jstr(e["status"]),
                                clock: (ty["shortDetail"] as? String) ?? jstr(e["summary"]),
                                note: sport == .cricket ? ((fs["summary"] as? String) ?? jstr(e["summary"])) : "", teams: teams))
            }
        }
        if sport == .cricket { UserDefaults.standard.set(learnedCricket, forKey: "sports.cricketCrests") }
        return out
    }

    private func fromScoreboard(_ d: Any?, _ sport: Sport) -> [Game] {
        guard let root = d as? [String: Any] else { return [] }
        return (root["events"] as? [[String: Any]] ?? []).map { e in
            let c = (e["competitions"] as? [[String: Any]])?.first ?? [:]
            let st = ((e["status"] as? [String: Any])?["type"] as? [String: Any]) ?? [:]
            let comps = (c["competitors"] as? [[String: Any]] ?? []).sorted { (($0["homeAway"] as? String) == "home" ? 0 : 1) < (($1["homeAway"] as? String) == "home" ? 0 : 1) }
            let teams: [Team] = comps.map { x in
                let t = x["team"] as? [String: Any] ?? [:]
                let names = [t["displayName"], t["shortDisplayName"], t["name"], t["location"], t["abbreviation"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
                return Team(names: names, short: (t["abbreviation"] as? String) ?? "", label: (t["shortDisplayName"] as? String) ?? names.first ?? "", score: jstr(x["score"]), logo: t["logo"] as? String)
            }
            return Game(sport: sport, start: Self.date(e["date"]) ?? .distantPast, state: (st["state"] as? String) ?? "", clock: (st["shortDetail"] as? String) ?? "", note: "", teams: teams)
        }
    }

    // MARK: public
    /// Scores for events that have started (event id → score)
    func scores(for events: [SportsEvent]) async -> [String: Score] {
        var res: [String: Score] = [:]
        guard !events.isEmpty else { return res }
        let now = Date()
        var wantCricket = false, wantHeader = false, wantF1: Set<String> = []
        var leagueDays: [String: Set<String>] = [:]
        for e in events {
            switch e.sport {
            case .cricket: wantCricket = true
            case .f1: wantF1.insert(Self.ymd(e.start ?? now))
            case .football:
                let hay = e.title + " " + e.desc.prefix(120)
                if let lg = Self.leagues.first(where: { $0.0.test(hay) }) {
                    for t in [e.start ?? now, now, now.addingTimeInterval(-10 * 3600)] { leagueDays[lg.1, default: []].insert(Self.ymd(t)) }
                } else { wantHeader = true }
            }
        }
        var games: [Game] = []
        if wantCricket { games += fromHeader(await get(header + "cricket"), .cricket) }
        if wantHeader { games += fromHeader(await get(header + "soccer", ttl: 45), .football) }
        for (slug, days) in leagueDays { for day in days { games += fromScoreboard(await get("\(site)/soccer/\(slug)/scoreboard?dates=\(day)"), .football) } }
        var f1: [Any] = []
        for day in wantF1 { if let d = await get("\(site)/racing/f1/scoreboard?dates=\(day)", ttl: 30) { f1.append(d) } }

        for e in events {
            if e.sport == .f1 { if let s = f1.lazy.compactMap({ Self.f1Score($0, e) }).first { res[e.id] = s }; continue }
            guard let names = Self.teams(from: e.title) else { continue }
            let t0 = e.start ?? now
            let w = Self.isWomen(e.title)
            func find(_ women: Bool) -> [Game] {
                games.filter { g in
                    g.sport == e.sport && g.teams.count == 2 && abs(g.start.timeIntervalSince(t0)) < (e.sport == .cricket ? 5 * 86400 : 6 * 3600) &&
                    ((Self.matches(names[0], g.teams[0], women: women) && Self.matches(names[1], g.teams[1], women: women)) ||
                     (Self.matches(names[0], g.teams[1], women: women) && Self.matches(names[1], g.teams[0], women: women)))
                }
            }
            var found = find(w)
            if found.isEmpty && !w { let alt = find(true); if alt.count == 1 { found = alt } }
            guard let g = found.first, g.state != "pre" else { continue }
            res[e.id] = Score(state: g.state, clock: g.clock, homeName: g.teams[0].label, homeScore: g.teams[0].score,
                              awayName: g.teams[1].label, awayScore: g.teams[1].score, note: g.note)
        }
        return res
    }

    private static func f1Score(_ d: Any, _ e: SportsEvent) -> Score? {
        guard let root = d as? [String: Any], let start0 = e.start else { return nil }
        for ev in root["events"] as? [[String: Any]] ?? [] {
            for c in ev["competitions"] as? [[String: Any]] ?? [] {
                guard let start = date(c["date"]) ?? date(c["startDate"]) ?? date(ev["date"]), abs(start.timeIntervalSince(start0)) < 3 * 3600 else { continue }
                let st = ((c["status"] as? [String: Any])?["type"] as? [String: Any]) ?? [:]
                let state = (st["state"] as? String) ?? ""
                if state == "pre" { return nil }
                let top = (c["competitors"] as? [[String: Any]] ?? []).sorted { (($0["order"] as? Int) ?? 99) < (($1["order"] as? Int) ?? 99) }.prefix(3)
                    .compactMap { (($0["athlete"] as? [String: Any])?["shortName"] as? String) ?? (($0["athlete"] as? [String: Any])?["displayName"] as? String) }
                if top.isEmpty { return nil }
                return Score(state: state, clock: (st["shortDetail"] as? String) ?? (st["detail"] as? String) ?? "", top: top,
                             note: ((c["type"] as? [String: Any])?["abbreviation"] as? String) ?? "")
            }
        }
        return nil
    }

    // MARK: crests
    private func leagueTeams(_ slug: String) async -> [Team] {
        if let t = teamLists[slug] { return t }
        let key = "sports.teams." + slug
        if let saved = UserDefaults.standard.dictionary(forKey: key), let at = saved["at"] as? Double, Date().timeIntervalSince1970 - at < 7 * 86400,
           let list = saved["teams"] as? [[String: Any]] {
            let t = list.map { Team(names: $0["names"] as? [String] ?? [], short: "", label: "", score: "", logo: $0["logo"] as? String) }
            teamLists[slug] = t
            return t
        }
        let d = await get("\(site)/soccer/\(slug)/teams", ttl: 3600) as? [String: Any]
        let raw = (((d?["sports"] as? [[String: Any]])?.first?["leagues"] as? [[String: Any]])?.first?["teams"] as? [[String: Any]]) ?? []
        let teams: [Team] = raw.compactMap { w in
            guard let t = w["team"] as? [String: Any] else { return nil }
            let names = [t["displayName"], t["shortDisplayName"], t["name"], t["location"], t["abbreviation"]].compactMap { $0 as? String }.filter { !$0.isEmpty }
            guard let logo = ((t["logos"] as? [[String: Any]])?.first?["href"] as? String) else { return nil }
            return Team(names: names, short: "", label: "", score: "", logo: logo)
        }
        teamLists[slug] = teams
        if !teams.isEmpty {
            UserDefaults.standard.set(["at": Date().timeIntervalSince1970, "teams": teams.map { ["names": $0.names, "logo": $0.logo ?? ""] as [String: Any] }], forKey: key)
        }
        return teams
    }

    /// Crest image URLs for both teams of an event (nil when unknown)
    func crests(for e: SportsEvent) async -> [String?]? {
        guard e.sport != .f1, let names = Self.teams(from: e.title) else { return nil }
        if e.sport == .cricket {
            let logos: [String?] = names.map { n in
                let c = Self.canonTeam(n)
                return learnedCricket[c] ?? Self.cricketIds[c].map { "https://a.espncdn.com/i/teamlogos/cricket/500/\($0).png" }
            }
            return logos.contains { $0 != nil } ? logos : nil
        }
        let hay = e.title + " " + e.desc.prefix(120)
        let first = Self.leagues.first { $0.0.test(hay) }?.1
        let slugs = (first.map { [$0] } ?? []) + Self.defaultLeagues.filter { $0 != first }
        var logos: [String?] = [nil, nil]
        for slug in slugs {
            let teams = await leagueTeams(slug)
            for i in 0..<2 where logos[i] == nil { logos[i] = teams.first { Self.matches(names[i], $0, women: false) }?.logo }
            if logos[0] != nil && logos[1] != nil { break }
        }
        return logos.contains { $0 != nil } ? logos : nil
    }
}
