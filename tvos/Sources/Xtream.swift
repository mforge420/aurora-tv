import Foundation

/// Xtream Codes API: live categories + streams, short EPG (now / next)
struct XtreamClient {
    let base: String
    let user: String
    let pass: String

    init(source: Source) {
        var s = source.server.trimmingCharacters(in: .whitespacesAndNewlines)
        if !s.lowercased().hasPrefix("http") { s = "http://" + s }
        while s.hasSuffix("/") { s.removeLast() }
        base = s; user = source.user; pass = source.pass
    }

    private func api(_ action: String?, _ extra: [URLQueryItem] = []) async throws -> Any {
        guard var c = URLComponents(string: base + "/player_api.php") else { throw AppError("That server address isn't valid") }
        var q = [URLQueryItem(name: "username", value: user), URLQueryItem(name: "password", value: pass)]
        if let a = action { q.append(URLQueryItem(name: "action", value: a)) }
        c.queryItems = q + extra
        guard let url = c.url else { throw AppError("That server address isn't valid") }
        let data = try await Net.data(url)
        do { return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { throw AppError("The provider sent an unexpected reply") }
    }

    private func pathPart(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s }

    func loadLive(sourceId: String) async throws -> Catalog {
        let info = try await api(nil)
        if let d = info as? [String: Any], let ui = d["user_info"] as? [String: Any], jstr(ui["auth"]) == "0" {
            throw AppError("Wrong username or password")
        }
        let cats = (try await api("get_live_categories")) as? [[String: Any]] ?? []
        var catName: [String: String] = [:]
        var order: [String] = []
        for c in cats {
            let n = jstr(c["category_name"])
            catName[jstr(c["category_id"])] = n
            order.append(n)
        }
        guard let streams = (try await api("get_live_streams")) as? [[String: Any]] else {
            throw AppError("The provider sent no channel list")
        }
        var out: [Channel] = []
        out.reserveCapacity(streams.count)
        let u = pathPart(user), p = pathPart(pass)
        for (i, s) in streams.enumerated() {
            let sid = Int(jstr(s["stream_id"])) ?? i
            out.append(Channel(
                id: "\(sourceId):\(sid)",
                num: Int(jstr(s["num"])) ?? (i + 1),
                name: jstr(s["name"]).trimmingCharacters(in: .whitespaces),
                group: catName[jstr(s["category_id"])] ?? "Other",
                logo: nonEmpty(jstr(s["stream_icon"])),
                url: "\(base)/live/\(u)/\(p)/\(sid).m3u8",
                epgId: nonEmpty(jstr(s["epg_channel_id"])),
                streamId: sid,
                sourceId: sourceId))
        }
        return Catalog(channels: out, groupOrder: order)
    }

    /// A few programmes from now (titles/descriptions are base64 in this API)
    func shortEPG(streamId: Int) async throws -> [Programme] {
        let r = try await api("get_short_epg", [URLQueryItem(name: "stream_id", value: String(streamId)), URLQueryItem(name: "limit", value: "4")])
        guard let d = r as? [String: Any], let list = d["epg_listings"] as? [[String: Any]] else { return [] }
        func b64(_ s: String) -> String {
            if let data = Data(base64Encoded: s), let t = String(data: data, encoding: .utf8) { return t }
            return s
        }
        return list.compactMap { e in
            guard let a = Double(jstr(e["start_timestamp"])), let b = Double(jstr(e["stop_timestamp"])) else { return nil }
            return Programme(title: b64(jstr(e["title"])), start: Date(timeIntervalSince1970: a), stop: Date(timeIntervalSince1970: b), desc: b64(jstr(e["description"])))
        }.sorted { $0.start < $1.start }
    }
}
