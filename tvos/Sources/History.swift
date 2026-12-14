import Foundation

/// Shared watch history across devices and playlists, through the Lumora website.
/// Each provider has its own ids, so titles are matched by a normalised key:
///   m|<title>               a movie (its year, when known, is checked too)
///   e|<series>|<season>|<n> an episode
///   s|<series>              a series (favourite, last episode watched)
/// Same rules as the Android app (public/js/hist.js): keep them identical.
@MainActor
final class History {
    static let shared = History()

    struct Entry: Codable {
        var k: String
        var t: Double                // when it changed, ms since 1970
        var w: Double? = nil         // watched at (ms), 0 = not watched
        var p: Double? = nil         // resume position (s)
        var d: Double? = nil         // duration (s)
        var f: Int? = nil            // favourite (movies, series)
        var y: String? = nil         // movie year
        var n: String? = nil         // series: last episode ("S2 E5")
        var title: String? = nil
        var dict: [String: Any] {
            var o: [String: Any] = ["k": k, "t": t]
            if let w { o["w"] = w }; if let p { o["p"] = p }; if let d { o["d"] = d }
            if let f { o["f"] = f }; if let y, !y.isEmpty { o["y"] = y }; if let n, !n.isEmpty { o["n"] = n }
            if let title { o["title"] = title }
            return o
        }
    }
    private struct Page: Decodable { var items: [Entry]; var next: Double; var more: Bool }

    private let defaults = UserDefaults.standard
    private var reg: [String: String]                 // episode id → key (learned when a series is opened)
    private var known: [String: Entry]                // key → newest entry seen
    private var since: Double
    private var pending: [String: Entry] = [:]
    private var applying = false
    private var pushTask: Task<Void, Never>?
    private var loop: Task<Void, Never>?
    private var busy = false

    // index of the loaded catalog
    private var idKey: [String: (k: String, y: String, kind: Character, title: String)] = [:]
    private var movies: [String: [(id: String, y: String)]] = [:]
    private var series: [String: [String]] = [:]
    private var rev: [String: [String]]? = nil
    private var norms: [String: (name: String, k: String, y: String)] = [:]

    private init() {
        reg = (defaults.dictionary(forKey: "hist.reg") as? [String: String]) ?? [:]
        known = (defaults.data(forKey: "hist.known")).flatMap { try? JSONDecoder().decode([String: Entry].self, from: $0) } ?? [:]
        since = defaults.double(forKey: "hist.since")
    }

