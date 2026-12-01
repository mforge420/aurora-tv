import TVServices

/// Top Shelf for Lumora TV: poster rows (Continue watching, Recently added movies, New series) from
/// the file the app writes into the shared App Group container.
final class ContentProvider: TVTopShelfContentProvider {
    struct TopShelfData: Codable {
        struct Item: Codable { var id: String; var title: String; var image: String?; var progress: Double?; var link: String }
        struct Section: Codable { var title: String; var items: [Item] }
        var sections: [Section]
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
        guard let raw = try? Data(contentsOf: url) else { note("no file from the app yet"); return problem("Open Lumora → Movies to fill the Top Shelf") }
        guard let data = try? JSONDecoder().decode(TopShelfData.self, from: raw) else { note("couldn't read the app's file"); return problem("Open Lumora → Movies to fill the Top Shelf") }

        var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
        var counts: [String] = []
        for sec in data.sections {
            let items: [TVTopShelfSectionedItem] = sec.items.compactMap { e in
                guard let link = URL(string: e.link) else { return nil }
                let it = TVTopShelfSectionedItem(identifier: sec.title + "|" + e.id)
                it.title = e.title
                it.imageShape = .poster
                if let s = e.image, let u = URL(string: s) {
                    it.setImageURL(u, for: .screenScale1x)
                    it.setImageURL(u, for: .screenScale2x)
                }
                if let p = e.progress { it.playbackProgress = min(1, max(0, p)) }
                it.displayAction = TVTopShelfAction(url: link)
                it.playAction = TVTopShelfAction(url: link)
                return it
            }
            guard !items.isEmpty else { continue }
            let c = TVTopShelfItemCollection(items: items)
            c.title = sec.title
            sections.append(c)
            counts.append("\(items.count) \(sec.title.lowercased())")
        }
        note(counts.isEmpty ? "nothing to show" : "showed " + counts.joined(separator: " + "))
        if sections.isEmpty { return problem("Open Lumora → Movies to fill the Top Shelf") }
        completionHandler(TVTopShelfSectionedContent(sections: sections))
    }
}
