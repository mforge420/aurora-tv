import SwiftUI

/// Groups | channels | preview + programme details. OK previews a channel, OK again goes fullscreen.
struct LiveView: View {
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pc: PlayerController
    @State private var group = UserDefaults.standard.string(forKey: "liveGroup") ?? Library.allGroup
    @State private var channels: [Channel] = []
    @State private var focused: Channel?
    @State private var showFull = false
    @State private var menuFor: Channel?
    @FocusState private var focus: Focus?

    enum Focus: Hashable { case group(String), channel(String) }

    var body: some View {
        HStack(alignment: .top, spacing: 36) {
            groupColumn.frame(width: 400)
            channelColumn.frame(width: 640)
            InfoPanel(channel: focused ?? pc.current)
        }
        .padding(.horizontal, 50)
        .padding(.top, 10)
        .onAppear { reload(keep: true) }
        .onChange(of: lib.version) { reload(keep: true) }
        .onChange(of: focus) { _, f in
            switch f {
            case .group(let g)?: if g != group { group = g; UserDefaults.standard.set(g, forKey: "liveGroup"); reload(keep: false) }
            case .channel(let id)?: focused = channels.first { $0.id == id }
            default: break
            }
        }
        .fullScreenCover(isPresented: $showFull) { FullPlayerView() }
        .confirmationDialog(menuFor?.name ?? "", isPresented: Binding(get: { menuFor != nil }, set: { if !$0 { menuFor = nil } }), titleVisibility: .visible) {
            if let ch = menuFor {
                Button("Watch fullscreen") { pc.play(ch, in: channels); showFull = true }
                Button(lib.isFav(ch.id) ? "Remove from favorites" : "Add to favorites") { lib.toggleFav(ch.id) }
                if lib.recents.contains(ch.id) { Button("Remove from recently watched") { lib.removeRecent(ch.id) } }
                if group == Library.recentGroup && !lib.recents.isEmpty { Button("Clear recently watched", role: .destructive) { lib.clearRecents() } }
            }
            Button("Cancel", role: .cancel) {}
        }
        .task {
            // test hook for the simulator (CI): open the first channel fullscreen
            if UserDefaults.standard.string(forKey: "screen") == "player", let ch = channels.first {
                pc.play(ch, in: channels); showFull = true
            }
        }
    }

    private func reload(keep: Bool) {
        if !lib.groups.contains(where: { $0.name == group }) { group = Library.allGroup }
        channels = lib.channels(in: group)
        if !keep || focused == nil { focused = channels.first(where: { $0.id == pc.current?.id }) ?? channels.first }
    }

    private var groupColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(lib.active?.name ?? "Groups").font(.system(size: 26, weight: .bold)).foregroundStyle(Theme.text2).padding(.leading, 8)
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(lib.groups) { g in
                        Button {
                            focus = .channel(channels.first?.id ?? "")
                        } label: {
                            HStack {
                                Text(displayGroup(g.name)).font(.system(size: 26, weight: .semibold)).lineLimit(1)
                                Spacer(minLength: 10)
                                Text("\(g.count)").font(.system(size: 22, weight: .medium)).opacity(0.7)
                            }
                        }
                        .buttonStyle(RowStyle(selected: g.name == group, height: 62))
                        .focused($focus, equals: .group(g.name))
                        .contextMenu {
                            if lib.allGroups.contains(g.name) {
                                Button { lib.moveGroup(g.name, by: nil) } label: { Label("Move to top", systemImage: "arrow.up.to.line") }
                                Button { lib.moveGroup(g.name, by: -1) } label: { Label("Move up", systemImage: "arrow.up") }
                                Button { lib.moveGroup(g.name, by: 1) } label: { Label("Move down", systemImage: "arrow.down") }
                                Button(role: .destructive) { lib.hideGroup(g.name) } label: { Label("Hide this category", systemImage: "eye.slash") }
                            }
                        }
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 10)
            }
        }
    }

    private var channelColumn: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline) {
                Text(displayGroup(group)).font(.system(size: 34, weight: .heavy)).lineLimit(1)
                Spacer()
                Text("\(channels.count) channels").font(.system(size: 22)).foregroundStyle(Theme.text2)
            }
            .padding(.horizontal, 8)
            Text(group == Library.favGroup ? "Hold OK on a channel to reorder or remove it" : "Hold OK: favorite · hold OK on a category to move or hide it")
                .font(.system(size: 18)).foregroundStyle(Theme.muted).padding(.horizontal, 8).padding(.top, -8)
            if channels.isEmpty {
                Text(group == Library.favGroup ? "No favorites yet. Hold OK on a channel to add it." : "No channels here")
                    .font(.system(size: 26)).foregroundStyle(Theme.text2).padding(30)
            }
            ScrollView {
                LazyVStack(spacing: 8) {
                    ForEach(channels) { ch in
                        Button { activate(ch) } label: { ChannelRow(ch: ch, playing: pc.current?.id == ch.id, fav: lib.isFav(ch.id)) }
                            .buttonStyle(RowStyle(height: 84))
                            .focused($focus, equals: .channel(ch.id))
                            .contextMenu {
                                Button { lib.toggleFav(ch.id) } label: {
                                    Label(lib.isFav(ch.id) ? "Remove from favorites" : "Add to favorites", systemImage: lib.isFav(ch.id) ? "star.slash" : "star")
                                }
                                if group == Library.favGroup {
                                    Button { lib.moveFav(ch.id, by: nil) } label: { Label("Move to top", systemImage: "arrow.up.to.line") }
                                    Button { lib.moveFav(ch.id, by: -1) } label: { Label("Move up", systemImage: "arrow.up") }
                                    Button { lib.moveFav(ch.id, by: 1) } label: { Label("Move down", systemImage: "arrow.down") }
                                }
                                if lib.recents.contains(ch.id) { Button("Remove from recently watched") { lib.removeRecent(ch.id) } }
                            }
                    }
                }
                .padding(.vertical, 12).padding(.horizontal, 10)
            }
        }
    }

    private func activate(_ ch: Channel) {
        if pc.current?.id == ch.id && pc.error == nil { showFull = true } else { pc.play(ch, in: channels) }
    }
}

