import SwiftUI

enum Route: Hashable {
    case albums, artists, songs, playlists, downloads
    case folder(String), album(String), artist(String), playlist(String), spotify(String)
}
enum TabID: Hashable { case home, library, search }

/// One navigation stack per tab, so "Go to Artist" from anywhere (even Now Playing) lands in the tab you're on.
@MainActor @Observable final class Router {
    static let shared = Router()
    var tab = TabID.home
    var home: [Route] = []
    var library: [Route] = []
    var search: [Route] = []
    var nowPlaying = false
    /// Songs waiting for "Add to Playlist".
    var adding: [Song]?
    func go(_ r: Route) {
        nowPlaying = false
        switch tab {
        case .home: home.append(r)
        case .library: library.append(r)
        case .search: search.append(r)
        }
    }
}

@main
struct CrateApp: App {
    @State private var session = API.session
    @Environment(\.scenePhase) private var phase

    init() { URLCache.shared = URLCache(memoryCapacity: 64 << 20, diskCapacity: 1 << 30) }   // cover art

    var body: some Scene {
        WindowGroup {
            Group {
                if session != nil { RootView(onSignOut: { API.logout(); session = nil }) }
                else { LoginView { session = $0 } }
            }
            .preferredColorScheme(.dark)
            .tint(.amber)
            .task { await DevHooks.autoLogin { session = $0 } }
        }
        .onChange(of: phase) { if phase != .active { Player.shared.save() } }
    }
}

struct RootView: View {
    var onSignOut: () -> Void
    @Bindable private var router = Router.shared
    private var lib = Library.shared

    init(onSignOut: @escaping () -> Void) { self.onSignOut = onSignOut }

    var body: some View {
        TabView(selection: $router.tab) {
            Tab("Home", systemImage: "house.fill", value: TabID.home) { stack($router.home) { HomeView() } }
            Tab("Library", systemImage: "square.stack.fill", value: TabID.library) { stack($router.library) { LibraryView(onSignOut: onSignOut) } }
            Tab(value: TabID.search, role: .search) { stack($router.search) { SearchView() } }
        }
        .tabBarMinimizeBehavior(.onScrollDown)
        .tabViewBottomAccessory { MiniPlayer() }
        .sheet(isPresented: $router.nowPlaying) { NowPlayingView() }
        .sheet(isPresented: Binding(get: { router.adding != nil && !router.nowPlaying }, set: { if !$0 { router.adding = nil } })) {
            AddToPlaylistView(songs: router.adding ?? [])
        }
        .environment(lib)
        .task { if lib.songs.isEmpty { await lib.load() } }
        .task { await DevHooks.start() }
    }

    private func stack<C: View>(_ path: Binding<[Route]>, @ViewBuilder _ root: () -> C) -> some View {
        NavigationStack(path: path) {
            root().navigationDestination(for: Route.self) { page($0) }
        }
    }

    @ViewBuilder private func page(_ r: Route) -> some View {
        switch r {
        case .albums: AlbumsView()
        case .artists: ArtistsView()
        case .songs: SongsView()
        case .playlists: PlaylistsView(path: "")
        case .downloads: DownloadsView()
        case .folder(let p): PlaylistsView(path: p)
        case .album(let id): AlbumView(id: id)
        case .artist(let id): ArtistView(id: id)
        case .playlist(let id): PlaylistView(id: id)
        case .spotify(let id): SpotifyView(id: id)
        }
    }
}

// ---- what's playing, wherever it plays ---------------------------------------------------------------
/// The selected zone's state: a speaker's (from crate-hub) or this iPhone's.
@MainActor struct Now {
    let zone = Zones.shared.remote
    let song: Song?      // library copy when there is one, so ratings/BPM/key are live
    let isLibrary: Bool
    let playing: Bool
    let time: Double
    let duration: Double
    let quality: Quality?
    init() {
        let p = Player.shared, z = Zones.shared.remote
        let raw = z != nil ? z!.now : p.current
        let lib = raw.flatMap { Library.shared.song($0.id) }
        song = lib ?? raw; isLibrary = lib != nil
        playing = z?.playing ?? p.playing
        time = z.map { Zones.shared.time($0) } ?? p.time
        duration = z?.duration ?? p.duration
        quality = z != nil ? z!.quality : p.quality
    }
    static var id: String? { Zones.shared.remote.map { $0.now?.id } ?? Player.shared.current?.id }
}

