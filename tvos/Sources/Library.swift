import Foundation
import SwiftUI

/// Playlists, the active playlist's channels and groups, favourites and recents.
@MainActor
final class Library: ObservableObject {
    static let shared = Library()
    static let favGroup = "★ Favorites"
    static let recentGroup = "⟲ Recently watched"
    static let allGroup = "All channels"

    @Published var sources: [Source] = []
    @Published private(set) var activeId: String?
    @Published private(set) var channels: [Channel] = []
    @Published private(set) var groups: [GroupInfo] = []
    @Published private(set) var version = 0          // bumps whenever the lists change
    @Published var ready = false
    @Published var loading: String?
    @Published var toast: String?
    @Published private(set) var favs: Set<String> = []
    @Published private(set) var favList: [String] = []      // favourites in the user's order
    @Published private(set) var layout = GroupLayout()      // categories hidden / moved on this TV (active playlist)
    @Published private(set) var recents: [String] = []

    private var catalogs: [String: Catalog] = [:]
    private var byGroup: [String: [Channel]] = [:]
    private(set) var byId: [String: Channel] = [:]
    private var epgCache: [String: (Date, [Programme])] = [:]
    private var started = false
    private let defaults = UserDefaults.standard

    var active: Source? { sources.first { $0.id == activeId } ?? sources.first }

    static func newId() -> String { String(UUID().uuidString.prefix(12)).lowercased() }

    // MARK: startup
    func start() async {
        guard !started else { return }
        started = true
        if let d = defaults.data(forKey: "sources"), let s = try? JSONDecoder().decode([Source].self, from: d) { sources = s }
        activeId = defaults.string(forKey: "activeSource")
        favList = defaults.stringArray(forKey: "favs") ?? []
        favs = Set(favList)
        recents = defaults.stringArray(forKey: "recents") ?? []
        // test hook for the simulator (CI): -demoServer http://127.0.0.1:9191
        if sources.isEmpty, let demo = defaults.string(forKey: "demoServer"), !demo.isEmpty {
            try? await add(Source(id: Self.newId(), name: "Demo provider", type: .xtream, server: demo, user: "demo", pass: "demo"), activate: true)
        }
        await loadActive()
        ready = true
    }

    private func loadActive() async {
        guard let s = active else { rebuild(); return }
        if catalogs[s.id] == nil, let c = await Self.readCatalog(s.id) { catalogs[s.id] = c }
        rebuild()
        if catalogs[s.id] == nil {
            do { try await refresh(s) } catch { show("Couldn't load \(s.name): \(error.localizedDescription)") }
        } else if let u = s.updated, Date().timeIntervalSince1970 * 1000 - u > 24 * 3600e3 {
            Task { try? await self.refresh(s) }   // daily refresh in the background
        }
        loadGuide()
    }

    /// TV guide for the active playlist (cached; refreshed every 12 h or when its address changes)
    func loadGuide(force: Bool = false) {
        guard let s = active, let c = catalogs[s.id] else { return }
        Task { await EPGStore.shared.ensure(s, c, force: force) }
    }

    // MARK: playlists
    func saveSources() {
        if let d = try? JSONEncoder().encode(sources) { defaults.set(d, forKey: "sources") }
    }

    func fetchCatalog(_ s: Source) async throws -> Catalog {
        let cat: Catalog
        switch s.type {
        case .xtream: cat = try await XtreamClient(source: s).loadLive(sourceId: s.id)
        case .m3u:
            let text = try await Net.text(s.url)
            guard text.contains("#EXTINF") else { throw AppError("This doesn't look like an M3U playlist") }
            cat = await Task.detached { M3U.parse(text, sourceId: s.id) }.value
        }
        if cat.channels.isEmpty { throw AppError("No live channels found in this playlist") }
        return cat
    }

    func add(_ src: Source, activate: Bool) async throws {
        var s = src
        loading = "Loading \(s.name)…"
        defer { loading = nil }
        let cat = try await fetchCatalog(s)
        s.updated = Date().timeIntervalSince1970 * 1000
        s.liveCount = cat.channels.count
        catalogs[s.id] = cat
        await Self.writeCatalog(s.id, cat)
        sources.append(s)
        saveSources()
        if activate || sources.count == 1 { setActive(s.id) } else { rebuild() }
    }

