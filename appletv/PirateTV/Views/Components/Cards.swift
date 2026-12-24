import SwiftUI

/// Loads a picture from the server (or an add-on), with a plain placeholder while it loads.
struct RemoteImage: View {
    let path: String?
    var width: Int = 600
    var contentMode: ContentMode = .fill
    var placeholder: String? = nil
    /// Logos sit on top of artwork, so if one is missing nothing should be drawn (not a dark box).
    var transparentWhileMissing = false

    var body: some View {
        AsyncImage(url: API.shared.imageURL(path, width: width), transaction: Transaction(animation: .easeIn(duration: 0.25))) { phase in
            switch phase {
            case .success(let img):
                img.resizable().aspectRatio(contentMode: contentMode)
            default:
                if transparentWhileMissing {
                    Color.clear
                } else {
                ZStack {
                    Theme.card
                    if let placeholder {
                        Text(placeholder)
                            .font(Theme.ui(26, .bold))
                            .multilineTextAlignment(.center)
                            .foregroundStyle(.white.opacity(0.85))
                            .padding(16)
                    }
                }
                }
            }
        }
    }
}

/// How far you got: a thin rounded bar inside the bottom of the picture, Netflix red.
struct ProgressLine: View {
    let value: Double
    var color: Color = Theme.progress
    /// Inside a picture: sits a little in from the edges.
    var inset = false
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(.white.opacity(0.3))
                Capsule().fill(color).frame(width: max(6, g.size.width * min(1, max(0, value))))
            }
        }
        .frame(height: inset ? 5 : 6)
        .padding(.horizontal, inset ? 14 : 0)
        .padding(.bottom, inset ? 12 : 0)
    }
}

enum CardStyle: String {
    case poster, wide, live, square, download, top10, expand

    var size: CGSize {
        switch self {
        case .poster, .expand: return CGSize(width: 240, height: 360)
        case .wide, .download, .live: return CGSize(width: 410, height: 231)
        case .square: return CGSize(width: 260, height: 260)
        case .top10: return CGSize(width: 220, height: 330)   // the poster part; the number sits to its left
        }
    }
}

/// One tile in a row. Wide tiles show the title's logo over its artwork, like Netflix.
struct MediaCard: View {
    let item: MediaItem
    let style: CardStyle
    var rank: Int? = nil
    /// Continue Watching: the name and "S1 E3 · Title" or "40 min left" under the picture, like Netflix.
    var caption = false
    var onFocus: ((Bool) -> Void)? = nil
    var action: () -> Void

