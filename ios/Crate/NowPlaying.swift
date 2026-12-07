import AVKit
import SwiftUI

struct NowPlayingView: View {
    @State private var scrub: Double?
    @State private var vol: Double?
    @State private var queueOpen = false
    @State private var lyricsOpen = false
    @State private var adding: [Song]?
    @State private var drag: CGFloat = 0
    private var player = Player.shared

    var body: some View {
        let n = Now()
        let s = n.song
        VStack(spacing: 0) {
            if lyricsOpen, let s, n.isLibrary {
                LyricsView(song: s, time: n.time).frame(maxHeight: .infinity).padding(.top, 20)
            } else {
                Spacer(minLength: 12)
                // Swipe the cover for next / previous, like Apple Music.
                Artwork(id: s?.coverArt, url: s?.image.flatMap(URL.init(string:)), size: 1000, corner: 12)
                    .frame(maxWidth: 380)
                    .shadow(color: .black.opacity(0.55), radius: 30, y: 18)
                    .scaleEffect(n.playing ? 1 : 0.84)
                    .offset(x: drag).rotationEffect(.degrees(Double(drag) / 40))
                    .animation(.spring(duration: 0.5, bounce: 0.3), value: n.playing)
                    .padding(.horizontal, 6)
                    .gesture(DragGesture(minimumDistance: 20)
                        .onChanged { drag = $0.translation.width }
                        .onEnded { e in
                            if e.translation.width < -90 { player.next() } else if e.translation.width > 90 { player.prev() }
                            withAnimation(.spring(duration: 0.35)) { drag = 0 }
                        })
                Spacer(minLength: 20)
            }

            HStack(alignment: .center, spacing: 12) {
                VStack(alignment: .leading, spacing: 3) {
                    Text(s?.title ?? "Not playing").font(.serif(25, .medium)).foregroundStyle(Color.text1).lineLimit(2)
                    Button(s?.artist ?? (n.zone.map { "Nothing on \($0.name)" } ?? "Pick something to play")) {
                        if let a = s?.artistId, n.isLibrary { Router.shared.go(.artist(a)) }
                    }
                    .buttonStyle(.plain).font(.title3).foregroundStyle(Color.text2).lineLimit(1)
                }
                Spacer()
                if let s, n.isLibrary {
                    Menu {
                        if let a = s.albumId { Button("Go to Album", systemImage: "square.stack") { Router.shared.go(.album(a)) } }
                        if let a = s.artistId { Button("Go to Artist", systemImage: "music.mic") { Router.shared.go(.artist(a)) } }
                        Button("Add to Playlist…", systemImage: "music.note.list") { adding = [s] }
                        if s.bpm ?? 0 > 0, s.key != nil {
                            Button("Start Mix from Here", systemImage: "dial.medium") { player.mix(from: s) }
                        }
                        DownloadMenuItem(songs: [s])
                        if n.zone == nil {
                            Menu("Sleep Timer", systemImage: "moon.zzz") {
                                if player.sleepAt != nil || player.sleepAfterTrack { Button("Turn Off", role: .destructive) { player.sleep(minutes: nil) } }
                                Button("End of Track") { player.sleep(minutes: 0) }
                                ForEach([15, 30, 45, 60, 90], id: \.self) { m in Button("\(m) Minutes") { player.sleep(minutes: m) } }
                            }
                        }
                    } label: {
                        Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 40, height: 40)
                            .background(Circle().fill(Color.white.opacity(0.08)))
                    }
                    .foregroundStyle(Color.text1)
                }
            }

            if let s, n.isLibrary {
                HStack(spacing: 12) {
                    Stars(song: s, size: 17)
                    Spacer()
                    if let b = s.bpm, b > 0 {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            Text("\(b)").font(.callout.weight(.bold).monospacedDigit())
                            Text("BPM").font(.system(size: 9, weight: .semibold)).foregroundStyle(Color.text3)
                        }
                    }
                    KeyChip(key: s.key)
                }
                .padding(.top, 12)
            }

