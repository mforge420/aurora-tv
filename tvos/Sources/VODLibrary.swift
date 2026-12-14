import Foundation
import SwiftUI

enum VODKind { case movies, series }

/// Movies & series of the active playlist: loaded only when those screens open, cached, refreshed daily.
/// Also favourites, resume positions and watched marks.
@MainActor
final class VODLibrary: ObservableObject {
    /// Best known score for sorting: IMDb (looked up) else the provider's own rating
    static func score(_ id: String, _ provider: Double?) -> Double? { RatingsStore.shared.get(id)?.imdb ?? realScore(provider) }

    static let shared = VODLibrary()
    static let continueGroup = "▶ Continue watching"
    static let recentGroup = "✦ Recently added"
    static let favGroup = "★ Favorites"
    static let topGroup = "☆ Top rated"
    static let allGroup = "All"

    @Published private(set) var catalog: VODCatalog? { didSet { History.shared.catalogChanged() } }
    @Published private(set) var loading = false
    @Published var errorText: String?
    @Published private(set) var version = 0
    /// Which movies & series show: "playlist" = the languages chosen for the playlist on the Lumora website,
    /// "all", or one language picked on this TV. Untagged titles always show.
    @Published var lang: String = UserDefaults.standard.string(forKey: "vodLangPick") ?? "playlist" {
        didSet { UserDefaults.standard.set(lang, forKey: "vodLangPick"); version += 1; TopShelf.shared.publish() }
    }
    /// The playlist's settings changed on the website (languages): redraw the lists
    func playlistSettingsChanged() { version += 1; TopShelf.shared.publish() }
    /// The languages to keep right now ([] = all)
    var wanted: [String] { lang == "playlist" ? (source?.langs ?? []) : lang == "all" ? [] : [lang] }
    private var langCache: [String: String] = [:]
    private var langCacheVersion = -1
    @Published private(set) var favs: Set<String>
    @Published private(set) var watched: Set<String>
    @Published private(set) var resume: [String: [Double]]      // item id → [position, duration, saved at]
    @Published private(set) var recentSeries: [String]           // series ids, most recent first
    private(set) var watchedAt: [String: Double]                  // item id → when it was marked watched (ms)
    private var seriesAt: [String: Double]                        // series id → last episode started (ms)
    private var historyDirty = false
    /// A movie / series page to open (Top Shelf link); the matching browser opens it and clears this
    @Published var openRequest: VODTarget?
    private var sourceId: String?
    private var details: [String: VODDetail] = [:]
    private let d = UserDefaults.standard

    init() {
        favs = Set(d.stringArray(forKey: "vod.favs") ?? [])
        watched = Set(d.stringArray(forKey: "vod.watched") ?? [])
        resume = (d.dictionary(forKey: "vod.resume") as? [String: [Double]]) ?? [:]
        recentSeries = d.stringArray(forKey: "vod.recentSeries") ?? []
        watchedAt = (d.dictionary(forKey: "vod.watchedAt") as? [String: Double]) ?? [:]
        seriesAt = (d.dictionary(forKey: "vod.seriesAt") as? [String: Double]) ?? [:]
    }

    // MARK: loading
    // The download runs in its own task: leaving the screen (or tvOS rebuilding it) must not cancel it.
    @Published private(set) var status: String?
    private var loadTask: Task<Void, Never>?

    /// Start loading if needed and wait for it (the wait can be cancelled; the download continues)
    func ensureLoaded() async {
        guard let s = Library.shared.active else { catalog = nil; version += 1; return }
        if sourceId != s.id {
            loadTask?.cancel()
            loadTask = nil
            sourceId = s.id
            catalog = nil
            details = [:]
            errorText = nil
            version += 1
            loadTask = Task { [weak self] in await self?.load(s) }
        } else if let c = catalog, loadTask == nil, Date().timeIntervalSince1970 - c.updated > 24 * 3600 {
            loadTask = Task { [weak self] in await self?.refresh(s) }          // daily refresh in the background
        } else if catalog == nil, loadTask == nil {
            loadTask = Task { [weak self] in await self?.load(s) }             // an earlier attempt failed: try again
        }
        await loadTask?.value
    }

