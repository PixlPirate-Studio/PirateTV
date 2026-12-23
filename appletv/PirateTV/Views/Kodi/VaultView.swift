import SwiftUI
import CryptoKit

/// The locked page (Cumination and any other Kodi add-ons). Locked with a 4–8 digit PIN or a
/// combo of remote presses (like ↑ ↓ ↑ ↑). Nothing on it shows until the right code goes in;
/// a wrong code, or nothing at all for a few seconds, goes back to Home.
enum VaultLock {
    static var kind: String { UserDefaults.standard.string(forKey: "vault.kind") ?? "none" }   // none | pin | combo
    static var length: Int { UserDefaults.standard.integer(forKey: "vault.length") }

    static func hash(_ kind: String, _ code: String) -> String {
        let d = SHA256.hash(data: Data("piratetv-vault|\(kind)|\(code)".utf8))
        return d.map { String(format: "%02x", $0) }.joined()
    }
    static func matches(_ code: String) -> Bool {
        hash(kind, code) == (UserDefaults.standard.string(forKey: "vault.hash") ?? "")
    }
    static func set(kind: String, code: String) {
        UserDefaults.standard.set(kind, forKey: "vault.kind")
        UserDefaults.standard.set(code.count, forKey: "vault.length")
        UserDefaults.standard.set(hash(kind, code), forKey: "vault.hash")
    }
    static func clear() {
        for k in ["vault.kind", "vault.length", "vault.hash"] { UserDefaults.standard.removeObject(forKey: k) }
    }
}

struct VaultView: View {
    var onLeave: () -> Void
    @State private var unlocked = VaultLock.kind == "none"

    var body: some View {
        if unlocked {
            VaultContent()
        } else {
            LockGate(onUnlock: { unlocked = true }, onFail: onLeave)
        }
    }
}

/// What's behind the lock: your Kodi add-ons (straight into Cumination if it's the only one).
struct VaultContent: View {
    @State private var addons: [KodiAddon]?

    var body: some View {
        BrowseStack {
            Group {
                if let addons {
                    if addons.count == 1, let a = addons.first {
                        KodiView(route: KodiRoute(addon: a.id, url: "plugin://\(a.id)/", title: a.name, fanart: a.fanart))
                    } else if addons.isEmpty {
                        MessageView(icon: "puzzlepiece.extension", title: "No Kodi add-ons yet", message: "Install Cumination on the server page › Add-ons › Kodi add-ons.")
                    } else {
                        ScrollView { KodiAddonsRow().padding(.top, 60) }
                    }
                } else {
                    ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
            .backGoesToTabs()
        }
        .task { addons = (try? await API.shared.get("/api/kodi/addons", as: KodiAddonList.self).installed) ?? [] }
    }
}

/// Asks for the PIN or the combo. Shows only a lock — never what's behind it.
struct LockGate: View {
    var kind = VaultLock.kind
    var onUnlock: () -> Void
    var onFail: () -> Void
    @State private var entered = ""
    @State private var lastPress = Date()

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            // Tide: a soft purple glow behind the lock.
            Circle().fill(Color(red: 0.23, green: 0.12, blue: 0.37)).frame(width: 1000, height: 900).blur(radius: 160).opacity(0.6).offset(y: 140)
            if kind == "pin" {
                PinPad(entered: $entered, title: "Locked") { add($0) }
            } else {
                ComboCatcher { add($0) } onSelect: { onFail() }
            }
        }
        .onExitCommand { onFail() }
        // Nothing (more) entered for a while: back to Home.
        .task {
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 500_000_000)
                let limit: Double = kind == "pin" ? 30 : (entered.isEmpty ? 8 : 4)
                if Date().timeIntervalSince(lastPress) > limit { onFail(); return }
            }
        }
    }

    private func add(_ c: String) {
        lastPress = Date()
        if c == "⌫" { if !entered.isEmpty { entered.removeLast() }; return }
        entered += c
        if entered.count >= VaultLock.length {
            if VaultLock.matches(entered) { onUnlock() } else { onFail() }
        }
    }
}

/// A number pad for the remote: 1–9, 0 and delete. Dots show how many digits you've typed.
struct PinPad: View {
    @Binding var entered: String
    var title: String
    var press: (String) -> Void
    private let keys = ["1", "2", "3", "4", "5", "6", "7", "8", "9", "", "0", "⌫"]

    var body: some View {
        VStack(spacing: 34) {
            Image(systemName: "lock").font(.system(size: 40, weight: .semibold)).foregroundStyle(.white)
                .frame(width: 110, height: 110)
                .background(Circle().fill(Color.white.opacity(0.08)))
                .overlay(Circle().strokeBorder(Color.white.opacity(0.12), lineWidth: 1))
            Text(title).font(Theme.display(52))
            HStack(spacing: 18) {
                ForEach(0..<max(entered.count, 1), id: \.self) { i in
                    Circle().fill(i < entered.count ? Color.white : Color.clear)
                        .overlay(Circle().strokeBorder(Color.white.opacity(0.5), lineWidth: 2))
                        .frame(width: 22, height: 22)
                }
            }
            .frame(height: 24)
            LazyVGrid(columns: Array(repeating: GridItem(.fixed(150), spacing: 22), count: 3), spacing: 22) {
                ForEach(Array(keys.enumerated()), id: \.offset) { _, k in
                    if k.isEmpty { Color.clear.frame(width: 150, height: 100) } else {
                        Button { press(k) } label: {
                            Group { if k == "⌫" { Image(systemName: "delete.left") } else { Text(k) } }
                                .font(Theme.display(38)).frame(width: 150, height: 100)
                        }
                        .buttonStyle(PinKeyStyle())
                    }
                }
            }
        }
    }
}

