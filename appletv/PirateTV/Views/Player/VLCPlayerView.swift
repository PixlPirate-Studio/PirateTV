import SwiftUI
import UIKit
import TVVLCKit
import AVKit
import CoreMedia

/// VLC's player (the same engine iPlayTV's "Advanced Player" and Dusk use). PirateTV switches to it
/// only for videos the Apple TV's own player can't play as they are: HEVC live channels, MKV/WebM
/// files from add-ons and torrents, and Jellyfin movies with DTS/TrueHD sound or AV1/VP9 video.
/// Your server then doesn't have to convert anything, so they start faster and keep full quality.
@MainActor
final class VLCPlayback: ObservableObject {
    let view = UIView()
    private(set) var player = VLCMediaPlayer()
    @Published var time: Double = 0          // seconds
    @Published var length: Double = 0        // seconds (0 for live)
    @Published var playing = false
    @Published var buffering = true
    @Published var failed = false
    var onEnd: (() -> Void)?
    var onFail: (() -> Void)?
    var onTick: ((Double) -> Void)?
    private var timer: Timer?
    private var endedSent = false
    private var pickedAudio = false
    /// Subtitles were asked for when this video started; otherwise VLC starts with them off.
    private var wantsSubs = false
    private var startedAt = Date()

    init() {
        view.backgroundColor = .black
        player.drawable = view
    }

    func open(url: URL, headers: [String: String], start: Double, subtitles: [URL]) {
        stop()
        player = VLCMediaPlayer()
        player.drawable = view
        let media = VLCMedia(url: url)
        media.addOption(":network-caching=1500")
        for (k, v) in headers {
            switch k.lowercased() {
            case "user-agent": media.addOption(":http-user-agent=\(v)")
            case "referer": media.addOption(":http-referrer=\(v)")
            default: break
            }
        }
        if start > 1 { media.addOption(":start-time=\(Int(start))") }
        player.media = media
        for s in subtitles { player.addPlaybackSlave(s, type: .subtitle, enforce: false) }
        time = start
        length = 0
        failed = false
        buffering = true
        endedSent = false
        pickedAudio = false
        wantsSubs = !subtitles.isEmpty
        startedAt = Date()
        player.play()
        timer = Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.poll() }
        }
    }

    private func poll() {
        let state = player.state
        let t = Double(player.time.intValue) / 1000
        if t > 0 { time = t }
        let len = Double(player.media?.length.intValue ?? 0) / 1000
        if len > 0 { length = len }
        playing = player.isPlaying
        // Several sound tracks: play the English one (once, as soon as VLC knows the tracks).
        if !pickedAudio && playing {
            pickedAudio = true
            let tracks = audioTracks
            if tracks.count > 1, let eng = tracks.first(where: { $0.1.localizedCaseInsensitiveContains("english") || $0.1.lowercased().contains("[en") || $0.1.lowercased().hasSuffix("eng") }),
               eng.0 != player.currentAudioTrackIndex { player.currentAudioTrackIndex = eng.0 }
            // Captions start off (some files mark a subtitle as "on by default").
            if !wantsSubs { player.currentVideoSubTitleIndex = -1 }
            matchTV()
        }
        buffering = state == .opening || state == .buffering && !player.isPlaying || (time == 0 && Date().timeIntervalSince(startedAt) < 30 && !player.isPlaying)
        if state == .ended, !endedSent { endedSent = true; onEnd?() }
        if state == .error, !failed { failed = true; onFail?() }
        onTick?(time)
    }

    func toggle() { player.isPlaying ? player.pause() : player.play() }

    func jump(_ seconds: Double) {
        guard length > 0 else { return }
        seek(to: min(max(0, time + seconds), max(0, length - 2)))
    }

    func seek(to seconds: Double) {
        player.time = VLCTime(int: Int32(seconds * 1000))
        time = seconds
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        if player.media != nil { player.stop() }
        Self.displayManager?.preferredDisplayCriteria = nil
    }

    /// Like Apple's player does: ask the TV to switch to the video's frame rate (24p films stop
    /// juddering). Only happens when "Match Content › Frame Rate" is on in the Apple TV's settings.
    private func matchTV() {
        guard let info = player.media?.tracksInformation as? [[String: Any]],
              let v = info.first(where: { ($0[VLCMediaTracksInformationType] as? String) == VLCMediaTracksInformationTypeVideo }) else { return }
        let num = (v[VLCMediaTracksInformationFrameRate] as? NSNumber)?.doubleValue ?? 0
        let den = (v[VLCMediaTracksInformationFrameRateDenominator] as? NSNumber)?.doubleValue ?? 1
        let fps = den > 0 ? num / den : 0
        guard fps >= 23, fps <= 61 else { return }
        let w = (v[VLCMediaTracksInformationVideoWidth] as? NSNumber)?.int32Value ?? 1920
        let h = (v[VLCMediaTracksInformationVideoHeight] as? NSNumber)?.int32Value ?? 1080
        var fd: CMVideoFormatDescription?
        CMVideoFormatDescriptionCreate(allocator: nil, codecType: kCMVideoCodecType_HEVC, width: w, height: h, extensions: nil, formatDescriptionOut: &fd)
        guard let fd else { return }
        Self.displayManager?.preferredDisplayCriteria = AVDisplayCriteria(refreshRate: Float(fps), formatDescription: fd)
    }

    private static var displayManager: AVDisplayManager? {
        UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.flatMap(\.windows).first?.avDisplayManager
    }

    // Tracks, as (VLC's number, name).
    var audioTracks: [(Int32, String)] { zip(player.audioTrackIndexes, player.audioTrackNames).compactMap { i, n in (i as? NSNumber).map { ($0.int32Value, "\(n)") } }.filter { $0.0 >= 0 } }
    var subtitleTracks: [(Int32, String)] { zip(player.videoSubTitlesIndexes, player.videoSubTitlesNames).compactMap { i, n in (i as? NSNumber).map { ($0.int32Value, "\(n)") } }.filter { $0.0 >= 0 } }
    var currentAudio: Int32 { player.currentAudioTrackIndex }
    var currentSubtitle: Int32 { player.currentVideoSubTitleIndex }
    func setAudio(_ i: Int32) { player.currentAudioTrackIndex = i }
    func setSubtitle(_ i: Int32) { player.currentVideoSubTitleIndex = i }
}

