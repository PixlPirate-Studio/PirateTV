import TVServices

/// The row at the top of the Apple TV home screen when PirateTV sits in the top row of apps:
/// Continue Watching and Next Up, like Netflix and the TV app. Clicking a picture opens PirateTV
/// on that title; Play starts it.
final class ContentProvider: TVTopShelfContentProvider {
    static let group = "group.studio.pixlpirate.piratetv"

    private struct Item: Decodable {
        var id: String
        var type: String?
        var title: String?
        var seriesTitle: String?
        var seriesId: String?
        var season: Int?
        var episode: Int?
        var thumb: String?
        var backdrop: String?
        var progress: Double?
    }
    private struct Shelf: Decodable { var `continue`: [Item]; var nextup: [Item] }

    override func loadTopShelfContent(completionHandler: @escaping (TVTopShelfContent?) -> Void) {
        Task {
            let shared = UserDefaults(suiteName: ContentProvider.group)
            let server = (shared?.string(forKey: "serverURL") ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "/ "))
            let key = shared?.string(forKey: "accessKey") ?? ""
            guard !server.isEmpty, let url = URL(string: server + "/api/topshelf") else { return completionHandler(nil) }
            var req = URLRequest(url: url, timeoutInterval: 8)
            if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "X-PirateTV-Key") }
            guard let (data, _) = try? await URLSession.shared.data(for: req),
                  let shelf = try? JSONDecoder().decode(Shelf.self, from: data) else { return completionHandler(nil) }

            func image(_ path: String?) -> URL? {
                guard let path else { return nil }
                var s = server + path + (path.contains("?") ? "&" : "?") + "maxWidth=800"
                if !key.isEmpty { s += "&key=" + (key.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? key) }
                return URL(string: s)
            }
            func items(_ list: [Item]) -> [TVTopShelfSectionedItem] {
                list.map { i in
                    let t = TVTopShelfSectionedItem(identifier: i.id)
                    t.imageShape = .hdtv
                    if let u = image(i.thumb ?? i.backdrop) { t.setImageURL(u, for: .screenScale1x); t.setImageURL(u, for: .screenScale2x) }
                    if i.type == "episode", let s = i.season, let e = i.episode {
                        t.title = "\(i.seriesTitle ?? "") · S\(s):E\(e)"
                    } else { t.title = i.title }
                    if let p = i.progress, p > 0.01 { t.playbackProgress = p }
                    let open = i.type == "episode" && i.seriesId != nil ? "piratetv://item/series/\(i.seriesId!)" : "piratetv://item/\(i.type ?? "movie")/\(i.id)"
                    if let u = URL(string: open) { t.displayAction = TVTopShelfAction(url: u) }
                    if let u = URL(string: "piratetv://play/\(i.type ?? "movie")/\(i.id)") { t.playAction = TVTopShelfAction(url: u) }
                    return t
                }
            }
            var sections: [TVTopShelfItemCollection<TVTopShelfSectionedItem>] = []
            if !shelf.continue.isEmpty {
                let c = TVTopShelfItemCollection(items: items(shelf.continue)); c.title = "Continue Watching"; sections.append(c)
            }
            if !shelf.nextup.isEmpty {
                let c = TVTopShelfItemCollection(items: items(shelf.nextup)); c.title = "Next Up"; sections.append(c)
            }
            completionHandler(sections.isEmpty ? nil : TVTopShelfSectionedContent(sections: sections))
        }
    }
}
