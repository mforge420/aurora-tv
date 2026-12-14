import SwiftUI
import UIKit

/// One item in a poster grid
enum VODTarget: Hashable {
    case movie(Movie)
    case series(Series)
    var id: String { switch self { case .movie(let m): return m.id; case .series(let s): return s.id } }
    var title: String { switch self { case .movie(let m): return Lang.strip(m.name); case .series(let s): return Lang.strip(s.name) } }
    var poster: String? { switch self { case .movie(let m): return m.poster; case .series(let s): return s.poster } }
    var rating: Double? { switch self { case .movie(let m): return realScore(m.rating); case .series(let s): return realScore(s.rating) } }
    var added: Double? { switch self { case .movie(let m): return m.added; case .series(let s): return s.added } }
}

/// Movies or Series tab: categories | poster grid
struct VODBrowser: View {
    let kind: VODKind
    @EnvironmentObject var vod: VODLibrary
    @EnvironmentObject var lib: Library
    @State private var group = VODLibrary.allGroup
    @State private var items: [VODTarget] = []
    @State private var path = NavigationPath()
    @State private var sort = UserDefaults.standard.string(forKey: "vod.sort") ?? "default"   // default | rating | newest | az
    private static let sorts: [(String, String)] = [("default", "Default"), ("rating", "Top rated"), ("newest", "Newest"), ("az", "A–Z")]
    @FocusState private var focus: String?
    @ObservedObject private var ratings = RatingsStore.shared

    var body: some View {
        NavigationStack(path: $path) {
            HStack(alignment: .top, spacing: 40) {
                categories.frame(width: 380)
                grid
            }
            .padding(.horizontal, 50)
            .navigationDestination(for: VODTarget.self) { t in
                switch t {
                case .movie(let m): MovieDetailView(movie: m)
                case .series(let s): SeriesDetailView(series: s)
                }
            }
        }
        .task(id: lib.active?.id) {
            await vod.ensureLoaded()
            reload()
            openRequested()
            // test hook for the simulator (CI): open the first item's page
            let scr = UserDefaults.standard.string(forKey: "screen") ?? ""
            if scr == (kind == .movies ? "moviedetail" : "seriesdetail") || (kind == .series && scr == "episodeplay") || (kind == .movies && scr == "movieplay"),
               let f = items.first { path.append(f) }
        }
        .onChange(of: vod.version) { reload() }
        .onChange(of: vod.openRequest) { openRequested() }
        .onChange(of: focus) { _, f in
            if let f, f.hasPrefix("g:") { let g = String(f.dropFirst(2)); if g != group { group = g; reload() } }
        }
    }

    /// A Top Shelf link asked for a movie / series page
    private func openRequested() {
        guard let r = vod.openRequest else { return }
        let isMovie: Bool
        switch r { case .movie: isMovie = true; case .series: isMovie = false }
        guard isMovie == (kind == .movies) else { return }
        vod.openRequest = nil
        path = NavigationPath()
        path.append(r)
    }

