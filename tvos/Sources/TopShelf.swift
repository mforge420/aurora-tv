import Foundation
import TVServices
import UIKit

/// Feeds the Top Shelf (the row above the Lumora icon on the Apple TV home screen):
/// "Continue watching" and "Recent channels", written to the shared App Group container for the
/// Top Shelf extension. Selecting an item opens the app with a lumoratv:// link (see RootView).
@MainActor
final class TopShelf: ObservableObject {
    static let shared = TopShelf()
    /// Movies / episodes started here, with what's needed to play them again (newest first)
    private(set) var items: [PlayItem] = []
    private let d = UserDefaults.standard
    private var pending: Task<Void, Never>?

    static let group = Bundle.main.object(forInfoDictionaryKey: "LumoraAppGroup") as? String ?? "group.app.lumoratv.tv"
    /// tvOS only lets apps write inside Library/Caches of the shared container
    static var dirURL: URL? {
        guard let base = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group) else { return nil }
        let dir = base.appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }
    static var fileURL: URL? { dirURL?.appendingPathComponent("topshelf.json") }
    @Published var lastError: String?
    private var writing = false, again = false

    private init() {
        if let data = d.data(forKey: "topshelf.items"), let v = try? JSONDecoder().decode([PlayItem].self, from: data) { items = v }
    }

    func item(_ id: String) -> PlayItem? { items.first { $0.id == id } }

    /// For Settings: can the app reach the shared container, and what did it last write?
    @Published var lastWrite: String?
    var diagnosis: String {
        guard let url = Self.fileURL else {
            return "Not available: this build can't open the shared App Group “\(Self.group)” (signing didn't include it)"
        }
        guard let raw = try? Data(contentsOf: url), let d = try? JSONDecoder().decode(TopShelfData.self, from: raw) else {
            if let e = lastError { return "Shared storage found, but saving failed: \(e)" }
            return "Shared storage OK · nothing written yet (press Update Top Shelf now)"
        }
        return "Shared storage OK · \(d.continueWatching.count) in Continue watching · \(d.channels.count) recent channels" + (lastWrite.map { " · updated \($0)" } ?? "")
    }
    /// The extension's own note (written each time tvOS asks it for content)
    var extensionNote: String {
        guard let u = Self.fileURL?.deletingLastPathComponent().appendingPathComponent("topshelf-ext.txt"),
              let s = try? String(contentsOf: u, encoding: .utf8), let sp = s.firstIndex(of: " ") else {
            return "Home Screen hasn't asked Lumora for Top Shelf content yet"
        }
        let when = ISO8601DateFormatter().date(from: String(s[..<sp])).map { clock($0) } ?? "?"
        return "Home Screen last asked at \(when): \(s[s.index(after: sp)...])"
    }

    /// A movie or episode is playing: keep it (one entry per series) for Continue watching
    func note(_ it: PlayItem) {
        items.removeAll { $0.id == it.id || (it.seriesId != nil && $0.seriesId == it.seriesId) }
        items.insert(it, at: 0)
        if items.count > 30 { items = Array(items.prefix(30)) }
        if let data = try? JSONEncoder().encode(items) { d.set(data, forKey: "topshelf.items") }
        publish()
    }

    /// Rewrite the shared file (debounced) and tell tvOS the Top Shelf changed
    func publish(now: Bool = false) {
        pending?.cancel()
        pending = Task { [weak self] in
            if !now { try? await Task.sleep(for: .seconds(2)) }
            guard !Task.isCancelled, let self else { return }
            if self.writing { self.again = true; return }
            Task { await self.write() }      // not cancelled by later publish() calls
        }
    }

    private func write() async {
        writing = true
        defer { writing = false; if again { again = false; publish() } }
        guard let url = Self.fileURL else { lastError = "No shared container"; return }
        var data = snapshot()
        // 1) text first, so the Top Shelf has something even while the cards are drawn
        save(data, to: url)
        // 2) channel tiles are wide: draw each logo centred on a card so tvOS doesn't crop it
        let dir = url.deletingLastPathComponent()
        for i in data.channels.indices {
            data.channels[i].image = await Self.channelCard(data.channels[i], logo: data.channels[i].image, dir: dir)?.absoluteString
        }
        save(data, to: url)
    }

    private func save(_ data: TopShelfData, to url: URL) {
        do {
            try JSONEncoder().encode(data).write(to: url, options: .atomic)
            lastError = nil
            lastWrite = clock(Date())
            TVTopShelfContentProvider.topShelfContentDidChange()
        } catch {
            lastError = error.localizedDescription
        }
    }

    /// 16:9 card with the channel logo (or its name) — cached by channel id + logo address
    private static func channelCard(_ ch: TopShelfData.Item, logo: String?, dir: URL) async -> URL? {
        var h: UInt64 = 0xcbf29ce484222325            // FNV-1a: stable between launches
        for b in (ch.id + "|" + (logo ?? "") + "|v1").utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        let key = String(h, radix: 36)
        let file = dir.appendingPathComponent("ch-\(key).png")
        if FileManager.default.fileExists(atPath: file.path) { return file }
        var img: UIImage?
        if let s = logo, let u = URL(string: s) {
            var r = URLRequest(url: u); r.timeoutInterval = 8
            if let (d, _) = try? await URLSession.shared.data(for: r) { img = UIImage(data: d) }
        }
        let size = CGSize(width: 800, height: 450)
        let png = UIGraphicsImageRenderer(size: size).pngData { ctx in
            let cg = ctx.cgContext
            let colors = [UIColor(red: 0.12, green: 0.26, blue: 0.80, alpha: 1).cgColor, UIColor(red: 0.02, green: 0.09, blue: 0.43, alpha: 1).cgColor] as CFArray
            if let g = CGGradient(colorsSpace: CGColorSpaceCreateDeviceRGB(), colors: colors, locations: [0, 1]) {
                cg.drawLinearGradient(g, start: .zero, end: CGPoint(x: 0, y: size.height), options: [])
            }
            if let im = img, im.size.width > 0, im.size.height > 0 {
                let box = CGRect(x: 120, y: 70, width: size.width - 240, height: size.height - 140)
                let k = min(box.width / im.size.width, box.height / im.size.height)
                let w = im.size.width * k, h = im.size.height * k
                im.draw(in: CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h))
            } else {
                let p = NSMutableParagraphStyle(); p.alignment = .center
                let a: [NSAttributedString.Key: Any] = [.font: UIFont.systemFont(ofSize: 64, weight: .heavy), .foregroundColor: UIColor.white, .paragraphStyle: p]
                (ch.title as NSString).draw(with: CGRect(x: 60, y: 150, width: size.width - 120, height: 170), options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], attributes: a, context: nil)
            }
        }
        // drop old cards, keep this one
        if let old = try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey]),
           old.filter({ $0.lastPathComponent.hasPrefix("ch-") }).count > 60 {
            for f in old where f.lastPathComponent.hasPrefix("ch-") { try? FileManager.default.removeItem(at: f) }
        }
        return (try? png.write(to: file, options: .atomic)) != nil ? file : nil
    }

    private func snapshot() -> TopShelfData {
        let vod = VODLibrary.shared, lib = Library.shared
        let cont = items.compactMap { it -> TopShelfData.Item? in
            guard let p = vod.progress(it.id) else { return nil }
            return .init(id: it.id, title: it.title, subtitle: it.subtitle, image: it.image, progress: p,
                         link: "lumoratv://play?id=" + (it.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
        let chans = lib.channels(in: Library.recentGroup).prefix(12).map { ch in
            TopShelfData.Item(id: ch.id, title: ch.name, subtitle: nil, image: ch.logo, progress: nil,
                              link: "lumoratv://channel?id=" + (ch.id.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""))
        }
        return TopShelfData(continueWatching: Array(cont.prefix(12)), channels: Array(chans))
    }
}

/// What the Top Shelf extension reads (same struct is in TopShelf/ContentProvider.swift)
struct TopShelfData: Codable {
    struct Item: Codable { var id: String; var title: String; var subtitle: String?; var image: String?; var progress: Double?; var link: String }
    var continueWatching: [Item]
    var channels: [Item]
}