    var body: some View {
        HStack(alignment: .bottom, spacing: -36) {
            if style == .top10, let rank { RankNumber(rank: rank) }
            VStack(alignment: .leading, spacing: 12) {
                Button(action: action) {
                    ZStack(alignment: .bottomLeading) {
                        RemoteImage(path: imagePath, width: style == .poster || style == .top10 ? 400 : 720, placeholder: showsTitleOverlay ? nil : item.displayTitle)
                            .frame(width: style.size.width, height: style.size.height)
                            .clipped()
                        if showsTitleOverlay {
                            LinearGradient(colors: [.clear, .black.opacity(0.8)], startPoint: .center, endPoint: .bottom)
                            titleOverlay.padding(.horizontal, 16).padding(.bottom, 16)
                        }
                        if let p = progress, p > 0.01 {
                            ProgressLine(value: p, color: item.isLive ? Theme.live : Theme.progress, inset: true)
                        }
                    }
                    .frame(width: style.size.width, height: style.size.height)
                    .overlay(alignment: .topLeading) { badge.padding(12) }
                }
                .buttonStyle(LiftCardStyle())
                // The hold menu goes right on the button: on the Apple TV a hold only reaches the
                // thing you're on, not the box around it (why holding Continue Watching did nothing).
                .itemMenu(item)
                .onFocusChange { onFocus?($0) }
                if style == .poster || style == .square {
                    Text(item.displayTitle).font(.caption).lineLimit(1).foregroundStyle(Theme.dim).frame(width: style.size.width, alignment: .leading)
                }
                if caption {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(item.seriesTitle ?? item.displayTitle).font(Theme.ui(23, .semibold)).foregroundStyle(Theme.text)
                        if let line = captionLine { Text(line).font(Theme.ui(20, .medium)).foregroundStyle(Theme.dim) }
                    }
                    .lineLimit(1)
                    .frame(width: style.size.width, alignment: .leading)
                    .padding(.leading, 4)
                }
            }
        }
    }

    private var showsTitleOverlay: Bool { (style == .wide || style == .live || style == .download) && !caption }

    private var captionLine: String? {
        if item.type == "episode" {
            let label = item.episodeLabel ?? ""
            return item.seriesTitle == nil ? label : [label, item.displayTitle].filter { !$0.isEmpty }.joined(separator: " · ")
        }
        if let r = item.runtimeMin, r > 0, let p = item.progress, p > 0.01 {
            let left = max(1, Int((Double(r) * (1 - p)).rounded()))
            return left >= 60 ? "\(left / 60)h \(left % 60)m left" : "\(left) min left"
        }
        if let y = item.year { return String(y) }
        return nil
    }

    @ViewBuilder private var titleOverlay: some View {
        if item.isLive || item.source == "recording" || item.source == "download" || item.source == "dvr" {
            VStack(alignment: .leading, spacing: 2) {
                if let ch = item.channel?.name { Text(ch).font(.caption2).foregroundStyle(.white.opacity(0.75)) }
                Text(item.displayTitle).font(.callout.weight(.semibold)).lineLimit(1)
            }
        } else if item.type == "episode" {
            VStack(alignment: .leading, spacing: 2) {
                if let logo = item.logo {
                    RemoteImage(path: logo, width: 400, contentMode: .fit, transparentWhileMissing: true).frame(maxWidth: 220, maxHeight: 60, alignment: .leading)
                } else if let s = item.seriesTitle {
                    Text(s).font(.callout.weight(.bold)).lineLimit(1)
                }
                Text("\(item.episodeLabel ?? "") \(item.displayTitle)").font(.caption).foregroundStyle(.white.opacity(0.85)).lineLimit(1)
            }
        } else if let logo = item.logo {
            RemoteImage(path: logo, width: 500, contentMode: .fit, transparentWhileMissing: true).frame(maxWidth: 260, maxHeight: 80, alignment: .bottomLeading)
        } else {
            Text(item.displayTitle).font(Theme.ui(24, .bold)).lineLimit(2).shadow(color: .black.opacity(0.7), radius: 6)
        }
    }

    private var imagePath: String? {
        switch style {
        case .poster, .square, .top10: return item.poster ?? item.thumb
        // Episodes show a picture from the episode itself (like other apps), not the show's art.
        default: return item.type == "episode" ? (item.thumb ?? item.backdrop ?? item.poster) : (item.backdrop ?? item.thumb ?? item.poster)
        }
    }

    private var progress: Double? {
        if item.isLive { return item.now?.progress }
        return item.progress
    }

    @ViewBuilder private var badge: some View {
        if item.isLive {
            Text("LIVE").font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3).background(Theme.live, in: RoundedRectangle(cornerRadius: 5))
        } else if item.recording == true {
            Text("● REC").font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3).background(Theme.live, in: RoundedRectangle(cornerRadius: 5))
        } else if item.source == "addon" {
            Text("ADD-ON").font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3).background(.black.opacity(0.6), in: RoundedRectangle(cornerRadius: 5))
        } else if item.played == true {
            Image(systemName: "checkmark.circle.fill").foregroundStyle(.white, Theme.accent)
        }
    }
}

