import SwiftUI

struct SearchView: View {
    @Environment(\.openItem) private var open
    @State private var query = ""
    @State private var results: SearchResponse?
    @State private var searching = false
    @State private var searchedFor = "" // coming back from a result keeps the same results

    var body: some View {
        ScrollView(.vertical) {
            LazyVStack(alignment: .leading, spacing: 30) {
                if let r = results {
                    if !r.channels.isEmpty { ItemRow(title: "Live Channels", items: r.channels, style: .live) { open($0) } }
                    if !r.library.isEmpty { ItemRow(title: "Your Library", items: r.library, style: .poster) { open($0) } }
                    // One row per add-on, under its name (e.g. Cinemeta, then TMDB…).
                    if let groups = r.addonGroups {
                        ForEach(groups) { g in
                            ItemRow(title: g.name, subtitle: "Add-on", items: g.items, style: .poster) { open($0) }
                        }
                    } else if !r.addons.isEmpty {
                        ItemRow(title: "From Add-ons", items: r.addons, style: .poster) { open($0) }
                    }
                    if r.channels.isEmpty && r.library.isEmpty && r.addons.isEmpty {
                        MessageView(icon: "magnifyingglass", title: "Nothing found", message: "Try another name.")
                    }
                } else if searching {
                    ProgressView().frame(maxWidth: .infinity, minHeight: 400)
                }
            }
            .padding(.vertical, 30)
        }
        .searchable(text: $query, prompt: "Movies, shows, channels, music")
        .task(id: query) {
            let q = query.trimmingCharacters(in: .whitespaces)
            guard q.count >= 2 else { results = nil; return }
            if q == searchedFor && results != nil { return }
            try? await Task.sleep(nanoseconds: 450_000_000) // wait until you stop typing
            if Task.isCancelled { return }
            searching = true
            if let r: SearchResponse = try? await API.shared.get("/api/search?q=\(q.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? q)") {
                results = r
                searchedFor = q
            }
            searching = false
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}
