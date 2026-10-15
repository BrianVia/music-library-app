import AVFoundation
import AppKit
import MediaPlayer
import Observation

/// One copy of every song, loaded once. Views resolve ids through it so ratings and play counts
/// changed anywhere show up everywhere.
@MainActor @Observable final class Library {
    var songs: [Song] = []
    private(set) var index: [String: Int] = [:]
    var playlists: [Playlist] = []
    var loading = true
    var error: String?

    func load() async {
        loading = true; error = nil
        do {
            async let s = API.allSongs()
            async let p = API.playlists()
            let (all, pls) = try await (s, p)
            songs = all
            index = Dictionary(all.enumerated().map { ($1.id, $0) }, uniquingKeysWith: { a, _ in a })
            playlists = pls
        } catch { self.error = error.localizedDescription }
        loading = false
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

@MainActor @Observable final class Player {
    static let shared = Player()
    enum Repeat: String { case off, all, one }

    private(set) var queue: [Song] = []
    private(set) var index = -1
    private(set) var playing = false
    var time: Double = 0
    private(set) var duration: Double = 0
    var volume: Float = 0.9 { didSet { av.volume = volume; UserDefaults.standard.set(volume, forKey: "volume") } }
    var repeatMode: Repeat = .off
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }

    private let av = AVPlayer()
    private var counted = false
    private var timeObserver: Any?
    var onPlayed: ((String) -> Void)?

    private init() {
        if UserDefaults.standard.object(forKey: "volume") != nil { volume = UserDefaults.standard.float(forKey: "volume") }
        av.volume = volume
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, (n.object as? AVPlayerItem) === self.av.currentItem else { return }
                self.next(auto: true)
            }
        }
        remoteCommands()
    }

    // ---- queue ----------------------------------------------------------------------------------
    func play(_ songs: [Song], from start: Int = 0) { queue = songs; load(start) }
    func shuffle(_ songs: [Song]) { play(songs.shuffled()) }
    func playNext(_ songs: [Song]) {
        guard current != nil else { return play(songs) }
        queue.insert(contentsOf: songs, at: index + 1)
    }
    func enqueue(_ songs: [Song]) { current == nil ? play(songs) : queue.append(contentsOf: songs) }
    func remove(at i: Int) {
        guard i != index, queue.indices.contains(i) else { return }
        queue.remove(at: i); if i < index { index -= 1 }
    }
    func jump(_ i: Int) { load(i) }
    func patch(_ id: String, _ change: (inout Song) -> Void) { for i in queue.indices where queue[i].id == id { change(&queue[i]) } }

    // ---- transport ------------------------------------------------------------------------------
    func toggle() {
        guard current != nil else { return }
        if av.currentItem == nil { return load(index) }
        playing ? av.pause() : av.play()
        playing.toggle(); nowPlaying()
    }
    func next(auto: Bool = false) {
        if auto && repeatMode == .one { return load(index) }
        if index + 1 < queue.count { return load(index + 1) }
        if repeatMode == .all && !queue.isEmpty { return load(0) }
        av.pause(); playing = false; nowPlaying()
    }
    func prev() {
        if time > 3 || index == 0 { return seek(0) }
        load(index - 1)
    }
    func seek(_ t: Double) {
        time = t
        av.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        nowPlaying()
    }
    func cycleRepeat() { repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off }

    private func load(_ i: Int) {
        guard queue.indices.contains(i), let url = API.stream(queue[i].id) else { return }
        index = i; counted = false; time = 0
        duration = Double(queue[i].duration ?? 0)
        av.replaceCurrentItem(with: AVPlayerItem(url: url))
        av.play(); playing = true
        let id = queue[i].id
        Task { try? await API.scrobble(id, submission: false) }
        nowPlaying(artwork: true)
    }

    /// "Now playing" on start; a counted play after half the track or 4 minutes, like Last.fm.
    private func tick(_ t: Double) {
        guard t.isFinite else { return }
        time = t
        if let d = av.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        guard let s = current, !counted, t > min(240, duration / 2), duration > 0 else { return }
        counted = true
        Task {
            do {
                try await API.scrobble(s.id, submission: true)
                Library.shared.update(s.id) { $0.playCount = ($0.playCount ?? 0) + 1 }
            } catch { counted = false }
        }
    }

    // ---- media keys + Control Center ------------------------------------------------------------
    private func remoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        c.togglePlayPauseCommand.addTarget { [weak self] _ in self?.toggle(); return .success }
        c.playCommand.addTarget { [weak self] _ in if self?.playing == false { self?.toggle() }; return .success }
        c.pauseCommand.addTarget { [weak self] _ in if self?.playing == true { self?.toggle() }; return .success }
        c.nextTrackCommand.addTarget { [weak self] _ in self?.next(); return .success }
        c.previousTrackCommand.addTarget { [weak self] _ in self?.prev(); return .success }
        c.changePlaybackPositionCommand.addTarget { [weak self] e in
            if let e = e as? MPChangePlaybackPositionCommandEvent { self?.seek(e.positionTime) }
            return .success
        }
    }
    private func nowPlaying(artwork: Bool = false) {
        let center = MPNowPlayingInfoCenter.default()
        guard let s = current else { center.nowPlayingInfo = nil; return }
        var info = center.nowPlayingInfo ?? [:]
        info[MPMediaItemPropertyTitle] = s.title
        info[MPMediaItemPropertyArtist] = s.artist
        info[MPMediaItemPropertyAlbumTitle] = s.album
        info[MPMediaItemPropertyPlaybackDuration] = duration
        info[MPNowPlayingInfoPropertyElapsedPlaybackTime] = time
        info[MPNowPlayingInfoPropertyPlaybackRate] = playing ? 1.0 : 0.0
        if artwork { info[MPMediaItemPropertyArtwork] = nil }
        center.nowPlayingInfo = info
        center.playbackState = playing ? .playing : .paused
        guard artwork, let url = API.cover(s.coverArt, size: 512) else { return }
        let id = s.id
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let img = NSImage(data: data), self.current?.id == id else { return }
            var i = center.nowPlayingInfo ?? [:]
            i[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            center.nowPlayingInfo = i
        }
    }
}

extension Library { static let shared = Library() }