struct PinKeyStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { Key(configuration: configuration) }
    private struct Key: View {
        let configuration: ButtonStyleConfiguration
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(focused ? Theme.bg : Theme.text)
                .background(RoundedRectangle(cornerRadius: 28, style: .continuous).fill(focused ? Theme.accent : Color.white.opacity(0.07)))
                .scaleEffect(focused ? 1.08 : 1)
                .animation(.easeOut(duration: 0.12), value: focused)
        }
    }
}

/// Catches remote presses (↑ ↓ ← →) without showing anything but a lock.
struct ComboCatcher: View {
    var showPresses = false
    var presses = ""
    var onPress: (String) -> Void
    var onSelect: () -> Void
    @FocusState private var focused: Bool

    var body: some View {
        Button(action: onSelect) {
            VStack(spacing: 30) {
                Image(systemName: "lock").font(.system(size: 40, weight: .semibold)).foregroundStyle(.white)
                    .frame(width: 110, height: 110)
                    .background(Circle().fill(Color.white.opacity(0.08)))
                if showPresses {
                    Text(presses.isEmpty ? "Press ↑ ↓ ← → on the remote" : presses.map(String.init).joined(separator: " "))
                        .font(Theme.ui(44, .bold)).foregroundStyle(presses.isEmpty ? Theme.dim : Theme.text)
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
            .contentShape(Rectangle())
        }
        .buttonStyle(PlainCatchStyle())
        .focused($focused)
        .onAppear { DispatchQueue.main.async { focused = true } }
        .onMoveCommand { dir in
            switch dir {
            case .up: onPress("↑")
            case .down: onPress("↓")
            case .left: onPress("←")
            case .right: onPress("→")
            @unknown default: break
            }
        }
    }
}

struct PlainCatchStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View { configuration.label }
}

// MARK: - Settings › Locked Page

struct VaultSettingsView: View {
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppState
    @State private var allowed = VaultLock.kind == "none"
    @State private var mode: String?            // "pin" or "combo" while setting a new one
    @State private var entered = ""

    var body: some View {
        Group {
            if !allowed {
                // Changing the lock needs the current code first.
                LockGate(onUnlock: { allowed = true }, onFail: { dismiss() })
            } else if mode == "pin" {
                VStack(spacing: 30) {
                    PinPad(entered: $entered, title: "New PIN (4–8 digits)") { k in
                        if k == "⌫" { if !entered.isEmpty { entered.removeLast() } } else if entered.count < 8 { entered += k }
                    }
                    Button("Save PIN") { save("pin") }.disabled(entered.count < 4)
                }
            } else if mode == "combo" {
                VStack(spacing: 20) {
                    ComboCatcher(showPresses: true, presses: entered, onPress: { if entered.count < 10 { entered += $0 } }, onSelect: { save("combo") })
                    Text("Press the clickpad to save (at least 3 presses). Back to cancel.").font(.callout).foregroundStyle(Theme.dim).padding(.bottom, 60)
                }
                .onExitCommand { mode = nil; entered = "" }
            } else {
                SettingsPage(title: "Locked Page", info: .init(icon: "lock.fill", color: Color(red: 0.42, green: 0.22, blue: 0.78), title: "Locked Page",
                                                              detail: "The lock button at the top right opens your Kodi add-ons (Cumination). Lock it with a PIN or a combo of remote presses. A wrong code, or none, goes back to Home.")) {
                    Button { mode = "pin"; entered = "" } label: { RowLabel(title: VaultLock.kind == "pin" ? "Change PIN" : "Use a PIN", chevron: false) }
                        .buttonStyle(SettingsRowStyle())
                    Button { mode = "combo"; entered = "" } label: { RowLabel(title: VaultLock.kind == "combo" ? "Change Combo" : "Use a Combo (like ↑ ↓ ↑ ↑)", chevron: false) }
                        .buttonStyle(SettingsRowStyle())
                    if VaultLock.kind != "none" {
                        Button { VaultLock.clear(); app.show("Lock removed — the page opens without a code") } label: { RowLabel(title: "Turn Off Lock", chevron: false) }
                            .buttonStyle(SettingsRowStyle(destructive: true))
                    }
                }
            }
        }
    }

    private func save(_ kind: String) {
        guard entered.count >= (kind == "pin" ? 4 : 3) else { app.show(kind == "pin" ? "Use 4 to 8 digits" : "Use at least 3 presses"); return }
        VaultLock.set(kind: kind, code: entered)
        app.show(kind == "pin" ? "PIN saved" : "Combo saved")
        mode = nil
        entered = ""
    }
}
