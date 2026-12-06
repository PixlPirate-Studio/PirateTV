import SwiftUI

/// Loads a picture from the server (or an add-on), with a plain placeholder while it loads.
struct RemoteImage: View {
    let path: String?
    var width: Int = 600
    var contentMode: ContentMode = .fill
    var placeholder: String? = nil

    var body: some View {
        AsyncImage(url: API.shared.imageURL(path, width: width), transaction: Transaction(animation: .easeIn(duration: 0.25))) { phase in
            switch phase {
            case .success(let img):
                img.resizable().aspectRatio(contentMode: contentMode)
            default:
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
    case poster, wide, live, square, download

    var size: CGSize {
        switch self {
        case .poster: return CGSize(width: 240, height: 360)
        case .wide, .download: return CGSize(width: 400, height: 225)
        case .live: return CGSize(width: 400, height: 225)
        case .square: return CGSize(width: 280, height: 280)
        }
    }
}

/// One tile in a row. Focus lifts it like the Apple TV home screen.
struct MediaCard: View {
    let item: MediaItem
    let style: CardStyle
    var action: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Button(action: action) {
                ZStack(alignment: .bottomLeading) {
                    RemoteImage(path: imagePath, width: style == .poster ? 400 : 700, placeholder: item.displayTitle)
                        .frame(width: style.size.width, height: style.size.height)
                        .clipped()
                    if style == .live || style == .wide || style == .download {
                        LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                        VStack(alignment: .leading, spacing: 2) {
                            if let ch = item.channel?.name {
                                Text(ch).font(.caption2).foregroundStyle(.white.opacity(0.75))
                            }
                            Text(wideTitle).font(.callout.weight(.semibold)).lineLimit(1)
                        }
                        .padding(.horizontal, 14).padding(.bottom, 16)
                    }
                    if let p = progress, p > 0.01 {
                        ProgressLine(value: p, color: item.isLive ? Theme.live : Theme.accent)
                    }
                }
                .frame(width: style.size.width, height: style.size.height)
                .overlay(alignment: .topLeading) { badge.padding(12) }
            }
            .buttonStyle(.card)
            if style == .poster || style == .square {
                Text(item.displayTitle).font(.caption).lineLimit(1).foregroundStyle(Theme.dim).frame(width: style.size.width, alignment: .leading)
            }
        }
    }

    private var imagePath: String? {
        switch style {
        case .poster, .square: return item.poster ?? item.thumb
        default: return item.thumb ?? item.backdrop ?? item.poster
        }
    }

    private var wideTitle: String {
        if item.type == "episode", let s = item.seriesTitle {
            return "\(s) · \(item.episodeLabel ?? "")"
        }
        return item.displayTitle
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

/// A titled, sideways-scrolling row of cards — the Netflix row.
struct ItemRow: View {
    let title: String
    var subtitle: String? = nil
    let items: [MediaItem]
    let style: CardStyle
    var onSelect: (MediaItem) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack(alignment: .firstTextBaseline, spacing: 14) {
                Text(title).font(.title3.weight(.bold))
                if let subtitle { Text(subtitle).font(.callout).foregroundStyle(Theme.dim) }
            }
            .padding(.leading, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(items) { item in
                        MediaCard(item: item, style: style) { onSelect(item) }
                            .itemMenu(item)
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }
}