    private func reload() {
        let gs = vod.groups(kind)
        if !gs.contains(where: { $0.name == group }) { group = gs.first(where: { $0.name == VODLibrary.allGroup })?.name ?? VODLibrary.allGroup }
        var list: [VODTarget] = kind == .movies ? vod.movies(in: group).map { .movie($0) } : vod.series(in: group).map { .series($0) }
        switch sort {
        case "rating": list.sort { (VODLibrary.score($0.id, $0.rating) ?? -1) > (VODLibrary.score($1.id, $1.rating) ?? -1) }
        case "newest": list.sort { ($0.added ?? 0) > ($1.added ?? 0) }
        case "az": list.sort { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        default: break
        }
        items = list
    }

    private func cycleSort() {
        let i = Self.sorts.firstIndex { $0.0 == sort } ?? 0
        sort = Self.sorts[(i + 1) % Self.sorts.count].0
        UserDefaults.standard.set(sort, forKey: "vod.sort")
        reload()
    }

    private var categories: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(kind == .movies ? "Movies" : "Series").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.text2).padding(.leading, 8)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(vod.groups(kind)) { g in
                        Button { focus = items.first.map { "i:" + $0.id } } label: {
                            HStack {
                                Text(displayGroup(g.name).replacingOccurrences(of: "▶ ", with: "").replacingOccurrences(of: "✦ ", with: "").replacingOccurrences(of: "☆ ", with: ""))
                                    .font(.system(size: 26, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 10)
                                Text("\(g.count)").font(.system(size: 22, weight: .medium)).opacity(0.7)
                            }
                        }
                        .buttonStyle(RowStyle(selected: g.name == group, height: 62))
                        .focused($focus, equals: "g:" + g.name)
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 10)
            }
        }
    }

    private var grid: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                Text(displayGroup(group).replacingOccurrences(of: "▶ ", with: "").replacingOccurrences(of: "✦ ", with: "").replacingOccurrences(of: "☆ ", with: ""))
                    .font(.system(size: 34, weight: .heavy)).lineLimit(1)
                Spacer()
                if vod.loading { HStack(spacing: 10) { ProgressView(); Text(vod.status ?? "Loading…") }.font(.system(size: 22)) }
                else { Text("\(items.count) \(kind == .movies ? "movies" : "series")").font(.system(size: 22)).foregroundStyle(Theme.text2) }
                Button { cycleSort() } label: {
                    Label("Sort: " + (Self.sorts.first { $0.0 == sort }?.1 ?? "Default"), systemImage: "arrow.up.arrow.down").font(.system(size: 20, weight: .semibold))
                }
                .buttonStyle(PillStyle())
            }
            if let e = vod.errorText, items.isEmpty, !vod.loading {
                Text(e + "\nOpen this tab again to retry.").font(.system(size: 26)).foregroundStyle(.orange).padding(.top, 20)
            } else if items.isEmpty && vod.loading {
                Text("Big playlists can take a minute or two the first time. You can use other tabs meanwhile.")
                    .font(.system(size: 24)).foregroundStyle(Theme.text2).padding(.top, 20)
            } else if items.isEmpty && !vod.loading {
                Text(group == VODLibrary.favGroup ? "No favorites yet. Open a title and choose Favorite." : "Nothing here").font(.system(size: 26)).foregroundStyle(Theme.text2).padding(.top, 20)
            }
            ScrollView {
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(232), spacing: 44), count: 5), alignment: .leading, spacing: 46) {
                    ForEach(items, id: \.id) { t in
                        VStack(alignment: .leading, spacing: 12) {
                            NavigationLink(value: t) { PosterImage(url: t.poster, title: t.title, progress: vod.progress(t.id), watched: vod.watched.contains(t.id), rating: t.rating, ext: ratings.get(t.id)) }
                                .buttonStyle(.card)
                                .focused($focus, equals: "i:" + t.id)
                            Text(t.title).font(.system(size: 21, weight: .semibold)).lineLimit(2).frame(width: 232, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 30).padding(.horizontal, 20)
            }
        }
    }
}

struct PosterImage: View {
    let url: String?
    let title: String
    var progress: Double? = nil
    var watched = false
    var rating: Double? = nil
    var ext: ExtRatings? = nil
    var width: CGFloat = 232
    var height: CGFloat = 348

