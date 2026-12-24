import SwiftUI
import TVServices
import AVKit

/// Full-screen player. Uses Apple's own player (so scrubbing, the info panel and the Siri Remote
/// all work normally) with PirateTV extras: Skip Intro/Credits, Next Episode, subtitles drawn by the
/// app (adjustable timing and size), online subtitle search, audio tracks, and live-TV recording.
struct PlayerScreen: View {
    let request: PlayRequest
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = PlayerModel()
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            if let error = model.error {
                MessageView(icon: "exclamationmark.triangle", title: "Can't play this", message: error) { model.retry() }
            } else {
                // Apple's player only appears once there's a video, so there's just one spinner while loading.
                if model.vlcActive {
                    VLCPlayerView(vlc: model.vlc, model: model).ignoresSafeArea()
                        .disabled(model.suggestion != nil)
                } else if model.hasPlayer {
                    PlayerControllerView(model: model).ignoresSafeArea()
                        .disabled(model.showSubtitleSearch || model.usesLiveControls || model.suggestion != nil)
                }
                if model.loading {
                    VStack(spacing: 20) {
                        ProgressView()
                        Text(model.loadingText).foregroundStyle(Theme.dim)
                    }
                }
            }
            // A small red REC badge while the channel you're watching is being recorded.
            if model.isRecordingThis && model.showRecBadge && !model.showSubtitleSearch {
                VStack {
                    HStack {
                        Spacer()
                        Label("REC", systemImage: "record.circle.fill")
                            .font(.callout.weight(.heavy))
                            .foregroundStyle(.white)
                            .padding(.horizontal, 18).padding(.vertical, 8)
                            .background(Theme.live.opacity(0.9), in: Capsule())
                    }
                    Spacer()
                }
                .padding(50)
                .allowsHitTesting(false)
            }
            // Messages (like "Recording …") show here too, since the player covers the rest of the app.
            if let t = app.toast {
                VStack {
                    Spacer()
                    Text(t)
                        .font(.headline)
                        .padding(.horizontal, 30).padding(.vertical, 16)
                        .background(.ultraThinMaterial, in: Capsule())
                        .padding(.bottom, 60)
                }
                .allowsHitTesting(false)
                .transition(.opacity)
            }
            // Live TV uses PirateTV's own controls (channel info on top, buttons and channels at the bottom).
            if model.usesLiveControls && model.hasPlayer && !model.vlcActive && model.error == nil && !model.showSubtitleSearch {
                LiveControls(model: model)
            }
            // "Resume or Start Over?"
            if let ask = model.resumeAsk {
                ResumePrompt(ask: ask) { model.close?() }
                    .transition(.opacity)
            }
            // Find Subtitles opens as a solid panel on top of the paused video (not a see-through sheet).
            if model.showSubtitleSearch {
                SubtitleSearchView(model: model)
                    .transition(.opacity)
                    .onExitCommand { model.closeSubtitleSearch() }
            }
        }
        .overlay {
            if let s = model.suggestion { SuggestionCard(item: s, play: { model.playSuggestion() }, close: { model.dismissSuggestion() }).transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.3), value: model.suggestion?.id)
        .alert("Are you still watching?", isPresented: $model.askStillWatchingNow) {
            Button("Keep Watching") { model.keepWatching() }
            Button("Stop", role: .cancel) { model.close?() }
        }
        .animation(.easeInOut(duration: 0.2), value: model.showSubtitleSearch)
        .animation(.easeInOut, value: app.toast)
        .onAppear {
            model.app = app
            model.close = { dismiss() }
            model.start(request)
        }
        .onDisappear { model.stop() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .background { model.appMovedToBackground() }
            if phase == .active { model.appCameBack() }
        }
    }
}

// MARK: - Apple's player, wrapped for SwiftUI

struct PlayerControllerView: UIViewControllerRepresentable {
    let model: PlayerModel

    func makeUIViewController(context: Context) -> AVPlayerViewController {
        let vc = AVPlayerViewController()
        vc.allowsPictureInPicturePlayback = false
        model.attach(vc)
        return vc
    }

    func updateUIViewController(_ vc: AVPlayerViewController, context: Context) {}
}

// MARK: - The player's brain

@MainActor
final class PlayerModel: NSObject, ObservableObject {
    @Published var loading = true
    @Published var loadingText = "Loading…"
    @Published var error: String?
    @Published var showSubtitleSearch = false
    @Published var hasPlayer = false
    /// VLC's player is showing (for videos Apple's player can't play as they are).
    @Published var vlcActive = false
    @Published var askStillWatchingNow = false
    private var _vlc: VLCPlayback?
    var vlc: VLCPlayback { if let v = _vlc { return v }; let v = VLCPlayback(); _vlc = v; return v }
    /// Set when you pick "Use Apple's Player Instead", for the video you're on.
    private var appleOnlyFor: String?
    /// Apple's player couldn't decode this video, so VLC was asked to try it (once per video).
    private var vlcRetriedFor: String?

    weak var app: AppState?
    var close: (() -> Void)?

