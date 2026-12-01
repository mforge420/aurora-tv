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
    enum Kind { case live, vod }

    let player = AVPlayer()
    let fps = FPSMeter()
    let vlcView = UIView()
    @Published private(set) var current: Channel?
    @Published private(set) var engine: Engine = .apple
    @Published private(set) var kind: Kind = .live
    @Published var error: String?
    private(set) var list: [Channel] = []
    var onEnded: (() -> Void)?
    private var token = UUID()          // which playback a delayed check belongs to
    private var endObs: NSObjectProtocol?

    private var statusObs: NSKeyValueObservation?
    private var watchdog: Task<Void, Never>?
    private(set) var vlc: VLCMediaPlayer?
    private let vlcEvents = VLCEvents()
    private var surfaces: [WeakSurface] = []
    private var vlcChannels: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "vlcChannels") ?? [])

    init() {
        vlcView.backgroundColor = .black
        vlcView.isHidden = true
        vlcEvents.onError = { [weak self] in Task { @MainActor in self?.error = "This can't be played right now" } }
        vlcEvents.onEnded = { [weak self] in Task { @MainActor in self?.onEnded?() } }
    }

    // MARK: play
    func play(_ ch: Channel, in list: [Channel]) {
        self.list = list
        kind = .live
        current = ch
        Library.shared.addRecent(ch.id)
        // Xtream live: VLC prefers the raw .ts stream over the HLS one
        var vlcLink = ch.url
        if ch.streamId != nil, vlcLink.lowercased().hasSuffix(".m3u8") { vlcLink = String(vlcLink.dropLast(5)) + ".ts" }
        start(url: ch.url, vlcURL: vlcLink, key: ch.id, at: 0)
    }

    /// Movie or episode; `at` = resume position in seconds
    func playVOD(id: String, url: String, at: Double) {
        kind = .vod
        current = nil
        list = []
        start(url: url, vlcURL: url, key: id, at: at)
    }

    private func start(url: String, vlcURL: String, key: String, at: Double) {
        error = nil
        stopEngines()
        let t = UUID(); token = t
        let forced = UserDefaults.standard.string(forKey: "engine") == "vlc"     // CI / testing
        if forced || vlcChannels.contains(key) || Self.needsVLC(url) { startVLC(vlcURL, at: at) }
        else { startApple(url, vlcURL: vlcURL, key: key, at: at, token: t) }
    }

    /// Formats Apple's player can't open at all
    private static func needsVLC(_ u: String) -> Bool {
        let path = (URL(string: u)?.path ?? u).lowercased()
        return [".ts", ".mpg", ".mpeg", ".mkv", ".avi", ".flv", ".wmv", ".m2ts", ".divx"].contains { path.hasSuffix($0) }
    }

    private func startApple(_ link: String, vlcURL: String, key: String, at: Double, token t: UUID) {
        guard let url = URL(string: link) else { error = "This address isn't valid"; return }
        engine = .apple
        vlcView.isHidden = true
        let item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = kind == .live ? 6 : 20
        statusObs = item.observe(\.status, options: [.new]) { [weak self] it, _ in
            guard it.status == .failed else { return }
            Task { @MainActor in self?.fallBackToVLC(vlcURL, key: key, at: at, token: t) }
        }
        endObs = NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: item, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.onEnded?() }
        }
        fps.attach(to: item)     // also tells us whether video frames are really being decoded
        player.replaceCurrentItem(with: item)
        if at > 0 { player.seek(to: CMTime(seconds: at, preferredTimescale: 600)) }
        player.play()
        // sound but no picture (or never starts): Apple's player can't decode this video → VLC.
        // Checks that frames are actually decoded: the picture size alone can be known for video it can't show.
        watchdog = Task { [weak self] in
            for _ in 0..<24 {   // up to 12 s
                try? await Task.sleep(for: .milliseconds(500))
                guard let self, !Task.isCancelled, self.token == t, self.engine == .apple else { return }
                guard let it = self.player.currentItem else { return }
                let frames = self.fps.framesFlowing()
                if it.status == .readyToPlay, frames { return }                                   // picture is showing
                if it.status == .readyToPlay, self.player.timeControlStatus == .playing, !frames,
                   self.player.currentTime().seconds - at > 4 {
                    self.fallBackToVLC(vlcURL, key: key, at: at, token: t); return
                }
            }
            if let self, self.token == t, self.engine == .apple, !self.fps.framesFlowing() {
                self.fallBackToVLC(vlcURL, key: key, at: at, token: t)
            }
        }
    }

    private func fallBackToVLC(_ link: String, key: String, at: Double, token t: UUID) {
        guard token == t, engine == .apple else { return }
        let pos = max(at, player.currentTime().seconds.isFinite ? player.currentTime().seconds : 0)
        vlcChannels.insert(key)
        UserDefaults.standard.set(Array(vlcChannels), forKey: "vlcChannels")
        stopEngines()
        startVLC(link, at: kind == .vod ? pos : 0)
    }

    private func startVLC(_ link: String, at: Double) {
        engine = .vlc
        guard let url = URL(string: link) else { error = "This address isn't valid"; return }
        let p = vlc ?? VLCMediaPlayer()
        vlc = p
        p.delegate = vlcEvents
        p.drawable = vlcView
        let m = VLCMedia(url: url)
        var opts: [String: Any] = ["network-caching": kind == .live ? 1500 : 3000, "http-user-agent": "LumoraTV/1.0 (AppleTV)"]
        if at > 0 { opts["start-time"] = Int(at) }
        m.addOptions(opts)
        p.media = m
        vlcView.isHidden = false
        attachVLCView()
        p.play()
    }

    private func stopEngines() {
        watchdog?.cancel(); watchdog = nil
        statusObs = nil
        if let o = endObs { NotificationCenter.default.removeObserver(o); endObs = nil }
        player.replaceCurrentItem(with: nil)
        vlc?.stop()
        vlcView.isHidden = true
    }

    /// Switch to a channel picked from the recents row, keeping ▲▼ zapping in its list
    func jump(to ch: Channel) {
        play(ch, in: list.contains { $0.id == ch.id } ? list : Library.shared.channels)
    }

    func zap(_ d: Int) {
        guard kind == .live, let c = current, !list.isEmpty, let i = list.firstIndex(where: { $0.id == c.id }) else { return }
        play(list[(i + d + list.count) % list.count], in: list)
    }

    func stop() {
        stopEngines()
        current = nil
        error = nil
        onEnded = nil
        kind = .live
    }

    // MARK: position (movies / episodes)
    var position: Double {
        if engine == .vlc { return Double(vlc?.time.intValue ?? 0) / 1000 }
        let t = player.currentTime().seconds
        return t.isFinite ? t : 0
    }
    var duration: Double {
        if engine == .vlc {
            let len = Double(vlc?.media?.length.intValue ?? 0) / 1000
            if len > 0 { return len }
            // some streams don't report a length: time played + time remaining
            if let v = vlc { let rem = (v.remainingTime as VLCTime?)?.intValue ?? 0; if rem != 0 { return (Double(v.time.intValue) + Double(abs(rem))) / 1000 } }
            return 0
        }
        let d = player.currentItem?.duration.seconds ?? 0
        return d.isFinite ? d : 0
    }
    func seek(by s: Double) {
        let target = max(0, min(position + s, duration > 0 ? duration - 2 : position + s))
        if engine == .vlc { vlc?.time = VLCTime(int: Int32(target * 1000)) }
        else { player.seek(to: CMTime(seconds: target, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) }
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
    var onEnded: (() -> Void)?
    func mediaPlayerStateChanged(_ aNotification: Notification) {
        guard let p = aNotification.object as? VLCMediaPlayer else { return }
        if p.state == .error { onError?() }
        if p.state == .ended { onEnded?() }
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
        last = nil; deltas = []; value = nil; sawFrame = false
    }

    private var sawFrame = false

    /// true once at least one video frame has been decoded for the current item
    func framesFlowing() -> Bool {
        if sawFrame { return true }
        guard let o = output else { return true }
        let t = o.itemTime(forHostTime: CACurrentMediaTime())
        if o.hasNewPixelBuffer(forItemTime: t) {
            var shown = CMTime.zero
            if o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &shown) != nil { sawFrame = true }
        }
        return sawFrame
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
        if o.copyPixelBuffer(forItemTime: t, itemTimeForDisplay: &shown) != nil { sawFrame = true }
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
