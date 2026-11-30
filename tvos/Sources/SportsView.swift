import SwiftUI

/// Sports hub: football, cricket and F1 found in the guide, with live scores and team crests
struct SportsView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var epg: EPGStore
    @EnvironmentObject var pc: PlayerController
    @State private var events: [SportsEvent] = []
    @State private var eventChannels: [SportsEvent] = []
    @State private var scores: [String: Score] = [:]
    @State private var crests: [String: [String?]] = [:]
    @State private var filter: Sport? = nil
    @State private var showReplays = false
    @State private var scanning = true
    @State private var pick: SportsEvent?
    @State private var showFull = false
    @State private var now = Date()

    private var visible: [SportsEvent] {
        events.filter { (filter == nil || $0.sport == filter) && (showReplays || !$0.replay) && ($0.stop ?? .distantFuture) > now }
    }

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 30) {
                filters
                if scanning && events.isEmpty {
                    HStack(spacing: 16) { ProgressView(); Text("Looking through the TV guide…") }.font(.system(size: 26)).foregroundStyle(Theme.text2)
                } else if epg.data == nil {
                    Text("Sports appear once the TV guide has loaded for this playlist.").font(.system(size: 26)).foregroundStyle(Theme.text2)
                } else if visible.isEmpty && eventChannels.isEmpty {
                    Text("No football, cricket or Formula 1 found in the guide for the next few days.").font(.system(size: 26)).foregroundStyle(Theme.text2)
                }
                let live = visible.filter { $0.isLive(now) }
                if !live.isEmpty { section("Live now", live) }
                ForEach(dayGroups(visible.filter { !$0.isLive(now) }), id: \.0) { day, list in section(day, list) }
                let evc = eventChannels.filter { filter == nil || $0.sport == filter }
                if !evc.isEmpty { section("Event channels", evc) }
            }
            .padding(.horizontal, 70).padding(.vertical, 20)
        }
        .task(id: "\(epg.version)-\(lib.version)") { await scan() }
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                now = Date()
                await refreshScores()
            }
        }
        .confirmationDialog(pick?.title ?? "", isPresented: Binding(get: { pick != nil }, set: { if !$0 { pick = nil } }), titleVisibility: .visible) {
            if let e = pick {
                ForEach(e.channels.prefix(12)) { ch in Button(ch.name) { play(ch, e) } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .fullScreenCover(isPresented: $showFull) { FullPlayerView() }
    }

    // MARK: data
    private func scan() async {
        scanning = true
        let data = epg.data, chans = lib.channels
        let r = await Task.detached(priority: .userInitiated) { SportsScanner.scan(data: data, channels: chans) }.value
        events = r.events
        eventChannels = r.eventChannels
        scanning = false
        await refreshScores()
        for e in (events.filter { !$0.replay } + eventChannels).prefix(80) where e.sport != .f1 && crests[e.id] == nil {
            if Task.isCancelled { return }
            if let c = await ScoreService.shared.crests(for: e) { crests[e.id] = c }
        }
    }

    private func refreshScores() async {
        let started = events.filter { !$0.replay && ($0.start ?? .distantFuture) <= Date().addingTimeInterval(300) && ($0.stop ?? .distantPast) > Date().addingTimeInterval(-3 * 3600) }
        if started.isEmpty { return }
        let s = await ScoreService.shared.scores(for: Array(started.prefix(60)))
        scores.merge(s) { _, new in new }
    }

    private func play(_ ch: Channel, _ e: SportsEvent) {
        pc.play(ch, in: e.channels)
        showFull = true
    }

    private func dayGroups(_ list: [SportsEvent]) -> [(String, [SportsEvent])] {
        let cal = Calendar.current
        var out: [(String, [SportsEvent])] = []
        for e in list {
            guard let s = e.start else { continue }
            let label: String
            if cal.isDateInToday(s) { label = "Later today" }
            else if cal.isDateInTomorrow(s) { label = "Tomorrow" }
            else { let f = DateFormatter(); f.dateFormat = "EEEE d MMMM"; label = f.string(from: s) }
            if let i = out.firstIndex(where: { $0.0 == label }) { out[i].1.append(e) } else { out.append((label, [e])) }
        }
        return out
    }

    // MARK: views
    private var filters: some View {
        HStack(spacing: 18) {
            Button { filter = nil } label: { Text("All") }.buttonStyle(PillStyle(primary: filter == nil))
            ForEach(Sport.allCases, id: \.self) { s in
                Button { filter = s } label: { Label(s.label, systemImage: s.symbol) }.buttonStyle(PillStyle(primary: filter == s))
            }
            Spacer()
            Button { showReplays.toggle() } label: { Label(showReplays ? "Hiding nothing" : "Highlights hidden", systemImage: showReplays ? "eye" : "eye.slash") }
                .buttonStyle(PillStyle())
        }
        .focusSection()
    }

    private func section(_ title: String, _ list: [SportsEvent]) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(.system(size: 36, weight: .heavy))
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(540), spacing: 40), count: 3), alignment: .leading, spacing: 40) {
                ForEach(list) { e in
                    Button {
                        if e.channels.count == 1, let ch = e.channels.first { play(ch, e) } else { pick = e }
                    } label: {
                        SportsCard(event: e, score: scores[e.id], crests: crests[e.id], now: now)
                    }
                    .buttonStyle(.card)
                }
            }
        }
        .focusSection()
    }
}

