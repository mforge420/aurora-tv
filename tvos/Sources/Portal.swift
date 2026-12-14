import Foundation
import UIKit

/// Remote management by the Lumora website: pairing code, playlists (with hidden categories and
/// category order), commands, status reports. Same API as the Android app.
@MainActor
final class Portal: ObservableObject {
    static let shared = Portal()
    enum Status: Equatable { case off, connecting, pairing(code: String), paired(name: String), error(String) }
    @Published var status: Status = .off

    private let d = UserDefaults.standard
    private let defaultURL = "https://lumora-tv.dforge.workers.dev"
    var base: String { d.string(forKey: "portal.url") ?? defaultURL }
    private var token: String? {
        get { d.string(forKey: "portal.token") }
        set { d.set(newValue, forKey: "portal.token") }
    }
    private var claimed: Bool {
        get { d.bool(forKey: "portal.claimed") }
        set { d.set(newValue, forKey: "portal.claimed") }
    }
    private var loop: Task<Void, Never>?
    private var done: [String] = []
    private var failed: [String: (Double, String)] = [:]
    var enabled: Bool { token != nil }

    func start() {
        guard enabled, loop == nil else { return }
        if claimed { status = .paired(name: d.string(forKey: "portal.name") ?? "this TV") }
        loop = Task { [weak self] in
            while !Task.isCancelled {
                await self?.sync()
                try? await Task.sleep(for: .seconds(30))
            }
        }
    }

    func enable() async {
        status = .connecting
        do {
            let (j, code) = try await request("POST", "/api/device/register", body: info(), auth: false)
            guard code < 300, let t = j["token"] as? String else { throw AppError(j["error"] as? String ?? "The website didn't answer") }
            token = t
            claimed = false
            status = .pairing(code: j["code"] as? String ?? "")
            start()
        } catch {
            status = .error(error.localizedDescription)
        }
    }

    func disable() {
        loop?.cancel(); loop = nil
        token = nil; claimed = false
        status = .off
        let lib = Library.shared
        for i in lib.sources.indices { lib.sources[i].remoteId = nil; lib.sources[i].remoteUpdated = nil }
        lib.saveSources()
    }

    func sync() async {
        guard enabled else { return }
        do {
            let (j, code) = try await request("GET", "/api/device/sync", body: nil)
            if code == 401 { disable(); Library.shared.show("This TV was unpaired from the website"); return }
            guard (j["claimed"] as? Bool) == true else { status = .pairing(code: j["code"] as? String ?? ""); return }
            if !claimed { claimed = true; await adopt() }
            let name = j["name"] as? String ?? "this TV"
            d.set(name, forKey: "portal.name")
            status = .paired(name: name)
            await apply(j["playlists"] as? [[String: Any]] ?? [])
            for c in j["commands"] as? [[String: Any]] ?? [] { await run(c) }
            await report()
        } catch {
            if case .paired = status {} else { status = .error("Can't reach the website") }
        }
    }

    // MARK: playlists from the website
    private func apply(_ list: [[String: Any]]) async {
        let lib = Library.shared
        let ids = Set(list.compactMap { $0["id"] as? String })
        // playlists merged on the website keep their old id as an alias
        for i in lib.sources.indices {
            guard let rid = lib.sources[i].remoteId, !ids.contains(rid) else { continue }
            if let to = list.first(where: { ($0["aliases"] as? [String] ?? []).contains(rid) }), let tid = to["id"] as? String,
               !lib.sources.contains(where: { $0.remoteId == tid }) {
                lib.sources[i].remoteId = tid
                lib.sources[i].remoteUpdated = 0
            }
        }
        for s in lib.sources where s.remoteId != nil && !ids.contains(s.remoteId!) { lib.remove(s.id) }
        for p in list {
            guard let rid = p["id"] as? String else { continue }
            let updated = (p["updated"] as? NSNumber)?.doubleValue ?? 0
            let type: SourceType = (p["type"] as? String) == "m3u" ? .m3u : .xtream
            let server = jstr(p["server"]), url = jstr(p["url"])
            var def = Source(id: Library.newId(),
                             name: nonEmpty(jstr(p["name"])) ?? hostOf(type == .xtream ? server : url),
                             type: type, server: server, user: jstr(p["user"]), pass: jstr(p["pass"]), url: url,
                             epgUrl: jstr(p["epgUrl"]), remoteId: rid, remoteUpdated: updated,
                             hiddenLive: (p["hidden"] as? [String: Any])?["live"] as? [String] ?? [],
                             orderLive: (p["order"] as? [String: Any])?["live"] as? [String] ?? [],
                             hiddenMovies: (p["hidden"] as? [String: Any])?["movies"] as? [String],
                             hiddenSeries: (p["hidden"] as? [String: Any])?["series"] as? [String],
                             orderMovies: (p["order"] as? [String: Any])?["movies"] as? [String],
                             orderSeries: (p["order"] as? [String: Any])?["series"] as? [String],
                             langs: p["langs"] as? [String] ?? [])
            if let cur = lib.sources.first(where: { $0.remoteId == rid }) {
                guard updated > (cur.remoteUpdated ?? 0) else { continue }
                let norm = { (s: String) in s.lowercased().replacingOccurrences(of: "https://", with: "").replacingOccurrences(of: "http://", with: "").trimmingCharacters(in: CharacterSet(charactersIn: "/ ")) }
                let creds = cur.type != def.type || norm(cur.server) != norm(def.server) || cur.user != def.user || cur.pass != def.pass || cur.url != def.url
                def.id = cur.id; def.updated = cur.updated; def.liveCount = cur.liveCount
                let langsChanged = (cur.langs ?? []) != (def.langs ?? [])
                lib.update(def)
                if langsChanged { VODLibrary.shared.playlistSettingsChanged() }
                if creds { try? await lib.refresh(def) }
            } else {
                if let f = failed[rid], f.0 == updated { continue }   // same details failed before: wait for an edit
                do { try await lib.add(def, activate: lib.sources.isEmpty); failed[rid] = nil }
                catch { failed[rid] = (updated, error.localizedDescription) }
            }
        }
    }

