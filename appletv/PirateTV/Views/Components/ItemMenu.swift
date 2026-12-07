import SwiftUI

extension View {
    /// Long-press (hold the clickpad) menu for any tile.
    func itemMenu(_ item: MediaItem) -> some View { modifier(ItemMenu(item: item)) }
}

struct ItemMenu: ViewModifier {
    let item: MediaItem
    @EnvironmentObject var app: AppState
    @State private var showMenu = false

    // Hold the clickpad for a clean full-screen list of choices. (Apple's pop-up menu lifted the
    // tile out of its row, and the widening Netflix tiles jumbled the row behind it.)
    func body(content: Content) -> some View {
        content
            .onLongPressGesture(minimumDuration: 0.5) { showMenu = true }
            .confirmationDialog(menuTitle, isPresented: $showMenu, titleVisibility: .visible) {
            if item.isLive, let ch = item.channel {
                Button { app.play(item) } label: { Label("Watch Live", systemImage: "play.fill") }
                Button { run("Recording \(item.displayTitle)") { try await API.shared.recordNow(channelId: ch.id) } } label: { Label("Record", systemImage: "record.circle") }
                Button { run("Updated favorites") { try await API.shared.setFavoriteChannel(ch.id, true) } } label: { Label("Add to Favorites", systemImage: "star") }
                Button { run("Removed from favorites") { try await API.shared.setFavoriteChannel(ch.id, false) } } label: { Label("Remove from Favorites", systemImage: "star.slash") }
                Button(role: .destructive) { run("Channel hidden") { try await API.shared.setHiddenChannel(ch.id, true) } } label: { Label("Hide Channel", systemImage: "eye.slash") }
            } else if item.source == "recording" {
                Button { app.play(item) } label: { Label("Play", systemImage: "play.fill") }
                if item.recording == true {
                    Button { run("Stopping recording") { try await API.shared.send("/api/recordings/\(item.id)/stop") } } label: { Label("Stop Recording", systemImage: "stop.circle") }
                }
                Button(role: .destructive) { run("Recording deleted") { try await API.shared.send("/api/recordings/\(item.id)", method: "DELETE") } } label: { Label("Delete Recording", systemImage: "trash") }
            } else if item.source == "music" {
                if item.type == "track" {
                    Button { app.play(item) } label: { Label("Play", systemImage: "play.fill") }
                }
            } else if item.source == "jellyfin" || item.source == "addon" {
                if item.source == "jellyfin" && item.type != "series" && item.type != "album" {
                    Button { app.play(item) } label: { Label(item.progress ?? 0 > 0.01 ? "Resume" : "Play", systemImage: "play.fill") }
                }
                if item.source == "addon" && (item.type == "movie" || item.type == "series" || item.type == "episode") {
                    Button { run(nil) { let r = try await API.shared.download(item); app.show(r.note ?? "Sent to your server") } } label: { Label("Get It on Server", systemImage: "arrow.down.circle") }
                }
                if item.source == "jellyfin" {
                    let watched = item.played == true
                    Button { run(watched ? "Marked unwatched" : "Marked watched") { UserDefaults.standard.removeObject(forKey: "resume." + item.id); try await API.shared.send("/api/jf/played", ["id": AnyCodable(item.id), "played": AnyCodable(!watched)]) } } label: {
                        Label(watched ? "Mark Unwatched" : "Mark Watched", systemImage: watched ? "eye.slash" : "checkmark.circle")
                    }
                    let fav = item.favorite == true
                    Button { run(fav ? "Removed from My List" : "Added to My List") { try await API.shared.send("/api/jf/favorite", ["id": AnyCodable(item.id), "favorite": AnyCodable(!fav)]) } } label: {
                        Label(fav ? "Remove from My List" : "Add to My List", systemImage: fav ? "minus" : "plus")
                    }
                }
                Button(role: .destructive) { run("Hidden — undo it in Settings › Hidden") { try await API.shared.hide(item) } } label: { Label("Hide from PirateTV", systemImage: "eye.slash") }
            }
            Button("Cancel", role: .cancel) {}
        }
    }

    private var menuTitle: String {
        if item.type == "episode", let s = item.seriesTitle { return "\(s) · \(item.episodeLabel ?? "") \(item.displayTitle)" }
        return item.displayTitle
    }

    private func run(_ done: String?, _ work: @escaping () async throws -> Void) {
        Task { @MainActor in
            do {
                try await work()
                if let done { app.show(done) }
                app.homeVersion += 1
            } catch {
                app.show(error.localizedDescription)
            }
        }
    }
}