/// The big outlined number next to a Top 10 poster.
struct RankNumber: View {
    let rank: Int
    static let outline: [CGPoint] = [CGPoint(x: -3, y: 0), CGPoint(x: 3, y: 0), CGPoint(x: 0, y: -3), CGPoint(x: 0, y: 3),
                                     CGPoint(x: -2, y: -2), CGPoint(x: 2, y: 2), CGPoint(x: -2, y: 2), CGPoint(x: 2, y: -2)]
    var body: some View {
        let text = Text("\(rank)").font(Theme.ui(250, .bold))
        ZStack {
            // A light outline made from offset copies, with the dark fill on top.
            ForEach(0..<RankNumber.outline.count, id: \.self) { i in
                text.foregroundStyle(Color.white.opacity(0.55)).offset(x: RankNumber.outline[i].x, y: RankNumber.outline[i].y)
            }
            text.foregroundStyle(Theme.bg)
        }
        .frame(width: rank >= 10 ? 250 : 140, height: 300, alignment: .trailing)
        .offset(y: 30)
        .allowsHitTesting(false)
    }
}

/// A titled, sideways-scrolling row of cards — the Netflix row. When you're on a tile,
/// its details (year, rating, seasons, genres and a short description) show under the row.
struct ItemRow: View {
    let title: String
    var subtitle: String? = nil
    let items: [MediaItem]
    let style: CardStyle
    /// Continue Watching and Next Up show each title's name and episode (or time left) under it.
    var captions = false
    /// A little colored label beside the row's name, like "From Jellyfin" or "Live now".
    var tag: RowTag? = nil
    /// Called when you move onto this row, so the page can slide it up under the tabs.
    var onRowFocus: (() -> Void)? = nil
    var onSelect: (MediaItem) -> Void
    @State private var focused: MediaItem?
    @FocusState private var rowFocus: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(Theme.rowTitle).foregroundStyle(Theme.text)
                if let tag {
                    Text(tag.text).font(Theme.ui(17, .semibold)).foregroundStyle(tag.color)
                        .padding(.horizontal, 12).padding(.vertical, 4)
                        .overlay(Capsule().strokeBorder(tag.color, lineWidth: 1.5))
                        .alignmentGuide(.firstTextBaseline) { $0[.firstTextBaseline] }
                }
                if let subtitle { Text(subtitle).font(Theme.small).foregroundStyle(Theme.dim) }
            }
            .padding(.leading, 80)
            ScrollViewReader { proxy in
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .center, spacing: style == .top10 ? 26 : 22) {
                        ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                            tile(item, rank: i + 1)
                                .focused($rowFocus, equals: item.id)
                                .id(item.id)
                        }
                    }
                    .padding(.horizontal, 80)
                    .padding(.vertical, 22)
                }
                .scrollClipDisabled()
                // Cards that grow when you land on them could end up past the edge of the screen,
                // so the row slides to put the card you're on at the left, like Netflix.
                .onChange(of: focused?.id) { _, id in
                    guard let id, style == .expand || style == .top10 else { return }
                    withAnimation(.easeOut(duration: 0.3)) { proxy.scrollTo(id, anchor: UnitPoint(x: 0.04, y: 0.5)) }
                }
                // Moving down (or up) into a row starts at its first tile. (Done by the Apple TV's own
                // focus system; the earlier way, moving focus by hand, could leave the row stuck.)
                .defaultFocus($rowFocus, items.first?.id, priority: .userInitiated)
            }
            if hasInfo {
                // Always the same height (filled in only for the tile you're on), so rows never
                // jump up and down as you move through them.
                VStack(alignment: .leading, spacing: 10) {
                    if let f = focused, showsInfo(f) {
                        InfoLine(item: f).font(Theme.meta).foregroundStyle(Theme.text)
                        if let o = f.overview, !o.isEmpty {
                            Text(o).font(Theme.body).foregroundStyle(Theme.soft).lineLimit(2).lineSpacing(3).frame(maxWidth: 1100, alignment: .leading)
                        }
                    }
                }
                .frame(height: 100, alignment: .top)
                .padding(.leading, style == .top10 ? 250 : 80)
                .opacity(focused.map(showsInfo) == true ? 1 : 0)
                .animation(.easeOut(duration: 0.15), value: focused?.id)
            }
        }
        .focusSection()
    }

    @ViewBuilder private func tile(_ item: MediaItem, rank: Int) -> some View {
        let onFocus: (Bool) -> Void = { on in
            if on { focused = item; onRowFocus?() } else if focused?.id == item.id { focused = nil }
        }
        switch style {
        case .expand:
            ExpandingCard(item: item, onFocus: onFocus) { onSelect(item) }
        case .top10:
            HStack(alignment: .bottom, spacing: -34) {
                RankNumber(rank: rank)
                ExpandingCard(item: item, height: 340, onFocus: onFocus) { onSelect(item) }
            }
        default:
            MediaCard(item: item, style: style, caption: captions && style == .wide, onFocus: onFocus) { onSelect(item) }
        }
    }

    /// Rows of movies and shows have an info area under them.
    private var hasInfo: Bool { !(captions && style == .wide) && items.contains(where: showsInfo) && [.expand, .top10, .wide, .poster].contains(style) }

    private func showsInfo(_ item: MediaItem) -> Bool {
        item.source == "jellyfin" || item.source == "addon"
    }
}

