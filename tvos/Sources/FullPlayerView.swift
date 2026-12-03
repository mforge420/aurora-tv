import AVFoundation
import SwiftUI
import UIKit

/// Fullscreen player. Remote: ▲▼ change channel · OK show/hide info · ◀▶ info · Play/Pause pause · Menu hide info, then back.
/// Keys come through RemoteInput (like the guide) so they always reach this screen.
struct FullPlayerView: View {
    @EnvironmentObject var pc: PlayerController
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @State private var bannerUntil = Date().addingTimeInterval(6)
    @State private var pinned = UserDefaults.standard.string(forKey: "screen") == "player"   // OK keeps the info on screen (pinned in CI screenshots)
    @State private var now = Date()
    @State private var progs: [Programme] = []
    @State private var paused = false
    @State private var recentsOpen = false
    @State private var recentSel = 0
    @State private var rowFavs = false                          // the ◀▶ row shows favourites instead of recents
    @State private var recentNow: [String: Programme] = [:]     // what's on now, per recent channel
    @StateObject private var trackMenu = TrackMenu()

    private var recentList: [Channel] { lib.channels(in: Library.recentGroup) }
    private var rowList: [Channel] { lib.channels(in: rowFavs ? Library.favGroup : Library.recentGroup) }
    /// On the favourites row, a first tile adds the channel being watched
    private var addTile: Channel? { rowFavs ? pc.current.flatMap { lib.isFav($0.id) ? nil : $0 } : nil }
    private var rowCount: Int { rowList.count + (addTile == nil ? 0 : 1) }

