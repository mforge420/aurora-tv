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

    fileprivate func api(_ action: String?, _ extra: [URLQueryItem] = []) async throws -> Any {
        guard var c = URLComponents(string: base + "/player_api.php") else { throw AppError("That server address isn't valid") }
        var q = [URLQueryItem(name: "username", value: user), URLQueryItem(name: "password", value: pass)]
        if let a = action { q.append(URLQueryItem(name: "action", value: a)) }
        c.queryItems = q + extra
        guard let url = c.url else { throw AppError("That server address isn't valid") }
        let data = try await Net.data(url)
        do { return try JSONSerialization.jsonObject(with: data, options: [.fragmentsAllowed]) }
        catch { throw AppError("The provider sent an unexpected reply") }
    }

    fileprivate func pathPart(_ s: String) -> String { s.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed.subtracting(CharacterSet(charactersIn: "/"))) ?? s }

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

// MARK: movies & series
extension XtreamClient {
    private func categories(_ action: String) async -> ([String: String], [String]) {
        let list = (try? await api(action)) as? [[String: Any]] ?? []
        var names: [String: String] = [:], order: [String] = []
        for c in list { let n = jstr(c["category_name"]); names[jstr(c["category_id"])] = n; order.append(n) }
        return (names, order)
    }

    func loadMovies(sourceId: String) async throws -> ([Movie], [String]) {
        let u = pathPart(user), p = pathPart(pass)
        let (mc, mo) = await categories("get_vod_categories")
        guard let vods = (try await api("get_vod_streams")) as? [[String: Any]] else { throw AppError("The provider sent no movie list") }
        let movies: [Movie] = vods.enumerated().map { i, v in
            let sid = Int(jstr(v["stream_id"])) ?? i
            let ext = nonEmpty(jstr(v["container_extension"])) ?? "mp4"
            return Movie(id: "\(sourceId):m\(sid)", streamId: sid, name: jstr(v["name"]).trimmingCharacters(in: .whitespaces),
                         group: mc[jstr(v["category_id"])] ?? "Other", poster: nonEmpty(jstr(v["stream_icon"])),
                         rating: Self.rating(v), added: Double(jstr(v["added"])), year: nonEmpty(jstr(v["year"])),
                         url: "\(base)/movie/\(u)/\(p)/\(sid).\(ext)", sourceId: sourceId)
        }
        return (movies, mo)
    }

    func loadSeries(sourceId: String) async throws -> ([Series], [String]) {
        let (sc, so) = await categories("get_series_categories")
        guard let sers = (try await api("get_series")) as? [[String: Any]] else { throw AppError("The provider sent no series list") }
        let series: [Series] = sers.enumerated().map { i, v in
            let sid = Int(jstr(v["series_id"])) ?? i
            return Series(id: "\(sourceId):s\(sid)", seriesId: sid, name: jstr(v["name"]).trimmingCharacters(in: .whitespaces),
                          group: sc[jstr(v["category_id"])] ?? "Other", poster: nonEmpty(jstr(v["cover"])),
                          rating: Self.rating(v), added: Double(jstr(v["last_modified"])),
                          year: nonEmpty(String(jstr(v["releaseDate"]).prefix(4))), plot: nonEmpty(jstr(v["plot"])), sourceId: sourceId)
        }
        return (series, so)
    }

    /// 0–10 rating (from "rating", else "rating_5based" × 2); nil when missing, zero, or exactly 10 —
    /// many panels fill in 10 (or 5 of 5) for titles they have no rating for.
    static func rating(_ v: [String: Any]) -> Double? {
        if let r = Double(jstr(v["rating"])), r > 0, r < 10 { return r }
        if let r = Double(jstr(v["rating_5based"])), r > 0, r < 5 { return r * 2 }
        return nil
    }
    /// Rating text from a detail page, without the placeholder 10s
    static func ratingText(_ v: Any?) -> String? {
        guard let r = Double(jstr(v)), r > 0, r < 10 else { return nil }
        return String(format: "%.1f", r)
    }

