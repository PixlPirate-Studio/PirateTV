import SwiftUI

// Settings, laid out like a polished Apple TV app: a large icon and description on the left for
// whichever row you're on, and grouped rows on the right showing each setting's current value.

// MARK: - Building blocks

/// What a row shows on the left while you're on it.
struct SettingInfo: Equatable {
    var icon: String
    var color: Color
    var title: String
    var detail: String
}

/// The two-column page every Settings screen uses.
struct SettingsPage<Rows: View>: View {
    let title: String
    let info: SettingInfo
    @ViewBuilder var rows: () -> Rows

    var body: some View {
        HStack(alignment: .top, spacing: 70) {
            VStack(alignment: .leading, spacing: 30) {
                Text(title).font(Theme.ui(46, .bold))
                VStack(alignment: .leading, spacing: 22) {
                    ZStack {
                        RoundedRectangle(cornerRadius: 40, style: .continuous)
                            .fill(LinearGradient(colors: [info.color.opacity(0.95), info.color.opacity(0.55)], startPoint: .topLeading, endPoint: .bottomTrailing))
                            .overlay(RoundedRectangle(cornerRadius: 40, style: .continuous).strokeBorder(Color.white.opacity(0.18), lineWidth: 1))
                            .shadow(color: info.color.opacity(0.35), radius: 30, y: 12)
                        Image(systemName: info.icon).font(.system(size: 88, weight: .medium)).foregroundStyle(.white)
                    }
                    .frame(width: 240, height: 240)
                    Text(info.title).font(Theme.ui(32, .semibold))
                    Text(info.detail).font(Theme.ui(23)).foregroundStyle(Theme.soft).lineSpacing(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                .frame(width: 440, alignment: .leading)
                .animation(.easeInOut(duration: 0.2), value: info)
                Spacer()
            }
            .frame(width: 460, alignment: .leading)
            .padding(.top, 20)

            ScrollView {
                VStack(alignment: .leading, spacing: 14) { rows() }
                    .padding(.vertical, 30).padding(.horizontal, 20)
            }
            .scrollClipDisabled()
            .frame(maxWidth: 1080)
        }
        .padding(.leading, 110).padding(.trailing, 90).padding(.top, 40)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .background(Theme.bg.ignoresSafeArea())
        .ignoresSafeArea(edges: .horizontal)
        .toolbar(.hidden, for: .navigationBar)
    }
}

struct SettingsHeader: View {
    let text: String
    var body: some View {
        Text(text.uppercased()).font(Theme.ui(20, .bold)).tracking(1.5).foregroundStyle(Theme.dim)
            .padding(.leading, 22).padding(.top, 22).padding(.bottom, 2)
    }
}

/// A row: name on the left, current value and › on the right. White when you're on it.
struct SettingsRowStyle: ButtonStyle {
    var destructive = false
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, destructive: destructive) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let destructive: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(Theme.ui(26, .medium))
                .foregroundStyle(focused ? Color.black : destructive ? Color(red: 1, green: 0.5, blue: 0.5) : Theme.text)
                .padding(.horizontal, 26).padding(.vertical, 12)
                .frame(minHeight: 70)
                .frame(maxWidth: .infinity)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(focused ? Color.white : Color.white.opacity(0.06)))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Color.white.opacity(focused ? 0 : 0.06), lineWidth: 1))
                .scaleEffect(focused ? 1.02 : (configuration.isPressed ? 0.99 : 1))
                .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 8)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct RowLabel: View {
    let title: String
    var value: String? = nil
    var chevron = true
    var checked = false
    var body: some View {
        HStack(spacing: 14) {
            if checked { Image(systemName: "checkmark").font(.system(size: 22, weight: .bold)) }
            Text(title).lineLimit(1)
            Spacer(minLength: 20)
            if let value { Text(value).font(Theme.ui(23)).opacity(0.7).lineLimit(1) }
            if chevron { Image(systemName: "chevron.right").font(.system(size: 20, weight: .semibold)).opacity(0.6) }
        }
    }
}