    private(set) var item: MediaItem?
    private var stream: StreamOption?
    private var queue: [MediaItem] = []
    private(set) var info: PlayInfo?
    private var player: AVPlayer?
    private weak var vc: AVPlayerViewController?
    private var timeObserver: Any?
    private var endObserver: NSObjectProtocol?
    private var statusObserver: NSKeyValueObservation?
    private var lastReport = Date.distantPast
    private var shownActions = ""
    private var skippedSegments = Set<Double>()
    private var creditsSent = false
    /// Episodes that started on their own, one after another, with no pause or button press in between.
    private var autoInARow = 0
    private var favoriteChannels: [Channel] { channels.filter(\.favorite) }
    /// The guide's channels, in order, for channel up/down and the strip under the controls —
    /// only from the list picked above the guide (all of them when that's "All Lists").
    private var channels: [Channel] {
        get {
            let list = UserDefaults.standard.string(forKey: "liveList") ?? "all"
            let inList = list == "all" ? allChannels : allChannels.filter { ($0.source ?? "main") == list }
            return inList.isEmpty ? allChannels : inList
        }
        set { allChannels = newValue }
    }
    private var allChannels: [Channel] = []
    private var pausedAt: Date?
    @Published private(set) var recordingChannel: String?  // live channel you pressed Record on
    var isRecordingThis: Bool { recordingChannel != nil && recordingChannel == item?.channel?.id }
    /// The red REC badge shows for a few seconds when a recording starts, then gets out of the way.
    @Published var showRecBadge = false
    private func flashRecBadge() {
        showRecBadge = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            showRecBadge = false
        }
    }

    // Subtitles
    let subtitles = SubtitleModel()
    private var selectedSubtitle: Int?
    private var selectedAudio: Int?
    private var overlay: UIHostingController<SubtitleOverlay>?
    private var audioOverlay: UIHostingController<AudioArtwork>?

    var isJellyfin: Bool { item?.source == "jellyfin" && item?.type != "trailer" }
    /// Movies and episodes (from Jellyfin or add-ons) can look for subtitles online.
    var canFindSubtitles: Bool { item?.type != "trailer" && (isJellyfin || stream != nil) && info?.isAudio != true }

    func attach(_ vc: AVPlayerViewController) {
        self.vc = vc
        // Live TV: double-click left/right on the remote's clickpad for the previous/next channel.
        for (press, action) in [(UIPress.PressType.leftArrow, #selector(previousChannel)), (UIPress.PressType.rightArrow, #selector(nextChannel))] {
            let g = UITapGestureRecognizer(target: self, action: action)
            g.allowedPressTypes = [NSNumber(value: press.rawValue)]
            g.numberOfTapsRequired = 2
            vc.view.addGestureRecognizer(g)
        }
        // Turns off Apple's own subtitle button; everything is in PirateTV's Subtitles menu.
        vc.allowedSubtitleOptionLanguages = ["zxx"]
        // Switches the TV into Dolby Vision / HDR and the movie's frame rate (needs the Apple TV's
        // Settings › Video and Audio › Match Content turned on).
        vc.appliesPreferredDisplayCriteriaAutomatically = true
        vc.speeds = [AVPlaybackSpeed(rate: 0.75, localizedName: "0.75×"), AVPlaybackSpeed(rate: 1, localizedName: "1×"), AVPlaybackSpeed(rate: 1.25, localizedName: "1.25×"), AVPlaybackSpeed(rate: 1.5, localizedName: "1.5×"), AVPlaybackSpeed(rate: 2, localizedName: "2×")]
        let host = UIHostingController(rootView: SubtitleOverlay(model: subtitles))
        host.view.backgroundColor = .clear
        host.view.isUserInteractionEnabled = false
        if let overlayView = vc.contentOverlayView {
            host.view.frame = overlayView.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            overlayView.addSubview(host.view)
        }
        overlay = host
        if let p = player { vc.player = p }
        vc.showsPlaybackControls = !usesLiveControls
        // On live TV the hidden Apple player must not take focus, or pressing Up from the channels lands on it.
        vc.view.isUserInteractionEnabled = !usesLiveControls
        if inPreroll { showPrerollSkip() }
        if !infoPanels.isEmpty { vc.customInfoViewControllers = infoPanels }
        buildMenus()
        setupAudioArtwork()
    }

    @objc private func previousChannel() { changeChannel(by: -1) }
    @objc private func nextChannel() { changeChannel(by: 1) }

    func changeChannel(by step: Int) {
        guard let item, item.isLive, !channels.isEmpty else { return }
        let i = channels.firstIndex { $0.id == item.id } ?? 0
        let next = channels[(i + step + channels.count) % channels.count]
        app?.show("\(next.num)  \(next.name)")
        load(next.asItem)
    }

    func start(_ req: PlayRequest) {
        queue = req.queue.filter { $0.id != req.item.id }
        if let code = req.party {
            // Joining a Watch Party: start where the host is, then follow along.
            Task {
                let at = (try? await API.shared.get("/api/party/\(code)", as: PartyState.self))?.position ?? 0
                load(req.item, stream: req.stream, seekTo: at)
                followParty(code)
            }
            return
        }
        Task {
            // Where you left off: ask "Resume or Start Over?" (or just do one, per Settings).
            // (Usually already asked in a pop-up before the player opened: then it just starts there.)
            var from: Double = req.startAt ?? 0
            let saved = req.startAt == nil ? await PlayerModel.savedPosition(req.item) : 0
            if saved > 30 {
                switch app?.prefs.resumeMode ?? "ask" {
                case "resume": from = saved
                case "startOver": from = 0
                default:
                    loading = false
                    from = await withCheckedContinuation { (c: CheckedContinuation<Double, Never>) in
                        resumeAsk = ResumeAsk(item: req.item, seconds: saved) { c.resume(returning: $0 ? saved : 0) }
                    }
                    resumeAsk = nil
                    loading = true
                }
            }
            // A preroll first (only when starting from the beginning), if they're on in the server's Prerolls page.
            if from == 0, let pre = await prerollURL(for: req.item) {
                prerollFor = req.item
                playPreroll(pre) { [weak self] in self?.load(req.item, stream: req.stream, seekTo: 0) }
                prepareNext(req.item, stream: req.stream)
            } else {
                load(req.item, stream: req.stream, seekTo: from)
            }
        }
        if req.item.isLive {
            Task {
                channels = (try? await API.shared.get("/api/channels", as: [Channel].self)) ?? []
                buildMenus()
            }
        }
    }

    // MARK: resume

    struct ResumeAsk { let item: MediaItem; let seconds: Double; let answer: (Bool) -> Void }
    @Published var resumeAsk: ResumeAsk?
    @Published var liveBehind: Double = 0   // seconds behind live (after pausing or rewinding live TV)
    /// Night Mode and Dialogue Boost last for the video you turn them on for (like Volume Boost).
    /// They make the server prepare the sound itself, and while it does, Apple's player treats the
    /// video like live TV ("LIVE" over the bar), so they're not left on for everything you play.
    /// (Night Mode starts on only if it's switched on in Settings › Playback, for everything.)
    @Published var nightMode = UserDefaults.standard.bool(forKey: "nightMode")
    /// Dialogue Boost: voices pulled forward so speech is easy to follow.
    @Published var dialogueBoost = false
    /// Volume Boost: how much louder (+50 … +300 %). Just for this video, like Infuse (so nothing stays boosted).
    @Published var audioBoost = 0
    /// Audio Delay in milliseconds (+ = sound later, − = sound earlier). Kept while this player is open.
    @Published var audioDelay = 0
    private var soundChanged: Bool { nightMode || dialogueBoost || audioBoost > 0 || audioDelay != 0 }

    /// Things that aren't in Jellyfin (add-on streams, recordings…) remember their spot on the Apple TV.
    private var remembersLocally: Bool {
        guard let item else { return false }
        return !item.isLive && item.type != "trailer" && item.source != "music" && info?.isAudio != true && !inPreroll
    }
    static func localKey(_ item: MediaItem) -> String { "resume." + item.id }
    private var lastLocalSave = Date.distantPast

    static func savedPosition(_ item: MediaItem) async -> Double {
        if item.isLive || item.type == "trailer" || item.source == "music" { return 0 }
        if item.source == "jellyfin" {
            // Ask Jellyfin for the latest spot (the tile you picked might be a few minutes old).
            struct R: Codable { var seconds: Double? }
            // A copy kept on the Apple TV too, in case the server never got the last report.
            let mine = UserDefaults.standard.double(forKey: PlayerModel.localKey(item))
            if let r = try? await API.shared.get("/api/resume/jellyfin/\(item.id)", as: R.self) { return max(r.seconds ?? 0, mine) }
            return max(PlayerModel.resumePoint(item) ?? 0, mine)
        }
        return UserDefaults.standard.double(forKey: PlayerModel.localKey(item))
    }

    private func saveLocalPosition(_ t: Double) {
        guard remembersLocally, let item, Date().timeIntervalSince(lastLocalSave) > 5 else { return }
        lastLocalSave = Date()
        let dur = player?.currentItem?.duration.seconds ?? 0
        let key = PlayerModel.localKey(item)
        if dur.isFinite, dur > 300, t > 30, t < dur - 120 { UserDefaults.standard.set(t, forKey: key) }
        else if dur.isFinite, dur > 0, t >= dur - 120 { UserDefaults.standard.removeObject(forKey: key) }
    }

    // MARK: prerolls

    private struct PrerollInfo: Codable { var url: String?; var name: String? }
    private var afterPreroll: (() -> Void)?
    private(set) var inPreroll = false

    /// Only for a movie or episode started from the beginning (never live TV, music, trailers or a resume).
    private func prerollURL(for item: MediaItem) async -> URL? {
        guard !item.isLive, let type = item.type, ["movie", "episode"].contains(type) else { return nil }
        // The movie's genres let the server pick a preroll made for them (a spooky one for Horror…).
        let genres = (item.genres ?? []).joined(separator: ",").addingPercentEncoding(withAllowedCharacters: .alphanumerics) ?? ""
        guard let pre = try? await API.shared.get("/api/preroll?type=\(type)&genres=\(genres)", as: PrerollInfo.self), let path = pre.url else { return nil }
        return API.shared.url(path)
    }

    private func playPreroll(_ url: URL, then next: @escaping () -> Void) {
        teardownPlayer()
        inPreroll = true
        afterPreroll = next
        let pi = AVPlayerItem(url: url)
        let p = AVPlayer(playerItem: pi)
        p.appliesMediaSelectionCriteriaAutomatically = false // captions only when you turn them on
        player = p
        vc?.player = p
        hasPlayer = true
        watchPlayState(p)
        loading = false
        statusObserver = pi.observe(\.status, options: [.new]) { [weak self] it, _ in
            Task { @MainActor in
                if it.status == .readyToPlay { p.play() }
                else if it.status == .failed { self?.endPreroll() }   // a broken preroll never blocks the movie
            }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: pi, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.endPreroll() }
        }
        showPrerollSkip()
    }

    /// While the preroll plays, the movie gets ready in the background (asked for, opened and partly
    /// loaded), so it starts straight away when the preroll ends instead of showing a spinner.
    private var prepared: (id: String, info: PlayInfo, player: AVPlayer)?
    private func prepareNext(_ item: MediaItem, stream: StreamOption?) {
        Task {
            guard let info = try? await fetchInfo(item, stream: stream, audioIndex: nil, burnSubtitle: nil, startAt: 0),
                  let url = API.shared.url(info.url), inPreroll, prerollFor?.id == item.id else { return }
            let it = AVPlayerItem(asset: AVURLAsset(url: url))
            it.preferredForwardBufferDuration = 30
            let p = AVPlayer(playerItem: it)
            p.appliesMediaSelectionCriteriaAutomatically = false // captions only when you turn them on
            p.isMuted = true
            prepared = (item.id, info, p)
        }
    }
    private func dropPrepared() {
        prepared?.player.pause()
        prepared = nil
    }

    private func showPrerollSkip() {
        shownActions = "preroll"
        vc?.contextualActions = [UIAction(title: "Skip", image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in self?.endPreroll() }]
    }

    private func endPreroll() {
        guard inPreroll else { return }
        inPreroll = false
        let next = afterPreroll
        afterPreroll = nil
        teardownPlayer()
        loading = true
        next?()
    }

    private var lastStart: Double = 0

    /// If a video won't play with Night Mode, Volume Boost or Audio Delay on, turn them off and
    /// play it normally from the same spot instead of getting stuck on an error.
    private func fallBackToPlainSound() -> Bool {
        guard soundChanged, let item, !item.isLive else { return false }
        let at = max(position ?? 0, lastStart)
        nightMode = false
        dialogueBoost = false
        audioBoost = 0
        audioDelay = 0
        app?.show("This video couldn't play with the sound changes, so they're off")
        load(item, stream: stream, audioIndex: selectedAudio, burnSubtitle: nil, seekTo: at)
        return true
    }

    func retry() {
        guard let item else { return }
        error = nil
        load(item, stream: stream)
    }

    // MARK: loading

    private func load(_ newItem: MediaItem, stream: StreamOption? = nil, audioIndex: Int? = nil, burnSubtitle: Int? = nil, seekTo: Double? = nil) {
        reportStop()
        item = newItem
        self.stream = stream
        loading = true
        loadingText = stream?.kind == "torrent" ? "Finding people sharing this…" : newItem.isLive ? "Tuning \(newItem.channel?.name ?? "channel")…" : "Loading…"
        skippedSegments = []
        creditsSent = false
        // Ready from the preroll: carry straight on with it.
        if let pr = prepared, pr.id == newItem.id, pr.info.vlc == nil, (seekTo ?? 0) == 0, audioIndex == nil, burnSubtitle == nil, let url = API.shared.url(pr.info.url) {
            stopVLC()
            prepared = nil
            info = pr.info
            lastStart = 0
            PlayerModel.handoff = (newItem.id, pr.player)
            begin(url: url, seekTo: 0)
            return
        }
        dropPrepared()
        Task {
            do {
                let startAt = seekTo ?? PlayerModel.resumePoint(newItem) ?? 0
                self.lastStart = startAt
                let info = try await fetchInfo(newItem, stream: stream, audioIndex: audioIndex, burnSubtitle: burnSubtitle, startAt: startAt)
                guard let url = API.shared.url(info.url) else { throw APIError.notSetUp }
                self.info = info
                if let v = info.vlc, let vu = API.shared.url(v.url), self.appleOnlyFor != newItem.id {
                    self.startVLC(vu, headers: v.headers ?? [:], start: startAt)
                    return
                }
                self.stopVLC()
                // Night mode starts the video where you are, so there's nothing left to skip ahead.
                self.begin(url: url, seekTo: startAt - (info.offset ?? 0))
            } catch {
                if self.fallBackToPlainSound() { return }
                self.error = error.localizedDescription
                self.loading = false
            }
        }
    }

    /// Apple's player gave up ("Cannot Decode" and the like): hand the same video to VLC, which
    /// plays far more kinds of video. Only once per video, and not for live TV (it has its own way).
    private func retryInVLC(after it: AVPlayerItem) -> Bool {
        guard let item, !item.isLive, item.type != "trailer", vlcRetriedFor != item.id, appleOnlyFor != item.id,
              UserDefaults.standard.object(forKey: "useVLC") as? Bool ?? true else { return false }
        vlcRetriedFor = item.id
        let at = max(0, player?.currentTime().seconds.isFinite == true ? (player?.currentTime().seconds ?? 0) : 0)
        loading = true
        loadingText = "Trying VLC's player…"
        Task {
            do {
                let info = try await fetchInfo(item, stream: stream, audioIndex: nil, burnSubtitle: nil, startAt: max(at, lastStart), forceVLC: true)
                guard let v = info.vlc, let vu = API.shared.url(v.url) else { throw APIError.notSetUp }
                self.info = info
                self.startVLC(vu, headers: v.headers ?? [:], start: max(at, lastStart))
            } catch {
                self.error = PlayerModel.describe(it)
                self.loading = false
            }
        }
        return true
    }

    private func fetchInfo(_ item: MediaItem, stream: StreamOption?, audioIndex: Int?, burnSubtitle: Int?, startAt: Double = 0, forceVLC: Bool = false) async throws -> PlayInfo {
        if item.source == "catchup" {
            // Start Over: the show from its beginning, from the provider's catch-up.
            return try await API.shared.play(["source": "catchup", "id": AnyCodable(item.channel?.id ?? item.id), "start": AnyCodable(item.now?.start ?? 0),
                                              "stop": AnyCodable(item.now?.stop ?? 0), "title": AnyCodable(item.displayTitle)])
        }
        var night: [String: AnyCodable] = soundChanged && !item.isLive
            ? ["nightMode": AnyCodable(nightMode), "dialogue": AnyCodable(dialogueBoost), "boost": AnyCodable(audioBoost), "delayMs": AnyCodable(audioDelay), "startSeconds": AnyCodable(startAt)] : [:]
        // Lets the server hand videos the Apple TV can't play as they are to VLC's player instead.
        if UserDefaults.standard.object(forKey: "useVLC") as? Bool ?? true, appleOnlyFor != item.id { night["vlc"] = AnyCodable(true) }
        if forceVLC { night["vlc"] = AnyCodable(true); night["forceVlc"] = AnyCodable(true); night["startSeconds"] = AnyCodable(startAt) }
        if item.type == "trailer" {
            var body: [String: AnyCodable] = ["source": AnyCodable(item.source ?? ""), "id": AnyCodable(item.id)]
            if let yt = item.trailerYt { body["trailerYt"] = AnyCodable(yt) }
            return try await API.shared.post("/api/trailer", body)
        }
        if let stream {
            // The title's id lets the server add downloaded subtitles and skip-intro times.
            var body: [String: AnyCodable] = ["source": "stream", "stream": AnyCodable(stream), "key": AnyCodable(item.id), "type": AnyCodable(item.type ?? "movie")]
            // A sound track picked from the Audio menu (the server starts from where you are).
            if let audioIndex { body["audioIndex"] = AnyCodable(audioIndex); body["startSeconds"] = AnyCodable(startAt) }
            return try await API.shared.play(body.merging(night) { a, _ in a })
        }
        var body: [String: AnyCodable] = ["source": AnyCodable(item.source ?? "jellyfin"), "id": AnyCodable(item.id)]
        if let audioIndex { body["audioIndex"] = AnyCodable(audioIndex) }
        if let burnSubtitle { body["burnSubtitleIndex"] = AnyCodable(burnSubtitle) }
        return try await API.shared.play(body.merging(night) { a, _ in a })
    }

    static func resumePoint(_ item: MediaItem) -> Double? {
        guard item.source == "jellyfin", let ticks = item.positionTicks, ticks > 0, (item.progress ?? 0) < 0.95 else { return nil }
        return ticks / 10_000_000
    }

    /// A live preview that grew into full screen: the player keeps going with the same video and sound.
    static var handoff: (id: String, player: AVPlayer)?

    private func begin(url: URL, seekTo: Double?) {
        teardownPlayer()
        let asset: AVURLAsset
        let playerItem: AVPlayerItem
        let p: AVPlayer
        if let h = PlayerModel.handoff, h.id == item?.id, let it = h.player.currentItem, let a = it.asset as? AVURLAsset {
            PlayerModel.handoff = nil
            asset = a; playerItem = it; p = h.player
            p.isMuted = false
        } else {
            PlayerModel.handoff = nil
            asset = AVURLAsset(url: url)
            playerItem = AVPlayerItem(asset: asset)
            p = AVPlayer(playerItem: playerItem)
            p.appliesMediaSelectionCriteriaAutomatically = false // captions only when you turn them on
        }
        playerItem.externalMetadata = metadata()
        // Music may keep going when you leave the app (if Settings allows); videos pause.
        let keepMusic = UserDefaults.standard.object(forKey: "backgroundMusic") as? Bool ?? true
        p.audiovisualBackgroundPlaybackPolicy = (info?.isAudio == true && keepMusic) ? .continuesIfPossible : .pauses
        try? AVAudioSession.sharedInstance().setActive(true)
        // Songs are turned down to an even level (like Sound Check), so they don't sound boosted.
        let even = UserDefaults.standard.object(forKey: "evenMusicVolume") as? Bool ?? true
        p.volume = (info?.isAudio == true && even) ? Float(min(1, max(0.1, info?.volume ?? 1))) : 1
        player = p
        vc?.player = p
        hasPlayer = true
        vc?.showsPlaybackControls = !usesLiveControls
        vc?.view.isUserInteractionEnabled = !usesLiveControls
        watchPlayState(p)
        if npState == "playing" { tellServer("progress") } // a new episode or the movie after its preroll
        loading = false // Apple's player shows its own spinner from here on
        statusObserver = playerItem.observe(\.status, options: [.initial, .new]) { [weak self] it, _ in
            Task { @MainActor in
                guard let self else { return }
                if it.status == .readyToPlay {
                    await self.loadBuiltInCaptions(asset, item: it)
                    if let s = seekTo, s > 5 { await p.seek(to: CMTime(seconds: s, preferredTimescale: 600)) }
                    self.loading = false
                    p.play()
                    self.preferEnglishAudio(it)
                    self.report(event: "start")
                } else if it.status == .failed {
                    if self.fallBackToPlainSound() { return }
                    if self.retryInVLC(after: it) { return }
                    self.error = PlayerModel.describe(it)
                    self.loading = false
                }
            }
        }
        timeObserver = p.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            Task { @MainActor in self?.tick(t.seconds) }
        }
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: playerItem, queue: .main) { [weak self] _ in
            Task { @MainActor in self?.finished() }
        }
        setupSubtitlesForNewItem()
        setupAudioArtwork()
        buildMenus()
        setupInfoPanels()
    }

    // MARK: swipe-down panel tabs (Episodes / More Like This / Cast)

    private var infoPanels: [UIViewController] = []

    private func setupInfoPanels() {
        infoPanels = []
        vc?.customInfoViewControllers = []
        guard let current = item, isJellyfin, current.type == "movie" || current.type == "episode" else { return }
        Task {
            guard let d = try? await API.shared.detail(current), self.item?.id == current.id, !self.inPreroll else { return }
            var panels: [UIViewController] = []
            if current.type == "episode", let seasons = d.seasons {
                let eps = seasons.first { $0.number == current.season }?.episodes ?? []
                if !eps.isEmpty {
                    panels.append(panel("Episodes", height: 420, EpisodesPanel(items: eps, currentId: current.id) { [weak self] in self?.playFromPanel($0) }))
                }
            }
            if current.type == "movie", let similar = d.similar?.filter({ $0.type == "movie" }), !similar.isEmpty {
                panels.append(panel("More Like This", height: 330, MoreLikeThisPanel(items: similar) { [weak self] in self?.playFromPanel($0) }))
            }
            if let cast = d.cast, !cast.isEmpty {
                panels.append(panel("Cast", height: 330, CastPanel(cast: cast) { [weak self] in self?.openPerson($0) }))
            }
            self.infoPanels = panels
            self.vc?.customInfoViewControllers = panels
        }
    }

    private func panel<V: View>(_ title: String, height: CGFloat, _ view: V) -> UIViewController {
        let host = UIHostingController(rootView: view.foregroundStyle(Theme.text))
        host.title = title
        host.view.backgroundColor = .clear
        host.preferredContentSize = CGSize(width: 1920, height: height)
        return host
    }

    private func playFromPanel(_ next: MediaItem) {
        guard next.id != item?.id else { return }
        queue = []
        load(next)
    }

    /// Stops playback and opens the actor's page.
    private func openPerson(_ p: Person) {
        guard let id = p.id else { return }
        app?.pendingPerson = PersonRoute(id: id, name: p.name)
        close?()
    }

    /// A readable error that also says exactly what failed, so problems are easy to track down.
    static func describe(_ item: AVPlayerItem) -> String {
        var parts: [String] = []
        if let e = item.error as NSError? {
            parts.append(e.localizedDescription)
            parts.append("(\(e.domain) \(e.code))")
            if let u = e.userInfo[NSUnderlyingErrorKey] as? NSError { parts.append("because \(u.domain) \(u.code)") }
        }
        if let ev = item.errorLog()?.events.last {
            if ev.errorStatusCode != 0 { parts.append("Server code \(ev.errorStatusCode)") }
            if let c = ev.errorComment, !c.isEmpty { parts.append(c) }
            if let uri = ev.uri {
                let short = uri.components(separatedBy: "?").first ?? uri
                parts.append("Address: \(short)")
            }
        }
        return parts.isEmpty ? "Playback failed" : parts.joined(separator: " · ")
    }

    private func metadata() -> [AVMetadataItem] {
        guard let item else { return [] }
        func meta(_ id: AVMetadataIdentifier, _ value: String?) -> AVMetadataItem? {
            guard let value, !value.isEmpty else { return nil }
            let m = AVMutableMetadataItem()
            m.identifier = id
            m.value = value as NSString
            m.extendedLanguageTag = "und"
            return m
        }
        let title = item.type == "episode" ? "\(item.seriesTitle ?? "") · \(item.episodeLabel ?? "") \(item.displayTitle)" : item.displayTitle
        var subtitle: String?
        if item.isLive, let ch = item.channel {
            var parts = ["\(ch.num ?? "") \(ch.name ?? "")".trimmingCharacters(in: .whitespaces)]
            if let now = item.now { parts.append("\(now.startDate.formatted(date: .omitted, time: .shortened)) – \(now.stopDate.formatted(date: .omitted, time: .shortened))") }
            if let next = item.next?.title { parts.append("Next: \(next)") }
            subtitle = parts.joined(separator: " · ")
        } else if item.type == "movie" || item.type == "episode" {
            subtitle = [item.year.map(String.init), item.rating, item.runtimeMin.map { "\($0) min" }].compactMap { $0 }.joined(separator: " · ")
        }
        return [meta(.commonIdentifierTitle, title), meta(.iTunesMetadataTrackSubTitle, subtitle), meta(.commonIdentifierDescription, item.overview ?? item.now?.desc)].compactMap { $0 }
    }

    // MARK: every quarter second

    /// Where you are in the title (the video may start partway in, for night mode).
    private var offset: Double { info?.offset ?? 0 }
    private var position: Double? {
        guard let s = player?.currentTime().seconds, s.isFinite else { return nil }
        return s + offset
    }

    private func tick(_ raw: Double) {
        guard raw.isFinite else { return }
        let t = raw + offset
        checkSleepTimer()
        if usesLiveControls, let end = player?.currentItem?.seekableTimeRanges.last?.timeRangeValue.end.seconds, end.isFinite {
            let behind = max(0, end - raw)
            if abs(behind - liveBehind) > 1 { liveBehind = behind }
        }
        checkCredits(t, length: player?.currentItem?.duration.seconds ?? 0)
        subtitles.update(time: t)
        if info?.isAudio == true { lyrics.update(time: t) }
        updateContextualActions(t)
        saveLocalPosition(t)
        if Date().timeIntervalSince(lastReport) > 10 { report(event: "progress") }
        if npState == "playing", Date().timeIntervalSince(lastNowPlaying) > 30 { tellServer("progress") }
    }

    private func currentSegment(_ t: Double) -> Segment? {
        info?.segments?.first { t >= $0.start && t < $0.end - 1 && ["intro", "outro", "recap", "preview", "commercial"].contains($0.type) }
    }

    private func updateContextualActions(_ t: Double) {
        guard let vc else { return }
        var actions: [UIAction] = []
        var key = ""
        let prefs = app?.prefs
        if let seg = currentSegment(t) {
            let autoSkip = (seg.type == "intro" && prefs?.autoSkipIntro == true) || (seg.type == "outro" && prefs?.autoSkipCredits == true && nextItem == nil)
            if autoSkip && !skippedSegments.contains(seg.start) {
                skippedSegments.insert(seg.start)
                seek(to: seg.end)
                return
            }
            if seg.type == "outro", let next = nextItem {
                key = "next-\(next.id)"
                actions.append(UIAction(title: "Next Episode", image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in self?.autoInARow = 0; self?.playNext() })
            } else {
                let title = ["intro": "Skip Intro", "outro": "Skip Credits", "recap": "Skip Recap", "preview": "Skip Preview", "commercial": "Skip Ad"][seg.type] ?? "Skip"
                key = "skip-\(seg.start)"
                actions.append(UIAction(title: title, image: UIImage(systemName: "forward.fill")) { [weak self] _ in self?.autoInARow = 0; self?.seek(to: seg.end) })
            }
        } else if let next = nextItem, let dur = player?.currentItem?.duration.seconds, dur.isFinite, dur - t < 40, dur > 120 {
            key = "next-\(next.id)"
            actions.append(UIAction(title: "Next Episode", image: UIImage(systemName: "forward.end.fill")) { [weak self] _ in self?.autoInARow = 0; self?.playNext() })
        }
        if key != shownActions {
            shownActions = key
            vc.contextualActions = actions
        }
    }

    private func seek(to seconds: Double) {
        player?.seek(to: CMTime(seconds: seconds - offset, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: CMTime(seconds: 1, preferredTimescale: 600))
    }

    private var nextItem: MediaItem? { queue.first ?? info?.nextUp }

    private func playNext() {
        guard let next = nextItem else { return }
        if !queue.isEmpty { queue.removeFirst() }
        load(next)
    }

    private func finished() {
        if sleepAfterThis { sleepAfterThis = false; report(event: "stop"); close?(); return }
        report(event: "stop")
        if let item { UserDefaults.standard.removeObject(forKey: PlayerModel.localKey(item)) }
        if item?.source == "recording", let id = item?.id {
            Task { try? await API.shared.send("/api/recordings/\(id)/watched", ["watched": true]) }
        }
        if nextItem != nil && (app?.prefs.autoPlayNext ?? true || !queue.isEmpty) {
            autoInARow += 1
            let ask = UserDefaults.standard.object(forKey: "stillWatching") as? Bool ?? true
            if ask && autoInARow >= 3 && item?.type == "episode" { askStillWatching() } else { playNext() }
        } else if item?.type == "movie", item?.source == "jellyfin", let id = item?.id,
                  UserDefaults.standard.object(forKey: "suggestAfterMovie") as? Bool ?? true {
            // A movie ended: offer one good thing to watch next (closes by itself if ignored).
            Task {
                struct S: Decodable { let item: MediaItem? }
                let s: S? = try? await API.shared.get("/api/suggest/\(id)")
                guard let next = s?.item else { close?(); return }
                suggestion = next
                try? await Task.sleep(nanoseconds: 30_000_000_000)
                if suggestion?.id == next.id { suggestion = nil; close?() }
            }
        } else {
            close?()
        }
    }

    /// What to watch after the movie that just ended (shown over the last frame).
    @Published var suggestion: MediaItem?
    func playSuggestion() {
        guard let s = suggestion else { return }
        suggestion = nil
        autoInARow = 0
        load(s)
    }
    func dismissSuggestion() { suggestion = nil; close?() }

    /// Like Netflix: after three episodes in a row with nobody touching the remote, check before
    /// carrying on, so a show doesn't play all night to an empty room.
    private func askStillWatching() {
        _vlc?.player.pause()
        player?.pause()
        askStillWatchingNow = true
    }
    func keepWatching() { askStillWatchingNow = false; autoInARow = 0; playNext() }

    /// When the video itself carries several sound tracks (and the server didn't already pick one),
    /// play the English one.
    private func preferEnglishAudio(_ it: AVPlayerItem) {
        guard (info?.audio?.count ?? 0) <= 1 else { return } // the server's Audio menu handles those
        Task {
            guard let group = try? await it.asset.loadMediaSelectionGroup(for: .audible), group.options.count > 1 else { return }
            let english = group.options.first { o in
                o.extendedLanguageTag?.lowercased().hasPrefix("en") == true || o.locale?.language.languageCode?.identifier == "en"
                    || o.displayName.localizedCaseInsensitiveContains("english")
            }
            if let english, it.currentMediaSelection.selectedMediaOption(in: group) != english { it.select(english, in: group) }
        }
    }

    // MARK: Watch Party

    struct PartyState: Decodable { let code: String; let item: MediaItem; let stream: StreamOption?; let position: Double; let paused: Bool }
    @Published private(set) var partyCode: String?
    private(set) var partyIsHost = false
    private var partyTask: Task<Void, Never>?
    static let deviceId: String = {
        if let id = UserDefaults.standard.string(forKey: "deviceId") { return id }
        let id = UUID().uuidString; UserDefaults.standard.set(id, forKey: "deviceId"); return id
    }()

    private var nowPosition: Double { vlcActive ? (_vlc?.time ?? 0) : (position ?? 0) }
    private var nowPaused: Bool { vlcActive ? !(_vlc?.playing ?? false) : (player?.rate ?? 0) == 0 }

    func startParty() {
        guard let item else { return }
        Task {
            struct R: Decodable { let code: String }
            let body: [String: AnyCodable] = ["item": AnyCodable(item), "stream": AnyCodable(stream), "position": AnyCodable(nowPosition),
                                              "paused": AnyCodable(nowPaused), "host": AnyCodable(PlayerModel.deviceId)]
            guard let r = try? await API.shared.post("/api/party/start", body, as: R.self) else { app?.show("Couldn't start a Watch Party"); return }
            partyCode = r.code
            partyIsHost = true
            UserDefaults.standard.set(r.code, forKey: "hostingParty")
            app?.show("Watch Party started — on the other Apple TV, pick it at the top of Home")
            buildMenus()
            partyTask?.cancel()
            partyTask = Task { [weak self] in
                while !Task.isCancelled {
                    guard let self, let code = self.partyCode else { return }
                    let body: [String: AnyCodable] = ["position": AnyCodable(self.nowPosition), "paused": AnyCodable(self.nowPaused),
                                                      "item": AnyCodable(self.item), "stream": AnyCodable(self.stream)]
                    try? await API.shared.send("/api/party/\(code)/state", body)
                    try? await Task.sleep(nanoseconds: 2_000_000_000)
                }
            }
        }
    }

    func endParty() {
        partyTask?.cancel()
        if let code = partyCode, partyIsHost { Task { try? await API.shared.send("/api/party/\(code)/end", [String: AnyCodable]()) } }
        UserDefaults.standard.removeObject(forKey: "hostingParty")
        partyCode = nil
        partyIsHost = false
        buildMenus()
    }

    /// The other Apple TV: every 2 seconds, match the host (same title, same spot, paused or playing).
    private func followParty(_ code: String) {
        partyCode = code
        partyIsHost = false
        partyTask?.cancel()
        partyTask = Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 2_000_000_000)
                guard let self else { return }
                guard let st = try? await API.shared.get("/api/party/\(code)", as: PartyState.self) else {
                    self.app?.show("The Watch Party has ended")
                    self.partyCode = nil
                    return
                }
                if st.item.id != self.item?.id { self.load(st.item, stream: st.stream, seekTo: st.position); continue }
                if self.loading { continue }
                if abs(st.position - self.nowPosition) > 2.5 {
                    if self.vlcActive { self.vlc.seek(to: st.position) } else { self.seek(to: st.position) }
                }
                if st.paused != self.nowPaused {
                    if self.vlcActive { self.vlc.toggle() } else if st.paused { self.player?.pause() } else { self.player?.play() }
                }
            }
        }
    }

    // MARK: VLC

    private func startVLC(_ url: URL, headers: [String: String], start: Double) {
        teardownPlayer()
        hasPlayer = false
        loading = false
        vlcActive = true
        lastReport = .distantPast
        let subs = (info?.subtitles ?? []).compactMap { $0.url.flatMap { API.shared.url($0) } }
        let v = vlc
        v.onTick = { [weak self] t in self?.vlcTick(t) }
        v.onEnd = { [weak self] in self?.finished() }
        v.onFail = { [weak self] in
            guard let self else { return }
            // VLC couldn't play it either: try Apple's player (through the server) before giving up.
            self.appleOnlyFor = self.item?.id
            if let item = self.item { self.load(item, stream: self.stream, seekTo: v.time) }
        }
        v.open(url: url, headers: headers, start: start, subtitles: subs)
        if !(item?.isLive ?? false) { report(event: "start") }
        // Home automation (lights) and the Poster Frame hear about VLC playback too.
        if npState != "playing" { npState = "playing"; tellServer("play") }
    }

    private func stopVLC() {
        guard vlcActive else { return }
        _vlc?.stop()
        vlcActive = false
    }

    private func vlcTick(_ t: Double) {
        if let seg = vlcSegment(at: t) {
            let prefs = app?.prefs
            let autoSkip = (seg.type == "intro" && prefs?.autoSkipIntro == true) || (seg.type == "outro" && prefs?.autoSkipCredits == true && nextItem == nil)
            if autoSkip && !skippedSegments.contains(seg.start) { skippedSegments.insert(seg.start); vlc.seek(to: seg.end) }
        }
        if let item, !item.isLive, let len = _vlc?.length, len > 300 {
            let key = PlayerModel.localKey(item)
            if t > 30 && t < len - 120 { UserDefaults.standard.set(t, forKey: key) }
        }
        checkCredits(t, length: _vlc?.length ?? 0)
        if Date().timeIntervalSince(lastReport) > 10 { report(event: "progress") }
    }

    func vlcSegment(at t: Double) -> Segment? { currentSegment(t) }

    /// Tells the server when the end credits start (its "End credits start" webhook can bring the
    /// lights back up). Uses the credits marker when there is one, otherwise the last few minutes.
    private func checkCredits(_ t: Double, length: Double) {
        guard !creditsSent, !inPreroll, let item, !item.isLive, length.isFinite, length > 600 else { return }
        let start = (info?.segments ?? []).first { $0.type == "outro" }?.start ?? (length - max(150, length * 0.04))
        if t >= start && t < length - 5 {
            creditsSent = true
            tellServer("credits")
        }
    }
    func skipTitle(_ seg: Segment) -> String {
        ["intro": "Skip Intro", "outro": "Skip Credits", "recap": "Skip Recap", "preview": "Skip Preview", "commercial": "Skip Ad"][seg.type] ?? "Skip"
    }
    var hasNext: Bool { nextItem != nil }
    func userNext() { autoInARow = 0; playNext() }
    var vlcSubtitleLine: String? {
        if let c = item?.channel { return item?.now?.title ?? c.name }
        if let s = item?.seriesTitle { return [s, item?.episodeLabel].compactMap { $0 }.joined(separator: " · ") }
        return nil
    }
    /// From the VLC menu: play this one with Apple's player (through the server) instead.
    func leaveVLC() {
        guard let item else { return }
        appleOnlyFor = item.id
        let at = _vlc?.time ?? 0
        stopVLC()
        load(item, stream: stream, seekTo: at)
    }

    // MARK: Jellyfin progress

    private func report(event: String) {
        guard isJellyfin, let item, !inPreroll else { return }
        let secs: Double
        let paused: Bool
        if vlcActive, let v = _vlc { secs = v.time; paused = !v.playing }
        else if let p = player { secs = p.currentTime().seconds + offset; paused = p.rate == 0 }
        else { return }
        lastReport = Date()
        guard secs.isFinite else { return }
        let body: [String: AnyCodable] = [
            "id": AnyCodable(item.id), "positionTicks": AnyCodable(Int(secs * 10_000_000)), "paused": AnyCodable(paused),
            "playSession": AnyCodable(info?.playSession ?? ""), "mediaSourceId": AnyCodable(info?.mediaSourceId ?? ""), "event": AnyCodable(event),
        ]
        Task { try? await API.shared.send("/api/jf/progress", body) }
    }

    private func reportStop() {
        if player != nil || vlcActive { report(event: "stop") }
        if let s = info?.session { Task { try? await API.shared.send("/api/session/\(s)", method: "DELETE") } }
    }

    // MARK: subtitles

    private func setupSubtitlesForNewItem() {
        subtitles.clear()
        guard let subs = info?.subtitles, !subs.isEmpty else { selectedSubtitle = nil; return }
        // Keep the language you had on, else pick a forced or default track.
        let want = app?.prefs.subtitleLanguage ?? "eng"
        if let keep = selectedSubtitle, let match = subs.first(where: { $0.index == keep && $0.isText == true }) {
            loadSubtitle(match)
        } else if let forced = subs.first(where: { $0.isForced == true && $0.isText == true && $0.matches(want) }) {
            loadSubtitle(forced)
        } else {
            // Like other apps: no captions unless you turned them on (only "forced" ones, for
            // foreign-language bits, come on by themselves). Files often mark English as "default".
            selectedSubtitle = nil
        }
    }

    // Captions that come inside the video itself (like CC). They're listed in PirateTV's one
    // Subtitles menu, and Apple's separate subtitle button is turned off.
    private var builtInGroup: AVMediaSelectionGroup?
    private var builtInOptions: [AVMediaSelectionOption] = []
    private var selectedBuiltIn: AVMediaSelectionOption?

    private func loadBuiltInCaptions(_ asset: AVURLAsset, item: AVPlayerItem) async {
        builtInGroup = nil; builtInOptions = []; selectedBuiltIn = nil
        guard let group = try? await asset.loadMediaSelectionGroup(for: .legible) else { return }
        builtInGroup = group
        builtInOptions = group.options
        if selectedSubtitle != nil || group.allowsEmptySelection { item.select(nil, in: group) }
        buildMenus()
    }

    private func selectBuiltIn(_ option: AVMediaSelectionOption?) {
        guard let group = builtInGroup, let pi = player?.currentItem else { return }
        if option != nil { selectedSubtitle = nil; subtitles.clear() }
        pi.select(option, in: group)
        selectedBuiltIn = option
        buildMenus()
    }

    private var wantedLanguage: String { app?.prefs.subtitleLanguage ?? "eng" }

    /// The subtitle tracks in your language (everything else is left out of the menu).
    var wantedSubtitles: [SubtitleTrack] {
        let all = info?.subtitles ?? []
        // Forced first-run order: regular, then forced, then SDH, then downloaded.
        return all.filter { $0.matches(wantedLanguage) }
    }

    private var wantedBuiltIn: [AVMediaSelectionOption] {
        let codes = SubtitleTrack.codes(for: wantedLanguage)
        return builtInOptions.filter { o in
            let tag = (o.extendedLanguageTag ?? o.locale?.identifier ?? "").lowercased()
            let base = String(tag.split(separator: "-").first ?? "")
            return codes.contains(base) || codes.contains(tag)
        }
    }

    func selectSubtitle(_ s: SubtitleTrack?) {
        if selectedBuiltIn != nil { selectBuiltIn(nil) }
        guard let s else {
            selectedSubtitle = nil
            subtitles.clear()
            buildMenus()
            return
        }
        if s.isText == true {
            loadSubtitle(s)
        } else if let item {
            // Picture-based subtitles (like Blu-ray PGS) have to be burned into the video by Jellyfin.
            selectedSubtitle = s.index
            load(item, audioIndex: selectedAudio, burnSubtitle: s.index, seekTo: position)
        }
        buildMenus()
    }

    private func loadSubtitle(_ s: SubtitleTrack) {
        selectedSubtitle = s.index
        guard let path = s.url, let url = API.shared.url(path) else { return }
        Task {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                subtitles.load(vtt: String(decoding: data, as: UTF8.self))
            } catch {
                app?.show("Couldn't load subtitles")
            }
        }
    }

    private var wasPlayingBeforeSearch = false
    func openSubtitleSearch() {
        wasPlayingBeforeSearch = (player?.rate ?? 0) > 0
        player?.pause()
        showSubtitleSearch = true
    }
    func closeSubtitleSearch() {
        showSubtitleSearch = false
        if wasPlayingBeforeSearch { player?.play() }
    }

    /// A subtitle you just downloaded: add it to the list and switch to it.
    func addDownloadedSubtitle(_ track: SubtitleTrack) {
        if info?.subtitles == nil { info?.subtitles = [] }
        info?.subtitles?.removeAll { $0.index == track.index }
        info?.subtitles?.append(track)
        selectSubtitle(track)
        app?.show("Subtitles added")
    }

    /// What the server needs to find subtitles for whatever is playing.
    var subtitleSearchQuery: String {
        guard let item else { return "" }
        if isJellyfin { return "source=jellyfin&id=\(item.id)" }
        var q = "id=\(API.esc(item.id))&type=\(item.type ?? "movie")"
        if let t = (item.seriesTitle ?? item.title)?.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) { q += "&title=\(t)" }
        return q
    }

    // MARK: audio-only (music)

    private func setupAudioArtwork() {
        audioOverlay?.view.removeFromSuperview()
        audioOverlay = nil
        guard info?.isAudio == true, let item, let overlayView = vc?.contentOverlayView else { return }
        let host = UIHostingController(rootView: AudioArtwork(item: item, lyrics: lyrics))
        loadLyrics(for: item)
        host.view.backgroundColor = .clear
        host.view.frame = overlayView.bounds
        host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        overlayView.insertSubview(host.view, at: 0)
        audioOverlay = host
    }

    // MARK: lyrics

    let lyrics = LyricsModel()

    private func loadLyrics(for item: MediaItem) {
        lyrics.reset()
        guard item.source == "music" else { return }
        lyrics.loading = true
        Task {
            struct R: Codable { struct Line: Codable { var time: Double; var text: String }; var synced: [Line]?; var plain: String?; var instrumental: Bool? }
            let r: R? = try? await API.shared.get("/api/lyrics/\(item.id)")
            guard self.item?.id == item.id else { return }
            lyrics.lines = (r?.synced ?? []).map { LyricsModel.Line(time: $0.time, text: $0.text) }
            lyrics.plain = r?.instrumental == true ? "♪ Instrumental ♪" : r?.plain
            lyrics.loading = false
        }
    }

    /// Pauses when the app goes to the background, unless it's music and Settings allows it.
    func appMovedToBackground() {
        let keepMusic = UserDefaults.standard.object(forKey: "backgroundMusic") as? Bool ?? true
        guard info?.isAudio == true && keepMusic, let player else { self.player?.pause(); return }
        // Apple's player screen pauses whatever it's showing when the app leaves the screen, so
        // the music is unhooked from it while you're away (and hooked back up when you return).
        let wasPlaying = player.rate > 0
        detachedForBackground = true
        vc?.player = nil
        if wasPlaying { player.play() }
    }

    func appCameBack() {
        guard detachedForBackground else { return }
        detachedForBackground = false
        vc?.player = player
    }
    private var detachedForBackground = false

    // MARK: menus in the player's top bar

    func buildMenus() {
        guard let vc else { return }
        var menus: [UIMenuElement] = []

        if info?.isAudio == true {
            menus.append(UIAction(title: lyrics.showing ? "Hide Lyrics" : "Lyrics", image: UIImage(systemName: "quote.bubble"), state: lyrics.showing ? .on : .off) { [weak self] _ in
                guard let self else { return }
                self.lyrics.showing.toggle()
                if self.lyrics.showing && self.lyrics.lines.isEmpty && self.lyrics.plain == nil && !self.lyrics.loading {
                    self.app?.show("No lyrics found for this song")
                }
                self.buildMenus()
            })
        }

        if info?.isAudio != true {
            // Everything about subtitles lives under one Subtitles button:
            // which track (or Off), find more online, timing, and size.
            var tracks: [UIMenuElement] = [UIAction(title: "Off", state: selectedSubtitle == nil && selectedBuiltIn == nil ? .on : .off) { [weak self] _ in self?.selectSubtitle(nil) }]
            // Only your language (set in Settings): regular, forced (foreign-language parts only) and SDH.
            for s in wantedSubtitles {
                tracks.append(UIAction(title: s.friendlyName, state: selectedSubtitle == s.index ? .on : .off) { [weak self] _ in self?.selectSubtitle(s) })
            }
            for o in wantedBuiltIn {
                let cc = o.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
                let forced = o.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
                let name = (SubtitleTrack.languageName(o.extendedLanguageTag ?? o.locale?.identifier) ?? o.displayName) + (forced ? " (Forced)" : cc ? " (CC)" : "")
                tracks.append(UIAction(title: name, state: selectedBuiltIn == o ? .on : .off) { [weak self] _ in self?.selectBuiltIn(o) })
            }
            var children: [UIMenuElement] = [UIMenu(title: "", options: .displayInline, children: tracks)]
            if canFindSubtitles {
                children.append(UIMenu(title: "", options: .displayInline, children: [
                    UIAction(title: "Find Subtitles Online…", image: UIImage(systemName: "magnifyingglass")) { [weak self] _ in self?.openSubtitleSearch() },
                ]))
            }
            let d = subtitles.delay
            let timing = UIMenu(title: "Timing", subtitle: d == 0 ? "In sync" : String(format: "%+.1f seconds", d), image: UIImage(systemName: "timer"), children: [
                UIAction(title: "Show Earlier (−0.5s)") { [weak self] _ in self?.nudge(-0.5) },
                UIAction(title: "Show Later (+0.5s)") { [weak self] _ in self?.nudge(0.5) },
                UIAction(title: "Earlier (−0.1s)") { [weak self] _ in self?.nudge(-0.1) },
                UIAction(title: "Later (+0.1s)") { [weak self] _ in self?.nudge(0.1) },
                UIAction(title: "Reset") { [weak self] _ in self?.nudge(nil) },
            ])
            let size = UIMenu(title: "Size", subtitle: subtitles.size.label, image: UIImage(systemName: "textformat.size"), children: SubtitleModel.Size.allCases.map { s in
                UIAction(title: s.label, state: subtitles.size == s ? .on : .off) { [weak self] _ in
                    self?.subtitles.size = s
                    UserDefaults.standard.set(s.rawValue, forKey: "subtitleSize")
                    self?.buildMenus()
                }
            })
            children.append(UIMenu(title: "", options: .displayInline, children: [timing, size]))
            menus.append(UIMenu(title: "Subtitles", image: UIImage(systemName: "captions.bubble"), children: children))
        }

        if info?.isAudio != true, item?.isLive != true, item?.type != "trailer" {
            // Audio: the sound track, plus Night Mode (softer explosions, clearer voices).
            var audioItems: [UIMenuElement] = []
            if let audio = info?.audio, audio.count > 1, !soundChanged {
                audioItems.append(UIMenu(title: "", options: .displayInline, children: audio.map { a in
                    UIAction(title: a.title ?? a.language ?? "Track \(a.index)", state: (selectedAudio ?? audio.first(where: { $0.isDefault == true })?.index) == a.index ? .on : .off) { [weak self] _ in
                        guard let self, let item = self.item else { return }
                        self.selectedAudio = a.index
                        self.load(item, stream: self.stream, audioIndex: a.index, burnSubtitle: nil, seekTo: self.position)
                    }
                }))
            }
            audioItems.append(UIAction(title: "Night Mode", subtitle: "Softer explosions, clearer voices", image: UIImage(systemName: "moon.fill"), state: nightMode ? .on : .off) { [weak self] _ in
                guard let self, let item = self.item else { return }
                self.nightMode.toggle()
                self.app?.show(self.nightMode ? "Night Mode on" : "Night Mode off")
                self.load(item, stream: self.stream, audioIndex: self.selectedAudio, burnSubtitle: nil, seekTo: self.position)
            })
            audioItems.append(UIAction(title: "Dialogue Boost", subtitle: "Voices clearer, without louder explosions", image: UIImage(systemName: "person.wave.2.fill"), state: dialogueBoost ? .on : .off) { [weak self] _ in
                guard let self, let item = self.item else { return }
                self.dialogueBoost.toggle()
                self.app?.show(self.dialogueBoost ? "Dialogue Boost on" : "Dialogue Boost off")
                self.load(item, stream: self.stream, audioIndex: self.selectedAudio, burnSubtitle: nil, seekTo: self.position)
            })
            // Volume Boost and Audio Delay, like Infuse. The server adjusts the sound, starting where you are.
            let boosts = [0, 50, 100, 150, 200, 250, 300]
            audioItems.append(UIMenu(title: "Volume Boost", subtitle: audioBoost > 0 ? "+\(audioBoost)%" : "Off", image: UIImage(systemName: "speaker.wave.3.fill"), children: boosts.map { v in
                UIAction(title: v == 0 ? "Off" : "+\(v)%", state: audioBoost == v ? .on : .off) { [weak self] _ in
                    guard let self, let item = self.item, self.audioBoost != v else { return }
                    self.audioBoost = v
                    self.app?.show(v == 0 ? "Volume Boost off" : "Volume Boost +\(v)%")
                    self.load(item, stream: self.stream, audioIndex: self.selectedAudio, burnSubtitle: nil, seekTo: self.position)
                }
            }))
            let delays = [-1000, -750, -500, -400, -300, -250, -200, -150, -100, -50, 0, 50, 100, 150, 200, 250, 300, 400, 500, 750, 1000]
            audioItems.append(UIMenu(title: "Audio Delay", subtitle: audioDelay == 0 ? "0 ms" : "\(audioDelay > 0 ? "+" : "")\(audioDelay) ms", image: UIImage(systemName: "waveform.badge.magnifyingglass"), children: [
                UIMenu(title: "If voices come before the lips move, pick + (sound later). If they come after, pick − (sound earlier).", options: .displayInline, children: delays.map { v in
                    UIAction(title: v == 0 ? "0 ms (in sync)" : "\(v > 0 ? "+" : "")\(v) ms", state: audioDelay == v ? .on : .off) { [weak self] _ in
                        guard let self, let item = self.item, self.audioDelay != v else { return }
                        self.audioDelay = v
                        self.app?.show(v == 0 ? "Audio Delay off" : "Audio Delay \(v > 0 ? "+" : "")\(v) ms")
                        self.load(item, stream: self.stream, audioIndex: self.selectedAudio, burnSubtitle: nil, seekTo: self.position)
                    }
                })
            ]))
            menus.append(UIMenu(title: "Audio", image: UIImage(systemName: nightMode ? "moon.fill" : audioBoost > 0 ? "speaker.wave.3.fill" : "speaker.wave.2"), children: audioItems))
        }

        // Sleep timer.
        let sleepTitle = sleepAt.map { "Sleep in \(max(1, Int($0.timeIntervalSinceNow / 60))) min" } ?? (sleepAfterThis ? "Sleep after this" : "Sleep Timer")
        var sleepChoices: [UIMenuElement] = [UIAction(title: "Off", state: sleepAt == nil && !sleepAfterThis ? .on : .off) { [weak self] _ in self?.setSleep(nil) }]
        if item?.isLive != true { sleepChoices.append(UIAction(title: item?.type == "episode" ? "End of This Episode" : "When This Ends", state: sleepAfterThis ? .on : .off) { [weak self] _ in self?.setSleep(-1) }) }
        for m in [15, 30, 45, 60, 90, 120] {
            sleepChoices.append(UIAction(title: m < 60 ? "\(m) minutes" : m == 60 ? "1 hour" : m == 90 ? "1½ hours" : "2 hours") { [weak self] _ in self?.setSleep(m) })
        }
        menus.append(UIMenu(title: sleepTitle, image: UIImage(systemName: "moon.zzz"), children: sleepChoices))

        // Live TV: watch the show on now from its beginning (when the provider offers catch-up).
        if item?.isLive == true, item?.catchup == true, let now = item?.now {
            menus.insert(UIAction(title: "Start Over", image: UIImage(systemName: "backward.end.fill")) { [weak self] _ in
                guard let self, let live = self.item else { return }
                var c = live
                c.source = "catchup"
                c.title = now.title ?? live.title
                c.now = now
                self.load(c)
            }, at: 0)
        }

        if item?.isLive == true, !favoriteChannels.isEmpty {
            menus.append(UIMenu(title: "Favorite Channels", image: UIImage(systemName: "star"), children: favoriteChannels.map { c in
                UIAction(title: "\(c.num)  \(c.name)", subtitle: c.now?.title) { [weak self] _ in self?.load(c.asItem) }
            }))
        }

        if item?.isLive == true, let ch = item?.channel {
            let title = recordingChannel == ch.id ? "Stop Recording" : "Record"
            let record = UIAction(title: title, image: UIImage(systemName: recordingChannel == ch.id ? "stop.circle.fill" : "record.circle")) { [weak self] _ in
                self?.recordCurrent()
            }
            menus.insert(record, at: 0)
        }

        // Watch Party: another Apple TV in the house can join and watch in step.
        if item?.isLive != true && info?.isAudio != true {
            if let code = partyCode, partyIsHost {
                menus.append(UIAction(title: "End Watch Party (\(code))", image: UIImage(systemName: "person.2.slash")) { [weak self] _ in self?.endParty() })
            } else if partyCode == nil {
                menus.append(UIAction(title: "Start Watch Party", image: UIImage(systemName: "person.2.fill")) { [weak self] _ in self?.startParty() })
            }
        }
        vc.transportBarCustomMenuItems = menus
    }

    private func nudge(_ amount: Double?) {
        if let amount { subtitles.delay = (subtitles.delay + amount * 10).rounded() / 10 } else { subtitles.delay = 0 }
        if let t = position { subtitles.update(time: t) }
        buildMenus()
    }

    // MARK: cleanup

    // MARK: telling the server what's playing (for smart-home webhooks and the poster frame)

    private var prerollFor: MediaItem?
    private var npState = ""            // "", playing, paused
    private var lastNowPlaying = Date.distantPast
    private var playStateObserver: NSKeyValueObservation?

    private struct NowPlayingReport: Encodable {
        let event: String
        let item: MediaItem?
        let position: Double
        let duration: Double
        let preroll: Bool
    }

    private func watchPlayState(_ p: AVPlayer) {
        playStateObserver = p.observe(\.timeControlStatus, options: [.new]) { [weak self] pl, _ in
            let status = pl.timeControlStatus
            Task { @MainActor in
                guard let self else { return }
                if status == .playing {
                    if self.npState == "" { self.tellServer("play") } else if self.npState == "paused" { self.tellServer("resume") }
                    self.npState = "playing"
                    self.liveKeepAlive(false)
                } else if status == .paused, self.npState == "playing" {
                    // A pause before the end means someone's there.
                    if let it = pl.currentItem, it.duration.seconds.isFinite, it.duration.seconds - it.currentTime().seconds > 5 { self.autoInARow = 0 }
                    self.npState = "paused"
                    self.tellServer("pause")
                    self.liveKeepAlive(true)
                }
            }
        }
    }

    private func tellServer(_ event: String) {
        guard let subject = item ?? prerollFor else { return }
        lastNowPlaying = Date()
        let pos = position ?? 0
        let dur = player?.currentItem?.duration.seconds ?? 0
        let report = NowPlayingReport(event: event, item: subject, position: pos.isFinite ? pos : 0,
                                      duration: inPreroll ? Double((subject.runtimeMin ?? 0) * 60) : (dur.isFinite ? dur : 0), preroll: inPreroll)
        Task { try? await API.shared.send("/api/nowplaying", report) }
    }

    // MARK: sleep timer

    private var sleepAt: Date?
    private var sleepAfterThis = false

    /// minutes: nil = off, -1 = when this ends.
    private func setSleep(_ minutes: Int?) {
        sleepAt = nil; sleepAfterThis = false
        if minutes == -1 { sleepAfterThis = true; app?.show("Stopping when this ends") }
        else if let m = minutes { sleepAt = Date().addingTimeInterval(Double(m) * 60); app?.show("Sleep timer: \(m) minutes") }
        else { app?.show("Sleep timer off") }
        buildMenus()
    }

    private func checkSleepTimer() {
        guard let at = sleepAt else { return }
        if at.timeIntervalSinceNow <= 0 {
            sleepAt = nil
            player?.pause()
            close?()
        } else if Int(at.timeIntervalSinceNow) % 60 == 0 {
            buildMenus() // keeps "Sleep in N min" up to date
        }
    }

    // MARK: live TV pause

    private var keepAliveTask: Task<Void, Never>?

    /// While live TV is paused, keep the channel (and its 2-hour rewind buffer) on at the server.
    private func liveKeepAlive(_ paused: Bool) {
        keepAliveTask?.cancel()
        guard paused, item?.isLive == true, let id = item?.channel?.id ?? item?.id else { return }
        keepAliveTask = Task {
            while !Task.isCancelled {
                try? await API.shared.send("/api/live/\(id)/keepalive")
                try? await Task.sleep(nanoseconds: 20_000_000_000)
            }
        }
    }

    private func teardownPlayer() {
        keepAliveTask?.cancel()
        playStateObserver = nil
        if let timeObserver, let player { player.removeTimeObserver(timeObserver) }
        timeObserver = nil
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
        statusObserver = nil
        player?.pause()
        player = nil
        shownActions = ""
        vc?.contextualActions = []
    }

    func stop() {
        if npState != "" { tellServer("stop") }
        npState = ""
        inPreroll = false
        afterPreroll = nil
        dropPrepared()
        reportStop()
        if partyIsHost { endParty() } else { partyTask?.cancel(); partyCode = nil }
        teardownPlayer()
        _vlc?.stop()
        app?.homeVersion += 1
        // The Apple TV home screen's top row (Continue Watching) refreshes with where you stopped.
        TVTopShelfContentProvider.topShelfContentDidChange()
    }
}

