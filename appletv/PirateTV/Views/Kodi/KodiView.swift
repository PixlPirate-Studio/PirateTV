import SwiftUI

/// One page of a Kodi add-on (like Cumination): the same menus as in Kodi, as a grid of tiles.
/// Folders open the next page; videos play in PirateTV's player. When the add-on asks something
/// (pick a quality, type a search), the app asks you and runs that step again with your answer.
struct KodiView: View {
    @EnvironmentObject var app: AppState
    @Environment(\.dismiss) private var dismiss
    let route: KodiRoute
    @State private var items: [KodiItem]?
    @State private var error: String?
    @State private var busy: KodiItem?          // the tile we're working on (shows a spinner)
    @State private var pending: Pending?        // a question the add-on asked
    @State private var typed = ""
    @State private var askText = false
    @State private var next: KodiRoute?
    // Hiding things you never use (sites, categories…)
    @State private var showHidden = false
    @State private var hiddenCount = 0
    @State private var picking = false
    @State private var picked: Set<String> = []
    /// The tile you're on (so Play/Pause can open its menu, and the menu can say its name).
    @FocusState private var focusedURL: String?
    @State private var menuFor: KodiItem?

    struct Pending { var item: KodiItem?; var url: String; var answers: [AnyCodable]; var ask: KodiAsk }

    private let columns = Array(repeating: GridItem(.fixed(330), spacing: 40), count: 5)