    private func load(_ s: Source) async {
        if let c = await Self.read(s.id) {
            guard sourceId == s.id else { return }
            catalog = c; version += 1; TopShelf.shared.publish()
            loadTask = nil
            if Date().timeIntervalSince1970 - c.updated > 24 * 3600 {
                loadTask = Task { [weak self] in await self?.refresh(s) }
            }
            return
        }
        await refresh(s)
    }

    func refresh(_ s: Source) async {
        loading = true
        errorText = nil
        defer { loading = false; status = nil; if sourceId == s.id { loadTask = nil } }
        func isCancel(_ e: Error) -> Bool { e is CancellationError || (e as? URLError)?.code == .cancelled }
        switch s.type {
        case .xtream:
            let x = XtreamClient(source: s)
            var movies = catalog?.movies ?? [], mo = catalog?.movieOrder ?? []
            var series = catalog?.series ?? [], so = catalog?.seriesOrder ?? []
            status = "Loading movies…"
            do {
                (movies, mo) = try await x.loadMovies(sourceId: s.id)
                guard sourceId == s.id else { return }
                catalog = VODCatalog(movies: movies, series: series, movieOrder: mo, seriesOrder: so, updated: catalog?.updated ?? 0)
                version += 1
            } catch { if !isCancel(error) { errorText = "Movies: " + error.localizedDescription } }
            if Task.isCancelled { return }
            status = "Loading series…"
            do {
                (series, so) = try await x.loadSeries(sourceId: s.id)
            } catch { if !isCancel(error) { errorText = (errorText.map { $0 + " · " } ?? "") + "Series: " + error.localizedDescription } }
            guard sourceId == s.id, !Task.isCancelled else { return }
            let c = VODCatalog(movies: movies, series: series, movieOrder: mo, seriesOrder: so,
                               updated: errorText == nil ? Date().timeIntervalSince1970 : 0)   // retry next time if something failed
            catalog = c; version += 1; TopShelf.shared.publish()
            await Self.write(s.id, c)
        case .m3u:
            status = "Loading movies & series…"
            do {
                let text = try await Net.text(s.url)
                let c = await Task.detached { M3U.parseVOD(text, sourceId: s.id) }.value
                guard sourceId == s.id else { return }
                catalog = c; version += 1; TopShelf.shared.publish()
                await Self.write(s.id, c)
            } catch { if !isCancel(error) { errorText = error.localizedDescription } }
        }
    }

    // MARK: languages
    /// Language of a title ("" when it isn't labelled), cached per catalog
    func language(id: String, name: String, group: String) -> String {
        if langCacheVersion != version { langCache = [:]; langCacheVersion = version }
        if let l = langCache[id] { return l }
        let l = Lang.of(name: name, group: group)
        langCache[id] = l
        return l
    }
    func keep(_ m: Movie) -> Bool { let w = wanted; return w.isEmpty || { let l = language(id: m.id, name: m.name, group: m.group); return l.isEmpty || w.contains(l) }() }
    func keep(_ s: Series) -> Bool { let w = wanted; return w.isEmpty || { let l = language(id: s.id, name: s.name, group: s.group); return l.isEmpty || w.contains(l) }() }
    /// Languages found in the catalog, most titles first
    var languages: [(String, Int)] {
        guard let c = catalog else { return [] }
        var n: [String: Int] = [:]
        for m in c.movies { let l = language(id: m.id, name: m.name, group: m.group); if !l.isEmpty { n[l, default: 0] += 1 } }
        for s in c.series { let l = language(id: s.id, name: s.name, group: s.group); if !l.isEmpty { n[l, default: 0] += 1 } }
        return n.sorted { $0.value > $1.value }.map { ($0.key, $0.value) }
    }