    private var showBanner: Bool { pinned || now < bannerUntil }

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VideoSurface(player: pc.player).ignoresSafeArea()
            if let e = pc.error {
                Text(e).font(.system(size: 30, weight: .medium)).multilineTextAlignment(.center).padding(40)
                    .background(RoundedRectangle(cornerRadius: 24).fill(Color.black.opacity(0.75)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if paused {
                Label("Paused", systemImage: "pause.fill").font(.system(size: 30, weight: .bold))
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(Capsule().fill(Color.black.opacity(0.6)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing).padding(60)
            }
            if trackMenu.open {
                TrackPanel(audio: trackMenu.audio, subs: trackMenu.subs, audioSel: trackMenu.audioSel, subSel: trackMenu.subSel, column: trackMenu.column, row: trackMenu.row)
                    .transition(.opacity)
            } else if recentsOpen {
                RecentsRow(channels: rowList, selected: recentSel, current: pc.current?.id, onNow: recentNow, now: now, favorites: rowFavs, addTile: addTile)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else if showBanner, let ch = pc.current {
                InfoBanner(channel: ch, progs: progs, now: now, paused: paused, tags: pc.streamTags())
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            RemoteInput(onPress: handle, onFocus: { _ in }, allowLeave: { _ in false })
                .ignoresSafeArea()
        }
        .animation(.easeOut(duration: 0.25), value: showBanner)
        .animation(.easeOut(duration: 0.2), value: recentsOpen)
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(for: .milliseconds(500))
                now = Date()
            }
        }
        .task(id: pc.current?.id) {
            progs = []
            if let ch = pc.current { progs = await lib.programmes(for: ch) }
        }
        .onAppear { pc.fps.start(); Reminders.shared.liveVisible = true }
        .onDisappear { pc.fps.stop(); if paused { pc.setPaused(false) }; Reminders.shared.liveVisible = false }
        .reminderAlert()
    }

    private func flash() { bannerUntil = Date().addingTimeInterval(6); now = Date() }

    private func handle(_ type: UIPress.PressType) -> Bool {
        if trackMenu.open { return trackMenu.handle(type, pc) }
        if recentsOpen { return handleRecents(type) }
        switch type {
        case .upArrow: pc.zap(-1); paused = false; flash()
        case .downArrow: pc.zap(1); paused = false; flash()
        case .leftArrow, .rightArrow:
            guard pc.current != nil || !recentList.isEmpty else { flash(); return true }
            openRow(favorites: recentList.isEmpty)
        case .select:
            // OK shows the info; OK again opens audio & subtitles
            if showBanner { Task { await trackMenu.show(pc) } } else { pinned = true }
            now = Date()
        case .playPause:
            paused.toggle()
            pc.setPaused(paused)
            flash()
        case .menu:
            if showBanner { pinned = false; bannerUntil = Date(); now = Date() } else { dismiss() }
        default:
            return false
        }
        return true
    }

    private func openRow(favorites: Bool) {
        rowFavs = favorites
        let list = rowList
        // recents start on the channel watched before this one, for a quick flip back; favourites on the one playing
        if favorites { recentSel = (addTile == nil ? 0 : 1) + (list.firstIndex { $0.id == pc.current?.id } ?? 0) }
        else { recentSel = list.first?.id == pc.current?.id && list.count > 1 ? 1 : 0 }
        recentSel = min(recentSel, max(0, rowCount - 1))
        recentsOpen = true
        Task {
            let t = Date()
            for ch in list where recentNow[ch.id].map({ $0.stop <= t }) ?? true {
                if let p = await lib.programmes(for: ch).first(where: { $0.start <= t && $0.stop > t }) { recentNow[ch.id] = p }
            }
        }
    }

    private func handleRecents(_ type: UIPress.PressType) -> Bool {
        let list = rowList
        let offset = addTile == nil ? 0 : 1
        let i = recentSel - offset            // index in list (-1 = the "add" tile)
        switch type {
        case .leftArrow: recentSel = max(0, recentSel - 1)
        case .rightArrow: recentSel = min(max(0, rowCount - 1), recentSel + 1)
        case .upArrow, .downArrow: openRow(favorites: !rowFavs)
        case .select:
            if i == -1, let ch = addTile {
                lib.toggleFav(ch.id)
                lib.show("★ \(ch.name) added to favorites")
                recentSel = list.count          // now the last tile (no add tile any more)
            } else if list.indices.contains(i) {
                let ch = list[i]; recentsOpen = false
                if ch.id != pc.current?.id { pc.jump(to: ch); paused = false }
                flash()
            }
        case .playPause:   // remove the highlighted channel from this row
            if list.indices.contains(i) {
                if rowFavs { lib.toggleFav(list[i].id) } else { lib.removeRecent(list[i].id) }
                let n = rowCount
                if n == 0 { recentsOpen = false } else { recentSel = min(recentSel, n - 1) }
            }
        case .menu: recentsOpen = false
        default: return false
        }
        return true
    }
}

/// Row of recently watched channels over the bottom of the player (◀ ▶ in the player)
struct RecentsRow: View {
    let channels: [Channel]
    let selected: Int
    let current: String?
    var onNow: [String: Programme] = [:]
    var now = Date()
    var favorites = false
    var addTile: Channel? = nil

    var body: some View {
        let offset = addTile == nil ? 0 : 1
        return VStack(alignment: .leading, spacing: 18) {
            HStack(spacing: 16) {
                tab("Recent channels", icon: "clock.arrow.circlepath", on: !favorites)
                tab("Favorites", icon: "star.fill", on: favorites)
                Spacer()
                Text("◀ ▶ browse · ▲▼ recent / favorites · OK watch · Play/Pause remove · Menu close").font(.system(size: 20)).foregroundStyle(Theme.muted)
            }
            if channels.isEmpty && addTile == nil {
                Text(favorites ? "No favorites yet" : "No recent channels").font(.system(size: 26)).foregroundStyle(Theme.text2).frame(height: 230)
            }
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 22) {
                        if let ch = addTile {
                            VStack(spacing: 10) {
                                ZStack {
                                    RoundedRectangle(cornerRadius: 14).fill(Color.white.opacity(0.06)).frame(width: 200, height: 112)
                                    Image(systemName: "star.fill").font(.system(size: 50)).foregroundStyle(Theme.accent)
                                }
                                Text("Add to favorites").font(.system(size: 21, weight: .semibold)).lineLimit(1).frame(width: 220)
                                Text(ch.name).font(.system(size: 19)).foregroundStyle(Theme.text2).lineLimit(1).frame(width: 220)
                                Text("Watching now").font(.system(size: 17, weight: .bold)).foregroundStyle(Theme.accent)
                            }
                            .padding(16)
                            .background(RoundedRectangle(cornerRadius: 20).fill(selected == 0 ? Color.white.opacity(0.22) : Color.white.opacity(0.07)))
                            .overlay(RoundedRectangle(cornerRadius: 20).stroke(selected == 0 ? Theme.accent : .clear, lineWidth: 4))
                            .scaleEffect(selected == 0 ? 1.06 : 1)
                            .id(0)
                        }
                        ForEach(Array(channels.enumerated()), id: \.element.id) { j, ch in
                            let i = j + offset
                            VStack(spacing: 10) {
                                ChannelLogo(channel: ch, width: 200, height: 112)
                                Text(ch.name).font(.system(size: 21, weight: .semibold)).lineLimit(1).frame(width: 220)
                                if let p = onNow[ch.id], p.stop > now {
                                    Text(p.title).font(.system(size: 19)).foregroundStyle(Theme.text2).lineLimit(1).frame(width: 220)
                                    ProgressView(value: min(1, max(0, now.timeIntervalSince(p.start) / p.stop.timeIntervalSince(p.start))))
                                        .tint(Theme.accent).frame(width: 200)
                                } else {
                                    Text("No programme information").font(.system(size: 17)).foregroundStyle(Theme.muted).lineLimit(1).frame(width: 220)
                                }
                                Text(ch.id == current ? "Watching now" : "\(ch.num)").font(.system(size: 17, weight: .bold))
                                    .foregroundStyle(ch.id == current ? Theme.accent : Theme.muted)
                            }
                            .padding(16)
                            .background(RoundedRectangle(cornerRadius: 20).fill(i == selected ? Color.white.opacity(0.22) : Color.white.opacity(0.07)))
                            .overlay(RoundedRectangle(cornerRadius: 20).stroke(i == selected ? Theme.accent : .clear, lineWidth: 4))
                            .scaleEffect(i == selected ? 1.06 : 1)
                            .id(i)
                        }
                    }
                    .padding(.vertical, 14).padding(.horizontal, 8)
                }
                .onChange(of: selected) { _, s in withAnimation(.easeOut(duration: 0.2)) { proxy.scrollTo(s, anchor: .center) } }
                .onAppear { proxy.scrollTo(selected, anchor: .center) }
                .onChange(of: favorites) { proxy.scrollTo(selected, anchor: .center) }
            }
        }
        .padding(.horizontal, 70).padding(.top, 40).padding(.bottom, 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.clear, hex(0x04103C, 0.9), hex(0x04103C, 0.97)], startPoint: .top, endPoint: .bottom))
    }

    private func tab(_ title: String, icon: String, on: Bool) -> some View {
        Label(title, systemImage: icon).font(.system(size: on ? 30 : 24, weight: .heavy))
            .foregroundStyle(on ? .white : Theme.muted)
            .padding(.horizontal, 18).padding(.vertical, 8)
            .background(Capsule().fill(on ? Theme.accent.opacity(0.3) : .clear))
    }
}

