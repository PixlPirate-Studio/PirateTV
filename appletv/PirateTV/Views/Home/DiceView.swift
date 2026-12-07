import SwiftUI

/// The dice: choose Movies or Shows and a genre, and PirateTV picks something for you.
/// For a show it starts the next episode you haven't seen.
struct DiceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var kind = "any"
    @State private var genres: [GenreArt] = []
    @State private var genre: String? = nil
    @State private var rolling = false
    @State private var spin = 0.0
    @State private var result: RandomPick?
    @State private var error: String?

    struct RandomPick: Codable { var pick: MediaItem; var play: MediaItem }

    private static let columns = 5
    private static let tileWidth: CGFloat = 320
    private static let gap: CGFloat = 34

    var body: some View {
        ZStack {
            background
            if let result {
                reveal(result).transition(.opacity)
            } else if rolling {
                VStack(spacing: 34) {
                    Image(systemName: "dice.fill")
                        .font(.system(size: 150, weight: .regular))
                        .foregroundStyle(.white.opacity(0.9))
                        .rotationEffect(.degrees(spin))
                        .shadow(color: .white.opacity(0.25), radius: 30)
                    Text("Rolling…").font(.system(size: 30, weight: .medium)).foregroundStyle(Theme.soft)
                }
                .transition(.opacity)
            } else {
                chooser.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.35), value: result?.play.id)
        .animation(.easeInOut(duration: 0.3), value: rolling)
        .onExitCommand { if result != nil { result = nil } else { dismiss() } }
        .task(id: kind) { await loadGenres() }
    }

    private var background: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Color(red: 0.28, green: 0.22, blue: 0.45).opacity(0.45), .clear], center: .top, startRadius: 0, endRadius: 1100)
        }
        .ignoresSafeArea()
    }

    private func loadGenres() async {
        let k = kind == "movie" ? "movies" : kind == "series" ? "shows" : "all"
        let art: [GenreArt] = (try? await API.shared.get("/api/genreart/\(k)")) ?? []
        if !art.isEmpty { genres = art; return }
        let names: [String] = (try? await API.shared.get("/api/genres/\(k)")) ?? []
        genres = names.map { GenreArt(genre: $0) }
    }

    // MARK: choose

    private var chooser: some View {
        ScrollView {
            VStack(spacing: 44) {
                VStack(spacing: 18) {
                    ZStack {
                        Circle().fill(Color.white.opacity(0.08)).frame(width: 120, height: 120)
                            .overlay(Circle().strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                        Image(systemName: "dice.fill").font(.system(size: 54)).foregroundStyle(.white)
                    }
                    Text("What should we watch?").font(.system(size: 52, weight: .bold))
                    Text("Pick a genre and let the dice decide.").font(.system(size: 26)).foregroundStyle(Theme.soft)
                }
                SegmentedChoice(options: [("any", "Movies & Shows"), ("movie", "Movies"), ("series", "Shows")], selection: $kind)
                if let error {
                    Label(error, systemImage: "exclamationmark.circle").font(Theme.body).foregroundStyle(Color(red: 1, green: 0.55, blue: 0.55))
                }
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(DiceView.tileWidth), spacing: DiceView.gap), count: DiceView.columns), spacing: DiceView.gap) {
                    surpriseTile
                    ForEach(genres, id: \.genre) { g in
                        GenreTile(art: g, width: DiceView.tileWidth) { roll(g.genre) }
                    }
                }
                .focusSection()
            }
            .frame(maxWidth: .infinity) // centered on the screen
            .padding(.top, 70).padding(.bottom, 80)
        }
        .scrollClipDisabled()
        .ignoresSafeArea(edges: .horizontal)
    }

    private var surpriseTile: some View {
        Button { roll(nil) } label: { Color.clear }
            .buttonStyle(SurpriseStyle(width: DiceView.tileWidth))
    }

    private struct SurpriseStyle: ButtonStyle {
        let width: CGFloat
        func makeBody(configuration: Configuration) -> some View { Face(width: width) }
        private struct Face: View {
            let width: CGFloat
            @Environment(\.isFocused) private var focused
            var body: some View {
                VStack(spacing: 10) {
                    Image(systemName: "sparkles").font(.system(size: 40, weight: .semibold))
                    Text("Surprise Me").font(.system(size: 28, weight: .semibold))
                }
                .foregroundStyle(focused ? Color.black : .white)
                .frame(width: width, height: width * 9 / 16)
                .background(
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(focused ? AnyShapeStyle(Color.white) : AnyShapeStyle(LinearGradient(colors: [Color(red: 0.55, green: 0.36, blue: 0.95), Color(red: 0.3, green: 0.2, blue: 0.62)], startPoint: .topLeading, endPoint: .bottomTrailing)))
                )
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(0.15), lineWidth: 1))
                .scaleEffect(focused ? 1.07 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0.25), radius: focused ? 24 : 10, y: focused ? 14 : 6)
                .animation(.easeOut(duration: 0.18), value: focused)
            }
        }
    }

    private func roll(_ g: String?) {
        genre = g
        error = nil
        result = nil
        rolling = true
        spin = 0
        withAnimation(.easeInOut(duration: 1.1)) { spin = 720 }
        Task {
            var path = "/api/random?kind=\(kind)"
            if let g, let e = g.addingPercentEncoding(withAllowedCharacters: .alphanumerics) { path += "&genre=\(e)" }
            async let pick: RandomPick = API.shared.get(path)
            try? await Task.sleep(nanoseconds: 1_100_000_000) // let the dice spin a moment
            do { result = try await pick } catch { self.error = error.localizedDescription }
            rolling = false
        }
    }

    // MARK: reveal

    private func reveal(_ r: RandomPick) -> some View {
        let show = r.pick
        return ZStack(alignment: .bottomLeading) {
            RemoteImage(path: show.backdrop ?? r.play.backdrop ?? show.poster, width: 1920)
                .frame(width: 1920, height: 1080).clipped()
                .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.88), location: 0), .init(color: .black.opacity(0.4), location: 0.5), .init(color: .clear, location: 0.78)], startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.65)], startPoint: .center, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 22) {
                HStack(spacing: 10) {
                    Image(systemName: "dice.fill")
                    Text(genre.map { "Your \($0) pick" } ?? "The dice picked").textCase(.uppercase)
                }
                .font(.system(size: 20, weight: .bold)).tracking(3).foregroundStyle(Theme.soft)
                if let logo = show.logo {
                    RemoteImage(path: logo, width: 900, contentMode: .fit, transparentWhileMissing: true)
                        .frame(maxWidth: 600, maxHeight: 200, alignment: .bottomLeading)
                } else {
                    Text(show.displayTitle).font(.system(size: 64, weight: .bold)).lineLimit(2).frame(maxWidth: 900, alignment: .leading)
                }
                InfoLine(item: show).font(Theme.meta)
                if r.play.type == "episode" {
                    Text("\(r.play.episodeLabel ?? "") \(r.play.displayTitle)").font(Theme.body.weight(.semibold))
                }
                if let o = (r.play.type == "episode" ? r.play.overview : nil) ?? show.overview, !o.isEmpty {
                    Text(o).font(Theme.body).foregroundStyle(Theme.soft).lineLimit(3).lineSpacing(3).frame(maxWidth: 850, alignment: .leading)
                }
                HStack(spacing: 20) {
                    Button {
                        let item = r.play
                        dismiss()
                        Task { try? await Task.sleep(nanoseconds: 500_000_000); app.play(item) }
                    } label: { Label((r.play.progress ?? 0) > 0.01 ? "Resume" : "Play", systemImage: "play.fill").padding(.horizontal, 10) }
                        .buttonStyle(BannerButtonStyle(primary: true))
                    Button { roll(genre) } label: { Label("Roll Again", systemImage: "dice") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                    Button { result = nil } label: { Text("Change Genre") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                }
                .padding(.top, 10)
                .focusSection()
            }
            .padding(.leading, 110).padding(.bottom, 110)
        }
        .ignoresSafeArea()
    }
}
