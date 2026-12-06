import SwiftUI

struct HomeView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @State private var home: HomeResponse?
    @State private var error: String?

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 40) {
                if let home {
                    if !home.billboard.isEmpty {
                        BillboardView(slides: home.billboard)
                    } else {
                        Spacer().frame(height: 60)
                    }
                    ForEach(home.rows) { row in
                        ItemRow(title: row.title, subtitle: row.subtitle, items: row.items, style: CardStyle(rawValue: row.style ?? "poster") ?? .poster) { open($0) }
                    }
                    Spacer().frame(height: 80)
                } else if let error {
                    MessageView(icon: "wifi.exclamationmark", title: "Can't load Home", message: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 800)
                }
            }
        }
        .ignoresSafeArea(edges: .top)
        .background(Theme.bg.ignoresSafeArea())
        .task(id: app.homeVersion) { await load() }
        .onAppear { if home != nil { Task { await load() } } }
    }

    func load() async {
        do {
            home = try await API.shared.home()
            error = nil
        } catch {
            if home == nil { self.error = error.localizedDescription }
        }
    }
}

/// The big rotating banner at the top of Home.
struct BillboardView: View {
    let slides: [MediaItem]
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @StateObject private var preview = PreviewController()
    @State private var index = 0
    @State private var rotation: Task<Void, Never>?
    @FocusState private var focused: Bool

    private var slide: MediaItem { slides[min(index, slides.count - 1)] }

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            // Background: artwork, then the trailer or live feed fades in over it.
            ZStack {
                RemoteImage(path: slide.backdrop ?? slide.thumb ?? slide.poster, width: 1920)
                    .id(slide.id)
                    .transition(.opacity)
                if let p = preview.player, preview.isPlaying {
                    PreviewPlayer(player: p).transition(.opacity)
                }
            }
            .frame(height: 860)
            .clipped()
            .overlay(LinearGradient(stops: [.init(color: Theme.bg.opacity(0.95), location: 0), .init(color: Theme.bg.opacity(0.55), location: 0.38), .init(color: .clear, location: 0.7)], startPoint: .leading, endPoint: .trailing))
            .overlay(LinearGradient(colors: [.clear, Theme.bg], startPoint: .init(x: 0.5, y: 0.65), endPoint: .bottom))