    var body: some View {
        ZStack(alignment: .bottom) {
            placeholder
            if let s = url, let u = URL(string: s) {
                AsyncImage(url: u) { phase in
                    if let img = phase.image { img.resizable().scaledToFill() } else { Color.clear }
                }
            }
            if let p = progress, p > 0.01 {
                ProgressView(value: p).tint(Theme.accent).padding(.horizontal, 12).padding(.bottom, 12)
            }
        }
        .frame(width: width, height: height)
        .clipped()
        .overlay(alignment: .topTrailing) {
            if watched { Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.white, Theme.accent).padding(10) }
        }
        .overlay(alignment: .topLeading) {
            if let t = ext?.rt {
                HStack(spacing: 4) {
                    Text(t >= 60 ? "🍅" : "🟢")
                    Text("\(t)%").monospacedDigit()
                }
                .font(.system(size: 19, weight: .heavy))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.7)))
                .padding(10)
            } else if let r = ext?.imdb ?? realScore(rating) {
                HStack(spacing: 4) {
                    Image(systemName: "star.fill").foregroundStyle(hex(0xFBBF24))
                    Text(String(format: "%.1f", r)).monospacedDigit()
                }
                .font(.system(size: 19, weight: .heavy))
                .padding(.horizontal, 10).padding(.vertical, 5)
                .background(Capsule().fill(Color.black.opacity(0.7)))
                .padding(10)
            }
        }
    }

    private var placeholder: some View {
        ZStack {
            LinearGradient(colors: [hex(0x1E42CD), hex(0x06186E)], startPoint: .top, endPoint: .bottom)
            Text(title).font(.system(size: 24, weight: .bold)).multilineTextAlignment(.center).padding(16).foregroundStyle(Theme.text2)
        }
    }
}