private struct SportsCard: View {
    let event: SportsEvent
    let score: Score?
    let crests: [String?]?
    let now: Date

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 10) {
                Image(systemName: event.sport.symbol).foregroundStyle(event.sport.color)
                Text(event.sport.label.uppercased()).font(.system(size: 17, weight: .heavy)).foregroundStyle(event.sport.color)
                Spacer()
                if score?.isLive == true || (score == nil && event.isLive(now)) {
                    Text("LIVE").font(.system(size: 16, weight: .heavy)).padding(.horizontal, 10).padding(.vertical, 3).background(Capsule().fill(Color.red))
                } else if let s = event.start {
                    Text(clock(s)).font(.system(size: 22, weight: .bold)).monospacedDigit()
                } else if !event.time.isEmpty {
                    Text(event.time).font(.system(size: 22, weight: .bold))
                }
            }
            if let c = crests, let names = ScoreService.teams(from: event.title) {
                HStack(spacing: 14) {
                    crest(c[safe: 0] ?? nil, names[0])
                    Text(names[0]).font(.system(size: 22, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading)
                    Text(scoreText).font(.system(size: 30, weight: .heavy)).monospacedDigit()
                    Text(names[1]).font(.system(size: 22, weight: .semibold)).lineLimit(1).frame(maxWidth: .infinity, alignment: .trailing)
                    crest(c[safe: 1] ?? nil, names[1])
                }
                Text(event.title).font(.system(size: 18)).foregroundStyle(.secondary).lineLimit(1)
            } else {
                Text(event.title).font(.system(size: 26, weight: .bold)).lineLimit(2).frame(minHeight: 66, alignment: .topLeading)
                if let s = score {
                    Text(s.top.isEmpty ? "\(s.homeName) \(s.homeScore) – \(s.awayScore) \(s.awayName)" : s.top.enumerated().map { "\($0.offset + 1). \($0.element)" }.joined(separator: "   "))
                        .font(.system(size: 22, weight: .bold)).foregroundStyle(Theme.accent).lineLimit(1)
                }
            }
            HStack {
                if let s = score, !s.clock.isEmpty { Text(s.clock).font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.accent).lineLimit(1) }
                Spacer(minLength: 6)
                Text(event.channels.count == 1 ? event.channels[0].name : "\(event.channels.count) channels")
                    .font(.system(size: 18)).foregroundStyle(.secondary).lineLimit(1)
            }
            if let n = score?.note, !n.isEmpty, event.sport == .cricket { Text(n).font(.system(size: 17)).foregroundStyle(.secondary).lineLimit(1) }
        }
        .padding(24)
        .frame(width: 540, height: 230, alignment: .topLeading)
        .background(LinearGradient(colors: [event.sport.color.opacity(0.22), Theme.card], startPoint: .topLeading, endPoint: .bottomTrailing))
    }

    private var scoreText: String {
        guard let s = score, s.top.isEmpty, !(s.homeScore.isEmpty && s.awayScore.isEmpty) else { return "v" }
        return event.sport == .cricket ? "\(s.homeScore) · \(s.awayScore)" : "\(s.homeScore) – \(s.awayScore)"
    }

    @ViewBuilder private func crest(_ url: String?, _ name: String) -> some View {
        ZStack {
            Circle().fill(Color.white.opacity(0.1))
            if let u = url.flatMap(URL.init(string:)) {
                AsyncImage(url: u) { p in if let i = p.image { i.resizable().scaledToFit().padding(4) } else { initials(name) } }
            } else { initials(name) }
        }
        .frame(width: 58, height: 58)
    }
    private func initials(_ n: String) -> some View {
        Text(String(n.split(separator: " ").compactMap { $0.first }.prefix(2))).font(.system(size: 18, weight: .heavy))
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
