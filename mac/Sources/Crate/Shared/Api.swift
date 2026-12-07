import Foundation
import CryptoKit

// Navidrome over the Subsonic API — the same server and conventions as web/src/api.ts.

/// A library track, or a Spotify track (id = spotify URI, image = art URL, no library fields).
struct Song: Codable, Identifiable, Hashable {
    let id: String
    var title: String
    var artist: String?
    var artistId: String?
    var album: String?
    var albumId: String?
    var track: Int?
    var discNumber: Int?
    var year: Int?
    var genre: String?
    var duration: Int?
    var bpm: Int?
    var userRating: Int?
    var playCount: Int?
    var played: String?
    var created: String?   // date added
    var comment: String?
    var coverArt: String?
    var bitRate: Int?
    var suffix: String?
    var samplingRate: Int?
    var bitDepth: Int?
    var image: String?

    /// Mixed In Key writes the Camelot key ("8A", "11B - Energy 6") into the comment tag.
    var key: String? {
        guard let c = comment?.trimmingCharacters(in: .whitespaces),
              let m = c.firstMatch(of: /^(1[0-2]|[1-9])([ABab])\b/) else { return nil }
        return "\(m.1)\(m.2.uppercased())"
    }
    // Non-optional sort keys for Table columns. Blanks sort last ascending.
    var sTitle: String { title }
    var sArtist: String { artist ?? "" }
    var sAlbum: String { album ?? "" }
    var sGenre: String { genre ?? "" }
    var sYear: Int { year ?? 0 }
    var sBpm: Int { bpm ?? 0 }
    var sKey: Int { key.map { Int($0.dropLast())! * 2 + ($0.hasSuffix("B") ? 1 : 0) } ?? 0 }
    var sRating: Int { userRating ?? 0 }
    var sPlays: Int { playCount ?? 0 }
    var sTime: Int { duration ?? 0 }
    var sTrack: Int { (discNumber ?? 1) * 1000 + (track ?? 0) }

    // Same rules as hub/hub.py and web/src/api.ts.
    /// m4a is AAC (lossy, ~256 kbps) or ALAC (lossless, 1000+ kbps); Navidrome doesn't expose the codec.
    var lossless: Bool {
        let s = suffix?.lowercased() ?? ""
        return ["flac", "wav", "aif", "aiff"].contains(s) || (["m4a", "alac"].contains(s) && (bitRate ?? 0) > 500)
    }
    var sourceLabel: String {
        let s = (suffix ?? "?").uppercased()
        if lossless, let d = bitDepth, d > 0, let r = samplingRate, r > 0 { return "\(s) \(d)-bit / \((Double(r) / 1000).formatted()) kHz" }
        return bitRate.map { "\(s) \($0) kbps" } ?? s
    }
}

/// The signal path: the file, what happened to it on the way, where it came out.
struct Quality: Decodable, Equatable {
    var source: String
    var stream: String
    var lossless: Bool
    var untouched: Bool
    var output: String?
    var lossyOutput: Bool? = nil   // e.g. Bluetooth re-encodes to AAC
    enum Grade { case pure, lossless, lossy, degraded }
    var grade: Grade {
        if lossyOutput == true { return .degraded }
        return lossless ? (untouched ? .pure : .lossless) : (untouched ? .lossy : .degraded)
    }
    var why: String {
        switch grade {
        case .pure: "Bit-perfect: the original lossless file, untouched."
        case .lossless: "Lossless all the way, but changed on the way."
        case .lossy: "Original file, but the file itself is lossy."
        case .degraded: lossyOutput == true ? "Bluetooth re-encodes the audio (lossy) before it reaches your ears." : "Converted to a lossy format on the way."
        }
    }
}

/// A speaker crate-hub runs (Google Cast) or a Spotify Connect device.
struct Zone: Decodable, Identifiable, Equatable {
    let id: String
    var name: String
    var kind: String
    var model: String?
    var volume: Double?
    var spotifyId: String?
    var source: String?
    var playing: Bool
    var time: Double
    var duration: Double
    var now: Song?
    var queue: [Song]?
    var index: Int?
    var quality: Quality?
    var icon: String {
        switch kind == "spotify" ? model ?? "" : "Speaker" {
        case "Computer": "laptopcomputer"
        case "Smartphone": "iphone"
        case "Tablet": "ipad"
        case "TV": "tv"
        default: "hifispeaker"
        }
    }
}
struct ZoneList: Decodable { var zones: [Zone]; var spotify: Bool }

