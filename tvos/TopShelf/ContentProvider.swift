import TVServices

/// Top Shelf for Lumora TV: "Continue watching" posters and "Recent channels", from the file the
/// app writes into the shared App Group container. Nothing there yet → the static Top Shelf image.
final class ContentProvider: TVTopShelfContentProvider {
    struct TopShelfData: Codable {
        struct Item: Codable { var id: String; var title: String; var subtitle: String?; var image: String?; var progress: Double?; var link: String }
        var continueWatching: [Item]
        var channels: [Item]
    }

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        let group = Bundle.main.object(forInfoDictionaryKey: "LumoraAppGroup") as? String ?? "group.app.lumoratv.tv"
        // tvOS: the shared container is only writable inside Library/Caches
        let dir = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("Library/Caches/TopShelf", isDirectory: true)
        /// note for the app's Settings: when tvOS last asked, and what was shown
        func note(_ s: String) {
            guard let d = dir else { return }
            try? (ISO8601DateFormatter().string(from: Date()) + " " + s).data(using: .utf8)?.write(to: d.appendingPathComponent("topshelf-ext.txt"), options: .atomic)
        }
        /// shown on the Home Screen when something's wrong, so it's visible without the app
        func problem(_ text: String) {
            let it = TVTopShelfSectionedItem(identifier: "lumora-problem")
            it.title = text
            it.imageShape = .hdtv
            if let open = URL(string: "lumoratv://open") { it.displayAction = TVTopShelfAction(url: open) }
            let c = TVTopShelfItemCollection(items: [it])
            c.title = "Lumora TV"
            completionHandler(TVTopShelfSectionedContent(sections: [c]))
        }
        guard let url = dir?.appendingPathComponent("topshelf.json") else { return problem("Top Shelf can't reach Lumora's storage (App Group)") }
        guard let raw = try? Data(contentsOf: url) else { note("no file from the app yet"); return problem("Open Lumora and watch a channel to fill the Top Shelf") }
        guard let data = try? JSONDecoder().decode(TopShelfData.self, from: raw) else { note("couldn't read the app's file"); return problem("Top Shelf couldn't read Lumora's list") }

        func make(_ e: TopShelfData.Item, shape: TVTopShelfSectionedItem.ImageShape) -> TVTopShelfSectionedItem? {
            guard let link = URL(string: e.link) else { return nil }
            let it = TVTopShelfSectionedItem(identifier: e.id)
            it.title = [e.title, e.subtitle].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · ")
            it.imageShape = shape
            if let s = e.image, let u = URL(string: s) {
                it.setImageURL(u, for: .screenScale1x)
                it.setImageURL(u, for: .screenScale2x)
            }
            if let p = e.progress { it.playbackProgress = min(1, max(0, p)) }
            it.displayAction = TVTopShelfAction(url: link)
            it.playAction = TVTopShelfAction(url: link)
            return it
        }

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        let cont = data.continueWatching.compactMap { make($0, shape: .poster) }
        if !cont.isEmpty {
            let c = TVTopShelfItemCollection(items: cont)
            c.title = "Continue watching"
            sections.append(c)
        }
        let chans = data.channels.compactMap { make($0, shape: .hdtv) }
        if !chans.isEmpty {
            let c = TVTopShelfItemCollection(items: chans)
            c.title = "Recent channels"
            sections.append(c)
        }
        note("showed \(cont.count) continue + \(chans.count) channels")
        if sections.isEmpty { return problem("Open Lumora and watch a channel to fill the Top Shelf") }
        completionHandler(TVTopShelfSectionedContent(sections: sections))
    }
}
