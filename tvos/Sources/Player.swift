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
    let fps = FPSMeter()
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
        fps.attach(to: item)
        player.replaceCurrentItem(with: item)
        player.play()
        Library.shared.addRecent(ch.id)
    }

    func zap(_ d: Int) {
        guard let c = current, !list.isEmpty, let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        play(list[(i + d + list.count) % list.count], in: list)
    }

    /// What's actually playing: resolution, frame rate, bitrate (read live from the player)
    func streamTags() -> [String] {
        guard let item = player.currentItem, item.status == .readyToPlay else { return [] }
        var tags: [String] = []
        let size = item.presentationSize
        if size.height > 0 {
            let h = Int(size.height.rounded()), w = Int(size.width.rounded())
            let label: String
            switch max(h, w * 9 / 16) {
            case 2000...: label = "4K"
            case 1400..<2000: label = "1440p"
            case 1000..<1400: label = "1080p"
            case 700..<1000: label = "720p"
            case 560..<700: label = "576p"
            case 470..<560: label = "480p"
            default: label = "\(h)p"
            }
            tags.append(h < 700 ? "\(label) SD" : label)
        }
        if let f = fps.value {
            tags.append(abs(f - f.rounded()) < 0.02 ? "\(Int(f.rounded())) fps" : String(format: "%.2f fps", f))
        }
        // the stream's own bitrate (declared by the provider, else measured video bitrate) — not the download speed
        if let ev = item.accessLog()?.events.last {
            let bps = ev.indicatedBitrate > 0 ? ev.indicatedBitrate : ev.averageVideoBitrate
            if bps > 0 { tags.append(bps >= 1_000_000 ? String(format: "%.1f Mb/s", bps / 1_000_000) : "\(Int(bps / 1000)) kb/s") }
        }
        return tags
    }

    func stop() {
        player.replaceCurrentItem(with: nil)
        statusObs = nil
        current = nil
        error = nil
    }
}

/// Measures the real frame rate from the decoded frames' timestamps (live HLS doesn't report it).
/// Runs only while the fullscreen player is open.
final class FPSMeter: NSObject {
    private var output: AVPlayerItemVideoOutput?
    private var link: CADisplayLink?
    private var last: CMTime?
    private var deltas: [Double] = []
    private(set) var value: Double?

    func attach(to item: AVPlayerItem) {
        let o = AVPlayerItemVideoOutput(pixelBufferAttributes: nil)
        item.add(o)
        output = o
        last = nil; deltas = []; value = nil
    }

    func start() {
        guard link == nil else { return }
        let l = CADisplayLink(target: self, selector: #selector(tick))
        l.add(to: .main, forMode: .common)
        link = l
    }
    func stop() { link?.invalidate(); link = nil }

    @objc private func tick() {
        guard let o = output else { return }
        let t = o.itemTime(forHostTime: CACurrentMediaTime())
        guard o.hasNewPixelBuffer(forItemTime: t) else { return }
        var shown = CMTime.zero
        _ = o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &shown)
        if let l = last, shown.isNumeric, l.isNumeric {
            let d = CMTimeGetSeconds(CMTimeSubtract(shown, l))
            if d > 0.008 && d < 0.2 { deltas.append(d); if deltas.count > 60 { deltas.removeFirst() } }
        }
        last = shown
        guard deltas.count >= 12 else { return }
        // frames we didn't poll in time show up as double gaps, so use the short end of the spread
        let d = deltas.sorted()[deltas.count / 5]
        let raw = 1 / d
        let common: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 100, 120]
        value = common.min { abs($0 - raw) < abs($1 - raw) }.flatMap { abs($0 - raw) / $0 < 0.04 ? $0 : nil } ?? (raw * 100).rounded() / 100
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
