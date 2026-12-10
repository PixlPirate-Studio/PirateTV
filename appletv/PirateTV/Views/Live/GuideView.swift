import SwiftUI
import AVFoundation

/// Live TV: a preview of the channel you're on at the top, the TV guide grid underneath.
struct GuideView: View {
    @EnvironmentObject var app: AppState
    @StateObject private var preview = PreviewController()
    @State private var guide: GuideResponse?
    @State private var error: String?
    @State private var filter = "All"
    // Which channel list ("all" = every list). Remembered, and the player's channel strip and
    // channel up/down stay within it.
    @AppStorage("liveList") private var list = "all"
    @State private var inGrid: String?
    @FocusState private var channelFocus: String?
    @State private var stayOn: String?        // the guide cell you're on (nil = you're up on the tabs/buttons)
    @State private var windowStart = GuideView.roundedNow()
    @State private var selected: (channel: Channel, programme: Programme?)?
    @State private var previewChannel: String?
    @State private var askRecord: (channel: Channel, programme: Programme)?
    // Picking several channels at once (to hide or show them).
    @State private var selecting = false
    @State private var chosen: Set<String> = []
    // Staying on a channel for 10 seconds grows its preview into full screen.
    @State private var zoomTask: Task<Void, Never>?
    @State private var previewRect: CGRect = .zero

    static let hours: Double = 3
    static let channelWidth: CGFloat = 470 // wide enough for whole channel names
    static let gridWidth: CGFloat = 1920 - 160 - channelWidth
    static func roundedNow() -> Double { (Date().timeIntervalSince1970 * 1000 / 1_800_000).rounded(.down) * 1_800_000 }

