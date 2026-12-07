import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("accessKey") private var accessKey = ""

    @State private var genres: [String] = []
    private let languages = [("eng", "English"), ("spa", "Spanish"), ("fre", "French"), ("ger", "German"), ("ita", "Italian"), ("por", "Portuguese"), ("jpn", "Japanese")]

    var body: some View {
        Form {
            Section("Playback") {
                Toggle("Skip intros automatically", isOn: pref(\.autoSkipIntro, false))
                Toggle("Skip credits automatically", isOn: pref(\.autoSkipCredits, false))
                Toggle("Play next episode automatically", isOn: pref(\.autoPlayNext, true))
                Toggle("Play trailers in the banner", isOn: pref(\.autoPlayTrailers, true))
                Picker("When you go back to something", selection: Binding(get: { app.prefs.resumeMode ?? "ask" }, set: { app.prefs.resumeMode = $0; Task { await app.savePrefs() } })) {
                    Text("Ask: Resume or Start Over").tag("ask")
                    Text("Always resume").tag("resume")
                    Text("Always start over").tag("startOver")
                }
                Picker("Subtitle language", selection: Binding(get: { app.prefs.subtitleLanguage ?? "eng" }, set: { app.prefs.subtitleLanguage = $0; Task { await app.savePrefs() } })) {
                    ForEach(languages, id: \.0) { code, name in Text(name).tag(code) }
                }
            }
            Section("Home Banner") {
                Picker("Show", selection: Binding(get: { app.prefs.bannerSource ?? "mix" }, set: { app.prefs.bannerSource = $0; saveBanner() })) {
                    Text("Movies & Shows").tag("mix")
                    Text("Movies Only").tag("movies")
                    Text("Shows Only").tag("shows")
                    Text("My List").tag("mylist")
                    Text("Newly Added").tag("new")
                    Text("One Genre").tag("genre")
                }
                if app.prefs.bannerSource == "genre" {
                    Picker("Genre", selection: Binding(get: { app.prefs.bannerGenre ?? "" }, set: { app.prefs.bannerGenre = $0; saveBanner() })) {
                        Text("Choose…").tag("")
                        ForEach(genres, id: \.self) { Text($0).tag($0) }
                    }
                }
                Toggle("Include add-on titles", isOn: Binding(get: { app.prefs.bannerAddons ?? false }, set: { app.prefs.bannerAddons = $0; saveBanner() }))
                Picker("Change every", selection: Binding(get: { app.prefs.bannerSeconds ?? 9 }, set: { app.prefs.bannerSeconds = $0; saveBanner() })) {
                    Text("6 seconds").tag(6)
                    Text("9 seconds").tag(9)
                    Text("15 seconds").tag(15)
                    Text("30 seconds").tag(30)
                    Text("Only when I skip").tag(0)
                }
            }
            Section("Library") {
                NavigationLink("Libraries") { LibrariesView() }
                NavigationLink("Hidden Titles") { HiddenView() }
                NavigationLink("Coming to Your Server") { DownloadsView() }
                Button("Refresh All Libraries") {
                    Task {
                        do { try await API.shared.send("/api/libraries/refresh"); app.show("Jellyfin is scanning your libraries") }
                        catch { app.show(error.localizedDescription) }
                    }
                }
            }
            Section("Server") {
                LabeledContent("Address", value: serverURL)
                LabeledContent("Access key", value: accessKey.isEmpty ? "None" : "Set")
                Button("Change Server", role: .destructive) { serverURL = "" }
            }
            Section {
                Text("Hidden live channels are under Live TV › Hidden Channels. Provider, Jellyfin, OpenSubtitles, Radarr, Sonarr and add-on settings are on the server's web page: \(serverURL)")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
        }
        .navigationTitle("Settings")
        .task { genres = (try? await API.shared.get("/api/genres/all")) ?? [] }
    }

    private func saveBanner() {
        Task {
            await app.savePrefs()
            app.homeVersion += 1 // reload Home with the new banner
        }
    }

    private func pref(_ key: WritableKeyPath<PlaybackPrefs, Bool?>, _ fallback: Bool) -> Binding<Bool> {
        Binding(
            get: { app.prefs[keyPath: key] ?? fallback },
            set: { app.prefs[keyPath: key] = $0; Task { await app.savePrefs() } }
        )
    }
}

