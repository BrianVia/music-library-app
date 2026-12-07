import SwiftUI

// ---- lyrics: synced lines follow the song, tap a line to jump there -------------------------------
struct LyricsView: View {
    let song: Song
    var time: Double
    @State private var lyrics: Lyrics?
    @State private var loaded = false
    var body: some View {
        let lines = lyrics?.line ?? []
        let synced = lyrics?.synced == true
        let now = synced ? lines.lastIndex { Double($0.start ?? 0) / 1000 <= time + 0.3 } : nil
        Group {
            if !loaded { ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity) }
            else if lines.isEmpty {
                Text("No lyrics found for this one.").font(.title3).foregroundStyle(Color.text3).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    ScrollView(showsIndicators: false) {
                        VStack(alignment: .leading, spacing: 18) {
                            ForEach(Array(lines.enumerated()), id: \.offset) { i, l in
                                Text(l.value.isEmpty ? "♪" : l.value)
                                    .font(.system(size: 26, weight: .bold))
                                    .foregroundStyle(Color.text1.opacity(!synced || i == now ? 1 : 0.32))
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .onTapGesture { if let s = l.start { Player.shared.seek(Double(s) / 1000) } }
                                    .animation(.easeOut(duration: 0.3), value: now)
                                    .id(i)
                            }
                        }
                        .padding(.vertical, 40)
                    }
                    .mask(LinearGradient(stops: [.init(color: .clear, location: 0), .init(color: .black, location: 0.08),
                                                 .init(color: .black, location: 0.85), .init(color: .clear, location: 1)], startPoint: .top, endPoint: .bottom))
                    .onAppear { if let now { proxy.scrollTo(now, anchor: UnitPoint(x: 0, y: 0.3)) } }
                    .onChange(of: now) { withAnimation(.easeInOut(duration: 0.5)) { proxy.scrollTo(now ?? 0, anchor: UnitPoint(x: 0, y: 0.3)) } }
                }
            }
        }
        .task(id: song.id) {
            loaded = false; lyrics = nil
            lyrics = await API.lyrics(song)
            loaded = true
        }
    }
}