    func refresh(_ src: Source) async throws {
        loading = "Updating \(src.name)…"
        defer { loading = nil }
        let cat = try await fetchCatalog(src)
        catalogs[src.id] = cat
        await Self.writeCatalog(src.id, cat)
        if let i = sources.firstIndex(where: { $0.id == src.id }) {
            sources[i].updated = Date().timeIntervalSince1970 * 1000
            sources[i].liveCount = cat.channels.count
            saveSources()
        }
        if src.id == active?.id { rebuild(); loadGuide() }
    }

    func refreshAll() async {
        for s in sources { try? await refresh(s) }
    }

    func update(_ s: Source) {
        guard let i = sources.firstIndex(where: { $0.id == s.id }) else { return }
        let guideChanged = sources[i].epgUrl != s.epgUrl
        sources[i] = s
        saveSources()
        if s.id == active?.id { rebuild(); if guideChanged { loadGuide() } }
    }

    func remove(_ id: String) {
        sources.removeAll { $0.id == id }
        catalogs[id] = nil
        saveSources()
        try? FileManager.default.removeItem(at: Self.catalogURL(id))
        if activeId == id { activeId = sources.first?.id; defaults.set(activeId, forKey: "activeSource"); Task { await loadActive() } } else { rebuild() }
    }

    func setActive(_ id: String) {
        activeId = id
        defaults.set(id, forKey: "activeSource")
        epgCache = [:]
        Task { await loadActive() }
    }

