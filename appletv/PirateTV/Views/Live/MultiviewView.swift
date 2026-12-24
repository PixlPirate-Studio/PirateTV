import SwiftUI
import AVKit

/// Multiview: up to four live channels on screen at once. The one you're on plays its sound;
/// press it to watch it full screen. Hold it (or press Play/Pause) to swap or remove it.
struct MultiviewView: View {
    let all: [Channel]
    @State var picked: [Channel]
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    @StateObject private var p0 = PreviewController()
    @StateObject private var p1 = PreviewController()
    @StateObject private var p2 = PreviewController()
    @StateObject private var p3 = PreviewController()
    @FocusState private var focus: Int?
    @State private var choosingFor: Int?        // slot being filled or swapped
    @State private var menuFor: Int?

    private var players: [PreviewController] { [p0, p1, p2, p3] }

    var body: some View {
        ZStack {
            Color.black.ignoresSafeArea()
            grid
        }
        .onAppear { for (i, c) in picked.enumerated() { start(i, c) } }
        .onDisappear { players.forEach { $0.stop() } }
        .onChange(of: focus) { _, f in sound(on: f) }
        .onExitCommand { dismiss() }
        .onPlayPauseCommand { if let f = focus, f < picked.count { menuFor = f } }
        .confirmationDialog(menuFor.flatMap { picked[safe: $0]?.name } ?? "", isPresented: Binding(get: { menuFor != nil }, set: { if !$0 { menuFor = nil } }), titleVisibility: .visible) {
            if let i = menuFor {
                Button("Watch Full Screen") { watch(i) }
                Button("Change Channel") { choosingFor = i }
                Button("Remove", role: .destructive) { remove(i) }
            }
            Button("Cancel", role: .cancel) {}
        }
        .sheet(isPresented: Binding(get: { choosingFor != nil }, set: { if !$0 { choosingFor = nil } })) {
            ChannelChooser(channels: all.filter { c in !picked.contains(where: { $0.id == c.id }) }) { ch in
                if let slot = choosingFor { put(ch, at: slot) }
                choosingFor = nil
            }
        }
    }

    // 1 channel: whole screen. 2: side by side. 3–4: two by two (an empty slot adds one).
    @ViewBuilder private var grid: some View {
        let slots = min(4, picked.count < 4 ? picked.count + 1 : 4)
        let cols = slots <= 2 ? slots : 2
        let rows = slots <= 2 ? 1 : 2
        let gap: CGFloat = 16
        GeometryReader { g in
            let w = (g.size.width - gap * CGFloat(cols - 1)) / CGFloat(cols)
            let h = slots <= 2 ? min(w * 9 / 16, g.size.height) : (g.size.height - gap) / 2
            VStack(spacing: gap) {
                ForEach(0..<rows, id: \.self) { r in
                    HStack(spacing: gap) {
                        ForEach(0..<cols, id: \.self) { c in
                            let i = r * cols + c
                            if i < slots { tile(i).frame(width: w, height: h) }
                        }
                    }
                }
            }
            .frame(width: g.size.width, height: g.size.height)
        }
        .padding(24)
        .ignoresSafeArea()
    }

    @ViewBuilder private func tile(_ i: Int) -> some View {
        if let ch = picked[safe: i] {
            let pc = players[i]
            Button { watch(i) } label: {
                ZStack(alignment: .topLeading) {
                    Color.white.opacity(0.05)
                    RemoteImage(path: ch.logo, width: 400, contentMode: .fit, placeholder: ch.name).padding(80).opacity(0.4)
                    TilePlayer(controller: pc)
                    HStack(spacing: 10) {
                        Text(ch.name).font(Theme.ui(20, .semibold)).lineLimit(1)
                        if focus == i { Image(systemName: "speaker.wave.2.fill").font(.system(size: 18)) }
                    }
                    .foregroundStyle(.white)
                    .padding(.horizontal, 14).padding(.vertical, 7)
                    .background(Capsule().fill(.black.opacity(0.55)))
                    .padding(16)
                }
            }
            .buttonStyle(MultiTileStyle())
            .focused($focus, equals: i)
            .contextMenu {
                Button("Watch Full Screen") { watch(i) }
                Button("Change Channel") { choosingFor = i }
                Button("Remove", role: .destructive) { remove(i) }
            }
        } else {
            Button { choosingFor = i } label: {
                VStack(spacing: 14) {
                    Image(systemName: "plus").font(.system(size: 54, weight: .semibold))
                    Text("Add a Channel").font(Theme.ui(24, .semibold))
                }
                .foregroundStyle(Theme.soft)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
                .background(Color.white.opacity(0.04))
            }
            .buttonStyle(MultiTileStyle())
            .focused($focus, equals: i)
        }
    }