/// Show or hide whole Jellyfin libraries in PirateTV, refresh them, or add a new one.
struct LibrariesView: View {
    @EnvironmentObject var app: AppState
    @State private var libraries: [Library] = []
    @State private var error: String?

    var body: some View {
        List {
            Section {
                ForEach(libraries) { lib in
                    HStack {
                        Toggle(isOn: Binding(get: { !lib.hidden }, set: { show in Task { await setHidden(lib, !show) } })) {
                            VStack(alignment: .leading) {
                                Text(lib.name)
                                Text(lib.type.capitalized).font(.caption).foregroundStyle(Theme.dim)
                            }
                        }
                    }
                    .contextMenu {
                        Button { Task { try? await API.shared.send("/api/libraries/refresh", ["id": lib.id]); app.show("Refreshing \(lib.name)") } } label: { Label("Refresh \(lib.name)", systemImage: "arrow.clockwise") }
                    }
                }
            } header: { Text("Turn off a library to keep it out of PirateTV. Hold on one to refresh it.") }
            if let error { Text(error).foregroundStyle(Theme.live) }
        }
        .navigationTitle("Libraries")
        .countsAsPage()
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

struct HiddenView: View {
    @EnvironmentObject var app: AppState
    @State private var hidden: [HiddenEntry] = []

    var body: some View {
        List {
            if hidden.isEmpty { Text("Nothing hidden. Hold on any title and choose Hide from PirateTV.").foregroundStyle(Theme.dim) }
            ForEach(hidden) { h in
                Button {
                    Task {
                        try? await API.shared.send("/api/hide", ["id": AnyCodable(h.id), "on": AnyCodable(false)])
                        hidden.removeAll { $0.id == h.id }
                        app.homeVersion += 1
                        app.show("\(h.title ?? "Title") is back")
                    }
                } label: {
                    HStack {
                        Text(h.title ?? h.id)
                        Spacer()
                        Text("Show again").foregroundStyle(Theme.accent)
                    }
                }
            }
        }
        .navigationTitle("Hidden Titles")
        .countsAsPage()
        .task { hidden = (try? await API.shared.get("/api/hidden")) ?? [] }
    }
}

struct DownloadsView: View {
    struct Entry: Codable, Hashable { var source: String; var title: String?; var progress: Double?; var state: String? }
    @State private var list: [Entry]?

    var body: some View {
        List {
            if let list {
                if list.isEmpty { Text("Nothing downloading right now.").foregroundStyle(Theme.dim) }
                ForEach(list, id: \.self) { e in
                    VStack(alignment: .leading, spacing: 8) {
                        HStack { Text(e.title ?? "Download"); Spacer(); Text("\(Int((e.progress ?? 0) * 100))%").foregroundStyle(Theme.dim) }
                        ProgressLine(value: e.progress ?? 0)
                        Text("\(e.source) · \(e.state ?? "")").font(.caption).foregroundStyle(Theme.dim)
                    }
                }
            } else { ProgressView() }
        }
        .navigationTitle("Coming to Your Server")
        .countsAsPage()
        .task {
            while !Task.isCancelled {
                list = (try? await API.shared.get("/api/downloads")) ?? []
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}

extension View {
    /// Marks a page opened on top of a tab, so the remote's Back button returns to the previous page.
    func countsAsPage() -> some View { modifier(PageCounter()) }
}

private struct PageCounter: ViewModifier {
    @EnvironmentObject var app: AppState
    func body(content: Content) -> some View {
        content
            .onAppear { app.pageDepth += 1 }
            .onDisappear { app.pageDepth = max(0, app.pageDepth - 1) }
    }
}
