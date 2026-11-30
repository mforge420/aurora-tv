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