// MARK: - Subtitles drawn by PirateTV

@MainActor
final class SubtitleModel: ObservableObject {
    enum Size: String, CaseIterable {
        case small, medium, large, huge
        var label: String { rawValue.capitalized }
        var points: CGFloat { switch self { case .small: return 40; case .medium: return 50; case .large: return 62; case .huge: return 76 } }
    }

    struct Cue { let start: Double; let end: Double; let text: String }

    @Published var text = ""
    @Published var size: Size = Size(rawValue: UserDefaults.standard.string(forKey: "subtitleSize") ?? "") ?? .medium
    /// Positive = subtitles appear later, negative = earlier.
    @Published var delay: Double = 0
    private var cues: [Cue] = []

    func clear() { cues = []; text = "" }

    func load(vtt: String) {
        cues = SubtitleModel.parse(vtt)
        text = ""
    }

    func update(time: Double) {
        let t = time - delay
        let current = cues.filter { t >= $0.start && t < $0.end }.map(\.text).joined(separator: "\n")
        if current != text { text = current }
    }

    static func parse(_ vtt: String) -> [Cue] {
        var out: [Cue] = []
        let blocks = vtt.replacingOccurrences(of: "\r\n", with: "\n").components(separatedBy: "\n\n")
        for block in blocks {
            let lines = block.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
            guard let i = lines.firstIndex(where: { $0.contains("-->") }) else { continue }
            let parts = lines[i].components(separatedBy: "-->")
            guard parts.count == 2, let s = time(parts[0]), let e = time(parts[1].split(separator: " ").first.map(String.init) ?? parts[1]) else { continue }
            let text = lines[(i + 1)...].joined(separator: "\n")
                .replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
                .replacingOccurrences(of: "&amp;", with: "&").replacingOccurrences(of: "&lt;", with: "<").replacingOccurrences(of: "&gt;", with: ">")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            if !text.isEmpty { out.append(Cue(start: s, end: e, text: text)) }
        }
        return out.sorted { $0.start < $1.start }
    }

