import SwiftUI

struct DVRView: View {
    @EnvironmentObject var app: AppState
    @State private var data: DVRResponse?
    @State private var error: String?
    @State private var tab = "Recorded"

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 30) {
                HStack(spacing: 18) {
                    Text("DVR").font(.system(size: 64, weight: .heavy)).padding(.trailing, 30)
                    ForEach(["Recorded", "Coming Up", "Series"], id: \.self) { t in
                        Button(t) { tab = t }.buttonStyle(.bordered).tint(tab == t ? Theme.accent : nil)
                    }
                }
                .focusSection()

                if let data {
                    switch tab {
                    case "Recorded": recordings(data.recordings)
                    case "Coming Up": schedules(data.schedules)
                    default: rules(data.rules)
                    }
                } else if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Can't load the DVR", message: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 500)
                }
            }
            .padding(.horizontal, 80).padding(.vertical, 50)
        }
        .background(Theme.bg.ignoresSafeArea())
        .task { await load() }
    }

    func load() async {
        do { data = try await API.shared.get("/api/dvr"); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func recordings(_ list: [Recording]) -> some View {
        let shown = list.filter { $0.status == "done" || $0.status == "recording" || $0.status == "failed" }
        return LazyVGrid(columns: Array(repeating: GridItem(.fixed(400), spacing: 40), count: 4), alignment: .leading, spacing: 50) {
            ForEach(shown) { r in
                let item = MediaItem(id: r.id, source: "recording", type: "recording", title: r.title, overview: r.channelName, recording: r.status == "recording", watched: r.watched)
                VStack(alignment: .leading, spacing: 8) {
                    Button {
                        if r.status != "failed" { app.play(item) }
                    } label: {
                        ZStack(alignment: .topLeading) {
                            Theme.card
                            VStack(alignment: .leading, spacing: 6) {
                                Spacer()
                                Text(r.title).font(.headline).lineLimit(2)
                                Text(r.channelName ?? "").font(.caption).foregroundStyle(Theme.dim)
                            }
                            .padding(18)
                            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .bottomLeading)
                            badge(r).padding(14)
                        }
                        .frame(width: 400, height: 225)
                    }
                    .buttonStyle(.card)
                    .itemMenu(item)
                    Text(Date(timeIntervalSince1970: r.start / 1000).formatted(date: .abbreviated, time: .shortened) + (r.size.map { String(format: " · %.1f GB", $0 / 1e9) } ?? ""))
                        .font(.caption2).foregroundStyle(Theme.dim)
                    if let e = r.error, r.status == "failed" { Text(e).font(.caption2).foregroundStyle(Theme.live).lineLimit(2).frame(width: 400, alignment: .leading) }
                }
            }
        }
        .overlay { if shown.isEmpty { MessageView(icon: "record.circle", title: "No recordings yet", message: "In Live TV, hold the clickpad on any show and choose Record.") } }
    }

    @ViewBuilder private func badge(_ r: Recording) -> some View {
        switch r.status {
        case "recording": Text("● REC").font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3).background(Theme.live, in: RoundedRectangle(cornerRadius: 5))
        case "failed": Text("FAILED").font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3).background(.gray, in: RoundedRectangle(cornerRadius: 5))
        default: if r.watched != true { Text("NEW").font(.caption2.weight(.heavy)).padding(.horizontal, 8).padding(.vertical, 3).background(Theme.accent, in: RoundedRectangle(cornerRadius: 5)) }
        }
    }

    private func schedules(_ list: [Schedule]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if list.isEmpty { Text("Nothing scheduled. Pick a future show in the guide to record it.").foregroundStyle(Theme.dim) }
            ForEach(list) { s in
                Button {} label: {
                    HStack(spacing: 24) {
                        if s.status == "recording" { Text("● REC").font(.caption.weight(.heavy)).foregroundStyle(Theme.live) }
                        VStack(alignment: .leading, spacing: 4) {
                            Text(s.title).font(.headline)
                            Text("\(s.channelName ?? "") · \(Date(timeIntervalSince1970: s.start / 1000).formatted(date: .abbreviated, time: .shortened)) – \(Date(timeIntervalSince1970: s.end / 1000).formatted(date: .omitted, time: .shortened))\(s.ruleId != nil ? " · series" : "")")
                                .font(.caption).foregroundStyle(Theme.dim)
                        }
                        Spacer()
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        Task { try? await API.shared.send("/api/dvr/schedule/\(s.id)", method: "DELETE"); await load() }
                    } label: { Label("Cancel Recording", systemImage: "xmark.circle") }
                }
            }
        }
    }

    private func rules(_ list: [RecordRule]) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            if list.isEmpty { Text("No series recordings. In the guide, hold on a show and choose Record Every Episode.").foregroundStyle(Theme.dim) }
            ForEach(list) { r in
                Button {} label: {
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(r.title ?? r.channelName ?? "Recording").font(.headline)
                            Text((r.kind == "series" ? "Every airing" : "Every day at \(r.startTime ?? "")") + " · \(r.channelName ?? "Any channel")" + ((r.keep ?? 0) > 0 ? " · keeps newest \(r.keep!)" : ""))
                                .font(.caption).foregroundStyle(Theme.dim)
                        }
                        Spacer()
                    }
                }
                .contextMenu {
                    Button(role: .destructive) {
                        Task { try? await API.shared.send("/api/dvr/rules/\(r.id)", method: "DELETE"); await load() }
                    } label: { Label("Stop Recording This Series", systemImage: "xmark.circle") }
                }
            }
        }
    }
}
