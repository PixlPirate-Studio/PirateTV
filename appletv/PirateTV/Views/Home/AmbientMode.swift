import SwiftUI
import UIKit

/// Notices every press and swipe on the remote, anywhere in the app, without getting in the way
/// (it never takes the press for itself). Ambient Mode uses it to know when nobody's touched the
/// remote for a while.
final class RemoteActivity: UIGestureRecognizer, UIGestureRecognizerDelegate {
    static let shared = RemoteActivity()
    private(set) var last = Date()

    private init() {
        super.init(target: nil, action: nil)
        cancelsTouchesInView = false
        delaysTouchesBegan = false
        delaysTouchesEnded = false
        delegate = self
    }

    /// Hooks into the app's window (safe to call more than once).
    static func install() {
        guard shared.view == nil,
              let window = UIApplication.shared.connectedScenes.compactMap({ $0 as? UIWindowScene }).flatMap(\.windows).first
        else { return }
        window.addGestureRecognizer(shared)
    }

    func poke() { last = Date() }

    override func pressesBegan(_ presses: Set<UIPress>, with event: UIPressesEvent) { poke(); state = .failed }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) { poke(); state = .failed }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) { poke(); state = .failed }

    func gestureRecognizer(_ g: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith other: UIGestureRecognizer) -> Bool { true }
}

/// Ambient Mode: after a while on Home with nobody touching the remote, big backdrops from your
/// library fade in one after another, with the title and the time. Any press goes back to Home.
struct AmbientMode: View {
    var onDismiss: () -> Void
    struct Slide: Codable, Identifiable { var id: String; var title: String; var year: Int?; var type: String?; var backdrop: String?; var logo: String? }
    @State private var slides: [Slide] = []
    @State private var index = 0
    @State private var zoom = false
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: onDismiss) {
            ZStack(alignment: .bottomLeading) {
                Color.black
                if let s = slides[safe: index] {
                    RemoteImage(path: s.backdrop, width: 1920)
                        .frame(width: 1920, height: 1080)
                        .scaleEffect(zoom ? 1.08 : 1.0)
                        .clipped()
                        .id(s.id)
                        .transition(.opacity)
                    LinearGradient(colors: [.clear, .black.opacity(0.75)], startPoint: .center, endPoint: .bottom)
                    VStack(alignment: .leading, spacing: 8) {
                        if let logo = s.logo {
                            RemoteImage(path: logo, width: 700, contentMode: .fit, transparentWhileMissing: true)
                                .frame(maxWidth: 460, maxHeight: 140, alignment: .leading)
                        } else {
                            Text(s.title).font(Theme.display(54)).foregroundStyle(.white)
                        }
                        if let y = s.year { Text(String(y)).font(Theme.ui(22, .medium)).foregroundStyle(.white.opacity(0.75)) }
                    }
                    .padding(.leading, 90).padding(.bottom, 80)
                    .id("t" + s.id)
                    .transition(.opacity)
                }
                TimelineView(.periodic(from: .now, by: 30)) { ctx in
                    Text(ctx.date.formatted(date: .omitted, time: .shortened))
                        .font(Theme.display(64)).foregroundStyle(.white.opacity(0.9))
                        .shadow(color: .black.opacity(0.5), radius: 12)
                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                        .padding(.top, 60).padding(.trailing, 90)
                }
            }
            .ignoresSafeArea()
        }
        .buttonStyle(PlainCatchStyle())
        .focused($focused)
        .onMoveCommand { _ in onDismiss() }
        .onExitCommand { onDismiss() }
        .onPlayPauseCommand { onDismiss() }
        .onAppear { DispatchQueue.main.async { focused = true } }
        .task {
            slides = (try? await API.shared.get("/api/ambient")) ?? []
            if slides.isEmpty, let page = PageCache.get("home") {
                // The server had none to give: use the pictures already on Home.
                var seen = Set<String>()
                slides = (page.billboard + page.rows.flatMap(\.items)).compactMap { it in
                    guard let b = it.backdrop, it.type != "episode", seen.insert(b).inserted else { return nil }
                    return Slide(id: it.id, title: it.displayTitle, year: it.year, type: it.type, backdrop: b, logo: it.logo)
                }.shuffled()
            }
            guard !slides.isEmpty else { onDismiss(); return }
            // A new picture every 12 seconds, slowly drifting closer.
            while !Task.isCancelled {
                zoom = false
                withAnimation(.linear(duration: 12)) { zoom = true }
                try? await Task.sleep(nanoseconds: 12_000_000_000)
                withAnimation(.easeInOut(duration: 1.5)) { index = (index + 1) % slides.count }
            }
        }
    }
}

extension Array {
    subscript(safe i: Int) -> Element? { indices.contains(i) ? self[i] : nil }
}
