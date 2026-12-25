import SwiftUI

/// The "More Info" page: big artwork, buttons, seasons and episodes, cast, and more like this.
struct DetailView: View {
    let item: MediaItem
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @State private var detail: DetailResponse?
    @State private var error: String?
    @State private var seasonIndex = 0
    @State private var streamsFor: StreamTarget?
    @State private var isHidden = false
    @State private var askDelete = false
    @State private var askWatched = false
    /// The page opens with Play / Resume picked (not the studio buttons above it).
    @FocusState private var playFocused: Bool
    @Environment(\.dismiss) private var dismiss

    private var main: MediaItem { detail?.item ?? item }
    private var isAddon: Bool { item.source == "addon" }
    /// A title from TMDB (from a person's page) — maybe not on your server yet.
    private var isTmdb: Bool { item.source == "tmdb" }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 44) {
                header
                if let seasons = detail?.seasons, !seasons.isEmpty { episodesSection(seasons) }
                if let tracks = detail?.tracks, !tracks.isEmpty { tracksSection(tracks) }
                if let c = detail?.collection, c.items.count > 1 {
                    ItemRow(title: c.name.localizedCaseInsensitiveContains("collection") ? c.name : "\(c.name) Collection", items: c.items, style: .poster) { open($0) }
                }
                if let cast = detail?.cast, !cast.isEmpty { castRow(cast) }
                if let crew = detail?.crew, !crew.isEmpty { PeopleRow(title: "Directors & Writers", icon: "movieclapper.fill", people: crew) }
                if let similar = detail?.similar, !similar.isEmpty {
                    ItemRow(title: "More Like This", items: similar, style: .poster) { open($0) }
                }
                Spacer().frame(height: 60)
            }
        }
        .ignoresSafeArea()
        .background(Theme.bg.ignoresSafeArea())
        .task {
            playFocused = true
            await load()
            // The studio buttons arrive with the details and can grab the cursor: put it back on Play.
            try? await Task.sleep(nanoseconds: 150_000_000)
            playFocused = true
        }
        .onAppear { app.detailDepth += 1 }
        .onDisappear { app.detailDepth = max(0, app.detailDepth - 1) }
        .sheet(item: $streamsFor) { target in
            StreamPicker(target: target).environmentObject(app)
        }
    }

    func load() async {
        do {
            detail = try await API.shared.detail(item)
            let hidden: [HiddenEntry] = (try? await API.shared.get("/api/hidden")) ?? []
            isHidden = hidden.contains { $0.id == (item.seriesId ?? item.id) }
            // Jump to the season of the episode you came from, or the first unfinished one.
            if let seasons = detail?.seasons {
                if let s = item.season, let i = seasons.firstIndex(where: { $0.number == s }) { seasonIndex = i }
                else if let i = seasons.firstIndex(where: { $0.episodes.contains { $0.played != true } && ($0.number ?? 1) > 0 }) { seasonIndex = i }
            }
        } catch { self.error = error.localizedDescription }
    }

    // MARK: header

    private var header: some View {
        ZStack(alignment: .bottomLeading) {
            RemoteImage(path: main.backdrop ?? main.thumb ?? main.poster, width: 1920)
                .frame(height: 900)
                .clipped()
                .overlay(LinearGradient(stops: [.init(color: Theme.bg.opacity(0.95), location: 0), .init(color: Theme.bg.opacity(0.5), location: 0.45), .init(color: .clear, location: 0.75)], startPoint: .leading, endPoint: .trailing))
                .overlay(LinearGradient(colors: [.clear, Theme.bg], startPoint: .init(x: 0.5, y: 0.6), endPoint: .bottom))

            VStack(alignment: .leading, spacing: 18) {
                if let logo = main.logo {
                    RemoteImage(path: logo, width: 900, contentMode: .fit, transparentWhileMissing: true).frame(maxWidth: 700, maxHeight: 220, alignment: .leading)
                } else {
                    Text(main.displayTitle).font(Theme.ui(60, .bold)).lineLimit(2).minimumScaleFactor(0.6)
                }
                HStack(spacing: 16) {
                    if !main.metaLine.isEmpty { Text(main.metaLine) }
                    if let r = main.rating { Text(r).font(Theme.small).padding(.horizontal, 8).padding(.vertical, 1).overlay(RoundedRectangle(cornerRadius: 4).stroke(Theme.dim)) }
                }
                .font(Theme.meta).foregroundStyle(Theme.soft)
                if let t = main.tagline { Text(t).font(Theme.body).italic().foregroundStyle(Theme.soft) }
                if let o = main.overview, !o.isEmpty {
                    Text(o).font(Theme.body).foregroundStyle(Theme.text).lineLimit(4).lineSpacing(3).frame(maxWidth: 950, alignment: .leading)
                }
                // The studio: everything it made that's on your server.
                if let st = detail?.studios?.prefix(3), !st.isEmpty, main.source == "jellyfin" {
                    HStack(spacing: 12) {
                        ForEach(Array(st), id: \.self) { name in
                            NavigationLink(value: CollectionRoute(id: "studio:" + name, name: name)) { Text(name) }
                                .buttonStyle(GuidePillStyle(selected: false, small: true))
                        }
                    }
                    .focusSection()
                }
                if let d = detail?.directors, !d.isEmpty {
                    Text("Director: " + d.joined(separator: ", ")).font(Theme.small).foregroundStyle(Theme.dim)
                }
                buttons.padding(.top, 8)
                if let error { Text(error).foregroundStyle(Theme.live) }
            }
            .padding(.leading, 80).padding(.bottom, 30)
            .frame(maxWidth: 1200, alignment: .leading)
        }
        .focusSection()
    }

    private var buttons: some View {
        HStack(spacing: 24) {
            if isTmdb {
                if let own = detail?.inLibrary {
                    // You already have it: open your copy.
                    Button { open(own) } label: { Label("On Your Server", systemImage: "play.fill") }
                    .buttonStyle(BannerButtonStyle(primary: true))
                    .focused($playFocused)
                } else if main.type == "movie", main.providerIds?.imdb != nil {
                    Button { playMain() } label: { Label("Find Streams", systemImage: "play.fill") }
                    .buttonStyle(BannerButtonStyle(primary: true))
                    .focused($playFocused)
                }
            } else {
                Button { playMain() } label: { Label(playLabel, systemImage: "play.fill") }
                    .buttonStyle(BannerButtonStyle(primary: true))
                    .focused($playFocused)
            }
            if main.hasTrailer == true {
                Button { playTrailer() } label: { Label("Trailer", systemImage: "film") }
            }
            if (isAddon || (isTmdb && detail?.inLibrary == nil)) && (main.type == "movie" || main.type == "series") {
                Button {
                    Task { do { let r = try await API.shared.download(main); app.show(r.note ?? "Sent to your server") } catch { app.show(error.localizedDescription) } }
                } label: { Label("Get It on Server", systemImage: "arrow.down.circle") }
            }
            if main.source == "jellyfin" {
                // Watched / not watched (a whole show marks every episode).
                let watched = main.played == true
                if main.type == "series" {
                    // A show: pick this season or the whole show.
                    Button { askWatched = true } label: { Image(systemName: watched ? "checkmark.circle.fill" : "checkmark.circle") }
                        .accessibilityLabel("Mark watched")
                        .confirmationDialog("Mark as Watched", isPresented: $askWatched, titleVisibility: .visible) {
                            if let s = currentSeason {
                                let name = s.title ?? "Season \(s.number ?? 1)"
                                if seasonWatched(s) {
                                    Button("Mark \(name) Unwatched") { mark(s.id, "season", false, "\(name) marked unwatched") }
                                } else {
                                    Button("Mark \(name) Watched") { mark(s.id, "season", true, "\(name) marked watched") }
                                }
                            }
                            if !watched { Button("Mark Whole Show Watched") { mark(main.id, "show", true, "Whole show marked watched") } }
                            Button("Mark Whole Show Unwatched") { mark(main.id, "show", false, "Whole show marked unwatched") }
                            Button("Cancel", role: .cancel) {}
                        } message: { Text("Watched episodes leave Continue Watching, Next Up and New.") }
                } else {
                Button {
                    Task {
                        do {
                            UserDefaults.standard.removeObject(forKey: "resume." + main.id); try await API.shared.send("/api/jf/played", ["id": AnyCodable(main.id), "played": AnyCodable(!watched)])
                            detail?.item.played = !watched
                            app.show(watched ? "Marked as not watched" : "Marked as watched")
                            app.homeVersion += 1
                            if main.type == "series" { await load() }
                        } catch { app.show(error.localizedDescription) }
                    }
                } label: { Image(systemName: watched ? "checkmark.circle.fill" : "checkmark.circle") }
                    .accessibilityLabel(watched ? "Mark as not watched" : "Mark as watched")
                }
                // My List.
                let fav = main.favorite == true
                Button {
                    Task {
                        try? await API.shared.send("/api/jf/favorite", ["id": AnyCodable(main.id), "favorite": AnyCodable(!fav)])
                        detail?.item.favorite = !fav
                        app.show(fav ? "Removed from My List" : "Added to My List")
                        app.homeVersion += 1
                    }
                } label: { Image(systemName: fav ? "checkmark" : "plus") }
                    .accessibilityLabel(fav ? "Remove from My List" : "Add to My List")
            }
            // Hide / show again.
            Button {
                let on = !isHidden
                Task {
                    do {
                        try await API.shared.hide(main, on)
                        isHidden = on
                        app.show(on ? "Hidden from your rows" : "Showing again")
                        app.homeVersion += 1
                    } catch { app.show(error.localizedDescription) }
                }
            } label: { Image(systemName: isHidden ? "eye" : "eye.slash") }
                .accessibilityLabel(isHidden ? "Show again" : "Hide")
            // Delete from the server (asks first).
            if main.source == "jellyfin" && main.type != "album" {
                Button { askDelete = true } label: { Image(systemName: "trash") }
                    .accessibilityLabel("Delete from server")
                    .confirmationDialog(deleteQuestion, isPresented: $askDelete, titleVisibility: .visible) {
                        Button("Delete", role: .destructive) {
                            Task {
                                do {
                                    try await API.shared.send("/api/jf/delete", ["id": AnyCodable(main.id)])
                                    app.show("Deleted \(main.displayTitle)")
                                    app.homeVersion += 1
                                    dismiss()
                                } catch { app.show(error.localizedDescription) }
                            }
                        }
                        Button("Cancel", role: .cancel) {}
                    } message: {
                        Text("This removes the files from your server for good. If Radarr or Sonarr is watching it, turn that off there too or it may download it again.")
                    }
            }
        }
        // Tide buttons (rounded, soft grey; the main one white).
        .buttonStyle(BannerButtonStyle(primary: false))
    }

    private var currentSeason: Season? {
        guard let s = detail?.seasons, !s.isEmpty else { return nil }
        return s[min(seasonIndex, s.count - 1)]
    }

    private func seasonWatched(_ s: Season) -> Bool { !s.episodes.isEmpty && s.episodes.allSatisfy { $0.played == true } }

    /// Marks a season or the whole show, then reloads the episodes so their ticks update.
    private func mark(_ id: String, _ scope: String, _ played: Bool, _ done: String) {
        Task {
            do {
                try await API.shared.send("/api/jf/played", ["id": AnyCodable(id), "scope": AnyCodable(scope), "played": AnyCodable(played)])
                app.show(done)
                app.homeVersion += 1
                await load()
            } catch { app.show(error.localizedDescription) }
        }
    }

    private var deleteQuestion: String {
        main.type == "series" ? "Delete all of \(main.displayTitle) from your server?" : "Delete \(main.displayTitle) from your server?"
    }

    private var nextEpisode: MediaItem? {
        guard let seasons = detail?.seasons else { return nil }
        let all = seasons.filter { ($0.number ?? 1) > 0 }.flatMap(\.episodes)
        return all.first { ($0.progress ?? 0) > 0.01 && $0.played != true } ?? all.first { $0.played != true } ?? all.first
    }

    private var playLabel: String {
        if main.type == "series" {
            if let e = nextEpisode, let l = e.episodeLabel { return ((e.progress ?? 0) > 0.01 ? "Resume " : "Play ") + l }
            return "Play"
        }
        if isAddon { return "Play" }
        return (main.progress ?? 0) > 0.01 ? "Resume" : "Play"
    }

    private func playMain() {
        if main.type == "series" {
            if let e = nextEpisode { playEpisode(e) }
            return
        }
        if main.type == "album", let first = detail?.tracks?.first {
            app.play(first, queue: detail?.tracks ?? [])
            return
        }
        if isAddon {
            streamsFor = StreamTarget(type: main.type ?? "movie", id: main.id, title: main.displayTitle, item: main)
        } else if isTmdb, let imdb = main.providerIds?.imdb {
            // Streams from your add-ons, found by the movie's IMDb id.
            streamsFor = StreamTarget(type: "movie", id: imdb, title: main.displayTitle, item: main)
        } else {
            app.play(main)
        }
    }

    private func playEpisode(_ e: MediaItem) {
        if isAddon {
            streamsFor = StreamTarget(type: "series", id: e.id, title: "\(main.displayTitle) \(e.episodeLabel ?? "")", item: e)
        } else {
            app.play(e)
        }
    }

    private func playTrailer() {
        var t = main
        t.type = "trailer"
        app.play(t)
    }

    // MARK: seasons & episodes

    private func episodesSection(_ seasons: [Season]) -> some View {
        VStack(alignment: .leading, spacing: 20) {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 20) {
                    ForEach(seasons.indices, id: \.self) { i in
                        Button { seasonIndex = i } label: {
                            Text(seasons[i].title ?? "Season \(seasons[i].number ?? i + 1)")
                        }
                        .buttonStyle(GuidePillStyle(selected: i == seasonIndex))
                        .contextMenu {
                            if main.source == "jellyfin" {
                                let s = seasons[i], name = s.title ?? "Season \(s.number ?? i + 1)"
                                Button { mark(s.id, "season", true, "\(name) marked watched") } label: { Label("Mark \(name) Watched", systemImage: "checkmark.circle") }
                                Button { mark(s.id, "season", false, "\(name) marked unwatched") } label: { Label("Mark \(name) Unwatched", systemImage: "eye.slash") }
                            }
                        }
                    }
                    if main.type == "series", isAddon {
                        Button {
                            Task {
                                do {
                                    let n = seasons[seasonIndex].number ?? 1
                                    _ = try await API.shared.post("/api/download", [
                                        "kind": AnyCodable("series"), "title": AnyCodable(main.displayTitle), "seasons": AnyCodable([AnyCodable(n)]),
                                        "providerIds": AnyCodable(["imdb": main.providerIds?.imdb ?? "", "tmdb": main.providerIds?.tmdb ?? "", "tvdb": main.providerIds?.tvdb ?? ""]),
                                    ], as: DownloadResult.self)
                                    app.show("Season \(n) sent to Sonarr")
                                } catch { app.show(error.localizedDescription) }
                            }
                        } label: { Label("Get This Season", systemImage: "arrow.down.circle") }
                        .buttonStyle(GuidePillStyle(selected: false))
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 20)
            }
            .focusSection()
            let eps = seasons[min(seasonIndex, seasons.count - 1)].episodes
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(eps) { e in
                        VStack(alignment: .leading, spacing: 10) {
                            MediaCard(item: e, style: .wide) { playEpisode(e) }
                            Text("\(e.episode.map { "\($0). " } ?? "")\(e.displayTitle)").font(.callout.weight(.semibold)).lineLimit(1).frame(width: 400, alignment: .leading)
                            Text(e.overview ?? "").font(.caption).foregroundStyle(Theme.dim).lineLimit(3).frame(width: 400, alignment: .topLeading)
                        }
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 30)
            }
            .scrollClipDisabled()
            .focusSection()
        }
    }

    private func tracksSection(_ tracks: [MediaItem]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(Array(tracks.enumerated()), id: \.element.id) { i, t in
                Button { app.play(t, queue: Array(tracks[i...])) } label: {
                    HStack {
                        Text("\(t.episode ?? i + 1)").foregroundStyle(Theme.dim).frame(width: 60, alignment: .leading)
                        Text(t.displayTitle)
                        Spacer()
                        if let m = t.runtimeMin { Text("\(m) min").foregroundStyle(Theme.dim) }
                    }
                }
            }
        }
        .padding(.horizontal, 80)
        .focusSection()
    }

    private func castRow(_ cast: [Person]) -> some View {
        PeopleRow(title: "Cast", icon: "person.2.fill", people: cast)
    }
}

