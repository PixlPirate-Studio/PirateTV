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
    // Filters (remembered for next time).
    @AppStorage("diceUnwatched") private var unwatched = false
    @AppStorage("diceDecade") private var decade = ""      // "", "2020", "2010", … or "older"
    @AppStorage("diceMaxMin") private var maxMin = 0       // 0 = any length
    @AppStorage("diceWith") private var withIds = ""       // Watch Together: other profiles, comma-separated
    @State private var profiles: [Profile] = []
    @State private var askDecade = false
    @State private var askLength = false
    @State private var showTogether = false
    @State private var trailer: PlayRequest?

    struct RandomPick: Codable { var pick: MediaItem; var play: MediaItem; var cast: [String]? }

    private static let decades: [(String, String)] = [("", "Any Decade"), ("2020", "2020s"), ("2010", "2010s"), ("2000", "2000s"), ("1990", "'90s"), ("1980", "'80s"), ("1970", "'70s"), ("older", "Before 1970")]
    private static let lengths: [(Int, String)] = [(0, "Any Length"), (90, "Under 90 Min"), (120, "Under 2 Hours"), (150, "Under 2½ Hours")]
    /// The other people picked for Watch Together (only ones that still exist).
    private var together: [Profile] {
        let ids = Set(withIds.split(separator: ",").map(String.init))
        return profiles.filter { ids.contains($0.id) && $0.id != API.profile }
    }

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
                        .font(Theme.ui(150, .regular))
                        .foregroundStyle(.white.opacity(0.9))
                        .rotationEffect(.degrees(spin))
                        .shadow(color: .white.opacity(0.25), radius: 30)
                    Text("Rolling…").font(Theme.ui(30, .medium)).foregroundStyle(Theme.soft)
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
        .task { profiles = (try? await API.shared.get("/api/profiles")) ?? [] }
        .sheet(isPresented: $showTogether) { TogetherSheet(profiles: profiles.filter { $0.id != API.profile }, selected: $withIds) }
        .fullScreenCover(item: $trailer) { req in PlayerScreen(request: req).environmentObject(app) }
    }

    private var background: some View {
        ZStack {
            Theme.bg
            RadialGradient(colors: [Color(red: 0.23, green: 0.16, blue: 0.42).opacity(0.6), .clear], center: .top, startRadius: 0, endRadius: 1000)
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
                        RoundedRectangle(cornerRadius: 30, style: .continuous).fill(Color.white).frame(width: 110, height: 110)
                            .shadow(color: .black.opacity(0.5), radius: 24, y: 12)
                        Image(systemName: "dice").font(.system(size: 56, weight: .semibold)).foregroundStyle(Theme.bg)
                    }
                    Text("What should we watch?").font(Theme.display(64)).tracking(-1.5)
                    Text("Pick a genre and let the dice decide.").font(Theme.ui(26)).foregroundStyle(Theme.soft)
                }
                SegmentedChoice(options: [("any", "Movies & Shows"), ("movie", "Movies"), ("series", "Shows")], selection: $kind)
                filters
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

    // MARK: filters

    private var filters: some View {
        HStack(spacing: 18) {
            Button { unwatched.toggle() } label: { Label("Haven't Seen", systemImage: unwatched ? "checkmark.circle.fill" : "circle") }
                .buttonStyle(GuidePillStyle(selected: unwatched))
            Button { askDecade = true } label: { Label(DiceView.decades.first { $0.0 == decade }?.1 ?? "Any Decade", systemImage: "calendar") }
                .buttonStyle(GuidePillStyle(selected: !decade.isEmpty))
                .confirmationDialog("Which decade?", isPresented: $askDecade, titleVisibility: .visible) {
                    ForEach(DiceView.decades, id: \.0) { d in Button(d.1) { decade = d.0 } }
                }
            Button { askLength = true } label: { Label(DiceView.lengths.first { $0.0 == maxMin }?.1 ?? "Any Length", systemImage: "clock") }
                .buttonStyle(GuidePillStyle(selected: maxMin > 0))
                .confirmationDialog("How long have you got?", isPresented: $askLength, titleVisibility: .visible) {
                    ForEach(DiceView.lengths, id: \.0) { l in Button(l.1) { maxMin = l.0 } }
                } message: { Text("Shows always fit: it goes by one episode.") }
            if profiles.count > 1 {
                Button { showTogether = true } label: {
                    Label(together.isEmpty ? "Watch Together" : "With " + together.map(\.name).joined(separator: " & "), systemImage: "person.2.fill")
                }
                .buttonStyle(GuidePillStyle(selected: !together.isEmpty))
            }
        }
        .focusSection()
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
                    Text("Surprise Me").font(Theme.ui(28, .semibold))
                }
                .foregroundStyle(.white)
                .frame(width: width, height: width * 9 / 16)
                .background(
                    // Tide: a soft purple tile with a glowing circle in the corner.
                    ZStack(alignment: .topTrailing) {
                        Color(red: 0.16, green: 0.12, blue: 0.29)
                        Circle().fill(Color(red: 0.71, green: 0.61, blue: 1).opacity(0.55)).frame(width: 150, height: 150).offset(x: 36, y: -46)
                    }
                    .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                )
                .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0.06), lineWidth: focused ? 4 : 1))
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
            if unwatched { path += "&unwatched=1" }
            if !decade.isEmpty { path += "&decade=\(decade)" }
            if maxMin > 0 { path += "&maxMin=\(maxMin)" }
            if !together.isEmpty { path += "&with=" + together.map(\.id).joined(separator: ",") }
            async let pick: RandomPick = API.shared.get(path)
            try? await Task.sleep(nanoseconds: 1_100_000_000) // let the dice spin a moment
            do { result = try await pick } catch { self.error = error.localizedDescription }
            rolling = false
        }
    }

    // MARK: reveal

    /// "Romance · Drama · 2019 · 1h 52m": the genre you picked first, so you can see it really is one.
    private func pickLine(_ item: MediaItem) -> String {
        var gs = item.genres ?? []
        if let g = genre, let i = gs.firstIndex(where: { $0.caseInsensitiveCompare(g) == .orderedSame }) { gs.insert(gs.remove(at: i), at: 0) }
        var p = [item.type == "series" ? "Show" : "Movie"] + gs.prefix(3)
        if let y = item.year { p.append(String(y)) }
        if item.type == "series", let n = item.childCount, n > 0 { p.append(n == 1 ? "1 Season" : "\(n) Seasons") }
        else if let m = item.runtimeMin, m > 0 { p.append(m >= 60 ? "\(m / 60)h \(m % 60)m" : "\(m)m") }
        return p.joined(separator: "  •  ")
    }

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
                    Text((genre.map { "Your \($0) pick" } ?? "The dice picked") + (together.isEmpty ? "" : " for you & " + together.map(\.name).joined(separator: " & "))).textCase(.uppercase)
                }
                .font(Theme.ui(20, .bold)).tracking(3).foregroundStyle(Theme.soft)
                if let logo = show.logo {
                    RemoteImage(path: logo, width: 900, contentMode: .fit, transparentWhileMissing: true)
                        .frame(maxWidth: 600, maxHeight: 200, alignment: .bottomLeading)
                } else {
                    Text(show.displayTitle).font(Theme.ui(64, .bold)).lineLimit(2).frame(maxWidth: 900, alignment: .leading)
                }
                Text(pickLine(show)).font(Theme.meta).fontWeight(.semibold).foregroundStyle(Theme.soft).lineLimit(1)
                if let cast = r.cast, !cast.isEmpty {
                    Text("Starring " + cast.joined(separator: ", ")).font(Theme.small).foregroundStyle(Theme.dim).lineLimit(1)
                }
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
                    if show.hasTrailer == true {
                        Button {
                            var t = show
                            t.type = "trailer"
                            trailer = PlayRequest(item: t, stream: nil, queue: [])
                        } label: { Label("Trailer", systemImage: "film") }
                            .buttonStyle(BannerButtonStyle(primary: false))
                    }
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


