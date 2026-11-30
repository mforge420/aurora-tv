import AVFoundation
import SwiftUI
import UIKit
import VLCKitSPM

/// Two engines: Apple's player first (light, best for normal HLS); VLC for anything it can't show
/// (HEVC in .ts, MPEG-2, raw .ts links…). A channel that needed VLC is remembered and starts in VLC next time.
@MainActor
final class PlayerController: ObservableObject {
    static let shared = PlayerController()
    enum Engine { case apple, vlc }

    let player = AVPlayer()
    let fps = FPSMeter()
    let vlcView = UIView()
    @Published private(set) var current: Channel?
    @Published private(set) var engine: Engine = .apple
    @Published var error: String?
    private(set) var list: [Channel] = []

    private var statusObs: NSKeyValueObservation?
    private var watchdog: Task<Void, Never>?
    private var vlc: VLCMediaPlayer?
    private let vlcEvents = VLCEvents()
    private var surfaces: [WeakSurface] = []
    private var vlcChannels: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "vlcChannels") ?? [])

    init() {
        vlcView.backgroundColor = .black
        vlcView.isHidden = true
        vlcEvents.onError = { [weak self] in Task { @MainActor in self?.error = "This channel can't be played right now" } }
    }

    // MARK: play
    func play(_ ch: Channel, in list: [Channel]) {
        self.list = list
        current = ch
        error = nil
        stopEngines()
        Library.shared.addRecent(ch.id)
        let forced = UserDefaults.standard.string(forKey: "engine") == "vlc"     // CI / testing
        if forced || vlcChannels.contains(ch.id) || Self.isRawTS(ch.url) { startVLC(ch) } else { startApple(ch) }
    }

    private static func isRawTS(_ u: String) -> Bool {
        let path = (URL(string: u)?.path ?? u).lowercased()
        return path.hasSuffix(".ts") || path.hasSuffix(".mpg") || path.hasSuffix(".mpeg")
    }

    private func startApple(_ ch: Channel) {
        guard let url = URL(string: ch.url) else { error = "This channel's address isn't valid"; return }
        engine = .apple
        vlcView.isHidden = true
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 6
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            guard it.status == .failed else { return }
            Task { @MainActor in self?.fallBackToVLC(ch) }
        }
        fps.attach(to: item)
        player.replaceCurrentItem(with: item)
        player.play()
        // sound but no picture (or never starts): Apple's player can't decode this stream → VLC
        watchdog = Task { [weak self] in
            for _ in 0..<24 {   // up to 12 s
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled, self.current?.id == ch.id, self.engine == .apple else { return }
                guard let it = self.player.currentItem else { return }
                if it.status == .readyToPlay, it.presentationSize != .zero { return }          // picture is showing
                if it.status == .readyToPlay, self.player.timeControlStatus == .playing,
                   it.currentTime().seconds > 4, it.presentationSize == .zero {
                    self.fallBackToVLC(ch); return
                }
            }
            if let self, self.current?.id == ch.id, self.engine == .apple, self.player.currentItem?.presentationSize == .zero {
                self.fallBackToVLC(ch)
            }
        }
    }

    private func fallBackToVLC(_ ch: Channel) {
        guard current?.id == ch.id, engine == .apple else { return }
        vlcChannels.insert(ch.id)
        UserDefaults.standard.set(Array(vlcChannels), forKey: "vlcChannels")
        stopEngines()
        startVLC(ch)
    }

    private func startVLC(_ ch: Channel) {
        engine = .vlc
        // Xtream: VLC prefers the raw .ts stream over the HLS one
        var link = ch.url
        if ch.streamId != nil, link.lowercased().hasSuffix(".m3u8") { link = String(link.dropLast(5)) + ".ts" }
        guard let url = URL(string: link) else { error = "This channel's address isn't valid"; return }
        let p = vlc ?? VLCMediaPlayer()
        vlc = p
        p.delegate = vlcEvents
        p.drawable = vlcView
        let m = VLCMedia(url: url)
        m.addOptions(["network-caching": 1500, "http-user-agent": "LumoraTV/1.0 (AppleTV)"])
        p.media = m
        vlcView.isHidden = false
        attachVLCView()
        p.play()
    }

    private func stopEngines() {
        watchdog?.cancel(); watchdog = nil
        statusObs = nil
        player.replaceCurrentItem(with: nil)
        vlc?.stop()
        vlcView.isHidden = true
    }

    func zap(_ d: Int) {
        guard let c = current, !list.isEmpty, let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        play(list[(i + d + list.count) % list.count], in: list)
    }

    func stop() {
        stopEngines()
        current = nil
        error = nil
    }

    func setPaused(_ paused: Bool) {
        if engine == .vlc { paused ? vlc?.pause() : vlc?.play() } else { paused ? player.pause() : player.play() }
    }

    // MARK: what's playing (banner tags)
    func streamTags() -> [String] {
        engine == .vlc ? vlcTags() : appleTags()
    }

    private static func resolution(_ w: Int, _ h: Int) -> String {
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
        return h < 700 ? "\(label) SD" : label
    }
    private static func fpsLabel(_ f: Double) -> String {
        abs(f - f.rounded()) < 0.02 ? "\(Int(f.rounded())) fps" : String(format: "%.2f fps", f)
    }

    private func appleTags() -> [String] {
        guard let item = player.currentItem, item.status == .readyToPlay else { return [] }
        var tags: [String] = []
        let size = item.presentationSize
        if size.height > 0 { tags.append(Self.resolution(Int(size.width.rounded()), Int(size.height.rounded()))) }
        if let f = fps.value { tags.append(Self.fpsLabel(f)) }
        // the stream's own bitrate (declared by the provider, else measured video bitrate) — not the download speed
        if let ev = item.accessLog()?.events.last {
            let bps = ev.indicatedBitrate > 0 ? ev.indicatedBitrate : ev.averageVideoBitrate
            if bps > 0 { tags.append(bps >= 1_000_000 ? String(format: "%.1f Mb/s", bps / 1_000_000) : "\(Int(bps / 1000)) kb/s") }
        }
        return tags
    }

    private func vlcTags() -> [String] {
        guard let p = vlc else { return ["VLC"] }
        var tags: [String] = []
        let s = p.videoSize
        if s.height > 0 { tags.append(Self.resolution(Int(s.width), Int(s.height))) }
        for t in p.media?.tracksInformation ?? [] {
            guard let d = t as? [AnyHashable: Any], (d[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo else { continue }
            let num = (d[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue ?? 0
            let den = (d[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue ?? 0
            if num > 0, den > 0 { tags.append(Self.fpsLabel(num / den)) }
            break
        }
        tags.append("VLC")
        return tags
    }

    // MARK: VLC draws into a view: keep it in the most recently shown video surface (preview or fullscreen)
    fileprivate func register(_ v: PlayerLayerView) {
        surfaces.removeAll { $0.view == nil || $0.view === v }
        surfaces.append(WeakSurface(view: v))
        attachVLCView()
    }
    fileprivate func attachVLCView() {
        guard let target = surfaces.last(where: { $0.view?.window != nil })?.view else { return }
        if vlcView.superview !== target {
            vlcView.removeFromSuperview()
            vlcView.frame = target.bounds
            vlcView.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            target.addSubview(vlcView)
        }
    }
}

private struct WeakSurface { weak var view: PlayerLayerView? }

/// VLC reports through an Objective-C delegate
final class VLCEvents: NSObject, VLCMediaPlayerDelegate {
    var onError: (() -> Void)?
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        if let p = aNotification.object as? VLCMediaPlayer, p.state == .error { onError?() }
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
        let d = deltas.sorted()[deltas.count / 5]
        let raw = 1 / d
        let common: [Double] = [23.976, 24, 25, 29.97, 30, 48, 50, 59.94, 60, 100, 120]
        value = common.min { abs($0 - raw) < abs($1 - raw) }.flatMap { abs($0 - raw) / $0 < 0.04 ? $0 : nil } ?? (raw * 100).rounded() / 100
    }
}

final class PlayerLayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }
    var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    weak var controller: PlayerController?
    override func didMoveToWindow() {
        super.didMoveToWindow()
        if window != nil { controller?.register(self) } else { controller?.attachVLCView() }
    }
}

/// Shows the shared player (Apple's layer, or VLC's view when that engine is playing)
struct VideoSurface: UIViewRepresentable {
    let player: AVPlayer
    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspect
        v.backgroundColor = .black
        v.controller = PlayerController.shared
        return v
    }
    func updateUIView(_ v: PlayerLayerView, context: Context) {
        if v.playerLayer.player !== player { v.playerLayer.player = player }
    }
}
