import SwiftUI

struct Profile: Codable, Identifiable, Hashable {
    var id: String
    var name: String
    var color: String?
    var kids: Bool?
    var hasPin: Bool?

    var tint: Color { Profile.colors.first { $0.0 == (color ?? "teal") }?.1 ?? Theme.accent }
    static let colors: [(String, Color)] = [
        ("teal", Color(red: 0.5, green: 0.91, blue: 0.89)), ("purple", Color(red: 0.71, green: 0.61, blue: 1)),
        ("pink", Color(red: 1, green: 0.54, blue: 0.69)), ("orange", Color(red: 1, green: 0.6, blue: 0.36)),
        ("yellow", Color(red: 1, green: 0.84, blue: 0.42)), ("green", Color(red: 0.44, green: 0.89, blue: 0.66)),
    ]
}

/// "Who's watching?": a circle for each person. Each one has its own Continue Watching,
/// My List and history (and can have a PIN). Hold one to change or remove it.
struct ProfilesView: View {
    @EnvironmentObject var app: AppState
    var onDone: () -> Void
    @State private var profiles: [Profile] = []
    @State private var pinFor: Profile?
    @State private var entered = ""
    @State private var adding = false
    @State private var editing: Profile?
    @State private var settingPin: Profile?

    var body: some View {
        ZStack {
            Theme.bg.ignoresSafeArea()
            Circle().fill(Color(red: 0.12, green: 0.25, blue: 0.3)).frame(width: 1100, height: 900).blur(radius: 170).opacity(0.5).offset(y: -260)
            if let p = pinFor {
                PinPad(entered: $entered, title: p.name) { k in
                    if k == "⌫" { if !entered.isEmpty { entered.removeLast() }; return }
                    entered += k
                    if entered.count >= 4 { check(p) }
                }
                .onExitCommand { pinFor = nil; entered = "" }
            } else if let p = settingPin {
                VStack(spacing: 30) {
                    PinPad(entered: $entered, title: "PIN for \(p.name)") { k in
                        if k == "⌫" { if !entered.isEmpty { entered.removeLast() } } else if entered.count < 4 { entered += k }
                    }
                    Button("Save PIN") { savePin(p) }.buttonStyle(BannerButtonStyle(primary: true)).disabled(entered.count < 4)
                }
                .onExitCommand { settingPin = nil; entered = "" }
            } else {
                VStack(spacing: 70) {
                    Text("Who's watching?").font(Theme.display(64)).foregroundStyle(.white)
                    HStack(spacing: 56) {
                        ForEach(profiles) { p in
                            Button { pick(p) } label: { avatar(p) }
                                .buttonStyle(ProfileCircleStyle(tint: p.tint, current: p.id == API.profile))
                                .contextMenu {
                                    Button("Rename") { editing = p }
                                    Button(p.hasPin == true ? "Change PIN" : "Add a PIN") { settingPin = p; entered = "" }
                                    if p.hasPin == true { Button("Remove PIN") { Task { await update(p, ["clearPin": AnyCodable(true)]) } } }
                                    ForEach(Profile.colors, id: \.0) { c in Button("Color: \(c.0.capitalized)") { Task { await update(p, ["color": AnyCodable(c.0)]) } } }
                                    if p.id != "main" { Button("Delete Profile", role: .destructive) { Task { await delete(p) } } }
                                }
                        }
                        if profiles.count < 6 {
                            Button { adding = true } label: {
                                VStack(spacing: 18) {
                                    Image(systemName: "plus").font(.system(size: 60, weight: .semibold)).frame(width: 190, height: 190)
                                    Text("Add Profile").font(Theme.ui(24, .semibold))
                                }
                            }
                            .buttonStyle(ProfileCircleStyle(tint: Color.white.opacity(0.12), current: false))
                        }
                    }
                    Text("Hold a profile to rename it, give it a PIN, change its color or delete it.").font(Theme.ui(21)).foregroundStyle(Theme.dim)
                }
            }
        }
        .task { await load() }
        .sheet(isPresented: $adding) { NewProfileSheet { await load() } }
        .sheet(item: $editing) { p in RenameProfileSheet(profile: p) { await load() } }
    }

    private func avatar(_ p: Profile) -> some View {
        VStack(spacing: 18) {
            Text(String(p.name.prefix(1)).uppercased())
                .font(Theme.display(84))
                .frame(width: 190, height: 190)
            HStack(spacing: 8) {
                Text(p.name).font(Theme.ui(24, .semibold))
                if p.hasPin == true { Image(systemName: "lock.fill").font(.system(size: 16)) }
                if p.kids == true { Text("Kids").font(Theme.ui(15, .bold)).padding(.horizontal, 8).padding(.vertical, 2).background(Capsule().fill(Color.white.opacity(0.15))) }
            }
        }
    }

    private func load() async { profiles = (try? await API.shared.get("/api/profiles")) ?? [Profile(id: "main", name: "Me")] }

