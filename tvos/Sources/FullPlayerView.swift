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
            if showBanner, let ch = pc.current {
                InfoBanner(channel: ch, progs: progs, now: now, paused: paused, tags: pc.streamTags())
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            RemoteInput(onPress: handle, onFocus: { _ in }, allowLeave: { _ in false })
                .ignoresSafeArea()
        }
        .animation(.easeOut(duration: 0.25), value: showBanner)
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
        .onAppear { pc.fps.start() }
        .onDisappear { pc.fps.stop(); if paused { pc.player.play() } }
    }

    private func flash() { bannerUntil = Date().addingTimeInterval(6); now = Date() }

    private func handle(_ type: UIPress.PressType) -> Bool {
        switch type {
        case .upArrow: pc.zap(-1); paused = false; flash()
        case .downArrow: pc.zap(1); paused = false; flash()
        case .leftArrow, .rightArrow: flash()
        case .select:
            if showBanner { pinned = false; bannerUntil = Date() } else { pinned = true }
            now = Date()
        case .playPause:
            paused.toggle()
            if paused { pc.player.pause() } else { pc.player.play() }
            flash()
        case .menu:
            if showBanner { pinned = false; bannerUntil = Date(); now = Date() } else { dismiss() }
        default:
            return false
        }
        return true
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
                            .foregroundStyle(t.hasPrefix("4K") || t.hasPrefix("1080") ? Theme.ink : .white)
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
                Text("▲▼ channels · OK info").font(.system(size: 19)).foregroundStyle(Theme.muted)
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
