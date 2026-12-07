import SwiftUI
import AppKit
import CoreImage

enum Route: Hashable {
    case home, albums, artists, songs, queue
    case album(String), artist(String), playlist(String), search(String), spotify(String)
}

struct Navigate { var go: (Route) -> Void }
private struct NavigateKey: EnvironmentKey { static let defaultValue = Navigate { _ in } }
extension EnvironmentValues {
    var navigate: Navigate { get { self[NavigateKey.self] } set { self[NavigateKey.self] = newValue } }
}

@main
struct CrateApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @State private var session = API.session

    var body: some Scene {
        Window("Crate", id: "main") {
            Group {
                if session != nil { MainView(onSignOut: { API.logout(); session = nil }) }
                else { LoginView { session = $0 } }
            }
            .frame(minWidth: 1100, minHeight: 680)
            .preferredColorScheme(.dark)
            .tint(.amber)
            .task { await DevHooks.autoLogin { session = $0 } }
            .task { await DevHooks.snapshot() }
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1480, height: 920)
        .commands { PlaybackCommands() }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ n: Notification) {
        URLCache.shared = URLCache(memoryCapacity: 128 << 20, diskCapacity: 2 << 30) // cover art
        NSApp.setActivationPolicy(.regular)
        NSApp.activate()
        // Space = play/pause, unless you're typing. A menu shortcut would steal space from text fields.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { e in
            guard e.keyCode == 49, e.modifierFlags.intersection([.command, .option, .control]).isEmpty,
                  !(NSApp.keyWindow?.firstResponder is NSText) else { return e }
            MainActor.assumeIsolated { Player.shared.toggle() }
            return nil
        }
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { true }
    /// Right-click the Dock icon: transport, where to play, recent playlists. Like Spotify's.
    func applicationDockMenu(_ sender: NSApplication) -> NSMenu? { MainActor.assumeIsolated { DockMenu.build() } }
}

@MainActor enum DockMenu {
    /// NSMenuItem that runs a closure.
    final class Item: NSMenuItem {
        private var run: () -> Void = {}
        convenience init(_ title: String, on: Bool = false, enabled: Bool = true, _ run: @escaping () -> Void = {}) {
            self.init(title: title, action: #selector(fire), keyEquivalent: "")
            self.run = run; target = self; state = on ? .on : .off; isEnabled = enabled
            if !enabled { action = nil }
        }
        @objc private func fire() { run() }
    }
    static func build() -> NSMenu {
        let m = NSMenu(), p = Player.shared, z = Zones.shared
        m.autoenablesItems = false
        let playing = z.remote?.playing ?? p.playing
        if let now = z.remote?.now ?? p.current { m.addItem(Item("\(now.title) — \(now.artist ?? "")", enabled: false)) }
        m.addItem(Item(playing ? "Pause" : "Play") { p.toggle() })
        m.addItem(Item("Next") { p.next() })
        m.addItem(Item("Previous") { p.prev() })
        if z.remote == nil {
            m.addItem(.separator())
            m.addItem(Item(p.repeatMode == .one ? "Repeat One" : "Repeat", on: p.repeatMode != .off) { p.cycleRepeat() })
        }
        m.addItem(.separator())
        let on = NSMenuItem(title: "Play On", action: nil, keyEquivalent: ""), sub = NSMenu()
        sub.addItem(Item("This Mac", on: z.selected == "local") { z.selected = "local" })
        for zone in z.zones { sub.addItem(Item(zone.name, on: z.selected == zone.id) { z.selected = zone.id }) }
        on.submenu = sub; m.addItem(on)
        let recents = Recents.all
        if !recents.isEmpty {
            m.addItem(.separator())
            m.addItem(Item("Recently Played", enabled: false))
            for r in recents { m.addItem(Item(r.name) { replay(r) }) }
        }
        return m
    }
    static func replay(_ r: Recent) {
        Recents.note(r)
        if r.spotify { Task { try? await Zones.shared.playSpotify(context: r.uri) }; return }
        Task { if let pl = try? await API.playlist(r.id) { Player.shared.play(Library.shared.resolve(pl.entry ?? [])) } }
    }
}

struct PlaybackCommands: Commands {
    var body: some Commands {
        CommandMenu("Playback") {
            Button("Play / Pause  (Space)") { Player.shared.toggle() }
            Button("Next") { Player.shared.next() }.keyboardShortcut(.rightArrow, modifiers: .command)
            Button("Previous") { Player.shared.prev() }.keyboardShortcut(.leftArrow, modifiers: .command)
            Divider()
            Button("Repeat: cycle") { Player.shared.cycleRepeat() }.keyboardShortcut("r", modifiers: .command)
        }
    }
}

// ---- login ---------------------------------------------------------------------------------------
struct LoginView: View {
    var onDone: (Session) -> Void
    @AppStorage("server") private var server = "http://via-server:4533"
    @State private var user = "brian"
    @State private var password = ""
    @State private var busy = false
    @State private var error: String?

