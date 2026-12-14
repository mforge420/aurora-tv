import Foundation
import TVServices

/// Feeds the Top Shelf (the area above the Lumora icon on the Apple TV Home Screen):
/// Continue watching (movies + series), Recently added movies, New series — posters only.
/// Written to the shared App Group container for the Top Shelf extension; selecting an item opens
/// the app with a lumoratv:// link (see RootView.openLink).
@MainActor
final class TopShelf: ObservableObject {
    static let shared = TopShelf()
    /// Movies / episodes started here, with what's needed to play them again (newest first)
    private(set) var items: [PlayItem] = []
    private let d = UserDefaults.standard
    private var pending: Task<Void, Never>?
    @Published var lastWrite: String?
    @Published var lastError: String?

    static let group = Bundle.main.object(forInfoDictionaryKey: "LumoraAppGroup") as? String ?? "group.app.lumoratv.tv"
    /// tvOS only lets apps write inside Library/Caches of the shared container
    static var dirURL: URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let dir = base.appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var fileURL: URL? { dirURL?.appendingPathComponent("topshelf.json") }

    private init() {
        if let data = d.data(forKey: "topshelf.items"), let v = try? JSONDecoder().decode([PlayItem].self, from: data) { items = v }
    }

    /// What a "play" link resumes: remembered here, else a movie from the catalog
    func item(_ id: String) -> PlayItem? {
        if let it = items.first(where: { $0.id == id }) { return it }
        if let m = VODLibrary.shared.catalog?.movies.first(where: { $0.id == id }) {
            return PlayItem(id: m.id, title: m.name, subtitle: m.year ?? "", url: m.url, seriesId: nil, image: m.poster)
        }
        return nil
    }

    /// A movie or episode is playing: remember how to play it again
    func note(_ it: PlayItem) {
        items.removeAll { $0.id == it.id }
        items.insert(it, at: 0)
        if items.count > 60 { items = Array(items.prefix(60)) }
        if let data = try? JSONEncoder().encode(items) { d.set(data, forKey: "topshelf.items") }
        publish()
    }

    // MARK: writing the shared file
    func publish(now: Bool = false) {
        pending?.cancel()
        pending = Task { [weak self] in
            if !now { try? await Task.sleep(for: .seconds(2)) }
            guard !Task.isCancelled, let self else { return }
            self.write()
        }
    }

    private func write() {
        guard let url = Self.fileURL else { lastError = "No shared container"; return }
        do {
            try JSONEncoder().encode(snapshot()).write(to: url, options: .atomic)
            lastError = nil
            lastWrite = clock(Date())
            TVTopShelfContentProvider.topShelfContentDidChange()
        } catch {
            lastError = error.localizedDescription
        }
    }

    private func snapshot() -> TopShelfData {
        let vod = VODLibrary.shared
        guard let c = vod.catalog else { return TopShelfData(sections: []) }
        let link = { (kind: String, id: String) in "lumoratv://\(kind)?id=" + (id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? "") }

        // Continue watching: movies in progress and series being watched, most recent first
        var cont: [(Double, TopShelfData.Item)] = []
        let movies = Dictionary(c.movies.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (id, r) in vod.resume {
            guard let m = movies[id] else { continue }
            cont.append((r.count > 2 ? r[2] : 0, .init(id: id, title: Self.clean(m.name), image: m.poster, progress: vod.progress(id), link: link("play", id))))
        }
        let series = Dictionary(c.series.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        for (i, sid) in vod.recentSeries.enumerated() {
            guard let s = series[sid] else { continue }
            // newest episode watched in this series, for its time and progress bar
            let eps = vod.resume.filter { $0.key.hasPrefix(sid + ":") }.max { ($0.value.count > 2 ? $0.value[2] : 0) < ($1.value.count > 2 ? $1.value[2] : 0) }
            let when = eps.map { $0.value.count > 2 ? $0.value[2] : 0 } ?? -Double(i)
            cont.append((when, .init(id: sid, title: Self.clean(s.name), image: s.poster, progress: eps.flatMap { vod.progress($0.key) }, link: link("series", sid))))
        }
        let continueItems = cont.sorted { $0.0 > $1.0 }.prefix(15).map(\.1)

        let hiddenM = Set(Library.shared.active?.hiddenMovies ?? []), hiddenS = Set(Library.shared.active?.hiddenSeries ?? [])
        let newMovies = c.movies.filter { !hiddenM.contains($0.group) && vod.keep($0) && $0.poster != nil && movies[$0.id] != nil }
            .sorted { ($0.added ?? 0) > ($1.added ?? 0) }.prefix(12)
            .map { TopShelfData.Item(id: $0.id, title: Self.clean($0.name), image: $0.poster, progress: nil, link: link("movie", $0.id)) }
        let newSeries = c.series.filter { !hiddenS.contains($0.group) && vod.keep($0) && $0.poster != nil }
            .sorted { ($0.added ?? 0) > ($1.added ?? 0) }.prefix(12)
            .map { TopShelfData.Item(id: $0.id, title: Self.clean($0.name), image: $0.poster, progress: nil, link: link("series", $0.id)) }

        var sections: [TopShelfData.Section] = []
        if !continueItems.isEmpty { sections.append(.init(title: "Continue watching", items: Array(continueItems))) }
        if !newMovies.isEmpty { sections.append(.init(title: "Recently added movies", items: Array(newMovies))) }
        if !newSeries.isEmpty { sections.append(.init(title: "New series", items: Array(newSeries))) }
        return TopShelfData(sections: sections)
    }

    /// "4K-NF - Better Call Saul (US)" → "Better Call Saul (US)"
    static func clean(_ name: String) -> String {
        let t = Lang.strip(name).replacingOccurrences(of: #"^\s*(?:\|[^|]{1,12}\|\s*|[A-Z0-9]{2,6}(?:[-+ ][A-Z0-9]{1,6})?\s*[-|•]\s+)+"#, with: "", options: .regularExpression)
        return t.isEmpty ? name : t
    }

    // MARK: Settings status
    var diagnosis: String {
        guard let url = Self.fileURL else {
            return "Not available: this build can't open the shared App Group “\(Self.group)”"
        }
        guard let raw = try? Data(contentsOf: url), let d = try? JSONDecoder().decode(TopShelfData.self, from: raw) else {
            if let e = lastError { return "Shared storage found, but saving failed: \(e)" }
            return "Shared storage OK · nothing written yet (open Movies or Series once)"
        }
        let parts = d.sections.map { "\($0.items.count) \($0.title.lowercased())" }
        return "Shared storage OK · " + (parts.isEmpty ? "nothing to show yet" : parts.joined(separator: " · ")) + (lastWrite.map { " · updated \($0)" } ?? "")
    }
    /// The extension's own note (written each time tvOS asks it for content)
    var extensionNote: String {
        guard let u = Self.dirURL?.appendingPathComponent("topshelf-ext.txt"),
              let s = try? String(contentsOf: u, encoding: .utf8), let sp = s.firstIndex(of: " ") else {
            return "Home Screen hasn't asked Lumora for Top Shelf content yet"
        }
        let when = ISO8601DateFormatter().date(from: String(s[..<sp])).map { clock($0) } ?? "?"
        return "Home Screen last asked at \(when): \(s[s.index(after: sp)...])"
    }
}

/// What the Top Shelf extension reads (same struct is in TopShelf/ContentProvider.swift)
struct TopShelfData: Codable {
    struct Item: Codable { var id: String; var title: String; var image: String?; var progress: Double?; var link: String }
    struct Section: Codable { var title: String; var items: [Item] }
    var sections: [Section]
}
