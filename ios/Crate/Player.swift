import AVFoundation
import MediaPlayer
import Network
import UIKit
import os

/// Plays on this iPhone or sends every command to the speaker crate-hub runs.
/// Same queue rules as the Mac player; the output side is AVAudioSession instead of CoreAudio.
/// Gapless: an AVQueuePlayer always holds the current track plus the next one, already buffering.
@MainActor @Observable final class Player {
    static let shared = Player()
    enum Repeat: String { case off, all, one }

    private(set) var queue: [Song] = []
    private(set) var index = -1
    private(set) var playing = false
    var time: Double = 0
    private(set) var duration: Double = 0
    var repeatMode: Repeat = .off { didSet { preloadNext() } }
    /// On: the rest of the queue is in random order; off puts the original order back.
    private(set) var shuffled = false
    private var unshuffled: [Song]?
    var current: Song? { queue.indices.contains(index) ? queue[index] : nil }
    /// Where this iPhone's sound comes out right now (speaker, AirPods, AirPlay, car…).
    private(set) var route = AudioRoute.current()
    /// How the current track reaches the phone.
    private(set) var delivery = Delivery.original
    enum Delivery { case original, downloaded, smaller }
    /// Sleep timer: pause at this time, or at the end of the current track.
    private(set) var sleepAt: Date?
    private(set) var sleepAfterTrack = false

    private let av = AVQueuePlayer()
    private var counted = false
    private var timeObserver: Any?
    private var statusObserver: NSKeyValueObservation?
    private static let log = Logger(subsystem: "com.brianvia.crate", category: "remote")

    private init() {
        try? AVAudioSession.sharedInstance().setCategory(.playback, mode: .default, policy: .longFormAudio)
        av.actionAtItemEnd = .advance
        timeObserver = av.addPeriodicTimeObserver(forInterval: CMTime(seconds: 0.25, preferredTimescale: 600), queue: .main) { [weak self] t in
            MainActor.assumeIsolated { self?.tick(t.seconds) }
        }
        let nc = NotificationCenter.default
        nc.addObserver(forName: AVPlayerItem.didPlayToEndTimeNotification, object: nil, queue: .main) { [weak self] n in
            MainActor.assumeIsolated { self?.ended(n.object as? AVPlayerItem) }
        }
        // A call or Siri pauses us; pick back up when iOS says it's fine to.
        nc.addObserver(forName: AVAudioSession.interruptionNotification, object: nil, queue: .main) { [weak self] n in
            let raw = n.userInfo?[AVAudioSessionInterruptionOptionKey] as? UInt ?? 0
            let ended = (n.userInfo?[AVAudioSessionInterruptionTypeKey] as? UInt) == AVAudioSession.InterruptionType.ended.rawValue
            MainActor.assumeIsolated {
                if ended, AVAudioSession.InterruptionOptions(rawValue: raw).contains(.shouldResume), self?.current != nil { self?.av.play() }
            }
        }
        nc.addObserver(forName: AVAudioSession.routeChangeNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { self?.route = AudioRoute.current() }
        }
        // AVPlayer stops by itself (AirPods out, headphones unplugged, a call). Follow it so the next press plays.
        statusObserver = av.observe(\.timeControlStatus) { [weak self] av, _ in
            DispatchQueue.main.async {
                MainActor.assumeIsolated {
                    guard let self, self.current != nil, self.playing != (av.timeControlStatus != .paused) else { return }
                    self.playing.toggle(); self.nowPlaying()
                }
            }
        }
        remoteCommands()
        restore()
    }

