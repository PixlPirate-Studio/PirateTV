import SwiftUI
import AVFoundation

@main
struct PirateTVApp: App {
    @StateObject private var app = AppState()

    init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .moviePlayback)
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(app)
                .preferredColorScheme(.dark)
                .tint(Theme.accent)
        }
    }
}

/// App-wide things: what's playing, toasts, and playback preferences from the server.
@MainActor
final class AppState: ObservableObject {
    @Published var playing: PlayRequest?
    @Published var toast: String?
    @Published var prefs = PlaybackPrefs(autoSkipIntro: false, autoSkipCredits: false, autoPlayNext: true, autoPlayTrailers: true, subtitleLanguage: "eng")
    @Published var homeVersion = 0   // bump to make Home reload (after hiding something, etc.)
    @Published var detailDepth = 0   // details pages open; the top bar hides while one is showing
    @Published var pageDepth = 0     // any page opened on top of a tab; Back goes back a page first

    func play(_ item: MediaItem, stream: StreamOption? = nil, queue: [MediaItem] = []) {
        playing = PlayRequest(item: item, stream: stream, queue: queue)
    }

    func show(_ message: String) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            if toast == message { toast = nil }
        }
    }

    func loadPrefs() async {
        if let s: ServerSettings = try? await API.shared.get("/api/settings"), let p = s.playback {
            prefs = p
        }
    }

    func savePrefs() async {
        _ = try? await API.shared.put("/api/settings", ["playback": prefs], as: ServerSettings.self)
    }
}

struct PlayRequest: Identifiable {
    let id = UUID()
    let item: MediaItem
    let stream: StreamOption?
    let queue: [MediaItem]
}

enum Theme {
    static let bg = Color(red: 0.03, green: 0.035, blue: 0.05)
    static let card = Color(red: 0.08, green: 0.09, blue: 0.12)
    static let accent = Color(red: 0.65, green: 0.55, blue: 0.98)
    static let live = Color(red: 0.9, green: 0.28, blue: 0.3)
    static let dim = Color.white.opacity(0.62)
}
