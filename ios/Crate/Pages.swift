import SwiftUI

// ---- home ---------------------------------------------------------------------------------------
struct HomeView: View {
    @Environment(Library.self) private var lib
    @State private var shelves: [String: [Album]] = [:]
    var body: some View {
        let hour = Calendar.current.component(.hour, from: .now)
        let greeting = hour < 5 ? "Late night" : hour < 12 ? "Morning" : hour < 18 ? "Afternoon" : "Evening"
        let loved = lib.songs.filter { ($0.userRating ?? 0) >= 4 }.sorted { ($0.userRating!, $0.playCount ?? 0) > ($1.userRating!, $1.playCount ?? 0) }
        List {
            HStack(spacing: 10) {
                Record(size: 30, spinning: Player.shared.isPlaying)
                Text("\(greeting), Brian.").font(.serif(34)).foregroundStyle(Color.text1)
            }
            .padding(.top, 8)
            .listRowBackground(Color.clear).listRowSeparator(.hidden)
            RecentsShelf()
            Shelf(title: "Recently played", albums: shelves["recent"])
            Shelf(title: "On heavy rotation", albums: shelves["frequent"])
            Shelf(title: "Recently added", albums: shelves["newest"])
            Shelf(title: "Pulled from the crates", albums: shelves["random"])
            Section {
                if lib.loading { ProgressView("Reading your library…").frame(maxWidth: .infinity).padding().listRowBackground(Color.clear) }
                else { Tracks(songs: Array(loved.prefix(100))) }
            } header: {
                HStack(alignment: .firstTextBaseline) {
                    Text("Five and four stars").font(.serif(22, .medium)).foregroundStyle(Color.text1)
                    Text("\(loved.count)").font(.footnote).foregroundStyle(Color.text3)
                    Spacer()
                    Button("Shuffle", systemImage: "shuffle") { Player.shared.shuffle(loved) }.font(.footnote.weight(.semibold)).disabled(loved.isEmpty)
                }
                .textCase(nil)
            }
            if let e = lib.error { Text(e).foregroundStyle(.red.opacity(0.8)).listRowBackground(Color.clear) }
        }
        .crateList()
        .toolbar(.hidden, for: .navigationBar)
        .refreshable { await load(force: true); await lib.load() }
        .task { await load() }
    }
    private func load(force: Bool = false) async {
        for t in ["recent", "frequent", "newest", "random"] where force || shelves[t] == nil {
            if let a = try? await API.albumList(t, size: 18) { shelves[t] = a }
        }
    }
}

