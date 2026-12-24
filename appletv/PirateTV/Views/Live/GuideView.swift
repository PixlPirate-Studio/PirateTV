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
    /// Multiview (several channels at once): the channels to start with.
    @State private var multiview: [Channel]?
    // Staying on a channel for 10 seconds grows its preview into full screen.
    @State private var zoomTask: Task<Void, Never>?
    @State private var previewRect: CGRect = .zero

    static let hours: Double = 3
    static let channelWidth: CGFloat = 470 // wide enough for whole channel names
    static let gridWidth: CGFloat = 1920 - 160 - channelWidth - 24 // the guide sits in a panel with a little room inside
    static func roundedNow() -> Double { (Date().timeIntervalSince1970 * 1000 / 1_800_000).rounded(.down) * 1_800_000 }

    private var windowEnd: Double { windowStart + GuideView.hours * 3_600_000 }
    private var pxPerMs: CGFloat { GuideView.gridWidth / CGFloat(GuideView.hours * 3_600_000) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            previewPanel
            filters
            VStack(alignment: .leading, spacing: 0) {
            timeHeader
            if let guide {
                let list = visibleChannels(guide.channels)
                if list.isEmpty {
                    MessageView(icon: "tv", title: filter == "Favorites" ? "No favorites yet" : "No channels", message: filter == "Favorites" ? "Hold the clickpad on any show in the guide and choose Add to Favorites." : "Add your IPTV provider on the server's settings page.")
                } else {
                    ScrollViewReader { proxy in
                        ScrollView(.vertical) {
                            LazyVStack(alignment: .leading, spacing: 0) {
                                ForEach(list) { ch in
                                    guideRow(ch).id(ch.id)
                                        .opacity(ch.hidden && filter != "Hidden" ? 0.55 : 1)
                                    Color.clear.frame(height: 6)
                                }
                            }
                            .padding(.horizontal, 12)
                            .padding(.bottom, 12)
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
            // The guide grid sits in one dark rounded panel, like the mockup.
            .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(Color.white.opacity(0.035)))
            .overlay(RoundedRectangle(cornerRadius: 28, style: .continuous).strokeBorder(Color.white.opacity(0.06), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 28, style: .continuous))
            .padding(.horizontal, 80)
            .padding(.bottom, 30)
        }
        .background(Theme.page.ignoresSafeArea())
        .fullScreenCover(isPresented: Binding(get: { multiview != nil }, set: { if !$0 { multiview = nil } })) {
            MultiviewView(all: visibleChannels(guide?.channels ?? []), picked: multiview ?? []).environmentObject(app)
        }
        .onChange(of: multiview == nil) { _, closed in
            // The guide's own preview steps aside while Multiview plays (and comes back after).
            if !closed { preview.stop() }
        }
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
        HStack(alignment: .center, spacing: 50) {
            ZStack(alignment: .topLeading) {
                Color.white.opacity(0.06)
                if let ch = selected?.channel {
                    RemoteImage(path: ch.logo, width: 600, contentMode: .fit, placeholder: ch.name).padding(60).opacity(0.5)
                }
                if let p = preview.player, preview.isPlaying { PreviewPlayer(player: p) }
                Text("LIVE").font(Theme.ui(16, .bold)).foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 6)
                    .background(Capsule().fill(Theme.recRed))
                    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottom)
                    .padding(.bottom, 30)
            }
            .frame(width: 320, height: 320)
            .background(GeometryReader { g in
                Color.clear
                    .onAppear { previewRect = g.frame(in: .global) }
                    .onChange(of: g.frame(in: .global)) { _, r in previewRect = r }
            })
            // Tide: the live preview is a round window with a soft glow.
            .clipShape(Circle())
            .overlay(Circle().strokeBorder(Color.white.opacity(0.08), lineWidth: 6))
            .shadow(color: Theme.accent.opacity(0.18), radius: 50)

            VStack(alignment: .leading, spacing: 12) {
                if let s = selected {
                    let p = s.programme
                    Text(["Ch \(s.channel.num)", s.channel.name, p.map { "\($0.startDate.formatted(date: .omitted, time: .shortened)) – \($0.stopDate.formatted(date: .omitted, time: .shortened))" }].compactMap { $0 }.joined(separator: "  ·  ") + (s.channel.favorite ? "  ★" : ""))
                        .font(Theme.ui(20, .medium)).foregroundStyle(Theme.soft).lineLimit(1)
                    Text(p?.title ?? "No guide information").font(Theme.display(60)).tracking(-1.5).foregroundStyle(.white).lineLimit(1).minimumScaleFactor(0.7)
                    if let p {
                        if p.isOnNow { ProgressLine(value: p.progress, color: Theme.accent).frame(width: 420) }
                        let line = [p.subtitle, p.category].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: "  ·  ")
                        if !line.isEmpty { Text(line).font(Theme.ui(19, .semibold)).foregroundStyle(Theme.soft2).lineLimit(1) }
                        Text(p.desc ?? "").font(Theme.ui(20)).foregroundStyle(Theme.soft2).lineSpacing(4).lineLimit(2).frame(maxWidth: 950, alignment: .leading)
                    }
                    actionButtons(s.channel, p)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 80)
        .padding(.top, 26)
        .padding(.bottom, 10)
        .frame(height: 360, alignment: .center)
    }

    /// Watch, Record this, Record series and Favorite, right under the show's details.
    private func actionButtons(_ ch: Channel, _ p: Programme?) -> some View {
        HStack(spacing: 14) {
            Button { app.play(ch.asItem) } label: { Text("▶  Watch") }
                .buttonStyle(GuideActionStyle(kind: .primary))
            if let p, p.stop > Date().timeIntervalSince1970 * 1000 {
                Button { record(ch, p, series: false) } label: { Text(p.isOnNow ? "●  Record now" : "●  Record this") }
                    .buttonStyle(GuideActionStyle(kind: .record))
                Button { record(ch, p, series: true) } label: { Text("●●  Record series") }
                    .buttonStyle(GuideActionStyle(kind: .recordOutline))
            }
            Button { toggleFavorite(ch) } label: { Text(ch.favorite ? "★  Favorite" : "☆  Favorite") }
                .buttonStyle(GuideActionStyle(kind: .plain))
        }
        .padding(.top, 8)
        .focusSection()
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
        HStack(spacing: 0) {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 16) {
                if selecting {
                    let shown = visibleChannels(guide?.channels ?? [])
                    Text(chosen.isEmpty ? "Press channels to pick them" : "\(chosen.count) picked").font(Theme.ui(19, .semibold)).foregroundStyle(Theme.dim)
                    Button(filter == "Hidden" ? "Show \(chosen.count) Again" : "Hide \(chosen.count)") { hideChosen(show: filter == "Hidden") }
                        .buttonStyle(GuidePillStyle(selected: true)).disabled(chosen.isEmpty)
                    Button(chosen.count == shown.count ? "Pick None" : "Pick All \(shown.count)") {
                        chosen = chosen.count == shown.count ? [] : Set(shown.map(\.id))
                    }.buttonStyle(GuidePillStyle(selected: false))
                    if (1...4).contains(chosen.count) {
                        Button { multiview = shown.filter { chosen.contains($0.id) }; selecting = false; chosen = [] } label: { Label("Multiview \(chosen.count)", systemImage: "square.grid.2x2") }
                            .buttonStyle(GuidePillStyle(selected: true))
                    }
                    Button("Done") { selecting = false; chosen = [] }.buttonStyle(GuidePillStyle(selected: false))
                } else {
                    if let sources = guide?.sources, sources.count > 1 {
                        Button("All Lists") { list = "all"; filter = "All" }
                            .buttonStyle(GuidePillStyle(selected: list == "all"))
                        ForEach(sources) { src in
                            Button(src.name) { list = src.id; filter = "All" }
                                .buttonStyle(GuidePillStyle(selected: list == src.id))
                        }
                        Rectangle().fill(Theme.panelRing).frame(width: 2, height: 34).padding(.horizontal, 6)
                    }
                    ForEach(["All", "Favorites"] + Array(groups.prefix(12)) + ["Hidden"], id: \.self) { f in
                        Button(f == "Hidden" ? "Hidden channels" : f) { filter = f }
                            .buttonStyle(GuidePillStyle(selected: filter == f))
                    }
                    Button { selecting = true; chosen = []; zoomTask?.cancel() } label: { Label("Pick Channels", systemImage: "checklist") }
                        .buttonStyle(GuidePillStyle(selected: false))
                    // Several channels at once (pick them here, or add them one by one inside).
                    Button { multiview = [] } label: { Label("Multiview", systemImage: "square.grid.2x2") }
                        .buttonStyle(GuidePillStyle(selected: false))
                }
            }
            .padding(.leading, 80).padding(.trailing, 20).padding(.vertical, 10)
        }
        .focusSection()
            let hiddenCount = (guide?.channels ?? []).filter { $0.hidden && (list == "all" || ($0.source ?? "main") == list) }.count
            Text("\(hiddenCount) hidden  ·  \(Date(timeIntervalSince1970: windowStart / 1000).formatted(date: .abbreviated, time: .omitted))")
                .font(Theme.ui(17)).foregroundStyle(Theme.muted)
                .fixedSize()
                .padding(.trailing, 80)
        }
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
            .buttonStyle(GuidePillStyle(selected: false, small: true))
            .padding(.leading, 12)
            .frame(width: GuideView.channelWidth + 12, alignment: .leading)
            ForEach(0..<Int(GuideView.hours * 2), id: \.self) { i in
                HStack(spacing: 0) {
                    Text(Date(timeIntervalSince1970: (windowStart + Double(i) * 1_800_000) / 1000).formatted(date: .omitted, time: .shortened))
                        .font(Theme.ui(17, .semibold)).foregroundStyle(Theme.soft2)
                        .padding(.leading, 14)
                    Spacer(minLength: 0)
                }
                .frame(width: GuideView.gridWidth / CGFloat(GuideView.hours * 2), alignment: .leading)
            }
        }
        .frame(height: 66)

        .focusSection()
    }

    // MARK: rows

    private func guideRow(_ ch: Channel) -> some View {
        HStack(spacing: 0) {
            Button { selecting ? toggleChosen(ch) : app.play(ch.asItem) } label: {
                HStack(spacing: 14) {
                    if selecting {
                        Image(systemName: chosen.contains(ch.id) ? "checkmark.circle.fill" : "circle")
                            .font(Theme.ui(26)).foregroundStyle(chosen.contains(ch.id) ? Theme.accent : Theme.dim)
                    }
                    RemoteImage(path: ch.logo, width: 200, contentMode: .fit, placeholder: String(ch.name.prefix(3)))
                        .padding(4)
                        .frame(width: 64, height: 45).background(Color.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                    VStack(alignment: .leading, spacing: 1) {
                        Text(ch.num).font(Theme.ui(16)).opacity(0.6)
                        Text(ch.name).font(Theme.ui(19, .semibold)).lineLimit(1).minimumScaleFactor(0.75)
                    }
                    Spacer(minLength: 0)
                    Text("★").font(Theme.ui(22)).foregroundStyle(ch.favorite ? Color(red: 0.98, green: 0.8, blue: 0.08) : Color(red: 0.29, green: 0.32, blue: 0.4))
                    Image(systemName: ch.hidden ? "eye.slash" : "eye").font(.system(size: 18)).foregroundStyle(Theme.muted)
                    Spacer(minLength: 0)
                }
                .padding(.horizontal, 10)
                .frame(width: GuideView.channelWidth - 14, height: 72, alignment: .leading)
            }
            .buttonStyle(GuideCellStyle(onNow: false, progress: 0, channel: true))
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
        .frame(height: 88)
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
                Text(p?.title ?? ch.name).font(Theme.ui(19, .semibold)).lineLimit(1)
                if let p {
                    Text("\(p.startDate.formatted(date: .omitted, time: .shortened))–\(p.stopDate.formatted(date: .omitted, time: .shortened))").font(Theme.ui(16)).opacity(0.6).lineLimit(1)
                }
            }
            .padding(.horizontal, 16)
            .frame(width: width, height: 72, alignment: .leading)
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
        // Keep the details at the top in step (the star on the Favorite button).
        if let s = selected, s.channel.id == id { selected = (guide!.channels[i], s.programme) }
        app.homeVersion += 1
    }
}

