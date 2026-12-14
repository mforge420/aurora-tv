import SwiftUI

/// One search across the watched playlist: channels, movies, series and what's on TV
struct SearchView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var vod: VODLibrary
    @EnvironmentObject var epg: EPGStore
    @EnvironmentObject var pc: PlayerController
    @State private var query = UserDefaults.standard.string(forKey: "searchQuery") ?? ""     // CI can pre-fill it
    @State private var results = Results()
    @State private var searching = false
    @State private var showFull = false

    struct OnTV: Identifiable, Hashable { let id: String; let channel: Channel; let title: String; let start: Date; let stop: Date }
    struct Results { var channels: [Channel] = []; var movies: [Movie] = []; var series: [Series] = []; var onTV: [OnTV] = [] }

    var body: some View {
        NavigationStack {
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 36) {
                    if query.trimmingCharacters(in: .whitespaces).count < 2 {
                        Text("Search channels, movies, series and what's on TV. You can also type with your iPhone or use the remote's microphone.")
                            .font(.system(size: 26)).foregroundStyle(Theme.text2)
                    } else if searching && isEmpty {
                        HStack(spacing: 14) { ProgressView(); Text("Searching…") }.font(.system(size: 26))
                    } else if isEmpty {
                        Text("Nothing found for “\(query)”").font(.system(size: 28)).foregroundStyle(Theme.text2)
                    }
                    if !results.channels.isEmpty { channelSection }
                    if !results.onTV.isEmpty { onTVSection }
                    if !results.movies.isEmpty { posterRow("Movies", results.movies.map { VODTarget.movie($0) }) }
                    if !results.series.isEmpty { posterRow("Series", results.series.map { VODTarget.series($0) }) }
                }
                .padding(.horizontal, 70).padding(.vertical, 20)
            }
            .searchable(text: $query, prompt: "Channels, movies, series, programmes")
            .navigationDestination(for: VODTarget.self) { t in
                switch t {
                case .movie(let m): MovieDetailView(movie: m)
                case .series(let s): SeriesDetailView(series: s)
                }
            }
        }
        .task(id: query) {
            try? await Task.sleep(for: .milliseconds(350))       // wait for typing to pause
            if Task.isCancelled { return }
            await run(query)
        }
        .fullScreenCover(isPresented: $showFull) { FullPlayerView() }
    }

    private var isEmpty: Bool { results.channels.isEmpty && results.movies.isEmpty && results.series.isEmpty && results.onTV.isEmpty }

    private func run(_ q: String) async {
        let words = Self.words(q)
        guard !words.isEmpty, q.trimmingCharacters(in: .whitespaces).count >= 2 else { results = Results(); return }
        searching = true
        defer { searching = false }
        Task { await vod.ensureLoaded() }            // movies & series become searchable once loaded
        let chans = lib.channels, cat = vod.catalog, data = epg.data, want = vod.wanted
        let r = await Task.detached(priority: .userInitiated) { () -> Results in
            func hit(_ s: String) -> Bool { let n = Self.norm(s); return words.allSatisfy { n.contains($0) } }
            func ok(_ name: String, _ group: String) -> Bool { want.isEmpty || { let l = Lang.of(name: name, group: group); return l.isEmpty || want.contains(l) }() }
            var out = Results()
            out.channels = Array(chans.lazy.filter { hit($0.name) }.prefix(40))
            if let c = cat {
                out.movies = Array(c.movies.lazy.filter { hit($0.name) && ok($0.name, $0.group) }.prefix(40))
                out.series = Array(c.series.lazy.filter { hit($0.name) && ok($0.name, $0.group) }.prefix(40))
            }
            if let d = data {
                // programmes airing now or in the next 24 h whose title matches (each title text checked once)
                let nowM = Int32(Date().timeIntervalSince1970 / 60), endM = nowM + 24 * 60
                var titleHit: [Int32: Bool] = [:]
                var found: [OnTV] = []
                outer: for ch in chans {
                    guard let k = d.map[ch.id], let a = d.progs[k] else { continue }
                    var i = 0
                    while i + 3 < a.count {
                        defer { i += 4 }
                        if a[i + 1] <= nowM { continue }
                        if a[i] >= endM { break }
                        let ti = a[i + 2]
                        let ok: Bool
                        if let h = titleHit[ti] { ok = h } else { ok = hit(d.strings[Int(ti)]); titleHit[ti] = ok }
                        if ok {
                            found.append(OnTV(id: "\(ch.id)|\(a[i])", channel: ch, title: d.strings[Int(ti)],
                                              start: Date(timeIntervalSince1970: Double(a[i]) * 60), stop: Date(timeIntervalSince1970: Double(a[i + 1]) * 60)))
                            if found.count >= 300 { break outer }
                        }
                    }
                }
                out.onTV = Array(found.sorted { $0.start < $1.start }.prefix(40))
            }
            return out
        }.value
        if q == query { results = r }
    }

    nonisolated static func norm(_ s: String) -> String {
        s.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil).lowercased()
    }
    nonisolated static func words(_ q: String) -> [String] {
        norm(q).split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !$0.isEmpty }
    }

    // MARK: sections
    private var channelSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("Channels").font(.system(size: 34, weight: .heavy))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 30) {
                    ForEach(results.channels) { ch in
                        Button { pc.play(ch, in: results.channels); showFull = true } label: {
                            VStack(spacing: 12) {
                                ChannelLogo(channel: ch, width: 200, height: 112)
                                Text(ch.name).font(.system(size: 20, weight: .semibold)).lineLimit(1).frame(width: 240)
                                Text(ch.group).font(.system(size: 16)).foregroundStyle(.secondary).lineLimit(1).frame(width: 240)
                            }
                            .padding(18)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.vertical, 20).padding(.horizontal, 6)
            }
        }
        .focusSection()
    }

    private var onTVSection: some View {
        VStack(alignment: .leading, spacing: 16) {
            Text("On TV").font(.system(size: 34, weight: .heavy))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 30) {
                    ForEach(results.onTV) { p in
                        let live = p.start <= Date() && p.stop > Date()
                        Button {
                            if live { pc.play(p.channel, in: [p.channel]); showFull = true }
                            else { lib.show("\(p.title) starts at \(clock(p.start)) on \(p.channel.name)") }
                        } label: {
                            VStack(alignment: .leading, spacing: 8) {
                                HStack {
                                    if live { Text("LIVE").font(.system(size: 15, weight: .heavy)).padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(Color.red)) }
                                    Text("\(clock(p.start)) – \(clock(p.stop))").font(.system(size: 18, weight: .semibold)).monospacedDigit()
                                }
                                Text(p.title).font(.system(size: 22, weight: .bold)).lineLimit(2).frame(height: 56, alignment: .topLeading)
                                Text(p.channel.name).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(1)
                            }
                            .padding(20)
                            .frame(width: 380, alignment: .leading)
                        }
                        .buttonStyle(.card)
                    }
                }
                .padding(.vertical, 20).padding(.horizontal, 6)
            }
        }
        .focusSection()
    }

    private func posterRow(_ title: String, _ items: [VODTarget]) -> some View {
        VStack(alignment: .leading, spacing: 16) {
            Text(title).font(.system(size: 34, weight: .heavy))
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(items, id: \.id) { t in
                        VStack(alignment: .leading, spacing: 10) {
                            NavigationLink(value: t) { PosterImage(url: t.poster, title: t.title, progress: vod.progress(t.id), watched: vod.watched.contains(t.id), rating: t.rating, ext: RatingsStore.shared.get(t.id), width: 200, height: 300) }
                                .buttonStyle(.card)
                            Text(t.title).font(.system(size: 19, weight: .semibold)).lineLimit(2).frame(width: 200, alignment: .leading)
                        }
                    }
                }
                .padding(.vertical, 20).padding(.horizontal, 6)
            }
        }
        .focusSection()
    }
}