    private static func time(_ raw: String) -> Double? {
        let s = raw.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        let p = s.split(separator: ":").map(String.init)
        guard let last = p.last, let sec = Double(last) else { return nil }
        if p.count == 3, let h = Double(p[0]), let m = Double(p[1]) { return h * 3600 + m * 60 + sec }
        if p.count == 2, let m = Double(p[0]) { return m * 60 + sec }
        return sec
    }
}

struct SubtitleOverlay: View {
    @ObservedObject var model: SubtitleModel

    var body: some View {
        VStack {
            Spacer()
            if !model.text.isEmpty {
                Text(model.text)
                    .font(.system(size: model.size.points, weight: .semibold))
                    .multilineTextAlignment(.center)
                    .foregroundStyle(.white)
                    .shadow(color: .black, radius: 3, x: 0, y: 2)
                    .padding(.horizontal, 18).padding(.vertical, 8)
                    .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 10))
                    .padding(.bottom, 90)
                    .padding(.horizontal, 160)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .allowsHitTesting(false)
    }
}

struct AudioArtwork: View {
    let item: MediaItem
    @ObservedObject var lyrics: LyricsModel

    var body: some View {
        ZStack {
            // A soft, blurred copy of the cover fills the background, like Apple Music.
            RemoteImage(path: item.poster, width: 300, transparentWhileMissing: true)
                .frame(maxWidth: .infinity, maxHeight: .infinity).blur(radius: 90).opacity(0.5)
            Color.black.opacity(0.35)
            HStack(spacing: 80) {
                VStack(alignment: .leading, spacing: 22) {
                    RemoteImage(path: item.poster, width: 800, placeholder: item.displayTitle)
                        .frame(width: lyrics.showing ? 460 : 600, height: lyrics.showing ? 460 : 600)
                        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                        .shadow(color: .black.opacity(0.5), radius: 40, y: 20)
                    Text(item.displayTitle).font(.system(size: lyrics.showing ? 40 : 54, weight: .bold)).lineLimit(2)
                    if let a = item.artist { Text(a).font(Theme.ui(28)).foregroundStyle(Theme.soft) }
                }
                .frame(width: lyrics.showing ? 460 : 600, alignment: .leading)
                if lyrics.showing { LyricsView(lyrics: lyrics).frame(width: 980, height: 860) }
            }
            .animation(.easeInOut(duration: 0.35), value: lyrics.showing)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Theme.bg)
    }
}

