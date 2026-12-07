import SwiftUI

/// Movies / Shows / Music: browse everything, with sorting, genres and an unwatched filter.
/// Music starts with artists; an artist opens their albums, and an album opens its songs.
/// Sorted A–Z, an alphabet appears on the right when you move past the last column, to jump to a letter.
struct LibraryView: View {
    let kind: String
    let title: String
    var presetGenre: String? = nil
    var parentId: String? = nil      // a collection (its movies, in release order) or a music artist (their albums)
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @State private var items: [MediaItem] = []
    @State private var genres: [String] = []
    @State private var genre = ""
    @State private var sort = "SortName"
    @State private var unwatched = false
    @State private var musicView = "artists"   // Music page: "artists" or "albums"
    @State private var loading = false
    @State private var done = false
    @State private var error: String?
    @State private var letters: [String: Int] = [:]
    @State private var jumping = false
    @State private var loaded = false
    @FocusState private var focusId: String?

    private static let alphabet = ["#"] + "ABCDEFGHIJKLMNOPQRSTUVWXYZ".map { String($0) }

    private var isMusic: Bool { kind == "music" }
    private var showingArtists: Bool { isMusic && parentId == nil && musicView == "artists" }
    private var sorts: [(String, String)] {
        if showingArtists { return [("SortName", "A–Z"), ("DateCreated", "Recently Added"), ("Random", "Shuffle")] }
        if isMusic { return [("SortName", parentId == nil ? "A–Z" : "Newest First"), ("DateCreated", "Recently Added"), ("PremiereDate", "Release Date"), ("Random", "Shuffle")] }
        return [("SortName", "A–Z"), ("DateCreated", "Recently Added"), ("PremiereDate", "Release Date"), ("CommunityRating", "Rating"), ("Random", "Shuffle")]
    }
    private var style: CardStyle { isMusic ? .square : .poster }
    /// The jump-to-letter bar: whole Movies / Shows pages (or a genre of them) and the list of artists, sorted A–Z.
    private var usesLetters: Bool {
        guard sort == "SortName" else { return false }
        return showingArtists || ((kind == "movies" || kind == "shows") && parentId == nil)
    }

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                VStack(alignment: .leading, spacing: 26) {
                    Text(title).font(Theme.pageTitle)
                    controls
                    if let error {
                        MessageView(icon: "exclamationmark.triangle", title: "Can't load \(title)", message: error) { Task { await reload() } }
                    }
                    if loaded && !loading && error == nil && items.isEmpty {
                        MessageView(icon: isMusic ? "music.note" : "film", title: "Nothing here", message: isMusic ? "No music found yet." : "Nothing matches these filters.")
                    }
                    if isMusic {
                        // 6 × 260 + 5 × 40 = 1760: exactly the width between the margins, so it's centered.
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(style.size.width), spacing: 40), count: 6), alignment: .leading, spacing: 50) {
                            ForEach(items) { item in
                                MediaCard(item: item, style: style) { open(item) }
                                    .focused($focusId, equals: item.id)
                                    .itemMenu(item)
                                    .id(item.id)
                                    .onAppear { if item.id == items.last?.id { Task { await more() } } }
                            }
                        }
                        .focusSection()
                    } else {
                        // Every movie or show, as posters (with rating and genre), loading more as you scroll.
                        // 7 × 220 + 6 × 36 = 1756: fills the width between the margins.
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(220), spacing: 36), count: 7), alignment: .leading, spacing: 40) {
                            ForEach(items) { item in
                                Button { open(item) } label: { Color.clear }
                                    .buttonStyle(PosterTileStyle(item: item, width: 220))
                                    .focused($focusId, equals: item.id)
                                    .itemMenu(item)
                                    .id(item.id)
                                    .onAppear { if item.id == items.last?.id { Task { await more() } } }
                            }
                        }
                        .focusSection()
                    }
                    if loading { ProgressView().frame(maxWidth: .infinity) }
                }
                .padding(.horizontal, 80).padding(.top, 10).padding(.bottom, 50)
            }
            // Use the whole width of the screen (our own 80-point margins, not the TV's extra safe area too).
            .ignoresSafeArea(edges: .horizontal)
            .overlay(alignment: .trailing) {
                if usesLetters && !letters.isEmpty && !items.isEmpty { letterBar(proxy) }
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .task {
            if let presetGenre, genre.isEmpty { genre = presetGenre }
            if parentId != nil && !isMusic && items.isEmpty { sort = "PremiereDate" }
            if items.isEmpty { await reload() }
            genres = (try? await API.shared.get("/api/genres/\(kind)")) ?? []
        }
        .onChange(of: app.homeVersion) { _, _ in Task { await reload() } }
    }

    // MARK: A–Z bar

    /// Sits in the right margin; you reach it by moving right past the last poster in a row.
    /// It's its own little view so moving between letters doesn't redraw the whole page of posters.
    private func letterBar(_ proxy: ScrollViewProxy) -> some View {
        LetterBar(letters: Self.alphabet.filter { letters[$0] != nil }, busy: jumping) { letter in
            Task { await jump(to: letter, proxy) }
        }
        .padding(.trailing, 10)
    }

    private static func letterKey(_ title: String) -> String {
        var t = title.trimmingCharacters(in: .whitespaces)
        for article in ["The ", "A ", "An "] where t.lowercased().hasPrefix(article.lowercased()) && t.count > article.count {
            t = String(t.dropFirst(article.count)); break
        }
        guard let c = t.first?.uppercased(), let ch = c.first, ch.isASCII, ch.isLetter else { return "#" }
        return c
    }

    private func jump(to letter: String, _ proxy: ScrollViewProxy) async {
        guard let start = letters[letter], !jumping else { return }
        jumping = true
        defer { jumping = false }
        // Load the list down to that letter first: the missing pieces all at once, 200 at a time.
        if items.count <= start + 30 && !done {
            let from = items.count
            let need = start + 60 - from
            let starts = stride(from: from, to: from + need, by: 200).map { $0 }
            let pieces: [(Int, [MediaItem])] = await withTaskGroup(of: (Int, [MediaItem]).self) { group in
                for st in starts {
                    let p = path(start: st, limit: 200)
                    group.addTask { (st, (try? await API.shared.get(p, as: [MediaItem].self)) ?? []) }
                }
                var out: [(Int, [MediaItem])] = []
                for await r in group { out.append(r) }
                return out
            }
            var seen = Set(items.map(\.id))
            for (_, list) in pieces.sorted(by: { $0.0 < $1.0 }) {
                for it in list where !seen.contains(it.id) { items.append(it); seen.insert(it.id) }
            }
            if let last = pieces.max(by: { $0.0 < $1.0 }), last.1.count < 200 { done = true }
        }
        guard !items.isEmpty else { return }
        // The server's count can be a little off (hidden titles), so look near it for the first match.
        let from = max(0, min(start, items.count - 1) - 25)
        let target = items[from...].first { Self.letterKey($0.displayTitle) == letter } ?? items[min(start, items.count - 1)]
        withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo(target.id, anchor: .top) }
        try? await Task.sleep(nanoseconds: 350_000_000)
        focusId = target.id
    }

    // MARK: controls

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                if isMusic && parentId == nil {
                    Button {
                        musicView = musicView == "artists" ? "albums" : "artists"
                        if !sorts.contains(where: { $0.0 == sort }) { sort = "SortName" }
                        Task { await reload() }
                    } label: {
                        Label(musicView == "artists" ? "Artists" : "All Albums", systemImage: musicView == "artists" ? "music.mic" : "square.stack")
                    }
                }
                Menu {
                    ForEach(sorts, id: \.0) { key, name in Button(name) { sort = key; Task { await reload() } } }
                } label: { Label(sorts.first { $0.0 == sort }?.1 ?? "Sort", systemImage: "arrow.up.arrow.down") }
                if !isMusic {
                    Button { unwatched.toggle(); Task { await reload() } } label: {
                        Label(unwatched ? "Unwatched" : "All", systemImage: unwatched ? "eye.slash" : "eye")
                    }
                }
                if !genres.isEmpty && parentId == nil {
                    Menu {
                        Button("All Genres") { genre = ""; Task { await reload() } }
                        ForEach(genres, id: \.self) { g in Button(g) { genre = g; Task { await reload() } } }
                    } label: { Label(genre.isEmpty ? "Genres" : genre, systemImage: "line.3.horizontal.decrease") }
                }
            }
            .padding(.vertical, 12).padding(.horizontal, 6)
        }
        .scrollClipDisabled() // so a highlighted button isn't cut off at the edge
        .focusSection()
    }

    // MARK: loading

    private var filters: String {
        var p = ""
        if let parentId { p += "&parentId=\(parentId)" + (sort == "PremiereDate" && !isMusic ? "&order=asc" : "") }
        if isMusic && parentId == nil && musicView == "albums" { p += "&view=albums" }
        if unwatched { p += "&unwatched=1" }
        if !genre.isEmpty { p += "&genre=" + (genre.addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? genre) }
        return p
    }

    private func path(start: Int, limit: Int = 60) -> String {
        "/api/library/\(kind)?start=\(start)&limit=\(limit)&sort=\(sort)" + filters
    }

    func reload() async {
        done = false
        loading = true
        defer { loading = false }
        letters = [:]
        do {
            items = try await API.shared.get(path(start: 0))
            done = items.count < 60
            error = nil
        } catch { self.error = error.localizedDescription }
        loaded = true
        if usesLetters {
            letters = (try? await API.shared.get("/api/library/\(kind)/letters?x=1" + filters, as: [String: Int].self)) ?? [:]
        }
    }

    func more(limit: Int = 60, force: Bool = false) async {
        guard (!loading || force), !done else { return }
        loading = true
        defer { loading = false }
        if let next: [MediaItem] = try? await API.shared.get(path(start: items.count, limit: limit)) {
            items += next.filter { n in !items.contains { $0.id == n.id } }
            done = next.count < limit
        } else {
            done = true
        }
    }
}

/// The A–Z column. Faint until you move onto it; then each letter is a stop you can move up and down through.
private struct LetterBar: View {
    let letters: [String]
    let busy: Bool
    let pick: (String) -> Void
    @FocusState private var focused: String?

    var body: some View {
        let active = focused != nil
        VStack(spacing: 2) {
            ForEach(letters, id: \.self) { letter in
                Button { pick(letter) } label: { Text(letter) }
                    .buttonStyle(LetterStyle())
                    .focused($focused, equals: letter)
            }
        }
        .padding(.vertical, 14)
        .background(Capsule().fill(Color.black.opacity(active ? 0.7 : 0)))
        .opacity(active ? 1 : 0.25)
        .overlay { if busy { ProgressView() } }
        .focusSection()
    }
}

/// One letter in the A–Z bar: small and plain, a white circle when you're on it.
private struct LetterStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 22, weight: .bold))
                .foregroundStyle(focused ? Color.black : .white)
                .frame(width: 54, height: 32)
                .background(Circle().fill(focused ? Color.white : .clear).frame(width: 42, height: 42))
                .contentShape(Rectangle())
        }
    }
}