    // ---- queue: every command goes to the selected zone, this iPhone or a speaker -----------------
    private var zones: Zones { .shared }
    func play(_ songs: [Song], from start: Int = 0) {
        if let z = zones.remote, z.kind == "spotify" { zones.send("stop", to: z.id); zones.selected = "local" }
        // ponytail: a speaker gets the next 500 tracks from the one you picked; keeps the request small
        if zones.remote != nil { return zones.send("play", Cmd(songs: Array(songs.dropFirst(start).prefix(500)), start: 0)) }
        shuffled = false; unshuffled = nil
        Player.log.info("play \(songs.count) from \(start): \(songs.prefix(start + 4).dropFirst(start).map { "\($0.title) \($0.key ?? "-") \($0.bpm ?? 0)" }.joined(separator: " | "), privacy: .public)")
        queue = songs; load(start)
    }
    func shuffle(_ songs: [Song]) {
        play(songs.shuffled())
        if zones.remote == nil { shuffled = true; unshuffled = songs }
    }
    /// A harmonic run from this track (compatible keys, same tempo), DJ-style.
    func mix(from seed: Song) { play(Mix.from(seed, in: Library.shared.songs)) }
    func toggleShuffle() {
        guard zones.remote == nil, let cur = current else { return }
        if shuffled, let original = unshuffled {
            queue = original; index = original.firstIndex { $0.id == cur.id } ?? 0
            shuffled = false; unshuffled = nil
        } else {
            unshuffled = queue
            queue = [cur] + (queue[..<index] + queue[(index + 1)...]).shuffled(); index = 0
            shuffled = true
        }
        preloadNext()
    }
    func playNext(_ songs: [Song]) {
        if zones.remote != nil { return zones.send("add", Cmd(songs: songs, next: true)) }
        guard current != nil else { return play(songs) }
        queue.insert(contentsOf: songs, at: index + 1); unshuffled?.append(contentsOf: songs)
        preloadNext()
    }
    func enqueue(_ songs: [Song]) {
        if zones.remote != nil { return zones.send("add", Cmd(songs: songs)) }
        guard current != nil else { return play(songs) }
        queue.append(contentsOf: songs); unshuffled?.append(contentsOf: songs)
        preloadNext()
    }
    func remove(at i: Int) {
        if zones.remote != nil { return zones.send("remove", Cmd(index: i)) }
        guard i != index, queue.indices.contains(i) else { return }
        queue.remove(at: i); if i < index { index -= 1 }
        preloadNext()
    }
    /// Reorder Up Next (this iPhone only; the hub has no move command).
    func move(_ from: IndexSet, to: Int) {
        let cur = index
        var marked = queue.enumerated().map { ($0.offset == cur, $0.element) }
        marked.move(fromOffsets: from, toOffset: to)
        queue = marked.map(\.1)
        index = marked.firstIndex { $0.0 } ?? index
        preloadNext()
    }
    func jump(_ i: Int) { zones.remote != nil ? zones.send("jump", Cmd(index: i)) : load(i) }
    func patch(_ id: String, _ change: (inout Song) -> Void) { for i in queue.indices where queue[i].id == id { change(&queue[i]) } }

