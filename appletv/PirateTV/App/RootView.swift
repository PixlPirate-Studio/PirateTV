import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("serverURL") private var serverURL = ""
    @State private var tab = "home"

    var body: some View {
        Group {
            if serverURL.isEmpty {
                ConnectView()
            } else {
                TabView(selection: $tab) {
                    Tab("Search", systemImage: "magnifyingglass", value: "search") { BrowseStack { SearchView() } }
                    Tab("Home", systemImage: "house.fill", value: "home") { BrowseStack { HomeView() } }
                    Tab("Live TV", systemImage: "dot.radiowaves.left.and.right", value: "live") { BrowseStack { GuideView() } }
                    Tab("Movies", systemImage: "film", value: "movies") { BrowseStack { LibraryView(kind: "movies", title: "Movies") } }
                    Tab("Shows", systemImage: "tv", value: "shows") { BrowseStack { LibraryView(kind: "shows", title: "Shows") } }
                    Tab("Music", systemImage: "music.note", value: "music") { BrowseStack { LibraryView(kind: "music", title: "Music") } }
                    Tab("DVR", systemImage: "record.circle", value: "dvr") { BrowseStack { DVRView() } }
                    Tab("Settings", systemImage: "gearshape", value: "settings") { NavigationStack { SettingsView() } }
                }
                .tabViewStyle(.sidebarAdaptable)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .fullScreenCover(item: $app.playing) { req in
            PlayerScreen(request: req)
                .environmentObject(app)
        }
        .overlay(alignment: .top) {
            if let t = app.toast {
                Text(t)
                    .font(.headline)
                    .padding(.horizontal, 30).padding(.vertical, 16)
                    .background(.ultraThinMaterial, in: Capsule())
                    .padding(.top, 40)
                    .transition(.move(edge: .top).combined(with: .opacity))
            }
        }
        .animation(.easeInOut, value: app.toast)
        .task { await app.loadPrefs() }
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
            Text("Pirate").font(.system(size: 90, weight: .heavy)) + Text("TV").font(.system(size: 90, weight: .heavy)).foregroundColor(Theme.accent)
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
                .navigationDestination(for: MediaItem.self) { DetailView(item: $0) }
        }
        .environment(\.openItem, OpenItemAction { item in
            if !app.playDirectly(item) { path.append(item) }
        })
    }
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