            VStack(spacing: 4) {
                Slider(value: Binding(get: { scrub ?? n.time }, set: { scrub = $0 }), in: 0...max(1, n.duration)) { editing in
                    if !editing, let v = scrub { player.seek(v); scrub = nil }
                }
                HStack {
                    Text(fmtTime(Int(scrub ?? n.time)))
                    Spacer()
                    Text("-" + fmtTime(Int(max(0, n.duration - (scrub ?? n.time)))))
                }
                .font(.caption.monospacedDigit()).foregroundStyle(Color.text3)
            }
            .padding(.top, 18)

            HStack {
                transport("shuffle", 20, player.shuffled ? "Shuffle on" : "Shuffle off") { player.toggleShuffle() }
                    .foregroundStyle(n.zone == nil && player.shuffled ? Color.amber : Color.text3)
                    .disabled(n.zone != nil)
                Spacer()
                transport("backward.fill", 30, "Previous") { player.prev() }
                Spacer()
                transport(n.playing ? "pause.fill" : "play.fill", 46, n.playing ? "Pause" : "Play") { player.toggle() }
                    .contentTransition(.symbolEffect(.replace))
                Spacer()
                transport("forward.fill", 30, "Next") { player.next() }
                Spacer()
                transport(player.repeatMode == .one ? "repeat.1" : "repeat", 20, "Repeat") { player.cycleRepeat() }
                    .foregroundStyle(n.zone == nil && player.repeatMode != .off ? Color.amber : Color.text3)
                    .disabled(n.zone != nil)
            }
            .foregroundStyle(Color.text1)
            .padding(.top, 10)
            .sensoryFeedback(.impact(weight: .medium), trigger: n.playing)

            if let q = n.quality { Chain(q: q).padding(.top, 14) }
            if let t = player.sleepAt, n.zone == nil {
                Label { Text(t, style: .timer) } icon: { Image(systemName: "moon.zzz.fill") }.font(.caption.monospacedDigit()).foregroundStyle(Color.amber).padding(.top, 6)
            } else if player.sleepAfterTrack, n.zone == nil {
                Label("Stops after this track", systemImage: "moon.zzz.fill").font(.caption).foregroundStyle(Color.amber).padding(.top, 6)
            }

            if let z = n.zone {
                HStack(spacing: 10) {
                    Image(systemName: "speaker.fill").font(.caption)
                    Slider(value: Binding(get: { vol ?? z.volume ?? 0 }, set: { vol = $0 }), in: 0...1) { editing in
                        if !editing, let v = vol { Zones.shared.send("volume", Cmd(v: v)); vol = nil }
                    }
                    Image(systemName: "speaker.wave.3.fill").font(.caption)
                }
                .foregroundStyle(Color.text3).padding(.top, 14)
            }

            HStack(spacing: 4) {
                ZonePicker()
                Spacer()
                transport("quote.bubble", 20, "Lyrics") { withAnimation(.spring(duration: 0.4)) { lyricsOpen.toggle() } }
                    .foregroundStyle(lyricsOpen ? Color.amber : Color.text3).disabled(!n.isLibrary).frame(width: 44)
                if n.zone == nil { RoutePicker().frame(width: 44, height: 44) }
                transport("list.bullet", 20, "Up Next") { queueOpen = true }.foregroundStyle(Color.text3).frame(width: 44)
            }
            .padding(.top, 14)
        }
        .padding(.horizontal, 28).padding(.bottom, 8)
        .background {
            ZStack {
                Color.bg
                LinearGradient(colors: [(Tint.color(s?.coverArt) ?? Color.bg3).opacity(0.7), Color.bg], startPoint: .top, endPoint: .bottom)
            }
            .ignoresSafeArea()
            .animation(.easeInOut(duration: 0.6), value: s?.coverArt)
        }
        .task(id: s?.coverArt) { await Tint.load(s?.coverArt) }
        .presentationDragIndicator(.visible)
        .sheet(isPresented: $queueOpen) { QueueView().presentationDetents([.medium, .large]) }
        .sheet(isPresented: Binding(get: { adding != nil }, set: { if !$0 { adding = nil } })) {
            AddToPlaylistView(songs: adding ?? []).environment(Library.shared)
        }
    }

    private func transport(_ icon: String, _ size: CGFloat, _ label: String, _ action: @escaping () -> Void) -> some View {
        Button(action: action) { Image(systemName: icon).font(.system(size: size)).frame(width: 56, height: 56).contentShape(Rectangle()) }
            .buttonStyle(.plain).accessibilityLabel(label)
    }
}