    // ---- transport ------------------------------------------------------------------------------
    var isPlaying: Bool { zones.remote?.playing ?? playing }
    func toggle() {
        if zones.remote != nil { return zones.send("toggle") }
        guard current != nil else { return }
        if av.currentItem == nil { return load(index, at: time) }
        if playing { av.pause() } else { activate(); av.play() }
        playing.toggle(); nowPlaying()
    }
    func pauseLocal() { if playing { av.pause(); playing = false; nowPlaying() } }
    func next() {
        if zones.remote != nil { return zones.send("next") }
        if let n = following(manual: true) { load(n) } else { av.pause(); playing = false; nowPlaying() }
    }
    func prev() {
        if zones.remote != nil { return zones.send("prev") }
        if time > 3 || index == 0 { return seek(0) }
        load(index - 1)
    }
    func seek(_ t: Double) {
        if zones.remote != nil { return zones.send("seek", Cmd(t: t)) }
        // Scrubbing to the very end means "next"; seeking there instead races the gapless hand-off.
        if duration > 0, t >= duration - 1 { return next() }
        time = t
        // Seek the item, not the player: a player seek that lands after the hand-off would hit the next track.
        av.currentItem?.seek(to: CMTime(seconds: t, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero, completionHandler: nil)
        nowPlaying()
    }
    func cycleRepeat() { repeatMode = repeatMode == .off ? .all : repeatMode == .all ? .one : .off }
    func mute() { av.isMuted = true }   // dev hooks: play silently on the build machine

    func sleep(minutes: Int?) {
        sleepAfterTrack = minutes == 0
        sleepAt = minutes.flatMap { $0 > 0 ? Date().addingTimeInterval(Double($0) * 60) : nil }
    }

    /// What this iPhone is doing to the current track, Roon-style.
    var quality: Quality? {
        guard let s = current else { return nil }
        var q = Quality(source: s.sourceLabel, stream: "Original file", lossless: s.lossless, untouched: true, output: route.name)
        switch delivery {
        case .smaller: q.untouched = false; q.stream = "MP3 320 kbps (data saver)"
        case .downloaded: q.stream = "Downloaded"
        case .original: break
        }
        // Bit-perfect only matters for lossless files; resampling an MP3 isn't worth a warning.
        if delivery != .smaller, s.lossless, let rate = s.samplingRate, rate > 0, route.rate > 0, Int(route.rate) != rate {
            q.untouched = false; q.stream = "resampled to \((route.rate / 1000).formatted()) kHz"
        }
        if route.bluetooth { q.lossyOutput = true; q.output = "\(route.name) (Bluetooth)" }
        return q
    }

    private func activate() { try? AVAudioSession.sharedInstance().setActive(true) }

    /// The index that plays after the current one. A press of Next skips past repeat-one.
    private func following(manual: Bool = false) -> Int? {
        if !manual && repeatMode == .one { return index }
        if index + 1 < queue.count { return index + 1 }
        return repeatMode == .all && !queue.isEmpty ? 0 : nil
    }

    private func item(_ i: Int) -> AVPlayerItem? { source(queue[i]).map { AVPlayerItem(url: $0.0) } }

    private func load(_ i: Int, at start: Double = 0, autoplay: Bool = true) {
        guard queue.indices.contains(i), let it = item(i) else { return }
        av.removeAllItems(); av.insert(it, after: nil)
        if start > 0 { av.seek(to: CMTime(seconds: start, preferredTimescale: 600)) }
        became(i, start: start)
        if autoplay { activate(); av.play(); playing = true; scrobbleNow() } else { playing = false }
        preloadNext()
    }

    /// Keep exactly one track queued behind the current one so it starts without a gap.
    private func preloadNext() {
        guard av.currentItem != nil else { return }
        for it in av.items().dropFirst() { av.remove(it) }
        if let n = following(), let it = item(n) { av.insert(it, after: av.currentItem) }
    }

    /// AVQueuePlayer has already moved on to the preloaded track; catch our state up.
    private func ended(_ finished: AVPlayerItem?) {
        guard let finished, current != nil else { return }
        // The end notice can land before the queue advances. Wait a beat so we never tear out the
        // buffered next track (that left the new song "playing" at 0:00).
        DispatchQueue.main.async { MainActor.assumeIsolated { self.advanced(past: finished) } }
    }
    private func advanced(past finished: AVPlayerItem) {
        if av.currentItem === finished { av.advanceToNextItem() }
        guard let n = following() else { playing = false; av.removeAllItems(); return nowPlaying() }
        became(n, start: 0)
        if av.currentItem == nil, let it = item(n) { av.insert(it, after: nil) }   // nothing was preloaded
        if sleepAfterTrack { sleepAfterTrack = false; av.pause(); playing = false }
        else { av.play(); scrobbleNow() }
        // Only top up the track after this one; the current one is already buffered and playing.
        if av.items().count < 2, let m = following(), let it = item(m) { av.insert(it, after: av.currentItem) }
    }

    private func became(_ i: Int, start: Double) {
        Player.log.info("track \(i): \(self.queue[i].title, privacy: .public)")
        index = i; counted = false; time = start
        delivery = source(queue[i])?.1 ?? .original
        duration = Double(queue[i].duration ?? 0)
        nowPlaying(artwork: true)
    }
    private func scrobbleNow() {
        guard let id = current?.id else { return }
        Task { try? await API.scrobble(id, submission: false) }
    }

    /// The downloaded file if there is one; else the untouched original, or a smaller MP3 on cellular with data saver on.
    private func source(_ s: Song) -> (URL, Delivery)? {
        if let f = Downloads.shared.file(s.id) { return (f, .downloaded) }
        if Net.shared.saving, s.lossless || (s.bitRate ?? 0) > 320, let u = API.url("stream", ["id": s.id, "format": "mp3", "maxBitRate": "320"]) { return (u, .smaller) }
        return API.stream(s.id).map { ($0, .original) }
    }

    /// "Now playing" on start; a counted play after half the track or 4 minutes, like Last.fm.
    private func tick(_ t: Double) {
        if let s = sleepAt, Date() >= s { sleepAt = nil; pauseLocal() }
        guard t.isFinite, av.currentItem != nil else { return }
        time = t
        if let d = av.currentItem?.duration.seconds, d.isFinite, d > 0 { duration = d }
        guard playing, let s = current, !counted, t > min(240, duration / 2), duration > 0 else { return }
        counted = true
        Task {
            do {
                try await API.scrobble(s.id, submission: true)
                Library.shared.update(s.id) { $0.playCount = ($0.playCount ?? 0) + 1 }
            } catch { counted = false }   // ponytail: offline plays aren't counted; queue them if that matters
        }
    }

    // ---- survive iOS killing the app: keep the queue and spot ------------------------------------
    private struct Saved: Codable { var queue: [Song]; var index: Int; var time: Double; var repeatMode: String }
    func save() {
        guard current != nil else { return UserDefaults.standard.removeObject(forKey: "player") }
        // ponytail: 2,000 tracks around the current one keeps UserDefaults small; a file if queues get huge
        let lo = max(0, index - 500), hi = min(queue.count, lo + 2000)
        let s = Saved(queue: Array(queue[lo..<hi]), index: index - lo, time: time, repeatMode: repeatMode.rawValue)
        UserDefaults.standard.set(try? JSONEncoder().encode(s), forKey: "player")
    }
    private func restore() {
        guard let d = UserDefaults.standard.data(forKey: "player"), let s = try? JSONDecoder().decode(Saved.self, from: d) else { return }
        queue = s.queue; repeatMode = Repeat(rawValue: s.repeatMode) ?? .off
        index = s.index; time = s.time; duration = Double(current?.duration ?? 0)
        nowPlaying(artwork: true)
    }

    // ---- lock screen, Control Center, AirPods, CarPlay's Now Playing -------------------------------
    private func remoteCommands() {
        let c = MPRemoteCommandCenter.shared()
        // log stream --predicate 'subsystem == "com.brianvia.crate"' shows each press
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
        guard artwork, let url = API.cover(s.coverArt, size: 600) else { return }
        let id = s.id
        Task {
            guard let (data, _) = try? await URLSession.shared.data(from: url), let img = UIImage(data: data), self.current?.id == id else { return }
            var i = center.nowPlayingInfo ?? [:]
            i[MPMediaItemPropertyArtwork] = MPMediaItemArtwork(boundsSize: img.size) { _ in img }
            center.nowPlayingInfo = i
        }
    }
}

/// The current output, from AVAudioSession. ponytail: name-based AirPods guess; iOS doesn't say "these are AirPods Pro".
struct AudioRoute: Equatable {
    var name: String
    var bluetooth: Bool
    var rate: Double
    var icon: String