/// Lyrics that follow the song: the line being sung is bright, the rest are dimmer.
@MainActor
final class LyricsModel: ObservableObject {
    struct Line: Hashable { let time: Double; let text: String }
    @Published var lines: [Line] = []
    @Published var plain: String?
    @Published var current = -1
    @Published var showing = false
    @Published var loading = false

    func reset() { lines = []; plain = nil; current = -1; loading = false }

    func update(time: Double) {
        guard !lines.isEmpty else { return }
        let i = (lines.lastIndex { $0.time <= time + 0.25 }) ?? -1
        if i != current { current = i }
    }
}

struct LyricsView: View {
    @ObservedObject var lyrics: LyricsModel

    var body: some View {
        Group {
            if !lyrics.lines.isEmpty {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 26) {
                            Spacer().frame(height: 300)
                            ForEach(Array(lyrics.lines.enumerated()), id: \.offset) { i, line in
                                Text(line.text.isEmpty ? "♪" : line.text)
                                    .font(Theme.ui(44, .bold))
                                    .foregroundStyle(.white.opacity(i == lyrics.current ? 1 : (i < lyrics.current ? 0.32 : 0.45)))
                                    .scaleEffect(i == lyrics.current ? 1.0 : 0.96, anchor: .leading)
                                    .blur(radius: abs(i - lyrics.current) > 3 ? 1.2 : 0)
                                    .id(i)
                            }
                            Spacer().frame(height: 400)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    .onChange(of: lyrics.current) { _, i in
                        withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(max(0, i), anchor: UnitPoint(x: 0, y: 0.38)) }
                    }
                    .animation(.easeInOut(duration: 0.3), value: lyrics.current)
                }
                .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.15), .init(color: .black, location: 0.85), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
            } else if let plain = lyrics.plain {
                ScrollView(showsIndicators: false) {
                    Text(plain).font(Theme.ui(34, .semibold)).lineSpacing(10).foregroundStyle(.white.opacity(0.85))
                        .frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 60)
                }
            } else if lyrics.loading {
                ProgressView()
            } else {
                Text("No lyrics found for this song.").font(Theme.ui(34, .semibold)).foregroundStyle(Theme.soft)
            }
        }
    }
}