/// How a show looks in the guide: brighter when it's on now, white when focused.
/// Small pill buttons for the guide's filters and time controls (smaller than the system ones).
struct GuidePillStyle: ButtonStyle {
    var selected: Bool
    var small = false
    func makeBody(configuration: Configuration) -> some View { Pill(configuration: configuration, selected: selected, small: small) }
    /// Tide pills: white for the one that's picked, soft grey otherwise, teal when you're on it.
    private struct Pill: View {
        let configuration: ButtonStyleConfiguration
        let selected: Bool
        let small: Bool
        @Environment(\.isFocused) private var focused
        @Environment(\.isEnabled) private var enabled
        var body: some View {
            configuration.label
                .font(Theme.ui(small ? 18 : 20, .semibold))
                .padding(.horizontal, small ? 20 : 24).frame(height: small ? 48 : 54)
                .foregroundStyle(focused || selected ? Theme.bg : Theme.text)
                .background(Capsule().fill(focused ? Theme.accent : selected ? Color.white : Color.white.opacity(0.07)))
                .opacity(enabled ? 1 : 0.4)
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 12, y: 6)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

struct GuideCellStyle: ButtonStyle {
    let onNow: Bool
    let progress: Double
    var channel = false

    func makeBody(configuration: Configuration) -> some View {
        Cell(configuration: configuration, onNow: onNow, progress: progress, channel: channel)
    }