struct SpPlaylist: Decodable, Identifiable, Hashable {
    let id: String
    var uri: String?
    var name: String
    var image: String?
    var count: Int?
    var owner: String?
    var tracks: [Song]?
}

/// Every hub command body; nil fields are left out.
struct Cmd: Encodable {
    struct Spotify: Encodable { var context: String?; var uris: [String]?; var offset: Int? }
    var songs: [Song]?
    var start: Int?
    var next: Bool?
    var index: Int?
    var t: Double?
    var v: Double?
    var spotify: Spotify?
}

struct Album: Decodable, Identifiable, Hashable {
    let id: String
    var name: String
    var artist: String?
    var artistId: String?
    var year: Int?
    var genre: String?
    var coverArt: String?
    var songCount: Int?
    var duration: Int?
    var playCount: Int?
    var created: String?
    var song: [Song]?
}

struct Artist: Decodable, Identifiable, Hashable {
    let id: String
    var name: String
    var albumCount: Int?
    var coverArt: String?
    var album: [Album]?
}

struct ArtistInfo: Decodable { var biography: String?; var largeImageUrl: String? }

struct Playlist: Codable, Identifiable, Hashable {
    let id: String
    var name: String
    var songCount: Int?
    var duration: Int?
    var comment: String?
    var coverArt: String?
    var entry: [Song]?
    var isSmart: Bool { id == Playlist.recent || comment?.localizedCaseInsensitiveContains("auto-playlist") ?? false }
    /// Built-in "Recently Added": every song, newest first (see Library.recentlyAdded).
    static let recent = "recent"
    /// Folders live in the name, "/"-separated (see mm_migrate.py).
    var parts: [String] { name.split(separator: "/").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty } }
    var leaf: String { parts.last ?? name }
}

struct SearchResult: Decodable { var song: [Song]?; var album: [Album]?; var artist: [Artist]? }

private struct Response: Decodable {
    struct Failure: Decodable { var code: Int; var message: String? }
    struct AlbumList: Decodable { var album: [Album]? }
    struct Artists: Decodable { struct Index: Decodable { var artist: [Artist] }; var index: [Index]? }
    struct Playlists: Decodable { var playlist: [Playlist]? }
    var status: String
    var error: Failure?
    var searchResult3: SearchResult?
    var albumList2: AlbumList?
    var album: Album?
    var artists: Artists?
    var artist: Artist?
    var artistInfo2: ArtistInfo?
    var playlists: Playlists?
    var playlist: Playlist?
}
private struct Envelope: Decodable {
    let r: Response
    enum CodingKeys: String, CodingKey { case r = "subsonic-response" }
}

struct Session: Codable, Equatable { var server: URL; var user: String; var salt: String; var token: String }

enum APIError: LocalizedError {
    case server(String), signedOut
    var errorDescription: String? {
        switch self { case .server(let m): m; case .signedOut: "Signed out" }
    }
}

enum API {
    nonisolated(unsafe) static var session: Session? = SessionStore.load()

    /// Navidrome's own login hands back a Subsonic token, so the password is never stored.
    static func login(server: URL, user: String, password: String) async throws -> Session {
        var req = URLRequest(url: server.appending(path: "auth/login"))
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try JSONEncoder().encode(["username": user, "password": password])
        let (data, resp) = try await URLSession.shared.data(for: req)
        let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else { throw APIError.server(code == 401 ? "Wrong username or password" : "Server said \(code)") }
        struct Login: Decodable { var username: String; var subsonicSalt: String; var subsonicToken: String }
        let l = try JSONDecoder().decode(Login.self, from: data)
        let s = Session(server: server, user: l.username, salt: l.subsonicSalt, token: l.subsonicToken)
        SessionStore.save(s)
        session = s
        return s
    }

    #if os(iOS)
    static let client = "crate-ios"
    #else
    static let client = "crate-mac"
    #endif

    static func logout() { SessionStore.delete(); session = nil }

