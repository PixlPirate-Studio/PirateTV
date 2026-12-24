import SwiftUI
import AVFoundation

struct RootView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("serverURL") private var serverURL = ""
    @State private var tab = "home"
    @FocusState private var focusedTab: String?
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Group {
            if serverURL.isEmpty {
                ConnectView()
            } else {
                // Netflix-style: tabs across the top, small logo on the left, settings on the right.
                ZStack(alignment: .top) {
                    content
                        .focusSection() // Down from any tab lands in the page, even if nothing is right below that tab
                        .padding(.top, tab == "home" || tab == "addons" || app.detailDepth > 0 ? 0 : TopBar.contentGap)
                        .id(tab)
                        // Back on a tab's main page goes up to the top bar. Pressing Back again
                        // from the top bar closes the app, like Netflix.
                        // Only each tab's main page handles Back (see .backGoesToTabs()); any page opened
                        // on top of it — details, genres, Settings choices — gets the normal Back.
                        .environment(\.backToTabs, BackToTabsAction { showTabs() })
                    if app.detailDepth == 0 && (!app.barHidden || focusedTab != nil) {
                        TopBar(tab: $tab, focus: $focusedTab)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: app.detailDepth)
                .animation(.easeInOut(duration: 0.25), value: app.barHidden)
                .fullScreenCover(isPresented: $app.showDice) { DiceView().environmentObject(app) }
                // "Who's watching?" (at start when there's more than one profile, or from the top bar).
                .fullScreenCover(isPresented: $app.showProfiles) {
                    ProfilesView { app.showProfiles = false; tab = "home" }.environmentObject(app)
                }
                .task {
                    guard UserDefaults.standard.object(forKey: "askWhosWatching") as? Bool ?? true else { return }
                    let list: [Profile] = (try? await API.shared.get("/api/profiles")) ?? []
                    if list.count > 1 { app.showProfiles = true }
                }
                // Ambient Mode: after a while on Home with nobody touching the remote.
                .fullScreenCover(isPresented: $app.ambient) { AmbientMode { RemoteActivity.shared.poke(); app.ambient = false }.environmentObject(app) }
                .task {
                    RemoteActivity.install()
                    while !Task.isCancelled {
                        try? await Task.sleep(nanoseconds: 5_000_000_000)
                        let on = UserDefaults.standard.object(forKey: "ambientMode") as? Bool ?? true
                        let wait = Double(UserDefaults.standard.object(forKey: "ambientAfter") as? Int ?? 60)
                        if on, tab == "home", app.detailDepth == 0, app.playing == nil, !app.showDice, !app.ambient, !app.confirmClose, !app.showProfiles,
                           Date().timeIntervalSince(RemoteActivity.shared.last) > wait {
                            app.ambient = true
                        }
                    }
                }
                .onChange(of: app.goToTab) { _, t in
                    guard let t else { return }
                    tab = t
                    app.goToTab = nil
                }
                .onChange(of: tab) { _, _ in
                    // A new tab starts at its main page.
                    app.navDepth = 0; app.pageDepth = 0; app.detailDepth = 0; app.barHidden = false
                }
            }
        }
        .disabled(app.confirmClose || app.resumeAsk != nil)
        .overlay { if app.confirmClose { CloseAppDialog().transition(.opacity) } }
        .overlay { if let r = app.resumeAsk { ResumeDialog(ask: r).transition(.opacity) } }
        .animation(.easeInOut(duration: 0.2), value: app.confirmClose)
        .animation(.easeInOut(duration: 0.2), value: app.resumeAsk != nil)
        .foregroundStyle(Theme.text)
        .background(Theme.bg.ignoresSafeArea())
        // The live preview stretching into full screen (then the full player takes over the same video).
        .overlay {
            if let z = app.zoom {
                GeometryReader { g in
                    let full = g.frame(in: .global)
                    let r = app.zoomFull ? full : z.from
                    PreviewPlayer(player: z.player)
                        .clipShape(RoundedRectangle(cornerRadius: app.zoomFull ? 0 : 16, style: .continuous))
                        .shadow(color: .black.opacity(0.6), radius: 40)
                        .frame(width: r.width, height: r.height)
                        .position(x: r.midX - full.minX, y: r.midY - full.minY)
                }
                .background(Color.black.opacity(app.zoomFull ? 1 : 0))
                .ignoresSafeArea()
            }
        }
        .fullScreenCover(item: $app.playing) { req in
            PlayerScreen(request: req)
                .environmentObject(app)
        }
        .overlay(alignment: .bottom) {
            if let t = app.toast {
                Text(t)
                    .font(.headline)
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.bottom, 50)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: app.toast)
        .task {
            await app.loadPrefs(); AppState.shareConfig(); app.watchRecordings()
            try? await Task.sleep(nanoseconds: 300_000_000)
            if focusedTab == nil || focusedTab == "search" { focusedTab = "home" }
        }
        // Leaving the app locks the locked page again.
        .onChange(of: scenePhase) { _, p in if p != .active && tab == "vault" { tab = "home" } }
        .onChange(of: serverURL) { _, _ in AppState.shareConfig() }
        .onOpenURL { url in
            tab = "home"
            app.handle(url)
        }
    }
}

