import Foundation

/// Channel-name matching key, same rules as the Android app ("UK| BBC One HD" → "bbcone")
enum NameKey {
    private static let brackets = try! NSRegularExpression(pattern: "\\[[^\\]]*\\]|\\([^)]*\\)")
    private static let quality = try! NSRegularExpression(pattern: "\\b(fhd|uhd|hd|sd|4k|hevc|h265|backup|raw|\\d{3,4}p)\\b")
    private static let prefix = try! NSRegularExpression(pattern: "^[a-z]{2,3}\\s*[|:\\-]\\s*")
    static func of(_ s: String) -> String {
        var t = s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
        for re in [brackets, quality] { t = re.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: " ") }
        t = prefix.stringByReplacingMatches(in: t, range: NSRange(t.startIndex..., in: t), withTemplate: "")
        return String(String.UnicodeScalarView(t.unicodeScalars.filter { ($0 >= "a" && $0 <= "z") || ($0 >= "0" && $0 <= "9") }))
    }
}

/// "20261120013000 +0100" → minutes since 1970 (UTC). Fast: guides have hundreds of thousands of these.
enum XMLTVTime {
    static func minutes(_ s: String?) -> Int32 {
        guard let s else { return 0 }
        let u = Array(s.utf8)
        guard u.count >= 12 else { return 0 }
        func num(_ a: Int, _ n: Int) -> Int {
            var v = 0
            for i in a..<(a + n) { let c = Int(u[i]) - 48; if c < 0 || c > 9 { return -1 }; v = v * 10 + c }
            return v
        }
        let y = num(0, 4), mo = num(4, 2), d = num(6, 2), h = num(8, 2), mi = num(10, 2)
        guard y > 0, mo >= 1, mo <= 12, d >= 1, h >= 0, mi >= 0 else { return 0 }
        var off = 0
        if let i = u.firstIndex(where: { $0 == 43 || $0 == 45 }), i >= 12, u.count >= i + 5 {
            let hh = num(i + 1, 2), mm = num(i + 3, 2)
            if hh >= 0 && mm >= 0 { off = (hh * 60 + mm) * (u[i] == 45 ? -1 : 1) }
        }
        return Int32(daysFromCivil(y, mo, d) * 1440 + h * 60 + mi - off)
    }
    private static func daysFromCivil(_ y0: Int, _ m: Int, _ d: Int) -> Int {
        let y = m <= 2 ? y0 - 1 : y0
        let era = (y >= 0 ? y : y - 399) / 400
        let yoe = y - era * 400
        let doy = (153 * (m + (m > 2 ? -3 : 9)) + 2) / 5 + d - 1
        let doe = yoe * 365 + yoe / 4 - yoe / 100 + doy
        return era * 146097 + doe - 719468
    }
}

/// Compact guide for one playlist: every text once, programmes as 4 numbers
/// [start minute, stop minute, title index, description index].
struct EPGData: Codable {
    var strings: [String]
    var progs: [String: [Int32]]     // guide channel id → programmes
    var map: [String: String]        // our channel id → guide channel id
    var updated: Double              // seconds since 1970
    var url: String
    var guideChannels: Int
}

/// Streaming XMLTV reader. Keeps only channels of the playlist (by guide id or any display name)
/// and a window of now-6 h … now+4 days.
final class XMLTVParser: NSObject, XMLParserDelegate {
    private let wantIds: Set<String>
    private let wantNames: Set<String>
    private let from: Int32, to: Int32
    private var chanNames: [String: [String]] = [:]
    private var accepted: [String: Bool] = [:]
    private var strings: [String] = [""]
    private var strIdx: [String: Int32] = ["": 0]
    private var progs: [String: [Int32]] = [:]
    private var inChannel: String?
    private var names: [String] = []
    private var prog: (ch: String, start: Int32, stop: Int32)?
    private var title = "", desc = ""
    private var field: String?
    private var text = ""

    private init(catalog: Catalog) {
        wantIds = Set(catalog.channels.compactMap { $0.epgId?.lowercased() })
        wantNames = Set(catalog.channels.map { NameKey.of($0.name) })
        let now = Int32(Date().timeIntervalSince1970 / 60)
        from = now - 6 * 60
        to = now + 4 * 1440
    }

    static func parse(fileURL: URL, catalog: Catalog, url: String) throws -> EPGData {
        guard let stream = InputStream(url: fileURL) else { throw AppError("Couldn't open the guide file") }
        let me = XMLTVParser(catalog: catalog)
        let xp = XMLParser(stream: stream)
        xp.delegate = me
        xp.shouldResolveExternalEntities = false
        let ok = xp.parse()
        if !ok && me.progs.isEmpty { throw AppError("The guide file couldn't be read") }
        return me.finish(catalog: catalog, url: url)
    }