// ---- add to playlist ---------------------------------------------------------------------------------
struct AddToPlaylistView: View {
    let songs: [Song]
    @Environment(\.dismiss) private var dismiss
    @Environment(Library.self) private var lib
    @State private var naming = false
    @State private var name = ""
    @State private var error: String?
    @State private var busy = false
    var body: some View {
        // Smart playlists are rules, not lists, so they can't take songs.
        let lists = lib.playlists.filter { !$0.isSmart }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
        NavigationStack {
            List {
                Button { naming = true } label: { Label("New Playlist…", systemImage: "plus").foregroundStyle(Color.amber) }
                    .listRowBackground(Color.clear)
                if let error { Text(error).foregroundStyle(.red.opacity(0.85)).listRowBackground(Color.clear) }
                ForEach(lists) { p in
                    Button { add(to: p) } label: {
                        HStack(spacing: 12) {
                            Artwork(id: p.coverArt, size: 120, corner: 4).frame(width: 40, height: 40)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.leaf).foregroundStyle(Color.text1).lineLimit(1)
                                if p.parts.count > 1 { Text(p.parts.dropLast().joined(separator: " / ")).font(.caption).foregroundStyle(Color.text3).lineLimit(1) }
                            }
                        }
                    }
                    .listRowBackground(Color.clear)
                }
            }
            .crateList()
            .disabled(busy)
            .navigationTitle(songs.count == 1 ? "Add “\(songs[0].title)”" : "Add \(songs.count) Songs")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .topBarTrailing) { Button("Cancel") { dismiss() } } }
            .alert("New Playlist", isPresented: $naming) {
                TextField("Name (use / for folders)", text: $name)
                Button("Create") { create() }
                Button("Cancel", role: .cancel) {}
            }
        }
    }
    private func add(to p: Playlist) {
        busy = true
        Task {
            do { try await API.updatePlaylist(p.id, add: songs.map(\.id)); await refresh(); dismiss() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    private func create() {
        let n = name.trimmingCharacters(in: .whitespaces)
        guard !n.isEmpty else { return }
        busy = true
        Task {
            do { _ = try await API.createPlaylist(n, songs: songs.map(\.id)); await refresh(); dismiss() }
            catch { self.error = error.localizedDescription }
            busy = false
        }
    }
    private func refresh() async { if let p = try? await API.playlists() { lib.playlists = p } }
}

// ---- Spotify (plays in the Spotify app or on a speaker, never inside Crate) ----------------------------
struct SpotifyView: View {
    let id: String
    @State private var playlist: SpPlaylist?
    @State private var error: String?
    @State private var filter = ""
    var body: some View {
        let songs = filterSongs(playlist?.tracks ?? [], filter)
        List {
            if let p = playlist {
                VStack(spacing: 8) {
                    Artwork(url: (p.image ?? p.tracks?.first?.image).flatMap(URL.init(string:)), size: 600, corner: 8).frame(width: 220, height: 220)
                        .shadow(color: .black.opacity(0.5), radius: 24, y: 14).padding(.bottom, 8)
                    Text("SPOTIFY" + (p.owner.map { " · BY \($0.uppercased())" } ?? "")).font(.system(size: 11, weight: .semibold)).kerning(1.5).foregroundStyle(Color.text2)
                    Text(p.name).font(.serif(28, .medium)).foregroundStyle(Color.text1).multilineTextAlignment(.center)
                    Text("\(p.tracks?.count ?? 0) tracks" + (Zones.shared.remote.map { " · plays on \($0.name)" } ?? " · plays in the Spotify app"))
                        .font(.footnote).foregroundStyle(Color.text3)
                    HStack(spacing: 12) {
                        Button { play(songs, 0) } label: { Label("Play", systemImage: "play.fill").pill(Color.amber, Color.amberInk) }.buttonStyle(.borderless)
                        Button { play(songs.shuffled(), 0) } label: { Label("Shuffle", systemImage: "shuffle").pill(Color.white.opacity(0.09), Color.text1) }.buttonStyle(.borderless)
                    }
                    .padding(.top, 10)
                    if let error { Text(error).font(.footnote).foregroundStyle(.red.opacity(0.85)).padding(.top, 6) }
                }
                .frame(maxWidth: .infinity).padding(.horizontal, 20).padding(.bottom, 12)
                .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                ForEach(Array(songs.enumerated()), id: \.offset) { i, s in
                    Button { play(songs, i) } label: { TrackRow(song: s) }.buttonStyle(.plain)
                }
                .listRowBackground(Color.clear)
            }
        }
        .crateList()
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, placement: .navigationBarDrawer, prompt: "Filter")
        .overlay { if playlist == nil { if let error { Text(error).foregroundStyle(Color.text3).padding() } else { ProgressView() } } }
        .task(id: id) {
            do { playlist = try await API.hub(id == "liked" ? "/spotify/liked" : "/spotify/playlist/\(id)") }
            catch { self.error = error.localizedDescription }
        }
    }
    private func play(_ list: [Song], _ i: Int) {
        error = nil
        Task {
            do {
                try await Zones.shared.playSpotify(uris: list.map(\.id), from: i)
                if let p = playlist, id != "liked" { Recents.note(Recent(spotify: true, id: p.id, name: p.name, uri: p.uri ?? "spotify:playlist:\(p.id)")) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

extension View {
    func pill(_ fill: Color, _ ink: Color) -> some View {
        font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12).background(Capsule().fill(fill)).foregroundStyle(ink)
    }
}

// ---- jump back in: playlists you played lately -----------------------------------------------------
struct RecentsShelf: View {
    @Environment(Library.self) private var lib
    var body: some View {
        let recents = Recents.all
        if !recents.isEmpty {
            VStack(alignment: .leading, spacing: 10) {
                Text("Jump back in").font(.serif(22, .medium)).foregroundStyle(Color.text1).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(recents, id: \.self) { r in
                            NavigationLink(value: r.spotify ? Route.spotify(r.id) : Route.playlist(r.id)) {
                                VStack(alignment: .leading, spacing: 6) {
                                    let cover = lib.playlists.first { $0.id == r.id }?.coverArt
                                    ZStack(alignment: .bottomTrailing) {
                                        Artwork(id: cover, size: 400, corner: 6)
                                        if r.spotify { Image(systemName: "dot.radiowaves.right").padding(6).background(Circle().fill(.black.opacity(0.6))).padding(6) }
                                    }
                                    Text(r.name.split(separator: "/").last.map(String.init) ?? r.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.text1).lineLimit(1)
                                    Text(r.spotify ? "Spotify" : "Playlist").font(.caption).foregroundStyle(Color.text3)
                                }
                                .frame(width: 130)
                            }
                            .buttonStyle(.plain)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .frame(height: 185)
            }
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }
}

/// Play/queue/download a whole album from its tile (long-press).
struct AlbumMenu: View {
    let album: Album
    var body: some View {
        Button("Play", systemImage: "play.fill") { with { Player.shared.play($0) } }
        Button("Shuffle", systemImage: "shuffle") { with { Player.shared.shuffle($0) } }
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { with { Player.shared.playNext($0) } }
        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { with { Player.shared.enqueue($0) } }
        Button("Add to Playlist…", systemImage: "music.note.list") { with { Router.shared.adding = $0 } }
        Button("Download", systemImage: "arrow.down.circle") { with { Downloads.shared.add($0) } }
        if let a = album.artistId { Button("Go to Artist", systemImage: "music.mic") { Router.shared.go(.artist(a)) } }
    }
    private func with(_ run: @escaping @MainActor ([Song]) -> Void) {
        Task { if let a = try? await API.album(album.id) { run(Library.shared.resolve(a.song ?? [])) } }
    }
}