// MARK: - Netflix-style tiles

/// A poster that opens up into a wide picture (with the title's logo and labels) when you land
/// on it, like the Netflix app's rows.
struct ExpandingCard: View {
    let item: MediaItem
    var height: CGFloat = 360
    var onFocus: ((Bool) -> Void)? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) { Color.clear }
            .buttonStyle(ExpandingCardStyle(item: item, height: height))
            .itemMenu(item)
            .onFocusChange { onFocus?($0) }
    }
}

struct ExpandingCardStyle: ButtonStyle {
    let item: MediaItem
    let height: CGFloat
    func makeBody(configuration: Configuration) -> some View { Face(item: item, height: height, pressed: configuration.isPressed) }

    private struct Face: View {
        let item: MediaItem
        let height: CGFloat
        let pressed: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            ZStack(alignment: .bottomLeading) {
                if focused {
                    RemoteImage(path: item.type == "episode" ? (item.thumb ?? item.backdrop) : (item.backdrop ?? item.thumb ?? item.poster), width: 1000)
                        .frame(width: height * 16 / 9, height: height)
                        .clipped()
                    LinearGradient(stops: [.init(color: .clear, location: 0.45), .init(color: .black.opacity(0.7), location: 1)], startPoint: .top, endPoint: .bottom)
                    HStack(alignment: .bottom) {
                        if let logo = item.logo {
                            RemoteImage(path: logo, width: 600, contentMode: .fit, transparentWhileMissing: true)
                                .frame(maxWidth: 260, maxHeight: 110, alignment: .bottomLeading)
                        } else {
                            Text(item.seriesTitle ?? item.displayTitle)
                                .font(Theme.ui(30, .bold)).lineLimit(2)
                                .frame(maxWidth: 320, alignment: .leading)
                                .shadow(color: .black.opacity(0.7), radius: 6)
                        }
                        Spacer(minLength: 12)
                        if let b = item.badges, !b.isEmpty { BadgeStrip(badges: Array(b.prefix(2)), compact: true) }
                    }
                    .padding(.horizontal, 20).padding(.bottom, 18)
                } else {
                    RemoteImage(path: item.poster ?? item.thumb, width: 400, placeholder: item.displayTitle)
                        .frame(width: height * 2 / 3, height: height)
                        .clipped()
                    if let b = item.badges?.first(where: { !$0.hasPrefix("#") }) {
                        Text(b)
                            .font(Theme.ui(19, .bold))
                            .padding(.horizontal, 12).padding(.vertical, 5)
                            .background(.black.opacity(0.7), in: RoundedRectangle(cornerRadius: 6))
                            .frame(width: height * 2 / 3)
                            .padding(.bottom, 14)
                    }
                }
                if let p = item.progress, p > 0.01, p < 0.97 {
                    ProgressLine(value: p, inset: true)
                }
            }
            .frame(width: focused ? height * 16 / 9 : height * 2 / 3, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Color.white, lineWidth: focused ? 4 : 0))
            .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 18, y: 10)
            .scaleEffect(pressed ? 0.97 : 1)
            .animation(.easeOut(duration: 0.22), value: focused)
        }
    }
}