    var body: some View {
        HStack(spacing: 64) {
            Record(size: 340, spinning: true)
            VStack(alignment: .leading, spacing: 14) {
                Text("Crate").font(.serif(64, .medium)).foregroundStyle(Color.text1)
                Text("Your library, 18,000 tracks deep.").foregroundStyle(Color.text3).padding(.bottom, 8)
                field("Server") { TextField("", text: $server) }
                field("Username") { TextField("", text: $user) }
                field("Password") { SecureField("", text: $password).onSubmit(submit) }
                if let error { Text(error).foregroundStyle(.red.opacity(0.8)) }
                Button(action: submit) {
                    Text(busy ? "Signing in…" : "Sign in").frame(maxWidth: .infinity).padding(.vertical, 6)
                }
                .buttonStyle(.borderedProminent).controlSize(.large).disabled(busy || password.isEmpty)
            }
            .frame(width: 340)
            .textFieldStyle(.roundedBorder)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color.bg)
    }
    private func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 4) { Text(label).font(.callout.weight(.medium)).foregroundStyle(Color.text2); c() }
    }
    private func submit() {
        guard let url = URL(string: server.trimmingCharacters(in: .whitespaces)) else { error = "That server address doesn't look right"; return }
        busy = true; error = nil
        Task {
            do { onDone(try await API.login(server: url, user: user, password: password)) }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

// ---- main window --------------------------------------------------------------------------------
struct MainView: View {
    var onSignOut: () -> Void
    @State private var selection: Route? = DevHooks.route ?? .home
    @State private var path: [Route] = []
    @State private var query = ""
    private var lib = Library.shared

    var body: some View {
        NavigationSplitView {
            Sidebar(selection: $selection, onSignOut: onSignOut)
                .navigationSplitViewColumnWidth(min: 220, ideal: 250, max: 340)
        } detail: {
            NavigationStack(path: $path) {
                page(selection ?? .home)
                    .navigationDestination(for: Route.self) { page($0) }
            }
            .background(Color.bg)
        }
        .searchable(text: $query, placement: .sidebar, prompt: "Search")
        .onSubmit(of: .search) { if !query.isEmpty { selection = .search(query) } }
        .onChange(of: selection) { path = [] }
        .safeAreaInset(edge: .bottom, spacing: 0) { PlayerBar() }
        .environment(\.navigate, Navigate { path.append($0) })
        .environment(lib)
        .task { if lib.songs.isEmpty { await lib.load() } }
    }

    @ViewBuilder func page(_ r: Route) -> some View {
        switch r {
        case .home: HomePage()
        case .albums: AlbumsPage()
        case .artists: ArtistsPage()
        case .songs: SongsPage()
        case .queue: QueuePage()
        case .album(let id): AlbumPage(id: id)
        case .artist(let id): ArtistPage(id: id)
        case .playlist(let id): PlaylistPage(id: id)
        case .search(let q): SearchPage(query: q)
        case .spotify(let id): SpotifyPage(id: id)
        }
    }
}

struct Sidebar: View {
    @Binding var selection: Route?
    var onSignOut: () -> Void
    @Environment(Library.self) private var lib
    @AppStorage("openFolders") private var openRaw = ""

    var body: some View {
        List(selection: $selection) {
            Section {
                Label("Home", systemImage: "house").tag(Route.home)
                Label("Albums", systemImage: "square.grid.2x2").tag(Route.albums)
                Label("Artists", systemImage: "music.mic").tag(Route.artists)
                Label("Songs", systemImage: "music.note").tag(Route.songs)
                Label("Queue", systemImage: "list.bullet").tag(Route.queue)
            }
            Section("Playlists") {
                Label("Recently Added", systemImage: "sparkles").tag(Route.playlist(Playlist.recent))
                FolderRows(folder: Folder.tree(lib.playlists), open: open)
            }
            if Zones.shared.spotifyLinked {
                Section("Spotify") {
                    Label("Liked Songs", systemImage: "heart").tag(Route.spotify("liked"))
                    ForEach(Zones.shared.spotifyPlaylists) { p in Label(p.name, systemImage: "music.note.list").tag(Route.spotify(p.id)) }
                }
            }
        }
        .safeAreaInset(edge: .top) {
            HStack(spacing: 8) { Record(size: 20); Text("Crate").font(.serif(21, .semibold)) }
                .frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 18).padding(.top, 6)
        }
        .scrollContentBackground(.hidden)
        .background(Color.bg2)
        .contextMenu { Button("Sign out", action: onSignOut) }
    }

    private var open: Binding<Set<String>> {
        Binding(get: { Set(openRaw.split(separator: "\n").map(String.init)) },
                set: { openRaw = $0.sorted().joined(separator: "\n") })
    }
}

struct FolderRows: View {
    let folder: Folder
    @Binding var open: Set<String>
    var body: some View {
        ForEach(folder.folders) { f in
            DisclosureGroup(isExpanded: Binding(get: { open.contains(f.path) }, set: { if $0 { open.insert(f.path) } else { open.remove(f.path) } })) {
                FolderRows(folder: f, open: $open)
            } label: {
                Label(f.name, systemImage: "folder").badge(f.count)
            }
        }
        ForEach(folder.lists) { p in
            Label(p.leaf, systemImage: p.isSmart ? "sparkles" : "music.note.list").tag(Route.playlist(p.id))
        }
    }
}

// ---- player bar ---------------------------------------------------------------------------------
struct PlayerBar: View {
    @Environment(\.navigate) private var navigate
    @State private var scrub: Double?
    @State private var vol: Double?
    private var player = Player.shared
    private var zones = Zones.shared

    var body: some View {
        let z = zones.remote
        let raw = z != nil ? z!.now : player.current
        let libSong = raw.flatMap { Library.shared.song($0.id) }   // ratings/BPM/key only for library tracks
        let song = libSong ?? raw
        let playing = z?.playing ?? player.playing
        let time = z.map { zones.time($0) } ?? player.time
        let duration = z?.duration ?? player.duration
        let quality = z != nil ? z!.quality : player.quality
        HStack(spacing: 20) {
            HStack(spacing: 12) {
                Artwork(id: song?.coverArt, url: song?.image.flatMap(URL.init(string:)), size: 160, corner: 3).frame(width: 52, height: 52)
                    .onTapGesture { if let a = song?.albumId { navigate.go(.album(a)) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(song?.title ?? (z.map { "Nothing playing on \($0.name)" } ?? "Nothing playing")).font(.serif(16, .medium)).lineLimit(1)
                    Button(song?.artist ?? "Double-click any track") { if let a = song?.artistId { navigate.go(.artist(a)) } }
                        .buttonStyle(.plain).foregroundStyle(Color.text2).font(.callout).lineLimit(1)
                    if let quality { Chain(q: quality) }
                }
            }
            .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 4) {
                HStack(spacing: 18) {
                    icon("backward.fill", "Previous") { player.prev() }
                    Button { player.toggle() } label: {
                        Image(systemName: playing ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .bold))
                            .frame(width: 38, height: 38).background(Circle().fill(Color.text1)).foregroundStyle(Color.bg)
                    }.buttonStyle(.plain).accessibilityLabel(playing ? "Pause" : "Play")
                    icon("forward.fill", "Next") { player.next() }
                    if z == nil {
                        icon(player.repeatMode == .one ? "repeat.1" : "repeat", "Repeat") { player.cycleRepeat() }
                            .foregroundStyle(player.repeatMode == .off ? Color.text3 : Color.amber)
                    }
                }
                HStack(spacing: 8) {
                    Text(fmtTime(Int(scrub ?? time))).frame(width: 44, alignment: .trailing)
                    Slider(value: Binding(get: { scrub ?? time }, set: { scrub = $0 }), in: 0...max(1, duration)) { editing in
                        if !editing, let s = scrub { player.seek(s); scrub = nil }
                    }
                    .controlSize(.mini)
                    Text(fmtTime(Int(duration))).frame(width: 44, alignment: .leading)
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Color.text3)
            }
            .frame(minWidth: 320, maxWidth: 560)

            HStack(spacing: 14) {
                if let s = libSong {
                    if let b = s.bpm, b > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(b)").font(.callout.weight(.bold).monospacedDigit())
                            Text("BPM").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.text3)
                        }
                    }
                    KeyChip(key: s.key)
                    Stars(song: s)
                }
                ZonePicker()
                Image(systemName: "speaker.fill").foregroundStyle(Color.text3).font(.caption)
                Slider(value: Binding(get: { vol ?? (z != nil ? z!.volume ?? 0 : Double(player.volume)) },
                                      set: { v in if z != nil { vol = v } else { player.volume = Float(v) } }), in: 0...1) { editing in
                    if !editing, let v = vol { zones.send("volume", Cmd(v: v)); vol = nil }
                }
                .controlSize(.mini).frame(width: 90)
            }
            .frame(minWidth: 220, maxWidth: .infinity, alignment: .trailing)
        }
        .padding(.horizontal, 18).frame(height: 76)
        .background {
            ZStack {
                Color.bg2
                LinearGradient(colors: [(Tint.color(song?.coverArt) ?? .clear).opacity(0.28), .clear], startPoint: .leading, endPoint: .center)
            }
            .overlay(alignment: .top) { Color.line.frame(height: 1) }
        }
        .task(id: song?.coverArt) { await Tint.load(song?.coverArt) }
    }

    private func icon(_ name: String, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: name).font(.system(size: 14)).frame(width: 28, height: 28) }
            .buttonStyle(.plain).foregroundStyle(Color.text2).accessibilityLabel(label)
    }
}

