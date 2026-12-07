import SwiftUI

/// A person's page (actor, director, writer): a big photo, their details and biography on the
/// left; what they're known for and their full filmography (from your library) on the right.
struct PersonView: View {
    let route: PersonRoute
    @EnvironmentObject var app: AppState
    @Environment(\.openItem) private var open
    @State private var person: PersonDetail?
    @State private var error: String?
    @State private var tab = "overview"
    @State private var showBio = false

    var body: some View {
        ZStack {
            background
            ScrollView {
                HStack(alignment: .top, spacing: 60) {
                    left.frame(width: 600)
                    right.frame(maxWidth: .infinity, alignment: .topLeading)
                }
                .padding(.leading, 90).padding(.trailing, 80).padding(.bottom, 80)
            }
            .scrollClipDisabled()
            .ignoresSafeArea(edges: [.horizontal, .top])
            .disabled(showBio)
        }
        .overlay {
            if showBio, let p = person { BioDialog(person: p) { showBio = false }.transition(.opacity) }
        }
        .animation(.easeInOut(duration: 0.25), value: showBio)
        .task { await load() }
        // Full screen, like a details page: the tabs step aside.
        .onAppear { app.detailDepth += 1 }
        .onDisappear { app.detailDepth = max(0, app.detailDepth - 1) }
    }

    private func load() async {
        error = nil
        do { person = try await API.shared.get("/api/person/\(API.esc(route.id))") }
        catch { self.error = error.localizedDescription }
    }

    // A soft, blurred copy of their photo behind everything.
    private var background: some View {
        ZStack {
            Theme.bg
            if let photo = person?.photo {
                RemoteImage(path: photo, width: 300, transparentWhileMissing: true)
                    .frame(width: 1920, height: 1080).blur(radius: 110).opacity(0.5)
            }
            LinearGradient(colors: [.black.opacity(0.1), .black.opacity(0.55)], startPoint: .top, endPoint: .bottom)
        }
        .ignoresSafeArea()
    }

    // MARK: left: photo, name, details, biography