    private var windowEnd: Double { windowStart + GuideView.hours * 3_600_000 }
    private var pxPerMs: CGFloat { GuideView.gridWidth / CGFloat(GuideView.hours * 3_600_000) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            previewPanel
            lists
            filters
            timeHeader
            if let guide {
                let list = visibleChannels(guide.channels)
                if list.isEmpty {
                    MessageView(icon: "tv", title: filter == "Favorites" ? "No favorites yet" : "No channels", message: filter == "Favorites" ? "Hold the clickpad on any show in the guide and choose Add to Favorites." : "Add your IPTV provider on the server's settings page.")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 4) {
                                ForEach(list) { ch in guideRow(ch).id(ch.id) }
                            }
                            .padding(.horizontal, 80)
                            .padding(.vertical, 12)
                        }
                        .focusSection()
                        // After hiding a channel, stay where you were (on the next one), not back at the top.
                        .onChange(of: stayOn) { _, id in
                            guard let id else { return }
                            proxy.scrollTo(id, anchor: .center)
                            DispatchQueue.main.async { channelFocus = id; stayOn = nil }
                        }
                    }
                }
            } else if let error {
                MessageView(icon: "wifi.exclamationmark", title: "Can't load the guide", message: error) { Task { await load() } }
            } else {
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .task { await load() }
        .onDisappear { zoomTask?.cancel(); preview.stop(); previewChannel = nil }
        // The little preview stops while a channel plays full screen, and comes back afterwards.
        .onChange(of: app.playing?.id) { _, now in
            if now != nil {
                zoomTask?.cancel()
                preview.stop()
                previewChannel = nil
            } else if let s = selected {
                select(s.channel, s.programme)
            }
        }
        .confirmationDialog(askRecord?.programme.title ?? "", isPresented: Binding(get: { askRecord != nil }, set: { if !$0 { askRecord = nil } })) {
            if let a = askRecord {
                Button("Record This Show") { record(a.channel, a.programme, series: false) }
                Button("Record Every Episode") { record(a.channel, a.programme, series: true) }
                Button("Cancel", role: .cancel) {}
            }
        } message: {
            if let a = askRecord { Text("\(a.channel.name) · \(a.programme.startDate.formatted(date: .abbreviated, time: .shortened))") }
        }
    }

    func load() async {
        do {
            guide = try await API.shared.guide(hours: 12, start: GuideView.roundedNow() - 3_600_000, all: true)
            error = nil
            if selected == nil, let first = visibleChannels(guide?.channels ?? []).first {
                select(first, first.programmes?.first(where: { $0.isOnNow }))
            }
        } catch { self.error = error.localizedDescription }
    }

    private func visibleChannels(_ everything: [Channel]) -> [Channel] {
        let all = list == "all" ? everything : everything.filter { ($0.source ?? "main") == list }
        switch filter {
        case "All": return all.filter { !$0.hidden }
        case "Favorites": return all.filter { $0.favorite && !$0.hidden }
        case "Hidden": return all.filter(\.hidden)
        default: return all.filter { !$0.hidden && $0.group == filter }
        }
    }

    private var groups: [String] {
        var seen: [String] = []
        for c in guide?.channels ?? [] where !c.hidden && (list == "all" || (c.source ?? "main") == list) {
            if let g = c.group, !g.isEmpty, !seen.contains(g) { seen.append(g) }
        }
        return seen
    }

    // MARK: top preview

    private var previewPanel: some View {
        HStack(alignment: .top, spacing: 50) {
            ZStack(alignment: .topLeading) {
                Theme.card
                if let ch = selected?.channel {
                    RemoteImage(path: ch.logo, width: 600, contentMode: .fit, placeholder: ch.name).padding(60)
                }
                if let p = preview.player, preview.isPlaying { PreviewPlayer(player: p) }
            }
            .frame(width: 544, height: 306)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { previewRect = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, r in previewRect = r }
            })
            .clipShape(RoundedRectangle(cornerRadius: 16))

            VStack(alignment: .leading, spacing: 14) {
                if let s = selected {
                    Text("\(s.channel.num) · \(s.channel.name)\(s.channel.favorite ? "  ★" : "")").font(.callout).foregroundStyle(Theme.dim)
                    Text(s.programme?.title ?? "No guide information").font(.system(size: 38, weight: .bold)).lineLimit(1)
                    if let p = s.programme {
                        HStack(spacing: 16) {
                            Text("\(p.startDate.formatted(date: .omitted, time: .shortened)) – \(p.stopDate.formatted(date: .omitted, time: .shortened))")
                            if p.isOnNow { ProgressLine(value: p.progress, color: Theme.live).frame(width: 220) }
                            if let c = p.category, !c.isEmpty { Text(c) }
                        }
                        .font(.callout).foregroundStyle(.white.opacity(0.85))
                        if let st = p.subtitle { Text(st).font(Theme.body.weight(.semibold)) }
                        Text(p.desc ?? "").font(.callout).foregroundStyle(.white.opacity(0.8)).lineLimit(3)
                    }
                    Text(s.programme?.isOnNow == false ? "Press to record · Hold for more" : "Press to watch · Hold for more").font(.caption).foregroundStyle(Theme.dim)
                }
            }
            Spacer()
        }
        .padding(.horizontal, 80)
        .padding(.top, 34)
        .frame(height: 360, alignment: .top)
    }

    /// Your channel lists (when you have more than one), by name, above the guide.
    @ViewBuilder private var lists: some View {
        if let sources = guide?.sources, sources.count > 1 {
            ScrollView(.horizontal, showsIndicators: false) {
                HStack(spacing: 16) {
                    Image(systemName: "list.bullet.rectangle").font(.system(size: 24)).foregroundStyle(Theme.dim)
                    Button("All Lists") { list = "all"; filter = "All" }
                        .buttonStyle(GuidePillStyle(selected: list == "all"))
                    ForEach(sources) { src in
                        Button(src.name) { list = src.id; filter = "All" }
                            .buttonStyle(GuidePillStyle(selected: list == src.id))
                    }
                }
                .padding(.horizontal, 80).padding(.top, 6)
            }
            .focusSection()
        }
    }

    private var filters: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                if selecting {
                    let shown = visibleChannels(guide?.channels ?? [])
                    Text(chosen.isEmpty ? "Press channels to pick them" : "\(chosen.count) picked").font(.system(size: 21, weight: .semibold)).foregroundStyle(Theme.dim)
                    Button(filter == "Hidden" ? "Show \(chosen.count) Again" : "Hide \(chosen.count)") { hideChosen(show: filter == "Hidden") }
                        .buttonStyle(GuidePillStyle(selected: true)).disabled(chosen.isEmpty)
                    Button(chosen.count == shown.count ? "Pick None" : "Pick All \(shown.count)") {
                        chosen = chosen.count == shown.count ? [] : Set(shown.map(\.id))
                    }.buttonStyle(GuidePillStyle(selected: false))
                    Button("Done") { selecting = false; chosen = [] }.buttonStyle(GuidePillStyle(selected: false))
                } else {
                    ForEach(["All", "Favorites"] + Array(groups.prefix(12)) + ["Hidden"], id: \.self) { f in
                        Button(f == "Hidden" ? "Hidden Channels" : f) { filter = f }
                            .buttonStyle(GuidePillStyle(selected: filter == f))
                    }
                    Button { selecting = true; chosen = []; zoomTask?.cancel() } label: { Label("Pick Channels", systemImage: "checklist") }
                        .buttonStyle(GuidePillStyle(selected: false))
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 10)
        }
        .focusSection()
    }

    private var timeHeader: some View {
        HStack(spacing: 0) {
            HStack(spacing: 12) {
                Button { windowStart -= 2 * 3_600_000 } label: { Image(systemName: "chevron.left") }
                    .disabled(windowStart <= GuideView.roundedNow() - 3_600_000)
                Button { windowStart = GuideView.roundedNow() } label: { Text("Now") }
                Button { windowStart += 2 * 3_600_000 } label: { Image(systemName: "chevron.right") }
                    .disabled(windowEnd >= (guide?.end ?? 0))
            }
            .buttonStyle(GuidePillStyle(selected: false))
            .frame(width: GuideView.channelWidth, alignment: .leading)
            ForEach(0..<Int(GuideView.hours * 2), id: \.self) { i in
                Text(Date(timeIntervalSince1970: (windowStart + Double(i) * 1_800_000) / 1000).formatted(date: .omitted, time: .shortened))
                    .font(.caption.weight(.semibold)).foregroundStyle(Theme.dim)
                    .frame(width: GuideView.gridWidth / CGFloat(GuideView.hours * 2), alignment: .leading)
            }
        }
        .padding(.horizontal, 80)
        .padding(.bottom, 6)
        .focusSection()
    }

    // MARK: rows

    private func guideRow(_ ch: Channel) -> some View {
        HStack(spacing: 0) {
            Button { selecting ? toggleChosen(ch) : app.play(ch.asItem) } label: {
                HStack(spacing: 14) {
                    if selecting {
                        Image(systemName: chosen.contains(ch.id) ? "checkmark.circle.fill" : "circle")
                            .font(.system(size: 26)).foregroundStyle(chosen.contains(ch.id) ? Theme.accent : Theme.dim)
                    }
                    Text(ch.num).font(.system(size: 20, weight: .medium)).frame(width: 50, alignment: .trailing)
                    RemoteImage(path: ch.logo, width: 200, contentMode: .fit, placeholder: String(ch.name.prefix(3)))
                        .frame(width: 68, height: 42).background(Theme.card).clipShape(RoundedRectangle(cornerRadius: 6))
                    Text(ch.name).font(.system(size: 21, weight: .semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    if ch.favorite { Image(systemName: "star.fill").font(.system(size: 16)).foregroundStyle(.yellow) }
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 8)
                .frame(width: GuideView.channelWidth - 12, height: 58, alignment: .leading)
            }
            .buttonStyle(GuideCellStyle(onNow: false, progress: 0))
            .focused($channelFocus, equals: ch.id)
            .onFocusChange { focused in cellFocus(focused, "c" + ch.id) { select(ch, ch.programmes?.first(where: { $0.isOnNow }), fromGrid: true) } }
            .contextMenu { channelMenu(ch, nil) }
            .frame(width: GuideView.channelWidth, alignment: .leading)

            HStack(spacing: 6) {
                let blocks = programmeBlocks(ch)
                if blocks.isEmpty {
                    programmeButton(ch, nil, width: GuideView.gridWidth - 6)
                } else {
                    ForEach(blocks) { b in
                        if b.isGap { Color.clear.frame(width: b.width) } else { programmeButton(ch, b.programme, width: b.width) }
                    }
                }
            }
            .frame(width: GuideView.gridWidth, alignment: .leading)
            .clipped()
        }
        .frame(height: 64)
        .focusSection()
    }

    /// Cuts each show to the visible time window and works out its width.
    struct Block: Identifiable {
        let id: Double
        let programme: Programme?
        let width: CGFloat
        let isGap: Bool
    }

    private func programmeBlocks(_ ch: Channel) -> [Block] {
        var out: [Block] = []
        var cursor = windowStart
        for p in (ch.programmes ?? []) where p.stop > windowStart && p.start < windowEnd {
            let s = max(p.start, windowStart), e = min(p.stop, windowEnd)
            if s > cursor + 60_000 { out.append(Block(id: cursor - 1, programme: nil, width: CGFloat(s - cursor) * pxPerMs - 6, isGap: true)) }
            out.append(Block(id: s, programme: p, width: max(40, CGFloat(e - s) * pxPerMs - 6), isGap: false))
            cursor = e
        }
        return out
    }

    private func programmeButton(_ ch: Channel, _ p: Programme?, width: CGFloat) -> some View {
        Button {
            if selecting { toggleChosen(ch); return }
            if let p, !p.isOnNow, p.start > Date().timeIntervalSince1970 * 1000 {
                askRecord = (ch, p)
            } else {
                app.play(ch.asItem)
            }
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                Text(p?.title ?? ch.name).font(.system(size: 21, weight: .semibold)).lineLimit(1)
                if let p {
                    Text(p.startDate.formatted(date: .omitted, time: .shortened)).font(.system(size: 16)).foregroundStyle(Theme.dim)
                }
            }
            .padding(.horizontal, 14)
            .frame(width: width, height: 58, alignment: .leading)
        }
        .buttonStyle(GuideCellStyle(onNow: p?.isOnNow ?? true, progress: p?.isOnNow == true ? p!.progress : 0))
        .onFocusChange { focused in cellFocus(focused, "p" + ch.id + "\(p?.start ?? 0)") { select(ch, p, fromGrid: true) } }
        .contextMenu { channelMenu(ch, p) }
    }

    @ViewBuilder private func channelMenu(_ ch: Channel, _ p: Programme?) -> some View {
            Button { app.play(ch.asItem) } label: { Label("Watch \(ch.name)", systemImage: "play.fill") }
            if let p {
                Button { record(ch, p, series: false) } label: { Label(p.isOnNow ? "Record Now" : "Record This Show", systemImage: "record.circle") }
                Button { record(ch, p, series: true) } label: { Label("Record Every Episode", systemImage: "record.circle.fill") }
            }
            Button { toggleFavorite(ch) } label: { Label(ch.favorite ? "Remove from Favorites" : "Add to Favorites", systemImage: ch.favorite ? "star.slash" : "star") }
            Button(role: ch.hidden ? nil : .destructive) { toggleHidden(ch) } label: { Label(ch.hidden ? "Show Channel Again" : "Hide Channel", systemImage: ch.hidden ? "eye" : "eye.slash") }
    }

    /// Keeps track of whether you're down in the guide (sound and the full-screen stretch only happen there).
    private func cellFocus(_ focused: Bool, _ key: String, onFocus: () -> Void) {
        if focused {
            inGrid = key
            onFocus()
        } else if inGrid == key {
            inGrid = nil
            // Moved up to the buttons or tabs: no sound, no stretching to full screen.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) {
                if inGrid == nil { zoomTask?.cancel(); preview.player?.isMuted = true }
            }
        }
    }

    private func select(_ ch: Channel, _ p: Programme?, fromGrid: Bool = false) {
        selected = (ch, p)
        if previewChannel != ch.id {
            previewChannel = ch.id
            // The picture starts after a moment. Sound (after 3 seconds) and the full-screen stretch
            // (after 10) only happen while you're down in the guide itself.
            preview.load(for: ch.asItem, allowTrailers: false, delay: 1.2, soundAfter: fromGrid ? 3 : nil)
            zoomTask?.cancel()
            guard fromGrid else { return }
            startZoomTimer(ch)
        } else if fromGrid {
            // Came back down onto the same channel: carry on from here.
            if preview.player?.isMuted == true, preview.isPlaying {
                Task { try? await Task.sleep(nanoseconds: 3_000_000_000); if inGrid != nil, previewChannel == ch.id { preview.player?.isMuted = false } }
            }
            if zoomTask == nil || zoomTask?.isCancelled == true { startZoomTimer(ch) }
        }
    }

    private func startZoomTimer(_ ch: Channel) {
        zoomTask?.cancel()
        zoomTask = Task {
            try? await Task.sleep(nanoseconds: 10_000_000_000)
            guard !Task.isCancelled, previewChannel == ch.id, inGrid != nil, !selecting, app.playing == nil else { return }
            zoomIn(ch)
        }
    }

    /// Grows the little preview into full screen, then the full player carries on with the very same
    /// video and sound (no restart, no audio gap).
    private func zoomIn(_ ch: Channel) {
        guard previewRect.width > 0, preview.isPlaying, let p = preview.release() else { return }
        p.isMuted = false
        app.zoomFull = false
        app.zoom = (p, previewRect)
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 50_000_000)
            withAnimation(.spring(response: 0.7, dampingFraction: 0.88)) { app.zoomFull = true }
            try? await Task.sleep(nanoseconds: 750_000_000)
            PlayerModel.handoff = (ch.asItem.id, p)
            var t = Transaction()
            t.disablesAnimations = true
            withTransaction(t) { app.play(ch.asItem) }
            try? await Task.sleep(nanoseconds: 1_200_000_000)
            app.zoom = nil
            app.zoomFull = false
        }
    }

    private func toggleChosen(_ ch: Channel) {
        if chosen.contains(ch.id) { chosen.remove(ch.id) } else { chosen.insert(ch.id) }
    }

    /// Hides (or brings back) every picked channel at once.
    private func hideChosen(show: Bool) {
        let ids = chosen
        Task {
            await withTaskGroup(of: Void.self) { g in
                for id in ids { g.addTask { try? await API.shared.setHiddenChannel(id, !show) } }
            }
            for id in ids { update(id) { $0.hidden = !show } }
            app.show(show ? "\(ids.count) channels are back" : "\(ids.count) channels hidden — find them under Hidden Channels")
            chosen = []
            selecting = false
        }
    }

    // MARK: actions

    private func record(_ ch: Channel, _ p: Programme, series: Bool) {
        Task {
            do {
                if series {
                    try await API.shared.recordSeries(title: p.title ?? ch.name, channelId: ch.id)
                    app.show("Recording every \(p.title ?? "episode")")
                } else if p.isOnNow {
                    try await API.shared.recordNow(channelId: ch.id)
                    app.show("Recording \(p.title ?? ch.name)")
                } else {
                    try await API.shared.record(channelId: ch.id, start: p.start)
                    app.show("Scheduled \(p.title ?? "")")
                }
            } catch { app.show(error.localizedDescription) }
        }
    }

    private func toggleFavorite(_ ch: Channel) {
        Task {
            try? await API.shared.setFavoriteChannel(ch.id, !ch.favorite)
            update(ch.id) { $0.favorite.toggle() }
        }
    }

    private func toggleHidden(_ ch: Channel) {
        // The channel that'll take this one's place in the list (the next one, or the one before at the end).
        let shown = visibleChannels(guide?.channels ?? [])
        let i = shown.firstIndex { $0.id == ch.id }
        let neighbor = i.flatMap { i in i + 1 < shown.count ? shown[i + 1].id : (i > 0 ? shown[i - 1].id : nil) }
        Task {
            try? await API.shared.setHiddenChannel(ch.id, !ch.hidden)
            update(ch.id) { $0.hidden.toggle() }
            stayOn = neighbor
            app.show(ch.hidden ? "\(ch.name) is back" : "\(ch.name) hidden — find it under Hidden Channels")
        }
    }

    private func update(_ id: String, _ change: (inout Channel) -> Void) {
        guard let i = guide?.channels.firstIndex(where: { $0.id == id }) else { return }
        change(&guide!.channels[i])
        app.homeVersion += 1
    }
}

