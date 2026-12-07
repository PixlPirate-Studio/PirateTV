import SwiftUI

/// The dice: choose Movies or Shows and a genre, and PirateTV picks something for you.
/// For a show it starts the next episode you haven't seen.
struct DiceView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var kind = "any"
    @State private var genres: [String] = []
    @State private var genre: String? = nil
    @State private var rolling = false
    @State private var spin = 0.0
    @State private var result: RandomPick?
    @State private var error: String?

    struct RandomPick: Codable { var pick: MediaItem; var play: MediaItem }

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            if let result {
                reveal(result).transition(.opacity)
            } else if rolling {
                VStack(spacing: 30) {
                    Image(systemName: "dice.fill").font(.system(size: 160)).rotationEffect(.degrees(spin))
                    Text("Rolling…").font(Theme.rowTitle).foregroundStyle(Theme.soft)
                }
                .transition(.opacity)
            } else {
                chooser.transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.3), value: result?.play.id)
        .animation(.easeInOut(duration: 0.3), value: rolling)
        .onExitCommand { if result != nil { result = nil } else { dismiss() } }
        .task { genres = (try? await API.shared.get("/api/genres/all")) ?? [] }
    }

    // MARK: choose

    private var chooser: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                HStack(spacing: 20) {
                    Image(systemName: "dice.fill").font(.system(size: 50))
                    Text("Can't decide? Roll the dice.").font(Theme.pageTitle)
                }
                HStack(spacing: 18) {
                    ForEach([("any", "Movies & Shows"), ("movie", "Movies"), ("series", "Shows")], id: \.0) { k, label in
                        Button(label) { kind = k }
                            .buttonStyle(BannerButtonStyle(primary: kind == k))
                    }
                }
                .focusSection()
                if let error { Text(error).foregroundStyle(Theme.live).font(Theme.body) }
                Text("Pick a genre").font(Theme.rowTitle).foregroundStyle(Theme.soft)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(300), spacing: 26), count: 5), alignment: .leading, spacing: 26) {
                    Button("Surprise Me") { roll(nil) }.buttonStyle(CategoryTileStyle())
                    ForEach(genres, id: \.self) { g in
                        Button(g) { roll(g) }.buttonStyle(CategoryTileStyle())
                    }
                }
                .focusSection()
            }
            .padding(.horizontal, 80).padding(.vertical, 60)
        }
        .ignoresSafeArea(edges: .horizontal)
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
                .overlay(LinearGradient(stops: [.init(color: .black.opacity(0.85), location: 0), .init(color: .black.opacity(0.35), location: 0.5), .init(color: .clear, location: 0.75)], startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(colors: [.clear, .black.opacity(0.6)], startPoint: .center, endPoint: .bottom))
            VStack(alignment: .leading, spacing: 22) {
                Text(genre.map { "YOUR \($0.uppercased()) PICK" } ?? "THE DICE PICKED").font(.system(size: 20, weight: .bold)).tracking(5).foregroundStyle(Theme.soft)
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
                    Text(o).font(Theme.body).foregroundStyle(Theme.soft).lineLimit(3).frame(maxWidth: 850, alignment: .leading)
                }
                HStack(spacing: 20) {
                    Button {
                        let item = r.play
                        dismiss()
                        Task { try? await Task.sleep(nanoseconds: 500_000_000); app.play(item) }
                    } label: { Label((r.play.progress ?? 0) > 0.01 ? "Resume" : "Play", systemImage: "play.fill") }
                        .buttonStyle(BannerButtonStyle(primary: true))
                    Button { roll(genre) } label: { Label("Roll Again", systemImage: "dice") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                    Button { result = nil } label: { Text("Change Genre") }
                        .buttonStyle(BannerButtonStyle(primary: false))
                }
                .padding(.top, 10)
                .focusSection()
            }
            .padding(.leading, 100).padding(.bottom, 110)
        }
        .ignoresSafeArea()
    }
}