    private var left: some View {
        VStack(alignment: .leading, spacing: 22) {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(path: person?.photo, width: 900, placeholder: String(route.name.prefix(1)))
                    .frame(width: 600, height: 640).clipped()
                    .mask(LinearGradient(stops: [.init(color: .black, location: 0), .init(color: .black, location: 0.6), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                VStack(alignment: .leading, spacing: 8) {
                    Text(person?.name ?? route.name).font(.system(size: 58, weight: .bold)).lineLimit(2).minimumScaleFactor(0.7)
                        .shadow(color: .black.opacity(0.5), radius: 10)
                    if let d = person?.departments, !d.isEmpty {
                        Text(d.joined(separator: " · ")).font(.system(size: 26, weight: .medium)).foregroundStyle(Theme.text)
                    }
                    if let role = route.role, !role.isEmpty {
                        Text(role.hasPrefix("as ") || ["Director", "Writer", "Creator", "Producer"].contains(role) ? role : "as \(role)")
                            .font(.system(size: 24, weight: .semibold)).foregroundStyle(Theme.highlight)
                    }
                }
            }

            if let p = person {
                VStack(spacing: 0) {
                    if let b = p.born, let date = ISO8601DateFormatter.flexible(b) {
                        infoRow("calendar", "Born", bornText(date, died: p.died.flatMap { ISO8601DateFormatter.flexible($0) }))
                        Divider().overlay(Color.white.opacity(0.12))
                    }
                    if let place = p.birthplace, !place.isEmpty {
                        infoRow("mappin", "Birthplace", place)
                        Divider().overlay(Color.white.opacity(0.12))
                    }
                    infoRow("film.stack", "Credits", "\(p.credits ?? p.items.count) titles" + (p.since.map { " · since \($0)" } ?? ""))
                    if let mine = p.inLibraryCount {
                        Divider().overlay(Color.white.opacity(0.12))
                        infoRow("externaldrive.fill", "On Your Server", "\(mine) titles")
                    }
                }
                .padding(.horizontal, 24).padding(.vertical, 6)
                .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))

                if let bio = p.overview, !bio.isEmpty {
                    VStack(alignment: .leading, spacing: 14) {
                        Text("Biography").font(.system(size: 28, weight: .bold))
                        Text(bio).font(.system(size: 22)).foregroundStyle(Theme.text).lineLimit(8).lineSpacing(4)
                        Button { showBio = true } label: {
                            HStack(spacing: 8) { Text("Read More"); Image(systemName: "chevron.right") }
                        }
                        .buttonStyle(PillButtonStyle())
                    }
                    .padding(24)
                    .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
                    .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(0.1), lineWidth: 1))
                    .focusSection()
                }
            }
        }
    }

    private func infoRow(_ icon: String, _ label: String, _ value: String) -> some View {
        HStack(spacing: 14) {
            Image(systemName: icon).frame(width: 30).foregroundStyle(Theme.soft)
            Text(label).foregroundStyle(Theme.soft).frame(width: 190, alignment: .leading)
            Text(value).fontWeight(.medium).lineLimit(1)
            Spacer(minLength: 0)
        }
        .font(.system(size: 22))
        .padding(.vertical, 16)
    }

    private func bornText(_ d: Date, died: Date?) -> String {
        let f = DateFormatter(); f.dateFormat = "MMM d, yyyy"
        let end = died ?? Date()
        let age = Calendar.current.dateComponents([.year], from: d, to: end).year ?? 0
        return died == nil ? "\(f.string(from: d)) (\(age) years)" : "\(f.string(from: d)) – \(f.string(from: end)) (\(age))"
    }

    // MARK: right: tabs, Known For, Filmography

    private var right: some View {
        VStack(alignment: .leading, spacing: 30) {
            SegmentedChoice(options: [("overview", "Overview"), ("films", "Filmography")] + ((person?.photos?.count ?? 0) > 1 ? [("photos", "Photos")] : []), selection: $tab)
                .padding(.top, 60)
            if let error {
                MessageView(icon: "exclamationmark.triangle", title: "Can't load \(route.name)", message: error) { Task { await load() } }
            } else if let p = person {
                if p.items.isEmpty {
                    Text("Nothing with \(p.name) is in your library yet.").font(Theme.body).foregroundStyle(Theme.soft)
                } else if tab == "photos", let photos = person?.photos {
                    Text("Photos").font(.system(size: 32, weight: .bold))
                    LazyVGrid(columns: Array(repeating: GridItem(.fixed(230), spacing: 34), count: 4), alignment: .leading, spacing: 34) {
                        ForEach(photos, id: \.self) { ph in
                            Button {} label: { Color.clear }.buttonStyle(PhotoTileStyle(path: ph))
                        }
                    }
                    .focusSection()
                } else if tab == "overview" {
                    Text("Known For").font(.system(size: 32, weight: .bold))
                    grid(p.knownFor ?? Array(p.items.prefix(12)), showRole: false)
                } else {
                    Text("Filmography").font(.system(size: 32, weight: .bold))
                    grid(p.items, showRole: true)
                }
            } else {
                ProgressView().frame(maxWidth: .infinity).padding(.top, 100)
            }
        }
    }

    private func grid(_ items: [MediaItem], showRole: Bool) -> some View {
        LazyVGrid(columns: Array(repeating: GridItem(.fixed(230), spacing: 34), count: 4), alignment: .leading, spacing: 40) {
            ForEach(items) { item in
                VStack(alignment: .leading, spacing: 10) {
                    Button { open(item) } label: { Color.clear }
                        .buttonStyle(PosterTileStyle(item: item))
                        .itemMenu(item)
                    if showRole {
                        VStack(alignment: .leading, spacing: 2) {
                            Text([item.year.map(String.init), item.displayTitle].compactMap { $0 }.joined(separator: " · ")).font(.system(size: 19, weight: .semibold)).lineLimit(1)
                            if let r = item.role { Text(r).font(.system(size: 18)).foregroundStyle(Theme.soft).lineLimit(1) }
                        }
                        .frame(width: 230, alignment: .leading)
                    }
                }
            }
        }
        .focusSection()
    }
}

/// A poster with "★ 7.4 · Drama" along the bottom; lifts and gets a white edge when you're on it.
struct PosterTileStyle: ButtonStyle {
    let item: MediaItem
    var width: CGFloat = 230
    func makeBody(configuration: Configuration) -> some View { Face(item: item, width: width, pressed: configuration.isPressed) }
    private struct Face: View {
        let item: MediaItem
        let width: CGFloat
        let pressed: Bool
        @Environment(\.isFocused) private var focused
        @AppStorage("showCoverRatings") private var showRatings = true
        var body: some View {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(path: item.poster ?? item.thumb, width: 400, placeholder: item.displayTitle)
                    .frame(width: width, height: width * 1.5).clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                // Only on a person's page: marks the titles you already have on your server.
                if item.inLibrary == true {
                    Image(systemName: "checkmark.circle.fill").font(.system(size: 30)).foregroundStyle(.white, Theme.score)
                        .padding(10).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
                }
                HStack(spacing: 6) {
                    if showRatings, let s = item.score { Image(systemName: "star.fill").foregroundStyle(.yellow); Text(String(format: "%.1f", s)) }
                    if let g = item.genres?.first { Text(showRatings && item.score != nil ? "· \(g)" : g).lineLimit(1) }
                }
                .font(.system(size: 17, weight: .semibold))
                .padding(12)
            }
            .frame(width: width, height: width * 1.5)
            .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0.08), lineWidth: focused ? 4 : 1))
            .scaleEffect(focused ? 1.08 : (pressed ? 0.97 : 1))
            .shadow(color: .black.opacity(focused ? 0.55 : 0.3), radius: focused ? 26 : 10, y: focused ? 16 : 6)
            .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

