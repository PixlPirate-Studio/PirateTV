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
                            .font(.system(size: 26, weight: .bold))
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

struct ProgressLine: View {
    let value: Double
    var color: Color = Theme.accent
    var body: some View {
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Rectangle().fill(.white.opacity(0.25))
                Rectangle().fill(color).frame(width: g.size.width * min(1, max(0, value)))
            }
        }
        .frame(height: 6)
    }
}

enum CardStyle: String {
    case poster, wide, live, square, download, top10

    var size: CGSize {
        switch self {
        case .poster: return CGSize(width: 240, height: 360)
        case .wide, .download, .live: return CGSize(width: 410, height: 231)
        case .square: return CGSize(width: 280, height: 280)
        case .top10: return CGSize(width: 220, height: 330)   // the poster part; the number sits to its left
        }
    }
}

/// One tile in a row. Wide tiles show the title's logo over its artwork, like Netflix.
struct MediaCard: View {
    let item: MediaItem
    let style: CardStyle
    var rank: Int? = nil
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
                            ProgressLine(value: p, color: item.isLive ? Theme.live : Color(red: 0.9, green: 0.1, blue: 0.15))
                        }
                    }
                    .frame(width: style.size.width, height: style.size.height)
                    .overlay(alignment: .topLeading) { badge.padding(12) }
                }
                .buttonStyle(.card)
                .onFocusChange { onFocus?($0) }
                if style == .poster || style == .square {
                    Text(item.displayTitle).font(.caption).lineLimit(1).foregroundStyle(Theme.dim).frame(width: style.size.width, alignment: .leading)
                }
            }
        }
    }

    private var showsTitleOverlay: Bool { style == .wide || style == .live || style == .download }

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
            Text(item.displayTitle).font(.system(size: 24, weight: .bold)).lineLimit(2).shadow(color: .black.opacity(0.7), radius: 6)
        }
    }

    private var imagePath: String? {
        switch style {
        case .poster, .square, .top10: return item.poster ?? item.thumb
        default: return item.backdrop ?? item.thumb ?? item.poster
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
        let text = Text("\(rank)").font(.system(size: 250, weight: .black, design: .rounded))
        ZStack {
            // A light outline made from offset copies, with the dark fill on top.
            ForEach(0..<RankNumber.outline.count, id: \.self) { i in
                text.foregroundStyle(Color.white.opacity(0.75)).offset(x: RankNumber.outline[i].x, y: RankNumber.outline[i].y)
            }
            text.foregroundStyle(Theme.bg)
        }
        .frame(width: rank >= 10 ? 260 : 150, height: 300, alignment: .trailing)
        .offset(y: 40)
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
    var onSelect: (MediaItem) -> Void
    @State private var focused: MediaItem?

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(Theme.rowTitle).foregroundStyle(Theme.text)
                if let subtitle { Text(subtitle).font(Theme.small).foregroundStyle(Theme.dim) }
            }
            .padding(.leading, 90)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .bottom, spacing: style == .top10 ? 30 : 24) {
                    ForEach(Array(items.enumerated()), id: \.element.id) { i, item in
                        MediaCard(item: item, style: style, rank: style == .top10 ? i + 1 : nil, onFocus: { on in
                            if on { focused = item } else if focused?.id == item.id { focused = nil }
                        }) { onSelect(item) }
                            .itemMenu(item)
                    }
                }
                .padding(.horizontal, 90)
                .padding(.vertical, 26)
            }
            .scrollClipDisabled()
            if let f = focused, showsInfo(f) {
                VStack(alignment: .leading, spacing: 8) {
                    InfoLine(item: f).font(Theme.meta)
                    if let o = f.overview, !o.isEmpty {
                        Text(o).font(Theme.body).foregroundStyle(Theme.soft).lineLimit(2).frame(maxWidth: 1000, alignment: .leading)
                    }
                }
                .padding(.leading, 90)
                .transition(.opacity)
            }
        }
        .animation(.easeInOut(duration: 0.2), value: focused?.id)
        .focusSection()
    }

    private func showsInfo(_ item: MediaItem) -> Bool {
        item.source == "jellyfin" || item.source == "addon"
    }
}