/// One choice out of several, on its own page (like Subtitle language).
struct ChoicePage<V: Hashable>: View {
    let title: String
    let info: SettingInfo
    let options: [(V, String)]
    let selected: V
    let pick: (V) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        SettingsPage(title: title, info: info) {
            ForEach(options, id: \.0) { value, label in
                Button { pick(value); dismiss() } label: { RowLabel(title: label, chevron: false, checked: value == selected) }
                    .buttonStyle(SettingsRowStyle())
            }
        }
    }
}

// MARK: - Settings

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("ambientMode") private var ambientMode = true
    @AppStorage("ambientAfter") private var ambientAfter = 60
    @AppStorage("accessKey") private var accessKey = ""
    @AppStorage("nightMode") private var nightMode = false
    @AppStorage("backgroundMusic") private var backgroundMusic = true
    @AppStorage("evenMusicVolume") private var evenMusicVolume = true
    @AppStorage("stillWatching") private var stillWatching = true
    @AppStorage("useVLC") private var useVLC = true
    @FocusState private var focus: String?

    @State private var genres: [String] = []
    @State private var trakt: TraktStatus?

    struct TraktStatus: Codable { var connected: Bool; var user: String? }

    private let languages = [("eng", "English"), ("spa", "Spanish"), ("fre", "French"), ("ger", "German"), ("ita", "Italian"), ("por", "Portuguese"), ("jpn", "Japanese"), ("kor", "Korean"), ("chi", "Chinese")]
    private let resumeModes = [("ask", "Ask: Resume or Start Over"), ("resume", "Always Resume"), ("startOver", "Always Start Over")]
    private let bannerSources = [("mix", "Movies & Shows"), ("movies", "Movies Only"), ("shows", "Shows Only"), ("mylist", "My List"), ("new", "Newly Added"), ("genre", "One Genre")]
    private let bannerTimes = [(6, "6 seconds"), (9, "9 seconds"), (15, "15 seconds"), (30, "30 seconds"), (0, "Only When I Skip")]

    // Left-side descriptions for each row.
    private var infos: [String: SettingInfo] {
        let blue = Color(red: 0.25, green: 0.5, blue: 1), purple = Color(red: 0.55, green: 0.38, blue: 0.95), green = Color(red: 0.2, green: 0.7, blue: 0.45)
        let orange = Color(red: 0.95, green: 0.55, blue: 0.2), red = Color(red: 0.9, green: 0.25, blue: 0.3), gray = Color(white: 0.45), teal = Color(red: 0.15, green: 0.65, blue: 0.75)
        return [
            "server": .init(icon: "server.rack", color: gray, title: "Server", detail: "PirateTV connects to your server at \(serverURL). Live TV, Jellyfin, add-ons, prerolls and smart-home settings are on the server's web page at that address."),
            "key": .init(icon: "key.fill", color: gray, title: "Access Key", detail: accessKey.isEmpty ? "No access key is set. You can add one on the server's web page if you open PirateTV to the internet." : "An access key is set, so only this Apple TV and your web page can use the server."),
            "trakt": .init(icon: "checkmark.seal.fill", color: red, title: "Trakt", detail: trakt?.connected == true ? "Connected\(trakt?.user.map { " as \($0)" } ?? ""). What you watch is added to your Trakt history, and your Watchlist shows on Home." : "Not connected. Connect it on the server's web page (Settings › Trakt) to keep a history of what you watch and see your Trakt Watchlist on Home."),
            "intro": .init(icon: "forward.fill", color: purple, title: "Skip Intros", detail: "Jumps past opening credits by itself. When it's off, a Skip Intro button appears instead."),
            "vlc": .init(icon: "play.rectangle.on.rectangle.fill", color: purple, title: "VLC Player", detail: "For videos the Apple TV's own player can't play as they are (HEVC live channels, MKV files, DTS or TrueHD sound), PirateTV uses VLC's player instead of having your server convert them. They start faster and keep full quality. Live channels played this way can't be rewound."),
            "still": .init(icon: "person.fill.questionmark", color: purple, title: "Are You Still Watching?", detail: "After three episodes in a row with no button pressed, asks before starting the next one, so a show doesn't play all night."),
            "credits": .init(icon: "forward.end.fill", color: purple, title: "Skip Credits", detail: "Skips the end credits when there's nothing after them."),
            "next": .init(icon: "play.square.stack.fill", color: purple, title: "Play Next Episode", detail: "Starts the next episode when one ends."),
            "resume": .init(icon: "clock.arrow.circlepath", color: blue, title: "Resume", detail: "What happens when you go back to something you didn't finish."),
            "subs": .init(icon: "captions.bubble.fill", color: blue, title: "Subtitle Language", detail: "The only language shown in the Subtitles menu: regular, forced (just the foreign-language parts) and SDH."),
            "night": .init(icon: "moon.fill", color: blue, title: "Night Mode", detail: "Starts every video with Night Mode on: softer explosions and clearer voices. Your server prepares the sound itself, so Apple's player shows those videos like live TV (\"LIVE\" over the bar) while it does. Leave this off and turn Night Mode on just for the video you want in the player's Audio menu."),
            "bgmusic": .init(icon: "music.note", color: blue, title: "Music in the Background", detail: "Keeps your music playing when you go back to the Apple TV Home Screen or open another app. Videos always pause."),
            "banner": .init(icon: "rectangle.on.rectangle", color: orange, title: "Home Banner", detail: "What the big banner at the top of Home rotates through."),
            "bannerGenre": .init(icon: "theatermasks.fill", color: orange, title: "Banner Genre", detail: "The genre the banner shows."),
            "bannerTime": .init(icon: "timer", color: orange, title: "Change Every", detail: "How long each title stays in the banner. Use ‹ › on the banner to skip."),
            "ambient": .init(icon: "photo.on.rectangle.angled", color: teal, title: "Ambient Mode", detail: "When nobody's touched the remote for a while on Home, big pictures from your library fade in one after another, with the time. Any press goes back."),
            "ambientAfter": .init(icon: "timer", color: teal, title: "Start Ambient Mode After", detail: "How long Home sits untouched before the slideshow starts."),
            "phone": .init(icon: "qrcode", color: teal, title: "Set Up on Your Phone", detail: "Shows a code to scan with your phone's camera. It opens your server's page, so you can type playlists, logins and add-on links on your phone instead of with the remote."),
            "trailers": .init(icon: "film.fill", color: orange, title: "Trailers in the Banner", detail: "Plays a title's trailer in the banner after a few seconds."),
            "addons": .init(icon: "puzzlepiece.extension.fill", color: orange, title: "Add-on Titles", detail: "Lets titles from your Stremio add-ons appear in the banner too."),
            "libraries": .init(icon: "books.vertical.fill", color: green, title: "Libraries", detail: "Choose which Jellyfin libraries appear in PirateTV."),
            "hidden": .init(icon: "eye.slash.fill", color: green, title: "Hidden Titles", detail: "Titles you've hidden. Choose one to bring it back."),
            "downloads": .init(icon: "arrow.down.circle.fill", color: green, title: "Coming to Your Server", detail: "What Radarr, Sonarr and qBittorrent are downloading right now."),
            "refresh": .init(icon: "arrow.clockwise", color: green, title: "Refresh Libraries", detail: "Asks Jellyfin to look for new and changed files in all your libraries."),
            "about": .init(icon: "info.circle.fill", color: teal, title: "PirateTV", detail: "Version \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "?"). Updates arrive through atvloadly."),
            "change": .init(icon: "arrow.left.arrow.right", color: red, title: "Change Server", detail: "Disconnects from this server so you can type in a different address."),
        ]
    }

    private var current: SettingInfo { infos[focus ?? "server"] ?? infos["server"]! }

    var body: some View {
        SettingsPage(title: "Settings", info: current) {
            SettingsHeader(text: "Account & Server")
            row("server", "Server", value: shortServer) { EmptyView() }
            row("key", "Access Key", value: accessKey.isEmpty ? "None" : "Set") { EmptyView() }
            row("trakt", "Trakt", value: trakt.map { $0.connected ? ($0.user ?? "Connected") : "Not connected" } ?? "…") { EmptyView() }

            SettingsHeader(text: "Playback")
            toggle("intro", "Skip Intros Automatically", pref(\.autoSkipIntro, false))
            toggle("credits", "Skip Credits Automatically", pref(\.autoSkipCredits, false))
            toggle("next", "Play Next Episode Automatically", pref(\.autoPlayNext, true))
            toggle("still", "Ask \"Are You Still Watching?\"", $stillWatching)
            toggle("vlc", "Use VLC Player When Needed", $useVLC)
            choice("resume", "Resume", options: resumeModes, selected: app.prefs.resumeMode ?? "ask") { app.prefs.resumeMode = $0; save() }
            choice("subs", "Subtitle Language", options: languages, selected: app.prefs.subtitleLanguage ?? "eng") { app.prefs.subtitleLanguage = $0; save() }
            toggle("night", "Night Mode", $nightMode)
            toggle("bgmusic", "Keep Music Playing in the Background", $backgroundMusic)
            toggle("evenvol", "Even Out Music Volume", $evenMusicVolume)

            SettingsHeader(text: "Home")
            choice("banner", "Banner Shows", options: bannerSources, selected: app.prefs.bannerSource ?? "mix") { app.prefs.bannerSource = $0; save(home: true) }
            if app.prefs.bannerSource == "genre" {
                choice("bannerGenre", "Banner Genre", options: genres.map { ($0, $0) }, selected: app.prefs.bannerGenre ?? "") { app.prefs.bannerGenre = $0; save(home: true) }
            }
            choice("bannerTime", "Change Every", options: bannerTimes, selected: app.prefs.bannerSeconds ?? 9) { app.prefs.bannerSeconds = $0; save(home: true) }
            toggle("trailers", "Trailers in the Banner", pref(\.autoPlayTrailers, true))
            toggle("ambient", "Ambient Mode", $ambientMode)
            if ambientMode {
                choice("ambientAfter", "Start Ambient Mode After", options: [(60, "1 minute"), (180, "3 minutes"), (300, "5 minutes"), (600, "10 minutes")], selected: ambientAfter) { ambientAfter = $0 }
            }
            toggle("addons", "Include Add-on Titles", Binding(get: { app.prefs.bannerAddons ?? false }, set: { app.prefs.bannerAddons = $0; save(home: true) }))

            SettingsHeader(text: "Privacy")
            row("vault", "Locked Page", value: VaultLock.kind == "pin" ? "PIN" : VaultLock.kind == "combo" ? "Combo" : "Off") { VaultSettingsView() }

            SettingsHeader(text: "Rows on Each Page")
            row("rows-home", "Home") { RowsView(page: "home", title: "Home") }
            row("rows-movies", "Movies") { RowsView(page: "movies", title: "Movies") }
            row("rows-shows", "TV Shows") { RowsView(page: "shows", title: "TV Shows") }

            SettingsHeader(text: "Library")
            row("libraries", "Libraries") { LibrariesView() }
            row("hidden", "Hidden Titles") { HiddenView() }
            row("downloads", "Coming to Your Server") { DownloadsView() }
            Button {
                Task {
                    do { try await API.shared.send("/api/libraries/refresh"); app.show("Jellyfin is scanning your libraries") }
                    catch { app.show(error.localizedDescription) }
                }
            } label: { RowLabel(title: "Refresh All Libraries", chevron: false) }
                .buttonStyle(SettingsRowStyle()).focused($focus, equals: "refresh")

            SettingsHeader(text: "About")
            row("phone", "Set Up on Your Phone") { PhoneSetupView(url: serverURL) }
            row("about", "Version", value: Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String) { EmptyView() }
            Button(role: .destructive) { serverURL = "" } label: { RowLabel(title: "Change Server", chevron: false) }
                .buttonStyle(SettingsRowStyle(destructive: true)).focused($focus, equals: "change")
        }
        .task {
            genres = (try? await API.shared.get("/api/genres/all")) ?? []
            trakt = try? await API.shared.get("/api/trakt/status")
        }
    }

    private var shortServer: String {
        serverURL.replacingOccurrences(of: "http://", with: "").replacingOccurrences(of: "https://", with: "")
    }

    // A row that opens another page (or, with EmptyView, just shows its value).
    @ViewBuilder
    private func row<D: View>(_ id: String, _ title: String, value: String? = nil, @ViewBuilder destination: @escaping () -> D) -> some View {
        if D.self == EmptyView.self {
            Button {} label: { RowLabel(title: title, value: value, chevron: false) }
                .buttonStyle(SettingsRowStyle()).focused($focus, equals: id)
        } else {
            NavigationLink { destination() } label: { RowLabel(title: title, value: value) }
                .buttonStyle(SettingsRowStyle()).focused($focus, equals: id)
        }
    }

    private func toggle(_ id: String, _ title: String, _ binding: Binding<Bool>) -> some View {
        Button { binding.wrappedValue.toggle() } label: { RowLabel(title: title, value: binding.wrappedValue ? "On" : "Off", chevron: false) }
            .buttonStyle(SettingsRowStyle()).focused($focus, equals: id)
    }

    private func choice<V: Hashable>(_ id: String, _ title: String, options: [(V, String)], selected: V, pick: @escaping (V) -> Void) -> some View {
        let label = options.first { $0.0 == selected }?.1 ?? "Choose"
        let info = infos[id] ?? current
        return NavigationLink {
            ChoicePage(title: title, info: info, options: options, selected: selected, pick: pick)
        } label: { RowLabel(title: title, value: label) }
            .buttonStyle(SettingsRowStyle()).focused($focus, equals: id)
    }

    private func save(home: Bool = false) {
        Task {
            await app.savePrefs()
            if home { app.homeVersion += 1 } // reload Home with the new banner
        }
    }

    private func pref(_ key: WritableKeyPath<PlaybackPrefs, Bool?>, _ fallback: Bool) -> Binding<Bool> {
        Binding(
            get: { app.prefs[keyPath: key] ?? fallback },
            set: { app.prefs[keyPath: key] = $0; Task { await app.savePrefs() } }
        )
    }
}

