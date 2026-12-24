import SwiftUI
import AVFoundation

@main
struct PirateTVApp: App {
    @StateObject private var app = AppState()

    init() {
        let session = AVAudioSession.sharedInstance()
        try? session.setCategory(.playback, mode: .moviePlayback)
        // Lets 5.1/7.1 and Dolby Atmos reach your soundbar or receiver instead of being mixed down to stereo.
        try? session.setSupportsMultichannelContent(true)
        // Volume Boost used to be remembered for everything; it's per video now, so clear the old setting.
        UserDefaults.standard.removeObject(forKey: "audioBoost")
        // Dialogue Boost used to stay on for everything; now it's per video.
        UserDefaults.standard.removeObject(forKey: "dialogueBoost")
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
    @Published var pendingPerson: PersonRoute?   // an actor picked in the player; opened once it closes
    @Published var homeVersion = 0   // bump to make Home reload (after hiding something, etc.)
    @Published var detailDepth = 0   // details pages open; the top bar hides while one is showing
    @Published var pageDepth = 0     // Settings pages opened on top of the Settings tab
    @Published var navDepth = 0      // pages opened on top of a browse tab (counted from the navigation itself)
    @Published var barHidden = false // the tabs tuck away while you browse the rows
    @Published var popToRoot = 0
    /// Set to a tab id to jump to that tab (like Home's "Full Guide" button going to Live TV).
    @Published var goToTab: String?
    /// Profiles: who's watching, whether it's a Kids profile, and the "Who's watching?" screen.
    @Published var kids = UserDefaults.standard.bool(forKey: "profileKids")
    @Published var profileName = UserDefaults.standard.string(forKey: "profileName") ?? ""
    @Published var showProfiles = false
    /// Ambient Mode (the backdrop slideshow) is showing.
    @Published var ambient = false
    @Published var showDice = false  // the "pick something random" screen     // bump to go back to a tab's main page

    func play(_ item: MediaItem, stream: StreamOption? = nil, queue: [MediaItem] = []) {
        // Started before? Ask "Resume or Start Over?" in a pop-up right here, before the player opens.
        guard (prefs.resumeMode ?? "ask") == "ask", !item.isLive, item.type != "trailer", item.source != "music" else {
            playing = PlayRequest(item: item, stream: stream, queue: queue)
            return
        }
        Task {
            let saved = await PlayerModel.savedPosition(item)
            if saved > 30 { resumeAsk = PendingResume(item: item, stream: stream, queue: queue, seconds: saved) }
            else { playing = PlayRequest(item: item, stream: stream, queue: queue, startAt: 0) }
        }
    }

    /// The "Resume or Start Over?" pop-up that's showing.
    struct PendingResume { let item: MediaItem; let stream: StreamOption?; let queue: [MediaItem]; let seconds: Double }
    @Published var resumeAsk: PendingResume?

    func answerResume(_ resume: Bool) {
        guard let r = resumeAsk else { return }
        resumeAsk = nil
        playing = PlayRequest(item: r.item, stream: r.stream, queue: r.queue, startAt: resume ? r.seconds : 0)
    }

    func show(_ message: String, seconds: Double = 3) {
        toast = message
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000))
            if toast == message { toast = nil }
        }
    }

    /// Checks every 20 seconds for recordings that just started, and pops up a short note
    /// (handy when you're watching something else when a scheduled recording begins).
    private var recordingWatch: Task<Void, Never>?
    private var knownRecordings: Set<String>?
    func watchRecordings() {
        guard recordingWatch == nil else { return }
        struct Active: Codable { var id: String; var title: String?; var channelName: String? }
        recordingWatch = Task { @MainActor [weak self] in
            while !Task.isCancelled {
                if let list = try? await API.shared.get("/api/recordings/active", as: [Active].self), let self {
                    let ids = Set(list.map(\.id))
                    if let known = self.knownRecordings {
                        for r in list where !known.contains(r.id) {
                            self.show("● Recording started: \(r.title ?? "Show")\(r.channelName.map { " on \($0)" } ?? "")", seconds: 6)
                            self.homeVersion += 1
                        }
                    }
                    self.knownRecordings = ids
                }
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
    }

    /// A live preview growing into full screen: the player and where on screen it starts.
    @Published var zoom: (player: AVPlayer, from: CGRect)?
    @Published var zoomFull = false

    @Published var pendingItem: MediaItem?
    @Published var confirmClose = false          // "Close PirateTV?" after Back on the tabs       // opened from the home screen's top row

    /// Shares the server address with the Top Shelf (the home screen's top row).
    static func shareConfig() {
        guard let shared = UserDefaults(suiteName: "group.studio.pixlpirate.piratetv") else { return }
        shared.set(UserDefaults.standard.string(forKey: "serverURL") ?? "", forKey: "serverURL")
        shared.set(UserDefaults.standard.string(forKey: "accessKey") ?? "", forKey: "accessKey")
    }

    /// piratetv://item/<type>/<id> opens a title; piratetv://play/<type>/<id> plays it.
    func handle(_ url: URL) {
        guard url.scheme == "piratetv" else { return }
        let parts = url.pathComponents.filter { $0 != "/" }
        guard parts.count >= 2 else { return }
        let item = MediaItem(id: parts[1], source: "jellyfin", type: parts[0])
        if url.host == "play" { play(item) } else { pendingItem = item }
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
    var party: String? = nil   // joining a Watch Party: follow that party's host
    var startAt: Double? = nil // already picked in the Resume / Start Over pop-up
}

/// Colors and text sizes, tuned to look like Netflix on Apple TV: a charcoal background
/// (not pure black), off-white text, and smaller, lighter type than tvOS's defaults.
enum Theme {
    // The icon's colors: a deep pirate purple with glowing teal.
    static let bg = Color(red: 0.027, green: 0.031, blue: 0.051)          // Tide: near-black #07080D
    static let card = Color(red: 0.086, green: 0.094, blue: 0.13)          // #161821 soft dark card
    static let accent = Color(red: 0.5, green: 0.91, blue: 0.89)          // #7FE9E4 soft teal
    static let purple = Color(red: 0.42, green: 0.36, blue: 0.62)
    static let deepPurple = Color(red: 0.1, green: 0.09, blue: 0.17)
    static let live = Color(red: 0.9, green: 0.28, blue: 0.3)
    // Panels on the Live TV and DVR pages (dark cards with thin outlines).
    static let panel = Color(red: 0.067, green: 0.078, blue: 0.11)      // #11141C
    static let panelLine = Color(red: 0.11, green: 0.13, blue: 0.19)    // #1C2130
    static let panelRing = Color(red: 0.15, green: 0.17, blue: 0.24)    // #262C3D
    static let chip = Color(red: 0.08, green: 0.094, blue: 0.13)        // #141821
    static let cellNow = Color(red: 0.1, green: 0.12, blue: 0.17)       // #1A1F2C
    static let violet = Color(red: 0.65, green: 0.55, blue: 0.98)       // #A78BFA
    static let violetDeep = Color(red: 0.18, green: 0.12, blue: 0.37)   // #2E1F5E
    static let recRed = Color(red: 0.9, green: 0.28, blue: 0.3)         // #E5484D
    static let muted = Color(red: 0.54, green: 0.57, blue: 0.65)        // #8A91A6
    static let page = Color(red: 0.027, green: 0.031, blue: 0.051)      // same as bg (Tide)
    static let soft2 = Color(red: 0.65, green: 0.67, blue: 0.74)        // #A5ABBD
    static let paper = Color(red: 0.91, green: 0.92, blue: 0.94)        // #E8EAF0

    /// The mockup's fonts: Inter for everything, Space Grotesk for big titles.
    static func ui(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font {
        let name: String
        switch weight {
        case .bold, .heavy, .black: name = "Inter-Bold"
        case .semibold: name = "Inter-SemiBold"
        case .medium: name = "Inter-Medium"
        default: name = "Inter-Regular"
        }
        return Font.custom(name, fixedSize: size)
    }
    static func display(_ size: CGFloat) -> Font { Font.custom("SpaceGrotesk-Bold", fixedSize: size) }

    /// Netflix's red, for how-far-you-got bars.
    static let progress = Color(red: 0.9, green: 0.04, blue: 0.08)
    static let text = Color(red: 0.93, green: 0.945, blue: 0.965)     // #EEF1F6
    static let soft = Color(red: 0.667, green: 0.698, blue: 0.75)    // #AAB2BF
    static let dim = Color(red: 0.54, green: 0.576, blue: 0.64)      // #8A93A3
    static let score = Color(red: 0.27, green: 0.8, blue: 0.45)
    static let highlight = Color(red: 0.5, green: 0.91, blue: 0.89)  // teal focus glow on people, links

    static let pageTitle = Font.custom("SpaceGrotesk-Bold", fixedSize: 44)
    static let rowTitle = Font.custom("SpaceGrotesk-Bold", fixedSize: 30)
    static let body = Font.custom("Inter-Regular", fixedSize: 25)
    static let meta = Font.custom("Inter-Medium", fixedSize: 23)
    static let small = Font.custom("Inter-Medium", fixedSize: 20)
}