// ---- library ------------------------------------------------------------------------------------
struct LibraryView: View {
    var onSignOut: () -> Void
    @Environment(Library.self) private var lib
    @AppStorage("dataSaver") private var dataSaver = false
    @State private var confirmSignOut = false
    var body: some View {
        List {
            Section {
                link(.playlists, "Playlists", "music.note.list", lib.playlists.count)
                link(.albums, "Albums", "square.stack", nil)
                link(.artists, "Artists", "music.mic", nil)
                link(.songs, "Songs", "music.note", lib.songs.count)
                link(.downloads, "Downloaded", "arrow.down.circle", Downloads.shared.files.count)
            }
            .listRowBackground(Color.clear)
            if Zones.shared.spotifyLinked {
                Section("Spotify") {
                    NavigationLink(value: Route.spotify("liked")) { Label("Liked Songs", systemImage: "heart.fill") }
                    ForEach(Zones.shared.spotifyPlaylists) { p in
                        NavigationLink(value: Route.spotify(p.id)) {
                            HStack(spacing: 12) {
                                Artwork(url: p.image.flatMap(URL.init(string:)), size: 120, corner: 4).frame(width: 40, height: 40)
                                Text(p.name).lineLimit(1)
                            }
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
            Section("Settings") {
                Toggle(isOn: $dataSaver) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Data saver on cellular")
                        Text("Streams lossless files as MP3 320 when on cellular or Low Data Mode. Downloads stay original.")
                            .font(.caption).foregroundStyle(Color.text3)
                    }
                }
                LabeledContent("Server", value: API.session?.server.absoluteString ?? "")
                Button("Sign Out", role: .destructive) { confirmSignOut = true }
            }
            .listRowBackground(Color.clear)
        }
        .crateList()
        .navigationTitle("Library")
        .confirmationDialog("Sign out of Crate?", isPresented: $confirmSignOut, titleVisibility: .visible) {
            Button("Sign Out", role: .destructive, action: onSignOut)
        }
    }
    private func link(_ r: Route, _ title: String, _ icon: String, _ count: Int?) -> some View {
        NavigationLink(value: r) {
            Label { Text(title).font(.title3) } icon: { Image(systemName: icon).foregroundStyle(Color.amber) }
                .badge(count ?? 0)
        }
        .padding(.vertical, 4)
    }
}

// ---- playlists (folders live in the name, "/"-separated) ---------------------------------------
struct PlaylistsView: View {
    let path: String
    @Environment(Library.self) private var lib
    var body: some View {
        let folder = find(Folder.tree(lib.playlists), path.split(separator: "/").map(String.init)[...])
        List {
            if path.isEmpty {
                NavigationLink(value: Route.playlist(Playlist.recent)) { Label("Recently Added", systemImage: "sparkles") }
                    .listRowBackground(Color.clear)
            }
            ForEach(folder?.folders ?? []) { f in
                NavigationLink(value: Route.folder(f.path)) {
                    Label { Text(f.name) } icon: { Image(systemName: "folder.fill").foregroundStyle(Color.amber.opacity(0.85)) }.badge(f.count)
                }
                .listRowBackground(Color.clear)
            }
            ForEach(folder?.lists ?? []) { p in
                NavigationLink(value: Route.playlist(p.id)) {
                    HStack(spacing: 12) {
                        Artwork(id: p.coverArt, size: 120, corner: 4).frame(width: 46, height: 46)
                        VStack(alignment: .leading, spacing: 1) {
                            HStack(spacing: 4) {
                                if p.isSmart { Image(systemName: "sparkles").font(.caption).foregroundStyle(Color.amber) }
                                Text(p.leaf).foregroundStyle(Color.text1).lineLimit(1)
                            }
                            Text("\(p.songCount ?? 0) songs · \(fmtLong(p.duration ?? 0))").font(.caption).foregroundStyle(Color.text3)
                        }
                    }
                }
                .listRowBackground(Color.clear)
            }
        }
        .crateList()
        .navigationTitle(folder?.name.isEmpty == false ? folder!.name : "Playlists")
        .overlay { if lib.loading && lib.playlists.isEmpty { ProgressView() } }
    }
    private func find(_ f: Folder, _ rest: ArraySlice<String>) -> Folder? {
        guard let head = rest.first else { return f }
        return f.folders.first { $0.name == head }.flatMap { find($0, rest.dropFirst()) }
    }
}

struct PlaylistView: View {
    let id: String
    @Environment(Library.self) private var lib
    @State private var list: Playlist?
    @State private var error: String?
    @State private var filter = ""
    var body: some View {
        let songs = lib.resolve(list?.entry ?? [])
        let shown = filterSongs(songs, filter)
        List {
            if let p = list {
                Header(cover: p.coverArt ?? songs.first?.coverArt, kicker: p.isSmart ? "Smart playlist" : "Playlist",
                       crumbs: p.parts.dropLast().joined(separator: " / ").nilIfEmpty, title: p.leaf,
                       meta: "\(songs.count) songs · \(fmtLong(songs.reduce(0) { $0 + ($1.duration ?? 0) }))") {
                    PlayActions(songs: shown, recent: Recent(spotify: false, id: p.id, name: p.leaf))
                }
                // Removal goes by position in the full list, so it's off while filtering.
                Tracks(songs: shown, recent: Recent(spotify: false, id: p.id, name: p.leaf),
                       onRemove: p.isSmart || !filter.isEmpty ? nil : { i in remove(at: i) })
            }
        }
        .crateList()
        .navigationBarTitleDisplayMode(.inline)
        .searchable(text: $filter, placement: .navigationBarDrawer, prompt: "Filter · bpm:124-128 · key:8A · rating:4")
        .overlay {
            if let error { Failed(message: error) { await load() } }
            else if list == nil { ProgressView() }
        }
        .task { if list == nil { await load() } }
    }
    private func load() async {
        error = nil
        do { list = try await API.playlist(id) } catch { self.error = error.localizedDescription }
    }
    private func remove(at i: Int) {
        list?.entry?.remove(at: i)
        Task {
            do { try await API.updatePlaylist(id, removeAt: [i]) } catch { self.error = error.localizedDescription; await load() }
        }
    }
}

// ---- albums -------------------------------------------------------------------------------------
@MainActor enum Cache { static var albums: [Album]?; static var artists: [Artist]? }

struct AlbumsView: View {
    @State private var albums = Cache.albums
    @State private var error: String?
    @State private var filter = ""
    @AppStorage("albumSort") private var sort = "added"
    static let sorts: [(String, String, (Album, Album) -> Bool)] = [
        ("added", "Recently Added", { ($0.created ?? "") > ($1.created ?? "") }),
        ("name", "Title", { $0.name.localizedStandardCompare($1.name) == .orderedAscending }),
        ("artist", "Artist", { ($0.artist ?? "").localizedStandardCompare($1.artist ?? "") == .orderedAscending }),
        ("year", "Year", { ($0.year ?? 0) > ($1.year ?? 0) }),
        ("plays", "Most Played", { ($0.playCount ?? 0) > ($1.playCount ?? 0) }),
    ]
    var body: some View {
        let q = filter.lowercased()
        let by = Self.sorts.first { $0.0 == sort }?.2 ?? Self.sorts[0].2
        let shown = (albums ?? []).filter { q.isEmpty || "\($0.name) \($0.artist ?? "")".lowercased().contains(q) }.sorted(by: by)
        ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                ForEach(shown) { AlbumTile(album: $0) }
            }
            .padding(.horizontal, 16).padding(.bottom, 20)
        }
        .background(Color.bg)
        .navigationTitle("Albums")
        .searchable(text: $filter, prompt: "Albums")
        .toolbar {
            Menu {
                Picker("Sort", selection: $sort) { ForEach(Self.sorts, id: \.0) { Text($0.1).tag($0.0) } }
            } label: { Image(systemName: "arrow.up.arrow.down") }
        }
        .overlay {
            if let error { Failed(message: error) { await load() } }
            else if albums == nil { ProgressView("Loading albums…") }
        }
        .task { if albums == nil { await load() } }
    }
    private func load() async {
        error = nil
        do { albums = try await API.allAlbums(); Cache.albums = albums } catch { self.error = error.localizedDescription }
    }
}

