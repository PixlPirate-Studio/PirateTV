import SwiftUI

struct SettingsView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("serverURL") private var serverURL = ""
    @AppStorage("accessKey") private var accessKey = ""

    private let languages = [("eng", "English"), ("spa", "Spanish"), ("fre", "French"), ("ger", "German"), ("ita", "Italian"), ("por", "Portuguese"), ("jpn", "Japanese")]

    var body: some View {
        Form {
            Section("Playback") {
                Toggle("Skip intros automatically", isOn: pref(\.autoSkipIntro, false))
                Toggle("Skip credits automatically", isOn: pref(\.autoSkipCredits, false))
                Toggle("Play next episode automatically", isOn: pref(\.autoPlayNext, true))
                Toggle("Play trailers in the banner", isOn: pref(\.autoPlayTrailers, true))
                Picker("Subtitle language", selection: Binding(get: { app.prefs.subtitleLanguage ?? "eng" }, set: { app.prefs.subtitleLanguage = $0; Task { await app.savePrefs() } })) {
                    ForEach(languages, id: \.0) { code, name in Text(name).tag(code) }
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
                Text("Hidden live channels are under Live TV › Hidden Channels. Provider, Jellyfin, Radarr, Sonarr and add-on settings are on the server's web page: \(serverURL)")
                    .font(.caption).foregroundStyle(Theme.dim)
            }
        }
        .navigationTitle("Settings")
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
            Section {
                NavigationLink("Add a Library…") { AddLibraryView { Task { await load() } } }
            }
            if let error { Text(error).foregroundStyle(Theme.live) }
        }
        .navigationTitle("Libraries")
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

struct AddLibraryView: View {
    var onAdded: () -> Void
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var type = "movies"
    @State private var folder = ""
    @State private var folders: [FolderEntry] = []
    @State private var saving = false

    var body: some View {
        Form {
            Section("Library") {
                TextField("Name (like Kids Movies)", text: $name)
                Picker("Type", selection: $type) {
                    Text("Movies").tag("movies")
                    Text("Shows").tag("shows")
                    Text("Music").tag("music")
                    Text("Home Videos").tag("homevideos")
                    Text("Mixed").tag("mixed")
                }
            }
            Section("Folder on your server: \(folder.isEmpty ? "pick one below" : folder)") {
                if !folder.isEmpty {
                    Button { Task { await browse(parent(of: folder)) } } label: { Label("Up a level", systemImage: "arrow.up") }
                }
                ForEach(folders) { f in
                    Button { Task { await browse(f.path) } } label: { Label(f.name, systemImage: "folder") }
                }
            }
            Section {
                Button(saving ? "Adding…" : "Add Library") { Task { await save() } }
                    .disabled(name.isEmpty || folder.isEmpty || saving)
            }
        }
        .navigationTitle("Add a Library")
        .task { await browse("") }
    }

    private func parent(of p: String) -> String {
        let trimmed = p.hasSuffix("/") ? String(p.dropLast()) : p
        guard let i = trimmed.lastIndex(of: "/"), i != trimmed.startIndex else { return "" }
        return String(trimmed[..<i])
    }

    func browse(_ path: String) async {
        folder = path
        folders = (try? await API.shared.get("/api/browse?path=" + (path.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? path))) ?? []
    }

    func save() async {
        saving = true
        defer { saving = false }
        do {
            try await API.shared.send("/api/libraries", ["name": name, "type": type, "path": folder])
            app.show("\(name) added — Jellyfin is scanning it")
            onAdded()
            dismiss()
        } catch { app.show(error.localizedDescription) }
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
        .task {
            while !Task.isCancelled {
                list = (try? await API.shared.get("/api/downloads")) ?? []
                try? await Task.sleep(nanoseconds: 5_000_000_000)
            }
        }
    }
}