    private static func dict(_ v: Any?) -> [String: Any] {
        if let d = v as? [String: Any] { return d }
        if let s = v as? String, let data = s.data(using: .utf8), let d = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] { return d }
        return [:]
    }
    private static func firstString(_ v: Any?) -> String? {
        if let a = v as? [Any] { return a.compactMap { nonEmpty(jstr($0)) }.first }
        return nonEmpty(jstr(v))
    }

    func movieDetail(_ m: Movie) async -> VODDetail {
        guard let id = m.streamId, let r = try? await api("get_vod_info", [URLQueryItem(name: "vod_id", value: String(id))]) as? [String: Any] else { return VODDetail() }
        let i = Self.dict(r["info"])
        return VODDetail(plot: nonEmpty(jstr(i["plot"])) ?? nonEmpty(jstr(i["description"])), backdrop: Self.firstString(i["backdrop_path"]),
                         genre: nonEmpty(jstr(i["genre"])), cast: nonEmpty(jstr(i["cast"])) ?? nonEmpty(jstr(i["actors"])),
                         director: nonEmpty(jstr(i["director"])), year: nonEmpty(String(jstr(i["releasedate"]).prefix(4))),
                         duration: nonEmpty(jstr(i["duration"])), rating: Self.ratingText(i["rating"]))
    }

    func seriesDetail(_ s: Series) async -> VODDetail {
        guard let sid = s.seriesId, let r = try? await api("get_series_info", [URLQueryItem(name: "series_id", value: String(sid))]) as? [String: Any] else { return VODDetail() }
        let info = Self.dict(r["info"])
        let u = pathPart(user), p = pathPart(pass)
        var eps: [Episode] = []
        func add(_ e: [String: Any], season hint: Int?) {
            let id = jstr(e["id"])
            guard !id.isEmpty else { return }
            let i = Self.dict(e["info"])
            let season = Int(jstr(e["season"])) ?? hint ?? 1
            let num = Int(jstr(e["episode_num"])) ?? (eps.filter { $0.season == season }.count + 1)
            let ext = nonEmpty(jstr(e["container_extension"])) ?? "mp4"
            eps.append(Episode(id: "\(s.id):\(id)", season: season, number: num,
                               title: nonEmpty(jstr(e["title"])) ?? "Episode \(num)",
                               url: "\(base)/series/\(u)/\(p)/\(id).\(ext)",
                               still: nonEmpty(jstr(i["movie_image"])) ?? nonEmpty(jstr(i["cover_big"])) ?? Self.firstString(i["backdrop_path"]),
                               plot: nonEmpty(jstr(i["plot"])) ?? nonEmpty(jstr(i["description"])) ?? nonEmpty(jstr(i["overview"])),
                               duration: nonEmpty(jstr(i["duration"])),
                               aired: nonEmpty(jstr(i["air_date"])) ?? nonEmpty(jstr(i["releasedate"])) ?? nonEmpty(jstr(i["release_date"]))
                                   ?? nonEmpty(jstr(e["air_date"])) ?? nonEmpty(jstr(e["releasedate"]))))
        }
        if let d = r["episodes"] as? [String: Any] {
            for (k, v) in d { for e in v as? [[String: Any]] ?? [] { add(e, season: Int(k)) } }
        } else if let a = r["episodes"] as? [Any] {
            for (n, v) in a.enumerated() {
                if let list = v as? [[String: Any]] { for e in list { add(e, season: n + 1) } }
                else if let e = v as? [String: Any] { add(e, season: nil) }
            }
        }
        eps.sort { ($0.season, $0.number) < ($1.season, $1.number) }
        return VODDetail(plot: nonEmpty(jstr(info["plot"])) ?? s.plot, backdrop: Self.firstString(info["backdrop_path"]),
                         genre: nonEmpty(jstr(info["genre"])), cast: nonEmpty(jstr(info["cast"])), director: nonEmpty(jstr(info["director"])),
                         year: nonEmpty(String(jstr(info["releaseDate"]).prefix(4))) ?? s.year, duration: nil,
                         rating: Self.ratingText(info["rating"]), episodes: eps)
    }
}