    // MARK: categories
    private var source: Source? { Library.shared.active }

    func groups(_ kind: VODKind) -> [GroupInfo] {
        guard let c = catalog else { return [] }
        let hidden = Set((kind == .movies ? source?.hiddenMovies : source?.hiddenSeries) ?? [])
        let websiteOrder = (kind == .movies ? source?.orderMovies : source?.orderSeries) ?? []
        let groupsOfItems = kind == .movies ? c.movies.filter { keep($0) }.map(\.group) : c.series.filter { keep($0) }.map(\.group)
        var counts: [String: Int] = [:]
        for g in groupsOfItems where !hidden.contains(g) { counts[g, default: 0] += 1 }
        var order: [String] = []
        var seen = Set<String>()
        for g in websiteOrder + (kind == .movies ? c.movieOrder : c.seriesOrder) + groupsOfItems where !seen.contains(g) && counts[g] != nil {
            seen.insert(g); order.append(g)
        }
        let all = counts.values.reduce(0, +)
        var out: [GroupInfo] = []
        // counted from the same lists the rows show (one per title, in the chosen language)
        let cont = kind == .movies ? movies(in: Self.continueGroup).count : series(in: Self.continueGroup).count
        if cont > 0 { out.append(GroupInfo(name: Self.continueGroup, count: cont)) }
        out.append(GroupInfo(name: Self.recentGroup, count: min(all, 200)))
        let rated = kind == .movies ? c.movies.filter { keep($0) && Self.score($0.id, $0.rating) != nil }.count : c.series.filter { keep($0) && Self.score($0.id, $0.rating) != nil }.count
        if rated > 0 { out.append(GroupInfo(name: Self.topGroup, count: min(rated, 200))) }
        out.append(GroupInfo(name: Self.favGroup, count: kind == .movies ? movies(in: Self.favGroup).count : series(in: Self.favGroup).count))
        out.append(GroupInfo(name: Self.allGroup, count: all))
        return out + order.map { GroupInfo(name: $0, count: counts[$0] ?? 0) }
    }

    func movies(in group: String) -> [Movie] {
        guard let c = catalog else { return [] }
        let hidden = Set(source?.hiddenMovies ?? [])
        let mine = c.movies.filter { !hidden.contains($0.group) }       // continue watching & favourites: every language
        let list = mine.filter { keep($0) }
        switch group {
        case Self.continueGroup: return inMyLanguage(continueItems(.movies).compactMap { id in mine.first { $0.id == id } }, keep: keep, key: { History.movieKey($0.name) })
        case Self.recentGroup: return Array(list.sorted { ($0.added ?? 0) > ($1.added ?? 0) }.prefix(200))
        case Self.topGroup:
            let s = Dictionary(list.compactMap { m in Self.score(m.id, m.rating).map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a })
            return Array(list.filter { s[$0.id] != nil }.sorted { s[$0.id]! > s[$1.id]! }.prefix(200))
        case Self.favGroup: return inMyLanguage(mine.filter { favs.contains($0.id) }, keep: keep, key: { History.movieKey($0.name) })
        case Self.allGroup: return list
        default: return list.filter { $0.group == group }
        }
    }

    /// Favourites and Continue watching: shared history marks every language version of a title, so show the one in the
    /// chosen language and drop the others; a title only found in another language stays (it was picked on purpose).
    private func inMyLanguage<T>(_ items: [T], keep: (T) -> Bool, key: (T) -> String) -> [T] {
        let all = wanted.isEmpty
        let mineKeys = all ? [] : Set(items.filter(keep).map(key))
        var seen = Set<String>()
        // one per title: "Elsbeth" and "Elsbeth (US)" are the same show
        return items.filter { (all || keep($0) || !mineKeys.contains(key($0))) && seen.insert(key($0)).inserted }
    }