// MARK: - Find subtitles online

struct SubtitleSearchView: View {
    @ObservedObject var model: PlayerModel
    @State private var results: [RemoteSubtitle]?
    @State private var error: String?
    @State private var downloading: String?
    @State private var language = UserDefaults.standard.string(forKey: "subtitleSearchLang") ?? "eng"
    @FocusState private var focusedLanguage: String?
    private let languages = [("eng", "English"), ("spa", "Spanish"), ("fre", "French"), ("ger", "German"), ("ita", "Italian"), ("por", "Portuguese"), ("jpn", "Japanese")]

    var body: some View {
        ZStack {
            // Solid background so the movie's info never shows through.
            Theme.bg.opacity(0.97).ignoresSafeArea()
            VStack(alignment: .leading, spacing: 24) {
                HStack {
                    Text("Find Subtitles").font(Theme.ui(52, .bold))
                    Spacer()
                    Button("Close") { model.closeSubtitleSearch() }
                }
                Text(model.item?.seriesTitle ?? model.item?.displayTitle ?? "").font(.headline).foregroundStyle(Theme.dim)
                HStack(spacing: 16) {
                    ForEach(languages, id: \.0) { code, name in
                        Button(name) {
                            language = code
                            UserDefaults.standard.set(code, forKey: "subtitleSearchLang")
                            Task { await search() }
                        }
                        .buttonStyle(.bordered)
                        .tint(language == code ? Theme.accent : nil)
                        .focused($focusedLanguage, equals: code)
                    }
                }
                .focusSection()

                Group {
                    if let error {
                        Text(error).foregroundStyle(Theme.live)
                    } else if let results {
                        if results.isEmpty {
                            Text("Nothing found in this language. Try another one above.").foregroundStyle(Theme.dim)
                        } else {
                            ScrollView(.vertical) {
                                LazyVStack(alignment: .leading, spacing: 12) {
                                    ForEach(results) { r in row(r) }
                                }
                                .padding(.vertical, 10)
                            }
                            .focusSection()
                        }
                    } else {
                        ProgressView().frame(maxWidth: .infinity, minHeight: 200)
                    }
                }
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 120)
            .padding(.vertical, 70)
        }
        .task {
            focusedLanguage = language
            await search()
        }
    }

