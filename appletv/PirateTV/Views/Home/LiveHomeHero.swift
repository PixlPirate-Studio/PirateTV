import SwiftUI

/// The top of Home, like the mockup: a big muted live preview of a channel on the left (with
/// Watch, Record, Favorite and Hide), and "Quick Flip" on the right — your favorite channels and
/// what's on them. Landing on a channel in Quick Flip switches the preview to it.
struct LiveHomeHero: View {
    @EnvironmentObject var app: AppState
    /// Opens the Live TV tab (the "Full Guide" button).
    var openGuide: () -> Void
    /// Called when you move onto it, so the page can scroll back to the top.
    var onFocus: (() -> Void)? = nil
    @StateObject private var preview = PreviewController()
    @State private var channels: [Channel] = []
    @State private var current: Channel?
    @State private var loaded = false
    @FocusState private var focus: String?

    static let previewWidth: CGFloat = 1160
    static let height: CGFloat = 652

    var body: some View {
        Group {
            if loaded && channels.isEmpty {
                EmptyView()
            } else {
                HStack(alignment: .top, spacing: 28) {
                    bigPreview
                    quickFlip
                }
                .padding(.horizontal, 80)
                .padding(.top, TopBar.height + 10)
            }
        }
        .task { await load() }
        .onDisappear { preview.stop() }
        .onChange(of: app.playing?.id) { _, now in
            if now != nil { preview.stop() } else if let c = current { show(c, force: true) }
        }
        .onChange(of: focus) { _, f in if f != nil { onFocus?() } }
    }

    private func load() async {
        guard let g = try? await API.shared.guide(hours: 2) else { loaded = true; return }
        let visible = g.channels.filter { !$0.hidden }
        let favs = visible.filter(\.favorite)
        channels = Array((favs.isEmpty ? visible : favs).prefix(8))
        loaded = true
        if let first = channels.first(where: { $0.id == current?.id }) ?? channels.first { show(first, force: true) }
    }

    private func nowOn(_ c: Channel) -> Programme? {
        c.now ?? c.programmes?.first(where: { $0.isOnNow })
    }

    private func show(_ c: Channel, force: Bool = false) {
        guard force || current?.id != c.id else { return }
        current = c
        preview.load(for: c.asItem, allowTrailers: false, delay: 0.8)
    }

    // MARK: the big preview

