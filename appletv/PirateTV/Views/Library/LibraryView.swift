import SwiftUI

/// Movies / Shows / Music: browse everything, with sorting, genres and an unwatched filter.
struct LibraryView: View {
    let kind: String
    let title: String
    var presetGenre: String? = nil
    var parentId: String? = nil      // a collection: just its movies, in release order
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @State private var items: [MediaItem] = []
    @State private var genres: [String] = []
    @State private var genre = ""
    @State private var sort = "SortName"
    @State private var unwatched = false
    @State private var loading = false
    @State private var done = false
    @State private var error: String?

    private let sorts = [("SortName", "A–Z"), ("DateCreated", "Recently Added"), ("PremiereDate", "Release Date"), ("CommunityRating", "Rating"), ("Random", "Shuffle")]
    private var style: CardStyle { kind == "music" ? .square : .poster }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 26) {
                Text(title).font(Theme.pageTitle)
                controls
                if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Can't load \(title)", message: error) { Task { await reload() } }
                }
                if kind == "music" {
                    // 6 × 260 + 5 × 40 = 1760: exactly the width between the margins, so it's centered.
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(style.size.width), spacing: 40), count: 6), alignment: .leading, spacing: 50) {
                        ForEach(items) { item in
                            MediaCard(item: item, style: style) { open(item) }
                                .itemMenu(item)
                                .onAppear { if item.id == items.last?.id { Task { await more() } } }
                        }
                    }
                } else {
                    // Every movie or show, as posters (with rating and genre), loading more as you scroll.
                    // 7 × 220 + 6 × 36 = 1756: fills the width between the margins.
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(220), spacing: 36), count: 7), alignment: .leading, spacing: 40) {
                        ForEach(items) { item in
                            Button { open(item) } label: { Color.clear }
                                .buttonStyle(PosterTileStyle(item: item, width: 220))
                                .itemMenu(item)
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
        .background(Theme.bg.ignoresSafeArea())
        .task {
            if let presetGenre, genre.isEmpty { genre = presetGenre }
            if parentId != nil && items.isEmpty { sort = "PremiereDate" }
            if items.isEmpty { await reload() }
            genres = (try? await API.shared.get("/api/genres/\(kind)")) ?? []
        }
        .onChange(of: app.homeVersion) { _, _ in Task { await reload() } }
    }

    private var controls: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                Menu {
                    ForEach(sorts, id: \.0) { key, name in Button(name) { sort = key; Task { await reload() } } }
                } label: { Label(sorts.first { $0.0 == sort }?.1 ?? "Sort", systemImage: "arrow.up.arrow.down") }
                if kind != "music" {
                    Button { unwatched.toggle(); Task { await reload() } } label: {
                        Label(unwatched ? "Unwatched" : "All", systemImage: unwatched ? "eye.slash" : "eye")
                    }
                }
                if !genres.isEmpty {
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

    private func path(start: Int) -> String {
        var p = "/api/library/\(kind)?start=\(start)&limit=60&sort=\(sort)"
        if let parentId { p += "&parentId=\(parentId)" + (sort == "PremiereDate" ? "&order=asc" : "") }
        if unwatched { p += "&unwatched=1" }
        if !genre.isEmpty { p += "&genre=" + (genre.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? genre) }
        return p
    }

    func reload() async {
        done = false
        loading = true
        defer { loading = false }
        do {
            items = try await API.shared.get(path(start: 0))
            done = items.count < 60
            error = nil
        } catch { self.error = error.localizedDescription }
    }

    func more() async {
        guard !loading, !done else { return }
        loading = true
        defer { loading = false }
        if let next: [MediaItem] = try? await API.shared.get(path(start: items.count)) {
            items += next.filter { n in !items.contains { $0.id == n.id } }
            done = next.count < 60
        }
    }
}