    var body: some View {
        ZStack {
            if let f = route.fanart {
                RemoteImage(path: f, width: 1920, contentMode: .fill).ignoresSafeArea().opacity(0.18).blur(radius: 30)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 30) {
                    Text(route.title).font(.system(size: 52, weight: .bold)).lineLimit(1).padding(.horizontal, 80).padding(.top, 50)
                    if let items, !items.isEmpty || hiddenCount > 0 { toolbar(items) }
                    if let items {
                        if items.isEmpty {
                            MessageView(icon: "tray", title: "Nothing here", message: error ?? "This page is empty. The website may be down, or the add-on may need an update (Update on the server's Add-ons page).") { Task { await load() } }
                        } else {
                            LazyVGrid(columns: columns, alignment: .leading, spacing: 50) {
                                ForEach(items) { it in
                                    Button { picking ? togglePick(it) : open(it) } label: {
                                        KodiTile(item: it, busy: busy == it)
                                            .opacity(it.hidden == true ? 0.45 : 1)
                                            .overlay(alignment: .topTrailing) {
                                                if picking {
                                                    Image(systemName: picked.contains(it.url) ? "checkmark.circle.fill" : "circle")
                                                        .font(.system(size: 40)).foregroundStyle(picked.contains(it.url) ? Theme.accent : .white)
                                                        .shadow(radius: 6).padding(12)
                                                } else if it.hidden == true {
                                                    Image(systemName: "eye.slash.fill").font(.system(size: 30)).padding(12).shadow(radius: 6)
                                                } else if it.favorite == true {
                                                    Image(systemName: "heart.fill").font(.system(size: 30)).foregroundStyle(.pink).padding(12).shadow(radius: 6)
                                                }
                                            }
                                    }
                                    .buttonStyle(LiftCardStyle(corner: 16))
                                    .focused($focusedURL, equals: it.url)
                                    // Holding the clickpad: the menu names the site, so you can see it's the right one.
                                    .contextMenu { if !picking { menuButtons(it) } }
                                }
                            }
                            .padding(.horizontal, 80)
                            .padding(.bottom, 80)
                        }
                    } else if let error {
                        MessageView(icon: "exclamationmark.triangle", title: "Couldn't open this", message: error) { Task { await load() } }
                    } else {
                        ProgressView().frame(maxWidth: .infinity).padding(.top, 200)
                    }
                }
            }
        }
        .background(Theme.bg.ignoresSafeArea())
        .task { if items == nil { await load() } }
        // Like a details page: the top bar steps aside, so focus can't jump up to it while a site
        // loads (and Back always goes back a page instead of asking to close the app).
        // Play/Pause opens the same menu for the tile you're on — no holding, so it can't slip
        // onto the next tile the way a hold sometimes does.
        .onPlayPauseCommand {
            guard !picking, let u = focusedURL, let it = items?.first(where: { $0.url == u }) else { return }
            menuFor = it
        }
        .confirmationDialog(menuFor?.label ?? "", isPresented: Binding(get: { menuFor != nil }, set: { if !$0 { menuFor = nil } }), titleVisibility: .visible) {
            if let it = menuFor { menuButtons(it) }
            Button("Cancel", role: .cancel) { menuFor = nil }
        }
        .onAppear { app.detailDepth += 1 }
        .onDisappear { app.detailDepth = max(0, app.detailDepth - 1) }
        .navigationDestination(item: $next) { KodiView(route: $0) }
        // "Pick one" questions (quality, server, category…)
        .confirmationDialog(pending?.ask.heading?.isEmpty == false ? pending!.ask.heading! : "Choose", isPresented: Binding(
            get: { pending != nil && pending?.ask.kind != "keyboard" && (pending?.ask.options?.count ?? 0) <= 12 },
            set: { if !$0, !askText { pending = nil } }), titleVisibility: .visible) {
            if let p = pending {
                ForEach(Array((p.ask.options ?? []).enumerated()), id: \.offset) { i, o in
                    Button(o.isEmpty ? "Option \(i + 1)" : o) { answer(AnyCodable(p.ask.kind == "multiselect" ? AnyCodable([AnyCodable(i)]) : AnyCodable(i))) }
                }
                Button("Cancel", role: .cancel) { pending = nil }
            }
        }
        // Long lists of choices get their own page.
        .sheet(isPresented: Binding(get: { pending != nil && pending?.ask.kind != "keyboard" && (pending?.ask.options?.count ?? 0) > 12 },
                                    set: { if !$0 { pending = nil } })) {
            if let p = pending {
                KodiChoiceList(title: p.ask.heading ?? "Choose", options: p.ask.options ?? []) { i in
                    answer(AnyCodable(p.ask.kind == "multiselect" ? AnyCodable([AnyCodable(i)]) : AnyCodable(i)))
                } cancel: { pending = nil }
            }
        }
        // Typing (search words)
        .alert(pending?.ask.heading?.isEmpty == false ? pending!.ask.heading! : "Search", isPresented: $askText) {
            TextField("", text: $typed)
            Button("OK") { answer(AnyCodable(typed)) }
            Button("Cancel", role: .cancel) { pending = nil }
        }
        .onChange(of: pending?.ask) { _, a in
            if a?.kind == "keyboard" { typed = a?.default ?? ""; askText = true }
        }
    }

    @ViewBuilder private func menuButtons(_ it: KodiItem) -> some View {
        let name = it.label.count > 28 ? String(it.label.prefix(26)) + "…" : it.label
        if it.favorite == true {
            Button { favorite(it, on: false) } label: { Label("Remove \(name) from Favorites", systemImage: "heart.slash") }
        } else {
            Button { favorite(it, on: true) } label: { Label("Save \(name) to Favorites", systemImage: "heart") }
        }
        if it.hidden == true {
            Button { hide([it.url], on: false) } label: { Label("Show \(name) Again", systemImage: "eye") }
        } else {
            Button(role: .destructive) { hide([it.url], on: true) } label: { Label("Hide \(name)", systemImage: "eye.slash") }
        }
    }

    // MARK: hiding

    @ViewBuilder private func toolbar(_ items: [KodiItem]) -> some View {
        HStack(spacing: 16) {
            if picking {
                Text(picked.isEmpty ? "Press tiles to pick them" : "\(picked.count) picked").font(.system(size: 21, weight: .semibold)).foregroundStyle(Theme.dim)
                if showHidden {
                    Button("Show \(picked.count) Again") { hide(Array(picked), on: false) }.buttonStyle(GuidePillStyle(selected: true)).disabled(picked.isEmpty)
                } else {
                    Button("Hide \(picked.count)") { hide(Array(picked), on: true) }.buttonStyle(GuidePillStyle(selected: true)).disabled(picked.isEmpty)
                    // Pick the few you watch, then hide everything else in one go.
                    Button("Keep Only These") { hide(items.map(\.url).filter { !picked.contains($0) }, on: true) }
                        .buttonStyle(GuidePillStyle(selected: false)).disabled(picked.isEmpty)
                }
                Button("Done") { picking = false; picked = [] }.buttonStyle(GuidePillStyle(selected: false))
            } else {
                Button { picking = true; picked = [] } label: { Label("Pick to Hide", systemImage: "checklist") }
                    .buttonStyle(GuidePillStyle(selected: false))
                if hiddenCount > 0 || showHidden {
                    Button { showHidden.toggle(); Task { await load() } } label: {
                        Label(showHidden ? "Done Showing Hidden" : "Show Hidden (\(hiddenCount))", systemImage: showHidden ? "eye.slash" : "eye")
                    }
                    .buttonStyle(GuidePillStyle(selected: showHidden))
                }
            }
        }
        .padding(.horizontal, 80)
        .focusSection()
    }

    private func togglePick(_ it: KodiItem) {
        if picked.contains(it.url) { picked.remove(it.url) } else { picked.insert(it.url) }
    }

    private func hide(_ urls: [String], on: Bool) {
        guard !urls.isEmpty else { return }
        Task {
            do {
                try await API.shared.send("/api/kodi/hide", ["addon": AnyCodable(route.addon), "urls": AnyCodable(urls), "on": AnyCodable(on)])
                app.show(on ? "\(urls.count) hidden — Show Hidden brings them back" : "\(urls.count) showing again")
                picking = false; picked = []
                await load()
            } catch { app.show(error.localizedDescription) }
        }
    }

    // MARK: favorites

    /// Saved sites and videos show up on the add-on's first page (next to Sites).
    private func favorite(_ it: KodiItem, on: Bool) {
        Task {
            do {
                let item: [String: AnyCodable] = ["label": AnyCodable(it.label), "label2": AnyCodable(it.label2 ?? ""), "url": AnyCodable(it.url),
                                                  "folder": AnyCodable(it.folder), "playable": AnyCodable(it.playable), "thumb": AnyCodable(it.thumb ?? ""),
                                                  "fanart": AnyCodable(it.fanart ?? ""), "plot": AnyCodable(it.plot ?? ""), "duration": AnyCodable(it.duration ?? "")]
                try await API.shared.send("/api/kodi/favorite", ["addon": AnyCodable(route.addon), "item": AnyCodable(item), "on": AnyCodable(on)])
                app.show(on ? "Saved to Favorites — it's on the first page" : "Removed from Favorites")
                if isFirstPage { await load() }
                else if let i = items?.firstIndex(where: { $0.url == it.url }) { items?[i].favorite = on }
            } catch { app.show(error.localizedDescription) }
        }
    }
    private var isFirstPage: Bool { !route.url.contains("?") || route.url.hasSuffix("?") }

    // MARK: loading and running

    private func load() async {
        do {
            let r = try await run(url: route.url, answers: [], item: nil)
            if let ask = r.ask { pending = Pending(item: nil, url: route.url, answers: [], ask: ask); items = items ?? []; return }
            if let redirect = r.redirect, r.items.isEmpty { next = KodiRoute(addon: route.addon, url: redirect, title: route.title, fanart: route.fanart); items = []; return }
            items = r.items
            hiddenCount = r.hiddenCount ?? 0
            error = r.error
            r.notes?.first.map { app.show($0) }
        } catch { self.error = error.localizedDescription; items = nil }
    }

    private func run(url: String, answers: [AnyCodable], item: KodiItem?) async throws -> KodiResult {
        var context: [String: AnyCodable] = [:]
        if let item {
            context = ["label": AnyCodable(item.label), "thumb": AnyCodable(item.thumb ?? ""), "plot": AnyCodable(item.plot ?? "")]
        }
        return try await API.shared.post("/api/kodi/run", ["addon": AnyCodable(route.addon), "url": AnyCodable(url), "answers": AnyCodable(answers), "context": AnyCodable(context), "showHidden": AnyCodable(showHidden)])
    }

    private func open(_ it: KodiItem) {
        if it.folder {
            next = KodiRoute(addon: route.addon, url: it.url, title: it.label, fanart: it.fanart ?? route.fanart)
        } else {
            step(it, url: it.url, answers: [])
        }
    }

    /// Runs an action or a video: it may ask a question, open another page, or give a video to play.
    private func step(_ it: KodiItem?, url: String, answers: [AnyCodable]) {
        busy = it
        Task {
            defer { busy = nil }
            do {
                let r = try await run(url: url, answers: answers, item: it)
                r.notes?.first.map { app.show($0) }
                if let ask = r.ask {
                    pending = Pending(item: it, url: url, answers: answers, ask: ask)
                } else if let v = r.resolved {
                    play(v, item: it)
                } else if let redirect = r.redirect {
                    next = KodiRoute(addon: route.addon, url: redirect, title: it?.label ?? route.title, fanart: route.fanart)
                } else if !r.items.isEmpty {
                    next = KodiRoute(addon: route.addon, url: url, title: it?.label ?? route.title, fanart: route.fanart)
                } else if r.refresh == true {
                    await load()
                } else if r.error != nil || it?.playable == true {
                    app.show(r.error ?? "No video found — the website may have changed. Try another one.")
                }
            } catch { app.show(error.localizedDescription) }
        }
    }

    private func answer(_ a: AnyCodable) {
        guard let p = pending else { return }
        pending = nil
        askText = false
        if p.item == nil && p.url == route.url && items?.isEmpty != false {
            // The page itself asked (e.g. a search page): run it again with the answer.
            busy = nil
            Task {
                do {
                    let r = try await run(url: p.url, answers: p.answers + [a], item: nil)
                    if let redirect = r.redirect, r.items.isEmpty { next = KodiRoute(addon: route.addon, url: redirect, title: route.title, fanart: route.fanart) }
                    else { items = r.items }
                } catch { self.error = error.localizedDescription }
            }
        } else {
            step(p.item, url: p.url, answers: p.answers + [a])
        }
    }

    private func play(_ v: KodiResolved, item: KodiItem?) {
        let title = item?.label ?? v.title ?? route.title
        let media = MediaItem(id: "kodi:" + String(abs(v.url.hashValue)), source: "kodi", type: "movie", title: title, overview: item?.plot, poster: item?.thumb, thumb: item?.thumb, backdrop: item?.fanart ?? item?.thumb)
        app.play(media, stream: StreamOption(addon: route.addon, label: title, kind: "url", url: v.url, headers: v.headers?.isEmpty == false ? v.headers : nil))
    }
}