/// Where the music comes out: this Mac (pick AirPods, speakers…) or a speaker crate-hub runs.
struct ZonePicker: View {
    private var zones = Zones.shared
    private var player = Player.shared
    var body: some View {
        let here = zones.remote
        Menu {
            Section("This Mac") {
                let def = Outputs.shared.find(nil)
                item("System output\(def.map { " (\($0.name))" } ?? "")", def?.icon ?? "speaker.wave.2", here == nil && player.outputUID == nil) { pick(nil) }
                ForEach(Outputs.shared.list) { d in
                    item(d.name + (d.bluetooth ? "  ·  Bluetooth" : ""), d.icon, here == nil && player.outputUID == d.id) { pick(d.id) }
                }
            }
            Section("Speakers") {
                ForEach(zones.zones) { z in
                    item(z.name + (z.playing && z.now != nil ? "  ▶ \(z.now!.title)" : z.kind == "spotify" ? "  ·  Spotify" : ""), z.icon, zones.selected == z.id) { zones.selected = z.id }
                }
                if zones.zones.isEmpty { Text(zones.error ?? "Looking for speakers…") }
            }
        } label: {
            Label(here?.name ?? Outputs.shared.find(player.outputUID)?.name ?? "This Mac", systemImage: here?.icon ?? Outputs.shared.find(player.outputUID)?.icon ?? "laptopcomputer")
                .font(.callout).foregroundStyle(here != nil ? Color.amber : Color.text2)
        }
        .menuStyle(.borderlessButton).fixedSize().help("Where the music plays")
    }
    private func pick(_ uid: String?) { zones.selected = "local"; player.outputUID = uid }
    /// A Toggle gets the native menu checkmark, so the label is free to show the device icon.
    private func item(_ title: String, _ icon: String, _ on: Bool, _ action: @escaping () -> Void) -> some View {
        Toggle(isOn: Binding(get: { on }, set: { _ in action() })) { Label(title, systemImage: icon) }
    }
}