struct AlbumView: View {
    let id: String
    @Environment(Library.self) private var lib
    @State private var album: Album?
    @State private var error: String?
    var body: some View {
        let songs = lib.resolve(album?.song ?? [])
        let discs = Set(songs.map { $0.discNumber ?? 1 }).sorted()
        List {
            if let a = album {
                Header(cover: a.coverArt, kicker: "Album", title: a.name, subtitle: a.artist,
                       meta: [a.year.map(String.init), a.genre, "\(songs.count) songs", fmtLong(a.duration ?? 0)].compactMap { $0 }.joined(separator: " · ")) {
                    PlayActions(songs: songs)
                }
                if let artistId = a.artistId {
                    Button("More by \(a.artist ?? "this artist")") { Router.shared.go(.artist(artistId)) }
                        .font(.footnote.weight(.semibold)).frame(maxWidth: .infinity).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if discs.count > 1 {
                    ForEach(discs, id: \.self) { d in
                        Section("Disc \(d)") { Tracks(songs: songs.filter { ($0.discNumber ?? 1) == d }, numbered: true) }
                    }
                } else {
                    Tracks(songs: songs, numbered: true)
                }
            }
        }
        .crateList()
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let error { Failed(message: error) { await load() } }
            else if album == nil { ProgressView() }
        }
        .task { if album == nil { await load() } }
    }
    private func load() async {
        error = nil
        do { album = try await API.album(id) } catch { self.error = error.localizedDescription }
    }
}

// ---- artists ------------------------------------------------------------------------------------
struct ArtistsView: View {
    @State private var artists = Cache.artists
    @State private var error: String?
    @State private var filter = ""
    var body: some View {
        let q = filter.lowercased()
        let shown = (artists ?? []).filter { q.isEmpty || $0.name.lowercased().contains(q) }
        let groups = Dictionary(grouping: shown) { a -> String in
            let c = a.name.first.map { String($0).uppercased() } ?? "#"
            return c.rangeOfCharacter(from: .letters) != nil ? c : "#"
        }
        List {
            ForEach(groups.keys.sorted(), id: \.self) { letter in
                Section(letter) { ForEach(groups[letter]!) { ArtistRow(artist: $0) } }
                    .sectionIndexLabel(letter)
            }
        }
        .crateList()
        .listSectionIndexVisibility(.visible)
        .navigationTitle("Artists")
        .searchable(text: $filter, prompt: "Artists")
        .overlay {
            if let error { Failed(message: error) { await load() } }
            else if artists == nil { ProgressView("Loading artists…") }
        }
        .task { if artists == nil { await load() } }
    }
    private func load() async {
        error = nil
        do { artists = try await API.artists(); Cache.artists = artists } catch { self.error = error.localizedDescription }
    }
}