// MARK: - Picking a stream from add-ons

struct StreamTarget: Identifiable {
    let type: String
    let id: String
    let title: String
    let item: MediaItem
}

struct StreamPicker: View {
    let target: StreamTarget
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @State private var streams: [StreamOption]?
    @State private var error: String?

    var body: some View {
        NavigationStack {
            Group {
                if let streams {
                    if streams.isEmpty {
                        MessageView(icon: "magnifyingglass", title: "No streams found", message: "None of your add-ons had a stream for this.")
                    } else {
                        List(streams) { s in
                            Button {
                                dismiss()
                                app.play(target.item, stream: s)
                            } label: {
                                VStack(alignment: .leading, spacing: 6) {
                                    HStack {
                                        Text(s.kind == "torrent" ? "Instant" : "Direct").font(.caption2.weight(.heavy))
                                            .padding(.horizontal, 8).padding(.vertical, 2)
                                            .background(s.kind == "torrent" ? Theme.accent.opacity(0.35) : Color.green.opacity(0.35), in: RoundedRectangle(cornerRadius: 4))
                                        Text(s.addon ?? "").font(.caption).foregroundStyle(Theme.dim)
                                    }
                                    Text(s.label ?? "Stream").font(.callout).lineLimit(3)
                                }
                            }
                            .contextMenu {
                                if s.kind == "torrent" {
                                    Button { Task { do { let r = try await API.shared.keepTorrent(s, title: target.title); app.show(r.note ?? "Sent to qBittorrent") } catch { app.show(error.localizedDescription) } } } label: {
                                        Label("Keep on Server", systemImage: "arrow.down.circle")
                                    }
                                }
                            }
                        }
                    }
                } else if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Couldn't get streams", message: error)
                } else {
                    VStack(spacing: 20) { ProgressView(); Text("Asking your add-ons…").foregroundStyle(Theme.dim) }
                }
            }
            .navigationTitle(target.title)
        }
        .task {
            do { streams = try await API.shared.streams(type: target.type, id: target.id) }
            catch { self.error = error.localizedDescription }
        }
    }
}

