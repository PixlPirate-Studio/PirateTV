import SwiftUI

/// Home, Shows and Movies pages, laid out like Netflix: a big banner, then rows of titles.
/// kind: "home", "movies" or "shows"
struct BrowseView: View {
    let kind: String
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @Environment(\.openGenre) private var openGenre
    @State private var page: HomeResponse?
    @State private var error: String?
    @State private var genres: [String] = []

    init(kind: String) {
        self.kind = kind
        // Show the last copy of this page right away (even from the last time the app was open),
        // then quietly refresh it in the background.
        _page = State(initialValue: PageCache.get(kind))
    }

    private var pageTitle: String? { kind == "movies" ? "Movies" : kind == "shows" ? "TV Shows" : nil }

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 34) {
                if let page {
                    if !page.billboard.isEmpty {
                        BillboardView(slides: page.billboard, pageTitle: pageTitle, genreMenu: genreMenu)
                    } else {
                        Spacer().frame(height: 140)
                        if pageTitle != nil { genreHeader.padding(.leading, 90) }
                    }
                    ForEach(page.rows) { row in
                        ItemRow(title: row.title, subtitle: row.subtitle, items: row.items,
                                style: CardStyle(rawValue: row.style ?? "wide") ?? .wide) { open($0) }
                    }
                    Spacer().frame(height: 80)
                } else if let error {
                    MessageView(icon: "wifi.exclamationmark", title: "Can't load this page", message: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 900)
                }
            }
        }
        .ignoresSafeArea()
        .background(Theme.bg.ignoresSafeArea())
        .task(id: app.homeVersion) { await load() }
        .task { if kind != "home" { genres = (try? await API.shared.get("/api/genres/\(kind)")) ?? [] } }
    }

    func load() async {
        let changed = PageCache.version(kind).map { $0 != app.homeVersion } ?? false
        // Coming back to a tab within a couple of minutes just shows what was there.
        if page != nil, !changed, PageCache.isFresh(kind) { return }
        do {
            var fresh: HomeResponse
            if kind == "home" { fresh = try await API.shared.home() } else { fresh = try await API.shared.get("/api/browse/\(kind)") }
            // Keep the banner you're looking at unless something actually changed (like its settings).
            if let page, !changed, !page.billboard.isEmpty { fresh.billboard = page.billboard }
            page = fresh
            PageCache.put(kind, fresh, version: app.homeVersion)
            error = nil
        } catch {
            if page == nil { self.error = error.localizedDescription }
        }
    }

    /// "Movies  Genres ▾" — the header Netflix shows on its Movies and Shows pages.
    private var genreHeader: some View {
        HStack(spacing: 30) {
            if let pageTitle { Text(pageTitle).font(Theme.pageTitle) }
            genreMenu
        }
    }

    private var genreMenu: AnyView? {
        guard kind != "home" else { return nil }
        return AnyView(
            Menu {
                Button("All \(pageTitle ?? "")") { openGenre(GenreRoute(kind: kind, genre: nil)) }
                ForEach(genres, id: \.self) { g in
                    Button(g) { openGenre(GenreRoute(kind: kind, genre: g)) }
                }
            } label: {
                Label("Genres", systemImage: "chevron.down").labelStyle(TrailingIcon())
            }
        )
    }
}

struct TrailingIcon: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 10) { configuration.title; configuration.icon.font(.callout) }
    }
}

/// The big banner at the top, like Netflix's. Rotates through movies and shows (never live TV).
/// Use the ‹ › buttons to skip; what it shows is chosen in Settings › Home Banner.
struct BillboardView: View {
    let slides: [MediaItem]
    var pageTitle: String? = nil
    var genreMenu: AnyView? = nil
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @StateObject private var preview = PreviewController()
    @State private var index = 0
    @State private var rotation: Task<Void, Never>?

    private var slide: MediaItem { slides[min(index, slides.count - 1)] }
    static let height: CGFloat = 900

