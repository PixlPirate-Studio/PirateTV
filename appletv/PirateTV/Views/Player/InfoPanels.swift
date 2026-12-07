import SwiftUI

/// Tabs in the panel that slides down from the top while something plays (swipe down on the
/// remote): the other episodes of the season, or movies like this one, and the cast.

struct EpisodesPanel: View {
    let items: [MediaItem]
    let currentId: String
    var play: (MediaItem) -> Void

    var body: some View {
        ScrollViewReader { proxy in
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 36) {
                    ForEach(items) { ep in
                        Button { play(ep) } label: {
                            ZStack(alignment: .bottomLeading) {
                                RemoteImage(path: ep.thumb ?? ep.backdrop, width: 600, placeholder: ep.episodeLabel)
                                    .frame(width: 400, height: 225).clipped()
                                if ep.id == currentId {
                                    Text("NOW PLAYING").font(.system(size: 16, weight: .heavy)).tracking(2)
                                        .padding(.horizontal, 10).padding(.vertical, 5)
                                        .background(Color(red: 0.9, green: 0.1, blue: 0.15), in: RoundedRectangle(cornerRadius: 5))
                                        .padding(12)
                                        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                                }
                                if let p = ep.progress, p > 0.01 { ProgressLine(value: p, color: Color(red: 0.9, green: 0.1, blue: 0.15)) }
                            }
                            .frame(width: 400, height: 225)
                        }
                        .buttonStyle(.card)
                        .overlay(alignment: .topLeading) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("\(ep.episode.map { "\($0). " } ?? "")\(ep.displayTitle)").font(.system(size: 23, weight: .semibold)).lineLimit(1)
                                if let r = ep.runtimeMin, r > 0 { Text("\(r)m").font(Theme.small).foregroundStyle(Theme.dim) }
                            }
                            .frame(width: 400, alignment: .leading)
                            .offset(y: 240)
                            .allowsHitTesting(false)
                        }
                        .id(ep.id)
                    }
                }
                .padding(.horizontal, 80).padding(.top, 30).padding(.bottom, 90)
            }
            .onAppear { proxy.scrollTo(currentId, anchor: .leading) }
        }
    }
}

struct MoreLikeThisPanel: View {
    let items: [MediaItem]
    var play: (MediaItem) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 30) {
                ForEach(items) { m in
                    Button { play(m) } label: {
                        RemoteImage(path: m.backdrop ?? m.thumb ?? m.poster, width: 600, placeholder: m.displayTitle)
                            .frame(width: 400, height: 225).clipped()
                            .overlay(alignment: .bottomLeading) {
                                if let logo = m.logo {
                                    RemoteImage(path: logo, width: 400, contentMode: .fit, transparentWhileMissing: true)
                                        .frame(maxWidth: 200, maxHeight: 70, alignment: .bottomLeading).padding(14)
                                } else {
                                    Text(m.displayTitle).font(.system(size: 24, weight: .bold)).lineLimit(2)
                                        .shadow(color: .black.opacity(0.8), radius: 6).padding(14)
                                }
                            }
                    }
                    .buttonStyle(.card)
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 40)
        }
    }
}

struct CastPanel: View {
    let cast: [Person]
    var open: (Person) -> Void

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            LazyHStack(spacing: 40) {
                ForEach(cast, id: \.self) { p in
                    Button { open(p) } label: {
                        VStack(spacing: 10) {
                            RemoteImage(path: p.photo, width: 300, placeholder: String(p.name.prefix(1)))
                                .frame(width: 170, height: 170).clipShape(Circle())
                            Text(p.name).font(.system(size: 22, weight: .semibold)).lineLimit(1)
                            Text(p.role ?? "").font(Theme.small).foregroundStyle(Theme.dim).lineLimit(1)
                        }
                        .frame(width: 200)
                    }
                    .buttonStyle(.borderless)
                    .disabled(p.id == nil)
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 30)
        }
    }
}