/// "IMDb 7.8   🍅 93%   MC 74" — whichever ratings are known.
struct RatingsLine: View {
    let ratings: Ratings?
    let fallback: Double?

    var body: some View {
        HStack(spacing: 18) {
            if let i = ratings?.imdb {
                HStack(spacing: 8) {
                    Text("IMDb").font(Theme.ui(17, .black)).foregroundStyle(.black)
                        .padding(.horizontal, 6).padding(.vertical, 2)
                        .background(Color(red: 0.96, green: 0.77, blue: 0.09), in: RoundedRectangle(cornerRadius: 4))
                    Text(i)
                }
            }
            if let rt = ratings?.rottenTomatoes {
                let fresh = (Int(rt.replacingOccurrences(of: "%", with: "")) ?? 0) >= 60
                HStack(spacing: 6) {
                    Image(systemName: fresh ? "circle.fill" : "burst.fill").foregroundStyle(fresh ? Color(red: 0.98, green: 0.2, blue: 0.1) : Color(red: 0.4, green: 0.75, blue: 0.2))
                    Text(rt)
                }
            }
            if let mc = ratings?.metacritic {
                HStack(spacing: 6) {
                    Text("MC").font(Theme.ui(16, .black)).foregroundStyle(.white)
                        .padding(.horizontal, 5).padding(.vertical, 2)
                        .background((Int(mc) ?? 0) >= 61 ? Color(red: 0.4, green: 0.8, blue: 0.2) : (Int(mc) ?? 0) >= 40 ? Color(red: 0.95, green: 0.75, blue: 0.1) : Color.red, in: RoundedRectangle(cornerRadius: 4))
                    Text(mc)
                }
            }
            if ratings?.imdb == nil, let s = ratings?.audience ?? fallback {
                Text(String(format: "★ %.1f", s)).foregroundStyle(Theme.score)
            }
        }
    }
}