/// Channel info at the bottom of the fullscreen player
struct InfoBanner: View {
    let channel: Channel
    let progs: [Programme]
    let now: Date
    let paused: Bool
    var tags: [String] = []

    var body: some View {
        let live = progs.first { $0.start <= now && $0.stop > now }
        let next = progs.first { $0.start >= (live?.stop ?? now) }
        return HStack(alignment: .top, spacing: 34) {
            ChannelLogo(channel: channel, width: 190, height: 114)
                .padding(12)
                .background(RoundedRectangle(cornerRadius: 20).fill(Color.white.opacity(0.08)))
            VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .firstTextBaseline, spacing: 16) {
                    Text("\(channel.num)").font(.system(size: 32, weight: .heavy)).foregroundStyle(Theme.accent)
                    Text(channel.name).font(.system(size: 36, weight: .heavy)).lineLimit(1)
                    Text(channel.group).font(.system(size: 22, weight: .semibold)).foregroundStyle(Theme.text2).lineLimit(1)
                        .padding(.horizontal, 14).padding(.vertical, 4).background(Capsule().fill(Color.white.opacity(0.12)))
                    ForEach(tags, id: \.self) { t in
                        Text(t).font(.system(size: 20, weight: .heavy)).monospacedDigit()
                            .foregroundStyle(t.hasPrefix("4K") || t.hasPrefix("1080") ? Theme.ink : (t == "VLC" ? Color.orange : .white))
                            .padding(.horizontal, 12).padding(.vertical, 4)
                            .background(Capsule().fill(t.hasPrefix("4K") || t.hasPrefix("1080") ? Theme.accent : Color.white.opacity(0.18)))
                    }
                }
                if let p = live {
                    HStack(spacing: 14) {
                        Text("NOW").font(.system(size: 18, weight: .heavy)).padding(.horizontal, 10).padding(.vertical, 3)
                            .background(Capsule().fill(Color.red.opacity(0.85)))
                        Text(p.title).font(.system(size: 32, weight: .semibold)).lineLimit(1)
                    }
                    HStack(spacing: 18) {
                        Text(clock(p.start)).monospacedDigit()
                        ProgressView(value: min(1, max(0, now.timeIntervalSince(p.start) / p.stop.timeIntervalSince(p.start))))
                            .tint(Theme.accent).frame(maxWidth: 620)
                        Text(clock(p.stop)).monospacedDigit()
                        Text(minutesLeft(p.stop)).foregroundStyle(Theme.text2)
                    }
                    .font(.system(size: 22, weight: .semibold))
                    if !p.desc.isEmpty {
                        Text(p.desc).font(.system(size: 23)).foregroundStyle(Theme.text2).lineLimit(2)
                    }
                } else {
                    Text("No programme information").font(.system(size: 28)).foregroundStyle(Theme.text2)
                }
                if let n = next {
                    HStack(spacing: 12) {
                        Text("NEXT").font(.system(size: 18, weight: .heavy)).foregroundStyle(Theme.accent)
                        Text("\(clock(n.start)) · \(n.title)").font(.system(size: 24)).lineLimit(1)
                    }
                }
            }
            Spacer(minLength: 10)
            VStack(alignment: .trailing, spacing: 10) {
                Text(clock(now)).font(.system(size: 46, weight: .bold)).monospacedDigit()
                Text("▲▼ channels · ◀▶ recent & favorites · OK info · OK twice: audio & subtitles").font(.system(size: 19)).foregroundStyle(Theme.muted)
                Text("Play/Pause · Menu back").font(.system(size: 19)).foregroundStyle(Theme.muted)
            }
        }
        .padding(.horizontal, 70).padding(.top, 44).padding(.bottom, 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(LinearGradient(colors: [.clear, hex(0x04103C, 0.88), hex(0x04103C, 0.97)], startPoint: .top, endPoint: .bottom))
    }

    private func minutesLeft(_ stop: Date) -> String {
        let m = max(1, Int(stop.timeIntervalSince(now) / 60))
        return m >= 60 ? "\(m / 60) h \(m % 60) min left" : "\(m) min left"
    }
}