    var body: some View {
        ZStack(alignment: .topLeading) {
            // Artwork, then the trailer fades in over it.
            ZStack {
                RemoteImage(path: slide.backdrop ?? slide.thumb ?? slide.poster, width: 1920)
                    .id(slide.id)
                    .transition(.opacity)
                if let p = preview.player, preview.isPlaying {
                    PreviewPlayer(player: p).transition(.opacity)
                }
            }
            .frame(width: 1920, height: BillboardView.height)
            .clipped()
            .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.45), location: 0.35), .init(color: .clear, location: 0.65)], startPoint: .leading, endPoint: .trailing))
            .overlay(LinearGradient(colors: [.clear, Theme.bg], startPoint: .init(x: 0.5, y: 0.62), endPoint: .bottom))

            // "Movies  Genres ▾" on the Movies and Shows pages.
            if let pageTitle {
                HStack(spacing: 30) {
                    Text(pageTitle).font(Theme.pageTitle)
                    if let genreMenu { genreMenu }
                }
                .padding(.leading, 90)
                .padding(.top, 120)
                .focusSection()
            }

            VStack(alignment: .leading, spacing: 18) {
                Spacer()
                if slide.source == "addon" {
                    Text("FROM YOUR ADD-ONS").font(.system(size: 19, weight: .bold)).tracking(5).foregroundStyle(Theme.soft)
                } else {
                    Text(slide.type == "series" ? "SERIES" : "FILM").font(.system(size: 19, weight: .bold)).tracking(6).foregroundStyle(Theme.soft)
                }
                if let logo = slide.logo {
                    RemoteImage(path: logo, width: 900, contentMode: .fit, transparentWhileMissing: true)
                        .frame(maxWidth: 640, maxHeight: 200, alignment: .leading)
                } else {
                    Text(slide.displayTitle)
                        .font(.system(size: 62, weight: .bold))
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
                InfoLine(item: slide).font(Theme.meta)
                if let o = slide.overview, !o.isEmpty {
                    Text(o).font(Theme.body).foregroundStyle(Theme.text).lineLimit(3).lineSpacing(3).frame(maxWidth: 820, alignment: .leading)
                }
                HStack(spacing: 22) {
                    Button { primary() } label: {
                        Label((slide.progress ?? 0) > 0.01 ? "Resume" : "Play", systemImage: "play.fill").padding(.horizontal, 22)
                    }
                    .buttonStyle(BannerButtonStyle(primary: true))
                    Button { open(slide) } label: { Label("More Info", systemImage: "info.circle") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                    if slides.count > 1 {
                        Button { step(-1) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(BannerButtonStyle(primary: false))
                            .accessibilityLabel("Previous")
                        Button { step(1) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(BannerButtonStyle(primary: false))
                            .accessibilityLabel("Next")
                    }
                }
                .padding(.top, 8)
                dots
            }
            .padding(.leading, 90)
            .padding(.bottom, 30)
            .frame(width: 1100, height: BillboardView.height, alignment: .bottomLeading)
            .focusSection()
        }
        .frame(height: BillboardView.height)
        .animation(.easeInOut(duration: 0.6), value: index)
        .onAppear {
            preview.onFinished = { step(1) }
            restart()
        }
        .onDisappear {
            rotation?.cancel()
            preview.stop()
        }
        .onChange(of: app.playing?.id) { _, now in
            if now != nil { rotation?.cancel(); preview.stop() } else { restart() }
        }
    }

    private var dots: some View {
        HStack(spacing: 10) {
            ForEach(slides.indices, id: \.self) { i in
                Capsule().fill(i == index ? Color.white : Color.white.opacity(0.35)).frame(width: i == index ? 36 : 10, height: 8)
            }
        }
        .padding(.top, 12)
    }

    private func primary() {
        if slide.source == "jellyfin" && slide.type == "movie" { app.play(slide) } else { open(slide) }
    }

    private func step(_ by: Int) {
        guard slides.count > 1 else { return }
        index = (index + by + slides.count) % slides.count
        restart()
    }

    private func restart() {
        rotation?.cancel()
        preview.load(for: slide, allowTrailers: app.prefs.autoPlayTrailers ?? true, delay: 3)
        let seconds = Double(app.prefs.bannerSeconds ?? 9)
        guard seconds > 0 else { return } // 0 = stay put until you skip
        rotation = Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if Task.isCancelled { return }
            if preview.isPlaying {
                // Let a trailer play; move on when it ends (or after a minute).
                try? await Task.sleep(nanoseconds: 60_000_000_000)
                if Task.isCancelled { return }
            }
            step(1)
        }
    }
}