extension RootView {
    /// Back on a tab's main page: bring the tabs back and go up to them.
    func showTabs() {
        app.barHidden = false
        DispatchQueue.main.async { focusedTab = tab }
    }

    @ViewBuilder var content: some View {
        switch tab {
        case "search": BrowseStack { SearchView() }
        case "live": BrowseStack { GuideView() }
        // Movies and Shows list everything you have, to scroll through (with sort, genre and unwatched filters).
        case "movies": BrowseStack { LibraryView(kind: "movies", title: "Movies") }
        case "shows": BrowseStack { LibraryView(kind: "shows", title: "TV Shows") }
        case "mylist": BrowseStack { MyListView() }
        case "music": BrowseStack { LibraryView(kind: "music", title: "Music") }
        case "dvr": BrowseStack { DVRView() }
        case "calendar": BrowseStack { CalendarView().backGoesToTabs() }
        case "settings": NavigationStack { SettingsView().backGoesToTabs() }
        case "vault": VaultView { tab = "home"; DispatchQueue.main.async { focusedTab = "home" } }
        default: BrowseStack { BrowseView(kind: "home") }
        }
    }
}

/// The bar across the top: logo on the left, tabs in the middle, settings on the right.
struct TopBar: View {
    @EnvironmentObject var app: AppState
    static let height: CGFloat = 112
    /// Space pages without a banner leave under the bar (the bar sits above the TV's safe area).
    static let contentGap: CGFloat = 60
    @Binding var tab: String
    var focus: FocusState<String?>.Binding
    @State private var spin = 0
    private let tabs: [(id: String, title: String)] = [("home", "Home"), ("shows", "Shows"), ("movies", "Movies"), ("mylist", "My List"), ("live", "Live TV"), ("music", "Music"), ("dvr", "DVR")]