    private func start(_ i: Int, _ ch: Channel) {
        players[i].load(for: ch.asItem, allowTrailers: false, delay: 0.2 + Double(i) * 0.4)
    }

    private func sound(on f: Int?) {
        for (i, p) in players.enumerated() { p.player?.isMuted = (i != f) }
    }

    private func put(_ ch: Channel, at slot: Int) {
        if slot < picked.count { players[slot].stop(); picked[slot] = ch } else { picked.append(ch) }
        start(min(slot, picked.count - 1), ch)
        DispatchQueue.main.asyncAfter(deadline: .now() + 2) { sound(on: focus) }
    }

    private func remove(_ i: Int) {
        guard i < picked.count else { return }
        players.forEach { $0.stop() }
        picked.remove(at: i)
        if picked.isEmpty { dismiss(); return }
        for (j, c) in picked.enumerated() { start(j, c) }
    }

    private func watch(_ i: Int) {
        guard let ch = picked[safe: i] else { return }
        players.forEach { $0.stop() }
        dismiss()
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { app.play(ch.asItem) }
    }
}

/// One tile's video (keeps playing while the tile is on screen).
private struct TilePlayer: View {
    @ObservedObject var controller: PreviewController
    var body: some View {
        if let p = controller.player, controller.isPlaying { PreviewPlayer(player: p) }
    }
}

/// A tile: rounded, with a white outline on the one you're on (whose sound you hear).
struct MultiTileStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .clipShape(RoundedRectangle(cornerRadius: 22, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 22, style: .continuous).strokeBorder(Color.white.opacity(focused ? 1 : 0), lineWidth: 5))
                .scaleEffect(focused ? 1.02 : 1)
                .animation(.easeOut(duration: 0.15), value: focused)
        }
    }
}

/// Pick a channel to add (favorites first).
struct ChannelChooser: View {
    let channels: [Channel]
    var pick: (Channel) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let list = channels.filter(\.favorite) + channels.filter { !$0.favorite }
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                Text("Add a channel").font(Theme.display(44)).foregroundStyle(.white)
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(380), spacing: 24), count: 4), spacing: 24) {
                    ForEach(list) { ch in
                        Button { pick(ch); dismiss() } label: {
                            HStack(spacing: 14) {
                                RemoteImage(path: ch.logo, width: 200, contentMode: .fit, placeholder: String(ch.name.prefix(3)))
                                    .padding(4).frame(width: 70, height: 48)
                                    .background(Color.white.opacity(0.07)).clipShape(RoundedRectangle(cornerRadius: 10))
                                VStack(alignment: .leading, spacing: 2) {
                                    Text(ch.num).font(Theme.ui(16)).opacity(0.6)
                                    Text(ch.name).font(Theme.ui(20, .semibold)).lineLimit(1)
                                }
                                Spacer(minLength: 0)
                                if ch.favorite { Image(systemName: "star.fill").foregroundStyle(.yellow) }
                            }
                            .padding(.horizontal, 14).frame(width: 380, height: 80)
                        }
                        .buttonStyle(SettingsRowStyle())
                    }
                }
            }
            .padding(60)
        }
        .background(Theme.bg.ignoresSafeArea())
    }
}
