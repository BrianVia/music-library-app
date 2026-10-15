import SwiftUI
import AppKit
import CoreImage

// "Record shop at night" × "DJ console" — same tokens as web/src/index.css (converted from oklch).
extension Color {
    static let bg = Color(red: 0.073, green: 0.051, blue: 0.037)
    static let bg2 = Color(red: 0.097, green: 0.071, blue: 0.054)
    static let bg3 = Color(red: 0.142, green: 0.111, blue: 0.090)
    static let bg4 = Color(red: 0.189, green: 0.152, blue: 0.127)
    static let line = Color(red: 0.192, green: 0.163, blue: 0.144)
    static let text1 = Color(red: 0.939, green: 0.906, blue: 0.837)
    static let text2 = Color(red: 0.732, green: 0.687, blue: 0.627)
    static let text3 = Color(red: 0.534, green: 0.496, blue: 0.453)
    static let amber = Color(red: 0.968, green: 0.654, blue: 0.304)
    static let amberInk = Color(red: 0.147, green: 0.076, blue: 0.017)
    static let star = Color(red: 0.960, green: 0.760, blue: 0.371)

    /// Camelot wheel position -> hue, so harmonically close keys look close. A (minor) sits darker.
    static func key(_ k: String) -> Color {
        let n = Double(Int(k.dropLast()) ?? 1)
        return Color(hue: ((n - 1) * 30 + 15).truncatingRemainder(dividingBy: 360) / 360,
                     saturation: k.hasSuffix("A") ? 0.5 : 0.38, brightness: k.hasSuffix("A") ? 0.82 : 0.92)
    }
}
extension Font {
    static func serif(_ size: CGFloat, _ weight: Font.Weight = .regular) -> Font { .system(size: size, weight: weight, design: .serif) }
}

enum Route: Hashable {
    case home, albums, artists, songs, queue
    case album(String), artist(String), playlist(String), search(String)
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

/// The vinyl mark. 33⅓ rpm when spinning.
struct Record: View {
    var size: CGFloat
    var spinning = false
    var body: some View {
        TimelineView(.animation(paused: !spinning)) { t in
            Canvas { ctx, sz in
                let r = sz.width / 2, c = CGPoint(x: r, y: r)
                ctx.fill(Path(ellipseIn: CGRect(origin: .zero, size: sz)), with: .color(Color(red: 0.05, green: 0.035, blue: 0.025)))
                var g = r * 0.97
                while g > r * 0.34 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - g, y: c.y - g, width: g * 2, height: g * 2)), with: .color(.white.opacity(0.035)), lineWidth: 0.6)
                    g -= max(1.6, r * 0.018)
                }
                let l = r * 0.3
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - l, y: c.y - l, width: l * 2, height: l * 2)), with: .color(.amber))
                // a printed mark on the label so the spin is visible
                ctx.fill(Path(CGRect(x: c.x - l * 0.08, y: c.y - l * 0.85, width: l * 0.16, height: l * 0.35)), with: .color(.amberInk.opacity(0.5)))
                let h = r * 0.03
                ctx.fill(Path(ellipseIn: CGRect(x: c.x - h, y: c.y - h, width: h * 2, height: h * 2)), with: .color(.bg))
            }
            .rotationEffect(.degrees(spinning ? t.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 1.8) / 1.8 * 360 : 0))
        }
        .frame(width: size, height: size)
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
                FolderRows(folder: Folder.tree(lib.playlists), open: open)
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
    private var player = Player.shared

    var body: some View {
        let song = player.current.flatMap { Library.shared.song($0.id) ?? $0 }
        HStack(spacing: 20) {
            HStack(spacing: 12) {
                Artwork(id: song?.coverArt, size: 160, corner: 3).frame(width: 52, height: 52)
                    .onTapGesture { if let a = song?.albumId { navigate.go(.album(a)) } }
                VStack(alignment: .leading, spacing: 2) {
                    Text(song?.title ?? "Nothing playing").font(.serif(16, .medium)).lineLimit(1)
                    Button(song?.artist ?? "Double-click any track") { if let a = song?.artistId { navigate.go(.artist(a)) } }
                        .buttonStyle(.plain).foregroundStyle(Color.text2).font(.callout).lineLimit(1)
                }
            }
            .frame(minWidth: 220, maxWidth: .infinity, alignment: .leading)

            VStack(spacing: 4) {
                HStack(spacing: 18) {
                    icon("backward.fill", "Previous") { player.prev() }
                    Button { player.toggle() } label: {
                        Image(systemName: player.playing ? "pause.fill" : "play.fill").font(.system(size: 15, weight: .bold))
                            .frame(width: 38, height: 38).background(Circle().fill(Color.text1)).foregroundStyle(Color.bg)
                    }.buttonStyle(.plain).accessibilityLabel(player.playing ? "Pause" : "Play")
                    icon("forward.fill", "Next") { player.next() }
                    icon(player.repeatMode == .one ? "repeat.1" : "repeat", "Repeat") { player.cycleRepeat() }
                        .foregroundStyle(player.repeatMode == .off ? Color.text3 : Color.amber)
                }
                HStack(spacing: 8) {
                    Text(fmtTime(Int(scrub ?? player.time))).frame(width: 44, alignment: .trailing)
                    Slider(value: Binding(get: { scrub ?? player.time }, set: { scrub = $0 }), in: 0...max(1, player.duration)) { editing in
                        if !editing, let s = scrub { player.seek(s); scrub = nil }
                    }
                    .controlSize(.mini)
                    Text(fmtTime(Int(player.duration))).frame(width: 44, alignment: .leading)
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Color.text3)
            }
            .frame(minWidth: 320, maxWidth: 560)

            HStack(spacing: 14) {
                if let s = song {
                    if let b = s.bpm, b > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(b)").font(.callout.weight(.bold).monospacedDigit())
                            Text("BPM").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.text3)
                        }
                    }
                    KeyChip(key: s.key)
                    Stars(song: s)
                }
                Image(systemName: "speaker.fill").foregroundStyle(Color.text3).font(.caption)
                Slider(value: Binding(get: { Double(player.volume) }, set: { player.volume = Float($0) }), in: 0...1).controlSize(.mini).frame(width: 90)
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

