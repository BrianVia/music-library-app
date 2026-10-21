import AVFoundation
import AppKit
import CoreAudio
import MediaPlayer
import Observation
import os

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
    private var statusObserver: NSKeyValueObservation?
    private static let log = Logger(subsystem: "com.brianvia.crate", category: "remote")
    var onPlayed: ((String) -> Void)?

    private init() {
        if UserDefaults.standard.object(forKey: "volume") != nil { volume = UserDefaults.standard.float(forKey: "volume") }
        av.volume = volume
        av.audioOutputDeviceUniqueID = outputUID
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        NotificationCenter.default.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated {
                guard let self, (n.object as? AVPlayerItem) === self.av.currentItem else { return }
                self.next(auto: true)
            }
        }
        // AVPlayer can stop by itself (AirPods hop to the iPhone, output unplugged). Follow it, so the
        // next AirPods press plays instead of "pausing" something already paused.
        statusObserver = av.observe(\.timeControlStatus) { [weak self] av, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.current != nil, self.playing != (av.timeControlStatus != .paused) else { return }
                    self.playing.toggle(); self.nowPlaying()
                }
            }
        }
        remoteCommands()
    }

    // ---- queue ----------------------------------------------------------------------------------
    // Every command goes to the selected zone: this Mac (AVPlayer below) or a speaker crate-hub runs.
    private var zones: Zones { .shared }
    func play(_ songs: [Song], from start: Int = 0) {
        if let z = zones.remote, z.kind == "spotify" { zones.send("stop", to: z.id); zones.selected = "local" }
        // ponytail: a speaker gets the next 500 tracks from the one you picked; keeps the request small
        if zones.remote != nil { return zones.send("play", Cmd(songs: Array(songs.dropFirst(start).prefix(500)), start: 0)) }
        queue = songs; load(start)
    }
    func shuffle(_ songs: [Song]) { play(songs.shuffled()) }
    func playNext(_ songs: [Song]) {
        if zones.remote != nil { return zones.send("add", Cmd(songs: songs, next: true)) }
        guard current != nil else { return play(songs) }
        queue.insert(contentsOf: songs, at: index + 1)
    }
    func enqueue(_ songs: [Song]) {
        if zones.remote != nil { return zones.send("add", Cmd(songs: songs)) }
        current == nil ? play(songs) : queue.append(contentsOf: songs)
    }
    func remove(at i: Int) {
        if zones.remote != nil { return zones.send("remove", Cmd(index: i)) }
        guard i != index, queue.indices.contains(i) else { return }
        queue.remove(at: i); if i < index { index -= 1 }
    }
    func jump(_ i: Int) { zones.remote != nil ? zones.send("jump", Cmd(index: i)) : load(i) }
    func patch(_ id: String, _ change: (inout Song) -> Void) { for i in queue.indices where queue[i].id == id { change(&queue[i]) } }

    // ---- transport ------------------------------------------------------------------------------
    func toggle() {
        if zones.remote != nil { return zones.send("toggle") }
        guard current != nil else { return }
        if av.currentItem == nil { return load(index) }
        playing ? av.pause() : av.play()
        playing.toggle(); nowPlaying()
    }
    func next(auto: Bool = false) {
        if !auto, zones.remote != nil { return zones.send("next") }
        if auto && repeatMode == .one { return load(index) }
        if index + 1 < queue.count { return load(index + 1) }
        if repeatMode == .all && !queue.isEmpty { return load(0) }
        av.pause(); playing = false; nowPlaying()
    }
    func prev() {
        if zones.remote != nil { return zones.send("prev") }
        if time > 3 || index == 0 { return seek(0) }
        load(index - 1)
    }
    func seek(_ t: Double) {
        if zones.remote != nil { return zones.send("seek", Cmd(t: t)) }
        time = t
        av.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero)
        nowPlaying()
    }
    // ---- output device (AirPods, speakers…) for this Mac --------------------------------------------
    /// nil = follow the system default output.
    var outputUID: String? = UserDefaults.standard.string(forKey: "outputUID") {
        didSet { av.audioOutputDeviceUniqueID = outputUID; UserDefaults.standard.set(outputUID, forKey: "outputUID") }
    }
    /// What this Mac is doing to the current track, Roon-style.
    var quality: Quality? {
        guard let s = current else { return nil }
        let out = Outputs.shared.find(outputUID)
        var q = Quality(source: s.sourceLabel, stream: "Original file", lossless: s.lossless, untouched: true, output: out?.name ?? "This Mac")
        // Bit-perfect only matters for lossless files; resampling an MP3 isn't worth a warning.
        if s.lossless, let out, let rate = s.samplingRate, rate > 0, Int(out.rate) != rate {
            q.untouched = false; q.stream = "resampled to \((out.rate / 1000).formatted()) kHz"
        }
        if out?.bluetooth == true { q.lossyOutput = true; q.output = "\(out!.name) (Bluetooth)" }
        return q
    }

    /// Playing on whichever zone is selected (a speaker, or this Mac).
    var isPlaying: Bool { zones.remote?.playing ?? playing }

    func pauseLocal() { if playing { av.pause(); playing = false; nowPlaying() } }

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
        // AirPods presses, media keys and Control Center all land here. Logged so a press that "did nothing"
        // can be traced: log show --last 5m --predicate 'subsystem == "com.brianvia.crate"'
        func on(_ cmd: MPRemoteCommand, _ name: String, _ run: @escaping (Player) -> Void) {
            cmd.addTarget { [weak self] _ in
                Player.log.info("remote \(name, privacy: .public)")
                if let self { run(self) }
                return .success
            }
        }
        on(c.togglePlayPauseCommand, "toggle") { $0.toggle() }
        on(c.playCommand, "play") { if !$0.isPlaying { $0.toggle() } }
        on(c.pauseCommand, "pause") { if $0.isPlaying { $0.toggle() } }
        on(c.nextTrackCommand, "next") { $0.next() }
        on(c.previousTrackCommand, "prev") { $0.prev() }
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

    /// Spotify never plays inside Crate. On a speaker it plays there; on "This Mac" it plays through
    /// the Spotify app on this Mac (opened if needed), and that becomes the selected zone so the bar shows it.
    func playSpotify(uris: [String] = [], from: Int = 0, context: String? = nil) async throws {
        let body = Cmd(spotify: context != nil ? .init(context: context, offset: from) : .init(uris: Array(uris.dropFirst(from).prefix(500)), offset: 0))
        if remote == nil {
            Player.shared.pauseLocal()
            var app = thisMacSpotify
            if app == nil {
                NSWorkspace.shared.open(URL(string: "spotify:")!)
                for _ in 0..<20 where app == nil { try? await Task.sleep(for: .seconds(1)); await refresh(); app = thisMacSpotify }
            }
            guard let app else { throw APIError.server("Couldn't find the Spotify app on this Mac. Open Spotify once, then try again.") }
            selected = app.id
        }
        try await API.hubPost("/zones/\(selected.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? selected)/play", body)
        await refresh()
    }

    /// The Spotify Connect device that is this Mac's Spotify app ("Brian's MacBook Pro (2)" for "Brian's MacBook Pro").
    var thisMacSpotify: Zone? {
        let mine = zones.filter { $0.kind == "spotify" && $0.model == "Computer" }
        let host = (Host.current().localizedName ?? "").lowercased()
        return mine.first { !host.isEmpty && $0.name.lowercased().hasPrefix(host) } ?? (mine.count == 1 ? mine[0] : nil)
    }
}