/// Netflix's little labels: "Recently Added", "TOP 10 #3 in Movies", "New Episodes".
struct BadgeStrip: View {
    let badges: [String]
    var compact = false

    var body: some View {
        HStack(spacing: compact ? 8 : 12) {
            ForEach(badges, id: \.self) { b in
                HStack(spacing: 8) {
                    icon(b)
                    Text(b).font(.system(size: compact ? 18 : 21, weight: .semibold)).lineLimit(1)
                }
                .padding(.horizontal, compact ? 10 : 14).padding(.vertical, compact ? 6 : 8)
            }
        }
        .background(.black.opacity(0.62), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    @ViewBuilder private func icon(_ b: String) -> some View {
        if b.hasPrefix("#") {
            Text("TOP\n10")
                .font(.system(size: compact ? 8 : 9, weight: .black))
                .multilineTextAlignment(.center)
                .lineSpacing(-3)
                .foregroundStyle(.white)
                .frame(width: compact ? 22 : 26, height: compact ? 22 : 26)
                .background(Color(red: 0.9, green: 0.1, blue: 0.15), in: RoundedRectangle(cornerRadius: 4))
        } else if b == "Recently Added" {
            Image(systemName: "megaphone.fill").foregroundStyle(Color(red: 1, green: 0.35, blue: 0.55))
        } else if b.hasPrefix("New") {
            Image(systemName: "sparkles").foregroundStyle(Color(red: 0.55, green: 0.75, blue: 1))
        }
    }
}

/// A genre with a picture from one of its titles.
struct GenreArt: Codable, Hashable {
    var genre: String
    var backdrop: String?
    var title: String?
}

/// A genre tile: real artwork, a soft dark fade, and the genre name — like Apple TV and Netflix.
struct GenreTile: View {
    let art: GenreArt
    var width: CGFloat = 330
    var onFocus: (() -> Void)? = nil
    var action: () -> Void

    var body: some View {
        Button(action: action) { Color.clear }
            .buttonStyle(GenreTileStyle(art: art, width: width))
            .onFocusChange { if $0 { onFocus?() } }
    }
}

struct GenreTileStyle: ButtonStyle {
    let art: GenreArt
    let width: CGFloat
    func makeBody(configuration: Configuration) -> some View { Face(art: art, width: width, pressed: configuration.isPressed) }

    private struct Face: View {
        let art: GenreArt
        let width: CGFloat
        let pressed: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            ZStack(alignment: .bottomLeading) {
                GenreTileStyle.fallback(art.genre)
                if let b = art.backdrop {
                    RemoteImage(path: b, width: 500, transparentWhileMissing: true)
                        .frame(width: width, height: width * 9 / 16).clipped()
                }
                LinearGradient(stops: [.init(color: .black.opacity(0.05), location: 0), .init(color: .black.opacity(0.78), location: 1)], startPoint: .top, endPoint: .bottom)
                Text(art.genre)
                    .font(Theme.ui(28, .semibold))
                    .foregroundStyle(.white)
                    .lineLimit(2)
                    .minimumScaleFactor(0.7)
                    .shadow(color: .black.opacity(0.6), radius: 6)
                    .padding(.horizontal, 22).padding(.bottom, 18)
            }
            .frame(width: width, height: width * 9 / 16)
            .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 24, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0.06), lineWidth: focused ? 4 : 1))
            .scaleEffect(focused ? 1.07 : (pressed ? 0.97 : 1))
            .shadow(color: .black.opacity(focused ? 0.5 : 0.25), radius: focused ? 24 : 10, y: focused ? 14 : 6)
            .animation(.easeOut(duration: 0.18), value: focused)
        }
    }

    /// A muted color (picked from the name) for genres without a picture yet.
    static func fallback(_ name: String) -> some View {
        let palette: [(Double, Double, Double)] = [(0.36, 0.2, 0.24), (0.18, 0.27, 0.36), (0.22, 0.32, 0.26), (0.34, 0.28, 0.18), (0.27, 0.22, 0.36), (0.2, 0.3, 0.33)]
        let c = palette[abs(name.hashValue) % palette.count]
        return LinearGradient(colors: [Color(red: c.0, green: c.1, blue: c.2), Color(red: c.0 * 0.45, green: c.1 * 0.45, blue: c.2 * 0.45)], startPoint: .topLeading, endPoint: .bottomTrailing)
    }
}