/// Netflix-style banner buttons: white "Play", translucent gray for the rest.
struct BannerButtonStyle: ButtonStyle {
    let primary: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, primary: primary) }

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 24, weight: .semibold))
                .padding(.horizontal, 28).padding(.vertical, 14)
                .foregroundStyle(primary || focused ? Color.black : Theme.text)
                .background(RoundedRectangle(cornerRadius: 8).fill(primary || focused ? Color.white : Color(white: 0.43).opacity(0.7)))
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// "98% · 2021 · 2h 08m · TV-MA · Comedy" style line.
struct InfoLine: View {
    let item: MediaItem
    var body: some View {
        HStack(spacing: 14) {
            if let s = item.score { Text("★ \(String(format: "%.1f", s))").foregroundStyle(Theme.score).fontWeight(.semibold) }
            if let y = item.year { Text(String(y)) }
            if item.type == "series", let n = item.childCount, n > 0 { Text(n == 1 ? "1 Season" : "\(n) Seasons") }
            else if let r = item.runtimeMin, r > 0 { Text(r >= 60 ? "\(r / 60)h \(r % 60)m" : "\(r)m") }
            if let r = item.rating { Text(r).font(Theme.small).padding(.horizontal, 8).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.dim)) }
            if let g = item.genres?.prefix(3), !g.isEmpty { Text(g.joined(separator: " · ")) }
        }
        .foregroundStyle(Theme.soft)
        .lineLimit(1)
    }
}

/// My List: everything you've added with +.
struct MyListView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @State private var items: [MediaItem]?

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 30) {
                Text("My List").font(Theme.pageTitle)
                if let items {
                    if items.isEmpty {
                        MessageView(icon: "plus", title: "Your list is empty", message: "Press + on any movie or show, or hold the clickpad on it and choose Add to My List.")
                    } else {
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardStyle.wide.size.width), spacing: 40), count: 4), alignment: .leading, spacing: 50) {
                            ForEach(items) { item in
                                MediaCard(item: item, style: .wide) { open(item) }.itemMenu(item)
                            }
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 30)
        }
        .background(Theme.bg.ignoresSafeArea())
        .task(id: app.homeVersion) { items = (try? await API.shared.get("/api/mylist")) ?? [] }
    }
}

struct MessageView: View {
    let icon: String
    let title: String
    let message: String
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: icon).font(.system(size: 80)).foregroundStyle(Theme.dim)
            Text(title).font(.title2.bold())
            Text(message).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 1000)
            if let retry { Button("Try Again", action: retry) }
        }
        .frame(maxWidth: .infinity, minHeight: 700)
    }
}

/// Remembers each browse page so switching tabs is instant, and saves it to disk so the
/// app opens straight onto your last Home page while the new one loads.
@MainActor
enum PageCache {
    private static var pages: [String: HomeResponse] = [:]
    private static var loadedAt: [String: Date] = [:]
    private static var versions: [String: Int] = [:]
    private static let freshFor: TimeInterval = 120

    private static func file(_ kind: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("page-\(kind).json")
    }

    static func get(_ kind: String) -> HomeResponse? {
        if let p = pages[kind] { return p }
        guard let data = try? Data(contentsOf: file(kind)), let p = try? JSONDecoder().decode(HomeResponse.self, from: data) else { return nil }
        pages[kind] = p
        return p
    }

    static func put(_ kind: String, _ page: HomeResponse, version: Int) {
        pages[kind] = page
        loadedAt[kind] = Date()
        versions[kind] = version
        let url = file(kind)
        Task.detached(priority: .background) {
            if let data = try? JSONEncoder().encode(page) { try? data.write(to: url, options: .atomic) }
        }
    }

    static func isFresh(_ kind: String) -> Bool {
        guard let at = loadedAt[kind] else { return false }
        return Date().timeIntervalSince(at) < freshFor
    }

    static func version(_ kind: String) -> Int? { versions[kind] }
}