// ---- artwork + its colour -----------------------------------------------------------------------
struct Artwork: View {
    var id: String?
    var size = 300
    var corner: CGFloat = 4
    var body: some View {
        AsyncImage(url: API.cover(id, size: size), transaction: Transaction(animation: .easeOut(duration: 0.2))) { phase in
            if let img = phase.image { img.resizable().scaledToFill() }
            else { ZStack { Color.bg3; Circle().fill(Color.bg4).frame(width: 18) } }
        }
        .aspectRatio(1, contentMode: .fit)
        .clipShape(RoundedRectangle(cornerRadius: corner))
        .overlay(RoundedRectangle(cornerRadius: corner).strokeBorder(.white.opacity(0.06)))
    }
}

/// Average colour of a cover (saturation-weighted via CIAreaAverage on a boosted copy), for header glows.
@MainActor @Observable final class Tint {
    static let shared = Tint()
    var colors: [String: Color] = [:]
    static func color(_ id: String?) -> Color? { id.flatMap { shared.colors[$0] } }
    static func load(_ id: String?) async {
        guard let id, shared.colors[id] == nil, let url = API.cover(id, size: 64),
              let (data, _) = try? await URLSession.shared.data(from: url), let ci = CIImage(data: data) else { return }
        let boosted = ci.applyingFilter("CIColorControls", parameters: [kCIInputSaturationKey: 1.6])
        guard let avg = CIFilter(name: "CIAreaAverage", parameters: [kCIInputImageKey: boosted, kCIInputExtentKey: CIVector(cgRect: ci.extent)])?.outputImage else { return }
        var px = [UInt8](repeating: 0, count: 4)
        CIContext().render(avg, toBitmap: &px, rowBytes: 4, bounds: CGRect(x: 0, y: 0, width: 1, height: 1), format: .RGBA8, colorSpace: CGColorSpaceCreateDeviceRGB())
        shared.colors[id] = Color(red: Double(px[0]) / 255, green: Double(px[1]) / 255, blue: Double(px[2]) / 255)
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
        if env["CRATE_QUIT"] != nil { NSApp.terminate(nil) }
    }
}