struct PillButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(.system(size: 22, weight: .semibold))
                .padding(.horizontal, 26).frame(height: 54)
                .foregroundStyle(focused ? Color.black : .white)
                .background(Capsule().fill(focused ? Color.white : Color.white.opacity(0.16)))
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// The full biography, in a panel over the page. Swipe up and down to read it all: the text is in
/// short sections the remote moves through, and the panel scrolls along.
struct BioDialog: View {
    let person: PersonDetail
    var close: () -> Void
    @FocusState private var focused: Int?

    /// Paragraphs, with long ones split every three sentences.
    private var sections: [String] {
        let text = (person.overview ?? "").replacingOccurrences(of: "\r", with: "")
        var out: [String] = []
        for para in text.components(separatedBy: "\n").map({ $0.trimmingCharacters(in: .whitespaces) }) where !para.isEmpty {
            var sentences: [String] = []
            para.enumerateSubstrings(in: para.startIndex..., options: .bySentences) { s, _, _, _ in if let s { sentences.append(s.trimmingCharacters(in: .whitespaces)) } }
            if sentences.isEmpty { sentences = [para] }
            stride(from: 0, to: sentences.count, by: 3).forEach { out.append(sentences[$0..<min($0 + 3, sentences.count)].joined(separator: " ")) }
        }
        return out
    }

    var body: some View {
        ZStack {
            Color.black.opacity(0.6)
            HStack(alignment: .top, spacing: 50) {
                VStack(alignment: .leading, spacing: 16) {
                    RemoteImage(path: person.photo, width: 500, placeholder: String(person.name.prefix(1)))
                        .frame(width: 260, height: 260).clipShape(RoundedRectangle(cornerRadius: 30, style: .continuous))
                    Text(person.name).font(.system(size: 34, weight: .bold)).lineLimit(2)
                    if let d = person.departments { Text(d.joined(separator: " · ")).font(.system(size: 22, weight: .medium)).foregroundStyle(Theme.soft) }
                }
                .frame(width: 280, alignment: .leading)
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(Array(sections.enumerated()), id: \.offset) { i, text in
                                Text(text)
                                    .font(.system(size: 26)).lineSpacing(6)
                                    .foregroundStyle(focused == i ? Color.white : Theme.soft)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .padding(.horizontal, 20).padding(.vertical, 14)
                                    .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Color.white.opacity(focused == i ? 0.08 : 0)))
                                    .focusable()
                                    .focused($focused, equals: i)
                                    .id(i)
                                    .animation(.easeOut(duration: 0.15), value: focused)
                            }
                        }
                        .padding(.vertical, 10)
                    }
                    .onChange(of: focused) { _, i in
                        if let i { withAnimation(.easeInOut(duration: 0.3)) { proxy.scrollTo(i, anchor: .center) } }
                    }
                }
                .frame(maxHeight: 700)
            }
            .padding(50)
            .frame(width: 1560)
            .background(RoundedRectangle(cornerRadius: 36, style: .continuous).fill(.ultraThinMaterial).environment(\.colorScheme, .dark))
            .overlay(RoundedRectangle(cornerRadius: 36, style: .continuous).strokeBorder(Color.white.opacity(0.14), lineWidth: 1))
            .focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .ignoresSafeArea()
        .onAppear { focused = 0 }
        .onExitCommand { close() }
    }
}

extension ISO8601DateFormatter {
    /// Reads dates like "1974-11-11T00:00:00.0000000Z" with or without fractions of a second.
    static func flexible(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        let day = ISO8601DateFormatter(); day.formatOptions = [.withFullDate]
        return day.date(from: String(s.prefix(10)))
    }
}

struct PhotoTileStyle: ButtonStyle {
    let path: String
    func makeBody(configuration: Configuration) -> some View { Face(path: path) }
    private struct Face: View {
        let path: String
        @Environment(\.isFocused) private var focused
        var body: some View {
            RemoteImage(path: path, width: 500)
                .frame(width: 230, height: 345).clipped()
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0.08), lineWidth: focused ? 4 : 1))
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.55 : 0.3), radius: focused ? 26 : 10, y: 10)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}