    // MARK: lists
    func rebuild() {
        guard let s = active, let cat = catalogs[s.id] else {
            channels = []; byGroup = [:]; byId = [:]; groups = []; version += 1; return
        }
        layout = loadLayout(s.id)
        let hidden = Set(s.hiddenLive).union(layout.hidden)
        var list: [Channel] = []
        list.reserveCapacity(cat.channels.count)
        var bg: [String: [Channel]] = [:]
        for c in cat.channels where !hidden.contains(c.group) {
            list.append(c)
            bg[c.group, default: []].append(c)
        }
        // website order first, then the provider's, then anything else in order of appearance
        var order: [String] = []
        var seen = Set<String>()
        for g in layout.order + s.orderLive + cat.groupOrder where !seen.contains(g) && bg[g] != nil { seen.insert(g); order.append(g) }
        for c in list where !seen.contains(c.group) { seen.insert(c.group); order.append(c.group) }
        channels = list
        byGroup = bg
        byId = Dictionary(list.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        allGroups = order
        groups = [GroupInfo(name: Self.favGroup, count: favList.filter { byId[$0] != nil }.count),
                  GroupInfo(name: Self.recentGroup, count: recents.filter { byId[$0] != nil }.count),
                  GroupInfo(name: Self.allGroup, count: list.count)]
            + order.map { GroupInfo(name: $0, count: bg[$0]?.count ?? 0) }
        version += 1
    }

    func channels(in group: String) -> [Channel] {
        switch group {
        case Self.favGroup: return favList.compactMap { byId[$0] }
        case Self.recentGroup: return recents.compactMap { byId[$0] }
        case Self.allGroup: return channels
        default: return byGroup[group] ?? []
        }
    }

    // MARK: favourites / recents
    func isFav(_ id: String) -> Bool { favs.contains(id) }
    func toggleFav(_ id: String) {
        if favs.contains(id) { favList.removeAll { $0 == id } } else { favList.append(id) }
        saveFavs()
    }
    /// Move a favourite: -1 up, +1 down, nil to the top (among the active playlist's favourites)
    func moveFav(_ id: String, by step: Int?) {
        let visible = favList.filter { byId[$0] != nil }
        guard let i = visible.firstIndex(of: id) else { return }
        let target: Int
        if let step { target = i + step; guard visible.indices.contains(target) else { return } } else { target = 0 }
        guard target != i else { return }
        // swap with / insert before the neighbour in the full list, so other playlists' favourites keep their places
        let anchor = visible[target]
        favList.removeAll { $0 == id }
        let at = favList.firstIndex(of: anchor) ?? 0
        favList.insert(id, at: target > i ? at + 1 : at)
        saveFavs()
    }
    private func saveFavs() {
        favs = Set(favList)
        defaults.set(favList, forKey: "favs")
        rebuild()
    }

    // MARK: categories arranged on this TV (on top of what the website sets)
    private(set) var allGroups: [String] = []
    private func loadLayout(_ sourceId: String) -> GroupLayout {
        guard let d = defaults.data(forKey: "layout.\(sourceId)"), let l = try? JSONDecoder().decode(GroupLayout.self, from: d) else { return GroupLayout() }
        return l
    }
    private func saveLayout(_ l: GroupLayout) {
        guard let s = active else { return }
        if let d = try? JSONEncoder().encode(l) { defaults.set(d, forKey: "layout.\(s.id)") }
        rebuild()
    }
    func hideGroup(_ g: String) {
        var l = layout
        if !l.hidden.contains(g) { l.hidden.append(g) }
        saveLayout(l)
        show("“\(displayGroup(g))” hidden. Show it again in Settings.")
    }
    func showGroup(_ g: String) { var l = layout; l.hidden.removeAll { $0 == g }; saveLayout(l) }
    func showAllGroups() { var l = layout; l.hidden = []; saveLayout(l) }
    /// Move a category: -1 up, +1 down, nil to the top
    func moveGroup(_ g: String, by step: Int?) {
        var list = allGroups
        guard let i = list.firstIndex(of: g) else { return }
        let target = step.map { i + $0 } ?? 0
        guard list.indices.contains(target), target != i else { return }
        list.remove(at: i)
        list.insert(g, at: target)
        var l = layout
        l.order = list          // the whole order is kept, so it stays put even if the website order changes
        saveLayout(l)
    }
    func resetGroupOrder() { var l = layout; l.order = []; saveLayout(l) }
    func addRecent(_ id: String) {
        recents = [id] + recents.filter { $0 != id }
        if recents.count > 40 { recents = Array(recents.prefix(40)) }
        defaults.set(recents, forKey: "recents")
        TopShelf.shared.publish()
    }
    func removeRecent(_ id: String) {
        recents.removeAll { $0 == id }
        defaults.set(recents, forKey: "recents")
        TopShelf.shared.publish()
        rebuild()
    }
    func clearRecents() {
        recents = []
        defaults.set(recents, forKey: "recents")
        TopShelf.shared.publish()
        rebuild()
    }

    // MARK: guide (stage 1: the provider's short EPG for now / next)
    func programmes(for ch: Channel) async -> [Programme] {
        let now = Date()
        let full = EPGStore.shared.programmes(for: ch, from: now.addingTimeInterval(-3 * 3600), to: now.addingTimeInterval(12 * 3600))
        if !full.isEmpty { return full }
        if let c = epgCache[ch.id], Date().timeIntervalSince(c.0) < 600 { return c.1 }
        guard let sid = ch.streamId, let s = sources.first(where: { $0.id == ch.sourceId }), s.type == .xtream else { return [] }
        let p = (try? await XtreamClient(source: s).shortEPG(streamId: sid)) ?? []
        epgCache[ch.id] = (Date(), p)
        return p
    }

    // MARK: messages
    func show(_ text: String) {
        toast = text
        Task { try? await Task.sleep(for: .seconds(5)); if self.toast == text { self.toast = nil } }
    }

    // MARK: catalog files (Caches: the system may clear them; they're simply downloaded again)
    nonisolated static func catalogURL(_ id: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
        return dir.appendingPathComponent("cat-\(id).json")
    }
    nonisolated static func readCatalog(_ id: String) async -> Catalog? {
        await Task.detached(priority: .userInitiated) {
            guard let d = try? Data(contentsOf: catalogURL(id)) else { return nil }
            return try? JSONDecoder().decode(Catalog.self, from: d)
        }.value
    }
    nonisolated static func writeCatalog(_ id: String, _ c: Catalog) async {
        await Task.detached(priority: .utility) {
            if let d = try? JSONEncoder().encode(c) { try? d.write(to: catalogURL(id), options: .atomic) }
        }.value
    }
}
