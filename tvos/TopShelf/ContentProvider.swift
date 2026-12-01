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
        guard let url = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: group)?.appendingPathComponent("topshelf.json"),
              let raw = try? Data(contentsOf: url),
              let data = try? JSONDecoder().decode(TopShelfData.self, from: raw) else { return completionHandler(nil) }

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
        completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
    }
}