// MARK: - Libraries

/// Show or hide whole Jellyfin libraries in PirateTV, or refresh one.
struct LibrariesView: View {
    @EnvironmentObject var app: AppState
    @State private var libraries: [Library] = []
    @State private var error: String?

    var body: some View {
        SettingsPage(title: "Libraries", info: .init(icon: "books.vertical.fill", color: Color(red: 0.2, green: 0.7, blue: 0.45), title: "Libraries",
                                                     detail: "Turn a library off to keep it out of PirateTV everywhere. Hold on a library to refresh just that one.")) {
            if let error { Text(error).foregroundStyle(Theme.live) }
            ForEach(libraries) { lib in
                Button { Task { await setHidden(lib, !lib.hidden) } } label: {
                    RowLabel(title: lib.name, value: lib.hidden ? "Hidden" : "Shown", chevron: false)
                }
                .buttonStyle(SettingsRowStyle())
                .onLongPressGesture(minimumDuration: 0.5) {
                    Task { try? await API.shared.send("/api/libraries/refresh", ["id": lib.id]); app.show("Refreshing \(lib.name)") }
                }
            }
        }
        .task { await load() }
    }

    func load() async {
        do { libraries = try await API.shared.get("/api/libraries"); error = nil }
        catch { self.error = error.localizedDescription }
    }