/// Backdrop behind the detail pages
private struct Backdrop: View {
    let url: String?
    var body: some View {
        ZStack {
            Theme.background
            if let s = url, let u = URL(string: s) {
                AsyncImage(url: u) { phase in if let img = phase.image { img.resizable().scaledToFill().opacity(0.35) } }
            }
            LinearGradient(colors: [.clear, hex(0x06186E, 0.9)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }
}

/// What the player needs for one movie / episode
struct PlayItem: Hashable, Codable {
    var id: String
    var title: String
    var subtitle: String
    var url: String
    var seriesId: String?
    var image: String? = nil      // poster for the Top Shelf
}

struct MovieDetailView: View {
    let movie: Movie
    @EnvironmentObject var vod: VODLibrary
    @State private var info = VODDetail()
    @State private var play: (item: PlayItem, fromStart: Bool)?
    @ObservedObject private var ratings = RatingsStore.shared

    var body: some View {
        ZStack {
            Backdrop(url: info.backdrop ?? movie.poster)
            HStack(alignment: .top, spacing: 60) {
                PosterImage(url: movie.poster, title: movie.name, width: 360, height: 540).clipShape(RoundedRectangle(cornerRadius: 18))
                VStack(alignment: .leading, spacing: 22) {
                    Text(Lang.strip(movie.name)).font(.system(size: 60, weight: .heavy)).lineLimit(2)
                    Text(meta).font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.text2)
                    if let r = ratings.get(movie.id), !r.isEmpty { ExternalRatingsRow(r: r) }
                    if let p = info.plot { Text(p).font(.system(size: 26)).lineLimit(6).foregroundStyle(.white.opacity(0.9)) }
                    if let c = info.cast { Text("Cast: \(c)").font(.system(size: 22)).foregroundStyle(Theme.text2).lineLimit(2) }
                    if let d = info.director { Text("Director: \(d)").font(.system(size: 22)).foregroundStyle(Theme.text2).lineLimit(1) }
                    HStack(spacing: 24) {
                        let pos = vod.resumePosition(movie.id)
                        if pos > 0 {
                            Button { start(fromStart: false) } label: { Label("Resume \(timeText(pos))", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                            Button { start(fromStart: true) } label: { Label("From start", systemImage: "backward.end.fill") }.buttonStyle(PillStyle())
                        } else {
                            Button { start(fromStart: true) } label: { Label("Play", systemImage: "play.fill") }.buttonStyle(PillStyle(primary: true))
                        }
                        Button { vod.toggleFav(movie.id) } label: { Label(vod.favs.contains(movie.id) ? "Favorite" : "Add to favorites", systemImage: vod.favs.contains(movie.id) ? "star.fill" : "star") }.buttonStyle(PillStyle())
                        Button { vod.setWatched(movie.id, !vod.watched.contains(movie.id)) } label: { Label(vod.watched.contains(movie.id) ? "Watched" : "Mark watched", systemImage: vod.watched.contains(movie.id) ? "checkmark.circle.fill" : "checkmark.circle") }.buttonStyle(PillStyle())
                    }
                    .padding(.top, 10)
                }
            }
            .padding(80)
        }
        .task {
            Task { await ratings.load(id: movie.id, title: movie.name, year: movie.year, type: "movie") }
            info = await vod.detail(movie)
            if UserDefaults.standard.string(forKey: "screen") == "movieplay" { start(fromStart: true) }   // CI
        }
        .fullScreenCover(isPresented: Binding(get: { play != nil }, set: { if !$0 { play = nil } })) {
            if let p = play { VODPlayerView(items: [p.item], index: 0, fromStart: p.fromStart) }
        }
    }

    private var meta: String {
        [info.year ?? movie.year, info.duration, ratings.get(movie.id)?.imdb == nil ? (info.rating ?? realScore(movie.rating).map { String(format: "%.1f", $0) }).map { "★ \($0)" } : nil, info.genre]
            .compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
    }
    private func start(fromStart: Bool) {
        play = (PlayItem(id: movie.id, title: movie.name, subtitle: info.year ?? movie.year ?? "", url: movie.url, seriesId: nil, image: movie.poster), fromStart)
    }
}

struct SeriesDetailView: View {
    let series: Series
    @EnvironmentObject var vod: VODLibrary
    @State private var info = VODDetail()
    @State private var loaded = false
    @State private var season = 1
    @ObservedObject private var ratings = RatingsStore.shared
    @State private var play: (index: Int, fromStart: Bool)?

    private var seasons: [Int] { Array(Set(info.episodes.map(\.season))).sorted() }
    private var episodes: [Episode] { info.episodes.filter { $0.season == season } }
    private func seasonWatched(_ s: Int) -> Bool {
        let eps = info.episodes.filter { $0.season == s }
        return !eps.isEmpty && eps.allSatisfy { vod.watched.contains($0.id) }
    }
    /// "3/10" when part of a season is watched
    private func seasonCount(_ s: Int) -> String? {
        let eps = info.episodes.filter { $0.season == s }
        let w = eps.filter { vod.watched.contains($0.id) }.count
        return w > 0 && w < eps.count ? "\(w)/\(eps.count)" : nil
    }
    /// Marks every episode of the season watched, or (when it already is) not watched
    private func toggleSeason(_ s: Int) {
        vod.setWatched(info.episodes.filter { $0.season == s }.map(\.id), !seasonWatched(s))
    }

    var body: some View {
        ZStack {
            Backdrop(url: info.backdrop ?? series.poster)
            HStack(alignment: .top, spacing: 50) {
                VStack(alignment: .leading, spacing: 18) {
                    PosterImage(url: series.poster, title: series.name, width: 300, height: 450).clipShape(RoundedRectangle(cornerRadius: 18))
                    Button { vod.toggleFav(series.id) } label: { Label(vod.favs.contains(series.id) ? "Favorite" : "Add to favorites", systemImage: vod.favs.contains(series.id) ? "star.fill" : "star") }.buttonStyle(PillStyle())
                }
                VStack(alignment: .leading, spacing: 16) {
                    Text(Lang.strip(series.name)).font(.system(size: 54, weight: .heavy)).lineLimit(1)
                    Text([info.year ?? series.year, info.genre, ratings.get(series.id)?.imdb == nil ? (info.rating ?? realScore(series.rating).map { String(format: "%.1f", $0) }).map { "★ \($0)" } : nil].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  "))
                        .font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.text2)
                    if let r = ratings.get(series.id), !r.isEmpty { ExternalRatingsRow(r: r) }
                    if let p = info.plot ?? series.plot { Text(p).font(.system(size: 23)).lineLimit(3).foregroundStyle(.white.opacity(0.9)) }
                    if !loaded { HStack(spacing: 12) { ProgressView(); Text("Loading episodes…") }.font(.system(size: 24)) }
                    else if info.episodes.isEmpty { Text("No episodes found").font(.system(size: 24)).foregroundStyle(Theme.text2) }
                    if !episodes.isEmpty {
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 14) {
                                if seasons.count > 1 {
                                    ForEach(seasons, id: \.self) { s in
                                        Button { season = s } label: {
                                            HStack(spacing: 8) {
                                                Text("Season \(s)")
                                                if seasonWatched(s) { Image(systemName: "checkmark.circle.fill") }
                                                else if let c = seasonCount(s) { Text(c).font(.system(size: 20, weight: .semibold)).opacity(0.75) }
                                            }
                                        }
                                        .buttonStyle(PillStyle(primary: s == season))
                                        .contextMenu {
                                            Button(seasonWatched(s) ? "Mark season \(s) as not watched" : "Mark season \(s) as watched") { toggleSeason(s) }
                                        }
                                    }
                                }
                                Button { toggleSeason(season) } label: {
                                    Label(seasonWatched(season) ? "Season watched" : "Mark season watched",
                                          systemImage: seasonWatched(season) ? "checkmark.circle.fill" : "checkmark.circle")
                                }
                                .buttonStyle(PillStyle())
                            }
                            .padding(.vertical, 14).padding(.horizontal, 6)
                        }
                    }
                    ScrollView {
                        LazyVStack(spacing: 14) {
                            ForEach(episodes) { e in
                                Button { start(e, fromStart: false) } label: { EpisodeRow(e: e, progress: vod.progress(e.id), watched: vod.watched.contains(e.id)) }
                                    .buttonStyle(RowStyle(height: 150))
                                    .contextMenu {
                                        Button(vod.watched.contains(e.id) ? "Mark as not watched" : "Mark as watched") { vod.setWatched(e.id, !vod.watched.contains(e.id)) }
                                        Button("Mark watched up to here") {
                                            if let i = info.episodes.firstIndex(where: { $0.id == e.id }) { vod.setWatched(info.episodes[...i].map(\.id), true) }
                                        }
                                        Button(seasonWatched(e.season) ? "Mark season \(e.season) as not watched" : "Mark season \(e.season) as watched") { toggleSeason(e.season) }
                                        if vod.resumePosition(e.id) > 0 { Button("Play from start") { start(e, fromStart: true) } }
                                    }
                            }
                        }
                        .padding(.vertical, 10).padding(.horizontal, 10)
                    }
                }
            }
            .padding(.horizontal, 70).padding(.top, 50)
        }
        .task {
            Task { await ratings.load(id: series.id, title: series.name, year: series.year, type: "series") }
            info = await vod.detail(series)
            History.shared.episodes(series, info.episodes)   // shared history: learn these episodes, apply other devices' marks
            loaded = true
            // start on the season of the next unwatched episode
            if let next = info.episodes.first(where: { !vod.watched.contains($0.id) }) { season = next.season }
            else if let f = seasons.first { season = f }
            if UserDefaults.standard.string(forKey: "screen") == "episodeplay", let e = episodes.first { start(e, fromStart: true) }   // CI
        }
        .fullScreenCover(isPresented: Binding(get: { play != nil }, set: { if !$0 { play = nil } })) {
            if let p = play { VODPlayerView(items: playItems, index: p.index, fromStart: p.fromStart) }
        }
    }

    private var playItems: [PlayItem] {
        info.episodes.map { PlayItem(id: $0.id, title: series.name, subtitle: "S\($0.season) E\($0.number) · \($0.title)", url: $0.url, seriesId: series.id, image: series.poster) }
    }
    private func start(_ e: Episode, fromStart: Bool) {
        guard let i = info.episodes.firstIndex(of: e) else { return }
        vod.noteSeries(series.id)
        play = (i, fromStart)
    }
}

private struct EpisodeRow: View {
    let e: Episode
    let progress: Double?
    let watched: Bool
    var body: some View {
        HStack(spacing: 24) {
            ZStack(alignment: .bottom) {
                Rectangle().fill(Color.black.opacity(0.3))
                if let s = e.still, let u = URL(string: s) {
                    AsyncImage(url: u) { phase in if let img = phase.image { img.resizable().scaledToFill() } }
                }
                if let p = progress, p > 0.01 { ProgressView(value: p).tint(Theme.accent).padding(8) }
            }
            .frame(width: 210, height: 118).clipShape(RoundedRectangle(cornerRadius: 10))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 12) {
                    Text("E\(e.number)").font(.system(size: 22, weight: .heavy)).opacity(0.75)
                    Text(e.title).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                    if watched { Image(systemName: "checkmark.circle.fill").font(.system(size: 24)) }
                }
                if let p = e.plot { Text(p).font(.system(size: 20)).lineLimit(2).opacity(0.8) }
                let meta = [airDateText(e.aired), e.duration].compactMap { $0 }
                if !meta.isEmpty { Text(meta.joined(separator: "  ·  ")).font(.system(size: 18)).opacity(0.65) }
            }
            Spacer(minLength: 0)
        }
    }
}

