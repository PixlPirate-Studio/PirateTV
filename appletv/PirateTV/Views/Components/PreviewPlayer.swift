import SwiftUI
import AVFoundation

/// A muted video layer with no controls — used for banner trailers and live previews.
struct PreviewPlayer: UIViewRepresentable {
    let player: AVPlayer

    func makeUIView(context: Context) -> PlayerLayerView {
        let v = PlayerLayerView()
        v.playerLayer.player = player
        v.playerLayer.videoGravity = .resizeAspectFill
        return v
    }

    func updateUIView(_ uiView: PlayerLayerView, context: Context) {
        uiView.playerLayer.player = player
    }

    final class PlayerLayerView: UIView {
        override class var layerClass: AnyClass { AVPlayerLayer.self }
        var playerLayer: AVPlayerLayer { layer as! AVPlayerLayer }
    }
}

/// Loads and plays a preview (live channel or trailer) after a short wait.
@MainActor
final class PreviewController: ObservableObject {
    @Published var player: AVPlayer?
    @Published var isPlaying = false
    private var task: Task<Void, Never>?
    private var endObserver: NSObjectProtocol?
    var onFinished: (() -> Void)?

    func load(for item: MediaItem?, allowTrailers: Bool, delay: Double = 2.5) {
        stop()
        guard let item else { return }
        task = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000))
            guard !Task.isCancelled else { return }
            do {
                var info: PlayInfo?
                if item.isLive {
                    // Marked as a preview, so it never takes the IPTV connection away from what you're watching.
                    info = try await API.shared.play(["source": "live", "id": AnyCodable(item.id), "preview": true])
                } else if allowTrailers, item.hasTrailer == true {
                    var body: [String: AnyCodable] = ["source": AnyCodable(item.source ?? ""), "id": AnyCodable(item.id)]
                    if let yt = item.trailerYt { body["trailerYt"] = AnyCodable(yt) }
                    info = try await API.shared.post("/api/trailer", body)
                }
                guard let info, let url = API.shared.url(info.url), !Task.isCancelled else { return }
                self?.start(url)
            } catch {}
        }
    }

    private func start(_ url: URL) {
        let p = AVPlayer(url: url)
        p.isMuted = true
        p.preventsDisplaySleepDuringVideoPlayback = false
        endObserver = NotificationCenter.default.addObserver(forName: .AVPlayerItemDidPlayToEndTime, object: p.currentItem, queue: .main) { [weak self] _ in
            Task { @MainActor in
                self?.isPlaying = false
                self?.onFinished?()
            }
        }
        player = p
        p.play()
        withAnimation(.easeIn(duration: 0.8)) { isPlaying = true }
    }

    func stop() {
        task?.cancel()
        player?.pause()
        player = nil
        isPlaying = false
        if let endObserver { NotificationCenter.default.removeObserver(endObserver) }
        endObserver = nil
    }
}