/// The VLC video on screen.
private struct VLCVideo: UIViewRepresentable {
    let view: UIView
    func makeUIView(context: Context) -> UIView { view }
    func updateUIView(_ uiView: UIView, context: Context) {}
}

/// Full-screen VLC player with PirateTV's own simple controls:
/// click = play/pause (or Skip Intro when it shows), left/right = back/forward 10 s
/// (on live TV: previous/next channel), down = audio and subtitles, Menu = hide controls / close.
struct VLCPlayerView: View {
    @ObservedObject var vlc: VLCPlayback
    @ObservedObject var model: PlayerModel
    @State private var showControls = true
    @State private var hideTask: Task<Void, Never>?
    @State private var menu: Menu?
    @FocusState private var focused: Bool

    private enum Menu: Identifiable { case main, audio, subtitles; var id: Int { hashValue } }

    private var isLive: Bool { model.item?.isLive == true }
    private var segment: Segment? { model.vlcSegment(at: vlc.time) }

    var body: some View {
        ZStack {
            VLCVideo(view: vlc.view).ignoresSafeArea()
            if vlc.buffering && !vlc.failed { ProgressView().scaleEffect(1.4) }
            if showControls || !vlc.playing { controls.transition(.opacity) }
            if let seg = segment {
                VStack {
                    Spacer()
                    HStack {
                        Spacer()
                        Label(seg.type == "outro" && model.hasNext ? "Click for Next Episode" : "Click to \(model.skipTitle(seg))", systemImage: "forward.fill")
                            .font(.headline)
                            .padding(.horizontal, 26).padding(.vertical, 14)
                            .background(.white, in: Capsule())
                            .foregroundStyle(.black)
                    }
                }
                .padding(.horizontal, 80).padding(.bottom, showControls ? 210 : 80)
                .allowsHitTesting(false)
            }
        }
        .animation(.easeInOut(duration: 0.25), value: showControls)
        // One invisible button catches the remote.
        .overlay {
            Button(action: select) { Color.clear }
                .buttonStyle(InvisibleStyle())
                .focused($focused)
                .onMoveCommand(perform: move)
                .onPlayPauseCommand { vlc.toggle(); flash() }
                .onExitCommand {
                    if showControls && vlc.playing { showControls = false } else { model.close?() }
                }
        }
        .onAppear { focused = true; flash() }
        .confirmationDialog(dialogTitle, isPresented: Binding(get: { menu != nil }, set: { if !$0 { menu = nil } }), titleVisibility: .visible) {
            dialogButtons
        }
    }