/// Fullscreen player for movies and episodes.
/// OK / Play-Pause pause · ◀▶ 10 s back / forward · ▲▼ show info · Menu hide info, then back
struct VODPlayerView: View {
    let items: [PlayItem]
    @State var index: Int
    let fromStart: Bool
    @EnvironmentObject var pc: PlayerController
    @EnvironmentObject var vod: VODLibrary
    @Environment(\.dismiss) private var dismiss
    @State private var paused = false
    @State private var overlayUntil = Date().addingTimeInterval(5)
    @State private var now = Date()
    @State private var pos: Double = 0
    @State private var dur: Double = 0
    @State private var lastSave = Date()
    @StateObject private var trackMenu = TrackMenu()
    @State private var tracksApplied = false
    @ObservedObject private var reminders = Reminders.shared

    init(items: [PlayItem], index: Int, fromStart: Bool) {
        self.items = items
        self._index = State(initialValue: index)
        self.fromStart = fromStart
    }

    private var item: PlayItem { items[index] }
    private let ciDebug = ["episodeplay", "movieplay"].contains(UserDefaults.standard.string(forKey: "screen") ?? "")   // keep info up in CI screenshots
    private var showOverlay: Bool { paused || now < overlayUntil || ciDebug }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VideoSurface(player: pc.player).ignoresSafeArea()
            if let e = pc.error {
                Text(e).font(.system(size: 30, weight: .medium)).padding(40)
                    .background(RoundedRectangle(cornerRadius: 24).fill(Color.black.opacity(0.75)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if showOverlay && !trackMenu.open { overlay.transition(.opacity) }
            if trackMenu.open {
                TrackPanel(audio: trackMenu.audio, subs: trackMenu.subs, audioSel: trackMenu.audioSel, subSel: trackMenu.subSel, column: trackMenu.column, row: trackMenu.row)
                    .transition(.opacity)
            }
            RemoteInput(onPress: handle, onFocus: { _ in }, allowLeave: { _ in false }).ignoresSafeArea()
        }
        .animation(.easeOut(duration: 0.25), value: showOverlay)
        .onAppear { startItem(fromStart: fromStart) }
        .reminderAlert()
        .onChange(of: reminders.closeVOD) { _, c in if c { reminders.closeVOD = false; dismiss() } }
        .onDisappear { save(); pc.stop() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                now = Date(); pos = pc.position; dur = pc.duration
                if !tracksApplied, pos > 1 { let ok = await pc.applyPreferredTracks(); tracksApplied = ok || pos > 20 }   // languages chosen last time
                if now.timeIntervalSince(lastSave) > 10 { save() }
            }
        }
    }