/// A tile: the add-on's picture with the name underneath.
struct KodiTile: View {
    let item: KodiItem
    var busy = false
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack {
                Theme.card
                if let t = item.thumb {
                    if item.folder {
                        // Site logos and menu pictures: the whole logo, fitted inside the tile, over a
                        // soft blurred copy of itself (instead of zoomed in and cut off at the edges).
                        RemoteImage(path: t, width: 300, contentMode: .fill, transparentWhileMissing: true)
                            .blur(radius: 24).opacity(0.35)
                        RemoteImage(path: t, width: 600, contentMode: .fit, placeholder: item.label)
                            .padding(.horizontal, 18).padding(.vertical, 14)
                    } else {
                        RemoteImage(path: t, width: 600, contentMode: .fill, placeholder: item.label)
                    }
                } else {
                    Image(systemName: item.folder ? "folder.fill" : "play.rectangle.fill").font(.system(size: 54)).foregroundStyle(Theme.dim)
                }
                if busy { Color.black.opacity(0.5); ProgressView() }
            }
            .frame(width: 330, height: 186)
            .clipped()
            VStack(alignment: .leading, spacing: 4) {
                Text(item.label).font(.system(size: 22, weight: .semibold)).lineLimit(2).multilineTextAlignment(.leading)
                if let d = item.duration, !d.isEmpty { Text(d).font(.system(size: 18)).foregroundStyle(Theme.dim) }
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .frame(width: 330, height: 86, alignment: .topLeading)
            .background(Theme.card)
        }
    }
}