    var body: some View {
        HStack(spacing: 28) {
            // Tide look: the name on the left, the sections on one soft pill, round buttons on the right.
            HStack(spacing: 0) {
                Text("Pirate").foregroundStyle(.white)
                Text("TV").foregroundStyle(Theme.accent)
            }
            .font(Theme.display(34))
            HStack(spacing: 4) {
                ForEach(tabs.filter { !app.kids || !["live", "dvr"].contains($0.id) }, id: \.id) { t in
                    Button(t.title) {
                        if tab == t.id {
                            // Clicking the tab you're on goes back to its main page and into it.
                            app.popToRoot += 1
                            focus.wrappedValue = nil
                        } else {
                            tab = t.id
                        }
                    }
                        .buttonStyle(TopTabStyle(selected: tab == t.id))
                        .focused(focus, equals: t.id)
                }
            }
            .padding(6)
            .background(Capsule().fill(Color.white.opacity(0.06)))
            .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
            Spacer(minLength: 0)
            HStack(spacing: 12) {
                // Refresh: fetches everything fresh from the server (new movies, Continue Watching…).
                Button {
                    spin += 1
                    Task {
                        try? await API.shared.send("/api/refresh", [String: AnyCodable]())
                        app.homeVersion += 1
                        app.show("Refreshed")
                    }
                } label: {
                    Image(systemName: "arrow.clockwise")
                        .rotationEffect(.degrees(Double(spin) * 360))
                        .animation(.easeInOut(duration: 0.6), value: spin)
                }
                    .buttonStyle(RoundIconStyle())
                    .focused(focus, equals: "refresh")
                    .accessibilityLabel("Refresh")
                Button { tab = "search" } label: { Image(systemName: "magnifyingglass") }
                    .buttonStyle(RoundIconStyle(selected: tab == "search"))
                    .focused(focus, equals: "search")
                    .accessibilityLabel("Search")
                Button { tab = "calendar" } label: { Image(systemName: "calendar") }
                    .buttonStyle(RoundIconStyle(selected: tab == "calendar"))
                    .focused(focus, equals: "calendar")
                    .accessibilityLabel("Coming up")
                // The dice: pick a genre and PirateTV picks something to watch.
                Button { app.showDice = true } label: { Image(systemName: "dice") }
                    .buttonStyle(RoundIconStyle())
                    .focused(focus, equals: "dice")
                    .accessibilityLabel("Pick something random")
                Button { tab = "settings" } label: { Image(systemName: "gearshape") }
                    .buttonStyle(RoundIconStyle(selected: tab == "settings"))
                    .focused(focus, equals: "settings")
                    .accessibilityLabel("Settings")
                // The locked page (Kodi add-ons and the adult lists). Not on a Kids profile.
                if !app.kids {
                    Button { tab = "vault" } label: { Image(systemName: "lock") }
                        .buttonStyle(RoundIconStyle(selected: tab == "vault"))
                        .focused(focus, equals: "vault")
                        .accessibilityLabel("Locked")
                }
                // Who's watching (switch profiles).
                Button { app.showProfiles = true } label: {
                    Text(String((app.profileName.isEmpty ? "Me" : app.profileName).prefix(1)).uppercased()).font(Theme.display(26))
                }
                    .buttonStyle(RoundIconStyle())
                    .focused(focus, equals: "profile")
                    .accessibilityLabel("Switch profile")
            }
        }
        .padding(.horizontal, 80)
        .padding(.top, 30)
        .frame(height: TopBar.height, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(stops: [.init(color: Theme.bg.opacity(0.97), location: 0), .init(color: Theme.bg.opacity(0.85), location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom)
        )
        .ignoresSafeArea(edges: .top) // sits right at the top of the screen
        .focusSection()
        // The app always starts on Home (not the search button).
        .defaultFocus(focus, "home")
        // Back on the tabs asks before leaving the app.
        .onExitCommand { app.confirmClose = true }
    }
}

/// A section on the top bar's pill: white when it's the open one, teal when you're on it.
struct TopTabStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, selected: selected) }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .font(Theme.ui(22, .semibold))
                .foregroundStyle(focused || selected ? Theme.bg : Theme.soft)
                .padding(.horizontal, 22)
                .frame(height: 58)
                .background(Capsule().fill(focused ? Theme.accent : (selected ? Color.white : Color.clear)))
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 12, y: 6)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// The round buttons on the right of the top bar (refresh, search, dice, settings, lock).
struct RoundIconStyle: ButtonStyle {
    var selected = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, selected: selected) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(Theme.ui(24, .semibold))
                .foregroundStyle(focused || selected ? Theme.bg : Color.white)
                .frame(width: 62, height: 62)
                .background(Circle().fill(focused ? Color.white : selected ? Theme.accent : Color.white.opacity(0.07)))
                .overlay(Circle().strokeBorder(Color.white.opacity(focused || selected ? 0 : 0.12), lineWidth: 1))
                .scaleEffect(focused ? 1.12 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 12, y: 6)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// First launch: type in the server address.