struct MiniPlayer: View {
    var body: some View {
        let n = Now()
        HStack(spacing: 12) {
            Artwork(id: n.song?.coverArt, url: n.song?.image.flatMap(URL.init(string:)), size: 120, corner: 6).frame(width: 34, height: 34)
            VStack(alignment: .leading, spacing: 0) {
                Text(n.song?.title ?? "Not playing").font(.subheadline.weight(.semibold)).lineLimit(1)
                Text(n.zone.map { "On \($0.name)" } ?? n.song?.artist ?? "Pick something to play").font(.caption).foregroundStyle(n.zone != nil ? Color.amber : Color.text2).lineLimit(1)
            }
            Spacer(minLength: 4)
            Button { Player.shared.toggle() } label: {
                Image(systemName: n.playing ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 40).contentShape(Rectangle())
            }
            .accessibilityLabel(n.playing ? "Pause" : "Play")
            Button { Player.shared.next() } label: { Image(systemName: "forward.fill").frame(width: 36, height: 40).contentShape(Rectangle()) }
                .accessibilityLabel("Next")
        }
        .buttonStyle(.plain).foregroundStyle(Color.text1)
        .padding(.leading, 10).padding(.trailing, 6)
        .contentShape(Rectangle())
        .onTapGesture { Router.shared.nowPlaying = true }
        .sensoryFeedback(.impact(weight: .light), trigger: n.playing)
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
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Record(size: 220, spinning: true).frame(maxWidth: .infinity).padding(.vertical, 28)
                Text("Crate").font(.serif(52, .medium)).foregroundStyle(Color.text1)
                Text("Your library, 18,000 tracks deep.").foregroundStyle(Color.text3).padding(.bottom, 8)
                field("Server") { TextField("http://via-server:4533", text: $server).keyboardType(.URL).textContentType(.URL) }
                field("Username") { TextField("", text: $user).textContentType(.username) }
                field("Password") { SecureField("", text: $password).textContentType(.password).onSubmit(submit) }
                if let error { Text(error).foregroundStyle(.red.opacity(0.85)).font(.callout) }
                Button(action: submit) {
                    Text(busy ? "Signing in…" : "Sign in").font(.headline).frame(maxWidth: .infinity).padding(.vertical, 14)
                        .background(Capsule().fill(Color.amber)).foregroundStyle(Color.amberInk)
                }
                .buttonStyle(.plain).disabled(busy || password.isEmpty).opacity(password.isEmpty ? 0.5 : 1).padding(.top, 6)
                Text("Away from home? Turn on Tailscale, or use the server's HTTPS address.").font(.footnote).foregroundStyle(Color.text3)
            }
            .padding(24)
            .textInputAutocapitalization(.never).autocorrectionDisabled()
        }
        .scrollDismissesKeyboard(.interactively)
        .background(Color.bg)
    }
    private func field<C: View>(_ label: String, @ViewBuilder _ c: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(label).font(.footnote.weight(.semibold)).foregroundStyle(Color.text2)
            c().padding(12).background(RoundedRectangle(cornerRadius: 10).fill(Color.bg3))
        }
    }
    private func submit() {
        guard let url = URL(string: server.trimmingCharacters(in: .whitespaces)), url.scheme != nil else { error = "That server address doesn't look right"; return }
        busy = true; error = nil
        Task {
            do { onDone(try await API.login(server: url, user: user, password: password)) }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
}

// ---- dev hooks: let the build machine sign in, open a page and play (silently) in the Simulator ------
// xcrun simctl launch with SIMCTL_CHILD_CRATE_SERVER / _USER / _PASS, and optionally
// CRATE_TAB=library|search, CRATE_ROUTE=album:<id>|artist:<id>|playlist:<id>|albums|artists|songs|playlists|downloads,
// CRATE_QUERY=<search>, CRATE_PLAY=1|mix, CRATE_NOWPLAYING=1, CRATE_SEEK_END=<seconds>, CRATE_SELFTEST=1.
enum DevHooks {
    static let env = ProcessInfo.processInfo.environment
    @MainActor static func autoLogin(_ done: (Session) -> Void) async {
        guard API.session == nil, let s = env["CRATE_SERVER"], let u = env["CRATE_USER"], let p = env["CRATE_PASS"], let url = URL(string: s) else { return }
        if let session = try? await API.login(server: url, user: u, password: p) { done(session) }
    }
    @MainActor static func start() async {
        if env["CRATE_SELFTEST"] != nil { Mix.selfTest(); LRCLib.selfTest(); print("CRATE_SELFTEST ok") }
        let r = Router.shared
        if let t = env["CRATE_TAB"] { r.tab = t == "library" ? .library : t == "search" ? .search : .home }
        if let route = env["CRATE_ROUTE"] {
            let p = route.split(separator: ":", maxSplits: 1).map(String.init)
            let to: Route? = switch p[0] {
            case "album": .album(p[1]); case "artist": .artist(p[1]); case "playlist": .playlist(p[1]); case "folder": .folder(p[1])
            case "albums": .albums; case "artists": .artists; case "songs": .songs; case "playlists": .playlists; case "downloads": .downloads
            default: nil
            }
            if let to { r.go(to) }
        }
        guard env["CRATE_PLAY"] != nil || env["CRATE_NOWPLAYING"] != nil else { return }
        while Library.shared.songs.isEmpty { try? await Task.sleep(for: .milliseconds(300)) }
        if env["CRATE_PLAY"] != nil {
            Player.shared.mute()
            let loved = Library.shared.songs.filter { ($0.userRating ?? 0) >= 5 && $0.bpm != nil && $0.key != nil }
            if env["CRATE_PLAY"] == "mix", let seed = loved.randomElement() { Player.shared.mix(from: seed) }
            else { Player.shared.play(loved.isEmpty ? Library.shared.songs : loved) }
        }
        try? await Task.sleep(for: .seconds(1))
        if env["CRATE_NOWPLAYING"] != nil { r.nowPlaying = true }
        // CRATE_SEEK_END=10: jump to 10 s before the end, to watch the gapless hand-off.
        if let s = env["CRATE_SEEK_END"].flatMap(Double.init) {
            try? await Task.sleep(for: .seconds(3))
            Player.shared.seek(Player.shared.duration - s)
        }
    }
}