/// A row of choices that looks like Apple's own segmented control (Movies & Shows | Movies | Shows).
struct SegmentedChoice: View {
    let options: [(id: String, label: String)]
    @Binding var selection: String

    var body: some View {
        HStack(spacing: 6) {
            ForEach(options, id: \.id) { o in
                Button { selection = o.id } label: { Text(o.label) }
                    .buttonStyle(SegmentStyle(selected: selection == o.id))
            }
        }
        .padding(6)
        .background(Capsule().fill(Color.white.opacity(0.06)))
        .overlay(Capsule().strokeBorder(Color.white.opacity(0.08), lineWidth: 1))
        .focusSection()
    }
}

struct SegmentStyle: ButtonStyle {
    let selected: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, selected: selected) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .font(Theme.ui(24, .semibold))
                .padding(.horizontal, 34).frame(height: 58)
                .foregroundStyle(focused || selected ? Theme.bg : Theme.soft)
                .background(Capsule().fill(focused ? Theme.accent : selected ? Color.white : Color.clear))
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// The row of category tiles on Home (Action, Comedy, Drama…), like Netflix's.
struct CategoryRow: View {
    let genres: [GenreArt]
    var onFocus: (() -> Void)? = nil
    var open: (String) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Browse by Genre").font(Theme.rowTitle).foregroundStyle(Theme.text).padding(.leading, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(spacing: 26) {
                    ForEach(genres, id: \.genre) { g in
                        GenreTile(art: g, width: 360, onFocus: onFocus) { open(g.genre) }
                    }
                }
                .padding(.horizontal, 80).padding(.vertical, 24)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}


/// Like Apple's card buttons (lifts and brightens when you're on it), but leaves holding the
/// clickpad free for our own menu (Apple's style ate the hold, so Mark Watched never showed up).
struct LiftCardStyle: ButtonStyle {
    var corner: CGFloat = 20
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, corner: corner) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let corner: CGFloat
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
                // Tide: a clean white ring around the one you're on.
                .overlay(RoundedRectangle(cornerRadius: corner, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0), lineWidth: 4))
                .scaleEffect(focused ? 1.07 : (configuration.isPressed ? 0.97 : 1))
                .shadow(color: .black.opacity(focused ? 0.5 : 0.25), radius: focused ? 22 : 8, y: focused ? 14 : 5)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}


/// The little outlined labels beside row names (from the mockup).
struct RowTag {
    let text: String
    let color: Color

    static func `for`(_ rowId: String) -> RowTag? {
        let pink = Color(red: 1, green: 0.54, blue: 0.55), sky = Color(red: 0.49, green: 0.83, blue: 0.99)
        let lilac = Color(red: 0.77, green: 0.71, blue: 0.99), green = Color(red: 0.53, green: 0.94, blue: 0.67)
        switch rowId {
        case "continue", "nextup", "mylist", "new", "again", "acclaimed": return RowTag(text: "From Jellyfin", color: sky)
        case "fav-live": return RowTag(text: "Live now", color: pink)
        case "recordings": return RowTag(text: "DVR", color: pink)
        case "music": return RowTag(text: "Your music", color: green)
        case "downloads": return RowTag(text: "Coming soon", color: lilac)
        default:
            if rowId.hasPrefix("addon") || rowId.hasPrefix("top-addon") || rowId.hasPrefix("cinemeta") { return RowTag(text: "From your add-ons", color: lilac) }
            return nil
        }
    }
}