/// A row of round photos (cast, or directors and writers). The one you're on glows and its
/// part turns blue; clicking opens that person's page.
struct PeopleRow: View {
    let title: String
    let icon: String
    let people: [Person]

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Label(title, systemImage: icon).font(Theme.rowTitle).labelStyle(TintedIconLabel()).padding(.leading, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 40) {
                    ForEach(people, id: \.self) { p in
                        NavigationLink(value: PersonRoute(id: p.id ?? "", name: p.name, role: p.role)) { Color.clear }
                            .buttonStyle(PersonCircleStyle(person: p))
                            .disabled(p.id == nil)
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}

struct TintedIconLabel: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 14) { configuration.icon.foregroundStyle(Theme.highlight); configuration.title }
    }
}

struct PersonCircleStyle: ButtonStyle {
    let person: Person
    func makeBody(configuration: Configuration) -> some View { Face(person: person, pressed: configuration.isPressed) }

    private struct Face: View {
        let person: Person
        let pressed: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            VStack(spacing: 14) {
                ZStack {
                    Circle().fill(Color(white: 0.32))
                    Text(initials).font(Theme.ui(56, .semibold)).foregroundStyle(.white.opacity(0.85))
                    if person.photo != nil {
                        RemoteImage(path: person.photo, width: 300, transparentWhileMissing: true)
                    }
                }
                .frame(width: 190, height: 190)
                .clipShape(Circle())
                .overlay(Circle().strokeBorder(Theme.highlight, lineWidth: focused ? 5 : 0))
                .shadow(color: Theme.highlight.opacity(focused ? 0.8 : 0), radius: focused ? 26 : 0)
                .shadow(color: .black.opacity(0.4), radius: 12, y: 8)
                .scaleEffect(focused ? 1.1 : (pressed ? 0.97 : 1))
                VStack(spacing: 4) {
                    Text(person.name).font(Theme.ui(24, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(person.role ?? "").font(.system(size: 21, weight: focused ? .semibold : .regular))
                        .foregroundStyle(focused ? Theme.highlight : Theme.soft).lineLimit(1)
                }
                .frame(width: 230)
                .offset(y: focused ? 10 : 0)
            }
            .animation(.easeOut(duration: 0.18), value: focused)
        }

        private var initials: String {
            person.name.split(separator: " ").prefix(2).compactMap { $0.first.map(String.init) }.joined()
        }
    }
}
