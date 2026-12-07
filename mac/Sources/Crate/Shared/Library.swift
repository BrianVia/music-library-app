import Foundation
import Observation

// Shared by Crate for Mac and Crate for iPhone (ios/ references this folder).

/// One copy of every song, loaded once. Views resolve ids through it so ratings and play counts
/// changed anywhere show up everywhere.
@MainActor @Observable final class Library {
    var songs: [Song] = []
    private(set) var index: [String: Int] = [:]
    var playlists: [Playlist] = []
    var loading = true
    var error: String?

    /// Shows the last copy straight away (and offline), then swaps in the fresh one.
    func load() async {
        error = nil
        if songs.isEmpty, let d = try? Data(contentsOf: Self.cache), let c = try? JSONDecoder().decode(Cached.self, from: d) { set(c.songs, c.playlists) }
        loading = songs.isEmpty
        do {
            async let s = API.allSongs()
            async let p = API.playlists()
            let (all, pls) = try await (s, p)
            set(all, pls)
            let snapshot = Cached(songs: all, playlists: pls), file = Self.cache
            Task.detached(priority: .utility) { try? JSONEncoder().encode(snapshot).write(to: file) }
        } catch { if songs.isEmpty { self.error = error.localizedDescription } }
        loading = false
    }

    private struct Cached: Codable { var songs: [Song]; var playlists: [Playlist] }
    private static var cache: URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appending(path: "Crate")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appending(path: "library.json")
    }
    private func set(_ all: [Song], _ pls: [Playlist]) {
        songs = all
        index = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
        playlists = pls
    }

    /// `created` is the real date added (mm_migrate.py dates put MediaMonkey's back).
    func recentlyAdded() -> Playlist {
        let entry: [Song] = songs.sorted { (a: Song, b: Song) in (a.created ?? "") > (b.created ?? "") }
        let total: Int = entry.reduce(0) { $0 + Int($1.duration ?? 0) }
        return Playlist(id: Playlist.recent, name: "Recently Added", songCount: entry.count, duration: total, entry: entry)
    }

    func resolve(_ list: [Song]) -> [Song] { list.map { index[$0.id].map { songs[$0] } ?? $0 } }
    func song(_ id: String) -> Song? { index[id].map { songs[$0] } }

    func update(_ id: String, _ change: (inout Song) -> Void) {
        if let i = index[id] { change(&songs[i]) }
        Player.shared.patch(id, change)
    }

    func rate(_ song: Song, _ stars: Int) {
        let old = song.userRating ?? 0, next = stars == old ? 0 : stars
        update(song.id) { $0.userRating = next }
        Task { do { try await API.setRating(song.id, next) } catch { update(song.id) { $0.userRating = old } } }
    }
}

struct Folder: Identifiable, Hashable {
    var id: String { path }
    var name: String
    var path: String
    var folders: [Folder] = []
    var lists: [Playlist] = []
    var count: Int { lists.count + folders.reduce(0) { $0 + $1.count } }

    static func tree(_ all: [Playlist]) -> Folder {
        var root = Folder(name: "", path: "")
        for p in all { root.insert(p, at: p.parts.dropLast()[...]) }
        root.sort()
        return root
    }
    private mutating func insert(_ p: Playlist, at rest: ArraySlice<String>) {
        guard let head = rest.first else { lists.append(p); return }
        if let i = folders.firstIndex(where: { $0.name == head }) { folders[i].insert(p, at: rest.dropFirst()) }
        else { var f = Folder(name: head, path: path + "/" + head); f.insert(p, at: rest.dropFirst()); folders.append(f) }
    }
    private mutating func sort() {
        folders.sort { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        lists.sort { $0.leaf.localizedStandardCompare($1.leaf) == .orderedAscending }
        for i in folders.indices { folders[i].sort() }
    }
}

extension Library { static let shared = Library() }

// ---- zones: speakers run by crate-hub, plus "this Mac" -----------------------------------------------
@MainActor @Observable final class Zones {
    static let shared = Zones()
    private(set) var zones: [Zone] = []
    private(set) var spotifyLinked = false
    private(set) var spotifyPlaylists: [SpPlaylist] = []
    var error: String?
    var selected = UserDefaults.standard.string(forKey: "zone") ?? "local" { didSet { UserDefaults.standard.set(selected, forKey: "zone") } }
    /// Ticks twice a second while a speaker plays, so its seek bar moves between polls.
    private(set) var clock = Date()
    private var fetchedAt = Date()

    var remote: Zone? { selected == "local" ? nil : zones.first { $0.id == selected } }

    private init() {
        Task { [weak self] in
            while let self {
                await self.refresh()
                try? await Task.sleep(for: .seconds(2))
            }
        }
        Timer.scheduledTimer(withTimeInterval: 0.5, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { if self?.remote?.playing == true { self?.clock = Date() } }
        }
    }

    func refresh() async {
        guard API.session != nil else { return }
        do {
            let r: ZoneList = try await API.hub("/zones")
            zones = r.zones; fetchedAt = Date(); error = nil
            if r.spotify && !spotifyLinked { spotifyPlaylists = (try? await API.hub("/spotify/playlists")) ?? [] }
            spotifyLinked = r.spotify
        } catch { self.error = error.localizedDescription }
    }

    func time(_ z: Zone) -> Double {
        _ = clock
        let t = z.time + (z.playing ? Date().timeIntervalSince(fetchedAt) : 0)
        return z.duration > 0 ? min(t, z.duration) : t
    }

    func send(_ cmd: String, _ body: Cmd = Cmd(), to zoneId: String? = nil) {
        guard let id = zoneId ?? remote?.id else { return }
        Task {
            do { try await API.hubPost("/zones/\(id.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? id)/\(cmd)", body); await refresh() }
            catch { self.error = error.localizedDescription }
        }
    }
}