    private func startItem(fromStart: Bool) {
        let at = fromStart ? 0 : vod.resumePosition(item.id)
        pc.onEnded = { finished() }
        tracksApplied = false
        pc.playVOD(id: item.id, url: item.url, at: at)
        TopShelf.shared.note(item)
        paused = false
        flash()
    }

    private func finished() {
        // engines can report "ended" while switching or when a stream drops: only a real ending counts
        let d = pc.duration, p = pc.position
        if d <= 0 || p < d * 0.9 {
            if pc.error == nil && d > 0 && p < d * 0.9 && pc.engine == .vlc { return }   // VLC hiccup while starting: keep going
            if d <= 0 { pc.error = "Playback stopped. Press Menu and try again." }
            return
        }
        vod.setWatched(item.id, true)
        if index + 1 < items.count {
            index += 1
            startItem(fromStart: true)
        } else {
            dismiss()
        }
    }

    private func save() {
        lastSave = Date()
        let p = pc.position, d = pc.duration
        vod.saveProgress(item.id, position: p, duration: d, seriesId: item.seriesId)
    }

    private func flash() { overlayUntil = Date().addingTimeInterval(5); now = Date() }

    private func togglePause() {
        paused.toggle()
        pc.setPaused(paused)
        if paused { save() }
        flash()
    }

