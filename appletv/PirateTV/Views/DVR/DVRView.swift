import SwiftUI

/// DVR: rows like the Home screen (Recording Now, Recorded, Coming Up, Series).
/// Pressing any tile opens a menu with what you can do with it.
struct DVRView: View {
    @EnvironmentObject var app: AppState
    @State private var data: DVRResponse?
    @State private var error: String?
    @State private var chosen: Choice?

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
            LazyVStack(alignment: .leading, spacing: 40) {
                if let data {
                    let now = data.recordings.filter { $0.status == "recording" }
                    let done = data.recordings.filter { $0.status == "done" }
                    let failed = data.recordings.filter { $0.status == "failed" }
                    let upcoming = data.schedules.filter { $0.status == "scheduled" }
                    if now.isEmpty && done.isEmpty && failed.isEmpty && upcoming.isEmpty && data.rules.isEmpty {
                        MessageView(icon: "record.circle", title: "Nothing recorded yet", message: "While watching live TV, press up and choose Record. In the guide, hold the clickpad on a show to record it or every episode.")
                    }
                    if !now.isEmpty { row("Recording Now", now.map(item)) { pick($0, in: data) } }
                    if !done.isEmpty { row("Recorded", done.map(item)) { pick($0, in: data) } }
                    if !upcoming.isEmpty { row("Coming Up", upcoming.map(item)) { pick($0, in: data) } }
                    if !data.rules.isEmpty { row("Series Recordings", data.rules.map(item)) { pick($0, in: data) } }
                    if !failed.isEmpty { row("Didn't Record", failed.map(item)) { pick($0, in: data) } }
                } else if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Can't load the DVR", message: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 500)
                }
            }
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

    // MARK: rows

    private func row(_ title: String, _ items: [MediaItem], _ onSelect: @escaping (MediaItem) -> Void) -> some View {
        VStack(alignment: .leading, spacing: 18) {
            Text(title).font(Theme.rowTitle).padding(.leading, 80)
            ScrollView(.horizontal, showsIndicators: false) {
                LazyHStack(alignment: .top, spacing: 40) {
                    ForEach(items) { it in
                        VStack(alignment: .leading, spacing: 8) {
                            MediaCard(item: it, style: .wide) { onSelect(it) }
                            Text(it.overview ?? "").font(.caption).foregroundStyle(Theme.dim).lineLimit(2).frame(width: 400, alignment: .leading)
                        }
                    }
                }
                .padding(.horizontal, 80)
                .padding(.vertical, 30)
            }
            .scrollClipDisabled()
        }
        .focusSection()
    }

    private func when(_ ms: Double) -> String { Date(timeIntervalSince1970: ms / 1000).formatted(date: .abbreviated, time: .shortened) }

    private func item(_ r: Recording) -> MediaItem {
        var sub = "\(r.channelName ?? "") · \(when(r.start))"
        if let size = r.size, size > 0 { sub += String(format: " · %.1f GB", size / 1e9) }
        if r.status == "failed", let e = r.error { sub = e }
        return MediaItem(id: "r:" + r.id, source: "dvr", type: "recording", title: r.title, overview: sub, recording: r.status == "recording", watched: r.watched)
    }
    private func item(_ s: Schedule) -> MediaItem {
        MediaItem(id: "s:" + s.id, source: "dvr", type: "schedule", title: s.title,
                  overview: "\(s.channelName ?? "") · \(when(s.start)) – \(Date(timeIntervalSince1970: s.end / 1000).formatted(date: .omitted, time: .shortened))")
    }
    private func item(_ r: RecordRule) -> MediaItem {
        let how = r.kind == "series" ? "Every airing" : "Every day at \(r.startTime ?? "")"
        let keep = (r.keep ?? 0) > 0 ? " · keeps newest \(r.keep ?? 0)" : ""
        return MediaItem(id: "u:" + r.id, source: "dvr", type: "rule", title: r.title ?? r.channelName ?? "Series",
                         overview: "\(how) · \(r.channelName ?? "Any channel")\(keep)")
    }

    private func pick(_ it: MediaItem, in data: DVRResponse) {
        let raw = String(it.id.dropFirst(2))
        switch it.id.prefix(2) {
        case "r:": if let r = data.recordings.first(where: { $0.id == raw }) { chosen = .recording(r) }
        case "s:": if let s = data.schedules.first(where: { $0.id == raw }) { chosen = .schedule(s) }
        default: if let r = data.rules.first(where: { $0.id == raw }) { chosen = .rule(r) }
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