    // MARK: remote

    private func select() {
        if let seg = segment {
            if seg.type == "outro" && model.hasNext { model.userNext() } else { vlc.seek(to: seg.end) }
            return
        }
        vlc.toggle()
        flash()
    }

    private func move(_ dir: MoveCommandDirection) {
        switch dir {
        case .left: isLive ? model.changeChannel(by: -1) : vlc.jump(-10)
        case .right: isLive ? model.changeChannel(by: 1) : vlc.jump(10)
        case .down: menu = .main
        default: break
        }
        flash()
    }

    private func flash() {
        showControls = true
        hideTask?.cancel()
        hideTask = Task {
            try? await Task.sleep(nanoseconds: 4_000_000_000)
            if !Task.isCancelled && vlc.playing { showControls = false }
        }
    }

    // MARK: controls

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            Spacer()
            Text(model.item?.displayTitle ?? "").font(.title2.weight(.bold)).lineLimit(1)
            if let sub = model.vlcSubtitleLine { Text(sub).font(.headline).foregroundStyle(.white.opacity(0.75)).lineLimit(1) }
            if isLive {
                HStack(spacing: 14) {
                    Label("LIVE", systemImage: "dot.radiowaves.left.and.right").font(.callout.weight(.heavy))
                        .padding(.horizontal, 14).padding(.vertical, 6).background(Theme.live, in: Capsule())
                    Text("◀ ▶ change channel  ·  ▼ audio & subtitles").font(.callout).foregroundStyle(.white.opacity(0.7))
                }
            } else {
                GeometryReader { geo in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.25))
                        Capsule().fill(.white).frame(width: vlc.length > 0 ? geo.size.width * min(1, vlc.time / vlc.length) : 0)
                    }
                }
                .frame(height: 8)
                HStack {
                    Text(clock(vlc.time))
                    Spacer()
                    Text("◀ ▶ 10 s  ·  ▼ audio & subtitles").foregroundStyle(.white.opacity(0.6))
                    Spacer()
                    Text(vlc.length > 0 ? "-" + clock(max(0, vlc.length - vlc.time)) : "")
                }
                .font(.callout.monospacedDigit())
            }
        }
        .padding(.horizontal, 80).padding(.bottom, 60)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
        .background(LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom).ignoresSafeArea())
        .allowsHitTesting(false)
    }

    private func clock(_ s: Double) -> String {
        let t = Int(max(0, s))
        return t >= 3600 ? String(format: "%d:%02d:%02d", t / 3600, t / 60 % 60, t % 60) : String(format: "%d:%02d", t / 60, t % 60)
    }

    // MARK: audio & subtitles

    private var dialogTitle: String {
        switch menu {
        case .audio: return "Audio"
        case .subtitles: return "Subtitles"
        default: return model.item?.displayTitle ?? ""
        }
    }

    @ViewBuilder private var dialogButtons: some View {
        switch menu {
        case .audio:
            ForEach(vlc.audioTracks, id: \.0) { i, name in
                Button((i == vlc.currentAudio ? "✓ " : "") + name) { vlc.setAudio(i); menu = nil }
            }
        case .subtitles:
            Button((vlc.currentSubtitle < 0 ? "✓ " : "") + "Off") { vlc.setSubtitle(-1); menu = nil }
            ForEach(vlc.subtitleTracks, id: \.0) { i, name in
                Button((i == vlc.currentSubtitle ? "✓ " : "") + name) { vlc.setSubtitle(i); menu = nil }
            }
        default:
            Button("Audio") { Task { menu = nil; try? await Task.sleep(nanoseconds: 300_000_000); menu = .audio } }
            Button("Subtitles") { Task { menu = nil; try? await Task.sleep(nanoseconds: 300_000_000); menu = .subtitles } }
            if model.hasNext && !isLive { Button("Next Episode") { model.userNext() } }
            if !isLive { Button("Start Over") { vlc.seek(to: 0) } }
            if !isLive {
                if let code = model.partyCode, model.partyIsHost { Button("End Watch Party (\(code))") { model.endParty() } }
                else if model.partyCode == nil { Button("Start Watch Party") { model.startParty() } }
            }
            Button("Use Apple's Player Instead") { model.leaveVLC() }
            Button("Close", role: .cancel) { menu = nil }
        }
    }
}

/// A full-screen button with no look of its own (it's only there to receive the remote's presses).
private struct InvisibleStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.contentShape(Rectangle())
    }
}