    static func url(_ endpoint: String, _ params: [String: String] = [:]) -> URL? {
        guard let s = session else { return nil }
        var c = URLComponents(url: s.server.appending(path: "rest/\(endpoint)"), resolvingAgainstBaseURL: false)!
        let base = ["u": s.user, "t": s.token, "s": s.salt, "v": "1.16.1", "c": client, "f": "json"]
        c.queryItems = base.merging(params) { $1 }.map { URLQueryItem(name: $0.key, value: $0.value) }
        return c.url
    }

    private static func call(_ endpoint: String, _ params: [String: String] = [:]) async throws -> Response {
        guard let u = url(endpoint, params) else { throw APIError.signedOut }
        let (data, _) = try await URLSession.shared.data(from: u)
        let r = try JSONDecoder().decode(Envelope.self, from: data).r
        if r.status != "ok" { throw APIError.server(r.error?.message ?? endpoint) }
        return r
    }

    /// AVPlayer plays every format in the library, so always ask for the untouched file.
    static func stream(_ id: String) -> URL? { url("stream", ["id": id, "format": "raw"]) }
    static func cover(_ id: String?, size: Int = 300) -> URL? { id.flatMap { url("getCoverArt", ["id": $0, "size": String(size)]) } }

    static func allSongs() async throws -> [Song] {
        try await pages(500) { offset in
            try await call("search3", ["query": "", "songCount": "500", "songOffset": String(offset), "artistCount": "0", "albumCount": "0"]).searchResult3?.song ?? []
        }
    }
    static func allAlbums() async throws -> [Album] {
        try await pages(500) { try await call("getAlbumList2", ["type": "alphabeticalByName", "size": "500", "offset": String($0)]).albumList2?.album ?? [] }
    }
    static func albumList(_ type: String, size: Int = 20) async throws -> [Album] {
        try await call("getAlbumList2", ["type": type, "size": String(size)]).albumList2?.album ?? []
    }
    static func album(_ id: String) async throws -> Album {
        guard let a = try await call("getAlbum", ["id": id]).album else { throw APIError.server("Album not found") }
        return a
    }
    static func artists() async throws -> [Artist] { (try await call("getArtists").artists?.index ?? []).flatMap(\.artist) }
    static func artist(_ id: String) async throws -> (Artist, ArtistInfo?) {
        async let a = call("getArtist", ["id": id])
        async let info = try? call("getArtistInfo2", ["id": id])
        guard let artist = try await a.artist else { throw APIError.server("Artist not found") }
        return (artist, await info?.artistInfo2)
    }
    static func playlists() async throws -> [Playlist] { try await call("getPlaylists").playlists?.playlist ?? [] }
    static func playlist(_ id: String) async throws -> Playlist {
        if id == Playlist.recent { return await Library.shared.recentlyAdded() }
        guard let p = try await call("getPlaylist", ["id": id]).playlist else { throw APIError.server("Playlist not found") }
        return p
    }
    static func search(_ q: String) async throws -> SearchResult {
        try await call("search3", ["query": q, "songCount": "200", "albumCount": "30", "artistCount": "20"]).searchResult3 ?? SearchResult()
    }
    static func setRating(_ id: String, _ rating: Int) async throws { _ = try await call("setRating", ["id": id, "rating": String(rating)]) }
    static func scrobble(_ id: String, submission: Bool) async throws { _ = try await call("scrobble", ["id": id, "submission": String(submission)]) }

    // ---- crate-hub (zones + Spotify): served by the web app's nginx on :4540 under /hub ----------
    private static func hubURL(_ path: String) -> URL? {
        guard let s = session, var c = URLComponents(url: s.server, resolvingAgainstBaseURL: false) else { return nil }
        c.port = 4540   // ponytail: assumes the Crate web app runs on the Navidrome host; add a setting if that ever differs
        c.path = "/hub" + path.split(separator: "?").first.map(String.init)!
        var items = [URLQueryItem(name: "u", value: s.user), URLQueryItem(name: "t", value: s.token), URLQueryItem(name: "s", value: s.salt)]
        if let q = path.split(separator: "?", maxSplits: 1).dropFirst().first { items += URLComponents(string: "?" + q)?.queryItems ?? [] }
        c.queryItems = items
        return c.url
    }
    private static func hubSend(_ path: String, body: Data?) async throws -> Data {
        guard let u = hubURL(path) else { throw APIError.signedOut }
        var req = URLRequest(url: u)
        if let body { req.httpMethod = "POST"; req.httpBody = body; req.setValue("application/json", forHTTPHeaderField: "Content-Type") }
        let (data, resp) = try await URLSession.shared.data(for: req)
        if (resp as? HTTPURLResponse)?.statusCode != 200 {
            struct E: Decodable { var error: String }
            throw APIError.server((try? JSONDecoder().decode(E.self, from: data).error) ?? "Hub said \((resp as? HTTPURLResponse)?.statusCode ?? 0)")
        }
        return data
    }
    static func hub<T: Decodable>(_ path: String) async throws -> T { try JSONDecoder().decode(T.self, from: try await hubSend(path, body: nil)) }
    static func hubPost(_ path: String, _ body: Cmd) async throws { _ = try await hubSend(path, body: try JSONEncoder().encode(body)) }

