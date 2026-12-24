import SwiftUI

/// Home, Shows and Movies pages, laid out like Netflix: a big banner, then rows of titles.
/// kind: "home", "movies" or "shows"
struct BrowseView: View {
    @State private var kodiCount = -1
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

    private var pageTitle: String? { kind == "movies" ? "Movies" : kind == "shows" ? "TV Shows" : kind == "addons" ? "Add-ons" : nil }

    @State private var ambient: String?
    @State private var categories: [GenreArt] = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // A plain (not lazy) stack, so holding up or down keeps moving: every row is ready to land on.
                VStack(alignment: .leading, spacing: 40) {
                    Color.clear.frame(height: 0).id("top")
                    if let page {
                        if !page.billboard.isEmpty {
                            BillboardView(slides: page.billboard, pageTitle: pageTitle, genreMenu: genreMenu,
                                          onSlide: { ambient = $0.backdrop ?? $0.thumb },
                                          onFocus: {
                                              if app.barHidden { app.barHidden = false }
                                              withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("top", anchor: .top) }
                                          })
                        } else {
                            Spacer().frame(height: 140)
                            if pageTitle != nil { genreHeader.padding(.leading, 80) }
                        }
                        // A Kids profile only sees its own library (no live channels, add-ons or recordings).
                        ForEach(Array(page.rows.filter { r in !app.kids || !(["fav-live", "live", "recordings", "party"].contains(r.id) || r.id.hasPrefix("addon") || r.id.hasPrefix("top-addon") || r.id.hasPrefix("cinemeta")) }.enumerated()), id: \.element.id) { n, row in
                            if n == 2 && !categories.isEmpty {
                                CategoryRow(genres: categories, onFocus: { slide(proxy, to: "categories") }) { g in
                                    openGenre(GenreRoute(kind: kind == "home" ? "all" : kind, genre: g))
                                }
                                .id("categories")
                            }
                            ItemRow(title: row.title, subtitle: row.subtitle, items: row.items,
                                    style: CardStyle(rawValue: row.style ?? "wide") ?? .wide,
                                    captions: ["continue", "nextup", "fav-live", "recordings"].contains(row.id),
                                    tag: RowTag.for(row.id),
                                    onRowFocus: { slide(proxy, to: row.id) }) { open($0) }
                                .id(row.id)
                        }
                        if kind == "addons" && page.rows.isEmpty && kodiCount == 0 {
                            MessageView(icon: "puzzlepiece.extension", title: "Nothing from your add-ons yet",
                                        message: "Only add-ons that have their own lists of movies and shows (like Cinemeta or TMDB) show up here. Stream add-ons like Torrentio and Comet don't have lists; they find the video when you press Play.")
                        }
                        Spacer().frame(height: 500)
                    } else if let error {
                        MessageView(icon: "wifi.exclamationmark", title: "Can't load this page", message: error) { Task { await load() } }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 900)
                    }
                }
            }
        }
        .ignoresSafeArea()
        .background(ambientBackground)
        .task(id: app.homeVersion) { await load() }
        .task {
            guard kind != "addons" else { return } // add-on titles aren't sorted into your genres
            genres = (try? await API.shared.get("/api/genres/\(kind == "home" ? "all" : kind)")) ?? []
            let art: [GenreArt] = (try? await API.shared.get("/api/genreart/\(kind == "home" ? "all" : kind)")) ?? []
            categories = art.isEmpty ? genres.prefix(14).map { GenreArt(genre: $0) } : Array(art.prefix(16))
        }
    }

    /// Netflix tints the page with the colors of what's in the banner.
    private var ambientBackground: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Theme.deepPurple.opacity(0.9), .clear], center: .topLeading, startRadius: 0, endRadius: 1400)
            RadialGradient(colors: [Theme.accent.opacity(0.08), .clear], center: .bottomTrailing, startRadius: 0, endRadius: 1200)
            if let ambient {
                RemoteImage(path: ambient, width: 240, transparentWhileMissing: true)
                    .frame(width: 1920, height: 1080)
                    .blur(radius: 90)
                    .opacity(0.42)
                    .id(ambient)
                    .transition(.opacity)
                LinearGradient(colors: [Theme.bg.opacity(0.25), Theme.bg.opacity(0.85)], startPoint: .top, endPoint: .bottom)
            }
        }
        .animation(.easeInOut(duration: 1.2), value: ambient)
        .ignoresSafeArea()
    }

    /// Tucks the tabs away while you browse the rows. Scrolling itself is left to the Apple TV, so
    /// holding up or down glides smoothly (a second, competing scroll made it jump).
    private func slide(_ proxy: ScrollViewProxy, to id: String) {
        if page?.billboard.isEmpty == false, !app.barHidden { app.barHidden = true }
    }

    func load() async {
        let changed = PageCache.version(kind).map { $0 != app.homeVersion } ?? false
        // Coming back to a tab within a couple of minutes just shows what was there.
        if page != nil, !changed, PageCache.isFresh(kind) { return }
        do {
            var fresh: HomeResponse
            if kind == "home" { fresh = try await API.shared.home() } else { fresh = try await API.shared.get("/api/browse/\(kind)") }
            // An older server answers the Add-ons page with the Movies page instead.
            if kind == "addons" && fresh.page != "addons" {
                page = nil
                self.error = "Your PirateTV server needs updating to show your add-ons here."
                return
            }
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
        guard kind != "home" && kind != "addons" else { return nil }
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
    /// Tells the page which picture is up, so the page's background can pick up its colors.
    var onSlide: ((MediaItem) -> Void)? = nil
    /// Called when you move onto the banner, so the page can scroll back to the top.
    var onFocus: (() -> Void)? = nil
    @FocusState private var focusedButton: Int?
    @AppStorage("bannerTrailerSound") private var trailerSound = false

    static let width: CGFloat = 1760
    static let height: CGFloat = 600
    /// The banner's top edge, just under the tabs.
    static let top: CGFloat = 128

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            // "Movies  Genres ▾" on the Movies and Shows pages.
            if let pageTitle {
                HStack(spacing: 30) {
                    Text(pageTitle).font(Theme.pageTitle)
                    if let genreMenu { genreMenu }
                }
                .padding(.leading, 80)
                .padding(.bottom, 24)
                .focusSection()
            }
            card
                .padding(.horizontal, 80)
        }
        .padding(.top, BillboardView.top)
        .animation(.easeInOut(duration: 0.6), value: index)
        .onAppear {
            preview.onFinished = { step(1) }
            onSlide?(slide)
            restart()
        }
        .onDisappear {
            rotation?.cancel()
            preview.stop()
        }
        .onChange(of: index) { _, _ in onSlide?(slide) }
        // Trailers start muted; turn the sound on if you've asked for it.
        .onChange(of: preview.isPlaying) { _, playing in if playing { preview.player?.isMuted = !trailerSound } }
        .onChange(of: focusedButton) { _, now in if now != nil { onFocus?() } }
        .onChange(of: app.playing?.id) { _, now in
            if now != nil { rotation?.cancel(); preview.stop() } else { restart() }
        }
        // Quiet while Ambient Mode is showing.
        .onChange(of: app.ambient) { _, on in
            if on { rotation?.cancel(); preview.stop() } else { restart() }
        }
    }

    /// The Tide banner: the words on the left (a label, the title, little info chips, the story and
    /// the buttons) and the picture (or its trailer) in a big rounded card on the right.
    private var card: some View {
        HStack(alignment: .center, spacing: 56) {
            VStack(alignment: .leading, spacing: 22) {
                // A small label and dots showing which banner you're on (the wide dot is this one).
                HStack(spacing: 16) {
                    Text(sourceLabel)
                        .font(Theme.ui(18, .semibold)).foregroundStyle(Theme.accent)
                        .padding(.horizontal, 16).padding(.vertical, 7)
                        .background(Capsule().fill(Theme.accent.opacity(0.14)))
                    if slides.count > 1 {
                        HStack(spacing: 7) {
                            ForEach(0..<min(slides.count, 12), id: \.self) { i in
                                Capsule().fill(.white.opacity(i == index % 12 ? 0.95 : 0.3))
                                    .frame(width: i == index % 12 ? 26 : 8, height: 8)
                            }
                        }
                    }
                }
                if let logo = slide.logo {
                    RemoteImage(path: logo, width: 900, contentMode: .fit, transparentWhileMissing: true)
                        .frame(maxWidth: 560, maxHeight: 170, alignment: .leading)
                } else {
                    Text(slide.displayTitle)
                        .font(Theme.display(84))
                        .tracking(-2)
                        .foregroundStyle(.white)
                        .lineLimit(2)
                        .minimumScaleFactor(0.55)
                        .frame(maxWidth: 760, alignment: .leading)
                }
                // Little rounded info chips: Movie · Drama · 2024 · 2h 14m · PG-13
                HStack(spacing: 10) {
                    ForEach(chips, id: \.self) { c in
                        Text(c).font(Theme.ui(20, .medium)).foregroundStyle(Theme.text)
                            .padding(.horizontal, 14).padding(.vertical, 7)
                            .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Color.white.opacity(0.08)))
                    }
                }
                if let o = slide.overview, !o.isEmpty {
                    Text(o).font(Theme.ui(23)).foregroundStyle(Theme.soft)
                        .lineLimit(3).lineSpacing(4)
                        .frame(maxWidth: 740, alignment: .leading)
                }
                HStack(spacing: 16) {
                    Button { primary() } label: {
                        Label((slide.progress ?? 0) > 0.01 ? "Resume" : "Play", systemImage: "play.fill")
                    }
                    .buttonStyle(BannerButtonStyle(primary: true))
                    .focused($focusedButton, equals: 0)
                    // + My List, right on the banner (for titles on your server).
                    if slide.source == "jellyfin" && (slide.type == "movie" || slide.type == "series") {
                        let on = listed[slide.id] ?? (slide.favorite == true)
                        Button { toggleList(slide, on: on) } label: {
                            Label("My List", systemImage: on ? "checkmark" : "plus")
                        }
                        .buttonStyle(BannerButtonStyle(primary: false))
                        .focused($focusedButton, equals: 5)
                    }
                    Button { open(slide) } label: { Text("More Info") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                        .focused($focusedButton, equals: 1)
                    if slides.count > 1 {
                        Button { step(-1) } label: { Image(systemName: "chevron.left") }
                            .buttonStyle(BannerButtonStyle(primary: false, round: true))
                            .focused($focusedButton, equals: 2)
                            .accessibilityLabel("Previous")
                        Button { step(1) } label: { Image(systemName: "chevron.right") }
                            .buttonStyle(BannerButtonStyle(primary: false, round: true))
                            .focused($focusedButton, equals: 3)
                            .accessibilityLabel("Next")
                    }
                    // Trailer sound on/off (remembered).
                    Button {
                        trailerSound.toggle()
                        preview.player?.isMuted = !trailerSound
                    } label: { Image(systemName: trailerSound ? "speaker.wave.2.fill" : "speaker.slash.fill") }
                        .buttonStyle(BannerButtonStyle(primary: false, round: true))
                        .focused($focusedButton, equals: 4)
                        .accessibilityLabel(trailerSound ? "Mute trailer" : "Trailer sound")
                }
                .padding(.top, 4)
            }
            .frame(width: 800, alignment: .leading)
            .focusSection()

            // The picture card (the trailer plays in it).
            ZStack(alignment: .bottom) {
                RemoteImage(path: slide.backdrop ?? slide.thumb ?? slide.poster, width: 1280)
                    .id(slide.id)
                    .transition(.opacity)
                if let p = preview.player, preview.isPlaying {
                    PreviewPlayer(player: p).transition(.opacity)
                }
                if let p = slide.progress, p > 0.01, !slide.isLive {
                    HStack(spacing: 16) {
                        Text("Resume").font(Theme.ui(19, .semibold))
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.2))
                                Capsule().fill(Theme.accent).frame(width: g.size.width * min(1, p))
                            }
                        }
                        .frame(height: 6)
                        if let r = slide.runtimeMin, r > 0 {
                            let left = max(1, Int(Double(r) * (1 - p)))
                            Text(left >= 60 ? "\(left / 60)h \(left % 60)m left" : "\(left)m left").font(Theme.ui(18)).foregroundStyle(Theme.soft)
                        }
                    }
                    .padding(.horizontal, 22).padding(.vertical, 14)
                    .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(.ultraThinMaterial))
                    .padding(24)
                } else if let badges = slide.badges, !badges.isEmpty {
                    BadgeStrip(badges: badges)
                        .frame(maxWidth: .infinity, alignment: .trailing)
                        .padding(24)
                        .allowsHitTesting(false)
                }
            }
            .frame(width: 904, height: 508)
            .clipShape(RoundedRectangle(cornerRadius: 32, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 32, style: .continuous).strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
        }
        .frame(width: BillboardView.width, height: BillboardView.height, alignment: .leading)
        // The whole banner catches Down from any tab above it, not just the strip under its buttons.
        .focusSection()
    }

    private var sourceLabel: String {
        switch slide.source {
        case "addon": return "From your add-ons"
        case "recording": return "Recorded"
        default: return slide.type == "series" ? "Show · Jellyfin" : slide.type == "movie" ? "Movie · Jellyfin" : "Featured"
        }
    }

    private var chips: [String] {
        var p: [String] = []
        if let g = slide.genres?.first { p.append(g) }
        if let y = slide.year { p.append(String(y)) }
        if slide.type == "series", let n = slide.childCount, n > 0 { p.append(n == 1 ? "1 Season" : "\(n) Seasons") }
        else if let r = slide.runtimeMin, r > 0 { p.append(r >= 60 ? "\(r / 60)h \(r % 60)m" : "\(r)m") }
        if let r = slide.rating, !r.isEmpty { p.append(r) }
        return p
    }

    /// Titles you added or removed from the banner this time (until the page reloads).
    @State private var listed: [String: Bool] = [:]

    private func toggleList(_ item: MediaItem, on: Bool) {
        listed[item.id] = !on
        Task {
            do {
                try await API.shared.send("/api/jf/favorite", ["id": AnyCodable(item.id), "favorite": AnyCodable(!on)])
                app.show(on ? "Removed from My List" : "Added to My List")
            } catch {
                listed[item.id] = on
                app.show("Couldn't change My List")
            }
        }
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

/// Netflix-style banner buttons: a white "Play" pill and see-through gray pills for the rest.
struct BannerButtonStyle: ButtonStyle {
    let primary: Bool
    var round = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, primary: primary, round: round) }

    /// Tide buttons: rounded squares (white for the main one), round for the little icon ones;
    /// the one you're on turns teal and lifts.
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        let round: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(Theme.ui(24, primary ? .bold : .semibold))
                .padding(.horizontal, round ? 0 : (primary ? 38 : 30))
                .frame(width: round ? 70 : nil, height: 70)
                .foregroundStyle(primary || focused ? Theme.bg : Theme.text)
                .background(
                    Group {
                        if round {
                            Circle().fill(focused ? Theme.accent : Color.white.opacity(0.08))
                        } else {
                            RoundedRectangle(cornerRadius: 20, style: .continuous)
                                .fill(focused ? Theme.accent : primary ? Color.white : Color.white.opacity(0.08))
                        }
                    }
                )
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// "Show • Drama • 2026 • 2 Seasons • TV-MA", like Netflix.
struct InfoLine: View {
    let item: MediaItem
    var body: some View {
        Text(parts.joined(separator: "  •  "))
            .fontWeight(.semibold)
            .lineLimit(1)
    }

