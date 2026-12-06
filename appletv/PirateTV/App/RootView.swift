import SwiftUI

struct RootView: View {
    @EnvironmentObject var app: AppState
    @AppStorage("serverURL") private var serverURL = ""
    @State private var tab = "home"
    @FocusState private var focusedTab: String?

    var body: some View {
        Group {
            if serverURL.isEmpty {
                ConnectView()
            } else {
                // Netflix-style: tabs across the top, small logo on the left, settings on the right.
                ZStack(alignment: .top) {
                    content
                        .padding(.top, tab == "home" || app.detailDepth > 0 ? 0 : TopBar.height)
                        .id(tab)
                        // Back on a tab's main page goes up to the top bar. Pressing Back again
                        // from the top bar closes the app, like Netflix.
                        .onExitCommand(perform: app.pageDepth == 0 ? { focusedTab = tab } : nil)
                    if app.detailDepth == 0 {
                        TopBar(tab: $tab, focus: $focusedTab)
                            .transition(.opacity)
                    }
                }
                .animation(.easeInOut(duration: 0.2), value: app.detailDepth)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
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
        .task { await app.loadPrefs() }
    }
}

extension RootView {
    @ViewBuilder var content: some View {
        switch tab {
        case "search": BrowseStack { SearchView() }
        case "live": BrowseStack { GuideView() }
        case "movies": BrowseStack { LibraryView(kind: "movies", title: "Movies") }
        case "shows": BrowseStack { LibraryView(kind: "shows", title: "Shows") }
        case "music": BrowseStack { LibraryView(kind: "music", title: "Music") }
        case "dvr": BrowseStack { DVRView() }
        case "settings": NavigationStack { SettingsView() }
        default: BrowseStack { HomeView() }
        }
    }
}

/// The bar across the top: logo on the left, tabs in the middle, settings on the right.
struct TopBar: View {
    static let height: CGFloat = 150
    @Binding var tab: String
    var focus: FocusState<String?>.Binding
    private let tabs: [(id: String, title: String)] = [("home", "Home"), ("live", "Live TV"), ("movies", "Movies"), ("shows", "Shows"), ("music", "Music"), ("dvr", "DVR")]

    var body: some View {
        HStack(spacing: 0) {
            Spacer()
            HStack(spacing: 10) {
                Button { tab = "search" } label: { Image(systemName: "magnifyingglass").font(.system(size: 30, weight: .semibold)) }
                    .buttonStyle(TopTabStyle(selected: tab == "search"))
                    .focused(focus, equals: "search")
                    .accessibilityLabel("Search")
                ForEach(tabs, id: \.id) { t in
                    Button(t.title) { tab = t.id }
                        .buttonStyle(TopTabStyle(selected: tab == t.id))
                        .focused(focus, equals: t.id)
                }
            }
            Spacer()
            Button { tab = "settings" } label: { Image(systemName: "gearshape.fill").font(.system(size: 30, weight: .semibold)) }
                .buttonStyle(TopTabStyle(selected: tab == "settings"))
                .focused(focus, equals: "settings")
                .accessibilityLabel("Settings")
        }
        .padding(.horizontal, 80)
        .padding(.top, 40)
        .frame(height: TopBar.height, alignment: .top)
        .frame(maxWidth: .infinity)
        .background(
            LinearGradient(colors: [Theme.bg.opacity(0.95), Theme.bg.opacity(0.6), .clear], startPoint: .top, endPoint: .bottom)
                .ignoresSafeArea()
        )
        .focusSection()
    }
}

/// A tab in the top bar: plain text, a soft pill when it's the open tab, white when highlighted.
struct TopTabStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, selected: selected) }

    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .font(.system(size: 29, weight: .semibold))
                .foregroundStyle(focused ? Color.black : (selected ? Color.white : Color.white.opacity(0.65)))
                .padding(.horizontal, 26)
                .padding(.vertical, 12)
                .background(Capsule().fill(focused ? Color.white : (selected ? Color.white.opacity(0.16) : Color.clear)))
                .scaleEffect(focused ? 1.06 : 1)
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