    private func row(_ r: RemoteSubtitle) -> some View {
        Button {
            Task { await download(r) }
        } label: {
            HStack(spacing: 20) {
                VStack(alignment: .leading, spacing: 6) {
                    Text(r.name ?? "Subtitle").font(.callout.weight(.semibold)).lineLimit(1)
                    Text([r.format?.uppercased(), r.downloads.map { "\($0) downloads" }, r.hearingImpaired == true ? "For the hard of hearing (SDH)" : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Theme.dim)
                }
                Spacer()
                if downloading == r.id { ProgressView() }
            }
            .padding(.horizontal, 20).padding(.vertical, 12)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .disabled(downloading != nil)
    }

    private func download(_ r: RemoteSubtitle) async {
        downloading = r.id
        defer { downloading = nil }
        do {
            let track: SubtitleTrack = try await API.shared.post("/api/subtitles/download", [
                "key": AnyCodable(model.item?.id ?? ""), "fileId": AnyCodable(r.id),
                "lang": AnyCodable(language), "title": AnyCodable(r.name ?? ""),
            ])
            model.addDownloadedSubtitle(track)
            model.closeSubtitleSearch()
        } catch {
            self.error = error.localizedDescription
        }
    }

    func search() async {
        results = nil
        error = nil
        guard model.item != nil else { return }
        do { results = try await API.shared.get("/api/subtitles/search?\(model.subtitleSearchQuery)&lang=\(language)") }
        catch { self.error = error.localizedDescription }
    }
}

// MARK: - Resume or Start Over

struct ResumePrompt: View {
    let ask: PlayerModel.ResumeAsk
    var cancel: () -> Void

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(path: ask.item.backdrop ?? ask.item.thumb, width: 1920)
                .frame(width: 1920, height: 1080).clipped()
                .overlay(LinearGradient(colors: [.black.opacity(0.25), .black.opacity(0.9)], startPoint: .top, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 26) {
                if let logo = ask.item.logo {
                    RemoteImage(path: logo, width: 800, contentMode: .fit, transparentWhileMissing: true)
                        .frame(maxWidth: 520, maxHeight: 170, alignment: .bottomLeading)
                } else {
                    Text(ask.item.seriesTitle ?? ask.item.displayTitle).font(Theme.ui(56, .bold))
                }
                if ask.item.type == "episode" {
                    Text("\(ask.item.episodeLabel ?? "") \(ask.item.displayTitle)").font(Theme.meta).foregroundStyle(Theme.soft)
                }
                VStack(alignment: .leading, spacing: 18) {
                    Button { ask.answer(true) } label: {
                        Label("Resume from \(ResumePrompt.clock(ask.seconds))", systemImage: "play.fill").frame(width: 520, alignment: .leading)
                    }
                    Button { ask.answer(false) } label: {
                        Label("Start Over", systemImage: "arrow.counterclockwise").frame(width: 520, alignment: .leading)
                    }
                }
                .font(Theme.ui(28, .semibold))
            }
            .padding(.leading, 120).padding(.bottom, 130)
        }
        .ignoresSafeArea()
        .onExitCommand { cancel() }
    }

    static func clock(_ s: Double) -> String {
        let t = Int(s)
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, (t % 3600) / 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }
}

// MARK: - Live TV controls

extension PlayerModel {
    var usesLiveControls: Bool { item?.isLive == true }
    var liveChannels: [Channel] { favoriteChannels.isEmpty ? channels : favoriteChannels + channels.filter { !$0.favorite } }
    var currentChannelId: String? { item?.channel?.id ?? item?.id }
    var isPaused: Bool { (player?.rate ?? 1) == 0 }

    func switchTo(_ c: Channel) {
        guard c.id != currentChannelId else { return }
        load(c.asItem)
    }

    func changeChannelBy(_ step: Int) {
        guard let id = currentChannelId, !channels.isEmpty else { return }
        let i = channels.firstIndex { $0.id == id } ?? 0
        let next = channels[(i + step + channels.count) % channels.count]
        app?.show("\(next.num)  \(next.name)")
        load(next.asItem)
    }

    func togglePause() {
        guard let p = player else { return }
        if p.rate == 0 {
            p.play()
            // Live TV kept going while paused: you're now that much behind (the Live button shows).
            if let at = pausedAt, usesLiveControls { liveBehind += Date().timeIntervalSince(at) }
            pausedAt = nil
        } else {
            p.pause()
            pausedAt = Date()
        }
        objectWillChange.send()
    }

    func goLive() {
        guard let p = player, let end = p.currentItem?.seekableTimeRanges.last?.timeRangeValue.end else { return }
        p.seek(to: end) { _ in p.play() }
        liveBehind = 0
        pausedAt = nil
    }

    func skip(_ seconds: Double) {
        guard let p = player else { return }
        var t = max(0, p.currentTime().seconds + seconds)
        // Live TV: stay inside what's been saved so far (up to about 3 hours back) and not past "now".
        if let r = p.currentItem?.seekableTimeRanges.last?.timeRangeValue {
            t = min(max(t, r.start.seconds + 1), r.end.seconds)
        }
        p.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero) { _ in p.play() }
    }

    /// Record what's on — or, if it's already recording, stop.
    func recordCurrent() {
        guard let ch = item?.channel else { return }
        Task { @MainActor in
            do {
                if recordingChannel == ch.id {
                    try await API.shared.stopRecording(channelId: ch.id)
                    recordingChannel = nil
                    showRecBadge = false
                    app?.show("Recording stopped — it's in the DVR tab")
                } else {
                    try await API.shared.recordNow(channelId: ch.id)
                    recordingChannel = ch.id
                    flashRecBadge()
                    app?.show("Recording \(item?.displayTitle ?? ch.name ?? "")")
                }
                buildMenus()
            } catch { app?.show(error.localizedDescription) }
        }
    }

    func toggleFavoriteChannel() {
        guard let id = currentChannelId, let i = channels.firstIndex(where: { $0.id == id }) else { return }
        let on = !channels[i].favorite
        channels[i].favorite = on
        objectWillChange.send()
        Task { try? await API.shared.setFavoriteChannel(id, on); app?.show(on ? "Added to favorites" : "Removed from favorites") }
    }

    var isFavoriteChannel: Bool { channels.first { $0.id == currentChannelId }?.favorite == true }

    func startOver() {
        guard let live = item, live.catchup == true, let now = live.now else { return }
        var c = live
        c.source = "catchup"
        c.title = now.title ?? live.title
        load(c)
    }

    /// Subtitle choices for the live Audio & Subtitles menu (captions inside the stream).
    var liveCaptionChoices: [(title: String, on: Bool, pick: () -> Void)] {
        var out: [(title: String, on: Bool, pick: () -> Void)] = [("Off", selectedBuiltIn == nil && selectedSubtitle == nil, { [weak self] in self?.selectSubtitle(nil) })]
        for o in wantedBuiltIn {
            let cc = o.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility)
            out.append(((SubtitleTrack.languageName(o.extendedLanguageTag ?? o.locale?.identifier) ?? o.displayName) + (cc ? " (CC)" : ""), selectedBuiltIn == o, { [weak self] in self?.selectBuiltIn(o) }))
        }
        return out
    }
}

/// The live TV overlay: channel info at the top; buttons, the show's progress and a strip of
/// channels at the bottom. Click to show it; Back hides it. Double-click left/right changes channel.
struct LiveControls: View {
    @ObservedObject var model: PlayerModel
    @State private var shown = false
    @State private var hideTask: Task<Void, Never>?
    @State private var lastMove: (dir: MoveCommandDirection, at: Date)?
    @FocusState private var catcherFocused: Bool
    @FocusState private var focusedRow: Row?
    @State private var paused = false
    @State private var clock = Date()
    private enum Row: Hashable { case buttons, channels }

    var body: some View {
        ZStack {
            if shown {
                overlay.transition(.opacity)
            } else {
                // An invisible full-screen button that catches the remote while the controls are hidden.
                Button { show() } label: { Color.clear.frame(maxWidth: .infinity, maxHeight: .infinity) }
                    .buttonStyle(CatcherStyle())
                    .focused($catcherFocused)
                    .onMoveCommand { dir in moved(dir) }
                    .onPlayPauseCommand { model.togglePause(); show() }
            }
        }
        .animation(.easeInOut(duration: 0.25), value: shown)
        .onAppear { catcherFocused = true; show() }
        .onReceive(Timer.publish(every: 15, on: .main, in: .common).autoconnect()) { clock = $0 }
    }