    /// First sync after pairing: hand over playlists added on the TV so the website manages them
    private func adopt() async {
        let lib = Library.shared
        let mine = lib.sources.filter { $0.remoteId == nil }
        guard !mine.isEmpty else { return }
        let pls: [[String: Any]] = mine.map { ["localId": $0.id, "name": $0.name, "type": $0.type.rawValue, "server": $0.server, "user": $0.user, "pass": $0.pass, "url": $0.url, "epgUrl": $0.epgUrl] }
        guard let (j, _) = try? await request("POST", "/api/device/adopt", body: ["playlists": pls]) else { return }
        for l in j["linked"] as? [[String: Any]] ?? [] {
            if let lid = l["localId"] as? String, let id = l["id"] as? String, let i = lib.sources.firstIndex(where: { $0.id == lid }) {
                lib.sources[i].remoteId = id
                lib.sources[i].remoteUpdated = Date().timeIntervalSince1970 * 1000
            }
        }
        lib.saveSources()
    }

    private func run(_ c: [String: Any]) async {
        let lib = Library.shared
        let type = c["type"] as? String ?? ""
        let payload = c["payload"] as? String ?? ""
        switch type {
        case "refresh": lib.show("Refreshing playlists…"); await lib.refreshAll()
        case "message": lib.show(payload)
        case "activate": if let s = lib.sources.first(where: { $0.remoteId == payload }) { lib.setActive(s.id); lib.show("Now watching: \(s.name)") }
        default: break   // refreshEpg / checkUpdate / reload: not needed on Apple TV yet
        }
        if let id = c["id"] as? String { done.append(id) }
    }

    private func report() async {
        let lib = Library.shared
        var pls: [[String: Any]] = lib.sources.compactMap { s in
            guard let rid = s.remoteId else { return nil }
            return ["remoteId": rid, "name": s.name, "counts": ["live": s.liveCount ?? 0, "movies": 0, "series": 0], "updated": s.updated ?? 0]
        }
        for (rid, f) in failed where !pls.contains(where: { ($0["remoteId"] as? String) == rid }) { pls.append(["remoteId": rid, "error": f.1]) }
        let local = lib.sources.filter { $0.remoteId == nil }.map { ["name": $0.name, "type": $0.type.rawValue] }
        let body: [String: Any] = info().merging([
            "nowPlaying": PlayerController.shared.current?.name ?? "",
            "report": ["playlists": pls, "local": local, "active": lib.active?.remoteId ?? "local", "activeName": lib.active?.name ?? ""],
            "done": done,
        ]) { a, _ in a }
        let sent = done
        if (try? await request("POST", "/api/device/report", body: body)) != nil { done.removeAll { sent.contains($0) } }
    }

    // MARK: http
    /// Outside ratings through the website (nil when this TV isn't linked to the website)
    func ratings(title: String, year: String?, type: String) async -> [String: Any]? {
        guard enabled, claimed else { return nil }
        var c = URLComponents()
        c.queryItems = [URLQueryItem(name: "t", value: title), URLQueryItem(name: "type", value: type)] + (year.map { [URLQueryItem(name: "y", value: $0)] } ?? [])
        guard let q = c.percentEncodedQuery?.replacingOccurrences(of: "+", with: "%2B"), let r = try? await request("GET", "/api/device/ratings?" + q, body: nil), r.1 == 200 else { return nil }
        return r.0
    }

    /// Shared watch history: changes stored on the website since `since` (nil when not linked or unreachable)
    func historyFetch(since: Double) async -> Data? {
        guard enabled, claimed, let url = URL(string: base + "/api/device/history?since=\(Int64(max(0, since)))"), let t = token else { return nil }
        var r = URLRequest(url: url)
        r.timeoutInterval = 20
        r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization")
        guard let (data, resp) = try? await Net.session.data(for: r), (resp as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
    /// Sends history entries; true when the website stored them
    func historySend(_ items: [[String: Any]]) async -> Bool {
        guard enabled, claimed, let r = try? await request("POST", "/api/device/history", body: ["items": items]) else { return false }
        return r.1 == 200
    }
    var linked: Bool { enabled && claimed }

    private func info() -> [String: Any] {
        let v = Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"
        return ["version": "tvOS \(v)", "model": "Apple TV · tvOS \(UIDevice.current.systemVersion)"]
    }

    private func request(_ method: String, _ path: String, body: [String: Any]?, auth: Bool = true) async throws -> ([String: Any], Int) {
        guard let url = URL(string: base + path) else { throw AppError("Bad website address") }
        var r = URLRequest(url: url)
        r.httpMethod = method
        r.timeoutInterval = 20
        if auth, let t = token { r.setValue("Bearer " + t, forHTTPHeaderField: "Authorization") }
        if let b = body {
            r.setValue("application/json", forHTTPHeaderField: "Content-Type")
            r.httpBody = try JSONSerialization.data(withJSONObject: b)
        }
        let (data, resp) = try await Net.session.data(for: r)
        let j = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] ?? [:]
        return (j, (resp as? HTTPURLResponse)?.statusCode ?? 0)
    }
}