    private func intern(_ s: String) -> Int32 {
        if let i = strIdx[s] { return i }
        let i = Int32(strings.count)
        strings.append(s)
        strIdx[s] = i
        return i
    }

    private func accept(_ ch: String) -> Bool {
        if let v = accepted[ch] { return v }
        var v = wantIds.contains(ch.lowercased())
        if !v { v = (chanNames[ch] ?? []).contains { wantNames.contains(NameKey.of($0)) } }
        if !v, let dot = ch.lastIndex(of: ".") { v = wantNames.contains(NameKey.of(String(ch[..<dot]))) }
        accepted[ch] = v
        return v
    }

    func parser(_ parser: XMLParser, didStartElement el: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        switch el {
        case "channel":
            inChannel = a["id"]; names = []
        case "display-name":
            field = inChannel != nil ? el : nil; text = ""
        case "programme":
            let ch = a["channel"] ?? ""
            let s = XMLTVTime.minutes(a["start"])
            var e = XMLTVTime.minutes(a["stop"])
            if e <= s { e = s + 60 }
            prog = (s > 0 && e > from && s < to && accept(ch)) ? (ch, s, e) : nil
            title = ""; desc = ""
        case "title", "desc":
            field = prog != nil ? el : nil; text = ""
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters s: String) { if field != nil { text += s } }
    func parser(_ parser: XMLParser, foundCDATA d: Data) { if field != nil, let s = String(data: d, encoding: .utf8) { text += s } }

    func parser(_ parser: XMLParser, didEndElement el: String, namespaceURI: String?, qualifiedName: String?) {
        switch el {
        case "display-name":
            if field != nil { let n = text.trimmingCharacters(in: .whitespacesAndNewlines); if !n.isEmpty { names.append(n) } }
            field = nil
        case "channel":
            if let id = inChannel { chanNames[id] = names }
            inChannel = nil
        case "title":
            if field != nil, title.isEmpty { title = text.trimmingCharacters(in: .whitespacesAndNewlines) }
            field = nil
        case "desc":
            if field != nil, desc.isEmpty { desc = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(220)) }
            field = nil
        case "programme":
            if let p = prog { progs[p.ch, default: []].append(contentsOf: [p.start, p.stop, intern(title), intern(desc)]) }
            prog = nil
        default: break
        }
    }

    private func finish(catalog: Catalog, url: String) -> EPGData {
        // sort each channel's programmes, drop duplicates
        for (k, a) in progs {
            let n = a.count / 4
            let order = (0..<n).sorted { a[$0 * 4] < a[$1 * 4] }
            var out: [Int32] = []
            out.reserveCapacity(a.count)
            var last: Int32 = -1
            for r in order where a[r * 4] != last {
                last = a[r * 4]
                out.append(contentsOf: a[(r * 4)..<(r * 4 + 4)])
            }
            progs[k] = out
        }
        // our channels → guide channels: guide id first, then names (other display names win)
        var byLower: [String: String] = [:]
        for k in progs.keys { byLower[k.lowercased()] = k }
        var byName: [String: String] = [:]
        for (id, ns) in chanNames where progs[id] != nil {
            if let first = ns.first { let key = NameKey.of(first); if byName[key] == nil { byName[key] = id } }
            for n in ns.dropFirst() { byName[NameKey.of(n)] = id }
        }
        var map: [String: String] = [:]
        for c in catalog.channels {
            if let e = c.epgId?.lowercased(), let k = byLower[e] { map[c.id] = k }
            else if let k = byName[NameKey.of(c.name)] { map[c.id] = k }
        }
        return EPGData(strings: strings, progs: progs, map: map, updated: Date().timeIntervalSince1970, url: url, guideChannels: progs.count)
    }
}

/// The TV guide of the playlist being watched
@MainActor
final class EPGStore: ObservableObject {
    static let shared = EPGStore()
    @Published private(set) var version = 0
    @Published private(set) var status: String?
    private var current: (sourceId: String, data: EPGData)?
    private var loading: Set<String> = []

    var matchedChannels: Int { current?.data.map.count ?? 0 }
    /// Guide data of the active playlist (value copy; cheap) for background scans
    var data: EPGData? { current?.data }