struct ConnectView: View {
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("accessKey") private var accessKey = ""
    @State private var address = "http://192.168.0.185:8790"
    @State private var key = ""
    @State private var error: String?
    @State private var checking = false

    var body: some View {
        VStack(spacing: 30) {
            Text("Pirate").font(Theme.ui(90, .heavy)) + Text("TV").font(Theme.ui(90, .heavy)).foregroundColor(Theme.accent)
            Text("Connect to your PirateTV server").font(.title3).foregroundStyle(Theme.dim)
            TextField("Server address", text: $address)
                .keyboardType(.URL)
                .frame(width: 900)
            SecureField("Access key (leave empty if you didn't set one)", text: $key)
                .frame(width: 900)
            if let error { Text(error).foregroundStyle(Theme.live) }
            Button(checking ? "Checking…" : "Connect") {
                Task { await connect() }
            }
            .disabled(checking)
        }
        .padding(80)
    }

    func connect() async {
        checking = true
        defer { checking = false }
        let trimmed = address.trimmingCharacters(in: .whitespaces)
        UserDefaults.standard.set(key, forKey: "accessKey")
        guard let u = URL(string: trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "/")) + "/api/status") else {
            error = "That address doesn't look right"; return
        }
        var req = URLRequest(url: u)
        if !key.isEmpty { req.setValue(key, forHTTPHeaderField: "X-PirateTV-Key") }
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            if code == 401 { error = "Wrong access key"; return }
            if code != 200 { error = "Server answered \(code)"; return }
            accessKey = key
            serverURL = trimmed
        } catch {
            self.error = "Couldn't reach the server: \(error.localizedDescription)"
        }
    }
}

/// A navigation stack where choosing any tile either plays it right away or opens its details page.
struct BrowseStack<Content: View>: View {
    @EnvironmentObject var app: AppState
    @State private var path = NavigationPath()
    let content: () -> Content

    init(@ViewBuilder content: @escaping () -> Content) { self.content = content }

    var body: some View {
        NavigationStack(path: $path) {
            content()
                .backGoesToTabs()
                .navigationDestination(for: MediaItem.self) { DetailView(item: $0) }
                .navigationDestination(for: GenreRoute.self) { r in
                    LibraryView(kind: r.kind, title: r.genre ?? (r.kind == "movies" ? "All Movies" : "All TV Shows"), presetGenre: r.genre)
                }
                .navigationDestination(for: PersonRoute.self) { r in
                    PersonView(route: r)
                }
                .navigationDestination(for: CollectionRoute.self) { r in
                    LibraryView(kind: r.kind, title: r.name, parentId: r.id)
                }
                .navigationDestination(for: KodiRoute.self) { KodiView(route: $0) }
        }
        // Back is decided from the real list of open pages, so it can't get out of step.
        .onChange(of: path.count) { _, n in app.navDepth = n; if n > 0 { app.barHidden = false } }
        .onAppear { app.navDepth = path.count }
        .onChange(of: app.popToRoot) { _, _ in if !path.isEmpty { path = NavigationPath() } }
        .environment(\.openItem, OpenItemAction { item in
            if item.type == "boxset" { path.append(CollectionRoute(id: item.id, name: item.displayTitle)); return }
            if let code = item.party {
                // Home's "Join the Watch Party" row.
                if code == UserDefaults.standard.string(forKey: "hostingParty") { app.show("That's the Watch Party you're hosting"); return }
                var it = item; it.party = nil; it.partyHost = nil; it.overview = nil
                app.playing = PlayRequest(item: it, stream: nil, queue: [], party: code)
                return
            }
            if item.type == "artist" && item.source == "music" { path.append(CollectionRoute(id: item.id, name: item.displayTitle, kind: "music")); return }
            if !app.playDirectly(item) { path.append(item) }
        })
        .environment(\.openGenre, OpenGenreAction { route in path.append(route) })
        .onChange(of: app.pendingItem) { _, item in
            guard let item else { return }
            app.pendingItem = nil
            Task { try? await Task.sleep(nanoseconds: 400_000_000); path.append(item) }
        }
        .onChange(of: app.pendingPerson) { _, route in
            guard let route else { return }
            app.pendingPerson = nil
            // Give the player a moment to close first.
            Task { try? await Task.sleep(nanoseconds: 400_000_000); path.append(route) }
        }
    }
}