// ---- dev hooks: let the build machine sign in, open a page and snapshot the window ---------------
enum DevHooks {
    static let env = ProcessInfo.processInfo.environment
    static var route: Route? {
        guard let r = env["CRATE_ROUTE"] else { return nil }
        let parts = r.split(separator: ":", maxSplits: 1).map(String.init)
        switch parts[0] {
        case "albums": return .albums
        case "artists": return .artists
        case "songs": return .songs
        case "queue": return .queue
        case "album": return .album(parts[1])
        case "artist": return .artist(parts[1])
        case "playlist": return .playlist(parts[1])
        case "search": return .search(parts[1])
        case "spotify": return .spotify(parts[1])
        default: return .home
        }
    }
    @MainActor static func autoLogin(_ done: (Session) -> Void) async {
        guard API.session == nil, let s = env["CRATE_SERVER"], let u = env["CRATE_USER"], let p = env["CRATE_PASS"], let url = URL(string: s) else { return }
        if let session = try? await API.login(server: url, user: u, password: p) { done(session) }
    }
    @MainActor static func snapshot() async {
        guard let out = env["CRATE_SNAPSHOT"] else { return }
        if env["CRATE_PLAY"] != nil {
            try? await Task.sleep(for: .seconds(4))
            let rated = Library.shared.songs.filter { ($0.playCount ?? 0) > 50 }
            Player.shared.play(rated.isEmpty ? Library.shared.songs : rated)
        }
        try? await Task.sleep(for: .seconds(Double(env["CRATE_WAIT"] ?? "7") ?? 7))
        guard let w = NSApp.windows.first(where: { $0.isVisible }), let v = w.contentView,
              let rep = v.bitmapImageRepForCachingDisplay(in: v.bounds) else { return }
        v.cacheDisplay(in: v.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: out))
        let dock = DockMenu.build().items.map { i in i.isSeparatorItem ? "---" : "\(i.state == .on ? "✓ " : "")\(i.title)" + (i.submenu.map { " [" + $0.items.map { "\($0.state == .on ? "✓" : "")\($0.title)" }.joined(separator: ", ") + "]" } ?? "") }
        let outs = AudioOutputs.all().map { "\($0.name) \($0.rate) bt=\($0.bluetooth)" }
        try? (dock + ["== outputs"] + outs).joined(separator: "\n").write(toFile: out + ".txt", atomically: true, encoding: .utf8)
        if env["CRATE_QUIT"] != nil { NSApp.terminate(nil) }
    }
}