/// Watch Together: tick the other people watching. The dice then only picks things none of you has seen.
private struct TogetherSheet: View {
    let profiles: [Profile]
    @Binding var selected: String
    @Environment(\.dismiss) private var dismiss

    private var ids: Set<String> { Set(selected.split(separator: ",").map(String.init)) }

    var body: some View {
        VStack(spacing: 30) {
            Text("Who's watching with you?").font(Theme.display(52))
            Text("The dice only picks things none of you has seen.").font(Theme.ui(24)).foregroundStyle(Theme.soft)
            HStack(spacing: 50) {
                ForEach(profiles) { p in
                    let on = ids.contains(p.id)
                    Button {
                        var s = ids
                        if on { s.remove(p.id) } else { s.insert(p.id) }
                        selected = s.sorted().joined(separator: ",")
                    } label: {
                        VStack(spacing: 14) {
                            ZStack(alignment: .bottomTrailing) {
                                Circle().fill(p.tint.opacity(on ? 1 : 0.35)).frame(width: 150, height: 150)
                                    .overlay(Text(String(p.name.prefix(1)).uppercased()).font(Theme.display(64)).foregroundStyle(Theme.bg))
                                if on { Image(systemName: "checkmark.circle.fill").font(.system(size: 44)).foregroundStyle(.white, Theme.bg) }
                            }
                            Text(p.name).font(Theme.ui(26, .semibold))
                        }
                    }
                    .buttonStyle(LiftCardStyle(corner: 80))
                }
            }
            .focusSection()
            HStack(spacing: 20) {
                Button("Done") { dismiss() }.buttonStyle(BannerButtonStyle(primary: true))
                if !ids.isEmpty { Button("Just Me") { selected = ""; dismiss() }.buttonStyle(BannerButtonStyle(primary: false)) }
            }
            .focusSection()
        }
        .padding(60)
    }
}