struct ArtistView: View {
    let id: String
    @Environment(Library.self) private var lib
    @State private var artist: Artist?
    @State private var info: ArtistInfo?
    @State private var error: String?
    @State private var bioOpen = false
    var body: some View {
        let songs = lib.songs.filter { $0.artistId == id }
        let top = songs.sorted { ($0.playCount ?? 0, $0.userRating ?? 0) > ($1.playCount ?? 0, $1.userRating ?? 0) }.prefix(10)
        let albums = (artist?.album ?? []).sorted { ($0.year ?? 0) > ($1.year ?? 0) }
        List {
            if let a = artist {
                Header(cover: a.coverArt, kicker: "Artist", title: a.name, meta: "\(albums.count) albums · \(songs.count) songs", round: true) {
                    PlayActions(songs: songs)
                }
                if let bio = info?.biography?.strippingTags, !bio.isEmpty {
                    Text(bio).font(.callout).foregroundStyle(Color.text2).lineLimit(bioOpen ? nil : 3)
                        .onTapGesture { withAnimation { bioOpen.toggle() } }
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                if !top.isEmpty { Section { Tracks(songs: Array(top)) } header: { heading("Top tracks") } }
                if !albums.isEmpty {
                    Section {
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 150), spacing: 16)], spacing: 20) {
                            ForEach(albums) { AlbumTile(album: $0) }
                        }
                        .padding(.vertical, 8)
                        .listRowBackground(Color.clear).listRowSeparator(.hidden)
                    } header: { heading("Albums") }
                }
            }
        }
        .crateList()
        .navigationBarTitleDisplayMode(.inline)
        .overlay {
            if let error { Failed(message: error) { await load() } }
            else if artist == nil { ProgressView() }
        }
        .task { if artist == nil { await load() } }
    }
    private func heading(_ t: String) -> some View { Text(t).font(.serif(22, .medium)).foregroundStyle(Color.text1).textCase(nil) }
    private func load() async {
        error = nil
        do { (artist, info) = try await API.artist(id) } catch { self.error = error.localizedDescription }
    }
}

// ---- songs: the whole library, DJ filters included ---------------------------------------------
struct SongsView: View {
    @Environment(Library.self) private var lib
    @State private var filter = ""
    @AppStorage("songSort") private var sort = "added"
    static let sorts: [(String, String, (Song, Song) -> Bool)] = [
        ("added", "Recently Added", { ($0.created ?? "") > ($1.created ?? "") }),
        ("title", "Title", { $0.title.localizedStandardCompare($1.title) == .orderedAscending }),
        ("artist", "Artist", { $0.sArtist.localizedStandardCompare($1.sArtist) == .orderedAscending }),
        ("bpm", "BPM", { $0.sBpm < $1.sBpm }),
        ("key", "Key", { $0.sKey < $1.sKey }),
        ("rating", "Rating", { $0.sRating > $1.sRating }),
        ("plays", "Most Played", { $0.sPlays > $1.sPlays }),
    ]
    var body: some View {
        let by = Self.sorts.first { $0.0 == sort }?.2 ?? Self.sorts[0].2
        let shown = filterSongs(lib.songs, filter).sorted(by: by)
        List {
            Section {
                Tracks(songs: shown)
            } header: {
                Text("\(shown.count.formatted()) songs").font(.footnote).foregroundStyle(Color.text3).textCase(nil)
            }
        }
        .crateList()
        .navigationTitle("Songs")
        .searchable(text: $filter, prompt: "Title, artist · bpm:124-128 · key:8A")
        .toolbar {
            Menu {
                Button("Shuffle All", systemImage: "shuffle") { Player.shared.shuffle(shown) }
                Picker("Sort", selection: $sort) { ForEach(Self.sorts, id: \.0) { Text($0.1).tag($0.0) } }
            } label: { Image(systemName: "arrow.up.arrow.down") }
        }
        .overlay { if lib.loading && lib.songs.isEmpty { ProgressView("Reading your library…") } }
    }
}