/// Up Next. Drag to reorder and swipe to remove (reordering is this iPhone only).
struct QueueView: View {
    @Environment(\.dismiss) private var dismiss
    private var player = Player.shared
    var body: some View {
        let z = Zones.shared.remote
        let q = z?.queue ?? player.queue
        let cur = z?.index ?? player.index
        NavigationStack {
            ScrollViewReader { proxy in
                List {
                    ForEach(Array(q.enumerated()), id: \.offset) { i, s in
                        Button { player.jump(i) } label: { TrackRow(song: Library.shared.song(s.id) ?? s, playing: i == cur) }
                            .buttonStyle(.plain)
                            .opacity(i < cur ? 0.45 : 1)
                            .id(i)
                    }
                    .onDelete { $0.sorted(by: >).forEach { player.remove(at: $0) } }
                    .onMove(perform: z == nil ? { player.move($0, to: $1) } : nil)
                    .listRowBackground(Color.clear)
                }
                .crateList()
                .onAppear { proxy.scrollTo(max(0, cur), anchor: .top) }
            }
            .overlay { if q.isEmpty { ContentUnavailableView("Nothing queued", systemImage: "list.bullet", description: Text("Play an album or playlist to fill this up.")) } }
            .navigationTitle(z.map { "Up Next on \($0.name)" } ?? "Up Next")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if z == nil && !q.isEmpty { ToolbarItem(placement: .topBarLeading) { EditButton() } }
                ToolbarItem(placement: .topBarTrailing) { Button("Done") { dismiss() } }
            }
        }
    }
}

/// Where the music plays: this iPhone, or a speaker crate-hub runs (Google Cast, Spotify Connect).
struct ZonePicker: View {
    private var zones = Zones.shared
    private var player = Player.shared
    var body: some View {
        let here = zones.remote
        Menu {
            Toggle(isOn: Binding(get: { here == nil }, set: { _ in zones.selected = "local" })) {
                Label("This iPhone · \(player.route.name)", systemImage: player.route.icon)
            }
            Section("Speakers") {
                ForEach(zones.zones) { z in
                    Toggle(isOn: Binding(get: { zones.selected == z.id }, set: { _ in pick(z) })) {
                        Label(z.name + (z.playing && z.now != nil ? "  ▶ \(z.now!.title)" : z.kind == "spotify" ? "  · Spotify" : ""), systemImage: z.icon)
                    }
                }
                if zones.zones.isEmpty { Text(zones.error ?? "Looking for speakers…") }
            }
        } label: {
            Label(here?.name ?? player.route.name, systemImage: here?.icon ?? player.route.icon)
                .font(.callout.weight(.medium)).lineLimit(1)
                .padding(.horizontal, 14).padding(.vertical, 9)
                .background(Capsule().fill(here != nil ? Color.amber.opacity(0.16) : Color.white.opacity(0.08)))
                .foregroundStyle(here != nil ? Color.amber : Color.text2)
        }
        .task { await zones.refresh() }
    }
    /// Moving to a speaker hands off what's playing here, like AirPlay would.
    private func pick(_ z: Zone) {
        let handoff = zones.remote == nil && player.playing && z.kind != "spotify" ? Array(player.queue.dropFirst(player.index)) : []
        if !handoff.isEmpty { player.toggle() }
        zones.selected = z.id
        if !handoff.isEmpty { player.play(handoff) }
    }
}

/// The system AirPlay / Bluetooth picker (AirPods, HomePod, Apple TV, car).
struct RoutePicker: UIViewRepresentable {
    func makeUIView(context: Context) -> AVRoutePickerView {
        let v = AVRoutePickerView()
        v.tintColor = UIColor(Color.text2)
        v.activeTintColor = UIColor(Color.amber)
        return v
    }
    func updateUIView(_ v: AVRoutePickerView, context: Context) {}
}
