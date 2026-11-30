import Foundation

/// M3U playlist → live channels (movies/series links are skipped in this version)
enum M3U {
    static func parse(_ text: String, sourceId: String) -> Catalog {
        var out: [Channel] = []
        var order: [String] = []
        var seen = Set<String>()
        var pending: (name: String, group: String, logo: String?, epg: String?)? = nil
        var idx = 0
        var guide: String? = nil
        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTM3U") {
                guide = (attr(line, "url-tvg") ?? attr(line, "x-tvg-url"))?.components(separatedBy: ",").first?.trimmingCharacters(in: .whitespaces)
            } else if line.hasPrefix("#EXTINF") {
                pending = (name(line), attr(line, "group-title") ?? "Other", attr(line, "tvg-logo"), attr(line, "tvg-id"))
            } else if !line.isEmpty, !line.hasPrefix("#"), let p = pending {
                pending = nil
                let lower = line.lowercased()
                if lower.contains("/movie/") || lower.contains("/series/") || lower.hasSuffix(".mp4") || lower.hasSuffix(".mkv") || lower.hasSuffix(".avi") { return }
                idx += 1
                let g = p.group.isEmpty ? "Other" : p.group
                if !seen.contains(g) { seen.insert(g); order.append(g) }
                out.append(Channel(id: "\(sourceId):\(idx)", num: idx, name: p.name, group: g, logo: p.logo.flatMap(nonEmpty), url: line, epgId: p.epg.flatMap(nonEmpty), streamId: nil, sourceId: sourceId))
            }
        }
        return Catalog(channels: out, groupOrder: order, epgUrl: guide.flatMap(nonEmpty))
    }

    /// Movies and series from an M3U playlist (episodes grouped by "Show S01 E02" names)
    static func parseVOD(_ text: String, sourceId: String) -> VODCatalog {
        var movies: [Movie] = [], movieOrder: [String] = [], seriesOrder: [String] = []
        var seenM = Set<String>(), seenS = Set<String>()
        var shows: [String: Series] = [:], showOrder: [String] = []
        var pending: (name: String, group: String, logo: String?)? = nil
        var idx = 0
        let re = try! NSRegularExpression(pattern: "(?i)^(.*?)[\\s._-]*S(\\d{1,3})[\\s._-]*E(\\d{1,4})")
        text.enumerateLines { raw, _ in
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix("#EXTINF") { pending = (name(line), attr(line, "group-title") ?? "Other", attr(line, "tvg-logo")); return }
            guard !line.isEmpty, !line.hasPrefix("#"), let p = pending else { return }
            pending = nil
            let lower = line.lowercased()
            let isSeries = lower.contains("/series/")
            let isMovie = lower.contains("/movie/") || [".mp4", ".mkv", ".avi", ".mov", ".m4v"].contains { lower.hasSuffix($0) }
            guard isSeries || isMovie else { return }
            idx += 1
            let g = p.group.isEmpty ? "Other" : p.group
            if isSeries {
                var show = p.name, season = 1, number = 0
                let ns = p.name as NSString
                if let m = re.firstMatch(in: p.name, range: NSRange(location: 0, length: ns.length)) {
                    show = ns.substring(with: m.range(at: 1)).trimmingCharacters(in: .whitespaces)
                    season = Int(ns.substring(with: m.range(at: 2))) ?? 1
                    number = Int(ns.substring(with: m.range(at: 3))) ?? 0
                }
                if show.isEmpty { show = p.name }
                let key = g + "|" + show
                if shows[key] == nil {
                    shows[key] = Series(id: "\(sourceId):s\(showOrder.count + 1)", seriesId: nil, name: show, group: g, poster: p.logo.flatMap(nonEmpty),
                                        rating: nil, added: nil, year: nil, plot: nil, sourceId: sourceId, episodes: [])
                    showOrder.append(key)
                    if !seenS.contains(g) { seenS.insert(g); seriesOrder.append(g) }
                }
                let sid = shows[key]!.id
                let n = number > 0 ? number : (shows[key]!.episodes?.count ?? 0) + 1
                shows[key]!.episodes!.append(Episode(id: "\(sid):\(idx)", season: season, number: n, title: p.name, url: line, still: p.logo.flatMap(nonEmpty), plot: nil, duration: nil))
            } else {
                if !seenM.contains(g) { seenM.insert(g); movieOrder.append(g) }
                movies.append(Movie(id: "\(sourceId):m\(idx)", streamId: nil, name: p.name, group: g, poster: p.logo.flatMap(nonEmpty), rating: nil, added: nil, year: nil, url: line, sourceId: sourceId))
            }
        }
        let series = showOrder.compactMap { shows[$0] }.map { s -> Series in
            var s = s; s.episodes = s.episodes?.sorted { ($0.season, $0.number) < ($1.season, $1.number) }; return s
        }
        return VODCatalog(movies: movies, series: series, movieOrder: movieOrder, seriesOrder: seriesOrder, updated: Date().timeIntervalSince1970)
    }

    /// Channel name: text after the first comma that is outside quotes
    private static func name(_ l: String) -> String {
        var inQuote = false
        var i = l.startIndex
        while i < l.endIndex {
            let c = l[i]
            if c == "\"" { inQuote.toggle() }
            else if c == ",", !inQuote { return String(l[l.index(after: i)...]).trimmingCharacters(in: .whitespaces) }
            i = l.index(after: i)
        }
        return "Channel"
    }

    private static func attr(_ l: String, _ key: String) -> String? {
        guard let r = l.range(of: key + "=\"") else { return nil }
        guard let end = l[r.upperBound...].firstIndex(of: "\"") else { return nil }
        return String(l[r.upperBound..<end])
    }
}