/// How a show looks in the guide: brighter when it's on now, white when focused.
/// Small pill buttons for the guide's filters and time controls (smaller than the system ones).
struct GuidePillStyle: ButtonStyle {
    var selected: Bool
    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, selected: selected) }
    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(.system(size: 21, weight: .semibold))
                .padding(.horizontal, 20).frame(height: 44)
                .foregroundStyle(focused ? Color.black : .white)
                .background(Capsule().fill(focused ? Color.white : selected ? Theme.accent.opacity(0.55) : Color.white.opacity(0.12)))
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(focused ? 1.06 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct GuideCellStyle: ButtonStyle {
    let onNow: Bool
    let progress: Double

    func makeBody(configuration: Configuration) -> some View {
        Cell(configuration: configuration, onNow: onNow, progress: progress)
    }

    private struct Cell: View {
        let configuration: ButtonStyleConfiguration
        let onNow: Bool
        let progress: Double
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Color.white)
                .background(
                    ZStack(alignment: .bottomLeading) {
                        RoundedRectangle(cornerRadius: 10).fill(focused ? Color.white : (onNow ? Color(white: 0.16) : Color(white: 0.1)))
                        if progress > 0 {
                            Rectangle().fill(Theme.live).frame(height: 4).frame(maxWidth: .infinity, alignment: .leading)
                                .scaleEffect(x: progress, y: 1, anchor: .leading)
                                .clipShape(RoundedRectangle(cornerRadius: 10))
                        }
                    }
                )
                .scaleEffect(focused ? 1.04 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

private struct FocusChange: ViewModifier {
    let action: (Bool) -> Void
    @FocusState private var focused: Bool
    func body(content: Content) -> some View {
        content.focused($focused).onChange(of: focused) { _, new in action(new) }
    }
}

extension View {
    func onFocusChange(_ action: @escaping (Bool) -> Void) -> some View { modifier(FocusChange(action: action)) }
}
