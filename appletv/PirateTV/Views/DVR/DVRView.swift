import SwiftUI

/// DVR: a title with Recorded / Coming Up / Series pills, a bar showing how full the recordings
/// drive is, then one tidy card per recording. Press a card for its main action (Play, Watch from
/// the Start); the ••• button (or holding the clickpad) has the rest.
struct DVRView: View {
    @EnvironmentObject var app: AppState
    @State private var data: DVRResponse?
    @State private var error: String?
    @State private var chosen: Choice?
    @State private var section = "recorded"

    /// What you pressed, so the menu knows which buttons to show.
    enum Choice: Identifiable {
        case recording(Recording)
        case schedule(Schedule)
        case rule(RecordRule)
        var id: String {
            switch self {
            case .recording(let r): return "r" + r.id
            case .schedule(let s): return "s" + s.id
            case .rule(let r): return "u" + r.id
            }
        }
        var title: String {
            switch self {
            case .recording(let r): return r.title
            case .schedule(let s): return s.title
            case .rule(let r): return r.title ?? r.channelName ?? "Series"
            }
        }
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 26) {
                header
                if let data {
                    if let s = data.storage, s.total > 0 { storageBar(s) }
                    let cards = cards(for: data)
                    if cards.isEmpty {
                        emptyMessage
                    } else {
                        LazyVStack(alignment: .leading, spacing: 14) {
                            ForEach(cards, id: \.id) { c in card(c) }
                        }
                        .focusSection()
                    }
                } else if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Can't load the DVR", message: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 500)
                }
            }
            .padding(.horizontal, 80)
            .padding(.vertical, 20)
        }
        .ignoresSafeArea(edges: .horizontal)
        .background(Theme.bg.ignoresSafeArea())
        .task {
            // Keep it fresh while you're looking at it (recordings finish, new ones start).
            while !Task.isCancelled {
                await load()
                try? await Task.sleep(nanoseconds: 15_000_000_000)
            }
        }
        .confirmationDialog(chosen?.title ?? "", isPresented: Binding(get: { chosen != nil }, set: { if !$0 { chosen = nil } }), titleVisibility: .visible) {
            if let c = chosen { actions(for: c) }
        } message: {
            if let c = chosen { Text(detail(for: c)) }
        }
    }

    func load() async {
        do { data = try await API.shared.get("/api/dvr"); error = nil }
        catch { if data == nil { self.error = error.localizedDescription } }
    }

    // MARK: top

    private var header: some View {
        HStack(spacing: 16) {
            Text("DVR").font(.system(size: 46, weight: .bold)).padding(.trailing, 20)
            ForEach(sections, id: \.id) { s in
                Button(s.count > 0 ? "\(s.title)  \(s.count)" : s.title) { section = s.id }
                    .buttonStyle(GuidePillStyle(selected: section == s.id))
            }
            Spacer()
        }
        .focusSection()
    }

    private var sections: [(id: String, title: String, count: Int)] {
        let d = data
        let recorded = d?.recordings.filter { $0.status != "failed" }.count ?? 0
        let failed = d?.recordings.filter { $0.status == "failed" }.count ?? 0
        var out: [(String, String, Int)] = [
            ("recorded", "Recorded", recorded),
            ("upcoming", "Coming Up", d?.schedules.filter { $0.status == "scheduled" }.count ?? 0),
            ("series", "Series", d?.rules.count ?? 0),
        ]
        if failed > 0 { out.append(("failed", "Didn't Record", failed)) }
        return out.map { (id: $0.0, title: $0.1, count: $0.2) }
    }

    private func storageBar(_ s: DVRStorage) -> some View {
        let frac = min(1, max(0, s.used / s.total))
        return VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("Recording storage\(s.path.map { " · \($0)" } ?? "")")
                Spacer()
                Text("\(size(s.used)) of \(size(s.total)) used")
            }
            .font(.system(size: 22, weight: .medium)).foregroundStyle(Theme.soft)
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    Capsule().fill(Theme.panelRing)
                    Capsule().fill(frac > 0.9 ? Theme.recRed : Theme.violet).frame(width: max(10, g.size.width * frac))
                }
            }
            .frame(height: 10)
        }
        .padding(.horizontal, 26).padding(.vertical, 20)
        .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Theme.panel))
        .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Theme.panelLine, lineWidth: 1.5))
    }

    private func size(_ bytes: Double) -> String {
        bytes >= 1e12 ? String(format: "%.1f TB", bytes / 1e12) : String(format: "%.0f GB", bytes / 1e9)
    }

    @ViewBuilder private var emptyMessage: some View {
        switch section {
        case "upcoming": MessageView(icon: "calendar", title: "Nothing coming up", message: "In the Live TV guide, press a show that hasn't started yet to record it.")
        case "series": MessageView(icon: "repeat", title: "No series recordings", message: "In the Live TV guide, hold the clickpad on a show and choose Record Every Episode.")
        case "failed": MessageView(icon: "checkmark.circle", title: "Nothing failed", message: "Every recording worked.")
        default: MessageView(icon: "record.circle", title: "Nothing recorded yet", message: "While watching live TV, press up and choose Record. In the guide, hold the clickpad on a show to record it or every episode.")
        }
    }

    // MARK: cards

    struct Card {
        let id: String
        let title: String
        let sub: String
        let logo: String?
        let badge: String?
        let badgeColor: Color
        let action: String
        let choice: Choice
    }

    private func when(_ ms: Double) -> String { Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened) }
    private func time(_ ms: Double) -> String { Date(timeIntervalSince1970: ms / 1000).formatted(date: .omitted, time: .shortened) }

    private func cards(for d: DVRResponse) -> [Card] {
        switch section {
        case "upcoming":
            return d.schedules.filter { $0.status == "scheduled" }.map { s in
                Card(id: "s" + s.id, title: s.title, sub: "\(when(s.start)) – \(time(s.end)) · \(s.channelName ?? "")",
                     logo: s.channelLogo, badge: s.ruleId != nil ? "SERIES" : "ONCE",
                     badgeColor: s.ruleId != nil ? Theme.purple : Theme.panelRing, action: "Options", choice: .schedule(s))
            }
        case "series":
            return d.rules.map { r in
                let how = r.kind == "series" ? "Every airing" : "Every day at \(r.startTime ?? "")"
                let keep = (r.keep ?? 0) > 0 ? " · keeps newest \(r.keep ?? 0)" : ""
                return Card(id: "u" + r.id, title: r.title ?? r.channelName ?? "Series", sub: "\(how) · \(r.channelName ?? "Any channel")\(keep)",
                            logo: r.channelLogo, badge: "SERIES", badgeColor: Theme.purple, action: "Options", choice: .rule(r))
            }
        case "failed":
            return d.recordings.filter { $0.status == "failed" }.map { r in
                Card(id: "r" + r.id, title: r.title, sub: r.error ?? "This recording didn't work", logo: r.channelLogo,
                     badge: "FAILED", badgeColor: Theme.recRed, action: "Options", choice: .recording(r))
            }
        default:
            // Recording now first, then newest first.
            let list = d.recordings.filter { $0.status != "failed" }
                .sorted { ($0.status == "recording" ? 1 : 0, $0.start) > ($1.status == "recording" ? 1 : 0, $1.start) }
            return list.map { r in
                let live = r.status == "recording"
                var sub: String
                if live {
                    sub = "Recording now · \(r.channelName ?? "")" + (r.end.map { " · ends \(time($0))" } ?? "")
                } else {
                    sub = "\(when(r.start))"
                    if let e = r.end, e > r.start { sub += " · \(Int((e - r.start) / 60_000)) min" }
                    sub += " · \(r.channelName ?? "")"
                    if let size = r.size, size > 0 { sub += String(format: " · %.1f GB", size / 1e9) }
                }
                return Card(id: "r" + r.id, title: r.title, sub: sub, logo: r.channelLogo,
                            badge: live ? "● REC" : (r.watched == true ? "Watched" : "NEW"),
                            badgeColor: live ? Theme.recRed : Theme.panelRing,
                            action: live ? "Watch from Start" : "Play", choice: .recording(r))
            }
        }
    }

    private func card(_ c: Card) -> some View {
        HStack(spacing: 16) {
            Button { primary(c.choice) } label: {
                HStack(spacing: 24) {
                    ZStack(alignment: .topLeading) {
                        ZStack {
                            Theme.chip
                            RemoteImage(path: c.logo, width: 300, contentMode: .fit, placeholder: String(c.title.prefix(2)).uppercased(), transparentWhileMissing: c.logo != nil)
                                .padding(18)
                        }
                        .frame(width: 192, height: 108)
                        .clipShape(RoundedRectangle(cornerRadius: 12, style: .continuous))
                        if let b = c.badge {
                            Text(b).font(.system(size: 15, weight: .heavy))
                                .padding(.horizontal, 9).padding(.vertical, 3)
                                .background(c.badgeColor, in: RoundedRectangle(cornerRadius: 6))
                                .foregroundStyle(.white)
                                .padding(8)
                        }
                    }
                    VStack(alignment: .leading, spacing: 6) {
                        Text(c.title).font(.system(size: 27, weight: .semibold)).lineLimit(1)
                        Text(c.sub).font(.system(size: 21)).opacity(0.7).lineLimit(1)
                    }
                    Spacer(minLength: 20)
                    Text(c.action).font(.system(size: 21, weight: .semibold))
                        .padding(.horizontal, 22).frame(height: 50)
                        .overlay(Capsule().strokeBorder(.secondary, lineWidth: 1.5))
                }
                .padding(14)
            }
            .buttonStyle(PanelRowStyle())
            .contextMenu { actions(for: c.choice) }

            Button { chosen = c.choice } label: { Image(systemName: "ellipsis").font(.system(size: 26, weight: .bold)) }
                .buttonStyle(GuidePillStyle(selected: false))
                .accessibilityLabel("More")
        }
    }

    private func primary(_ c: Choice) {
        switch c {
        case .recording(let r) where r.status != "failed":
            app.play(MediaItem(id: r.id, source: "recording", type: "recording", title: r.title, recording: r.status == "recording"))
        default:
            chosen = c
        }
    }

    // MARK: the menu

    private func detail(for c: Choice) -> String {
        switch c {
        case .recording(let r):
            if r.status == "recording" { return "Recording now on \(r.channelName ?? "")" }
            if r.status == "failed" { return r.error ?? "This recording didn't work" }
            return "\(r.channelName ?? "") · \(when(r.start))"
        case .schedule(let s): return "\(s.channelName ?? "") · \(when(s.start))"
        case .rule(let r): return r.kind == "series" ? "Records every airing on \(r.channelName ?? "any channel")" : "Repeats at \(r.startTime ?? "")"
        }
    }

    @ViewBuilder private func actions(for c: Choice) -> some View {
        switch c {
        case .recording(let r):
            if r.status != "failed" {
                Button(r.status == "recording" ? "Watch from the Start" : "Play") {
                    app.play(MediaItem(id: r.id, source: "recording", type: "recording", title: r.title, recording: r.status == "recording"))
                }
            }
            if r.status == "recording" {
                Button("Stop Recording") { run("Recording stopped") { try await API.shared.send("/api/recordings/\(r.id)/stop") } }
            }
            if r.status == "done" {
                Button(r.watched == true ? "Mark Unwatched" : "Mark Watched") {
                    run(nil) { try await API.shared.send("/api/recordings/\(r.id)/watched", ["watched": r.watched != true]) }
                }
            }
            if r.status != "recording" {
                Button("Delete Recording", role: .destructive) { run("Recording deleted") { try await API.shared.send("/api/recordings/\(r.id)", method: "DELETE") } }
            }
        case .schedule(let s):
            Button("Cancel This Recording", role: .destructive) { run("Recording cancelled") { try await API.shared.send("/api/dvr/schedule/\(s.id)", method: "DELETE") } }
        case .rule(let r):
            Button("Stop Recording This Series", role: .destructive) { run("Series recording removed") { try await API.shared.send("/api/dvr/rules/\(r.id)", method: "DELETE") } }
        }
        Button("Cancel", role: .cancel) {}
    }

    private func run(_ done: String?, _ work: @escaping () async throws -> Void) {
        Task {
            do {
                try await work()
                if let done { app.show(done) }
                app.homeVersion += 1
                await load()
            } catch { app.show(error.localizedDescription) }
        }
    }
}

/// A dark card with a thin outline (DVR rows); it lifts and turns white when you land on it.
struct PanelRowStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Color.black : Theme.text)
                .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(focused ? Color.white : Theme.panel))
                .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(focused ? Color.clear : Theme.panelLine, lineWidth: 1.5))
                .scaleEffect(focused ? 1.02 : (configuration.isPressed ? 0.98 : 1))
                .shadow(color: .black.opacity(focused ? 0.45 : 0), radius: 20, y: 10)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}