    func setHidden(_ lib: Library, _ hidden: Bool) async {
        try? await API.shared.send("/api/libraries/\(lib.id)/hidden", ["on": hidden])
        if let i = libraries.firstIndex(of: lib) { libraries[i].hidden = hidden }
        app.homeVersion += 1
    }
}

// MARK: - Hidden titles

struct HiddenView: View {
    @EnvironmentObject var app: AppState
    @State private var hidden: [HiddenEntry]?

    var body: some View {
        SettingsPage(title: "Hidden Titles", info: .init(icon: "eye.slash.fill", color: Color(red: 0.2, green: 0.7, blue: 0.45), title: "Hidden Titles",
                                                         detail: "Choose a title to show it again. To hide something, hold the clickpad on it and choose Hide from PirateTV.")) {
            if let hidden {
                if hidden.isEmpty {
                    Text("Nothing hidden.").font(Theme.body).foregroundStyle(Theme.dim).padding(.leading, 22)
                }
                ForEach(hidden) { h in
                    Button {
                        Task {
                            try? await API.shared.send("/api/hide", ["id": AnyCodable(h.id), "on": AnyCodable(false)])
                            self.hidden?.removeAll { $0.id == h.id }
                            app.homeVersion += 1
                            app.show("\(h.title ?? "Title") is back")
                        }
                    } label: { RowLabel(title: h.title ?? h.id, value: "Show Again", chevron: false) }
                        .buttonStyle(SettingsRowStyle())
                }
            } else {
                ProgressView()
            }
        }
        .task { hidden = (try? await API.shared.get("/api/hidden")) ?? [] }
    }
}