    static func current() -> AudioRoute {
        let s = AVAudioSession.sharedInstance()
        guard let o = s.currentRoute.outputs.first else { return AudioRoute(name: "iPhone", bluetooth: false, rate: s.sampleRate, icon: "iphone") }
        let n = o.portName.lowercased()
        let bt = [.bluetoothA2DP, .bluetoothLE, .bluetoothHFP].contains(o.portType)
        let icon: String = if n.contains("airpods max") { "airpods.max" } else if n.contains("airpods pro") { "airpods.pro" }
            else if n.contains("airpods") { "airpods" } else if n.contains("beats") { "beats.headphones" }
            else {
                switch o.portType {
                case .builtInSpeaker, .builtInReceiver: "iphone"
                case .airPlay: "airplay.audio"
                case .carAudio: "car"
                case .HDMI: "tv"
                case .headphones, .bluetoothA2DP, .bluetoothLE, .bluetoothHFP: "headphones"
                default: "hifispeaker"
                }
            }
        return AudioRoute(name: o.portType == .builtInSpeaker ? "iPhone speaker" : o.portName, bluetooth: bt, rate: s.sampleRate, icon: icon)
    }
}

/// Cellular (or Low Data Mode) + the data saver setting = stream smaller files.
@MainActor @Observable final class Net {
    static let shared = Net()
    private(set) var expensive = false
    private let monitor = NWPathMonitor()
    var saving: Bool { expensive && UserDefaults.standard.bool(forKey: "dataSaver") }
    private init() {
        monitor.pathUpdateHandler = { p in
            let e = p.isExpensive || p.isConstrained
            DispatchQueue.main.async { MainActor.assumeIsolated { Net.shared.expensive = e } }
        }
        monitor.start(queue: .global(qos: .utility))
    }
}