    /// Tide: soft rounded blocks; the one on now is a little lighter, the one you're on turns white.
    private struct Cell: View {
        let configuration: ButtonStyleConfiguration
        let onNow: Bool
        let progress: Double
        let channel: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Theme.bg : Color.white)
                .background(
                    ZStack(alignment: .bottomLeading) {
                        RoundedRectangle(cornerRadius: 16, style: .continuous)
                            .fill(focused ? Color.white : channel ? Color.clear : Color.white.opacity(onNow ? 0.10 : 0.045))
                        if progress > 0 && !focused {
                            Rectangle().fill(Theme.accent).frame(height: 4).frame(maxWidth: .infinity, alignment: .leading)
                                .scaleEffect(x: progress, y: 1, anchor: .leading)
                                .clipShape(RoundedRectangle(cornerRadius: 16))
                        }
                    }
                )
                .scaleEffect(focused ? 1.04 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 16, y: 8)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// The big buttons under the show's details: white Watch, red Record, outlined Record Series, Favorite.
struct GuideActionStyle: ButtonStyle {
    enum Kind { case primary, record, recordOutline, plain }
    let kind: Kind
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, kind: kind) }
    /// Tide: rounded buttons with no outlines — white Watch, soft red Record, soft grey others; teal when on.
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let kind: Kind
        @Environment(\.isFocused) private var focused
        var body: some View {
            let pink = Color(red: 1, green: 0.62, blue: 0.68)
            configuration.label
                .font(Theme.ui(21, kind == .primary ? .bold : .semibold))
                .padding(.horizontal, 28).frame(height: 62)
                .foregroundStyle(focused || kind == .primary ? Theme.bg : (kind == .record ? pink : Color.white))
                .background(
                    RoundedRectangle(cornerRadius: 18, style: .continuous)
                        .fill(focused ? Theme.accent : kind == .primary ? Color.white : kind == .record ? Theme.recRed.opacity(0.18) : Color.white.opacity(0.08))
                )
                .scaleEffect(focused ? 1.08 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 16, y: 8)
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