    func series(in group: String) -> [Series] {
        guard let c = catalog else { return [] }
        let hidden = Set(source?.hiddenSeries ?? [])
        let mine = c.series.filter { !hidden.contains($0.group) }
        let list = mine.filter { keep($0) }
        switch group {
        case Self.continueGroup: return inMyLanguage(recentSeries.compactMap { id in mine.first { $0.id == id } }, keep: keep, key: { History.seriesKey($0.name) })
        case Self.recentGroup: return Array(list.sorted { ($0.added ?? 0) > ($1.added ?? 0) }.prefix(200))
        case Self.topGroup:
            let s = Dictionary(list.compactMap { m in Self.score(m.id, m.rating).map { (m.id, $0) } }, uniquingKeysWith: { a, _ in a })
            return Array(list.filter { s[$0.id] != nil }.sorted { s[$0.id]! > s[$1.id]! }.prefix(200))
        case Self.favGroup: return inMyLanguage(mine.filter { favs.contains($0.id) }, keep: keep, key: { History.seriesKey($0.name) })
        case Self.allGroup: return list
        default: return list.filter { $0.group == group }
        }
    }

    private func continueItems(_ kind: VODKind) -> [String] {
        if kind == .series { return recentSeries.filter { id in catalog?.series.contains { $0.id == id } ?? false } }
        let ids = Set(catalog?.movies.map(\.id) ?? [])
        return resume.filter { ids.contains($0.key) }.sorted { ($0.value.last ?? 0) > ($1.value.last ?? 0) }.map(\.key)
    }

    // MARK: details (cached for the session)
    func detail(_ m: Movie) async -> VODDetail {
        if let x = details[m.id] { return x }
        guard let s = Library.shared.sources.first(where: { $0.id == m.sourceId }), s.type == .xtream else { return VODDetail() }
        let x = await XtreamClient(source: s).movieDetail(m)
        details[m.id] = x
        return x
    }
    func detail(_ sr: Series) async -> VODDetail {
        if let x = details[sr.id] { return x }
        if let eps = sr.episodes { let x = VODDetail(plot: sr.plot, year: sr.year, episodes: eps); details[sr.id] = x; return x }
        guard let s = Library.shared.sources.first(where: { $0.id == sr.sourceId }), s.type == .xtream else { return VODDetail() }
        let x = await XtreamClient(source: s).seriesDetail(sr)
        details[sr.id] = x
        return x
    }

    // MARK: favourites, progress, watched
    func toggleFav(_ id: String) {
        if favs.contains(id) { favs.remove(id) } else { favs.insert(id) }
        d.set(Array(favs), forKey: "vod.favs"); version += 1
        History.shared.changed(id)
    }
    func progress(_ id: String) -> Double? {
        guard let r = resume[id], r.count >= 2, r[1] > 0 else { return nil }
        return r[0] / r[1]
    }
    func resumePosition(_ id: String) -> Double { resume[id]?.first ?? 0 }

    func saveProgress(_ id: String, position: Double, duration: Double, seriesId: String?) {
        guard position.isFinite, duration.isFinite else { return }
        if duration > 0, position / duration > 0.93 { setWatched(id, true); return }
        if position < 30 { return }
        resume[id] = [position, duration, Date().timeIntervalSince1970]
        d.set(resume, forKey: "vod.resume")
        History.shared.changed(id)
        if let s = seriesId { noteSeries(s, episode: id) }
        TopShelf.shared.publish()
    }
    func noteSeries(_ sid: String, episode: String? = nil) {
        let first = recentSeries.first == sid
        recentSeries = [sid] + recentSeries.filter { $0 != sid }
        if recentSeries.count > 40 { recentSeries = Array(recentSeries.prefix(40)) }
        d.set(recentSeries, forKey: "vod.recentSeries")
        seriesAt[sid] = Date().timeIntervalSince1970 * 1000
        d.set(seriesAt, forKey: "vod.seriesAt")
        if !first || episode != nil { History.shared.changed(sid, episode: episode) }
    }
    func setWatched(_ id: String, _ on: Bool) {
        if on { watched.insert(id); resume[id] = nil; watchedAt[id] = Date().timeIntervalSince1970 * 1000 } else { watched.remove(id); watchedAt[id] = nil }
        d.set(Array(watched), forKey: "vod.watched")
        d.set(watchedAt, forKey: "vod.watchedAt")
        d.set(resume, forKey: "vod.resume")
        version += 1
        TopShelf.shared.publish()
        History.shared.changed(id)
    }