// ---- downloads ----------------------------------------------------------------------------------
struct DownloadsView: View {
    @Environment(Library.self) private var lib
    @State private var confirm = false
    var body: some View {
        let d = Downloads.shared
        let songs = lib.songs.filter { d.file($0.id) != nil }
        List {
            Section {
                if d.pending > 0 {
                    HStack { ProgressView().tint(Color.amber); Text("Downloading \(d.pending) songs…").foregroundStyle(Color.text2) }
                        .listRowBackground(Color.clear)
                }
                if d.failed > 0 { Text("\(d.failed) failed. Try those again from their album or playlist.").font(.footnote).foregroundStyle(Color.text3).listRowBackground(Color.clear) }
                if !songs.isEmpty {
                    HStack(spacing: 12) { PlayActions(songs: songs) }.listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
                Tracks(songs: songs)
            } header: {
                Text("\(songs.count) songs · \(ByteCountFormatter.string(fromByteCount: d.bytes, countStyle: .file)) on this iPhone")
                    .font(.footnote).foregroundStyle(Color.text3).textCase(nil)
            }
        }
        .crateList()
        .navigationTitle("Downloaded")
        .toolbar { if !songs.isEmpty { Button("Remove All", role: .destructive) { confirm = true } } }
        .confirmationDialog("Remove all \(songs.count) downloads?", isPresented: $confirm, titleVisibility: .visible) {
            Button("Remove All", role: .destructive) { d.remove(songs) }
        }
        .overlay {
            if songs.isEmpty && d.pending == 0 {
                ContentUnavailableView("Nothing downloaded", systemImage: "arrow.down.circle",
                                       description: Text("Tap the download button on any album or playlist to keep it on this iPhone for offline listening."))
            }
        }
    }
}

// ---- search -------------------------------------------------------------------------------------
struct SearchView: View {
    @Environment(Library.self) private var lib
    @State private var query = DevHooks.env["CRATE_QUERY"] ?? ""
    @State private var found = SearchResult()
    var body: some View {
        let songs = query.isEmpty ? [] : Array(filterSongs(lib.songs, query).prefix(150))
        List {
            if query.isEmpty {
                Section("Tips") {
                    tip("bpm:124-128", "a tempo range")
                    tip("key:8A", "a Camelot key (key:8 for both 8A and 8B)")
                    tip("rating:4", "four stars and up")
                    tip("deadmau5 bpm:128", "mix and match")
                }
                .listRowBackground(Color.clear)
            }
            if let a = found.artist, !a.isEmpty {
                Section("Artists") { ForEach(a.prefix(6)) { ArtistRow(artist: $0) } }
            }
            if let a = found.album, !a.isEmpty {
                Section("Albums") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 14) { ForEach(a) { AlbumTile(album: $0).frame(width: 140) } }
                            .padding(.horizontal, 20)
                    }
                    .frame(height: 190)
                    .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
                }
            }
            if !songs.isEmpty { Section("Songs") { Tracks(songs: songs) } }
        }
        .crateList()
        .navigationTitle("Search")
        // Pinned at the top: iOS 27 stopped turning the search tab itself into a field.
        .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .always), prompt: "Artists, albums, songs, bpm:, key:")
        .task(id: query) {
            // The server knows words; bpm:/key:/rating: filters run on the phone.
            let words = query.split(separator: " ").filter { !$0.contains(":") }.joined(separator: " ")
            guard !words.isEmpty else { found = SearchResult(); return }
            try? await Task.sleep(for: .milliseconds(250))
            if !Task.isCancelled, let r = try? await API.search(words) { found = r }
        }
        .overlay { if !query.isEmpty && songs.isEmpty && found.album?.isEmpty != false && found.artist?.isEmpty != false { ContentUnavailableView.search(text: query) } }
    }
    private func tip(_ example: String, _ what: String) -> some View {
        Button { query = example } label: {
            HStack { Text(example).font(.callout.monospaced()).foregroundStyle(Color.amber); Text(what).font(.callout).foregroundStyle(Color.text3) }
        }
    }
}

extension String {
    var nilIfEmpty: String? { isEmpty ? nil : self }
    /// Last.fm bios end with an HTML "Read more" link.
    var strippingTags: String { replacing(/<[^>]+>/, with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
}