/// A genre page (or "All Movies") opened from the Genres menu.
struct GenreRoute: Hashable {
    let kind: String
    let genre: String?
}

struct OpenGenreAction {
    let run: (GenreRoute) -> Void
    func callAsFunction(_ r: GenreRoute) { run(r) }
}

private struct OpenGenreKey: EnvironmentKey {
    static let defaultValue = OpenGenreAction { _ in }
}

struct OpenItemAction {
    let run: (MediaItem) -> Void
    func callAsFunction(_ item: MediaItem) { run(item) }
}

private struct OpenItemKey: EnvironmentKey {
    static let defaultValue = OpenItemAction { _ in }
}

extension EnvironmentValues {
    var openItem: OpenItemAction {
        get { self[OpenItemKey.self] }
        set { self[OpenItemKey.self] = newValue }
    }
    var openGenre: OpenGenreAction {
        get { self[OpenGenreKey.self] }
        set { self[OpenGenreKey.self] = newValue }
    }
}

extension AppState {
    /// Live channels, recordings, episodes and songs start playing; everything else opens its page.
    func playDirectly(_ item: MediaItem) -> Bool {
        switch item.source {
        case "live", "recording":
            play(item); return true
        case "download":
            return true
        case "jellyfin":
            if item.type == "episode" { play(item); return true }
            return false
        case "music":
            if item.type == "track" { play(item); return true }
            return false
        default:
            return false
        }
    }
}

/// What Back does on a tab's main page: go up to the tabs. (Pressing Back again there closes the app.)
struct BackToTabsAction {
    let run: () -> Void
}

private struct BackToTabsKey: EnvironmentKey {
    static let defaultValue = BackToTabsAction { }
}

extension EnvironmentValues {
    var backToTabs: BackToTabsAction {
        get { self[BackToTabsKey.self] }
        set { self[BackToTabsKey.self] = newValue }
    }
}

private struct BackGoesToTabs: ViewModifier {
    @Environment(\.backToTabs) private var back
    func body(content: Content) -> some View { content.onExitCommand { back.run() } }
}

extension View {
    /// Put on a tab's main page only. Pages opened on top of it keep the system's Back.
    func backGoesToTabs() -> some View { modifier(BackGoesToTabs()) }
}

/// "Close PirateTV?" — shown when you press Back on the tabs.
/// "Resume or Start Over?" as a small pop-up over whatever page you're on.
struct ResumeDialog: View {
    let ask: AppState.PendingResume
    @EnvironmentObject var app: AppState
    @FocusState private var focused: Int?

    private var runtime: Double? { ask.item.runtimeMin.map { Double($0) * 60 } }