            VStack(alignment: .leading, spacing: 18) {
                kicker
                if let logo = slide.logo, !slide.isLive {
                    RemoteImage(path: logo, width: 900, contentMode: .fit)
                        .frame(maxWidth: 700, maxHeight: 220, alignment: .leading)
                } else {
                    Text(slide.displayTitle)
                        .font(.system(size: 76, weight: .heavy))
                        .lineLimit(2)
                        .minimumScaleFactor(0.6)
                }
                metaRow
                if let o = slide.overview, !o.isEmpty {
                    Text(o).font(.body).foregroundStyle(.white.opacity(0.88)).lineLimit(3).frame(maxWidth: 900, alignment: .leading)
                }
                HStack(spacing: 24) {
                    Button { primary() } label: {
                        Label(slide.isLive ? "Watch Live" : (slide.progress ?? 0) > 0.01 ? "Resume" : "Play", systemImage: "play.fill").padding(.horizontal, 20)
                    }
                    .focused($focused)
                    Button { open(slide) } label: {
                        Label(slide.isLive ? "Guide Info" : "More Info", systemImage: "info.circle")
                    }
                    .disabled(slide.isLive)
                    secondaryButton
                }
                .padding(.top, 10)
                dots
            }
            .padding(.leading, 80)
            .padding(.bottom, 40)
            .frame(maxWidth: 1100, alignment: .leading)
        }
        .frame(height: 860)
        .focusSection()
        .animation(.easeInOut(duration: 0.6), value: index)
        .onAppear {
            preview.onFinished = { advance() }
            restart()
        }
        .onDisappear {
            rotation?.cancel()
            preview.stop()
        }
        // Nothing plays in the banner while something is playing full screen.
        .onChange(of: app.playing?.id) { _, now in
            if now != nil { rotation?.cancel(); preview.stop() } else { restart() }
        }
    }

    @ViewBuilder private var kicker: some View {
        if slide.isLive {
            HStack(spacing: 10) {
                Text("● LIVE").font(.callout.weight(.heavy)).foregroundStyle(Theme.live)
                if let ch = slide.channel { Text("CH \(ch.num ?? "") · \(ch.name ?? "")".uppercased()).font(.callout.weight(.semibold)).foregroundStyle(Theme.dim) }
            }
        } else if slide.source == "addon" {
            Text("FROM YOUR ADD-ONS").font(.callout.weight(.heavy)).foregroundStyle(.yellow)
        } else if slide.type == "series" {
            Text("SERIES").font(.callout.weight(.heavy)).tracking(4).foregroundStyle(Theme.accent)
        } else {
            Text("FILM").font(.callout.weight(.heavy)).tracking(4).foregroundStyle(Theme.accent)
        }
    }

    @ViewBuilder private var metaRow: some View {
        HStack(spacing: 16) {
            if slide.isLive, let now = slide.now {
                Text("\(now.startDate.formatted(date: .omitted, time: .shortened)) – \(now.stopDate.formatted(date: .omitted, time: .shortened))")
                ProgressLine(value: now.progress, color: Theme.live).frame(width: 200)
            } else {
                if let s = slide.score { Text(String(format: "★ %.1f", s)).foregroundStyle(.green) }
                if !slide.metaLine.isEmpty { Text(slide.metaLine) }
                if let r = slide.rating { Text(r).font(.caption).padding(.horizontal, 8).padding(.vertical, 2).overlay(RoundedRectangle(cornerRadius: 4).stroke(.white.opacity(0.6))) }
            }
        }
        .font(.callout)
        .foregroundStyle(.white.opacity(0.85))
    }

    @ViewBuilder private var secondaryButton: some View {
        if slide.isLive, let ch = slide.channel {
            Button {
                Task { do { try await API.shared.recordNow(channelId: ch.id); app.show("Recording \(slide.displayTitle)") } catch { app.show(error.localizedDescription) } }
            } label: { Label("Record", systemImage: "record.circle") }
        } else if slide.type == "movie" || slide.type == "series" {
            Button {
                Task { do { let r = try await API.shared.download(slide); app.show(r.note ?? "Sent to your server") } catch { app.show(error.localizedDescription) } }
            } label: { Label(slide.source == "addon" ? "Keep on Server" : "Get It on Server", systemImage: "arrow.down.circle") }
        }
    }

    private var dots: some View {
        HStack(spacing: 10) {
            ForEach(slides.indices, id: \.self) { i in
                Capsule().fill(i == index ? Color.white : Color.white.opacity(0.35)).frame(width: i == index ? 36 : 10, height: 8)
            }
        }
        .padding(.top, 14)
    }

    private func primary() {
        if slide.isLive || slide.source == "jellyfin" && (slide.type == "movie" || slide.type == "episode") {
            app.play(slide)
        } else {
            open(slide) // series and add-on titles: pick an episode or a stream first
        }
    }

    private func advance() {
        guard slides.count > 1 else { return }
        index = (index + 1) % slides.count
        restart()
    }

    private func restart() {
        rotation?.cancel()
        preview.load(for: slide, allowTrailers: app.prefs.autoPlayTrailers ?? true)
        // Without a preview, move on after 9 seconds; with one, give it up to 45 seconds.
        rotation = Task { @MainActor in
            try? await Task.sleep(nanoseconds: 9_000_000_000)
            if Task.isCancelled { return }
            if preview.isPlaying {
                try? await Task.sleep(nanoseconds: 36_000_000_000)
                if Task.isCancelled { return }
            }
            advance()
        }
    }
}

struct MessageView: View {
    let icon: String
    let title: String
    let message: String
    var retry: (() -> Void)? = nil

    var body: some View {
        VStack(spacing: 22) {
            Image(systemName: icon).font(.system(size: 80)).foregroundStyle(Theme.dim)
            Text(title).font(.title2.bold())
            Text(message).foregroundStyle(Theme.dim).multilineTextAlignment(.center).frame(maxWidth: 1000)
            if let retry { Button("Try Again", action: retry) }
        }
        .frame(maxWidth: .infinity, minHeight: 700)
    }
}