/// A long list to pick from (when an add-on offers lots of choices).
struct KodiChoiceList: View {
    let title: String
    let options: [String]
    let pick: (Int) -> Void
    let cancel: () -> Void
    var body: some View {
        NavigationStack {
            List {
                ForEach(Array(options.enumerated()), id: \.offset) { i, o in
                    Button(o.isEmpty ? "Option \(i + 1)" : o) { pick(i) }
                }
            }
            .navigationTitle(title)
        }
        .onExitCommand { cancel() }
    }
}

/// The Kodi add-ons you have installed, as a row of tiles (shown on the Add-ons tab).
struct KodiAddonsRow: View {
    @State private var addons: [KodiAddon] = []
    var onLoad: (Int) -> Void = { _ in }
    var body: some View {
        Group {
            if !addons.isEmpty {
                VStack(alignment: .leading, spacing: 18) {
                    Text("Kodi Add-ons").font(.system(size: 30, weight: .bold)).padding(.horizontal, 80)
                    ScrollView(.horizontal) {
                        HStack(spacing: 40) {
                            ForEach(addons) { a in
                                NavigationLink(value: KodiRoute(addon: a.id, url: "plugin://\(a.id)/", title: a.name, fanart: a.fanart)) {
                                    VStack(spacing: 0) {
                                        ZStack {
                                            Theme.card
                                            if let f = a.fanart { RemoteImage(path: f, width: 600, contentMode: .fill).opacity(0.6) }
                                            if let i = a.icon { RemoteImage(path: i, width: 300, contentMode: .fit).frame(width: 140, height: 140).clipShape(RoundedRectangle(cornerRadius: 20)) }
                                        }
                                        .frame(width: 400, height: 225).clipped()
                                        Text(a.name).font(.system(size: 24, weight: .semibold)).frame(width: 400, height: 60).background(Theme.card)
                                    }
                                }
                                .buttonStyle(.card)
                            }
                        }
                        .padding(.horizontal, 80).padding(.vertical, 20)
                    }
                    .scrollClipDisabled()
                }
                .focusSection()
            }
        }
        .task {
            addons = (try? await API.shared.get("/api/kodi/addons", as: KodiAddonList.self).installed) ?? []
            onLoad(addons.count)
        }
    }
}