    private var parts: [String] {
        var p: [String] = []
        switch item.type {
        case "movie": p.append("Movie")
        case "series": p.append("Show")
        case "episode": if let l = item.episodeLabel { p.append(l) }
        default: break
        }
        if let g = item.genres?.first { p.append(g) }
        if let y = item.year { p.append(String(y)) }
        if item.type == "series", let n = item.childCount, n > 0 { p.append(n == 1 ? "1 Season" : "\(n) Seasons") }
        else if let r = item.runtimeMin, r > 0 { p.append(r >= 60 ? "\(r / 60)h \(r % 60)m" : "\(r)m") }
        if let r = item.rating, !r.isEmpty { p.append(r) }
        return p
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
                                MediaCard(item: item, style: .wide) { open(item) }
                            }
                        }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 30)
        }
        .ignoresSafeArea(edges: .horizontal)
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

    /// Each profile keeps its own copy of each page.
    private static func k(_ kind: String) -> String { API.profile == "main" ? kind : "\(API.profile)-\(kind)" }

    private static func file(_ kind: String) -> URL {
        FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("page-\(k(kind)).json")
    }

    static func get(_ kind: String) -> HomeResponse? {
        if let p = pages[k(kind)] { return p }
        guard let data = try? Data(contentsOf: file(kind)), let p = try? JSONDecoder().decode(HomeResponse.self, from: data) else { return nil }
        pages[k(kind)] = p
        return p
    }

    static func put(_ kind: String, _ page: HomeResponse, version: Int) {
        pages[k(kind)] = page
        loadedAt[k(kind)] = Date()
        versions[k(kind)] = version
        let url = file(kind)
        Task.detached(priority: .background) {
            if let data = try? JSONEncoder().encode(page) { try? data.write(to: url, options: .atomic) }
        }
    }

    static func isFresh(_ kind: String) -> Bool {
        guard let at = loadedAt[k(kind)] else { return false }
        return Date().timeIntervalSince(at) < freshFor
    }

    static func version(_ kind: String) -> Int? { versions[k(kind)] }
}