/// Recently played playlists, for the Dock menu.
struct Recent: Codable, Hashable { var spotify: Bool; var id: String; var name: String; var uri: String? }
enum Recents {
    static var all: [Recent] { (UserDefaults.standard.data(forKey: "recents")).flatMap { try? JSONDecoder().decode([Recent].self, from: $0) } ?? [] }
    static func note(_ r: Recent) {
        let list = [r] + all.filter { $0.id != r.id }
        UserDefaults.standard.set(try? JSONEncoder().encode(Array(list.prefix(5))), forKey: "recents")
    }
}

// ---- this Mac's audio outputs (CoreAudio) ----------------------------------------------------------
struct AudioOut: Identifiable, Hashable {
    let id: String; let name: String; let transport: UInt32; let rate: Double
    var bluetooth: Bool { transport == kAudioDeviceTransportTypeBluetooth || transport == kAudioDeviceTransportTypeBluetoothLE }
    /// SF Symbol for the menu + player bar. ponytail: name-based guess; CoreAudio doesn't say "these are AirPods".
    var icon: String {
        let n = name.lowercased()
        if n.contains("airpods max") { return "airpodsmax" }
        if n.contains("airpods pro") { return "airpodspro" }
        if n.contains("airpods") { return "airpods" }
        if n.contains("beats") { return "beats.headphones" }
        if bluetooth || n.contains("headphone") { return "headphones" }
        if transport == kAudioDeviceTransportTypeHDMI || transport == kAudioDeviceTransportTypeDisplayPort { return "display" }
        if transport == kAudioDeviceTransportTypeAirPlay { return "airplayaudio" }
        if transport == kAudioDeviceTransportTypeBuiltIn { return "laptopcomputer" }
        return "hifispeaker"
    }
}
enum AudioOutputs {
    private static func address(_ sel: AudioObjectPropertySelector, _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func read<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ value: T) -> T? {
        var a = address(sel), v = value, size = UInt32(MemoryLayout<T>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }
    private static func string(_ d: AudioDeviceID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = address(sel), size = UInt32(MemoryLayout<CFString?>.size)
        var v: Unmanaged<CFString>?
        guard AudioObjectGetPropertyData(d, &a, 0, nil, &size, &v) == noErr, let v else { return nil }
        return v.takeRetainedValue() as String
    }
    /// Every device that can play sound, with its sample rate and whether it's Bluetooth.
    static func all() -> [AudioOut] {
        var a = address(kAudioHardwarePropertyDevices), size: UInt32 = 0
        let sys = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(sys, &a, 0, nil, &size) == noErr else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard AudioObjectGetPropertyData(sys, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids.compactMap { d in
            var s = address(kAudioDevicePropertyStreams, kAudioObjectPropertyScopeOutput), n: UInt32 = 0
            guard AudioObjectGetPropertyDataSize(d, &s, 0, nil, &n) == noErr, n > 0,
                  let uid = string(d, kAudioDevicePropertyDeviceUID), let name = string(d, kAudioObjectPropertyName),
                  !uid.hasPrefix("CADefaultDeviceAggregate") else { return nil }
            let t = read(d, kAudioDevicePropertyTransportType, UInt32(0)) ?? 0
            return AudioOut(id: uid, name: name, transport: t,
                            rate: read(d, kAudioDevicePropertyNominalSampleRate, Float64(0)) ?? 0)
        }
    }
    static var defaultUID: String? {
        read(AudioObjectID(kAudioObjectSystemObject), kAudioHardwarePropertyDefaultOutputDevice, AudioDeviceID(0)).flatMap { string($0, kAudioDevicePropertyDeviceUID) }
    }
}

/// Live list of this Mac's outputs. CoreAudio tells us when devices come and go (AirPods connect, a DAC unplugs…).
@MainActor @Observable final class Outputs {
    static let shared = Outputs()
    private(set) var list = AudioOutputs.all()
    private(set) var defaultUID = AudioOutputs.defaultUID
    private init() {
        for sel in [kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice] {
            var a = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
            AudioObjectAddPropertyListenerBlock(AudioObjectID(kAudioObjectSystemObject), &a, .main) { _, _ in
                MainActor.assumeIsolated { Outputs.shared.reload() }
            }
        }
    }
    private func reload() {
        list = AudioOutputs.all(); defaultUID = AudioOutputs.defaultUID
        // The picked device left (AirPods back in the case): fall back to the system output instead of going silent.
        if let uid = Player.shared.outputUID, !list.contains(where: { $0.id == uid }) { Player.shared.outputUID = nil }
    }
    /// The device playing for uid (nil = system default).
    func find(_ uid: String?) -> AudioOut? { let u = uid ?? defaultUID; return list.first { $0.id == u } }
}