    private var bigPreview: some View {
        ZStack(alignment: .bottomLeading) {
            ZStack {
                Theme.chip
                if let c = current {
                    RemoteImage(path: c.logo, width: 600, contentMode: .fit, placeholder: c.name, transparentWhileMissing: c.logo != nil)
                        .padding(160).opacity(0.35)
                }
                if let p = preview.player, preview.isPlaying { PreviewPlayer(player: p).transition(.opacity) }
            }
            .frame(width: LiveHomeHero.previewWidth, height: LiveHomeHero.height)
            .clipped()

            LinearGradient(stops: [.init(color: .clear, location: 0.35), .init(color: Color(red: 0.02, green: 0.024, blue: 0.04).opacity(0.94), location: 1)], startPoint: .top, endPoint: .bottom)

            if let c = current {
                HStack(spacing: 10) {
                    tag("●  LIVE", bg: Theme.recRed, fg: .white)
                    tag("Ch \(c.num) · \(c.name)", bg: .black.opacity(0.55), fg: .white)
                    tag("Preview · muted", bg: .black.opacity(0.55), fg: Color(red: 0.77, green: 0.71, blue: 0.99))
                }
                .padding(22)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)

                VStack(alignment: .leading, spacing: 10) {
                    let p = nowOn(c)
                    if let p {
                        Text("Now · \(p.startDate.formatted(date: .omitted, time: .shortened)) – \(p.stopDate.formatted(date: .omitted, time: .shortened))")
                            .font(.system(size: 21, weight: .medium)).foregroundStyle(Theme.soft)
                    }
                    Text(p?.title ?? c.name).font(.system(size: 50, weight: .bold)).lineLimit(1).minimumScaleFactor(0.6)
                    if let p {
                        GeometryReader { g in
                            ZStack(alignment: .leading) {
                                Capsule().fill(.white.opacity(0.2))
                                Capsule().fill(Theme.violet).frame(width: g.size.width * p.progress)
                            }
                        }
                        .frame(height: 5)
                        .padding(.bottom, 10)
                    }
                    HStack(spacing: 14) {
                        Button { app.play(c.asItem) } label: { Label("Watch Full Screen", systemImage: "play.fill") }
                            .buttonStyle(GuideActionStyle(kind: .primary))
                            .focused($focus, equals: "watch")
                        Button { record(c) } label: { Label("Record", systemImage: "record.circle") }
                            .buttonStyle(GuideActionStyle(kind: .record))
                            .focused($focus, equals: "record")
                        Button { favorite(c) } label: { Label(c.favorite ? "Favorited" : "Favorite", systemImage: c.favorite ? "star.fill" : "star") }
                            .buttonStyle(GuideActionStyle(kind: .plain))
                            .focused($focus, equals: "fav")
                        Button { hide(c) } label: { Label("Hide Channel", systemImage: "eye.slash") }
                            .buttonStyle(GuideActionStyle(kind: .plain))
                            .focused($focus, equals: "hide")
                    }
                }
                .padding(28)
                .focusSection()
            }
        }
        .frame(width: LiveHomeHero.previewWidth, height: LiveHomeHero.height)
        .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.panelRing, lineWidth: 1.5))
        .animation(.easeInOut(duration: 0.3), value: preview.isPlaying)
    }

    private func tag(_ text: String, bg: Color, fg: Color) -> some View {
        Text(text).font(.system(size: 18, weight: .bold)).foregroundStyle(fg)
            .padding(.horizontal, 12).padding(.vertical, 6)
            .background(bg, in: RoundedRectangle(cornerRadius: 8))
    }

    // MARK: Quick Flip

    private var quickFlip: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("Quick Flip").font(.system(size: 28, weight: .bold))
                Spacer()
                Button { openGuide() } label: { Label("Full Guide", systemImage: "arrow.right").labelStyle(TrailingIcon()) }
                    .buttonStyle(GuidePillStyle(selected: false))
                    .focused($focus, equals: "guide")
            }
            .padding(.bottom, 4)
            ScrollView(.vertical, showsIndicators: false) {
                VStack(spacing: 8) {
                    ForEach(channels) { c in
                        Button { app.play(c.asItem) } label: { flipRow(c) }
                            .buttonStyle(QuickFlipStyle(current: current?.id == c.id))
                            .focused($focus, equals: "ch" + c.id)
                            .onFocusChange { if $0 { show(c) } }
                    }
                }
                .padding(6)
            }
            .scrollClipDisabled()
        }
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: LiveHomeHero.height, alignment: .top)
        .background(RoundedRectangle(cornerRadius: 22, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Theme.panelLine, lineWidth: 1.5))
        .focusSection()
    }

    private func flipRow(_ c: Channel) -> some View {
        HStack(spacing: 14) {
            RemoteImage(path: c.logo, width: 200, contentMode: .fit, placeholder: String(c.name.prefix(3)))
                .padding(4)
                .frame(width: 70, height: 46)
                .background(Theme.chip)
                .clipShape(RoundedRectangle(cornerRadius: 8))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(c.num) · \(c.name)").font(.system(size: 17, weight: .medium)).opacity(0.6).lineLimit(1)
                Text(nowOn(c)?.title ?? c.name).font(.system(size: 21, weight: .semibold)).lineLimit(1)
            }
            Spacer(minLength: 0)
            if c.favorite { Image(systemName: "star.fill").font(.system(size: 17)).foregroundStyle(.yellow) }
        }
        .padding(.horizontal, 12)
        .frame(height: 64)
    }

    // MARK: actions

    private func record(_ c: Channel) {
        Task {
            do { try await API.shared.recordNow(channelId: c.id); app.show("Recording \(nowOn(c)?.title ?? c.name)") }
            catch { app.show(error.localizedDescription) }
        }
    }

    private func favorite(_ c: Channel) {
        Task {
            try? await API.shared.setFavoriteChannel(c.id, !c.favorite)
            if let i = channels.firstIndex(where: { $0.id == c.id }) { channels[i].favorite.toggle(); current = channels[i] }
            app.show(c.favorite ? "Removed from favorites" : "Added to favorites")
        }
    }

    private func hide(_ c: Channel) {
        Task {
            try? await API.shared.setHiddenChannel(c.id, true)
            app.show("\(c.name) hidden — find it under Hidden Channels in Live TV")
            channels.removeAll { $0.id == c.id }
            focus = nil
            if let next = channels.first { show(next, force: true) } else { current = nil; preview.stop() }
        }
    }
}

/// A channel in Quick Flip: violet outline on the one in the preview, white when you're on it.
struct QuickFlipStyle: ButtonStyle {
    let current: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, current: current) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let current: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Theme.text)
                .background(RoundedRectangle(cornerRadius: 12, style: .continuous).fill(focused ? Color.white : current ? Color(red: 0.12, green: 0.1, blue: 0.2) : Theme.chip))
                .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(focused ? .clear : current ? Theme.violet : .clear, lineWidth: 2))
                .scaleEffect(focused ? 1.03 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 12, y: 6)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
