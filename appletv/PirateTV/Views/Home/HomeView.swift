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

    /// What's at the top of Home: "live" (a live channel preview with Quick Flip) or "banner" (movies and shows).
    @AppStorage("homeTop") private var homeTop = "live"
    @State private var ambient: String?
    @State private var categories: [GenreArt] = []

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.vertical) {
                // A plain (not lazy) stack, so holding up or down keeps moving: every row is ready to land on.
                VStack(alignment: .leading, spacing: 40) {
                    Color.clear.frame(height: 0).id("top")
                    if let page {
                        if kind == "home" && homeTop == "live" {
                            // Like the mockup: a live channel preview with Quick Flip beside it.
                            LiveHomeHero(openGuide: { app.goToTab = "live" }, onFocus: {
                                if app.barHidden { app.barHidden = false }
                                withAnimation(.easeInOut(duration: 0.35)) { proxy.scrollTo("top", anchor: .top) }
                            })
                        } else if !page.billboard.isEmpty {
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
                        ForEach(Array(page.rows.enumerated()), id: \.element.id) { n, row in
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
        if (page?.billboard.isEmpty == false || (kind == "home" && homeTop == "live")), !app.barHidden { app.barHidden = true }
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

    /// Full screen wide, like the Netflix app: the picture runs edge to edge, behind the tabs.
    static let width: CGFloat = 1920
    static let height: CGFloat = 900
    /// The banner's top edge (only pages with a title above the banner leave room for the tabs).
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
        }
        .padding(.top, pageTitle == nil ? 0 : BillboardView.top)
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
    }

    /// Netflix's banner: a big rounded picture with the title's logo, a short info line,
    /// Play and More Info, and little labels in the bottom-right corner.
    private var card: some View {
        ZStack(alignment: .bottomLeading) {
            ZStack {
                RemoteImage(path: slide.backdrop ?? slide.thumb ?? slide.poster, width: 1920)
                    .id(slide.id)
                    .transition(.opacity)
                if let p = preview.player, preview.isPlaying {
                    PreviewPlayer(player: p).transition(.opacity)
                }
            }
            .frame(width: BillboardView.width, height: BillboardView.height)
            .clipped()
            // Dark on the left for the words, fading into the page at the bottom.
            .overlay(LinearGradient(stops: [.init(color: Theme.bg.opacity(0.95), location: 0), .init(color: Theme.bg.opacity(0.6), location: 0.4), .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .trailing))
            .overlay(LinearGradient(stops: [.init(color: Theme.bg.opacity(0.55), location: 0), .init(color: .clear, location: 0.18), .init(color: .clear, location: 0.62), .init(color: Theme.bg, location: 1)], startPoint: .top, endPoint: .bottom))

            VStack(alignment: .leading, spacing: 22) {
                // A small label and dots showing which banner you're on (the wide dot is this one).
                HStack(spacing: 18) {
                    if slide.source == "addon" {
                        Text("FROM YOUR ADD-ONS").font(.system(size: 18, weight: .bold)).tracking(5).foregroundStyle(Theme.soft)
                    } else if slide.type == "series" || slide.type == "movie" {
                        Text(slide.type == "series" ? "SERIES" : "FILM").font(.system(size: 18, weight: .heavy)).tracking(6).foregroundStyle(Theme.progress)
                    }
                    if slides.count > 1 {
                        HStack(spacing: 7) {
                            ForEach(0..<min(slides.count, 12), id: \.self) { i in
                                Capsule().fill(.white.opacity(i == index % 12 ? 0.95 : 0.35))
                                    .frame(width: i == index % 12 ? 26 : 8, height: 8)
                            }
                        }
                    }
                }
                if let logo = slide.logo {
                    RemoteImage(path: logo, width: 900, contentMode: .fit, transparentWhileMissing: true)
                        .frame(maxWidth: 640, maxHeight: 220, alignment: .bottomLeading)
                        .shadow(color: .black.opacity(0.4), radius: 10)
                } else {
                    Text(slide.displayTitle)
                        .font(.system(size: 88, weight: .bold))
                        .tracking(-1.5)
                        .lineLimit(2)
                        .minimumScaleFactor(0.5)
                        .frame(maxWidth: 900, alignment: .leading)
                        .shadow(color: .black.opacity(0.5), radius: 10)
                }
                InfoLine(item: slide).font(Theme.meta).foregroundStyle(Theme.text)
                if let o = slide.overview, !o.isEmpty {
                    Text(o).font(.system(size: 25, weight: .regular)).foregroundStyle(Theme.text.opacity(0.92))
                        .lineLimit(2).lineSpacing(3)
                        .frame(maxWidth: 760, alignment: .leading)
                        .shadow(color: .black.opacity(0.6), radius: 8)
                }
                HStack(spacing: 20) {
                    Button { primary() } label: {
                        Label((slide.progress ?? 0) > 0.01 ? "Resume" : "Play", systemImage: "play.fill").padding(.horizontal, 10)
                    }
                    .buttonStyle(BannerButtonStyle(primary: true))
                    .focused($focusedButton, equals: 0)
                    Button { open(slide) } label: { Label("More Info", systemImage: "info.circle") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                        .focused($focusedButton, equals: 1)
                    // + My List, right on the banner (for titles on your server).
                    if slide.source == "jellyfin" && (slide.type == "movie" || slide.type == "series") {
                        let on = listed[slide.id] ?? (slide.favorite == true)
                        Button { toggleList(slide, on: on) } label: { Image(systemName: on ? "checkmark" : "plus") }
                            .buttonStyle(BannerButtonStyle(primary: false, round: true))
                            .focused($focusedButton, equals: 5)
                            .accessibilityLabel(on ? "Remove from My List" : "Add to My List")
                    }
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
            }
            .padding(.leading, 100)
            .padding(.bottom, 130)
            .focusSection()

            if let badges = slide.badges, !badges.isEmpty {
                BadgeStrip(badges: badges)
                    .frame(maxWidth: .infinity, alignment: .trailing)
                    .padding(.trailing, 80)
                    .padding(.bottom, 130)
                    .allowsHitTesting(false)
            }
        }
        .frame(width: BillboardView.width, height: BillboardView.height)
        // The whole banner catches Down from any tab above it, not just the strip under its buttons.
        .focusSection()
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

    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let primary: Bool
        let round: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 26, weight: .semibold))
                .padding(.horizontal, round ? 0 : 38)
                .frame(width: round ? 72 : nil, height: 72)
                .foregroundStyle(primary || focused ? Color.black : Theme.text)
                .background(
                    Group {
                        if round {
                            Circle().fill(focused ? Color.white : Color.black.opacity(0.3))
                                .overlay(Circle().strokeBorder(.white.opacity(focused ? 0 : 0.6), lineWidth: 2))
                        } else {
                            RoundedRectangle(cornerRadius: 12, style: .continuous)
                                .fill(focused ? Color.white : primary ? Color(white: 0.92) : Color(red: 0.43, green: 0.45, blue: 0.51).opacity(0.55))
                        }
                    }
                )
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 14, y: 6)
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