// MARK: - Rows

/// Turn rows on a page on or off: "Because You Watched", "Top 10", genre rows like Romance or Sci-Fi, add-on rows…
struct RowsView: View {
    let page: String
    let title: String
    struct Option: Codable, Identifiable { var id: String; var title: String; var subtitle: String?; var kind: String; var hidden: Bool }
    @EnvironmentObject var app: AppState
    @State private var options: [Option]?
    @State private var error: String?

    private var path: String { page == "home" ? "/api/home?options=1" : "/api/browse/\(page)?options=1" }

    var body: some View {
        SettingsPage(title: "\(title) Rows", info: .init(icon: "rectangle.grid.1x2.fill", color: Color(red: 0.42, green: 0.22, blue: 0.78), title: "\(title) Rows",
                                                       detail: "Choose a row to hide it from the \(title) page, or to bring it back. Changes show the next time the page loads.")) {
            if let options {
                let groups: [(String, [Option])] = [
                    ("Rows", options.filter { $0.kind == "row" || $0.kind == "library" }),
                    ("Genres", options.filter { $0.kind == "genre" }),
                    ("Add-ons", options.filter { $0.kind == "addon" }),
                ].filter { !$0.1.isEmpty }
                if options.contains(where: \.hidden) {
                    Button { setAll(hidden: false) } label: { RowLabel(title: "Show Every Row", chevron: false) }.buttonStyle(SettingsRowStyle())
                }
                ForEach(groups, id: \.0) { g in
                    SettingsHeader(text: g.0)
                    ForEach(g.1) { o in
                        Button { toggle(o) } label: {
                            RowLabel(title: o.subtitle.map { "\(o.title) · \($0)" } ?? o.title, value: o.hidden ? "Hidden" : "Shown", chevron: false)
                        }
                        .buttonStyle(SettingsRowStyle())
                    }
                }
            } else if let error {
                Text(error).font(Theme.body).foregroundStyle(Theme.dim).padding(.leading, 22)
            } else { ProgressView() }
        }
        .task { await load() }
    }