    // MARK: keys
    static func norm(_ name: String) -> (title: String, year: String) {
        var s = Lang.strip(name)
        // provider / quality tags at the start: "|4K| ", "[NF] ", "4K-NF - ", "NF | "
        s = s.replacingOccurrences(of: #"^\s*(?:\|[^|]{1,12}\|\s*|\[[^\]]{1,12}\]\s*|[A-Z0-9]{2,6}(?:[-+ ][A-Z0-9]{1,6})?\s*[-|•:]\s+)+"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[[^\]]*\]"#, with: " ", options: .regularExpression)
        var year = ""
        if let r = s.range(of: #"\(\s*(?:19|20)\d\d\s*\)"#, options: .regularExpression) {
            year = s[r].filter(\.isNumber); s.replaceSubrange(r, with: " ")
        } else if let r = s.range(of: #"\s[-–]\s*(?:19|20)\d\d\s*$"#, options: .regularExpression) {
            year = String(s[r].filter(\.isNumber).suffix(4)); s.replaceSubrange(r, with: " ")
        }
        s = s.replacingOccurrences(of: #"\s+(?:S\d{1,2}|Season\s*\d{1,2})\s*$"#, with: "", options: [.regularExpression, .caseInsensitive])
        s = s.replacingOccurrences(of: #"\(\s*US\s*\)"#, with: " ", options: [.regularExpression, .caseInsensitive])   // "Elsbeth (US)" = "Elsbeth"
        s = undot(s)                                                                                                  // "P.D." = "PD"
        s = s.lowercased().decomposedStringWithCanonicalMapping
            .replacingOccurrences(of: #"\p{M}"#, with: "", options: .regularExpression)       // accents and other marks
        s = s.replacingOccurrences(of: "&", with: " and ")
            .replacingOccurrences(of: #"['’`]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"[^\p{L}\p{N}]+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        return (s, year)
    }
    private static let acronym = try! NSRegularExpression(pattern: #"(?<!\p{L})\p{L}(?:\.\p{L})+\.?(?!\p{L})"#)
    /// "Chicago P.D." → "Chicago PD", "S.W.A.T." → "SWAT"
    private static func undot(_ s: String) -> String {
        let ns = s as NSString
        var out = s
        for m in acronym.matches(in: s, range: NSRange(location: 0, length: ns.length)).reversed() {
            let r = Range(m.range, in: out)!
            out.replaceSubrange(r, with: ns.substring(with: m.range).replacingOccurrences(of: ".", with: ""))
        }
        return out
    }
    static func movieKey(_ name: String) -> String { "m|" + norm(name).title }
    static func seriesKey(_ name: String) -> String { "s|" + norm(name).title }
    static func episodeKey(_ series: String, _ season: Int, _ ep: Int) -> String { "e|\(norm(series).title)|\(season)|\(ep)" }

    // MARK: start / index
    func start() {
        guard loop == nil else { return }
        loop = Task { [weak self] in
            try? await Task.sleep(for: .seconds(8))
            while !Task.isCancelled {
                await self?.pull()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    /// The movies & series list changed (loaded, refreshed or another playlist chosen)
    func catalogChanged() {
        guard let c = VODLibrary.shared.catalog else { return }
        var mv: [String: [(id: String, y: String)]] = [:], se: [String: [String]] = [:]
        var idk: [String: (k: String, y: String, kind: Character, title: String)] = [:]
        for m in c.movies {
            var n = norms[m.id]
            if n == nil || n!.name != m.name {
                let x = Self.norm(m.name)
                n = (m.name, "m|" + x.title, x.year.isEmpty ? String((m.year ?? "").prefix(4)) : x.year)
                norms[m.id] = n
            }
            mv[n!.k, default: []].append((m.id, n!.y))
            idk[m.id] = (n!.k, n!.y, "m", m.name)
        }
        for s in c.series {
            var n = norms[s.id]
            if n == nil || n!.name != s.name { n = (s.name, Self.seriesKey(s.name), ""); norms[s.id] = n }
            se[n!.k, default: []].append(s.id)
            idk[s.id] = (n!.k, "", "s", s.name)
        }
        movies = mv; series = se; idKey = idk
        applyAll()
        seedMovies()
        // titles are matched a little more loosely since 0.16 ("Elsbeth (US)" = "Elsbeth"): sync everything once
        if Portal.shared.linked, !defaults.bool(forKey: "hist.v2") {
            defaults.set(true, forKey: "hist.v2")
            Task { _ = await resync() }
        }
    }

    /// A series page has its episodes: learn their keys, apply what other devices did
    func episodes(_ s: Series, _ eps: [Episode]) {
        var changed = false
        for e in eps {
            let k = Self.episodeKey(s.name, e.season, e.number)
            if reg[e.id] != k { reg[e.id] = k; changed = true }
        }
        if changed {
            rev = nil
            if reg.count > 30000 { for id in reg.keys.prefix(reg.count - 30000) { reg[id] = nil } }
            defaults.set(reg, forKey: "hist.reg")
        }
        let vod = VODLibrary.shared
        applying = true
        for e in eps {
            guard let k = reg[e.id] else { continue }
            if let r = known[k] { apply(e.id, r) }
            else if vod.watched.contains(e.id) || vod.resume[e.id] != nil {   // history from before syncing
                queue(entry(e.id, k: k, kind: "e", y: "", title: "\(s.name) S\(e.season) E\(e.number)"))
            }
        }
        applying = false
        save()
    }

    private func keyOf(_ id: String) -> (k: String, y: String, kind: Character, title: String)? {
        if let k = reg[id] { return (k, "", "e", "") }
        return idKey[id]
    }
    private func ids(for e: Entry) -> [String] {
        if e.k.hasPrefix("e|") {
            if rev == nil { var r: [String: [String]] = [:]; for (id, k) in reg { r[k, default: []].append(id) }; rev = r }
            return rev?[e.k] ?? []
        }
        if e.k.hasPrefix("s|") { return series[e.k] ?? [] }
        let y = e.y ?? ""
        return (movies[e.k] ?? []).filter { y.isEmpty || $0.y.isEmpty || $0.y == y }.map(\.id)
    }

    // MARK: local changes → website
    /// Called by the movie & series library whenever watched / resume / favourite / last episode changes
    func changed(_ id: String, episode: String? = nil) {
        guard !applying, let info = keyOf(id) else { return }
        var e = entry(id, k: info.k, kind: info.kind, y: info.y, title: info.title)
        if info.kind == "s", let ep = episode, let k = reg[ep] {
            let parts = k.split(separator: "|")
            if parts.count == 4 { e.n = "S\(parts[2]) E\(parts[3])" }
        }
        if info.kind == "s", let cur = known[e.k], cur.f == e.f, cur.n == e.n { return }   // nothing new (saved again while playing)
        queue(e)
        applying = true
        for other in ids(for: e) where other != id { apply(other, e) }   // the same title in this playlist's other copies
        applying = false
        save()
    }

    private func entry(_ id: String, k: String, kind: Character, y: String, title: String) -> Entry {
        let vod = VODLibrary.shared
        let now = Date().timeIntervalSince1970 * 1000
        if kind == "s" { return Entry(k: k, t: now, f: vod.favs.contains(id) ? 1 : 0, n: known[k]?.n, title: title) }
        let w = vod.watched.contains(id) ? (vod.watchedAt[id] ?? now) : 0
        let r = vod.resume[id]
        var e = Entry(k: k, t: now, w: w, p: w == 0 ? (r?.first ?? 0).rounded() : 0, d: (r.map { $0.count > 1 ? $0[1] : 0 } ?? 0).rounded(), title: title)
        if kind == "m" { e.f = vod.favs.contains(id) ? 1 : 0; e.y = y }
        return e
    }

    private func queue(_ e: Entry) {
        known[e.k] = e
        pending[e.k] = e
        let soon = (e.w ?? 0) > 0 || e.f != nil || e.k.hasPrefix("s|")
        if pushTask == nil {
            pushTask = Task { [weak self] in
                try? await Task.sleep(for: .seconds(soon ? 2 : 20))
                await self?.push()
            }
        }
    }

    func push() async {
        pushTask = nil
        guard !pending.isEmpty, Portal.shared.linked else { return }
        let items = Array(pending.values.prefix(500))
        if await Portal.shared.historySend(items.map(\.dict)) {
            for e in items where pending[e.k]?.t == e.t { pending[e.k] = nil }
            if !pending.isEmpty { pushTask = Task { [weak self] in try? await Task.sleep(for: .seconds(1)); await self?.push() } }
        } else {
            pushTask = Task { [weak self] in try? await Task.sleep(for: .seconds(60)); await self?.push() }
        }
    }

    // MARK: website → this TV
    func pull() async {
        guard Portal.shared.linked, !busy else { return }
        busy = true
        defer { busy = false }
        var more = true, guardCount = 0
        while more && guardCount < 50 {
            guardCount += 1
            // a little overlap: entries stored in the same instant as the last pull are read again (harmless)
            guard let data = await Portal.shared.historyFetch(since: since - 10_000_000),
                  let page = try? JSONDecoder().decode(Page.self, from: data) else { break }
            applying = true
            for e in page.items {
                if let cur = known[e.k], cur.t >= e.t { continue }
                known[e.k] = e
                for id in ids(for: e) { apply(id, e) }
            }
            applying = false
            since = max(since, page.next)
            more = page.more && !page.items.isEmpty
        }
        save()
        if !pending.isEmpty && pushTask == nil { await push() }
    }

    /// "Sync now": read everything on the website again and apply it (newest change wins), then send what this TV has
    /// that the website has never heard of. Never overwrites a newer change made on another device.
    /// Returns how many items were sent, or nil when the TV isn't linked to the website.
    func resync() async -> Int? {
        guard Portal.shared.linked else { return nil }
        for _ in 0..<40 where busy { try? await Task.sleep(for: .milliseconds(250)) }
        since = 0
        known = [:]
        await pull()
        let vod = VODLibrary.shared
        var sent = 0
        func offer(_ id: String, _ k: String, _ kind: Character, _ y: String, _ title: String) {
            guard known[k] == nil, pending[k] == nil else { return }
            var e = entry(id, k: k, kind: kind, y: y, title: title)
            let watched = (e.w ?? 0) > 0, fav = e.f == 1, resume = (e.p ?? 0) > 0
            guard watched || fav || resume else { return }
            if watched { e.t = e.w! } else if resume, let r = vod.resume[id], r.count > 2 { e.t = r[2] * 1000 }
            queue(e); sent += 1
        }
        for (id, info) in idKey where vod.watched.contains(id) || vod.resume[id] != nil || vod.favs.contains(id) {
            offer(id, info.k, info.kind, info.y, info.title)
        }
        for (id, k) in reg where vod.watched.contains(id) || vod.resume[id] != nil { offer(id, k, "e", "", "") }
        save()
        await push()
        return sent
    }

    private func apply(_ id: String, _ e: Entry) {
        let vod = VODLibrary.shared
        if e.k.hasPrefix("s|") {
            vod.applyHistory(seriesId: id, fav: e.f, lastAt: (e.n ?? "").isEmpty ? nil : e.t)
        } else {
            vod.applyHistory(id: id, t: e.t, watchedAt: e.w ?? 0, position: e.p ?? 0, duration: e.d ?? 0, fav: e.f)
        }
    }
    private func applyAll() {
        applying = true
        for e in known.values { for id in ids(for: e) { apply(id, e) } }
        applying = false
        save()
    }
    /// First time: send this TV's movie history (episodes follow when their series is opened)
    private func seedMovies() {
        guard !defaults.bool(forKey: "hist.seeded"), Portal.shared.linked, !idKey.isEmpty else { return }
        let vod = VODLibrary.shared
        for id in vod.watched.union(vod.resume.keys).union(vod.favs) {
            if let info = idKey[id], known[info.k] == nil { queue(entry(id, k: info.k, kind: info.kind, y: info.y, title: info.title)) }
        }
        defaults.set(true, forKey: "hist.seeded")
    }
    private func save() {
        if let d = try? JSONEncoder().encode(known) { defaults.set(d, forKey: "hist.known") }
        defaults.set(since, forKey: "hist.since")
        VODLibrary.shared.commitHistory()
    }
}