    static func guideURL(_ s: Source, _ c: Catalog) -> String? {
        if !s.epgUrl.isEmpty { return s.epgUrl }
        if s.type == .xtream {
            let x = XtreamClient(source: s)
            var comp = URLComponents(string: x.base + "/xmltv.php")
            comp?.queryItems = [URLQueryItem(name: "username", value: x.user), URLQueryItem(name: "password", value: x.pass)]
            return comp?.url?.absoluteString
        }
        return c.epgUrl
    }

    func programmes(for ch: Channel, from: Date, to: Date) -> [Programme] {
        guard let c = current, c.sourceId == ch.sourceId, let key = c.data.map[ch.id], let a = c.data.progs[key] else { return [] }
        let f = Int32(from.timeIntervalSince1970 / 60), t = Int32(to.timeIntervalSince1970 / 60)
        var lo = 0, hi = a.count / 4
        while lo < hi { let mid = (lo + hi) / 2; if a[mid * 4 + 1] <= f { lo = mid + 1 } else { hi = mid } }
        var out: [Programme] = []
        var i = lo
        while i < a.count / 4 {
            let s = a[i * 4]
            if s >= t { break }
            out.append(Programme(title: c.data.strings[Int(a[i * 4 + 2])], start: Date(timeIntervalSince1970: TimeInterval(s) * 60),
                                 stop: Date(timeIntervalSince1970: TimeInterval(a[i * 4 + 1]) * 60), desc: c.data.strings[Int(a[i * 4 + 3])]))
            i += 1
        }
        return out
    }

    /// Load the cached guide for this playlist, and download a fresh one when it's 12 h old (or the URL changed)
    func ensure(_ s: Source, _ cat: Catalog, force: Bool = false) async {
        guard let url = Self.guideURL(s, cat) else {
            if current?.sourceId == s.id || current == nil { current = nil; version += 1 }
            return
        }
        if current?.sourceId != s.id || current?.data.url != url {
            let cached = await Self.readCache(s.id)
            current = (cached?.url == url) ? (s.id, cached!) : nil
            version += 1
        }
        let fresh = current.map { Date().timeIntervalSince1970 - $0.data.updated < 12 * 3600 } ?? false
        if (fresh && !force) || loading.contains(s.id) { return }
        loading.insert(s.id)
        defer { loading.remove(s.id); status = nil }
        status = "Updating TV guide…"
        do {
            let d = try await Self.download(url: url, catalog: cat)
            await Self.writeCache(s.id, d)
            if Library.shared.active?.id == s.id { current = (s.id, d); version += 1 }
        } catch {
            Library.shared.show("TV guide (\(s.name)): \(error.localizedDescription)")
        }
    }

    private static let downloads: URLSession = {
        let c = URLSessionConfiguration.default
        c.timeoutIntervalForRequest = 60
        c.timeoutIntervalForResource = 900
        c.httpAdditionalHeaders = ["User-Agent": "LumoraTV/1.0 (AppleTV)"]
        return URLSession(configuration: c)
    }()

    nonisolated static func download(url: String, catalog: Catalog) async throws -> EPGData {
        guard let u = URL(string: url) else { throw AppError("The guide address isn't valid") }
        let (tmp, resp) = try await downloads.download(from: u)
        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw AppError("download failed (\(h.statusCode))") }
        let fm = FileManager.default
        let raw = fm.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString)")
        try fm.moveItem(at: tmp, to: raw)
        defer { try? fm.removeItem(at: raw) }
        return try await Task.detached(priority: .utility) { () throws -> EPGData in
            var xml = raw
            if Gzip.isGzip(raw) {
                xml = fm.temporaryDirectory.appendingPathComponent("guide-\(UUID().uuidString).xml")
                try Gzip.decompress(raw, to: xml)
            }
            defer { if xml != raw { try? fm.removeItem(at: xml) } }
            let d = try XMLTVParser.parse(fileURL: xml, catalog: catalog, url: url)
            if d.progs.isEmpty { throw AppError("the guide has no programmes for your channels") }
            return d
        }.value
    }

    nonisolated static func cacheURL(_ id: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("epg-\(id).plist")
    }
    nonisolated static func readCache(_ id: String) async -> EPGData? {
        await Task.detached(priority: .userInitiated) {
            guard let d = try? Data(contentsOf: cacheURL(id)) else { return nil }
            return try? PropertyListDecoder().decode(EPGData.self, from: d)
        }.value
    }
    nonisolated static func writeCache(_ id: String, _ e: EPGData) async {
        await Task.detached(priority: .utility) {
            let enc = PropertyListEncoder(); enc.outputFormat = .binary
            if let d = try? enc.encode(e) { try? d.write(to: cacheURL(id), options: .atomic) }
        }.value
    }
}