    private func load() async {
        do { options = try await API.shared.get(path) } catch { self.error = error.localizedDescription }
    }

    private func toggle(_ o: Option) {
        guard let i = options?.firstIndex(where: { $0.id == o.id }) else { return }
        options?[i].hidden.toggle()
        save()
    }

    private func setAll(hidden: Bool) {
        guard options != nil else { return }
        for i in options!.indices { options![i].hidden = hidden }
        save()
    }

    private func save() {
        let ids = (options ?? []).filter(\.hidden).map(\.id)
        Task {
            do {
                try await API.shared.send("/api/rows/\(page)", method: "PUT", ["hidden": AnyCodable(ids)])
                app.homeVersion += 1
            } catch { app.show(error.localizedDescription) }
        }
    }
}

// MARK: - Downloads

struct DownloadsView: View {
    struct Entry: Codable, Hashable { var source: String; var title: String?; var progress: Double?; var state: String? }
    @State private var list: [Entry]?

    var body: some View {
        SettingsPage(title: "Coming to Your Server", info: .init(icon: "arrow.down.circle.fill", color: Color(red: 0.2, green: 0.7, blue: 0.45), title: "Downloads",
                                                                  detail: "What Radarr, Sonarr and qBittorrent are getting for you. This updates every few seconds.")) {
            if let list {
                if list.isEmpty { Text("Nothing downloading right now.").font(Theme.body).foregroundStyle(Theme.dim).padding(.leading, 22) }
                ForEach(list, id: \.self) { e in
                    Button {} label: {
                        VStack(alignment: .leading, spacing: 8) {
                            RowLabel(title: e.title ?? "Download", value: "\(Int((e.progress ?? 0) * 100))%", chevron: false)
                            ProgressLine(value: e.progress ?? 0).clipShape(Capsule())
                        }
                    }
                    .buttonStyle(SettingsRowStyle())
                }
            } else { ProgressView() }
        }
        .task {
            while !Task.isCancelled {
                list = (try? await API.shared.get("/api/downloads")) ?? []
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

extension View {
    /// Kept for older pages; Back is handled by each tab's main page now.
    func countsAsPage() -> some View { self }
}
