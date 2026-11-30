import AVFoundation
import SwiftUI
import UIKit

/// One AVPlayer shared by the small preview and the fullscreen view
@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()
    let player = AVPlayer()
    @Published private(set) var current: Channel?
    @Published var error: String?
    private(set) var list: [Channel] = []
    private var statusObs: NSKeyValueObservation?

    func play(_ ch: Channel, in list: [Channel]) {
        self.list = list
        current = ch
        error = nil
        guard let url = URL(string: ch.url) else { error = "This channel's address isn't valid"; return }
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 6
        let isTS = ch.url.lowercased().hasSuffix(".ts")
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            guard it.status == .failed else { return }
            let msg = isTS ? "This stream is in .ts format, which Apple TV can't play yet. It's coming in a later update."
                           : (it.error?.localizedDescription ?? "This channel can't be played right now")
            Task { @MainActor in self?.error = msg }
        }
        player.replaceCurrentItem(with: item)
        player.play()
        Library.shared.addRecent(ch.id)
    }

    func zap(_ d: Int) {
        guard let c = current, !list.isEmpty, let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        play(list[(i + d + list.count) % list.count], in: list)
    }

    func stop() {
        player.replaceCurrentItem(with: nil)
        statusObs = nil
        current = nil
        error = nil
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
}

/// Draws the shared player (several of these may show the same AVPlayer)
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        return v
    }
    func updateUIView(_ v: PlayerLayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}