    var body: some View {
        ZStack {
            Color.black.opacity(0.5).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 22) {
                HStack(alignment: .top, spacing: 26) {
                    RemoteImage(path: ask.item.thumb ?? ask.item.backdrop ?? ask.item.poster, width: 500)
                        .frame(width: 260, height: 146)
                        .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                        .overlay(alignment: .bottom) {
                            if let rt = runtime, rt > 0 {
                                GeometryReader { g in
                                    Capsule().fill(Color.white.opacity(0.25)).overlay(alignment: .leading) {
                                        Capsule().fill(Theme.accent).frame(width: g.size.width * min(1, ask.seconds / rt))
                                    }
                                }
                                .frame(height: 6).padding(12)
                            }
                        }
                    VStack(alignment: .leading, spacing: 8) {
                        Text(ask.item.seriesTitle ?? ask.item.displayTitle).font(Theme.display(38)).lineLimit(2)
                        if ask.item.type == "episode" {
                            Text("\(ask.item.episodeLabel ?? "") \(ask.item.displayTitle)").font(Theme.ui(24)).foregroundStyle(Theme.soft).lineLimit(1)
                        }
                        Text("You stopped at \(ResumePrompt.clock(ask.seconds))").font(Theme.ui(22)).foregroundStyle(Theme.dim)
                    }
                }
                VStack(spacing: 14) {
                    Button { app.answerResume(true) } label: {
                        Label("Resume from \(ResumePrompt.clock(ask.seconds))", systemImage: "play.fill").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DialogButtonStyle(kind: .primary))
                    .focused($focused, equals: 0)
                    Button { app.answerResume(false) } label: {
                        Label("Start Over", systemImage: "arrow.counterclockwise").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(DialogButtonStyle(kind: .primary))
                    .focused($focused, equals: 1)
                }
                .padding(.top, 6)
            }
            .padding(40)
            .frame(width: 760)
            .background(RoundedRectangle(cornerRadius: 34, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
            .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
            .focusSection()
        }
        .onAppear { focused = 0 }
        .onExitCommand { app.resumeAsk = nil }
    }
}

struct CloseAppDialog: View {
    @EnvironmentObject var app: AppState
    @FocusState private var focused: Int?

    var body: some View {
        ZStack {
            Color.black.opacity(0.45).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 18) {
                Text("Close PirateTV?").font(Theme.ui(36, .bold))
                Text("You're about to leave PirateTV and return to the Home Screen.").font(Theme.ui(24)).foregroundStyle(Theme.soft)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 20) {
                    Button { app.confirmClose = false } label: { Text("Keep Watching") }
                        .buttonStyle(DialogButtonStyle(kind: .primary))
                        .focused($focused, equals: 0)
                    Button {
                        app.confirmClose = false
                        // Goes back to the Apple TV Home Screen (PirateTV stays ready in the background).
                        UIControl().sendAction(#selector(URLSessionTask.suspend), to: UIApplication.shared, for: nil)
                    } label: { Text("Close App") }
                        .buttonStyle(DialogButtonStyle(kind: .destructive))
                        .focused($focused, equals: 1)
                }
                .padding(.top, 10)
            }
            .padding(40)
            .frame(width: 720)
            .background(RoundedRectangle(cornerRadius: 34, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
            .overlay(RoundedRectangle(cornerRadius: 34, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1.5))
            .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
            .focusSection()
        }
        .onAppear { focused = 0 }
        .onExitCommand { app.confirmClose = false }
    }
}

struct DialogButtonStyle: ButtonStyle {
    enum Kind { case primary, destructive }
    let kind: Kind
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, kind: kind) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isFocused) private var focused
        var body: some View {
            let pink = Color(red: 0.93, green: 0.27, blue: 0.47)
            configuration.label
                .font(Theme.ui(26, .semibold))
                .padding(.horizontal, 34).frame(height: 64)
                .foregroundStyle(kind == .primary ? (focused ? Color.black : .white) : .white)
                .background(Capsule().fill(kind == .primary ? (focused ? Color.white : Color.white.opacity(0.16)) : (focused ? pink : pink.opacity(0.55))))
                .scaleEffect(focused ? 1.06 : 1)
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 14, y: 6)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