    private func pick(_ p: Profile) {
        if p.hasPin == true && p.id != API.profile { pinFor = p; entered = ""; return }
        use(p)
    }

    private func check(_ p: Profile) {
        Task {
            struct OK: Decodable { let ok: Bool }
            let r: OK? = try? await API.shared.post("/api/profiles/\(p.id)/check", ["pin": AnyCodable(entered)])
            entered = ""
            if r?.ok == true { pinFor = nil; use(p) } else { app.show("Wrong PIN") }
        }
    }

    private func use(_ p: Profile) {
        UserDefaults.standard.set(p.id, forKey: "profileId")
        UserDefaults.standard.set(p.kids == true, forKey: "profileKids")
        app.profileName = p.name
        UserDefaults.standard.set(p.name, forKey: "profileName")
        app.kids = p.kids == true
        app.homeVersion += 1
        onDone()
    }

    private func savePin(_ p: Profile) {
        Task { await update(p, ["pin": AnyCodable(entered)]); settingPin = nil; entered = ""; app.show("PIN saved") }
    }

    private func update(_ p: Profile, _ body: [String: AnyCodable]) async {
        try? await API.shared.send("/api/profiles/\(p.id)", body)
        await load()
    }

    private func delete(_ p: Profile) async {
        try? await API.shared.send("/api/profiles/\(p.id)", method: "DELETE")
        if API.profile == p.id { UserDefaults.standard.set("main", forKey: "profileId"); UserDefaults.standard.set(false, forKey: "profileKids"); app.kids = false }
        app.show("Deleted \(p.name)")
        await load()
    }
}

/// A profile's circle: its color, lifting when you're on it.
struct ProfileCircleStyle: ButtonStyle {
    let tint: Color
    let current: Bool
    func makeBody(configuration: Configuration) -> some View { Face(configuration: configuration, tint: tint, current: current) }
    private struct Face: View {
        let configuration: ButtonStyleConfiguration
        let tint: Color
        let current: Bool
        @Environment(\.isFocused) private var focused
        var body: some View {
            configuration.label
                .foregroundStyle(.white)
                .background(alignment: .top) {
                    Circle().fill(tint.opacity(focused ? 0.95 : 0.55)).frame(width: 190, height: 190)
                        .overlay(Circle().strokeBorder(Color.white, lineWidth: focused ? 6 : (current ? 3 : 0)))
                }
                .scaleEffect(focused ? 1.1 : 1)
                .shadow(color: .black.opacity(focused ? 0.5 : 0), radius: 24, y: 12)
                .animation(.easeOut(duration: 0.18), value: focused)
        }
    }
}

/// Add a profile: a name, a color and whether it's for kids.
struct NewProfileSheet: View {
    var done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject var app: AppState
    @State private var name = ""
    @State private var color = "purple"
    @State private var kids = false
    @State private var saving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("New profile").font(Theme.display(48)).foregroundStyle(.white)
            TextField("Name", text: $name).font(Theme.ui(26)).frame(width: 700)
            HStack(spacing: 16) {
                ForEach(Profile.colors, id: \.0) { c in
                    Button { color = c.0 } label: { Circle().fill(c.1).frame(width: 56, height: 56).overlay(Circle().strokeBorder(.white, lineWidth: color == c.0 ? 4 : 0)) }
                        .buttonStyle(RoundIconStyle(selected: false))
                }
            }
            Button { kids.toggle() } label: { RowLabel(title: "Kids Profile", value: kids ? "On — only family titles, no Live TV or locked page" : "Off", chevron: false) }
                .buttonStyle(SettingsRowStyle()).frame(width: 1000)
            Button(saving ? "Creating…" : "Create Profile") {
                saving = true
                Task {
                    do {
                        _ = try await API.shared.post("/api/profiles", ["name": AnyCodable(name), "color": AnyCodable(color), "kids": AnyCodable(kids)], as: [String: String].self)
                        await done(); dismiss()
                    } catch { app.show(error.localizedDescription); saving = false }
                }
            }
            .buttonStyle(BannerButtonStyle(primary: true))
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || saving)
        }
        .padding(80)
    }
}

struct RenameProfileSheet: View {
    let profile: Profile
    var done: () async -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 28) {
            Text("Rename \(profile.name)").font(Theme.display(44)).foregroundStyle(.white)
            TextField("Name", text: $name).font(Theme.ui(26)).frame(width: 700)
            Button("Save") {
                Task {
                    try? await API.shared.send("/api/profiles/\(profile.id)", ["name": AnyCodable(name)])
                    if API.profile == profile.id { UserDefaults.standard.set(name, forKey: "profileName") }
                    await done(); dismiss()
                }
            }
            .buttonStyle(BannerButtonStyle(primary: true))
            .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty)
        }
        .padding(80)
        .onAppear { name = profile.name }
    }
}