    /// Several at once (a whole season): one save and one refresh
    func setWatched(_ ids: [String], _ on: Bool) {
        let now = Date().timeIntervalSince1970 * 1000
        for id in ids {
            if on { watched.insert(id); resume[id] = nil; watchedAt[id] = now } else { watched.remove(id); watchedAt[id] = nil }
        }
        d.set(Array(watched), forKey: "vod.watched")
        d.set(watchedAt, forKey: "vod.watchedAt")
        d.set(resume, forKey: "vod.resume")
        version += 1
        TopShelf.shared.publish()
        for id in ids { History.shared.changed(id) }
    }

    // MARK: shared history (from other devices / playlists): no echo back to History
    /// A movie or episode as another device left it, if that's newer than what this TV has
    func applyHistory(id: String, t: Double, watchedAt w: Double, position: Double, duration: Double, fav: Int?) {
        let local = max(watchedAt[id] ?? 0, (resume[id].flatMap { $0.count > 2 ? $0[2] : nil } ?? 0) * 1000)
        if local < t {
            if w > 0 {
                if !watched.contains(id) { watched.insert(id) }
                watchedAt[id] = w; resume[id] = nil
            } else {
                if watched.contains(id) { watched.remove(id) }
                watchedAt[id] = nil
                resume[id] = position > 0 && duration > 0 ? [position, duration, t / 1000] : nil
            }
            historyDirty = true
        }
        applyFav(id, fav)
    }
    func applyHistory(seriesId id: String, fav: Int?, lastAt: Double?) {
        applyFav(id, fav)
        if let t = lastAt, (seriesAt[id] ?? 0) < t {
            seriesAt[id] = t
            var list = recentSeries.filter { $0 != id } + [id]
            list.sort { (seriesAt[$0] ?? 0) > (seriesAt[$1] ?? 0) }
            recentSeries = Array(list.prefix(40))
            historyDirty = true
        }
    }
    private func applyFav(_ id: String, _ f: Int?) {
        if f == 1, !favs.contains(id) { favs.insert(id); historyDirty = true }
        if f == 0, favs.contains(id) { favs.remove(id); historyDirty = true }
    }
    /// Saves what applyHistory changed and refreshes the screens
    func commitHistory() {
        guard historyDirty else { return }
        historyDirty = false
        d.set(Array(favs), forKey: "vod.favs"); d.set(Array(watched), forKey: "vod.watched")
        d.set(watchedAt, forKey: "vod.watchedAt"); d.set(resume, forKey: "vod.resume")
        d.set(recentSeries, forKey: "vod.recentSeries"); d.set(seriesAt, forKey: "vod.seriesAt")
        version += 1
        TopShelf.shared.publish()
    }

    // MARK: cache files
    nonisolated static func url(_ id: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("vod-\(id).json")
    }
    nonisolated static func read(_ id: String) async -> VODCatalog? {
        await Task.detached(priority: .userInitiated) {
            guard let data = try? Data(contentsOf: url(id)) else { return nil }
            return try? JSONDecoder().decode(VODCatalog.self, from: data)
        }.value
    }
    nonisolated static func write(_ id: String, _ c: VODCatalog) async {
        await Task.detached(priority: .utility) {
            if let data = try? JSONEncoder().encode(c) { try? data.write(to: url(id), options: .atomic) }
        }.value
    }
}
