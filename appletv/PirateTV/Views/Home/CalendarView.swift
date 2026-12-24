import SwiftUI

/// Calendar: new episodes coming up for the shows on your server, day by day
/// (Today, Tomorrow, Friday…). Pressing one opens its show.
struct CalendarView: View {
    @Environment(\.openItem) private var open
    @State private var entries: [Entry]?
    @State private var error: String?

    struct Entry: Codable, Hashable {
        var date: String
        var seriesId: String
        var series: String?
        var season: Int?
        var episode: Int?
        var title: String?
        var image: String?
        var poster: String?
    }

    var body: some View {
        ScrollView(.vertical) {
            VStack(alignment: .leading, spacing: 40) {
                VStack(alignment: .leading, spacing: 8) {
                    Text("Coming Up").font(Theme.display(52)).foregroundStyle(.white)
                    Text("New episodes for your shows over the next three weeks.").font(Theme.ui(23)).foregroundStyle(Theme.soft)
                }
                .padding(.horizontal, 80)
                if let entries {
                    if entries.isEmpty {
                        MessageView(icon: "calendar", title: "Nothing coming up", message: "None of your shows have new episodes in the next three weeks. Adding a TMDB key on the server page helps find more.")
                    } else {
                        ForEach(days(entries), id: \.0) { day, list in
                            VStack(alignment: .leading, spacing: 14) {
                                Text(label(day)).font(Theme.display(30)).foregroundStyle(.white).padding(.horizontal, 80)
                                ScrollView(.horizontal, showsIndicators: false) {
                                    LazyHStack(spacing: 30) {
                                        ForEach(list, id: \.self) { e in card(e) }
                                    }
                                    .padding(.horizontal, 80).padding(.vertical, 20)
                                }
                                .scrollClipDisabled()
                            }
                            .focusSection()
                        }
                    }
                } else if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Can't load the calendar", message: error) { Task { await load() } }
                } else {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 500)
                }
            }
            .padding(.vertical, 30)
        }
        .background(Theme.bg.ignoresSafeArea())
        .task { await load() }
    }

    private func load() async {
        do { entries = try await API.shared.get("/api/calendar"); error = nil }
        catch { self.error = error.localizedDescription }
    }

    private func days(_ list: [Entry]) -> [(String, [Entry])] {
        var order: [String] = []
        var by: [String: [Entry]] = [:]
        for e in list {
            if by[e.date] == nil { order.append(e.date) }
            by[e.date, default: []].append(e)
        }
        return order.map { ($0, by[$0] ?? []) }
    }

    private func label(_ day: String) -> String {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        guard let d = f.date(from: day) else { return day }
        let cal = Calendar.current
        if cal.isDateInToday(d) { return "Today" }
        if cal.isDateInTomorrow(d) { return "Tomorrow" }
        let out = DateFormatter()
        out.dateFormat = (cal.dateComponents([.day], from: cal.startOfDay(for: Date()), to: d).day ?? 0) < 7 ? "EEEE" : "EEEE, MMMM d"
        return out.string(from: d)
    }

    private func card(_ e: Entry) -> some View {
        Button {
            open(MediaItem(id: e.seriesId, source: "jellyfin", type: "series", title: e.series))
        } label: {
            ZStack(alignment: .bottomLeading) {
                RemoteImage(path: e.image ?? e.poster, width: 700, placeholder: e.series ?? "")
                    .frame(width: 420, height: 236).clipped()
                LinearGradient(colors: [.clear, .black.opacity(0.85)], startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: 4) {
                    Text(e.series ?? "").font(Theme.ui(24, .semibold)).foregroundStyle(.white).lineLimit(1)
                    Text(["S\(e.season ?? 0) E\(e.episode ?? 0)", e.title].compactMap { $0 }.filter { !$0.isEmpty }.joined(separator: " · "))
                        .font(Theme.ui(19)).foregroundStyle(.white.opacity(0.8)).lineLimit(1)
                }
                .padding(18)
            }
            .frame(width: 420, height: 236)
        }
        .buttonStyle(LiftCardStyle())
    }
}