    private func handle(_ type: UIPress.PressType) -> Bool {
        if trackMenu.open { return trackMenu.handle(type, pc) }
        switch type {
        case .downArrow: Task { await trackMenu.show(pc) }
        case .select, .playPause: togglePause()
        case .leftArrow: pc.seek(by: -10); flash()
        case .rightArrow: pc.seek(by: 10); flash()
        case .upArrow: flash()
        case .menu:
            if showOverlay && !paused { overlayUntil = Date(); now = Date() } else { save(); dismiss() }
        default: return false
        }
        return true
    }

    private var overlay: some View {
        VStack(alignment: .leading, spacing: 16) {
            HStack(alignment: .firstTextBaseline, spacing: 18) {
                Text(item.title).font(.system(size: 40, weight: .heavy)).lineLimit(1)
                if !item.subtitle.isEmpty { Text(item.subtitle).font(.system(size: 28, weight: .semibold)).foregroundStyle(Theme.text2).lineLimit(1) }
                Spacer()
                ForEach(pc.streamTags(), id: \.self) { t in
                    Text(t).font(.system(size: 20, weight: .heavy)).padding(.horizontal, 12).padding(.vertical, 4)
                        .background(Capsule().fill(Color.white.opacity(0.18)))
                }
                Text(clock(now)).font(.system(size: 34, weight: .bold)).monospacedDigit()
            }
            ProgressView(value: dur > 0 ? min(1, pos / dur) : 0).tint(Theme.accent)
            HStack {
                Text(timeText(pos)).monospacedDigit()
                if paused { Label("Paused", systemImage: "pause.fill").padding(.leading, 20) }
                Spacer()
                Text("OK pause · ◀▶ 10 s · ▼ audio & subtitles · Menu back").foregroundStyle(Theme.muted)
                Spacer()
                Text(dur > 0 ? "-" + timeText(max(0, dur - pos)) : "").monospacedDigit()
            }
            .font(.system(size: 22, weight: .semibold))
        }
        .padding(.horizontal, 80).padding(.top, 60).padding(.bottom, 56)
        .frame(maxWidth: .infinity)
        .background(LinearGradient(colors: [.clear, hex(0x04103C, 0.88), hex(0x04103C, 0.97)], startPoint: .top, endPoint: .bottom))
    }
}

func timeText(_ s: Double) -> String {
    let t = Int(max(0, s))
    return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
}