struct ChannelRow: View {
    let ch: Channel
    let playing: Bool
    let fav: Bool
    var body: some View {
        HStack(spacing: 18) {
            Text("\(ch.num)").font(.system(size: 22, weight: .bold)).monospacedDigit().opacity(0.7).frame(width: 64, alignment: .trailing)
            ChannelLogo(channel: ch, width: 84, height: 50)
            Text(ch.name).font(.system(size: 26, weight: .semibold)).lineLimit(1)
            Spacer(minLength: 6)
            if fav { Image(systemName: "star.fill").font(.system(size: 20)).opacity(0.8) }
            if playing { Image(systemName: "speaker.wave.2.fill").font(.system(size: 22)) }
        }
    }
}

/// Preview video + what's on
struct InfoPanel: View {
    let channel: Channel?
    @EnvironmentObject var lib: Library
    @EnvironmentObject var pc: PlayerController
    @State private var progs: [Programme] = []

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            ZStack {
                RoundedRectangle(cornerRadius: 24).fill(Color.black)
                if pc.current != nil { VideoSurface(player: pc.player).clipShape(RoundedRectangle(cornerRadius: 24)) }
                else {
                    VStack(spacing: 12) {
                        Image(systemName: "play.tv").font(.system(size: 60))
                        Text("Press OK on a channel to preview").font(.system(size: 24))
                    }.foregroundStyle(Theme.text2)
                }
                if let e = pc.error {
                    Text(e).font(.system(size: 22, weight: .medium)).multilineTextAlignment(.center).padding(24)
                        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Color.black.opacity(0.7))
                        .clipShape(RoundedRectangle(cornerRadius: 24))
                }
            }
            .aspectRatio(16 / 9, contentMode: .fit)
            if let ch = channel {
                HStack(spacing: 18) {
                    ChannelLogo(channel: ch, width: 110, height: 66)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(ch.num) · \(ch.group)").font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.accent).lineLimit(1)
                        Text(ch.name).font(.system(size: 34, weight: .heavy)).lineLimit(1)
                    }
                }
                if let now = progs.first(where: { $0.isLive }) {
                    VStack(alignment: .leading, spacing: 10) {
                        HStack(spacing: 14) {
                            Text("NOW").font(.system(size: 18, weight: .heavy)).padding(.horizontal, 10).padding(.vertical, 4)
                                .background(Capsule().fill(Color.red.opacity(0.85)))
                            Text("\(clock(now.start)) – \(clock(now.stop))").font(.system(size: 24, weight: .semibold))
                        }
                        Text(now.title).font(.system(size: 30, weight: .bold)).lineLimit(2)
                        ProgressView(value: now.progress).tint(Theme.accent)
                        if !now.desc.isEmpty { Text(now.desc).font(.system(size: 22)).foregroundStyle(Theme.text2).lineLimit(3) }
                    }
                    ForEach(progs.filter { $0.start > Date() }.prefix(2), id: \.self) { p in
                        HStack(spacing: 18) {
                            Text(clock(p.start)).font(.system(size: 22, weight: .semibold)).monospacedDigit().foregroundStyle(Theme.text2)
                            Text(p.title).font(.system(size: 24)).lineLimit(1)
                        }
                    }
                } else {
                    Text("No programme information").font(.system(size: 24)).foregroundStyle(Theme.text2)
                }
            }
            Spacer()
        }
        .task(id: channel?.id) {
            progs = []
            guard let ch = channel else { return }
            try? await Task.sleep(for: .milliseconds(250))   // don't fetch for every channel scrolled past
            if Task.isCancelled { return }
            progs = await lib.programmes(for: ch)
        }
    }
}
