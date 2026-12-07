import SwiftUI

/// An actor's page: their photo and bio, then everything they're in from your library.
struct PersonView: View {
    let route: PersonRoute
    @Environment(\.openItem) private var open
    @State private var person: PersonDetail?
    @State private var error: String?
    @State private var showBio = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 50) {
                header
                if let error {
                    MessageView(icon: "exclamationmark.triangle", title: "Can't load \(route.name)", message: error) { Task { await load() } }
                } else if let person {
                    if person.items.isEmpty {
                        Text("Nothing with \(person.name) is in your library yet.")
                            .foregroundStyle(Theme.dim)
                    } else {
                        Text("In Your Library").font(Theme.rowTitle)
                        LazyVGrid(columns: Array(repeating: GridItem(.fixed(CardStyle.poster.size.width), spacing: 44), count: 6),
                                  alignment: .leading, spacing: 50) {
                            ForEach(person.items) { item in
                                MediaCard(item: item, style: .poster) { open(item) }
                                    .itemMenu(item)
                            }
                        }
                        .focusSection()
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity)
                }
            }
            .padding(.horizontal, 80).padding(.top, 40).padding(.bottom, 60)
        }
        .ignoresSafeArea(edges: .horizontal)
        .task { await load() }
        .sheet(isPresented: $showBio) {
            ScrollView {
                Text(person?.overview ?? "").font(.body).padding(60)
            }
        }
    }

    private var header: some View {
        HStack(alignment: .top, spacing: 50) {
            RemoteImage(path: person?.photo, width: 500, placeholder: String(route.name.prefix(1)))
                .frame(width: 280, height: 280).clipShape(Circle())
            VStack(alignment: .leading, spacing: 16) {
                Text(person?.name ?? route.name).font(.largeTitle.bold())
                if let line = bornLine { Text(line).foregroundStyle(Theme.dim) }
                if let bio = person?.overview, !bio.isEmpty {
                    // The bio can be long, so show a few lines and open the rest on click.
                    Button { showBio = true } label: {
                        Text(bio).font(Theme.body).foregroundStyle(Theme.soft).lineSpacing(3).lineLimit(5).multilineTextAlignment(.leading)
                            .frame(maxWidth: 1100, alignment: .leading)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .focusSection()
    }

    private var bornLine: String? {
        guard let person else { return nil }
        var parts: [String] = []
        if let b = person.born, let date = ISO8601DateFormatter.flexible(b) {
            let f = DateFormatter(); f.dateStyle = .long
            parts.append("Born \(f.string(from: date))")
        }
        if let place = person.birthplace, !place.isEmpty { parts.append(place) }
        return parts.isEmpty ? nil : parts.joined(separator: " · ")
    }

    private func load() async {
        error = nil
        do { person = try await API.shared.get("/api/person/\(API.esc(route.id))") }
        catch { self.error = error.localizedDescription }
    }
}

extension ISO8601DateFormatter {
    /// Reads dates like "1974-11-11T00:00:00.0000000Z" with or without fractions of a second.
    static func flexible(_ s: String) -> Date? {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = f.date(from: s) { return d }
        f.formatOptions = [.withInternetDateTime]
        if let d = f.date(from: s) { return d }
        return ISO8601DateFormatter.dateOnly(String(s.prefix(10)))
    }
    private static func dateOnly(_ s: String) -> Date? {
        let f = ISO8601DateFormatter(); f.formatOptions = [.withFullDate]
        return f.date(from: s)
    }
}
