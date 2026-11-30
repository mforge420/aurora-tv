import SwiftUI

/// Fullscreen: ▲▼ change channel, OK / ◀▶ show the banner, Menu goes back
struct FullPlayerView: View {
    @EnvironmentObject var pc: PlayerController
    @EnvironmentObject var lib: Library
    @Environment(\.dismiss) private var dismiss
    @State private var bannerUntil = Date().addingTimeInterval(5)
    @State private var now = Date()
    @State private var progs: [Programme] = []
    @FocusState private var focused: Bool

    var body: some View {
        ZStack(alignment: .bottom) {
            Color.black.ignoresSafeArea()
            VideoSurface(player: pc.player).ignoresSafeArea()
            if let e = pc.error {
                Text(e).font(.system(size: 30, weight: .medium)).multilineTextAlignment(.center).padding(40)
                    .background(RoundedRectangle(cornerRadius: 24).fill(Color.black.opacity(0.75)))
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            if now < bannerUntil, let ch = pc.current {
                banner(ch).transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeOut(duration: 0.25), value: now < bannerUntil)
        .focusable()
        .focused($focused)
        .onAppear { focused = true; flash() }
        .onMoveCommand { dir in
            switch dir {
            case .up: pc.zap(-1)
            case .down: pc.zap(1)
            default: break
            }
            flash()
        }
        .onPlayPauseCommand { flash() }
        .onTapGesture { flash() }
        .onExitCommand {
            if now < bannerUntil { bannerUntil = Date(); now = Date() } else { dismiss() }
        }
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
    }

    private func flash() { bannerUntil = Date().addingTimeInterval(5); now = Date() }

    private func banner(_ ch: Channel) -> some View {
        let live = progs.first { $0.isLive }
        let next = progs.first { $0.start > Date() }
        return HStack(alignment: .center, spacing: 30) {
            ChannelLogo(channel: ch, width: 160, height: 96)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 14) {
                    Text("\(ch.num)").font(.system(size: 30, weight: .heavy)).foregroundStyle(Theme.accent)
                    Text(ch.name).font(.system(size: 34, weight: .heavy)).lineLimit(1)
                }
                if let p = live {
                    Text(p.title).font(.system(size: 30, weight: .semibold)).lineLimit(1)
                    HStack(spacing: 16) {
                        Text("\(clock(p.start)) – \(clock(p.stop))").font(.system(size: 22)).monospacedDigit()
                        ProgressView(value: p.progress).tint(Theme.accent).frame(width: 420)
                    }
                } else {
                    Text("No programme information").font(.system(size: 26)).foregroundStyle(Theme.text2)
                }
                if let n = next { Text("Next \(clock(n.start)) · \(n.title)").font(.system(size: 22)).foregroundStyle(Theme.text2).lineLimit(1) }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 8) {
                Text(clock(now)).font(.system(size: 40, weight: .bold)).monospacedDigit()
                Text("▲▼ channels · Menu back").font(.system(size: 20)).foregroundStyle(Theme.text2)
            }
        }
        .padding(.horizontal, 60).padding(.vertical, 36)
        .background(LinearGradient(colors: [.clear, hex(0x04103C, 0.92), hex(0x04103C, 0.97)], startPoint: .top, endPoint: .bottom))
    }
}