    /// Fetch 4 pages at a time until a short page comes back.
    private static func pages<T>(_ size: Int, _ page: @escaping (Int) async throws -> [T]) async throws -> [T] {
        var out: [T] = []
        var offset = 0
        while true {
            let batch = try await withThrowingTaskGroup(of: (Int, [T]).self) { g in
                for i in 0..<4 { let o = offset + i * size; g.addTask { (i, try await page(o)) } }
                var r = [(Int, [T])](); for try await x in g { r.append(x) }
                return r.sorted { $0.0 < $1.0 }.map(\.1)
            }
            batch.forEach { out += $0 }
            if batch.contains(where: { $0.count < size }) { return out }
            offset += size * 4
        }
    }
}

/// The Subsonic token (never the password) in ~/Library/Application Support/Crate, readable only by you.
/// Not the Keychain: an ad-hoc signed app gets a new identity every build, so each update would
/// trigger a "Crate wants to use your keychain" prompt. Move to the Keychain if the app ever gets a real signing identity.
enum SessionStore {
    private static var file: URL {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Crate")
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        return dir.appending(path: "session.json")
    }
    static func save(_ s: Session) {
        guard let d = try? JSONEncoder().encode(s) else { return }
        FileManager.default.createFile(atPath: file.path, contents: d, attributes: [.posixPermissions: 0o600])
    }
    static func load() -> Session? { (try? Data(contentsOf: file)).flatMap { try? JSONDecoder().decode(Session.self, from: $0) } }
    static func delete() { try? FileManager.default.removeItem(at: file) }
}

func fmtTime(_ sec: Int?) -> String {
    let s = sec ?? 0, h = s / 3600, m = (s % 3600) / 60, r = s % 60
    return h > 0 ? String(format: "%d:%02d:%02d", h, m, r) : String(format: "%d:%02d", m, r)
}
func fmtLong(_ sec: Int) -> String {
    let h = sec / 3600, m = Int((Double(sec % 3600) / 60).rounded())
    return h > 0 ? "\(h) hr \(m) min" : "\(m) min"
}

/// Free text plus DJ filters: "bpm:120-128", "key:8A", "key:8", "rating:4". Same grammar as the web app.
func filterSongs(_ songs: [Song], _ q: String) -> [Song] {
    let tokens = q.lowercased().split(separator: " ").map(String.init)
    guard !tokens.isEmpty else { return songs }
    return songs.filter { s in
        tokens.allSatisfy { t in
            if let m = t.wholeMatch(of: /bpm:(\d+)(?:-(\d+))?/) {
                let lo = Int(m.1)!, hi = m.2.flatMap { Int($0) } ?? lo
                return (s.bpm ?? 0) >= lo && (s.bpm ?? 0) <= hi && s.bpm != nil && s.bpm != 0
            }
            if let m = t.wholeMatch(of: /key:(\d{1,2})([ab]?)/) {
                guard let k = s.key?.lowercased() else { return false }
                return Int(k.dropLast()) == Int(m.1) && (m.2.isEmpty || k.hasSuffix(m.2))
            }
            if let m = t.wholeMatch(of: /rating:(\d)/) { return (s.userRating ?? 0) >= Int(m.1)! }
            return "\(s.title) \(s.artist ?? "") \(s.album ?? "") \(s.genre ?? "")".lowercased().contains(t)
        }
    }
}