    private struct CatcherStyle: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label.contentShape(Rectangle()) }
    }

    private func moved(_ dir: MoveCommandDirection) {
        // Double-click left/right: previous/next channel. Up/down shows the controls.
        if dir == .left || dir == .right {
            if let last = lastMove, last.dir == dir, Date().timeIntervalSince(last.at) < 0.5 {
                lastMove = nil
                model.changeChannelBy(dir == .left ? -1 : 1)
            } else {
                lastMove = (dir, Date())
            }
        } else {
            show()
        }
    }

    private func show() {
        shown = true
        scheduleHide()
    }

    private func scheduleHide() {
        hideTask?.cancel()
        hideTask = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            if !Task.isCancelled && !model.isPaused { hide() }
        }
    }

    private func hide() {
        hideTask?.cancel()
        shown = false
        DispatchQueue.main.async { catcherFocused = true }
    }

    private var item: MediaItem? { model.item }

    private var overlay: some View {
        // Uses the whole screen: channel info pinned to the very top, controls and channels to the very bottom.
        VStack(spacing: 0) {
            topCard
            Spacer(minLength: 0)
            bottom
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onExitCommand { hide() }
        .onPlayPauseCommand { model.togglePause(); paused = model.isPaused; scheduleHide() }
    }

    // MARK: top

    private var topCard: some View {
        HStack(spacing: 26) {
            logoTile(item?.channel?.logo, name: item?.channel?.name, size: CGSize(width: 150, height: 96))
            VStack(alignment: .leading, spacing: 6) {
                HStack(spacing: 10) {
                    Circle().fill(Theme.live).frame(width: 10, height: 10)
                    Text("LIVE").font(Theme.ui(20, .heavy)).foregroundStyle(Theme.live)
                    Text([item?.channel?.num, item?.channel?.name].compactMap { $0 }.joined(separator: "  ")).font(Theme.ui(22, .semibold)).foregroundStyle(Theme.soft)
                }
                Text(item?.now?.title ?? item?.channel?.name ?? "Live TV").font(Theme.ui(34, .bold)).lineLimit(1)
                if let d = item?.now?.desc, !d.isEmpty {
                    Text(d).font(Theme.ui(21)).foregroundStyle(Theme.soft).lineLimit(2).frame(maxWidth: 1100, alignment: .leading)
                }
            }
            Spacer()
            VStack(alignment: .trailing, spacing: 6) {
                Text(clock.formatted(date: .omitted, time: .shortened)).font(Theme.ui(30, .semibold))
                if let next = item?.next?.title { Text("Next: \(next)").font(Theme.ui(20)).foregroundStyle(Theme.dim).lineLimit(1) }
            }
        }
        .padding(.horizontal, 30).padding(.vertical, 20)
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(Color.black.opacity(0.72)))
        .background(RoundedRectangle(cornerRadius: 26, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
        .overlay(RoundedRectangle(cornerRadius: 26, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
        .padding(.horizontal, 40).padding(.top, 24)
    }

    // MARK: bottom

    private var bottom: some View {
        VStack(alignment: .leading, spacing: 22) {
            HStack(spacing: 16) {
                // Rewind / pause / forward: live TV keeps the last few hours, so you can go back.
                Button { model.skip(-10); scheduleHide() } label: { Image(systemName: "gobackward.10") }
                    .buttonStyle(LivePillStyle())
                Button { model.togglePause(); paused = model.isPaused; scheduleHide() } label: { Image(systemName: paused ? "play.fill" : "pause.fill") }
                    .buttonStyle(LivePillStyle())
                Button { model.skip(10); scheduleHide() } label: { Image(systemName: "goforward.10") }
                    .buttonStyle(LivePillStyle())
                // Back to what's on right now (after pausing or rewinding).
                Button { model.goLive(); scheduleHide() } label: {
                    Label(model.liveBehind > 15 ? "Go Live" : "Live", systemImage: "dot.radiowaves.left.and.right")
                }
                .buttonStyle(LivePillStyle(tint: Theme.live))
                Menu {
                    ForEach(Array(model.liveCaptionChoices.enumerated()), id: \.offset) { _, c in
                        Button { c.pick(); scheduleHide() } label: { if c.on { Label(c.title, systemImage: "checkmark") } else { Text(c.title) } }
                    }
                } label: { Label("Audio & Subtitles", systemImage: "captions.bubble") }
                    .buttonStyle(LivePillStyle())
                    .focused($focusedRow, equals: .buttons)
                Button { model.recordCurrent(); scheduleHide() } label: {
                    Label(model.isRecordingThis ? "Stop Recording" : "Record", systemImage: model.isRecordingThis ? "stop.circle.fill" : "record.circle")
                }
                .buttonStyle(LivePillStyle(tint: model.isRecordingThis ? Theme.live : nil))
                if item?.catchup == true {
                    Button { model.startOver(); hide() } label: { Label("Start Over", systemImage: "backward.end.fill") }
                        .buttonStyle(LivePillStyle())
                }
                Button { model.toggleFavoriteChannel(); scheduleHide() } label: {
                    Label(model.isFavoriteChannel ? "Favorite" : "Add to Favorites", systemImage: model.isFavoriteChannel ? "star.fill" : "star")
                }
                .buttonStyle(LivePillStyle())
                progress
            }
            .focusSection()

            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(spacing: 22) {
                        ForEach(model.liveChannels) { c in
                            Button { model.switchTo(c); scheduleHide() } label: { channelCard(c) }
                                .buttonStyle(ChannelCardStyle(current: c.id == model.currentChannelId))
                                .id(c.id)
                                .onFocusChange { if $0 { scheduleHide() } }
                        }
                    }
                    .padding(.trailing, 60).padding(.vertical, 14)
                }
                .scrollClipDisabled()
                .frame(height: 130) // a sideways list would otherwise stretch to fill the screen and push everything up
                .onMoveCommand { dir in
                    // Up from the channels always goes to the buttons row.
                    if dir == .up { focusedRow = .buttons; scheduleHide() }
                }
                .onAppear { if let id = model.currentChannelId { proxy.scrollTo(id, anchor: .leading) } }
            }
            .focusSection()
        }
        .padding(.top, 26)
        .padding(.bottom, 34)
        .padding(.leading, 40)
        .frame(maxWidth: .infinity, alignment: .leading)
        // A solid dark panel so the buttons and channels are easy to read over any picture.
        .background(
            ZStack {
                Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark)
                Rectangle().fill(Color.black.opacity(0.7))
            }
            .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.12)], startPoint: .top, endPoint: .bottom))
        )
    }

    private var progress: some View {
        let now = item?.now
        let frac: Double = {
            guard let n = now, n.stop > n.start else { return 1 }
            return min(1, max(0, (Date().timeIntervalSince1970 * 1000 - n.start) / (n.stop - n.start)))
        }()
        return VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 14) {
                GeometryReader { g in
                    ZStack(alignment: .leading) {
                        Capsule().fill(Color.white.opacity(0.2))
                        Capsule().fill(Color.white).frame(width: g.size.width * frac)
                    }
                }
                .frame(height: 8)
                Text(model.liveBehind > 15 ? "-\(ResumePrompt.clock(model.liveBehind))" : "LIVE")
                    .font(Theme.ui(18, .heavy))
                    .padding(.horizontal, 12).padding(.vertical, 5)
                    .background(Capsule().fill(model.liveBehind > 15 ? Color.white.opacity(0.25) : Theme.live))
            }
            if let n = now {
                HStack {
                    Text(Date(timeIntervalSince1970: n.start / 1000).formatted(date: .omitted, time: .shortened))
                    Spacer()
                    Text(Date(timeIntervalSince1970: n.stop / 1000).formatted(date: .omitted, time: .shortened))
                }
                .font(Theme.ui(18)).foregroundStyle(Theme.dim)
                .padding(.trailing, 90)
            }
        }
        .padding(.horizontal, 26).padding(.vertical, 14)
        .background(Capsule().fill(Color.black.opacity(0.45)))
        .frame(maxWidth: .infinity)
        .padding(.trailing, 40)
    }

    private func channelCard(_ c: Channel) -> some View {
        HStack(spacing: 18) {
            logoTile(c.logo, name: c.name, size: CGSize(width: 110, height: 70))
            VStack(alignment: .leading, spacing: 4) {
                HStack(spacing: 6) {
                    if c.id == model.currentChannelId { Image(systemName: "play.fill").font(.system(size: 16)) }
                    Text(c.name).font(Theme.ui(22, .semibold)).lineLimit(1)
                }
                Text(c.now?.title ?? "No guide info").font(Theme.ui(20)).opacity(0.7).lineLimit(1)
            }
            .frame(width: 230, alignment: .leading)
        }
        .padding(14)
    }

    private func logoTile(_ logo: String?, name: String?, size: CGSize) -> some View {
        ZStack {
            RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Color.white.opacity(0.1))
            // The channel's initials show until (or instead of, if it won't load) its logo.
            Text(String((name ?? "TV").prefix(2)).uppercased()).font(.system(size: size.height * 0.36, weight: .bold)).foregroundStyle(.white.opacity(0.8))
            if let logo {
                RemoteImage(path: logo, width: 300, contentMode: .fit, transparentWhileMissing: true).padding(10)
            }
        }
        .frame(width: size.width, height: size.height)
    }
}

struct LivePillStyle: ButtonStyle {
    var tint: Color? = nil
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, tint: tint) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color?
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(Theme.ui(22, .semibold))
                .padding(.horizontal, 24).frame(height: 58)
                .foregroundStyle(focused ? Color.black : .white)
                .background(Capsule().fill(focused ? Color.white : (tint ?? Color.white).opacity(tint == nil ? 0.14 : 0.85)))
                .overlay(Capsule().strokeBorder(Color.white.opacity(focused ? 0 : 0.12), lineWidth: 1))
                .scaleEffect(focused ? 1.05 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct ChannelCardStyle: ButtonStyle {
    let current: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, current: current) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let current: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : .white)
                .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(focused ? Color.white : Color.black.opacity(0.45)))
                .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white.opacity(current && !focused ? 0.8 : 0.12), lineWidth: current ? 3 : 1))
                .scaleEffect(focused ? 1.05 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}


/// After a movie: "Up next for you" with one title from your library, Play or Close.
struct SuggestionCard: View {
    let item: MediaItem
    var play: () -> Void
    var close: () -> Void
    @FocusState private var onPlay: Bool

    var body: some View {
        ZStack {
            Color.black.opacity(0.6).ignoresSafeArea()
            HStack(spacing: 50) {
                RemoteImage(path: item.backdrop ?? item.thumb ?? item.poster, width: 900)
                    .frame(width: 720, height: 405)
                    .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
                VStack(alignment: .leading, spacing: 18) {
                    Text("Up next for you").font(Theme.ui(22, .semibold)).foregroundStyle(Theme.accent)
                    Text(item.displayTitle).font(Theme.display(54)).foregroundStyle(.white).lineLimit(2).minimumScaleFactor(0.6)
                    if let o = item.overview, !o.isEmpty {
                        Text(o).font(Theme.ui(22)).foregroundStyle(Theme.soft).lineLimit(3)
                    }
                    HStack(spacing: 16) {
                        Button(action: play) { Label("Play", systemImage: "play.fill") }
                            .buttonStyle(BannerButtonStyle(primary: true))
                            .focused($onPlay)
                        Button("Close", action: close)
                            .buttonStyle(BannerButtonStyle(primary: false))
                    }
                    .padding(.top, 8)
                }
                .frame(width: 760, alignment: .leading)
            }
            .padding(44)
            .background(RoundedRectangle(cornerRadius: 40, style: .continuous).fill(Color(red: 0.07, green: 0.075, blue: 0.105)))
        }
        .onAppear { DispatchQueue.main.async { onPlay = true } }
        .onExitCommand(perform: close)
    }
}
