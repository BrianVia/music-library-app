import SwiftUI

// ---- shared bits --------------------------------------------------------------------------------
struct Stars: View {
    let song: Song
    @State private var hover = 0
    var body: some View {
        let value = song.userRating ?? 0
        HStack(spacing: 1) {
            ForEach(1...5, id: \.self) { n in
                Image(systemName: "star.fill").font(.system(size: 10))
                    .foregroundStyle(n <= (hover > 0 ? hover : value) ? Color.star : Color.text3.opacity(0.3))
                    .onHover { hover = $0 ? n : 0 }
                    .onTapGesture { Library.shared.rate(song, n) }
            }
        }
        .accessibilityElement().accessibilityLabel("Rating").accessibilityValue("\(value) of 5")
        .accessibilityAdjustableAction { d in Library.shared.rate(song, max(1, min(5, value + (d == .increment ? 1 : -1)))) }
    }
}

struct KeyChip: View {
    let key: String?
    var body: some View {
        if let k = key {
            Text(k).font(.system(size: 10.5, weight: .bold).monospacedDigit())
                .foregroundStyle(Color.key(k)).padding(.horizontal, 5).padding(.vertical, 1)
                .background(RoundedRectangle(cornerRadius: 4).fill(Color.key(k).opacity(0.17)))
        }
    }
}

struct Hero<Actions: View>: View {
    var cover: String?
    var image: String? = nil
    var kicker: String
    var crumbs: String? = nil
    var title: String
    var subtitle: String? = nil
    var meta: String
    var round = false
    @ViewBuilder var actions: Actions

    var body: some View {
        HStack(alignment: .bottom, spacing: 28) {
            Artwork(id: cover, url: image.flatMap(URL.init(string:)), size: 600, corner: round ? 999 : 4).frame(width: 190, height: 190)
                .shadow(color: .black.opacity(0.5), radius: 24, y: 14)
            VStack(alignment: .leading, spacing: 8) {
                HStack(spacing: 8) {
                    Text(kicker.uppercased()).font(.system(size: 10.5, weight: .semibold)).kerning(1.5).foregroundStyle(Color.text2)
                    if let crumbs { Text("· \(crumbs)").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.text3) }
                }
                Text(title).font(.serif(title.count > 34 ? 34 : 48, .medium)).foregroundStyle(Color.text1).lineLimit(2).minimumScaleFactor(0.6)
                if let subtitle { Text(subtitle).font(.serif(19).italic()).foregroundStyle(Color.text2) }
                Text(meta).font(.callout).foregroundStyle(Color.text3)
                HStack(spacing: 10) { actions }.padding(.top, 6)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 32).padding(.top, 28).padding(.bottom, 22)
        .background(alignment: .topLeading) {
            RadialGradient(colors: [(Tint.color(cover) ?? .clear).opacity(0.45), .clear], center: UnitPoint(x: 0.12, y: 0), startRadius: 0, endRadius: 620)
                .ignoresSafeArea()
        }
        .task(id: cover) { await Tint.load(cover) }
    }
}

struct PlayButtons: View {
    let songs: [Song]
    var body: some View {
        Button { Player.shared.play(songs) } label: {
            Label("Play", systemImage: "play.fill").font(.body.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 7)
                .background(Capsule().fill(Color.amber)).foregroundStyle(Color.amberInk)
        }
        .buttonStyle(.plain).disabled(songs.isEmpty)
        Button("Shuffle") { Player.shared.shuffle(songs) }.controlSize(.large)
        Button("Add to queue") { Player.shared.enqueue(songs) }.buttonStyle(.borderless).controlSize(.large)
    }
}

struct PageTitle<Trailing: View>: View {
    var title: String
    var meta: String?
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 14) {
            Text(title).font(.serif(38, .medium)).foregroundStyle(Color.text1)
            if let meta { Text(meta).font(.callout.monospacedDigit()).foregroundStyle(Color.text3) }
            Spacer()
            trailing
        }
        .padding(.horizontal, 32).padding(.top, 24).padding(.bottom, 14)
    }
}

struct FilterField: View {
    @Binding var text: String
    var prompt: String
    var body: some View {
        TextField(prompt, text: $text).textFieldStyle(.roundedBorder).frame(maxWidth: 340)
    }
}

struct Loading: View {
    var label = "Loading"
    var body: some View { ProgressView(label + "…").controlSize(.small).foregroundStyle(Color.text3).frame(maxWidth: .infinity, maxHeight: .infinity) }
}

// ---- the track table ----------------------------------------------------------------------------
struct Row: Identifiable { let id: Int; let song: Song }

/// One dense, sortable table for every list. Right-click a header to show/hide columns (remembered per table kind).
struct TrackTable: View {
    let songs: [Song]
    var kind = "songs"
    var hidden: Set<String> = []
    /// Replaces the library player (Spotify tracks): double-click calls this, and the menu only offers "Play from here".
    var onPlay: (([Song], Int) -> Void)? = nil
    @Environment(\.navigate) private var navigate
    @State private var sort: [KeyPathComparator<Row>] = []
    @State private var selection = Set<Int>()
    @State private var columns = TableColumnCustomization<Row>()
    private var player = Player.shared

    init(songs: [Song], kind: String = "songs", hidden: Set<String> = [], onPlay: (([Song], Int) -> Void)? = nil) {
        self.songs = songs; self.kind = kind; self.hidden = hidden; self.onPlay = onPlay
    }
    private func play(_ list: [Song], _ i: Int) { onPlay.map { $0(list, i) } ?? player.play(list, from: i) }

    var body: some View {
        let rows = songs.enumerated().map { Row(id: $0.offset, song: $0.element) }
        let sorted = sort.isEmpty ? rows : rows.sorted(using: sort)
        Table(sorted, selection: $selection, sortOrder: $sort, columnCustomization: $columns) {
            namesColumns
            djColumns
            statsColumns
        }
        .tableStyle(.inset(alternatesRowBackgrounds: true))
        .scrollContentBackground(.hidden)
        .background(Color.bg)
        .contextMenu(forSelectionType: Int.self) { ids in
            let list = sorted.map(\.song)
            let picked = sorted.filter { ids.contains($0.id) }.map(\.song)
            if let first = sorted.firstIndex(where: { ids.contains($0.id) }), onPlay != nil {
                Button("Play from here") { play(list, first) }
            } else if let first = sorted.firstIndex(where: { ids.contains($0.id) }) {
                Button("Play from here") { play(list, first) }
                Button("Play next") { player.playNext(picked) }
                Button("Add to queue") { player.enqueue(picked) }
                if picked.count == 1, let s = picked.first {
                    Divider()
                    if let a = s.albumId { Button("Go to album") { navigate.go(.album(a)) } }
                    if let a = s.artistId { Button("Go to artist") { navigate.go(.artist(a)) } }
                    Divider()
                    Menu("Rate") { ForEach(1...5, id: \.self) { n in Button(String(repeating: "★", count: n)) { Library.shared.rate(s, n) } } }
                }
            }
        } primaryAction: { ids in
            if let i = sorted.firstIndex(where: { ids.contains($0.id) }) { play(sorted.map(\.song), i) }
        }
        .onAppear {
            if let d = UserDefaults.standard.data(forKey: "columns.\(kind)"), let c = try? JSONDecoder().decode(TableColumnCustomization<Row>.self, from: d) { columns = c }
            else { for id in hidden { columns[visibility: id] = .hidden } }
        }
        .onChange(of: columns) { UserDefaults.standard.set(try? JSONEncoder().encode(columns), forKey: "columns.\(kind)") }
    }

    // Split into groups: one 11-column builder is too much for the type checker.
    private var now: String? { Zones.shared.remote.map { $0.now?.id } ?? player.current?.id }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var namesColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("#", value: \Row.song.sTrack) { r in
            if r.song.id == now { Image(systemName: "speaker.wave.2.fill").font(.caption2).foregroundStyle(Color.amber) }
            else { Text(r.song.track.map(String.init) ?? "").foregroundStyle(Color.text3).monospacedDigit() }
        }.width(30).customizationID("track")
        TableColumn("Title", value: \Row.song.sTitle) { r in
            Text(r.song.title).foregroundStyle(r.song.id == now ? Color.amber : Color.text1).fontWeight(.medium)
        }.width(min: 120, ideal: 210).customizationID("title")
        TableColumn("Artist", value: \Row.song.sArtist) { r in Text(r.song.artist ?? "").foregroundStyle(Color.text2) }
            .width(min: 70, ideal: 130).customizationID("artist")
        TableColumn("Album", value: \Row.song.sAlbum) { r in Text(r.song.album ?? "").foregroundStyle(Color.text2) }
            .width(min: 70, ideal: 130).customizationID("album")
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var djColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("Genre", value: \Row.song.sGenre) { r in Text(r.song.genre ?? "").foregroundStyle(Color.text3) }
            .width(min: 50, ideal: 80).customizationID("genre")
        TableColumn("Year", value: \Row.song.sYear) { r in Text(r.song.year.map(String.init) ?? "").foregroundStyle(Color.text3).monospacedDigit() }
            .width(40).customizationID("year")
        TableColumn("BPM", value: \Row.song.sBpm) { r in Text(r.song.bpm.flatMap { $0 > 0 ? String($0) : nil } ?? "").monospacedDigit().foregroundStyle(Color.text2) }
            .width(36).alignment(.trailing).customizationID("bpm")
        TableColumn("Key", value: \Row.song.sKey) { r in KeyChip(key: r.song.key) }
            .width(40).alignment(.center).customizationID("key")
    }

    @TableColumnBuilder<Row, KeyPathComparator<Row>>
    private var statsColumns: some TableColumnContent<Row, KeyPathComparator<Row>> {
        TableColumn("Rating", value: \Row.song.sRating) { r in Stars(song: r.song) }
            .width(66).customizationID("rating")
        TableColumn("Plays", value: \Row.song.sPlays) { r in Text(r.song.playCount.flatMap { $0 > 0 ? String($0) : nil } ?? "").monospacedDigit().foregroundStyle(Color.text3) }
            .width(38).alignment(.trailing).customizationID("plays")
        TableColumn("Time", value: \Row.song.sTime) { r in Text(fmtTime(r.song.duration)).monospacedDigit().foregroundStyle(Color.text3) }
            .width(44).alignment(.trailing).customizationID("time")
    }
}

// ---- home ---------------------------------------------------------------------------------------
struct HomePage: View {
    @Environment(Library.self) private var lib
    @State private var shelves: [String: [Album]] = [:]
    var body: some View {
        let hour = Calendar.current.component(.hour, from: .now)
        let greeting = hour < 5 ? "Late night" : hour < 12 ? "Morning" : hour < 18 ? "Afternoon" : "Evening"
        let loved = lib.songs.filter { ($0.userRating ?? 0) >= 4 }.sorted { ($0.userRating!, $0.playCount ?? 0) > ($1.userRating!, $1.playCount ?? 0) }
        ScrollView {
            VStack(alignment: .leading, spacing: 34) {
                Text("\(greeting), Brian.").font(.serif(46)).foregroundStyle(Color.text1).padding(.top, 10)
                Shelf(title: "On heavy rotation", albums: shelves["frequent"])
                Shelf(title: "Recently added", albums: shelves["newest"])
                Shelf(title: "Pulled from the crates", albums: shelves["random"])
                VStack(alignment: .leading, spacing: 10) {
                    HStack(alignment: .firstTextBaseline) {
                        Text("Five and four stars").font(.serif(24, .medium))
                        Text("\(loved.count) tracks").foregroundStyle(Color.text3)
                    }
                    if lib.loading { Loading(label: "Reading your library").frame(height: 80) }
                    else { TrackTable(songs: loved, kind: "home", hidden: ["album", "genre", "year"]).frame(height: 420) }
                }
            }
            .padding(.horizontal, 32).padding(.bottom, 32)
        }
        .background(Color.bg)
        .task {
            for t in ["frequent", "newest", "random"] where shelves[t] == nil { shelves[t] = (try? await API.albumList(t, size: 18)) ?? [] }
        }
    }
}

struct Shelf: View {
    var title: String
    var albums: [Album]?
    var body: some View {
        if albums?.isEmpty != true {
            VStack(alignment: .leading, spacing: 12) {
                Text(title).font(.serif(24, .medium))
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 18) {
                        ForEach(albums ?? []) { AlbumTile(album: $0).frame(width: 160) }
                    }
                }
                .frame(height: 228)
            }
        }
    }
}

struct AlbumTile: View {
    let album: Album
    @State private var hover = false
    var body: some View {
        NavigationLink(value: Route.album(album.id)) {
            VStack(alignment: .leading, spacing: 3) {
                Artwork(id: album.coverArt, size: 300, corner: 3).offset(y: hover ? -3 : 0).padding(.bottom, 6)
                Text(album.name).font(.callout.weight(.semibold)).lineLimit(2).foregroundStyle(Color.text1)
                Text([album.artist, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · ")).font(.caption).foregroundStyle(Color.text3).lineLimit(1)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { h in withAnimation(.easeOut(duration: 0.25)) { hover = h } }
    }
}

// ---- albums -------------------------------------------------------------------------------------
struct AlbumsPage: View {
    @State private var albums: [Album]?
    @State private var q = ""
    @AppStorage("albumSort") private var sort = "name"
    var body: some View {
        let needle = q.lowercased()
        let list = (albums ?? []).filter { needle.isEmpty || "\($0.name) \($0.artist ?? "") \($0.genre ?? "") \($0.year ?? 0)".lowercased().contains(needle) }
            .sorted(by: Self.sorts[sort] ?? Self.sorts["name"]!)
        VStack(spacing: 0) {
            PageTitle(title: "Albums", meta: albums.map { "\(list.count.formatted()) of \($0.count.formatted())" }) {
                FilterField(text: $q, prompt: "Filter albums")
                Picker("Sort", selection: $sort) {
                    Text("Name").tag("name"); Text("Artist").tag("artist"); Text("Year").tag("year")
                    Text("Recently added").tag("newest"); Text("Most played").tag("plays")
                }.pickerStyle(.segmented).fixedSize().labelsHidden()
            }
            if albums == nil { Loading() } else {
                ScrollView {
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 150, maximum: 200), spacing: 20, alignment: .top)], spacing: 24) {
                        ForEach(list) { AlbumTile(album: $0) }
                    }
                    .padding(.horizontal, 32).padding(.bottom, 32)
                }
            }
        }
        .background(Color.bg)
        .task { if albums == nil { albums = try? await API.allAlbums() } }
    }
    static let sorts: [String: (Album, Album) -> Bool] = [
        "name": { $0.name.localizedStandardCompare($1.name) == .orderedAscending },
        "artist": { ($0.artist ?? "", $0.year ?? 0) < ($1.artist ?? "", $1.year ?? 0) },
        "year": { ($0.year ?? 0) > ($1.year ?? 0) },
        "newest": { ($0.created ?? "") > ($1.created ?? "") },
        "plays": { ($0.playCount ?? 0) > ($1.playCount ?? 0) },
    ]
}

struct AlbumPage: View {
    let id: String
    @Environment(Library.self) private var lib
    @State private var album: Album?
    @State private var error: String?
    var body: some View {
        VStack(spacing: 0) {
            if let a = album {
                let songs = lib.resolve(a.song ?? [])
                Hero(cover: a.coverArt, kicker: "Album", title: a.name, subtitle: a.artist,
                     meta: [a.year.map(String.init), a.genre, "\(a.songCount ?? songs.count) tracks", fmtLong(a.duration ?? 0), a.playCount.flatMap { $0 > 0 ? "\($0) plays" : nil }].compactMap { $0 }.joined(separator: " · ")) {
                    PlayButtons(songs: songs)
                    if let ar = a.artistId { NavigationLink("Artist", value: Route.artist(ar)).controlSize(.large) }
                }
                TrackTable(songs: songs, kind: "album", hidden: ["album", "genre", "year", "artist"])
            } else if let error { Text(error).foregroundStyle(Color.text3).frame(maxHeight: .infinity) }
            else { Loading() }
        }
        .background(Color.bg)
        .task(id: id) { do { album = try await API.album(id) } catch { self.error = error.localizedDescription } }
    }
}

// ---- artists ------------------------------------------------------------------------------------
struct ArtistsPage: View {
    @State private var artists: [Artist]?
    @State private var q = ""
    /// A–Z sections, "#" first. Its own function: inline, it times out the type checker.
    static func groups(_ all: [Artist], _ needle: String) -> [(key: String, value: [Artist])] {
        let shown = all.filter { needle.isEmpty || $0.name.lowercased().contains(needle) }
        let byLetter: [String: [Artist]] = Dictionary(grouping: shown) { (a: Artist) -> String in
            guard let c = a.name.first, c.isLetter else { return "#" }
            return String(c).uppercased()
        }
        return byLetter.sorted { a, b in a.key == "#" || (b.key != "#" && a.key < b.key) }
    }
    var body: some View {
        let groups = Self.groups(artists ?? [], q.lowercased())
        VStack(spacing: 0) {
            PageTitle(title: "Artists", meta: artists.map { $0.count.formatted() }) { FilterField(text: $q, prompt: "Filter artists") }
            if artists == nil { Loading() } else {
                List {
                    ForEach(groups, id: \.key) { letter, list in
                        Section {
                            ForEach(list) { a in
                                NavigationLink(value: Route.artist(a.id)) {
                                    HStack { Text(a.name).foregroundStyle(Color.text1); Spacer(); Text("\(a.albumCount ?? 0)").foregroundStyle(Color.text3).monospacedDigit() }
                                }
                            }
                        } header: {
                            Text(letter).font(.serif(30, .medium)).foregroundStyle(Color.amber).padding(.top, 8)
                        }
                    }
                }
                .scrollContentBackground(.hidden)
            }
        }
        .background(Color.bg)
        .task { if artists == nil { artists = try? await API.artists() } }
    }
}

struct ArtistPage: View {
    let id: String
    @Environment(Library.self) private var lib
    @State private var artist: Artist?
    @State private var bio: String?
    @State private var bioOpen = false
    var body: some View {
        VStack(spacing: 0) {
            if let a = artist {
                let songs = lib.songs.filter { $0.artistId == id }.sorted { ($0.playCount ?? 0, $0.userRating ?? 0) > ($1.playCount ?? 0, $1.userRating ?? 0) }
                let albums = (a.album ?? []).sorted { ($0.year ?? 0) > ($1.year ?? 0) }
                let plays = songs.reduce(0) { $0 + ($1.playCount ?? 0) }
                Hero(cover: a.coverArt ?? albums.first?.coverArt, kicker: "Artist", title: a.name,
                     meta: ["\(a.albumCount ?? albums.count) albums", "\(songs.count) tracks", plays > 0 ? "\(plays) plays" : nil].compactMap { $0 }.joined(separator: " · "), round: true) {
                    PlayButtons(songs: songs)
                }
                if let bio, !bio.isEmpty {
                    Text(bio).font(.callout).foregroundStyle(Color.text2).lineLimit(bioOpen ? nil : 2)
                        .frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 32).padding(.bottom, 14)
                        .onTapGesture { bioOpen.toggle() }
                }
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 16) { ForEach(albums) { AlbumTile(album: $0).frame(width: 128) } }
                        .padding(.horizontal, 32)
                }
                .frame(height: 190)
                TrackTable(songs: songs, kind: "artist", hidden: ["artist", "genre"])
            } else { Loading() }
        }
        .background(Color.bg)
        .task(id: id) {
            guard let (a, info) = try? await API.artist(id) else { return }
            artist = a
            bio = info?.biography.map { $0.replacing(/<[^>]+>/, with: "").replacing(/\s*Read more on Last\.fm\.?\s*$/, with: "").trimmingCharacters(in: .whitespacesAndNewlines) }
        }
    }
}

// ---- songs: MediaMonkey 4 column browser ---------------------------------------------------------
struct SongsPage: View {
    @Environment(Library.self) private var lib
    @State private var q = ""
    @State private var genre: String?
    @State private var artist: String?
    @State private var album: String?
    @AppStorage("browserPanes") private var panes = true

    var body: some View {
        let base = filterSongs(lib.songs, q)
        let byGenre = genre == nil ? base : base.filter { ($0.genre ?? "") == genre }
        let byArtist = artist == nil ? byGenre : byGenre.filter { ($0.artist ?? "") == artist }
        let list = album == nil ? byArtist : byArtist.filter { ($0.albumId ?? "") == album }
        VStack(spacing: 0) {
            PageTitle(title: "Songs", meta: lib.loading ? nil : "\(list.count.formatted()) songs · \(fmtLong(list.reduce(0) { $0 + ($1.duration ?? 0) }))") {
                FilterField(text: $q, prompt: "Filter — try bpm:124-128 key:8A rating:4")
                Toggle(isOn: $panes) { Image(systemName: "rectangle.split.3x1") }.toggleStyle(.button).help("Genre / Artist / Album browser")
            }
            if lib.loading { Loading(label: "Reading all 18,000 songs") } else {
                if panes {
                    HStack(spacing: 1) {
                        Pane(title: "Genres", items: tally(base) { ($0.genre ?? "", $0.genre ?? "") }, selection: Binding(get: { genre }, set: { genre = $0; artist = nil; album = nil }))
                        Pane(title: "Artists", items: tally(byGenre) { ($0.artist ?? "", $0.artist ?? "") }, selection: Binding(get: { artist }, set: { artist = $0; album = nil }))
                        Pane(title: "Albums", items: tally(byArtist) { ($0.albumId ?? "", $0.album ?? "") }, selection: $album)
                    }
                    .frame(height: 190)
                    .background(Color.line)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.line))
                    .padding(.horizontal, 24).padding(.bottom, 10)
                }
                TrackTable(songs: list, kind: "songs", hidden: ["year"])
            }
        }
        .background(Color.bg)
    }

    struct Item: Identifiable { var id: String; var label: String; var n: Int }
    private func tally(_ songs: [Song], _ key: (Song) -> (String, String)) -> [Item] {
        var m: [String: Item] = [:]
        for s in songs { let (k, l) = key(s); m[k, default: Item(id: k, label: l, n: 0)].n += 1 }
        return m.values.sorted { $0.label.localizedCaseInsensitiveCompare($1.label) == .orderedAscending }
    }
}

private struct Pane: View {
    var title: String
    var items: [SongsPage.Item]
    @Binding var selection: String?
    private static let all = "\u{0}all"
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Text(title.uppercased()).font(.system(size: 10, weight: .semibold)).kerning(1.2).foregroundStyle(Color.text3)
                .padding(.horizontal, 10).padding(.vertical, 6)
            List(selection: Binding(get: { selection ?? Self.all }, set: { selection = $0 == Self.all ? nil : $0 })) {
                Text("All  (\(items.count.formatted()) \(title.lowercased()))").tag(Self.all)
                ForEach(items) { i in
                    HStack { Text(i.label.isEmpty ? "Unknown" : i.label).italic(i.label.isEmpty); Spacer(); Text("\(i.n)").foregroundStyle(Color.text3).monospacedDigit() }
                        .tag(i.id)
                }
            }
            .listStyle(.plain).environment(\.defaultMinListRowHeight, 20)
            .scrollContentBackground(.hidden)
        }
        .font(.callout)
        .background(Color.bg2)
    }
}

// ---- playlists ----------------------------------------------------------------------------------
struct PlaylistPage: View {
    let id: String
    @Environment(Library.self) private var lib
    @State private var playlist: Playlist?
    @State private var q = ""
    var body: some View {
        VStack(spacing: 0) {
            if let p = playlist {
                let songs = filterSongs(lib.resolve(p.entry ?? []), q)
                Hero(cover: p.coverArt ?? p.entry?.first?.coverArt, kicker: p.isSmart ? "Smart playlist" : "Playlist",
                     crumbs: p.parts.count > 1 ? p.parts.dropLast().joined(separator: " / ") : nil,
                     title: p.leaf, meta: "\(p.songCount ?? 0) tracks · \(fmtLong(p.duration ?? 0))") {
                    PlayButtons(songs: songs)
                    if (p.entry?.count ?? 0) > 12 { FilterField(text: $q, prompt: "Filter this playlist").frame(width: 240) }
                }
                if p.entry?.isEmpty ?? true {
                    Text(p.isSmart ? "Nothing matches this smart playlist yet. It fills itself as you play music." : "This playlist is empty.")
                        .foregroundStyle(Color.text3).frame(maxWidth: .infinity, maxHeight: .infinity)
                } else { TrackTable(songs: songs, kind: "playlist") }
            } else { Loading() }
        }
        .background(Color.bg)
        .task(id: "\(id) \(lib.songs.count)") { playlist = try? await API.playlist(id) }   // count: Recently Added is built from the library, which may still be loading
        .onChange(of: Player.shared.current?.id) { _, now in
            if let p = playlist, let now, p.entry?.contains(where: { $0.id == now }) == true { Recents.note(Recent(spotify: false, id: p.id, name: p.leaf)) }
        }
    }
}

// ---- spotify ------------------------------------------------------------------------------------
struct SpotifyPage: View {
    let id: String
    @State private var playlist: SpPlaylist?
    @State private var error: String?
    @State private var q = ""
    private var zones = Zones.shared
    var body: some View {
        VStack(spacing: 0) {
            if let p = playlist {
                let songs = filterSongs(p.tracks ?? [], q)
                let total = (p.tracks ?? []).reduce(0) { $0 + ($1.duration ?? 0) }
                Hero(cover: nil, image: p.image ?? p.tracks?.first?.image, kicker: "Spotify", crumbs: p.owner.map { "by \($0)" }, title: p.name,
                     meta: "\(p.tracks?.count ?? 0) tracks · \(fmtLong(total))" + (zones.remote.map { " · plays on \($0.name)" } ?? "")) {
                    Button { play(songs, 0) } label: {
                        Label("Play", systemImage: "play.fill").font(.body.weight(.semibold)).padding(.horizontal, 16).padding(.vertical, 7)
                            .background(Capsule().fill(Color.amber)).foregroundStyle(Color.amberInk)
                    }.buttonStyle(.plain).disabled(songs.isEmpty)
                    Button("Shuffle") { play(songs.shuffled(), 0) }.controlSize(.large)
                    if (p.tracks?.count ?? 0) > 12 { FilterField(text: $q, prompt: "Filter this playlist").frame(width: 240) }
                }
                if let note = error {
                    Text(note).font(.callout).foregroundStyle(Color.text3).frame(maxWidth: .infinity, alignment: .leading).padding(.horizontal, 32).padding(.bottom, 10)
                }
                TrackTable(songs: songs, kind: "spotify", hidden: ["genre", "year", "bpm", "key", "rating", "plays"], onPlay: play)
            } else if let error { Text(error).foregroundStyle(Color.text3).frame(maxWidth: .infinity, maxHeight: .infinity) }
            else { Loading() }
        }
        .background(Color.bg)
        .task(id: id) {
            playlist = nil; error = nil
            do { playlist = try await API.hub(id == "liked" ? "/spotify/liked" : "/spotify/playlist/\(id)") }
            catch { self.error = error.localizedDescription }
        }
    }
    private func play(_ list: [Song], _ i: Int) {
        error = nil
        Task {
            do {
                try await zones.playSpotify(uris: list.map(\.id), from: i)
                if let p = playlist, id != "liked" { Recents.note(Recent(spotify: true, id: p.id, name: p.name, uri: p.uri ?? "spotify:playlist:\(p.id)")) }
            } catch { self.error = error.localizedDescription }
        }
    }
}

// ---- search -------------------------------------------------------------------------------------
struct SearchPage: View {
    let query: String
    @Environment(Library.self) private var lib
    @State private var result: SearchResult?
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            PageTitle(title: "“\(query)”", meta: nil) { EmptyView() }
            if let r = result {
                if let artists = r.artist, !artists.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack { ForEach(artists) { a in NavigationLink(a.name, value: Route.artist(a.id)).buttonStyle(.bordered).controlSize(.large) } }
                            .padding(.horizontal, 32)
                    }.padding(.bottom, 10)
                }
                if let albums = r.album, !albums.isEmpty {
                    ScrollView(.horizontal, showsIndicators: false) {
                        LazyHStack(alignment: .top, spacing: 16) { ForEach(albums) { AlbumTile(album: $0).frame(width: 128) } }.padding(.horizontal, 32)
                    }.frame(height: 190)
                }
                if let songs = r.song, !songs.isEmpty { TrackTable(songs: lib.resolve(songs), kind: "search") }
                else if r.album?.isEmpty ?? true, r.artist?.isEmpty ?? true {
                    Text("Nothing found. Try fewer words, or filter Songs by bpm: and key:.").foregroundStyle(Color.text3).padding(32)
                    Spacer()
                }
            } else { Loading(label: "Searching") }
        }
        .background(Color.bg)
        .task(id: query) { result = nil; result = (try? await API.search(query)) ?? SearchResult() }
    }
}

// ---- queue --------------------------------------------------------------------------------------
struct QueuePage: View {
    private var player = Player.shared
    var body: some View {
        let left = player.queue.dropFirst(max(0, player.index + 1)).reduce(0) { $0 + ($1.duration ?? 0) }
        VStack(spacing: 0) {
            PageTitle(title: "Queue", meta: player.queue.isEmpty ? nil : "\(max(0, player.queue.count - player.index - 1)) up next · \(fmtLong(left))") { EmptyView() }
            if player.queue.isEmpty {
                Text("Nothing queued. Double-click any track to start.").foregroundStyle(Color.text3).frame(maxWidth: .infinity, maxHeight: .infinity)
            } else {
                ScrollViewReader { proxy in
                    List {
                        ForEach(Array(player.queue.enumerated()), id: \.offset) { i, s in
                            HStack(spacing: 12) {
                                Artwork(id: s.coverArt, size: 80, corner: 3).frame(width: 38, height: 38)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(s.title).fontWeight(.medium).foregroundStyle(i == player.index ? Color.amber : Color.text1)
                                    Text(s.artist ?? "").font(.callout).foregroundStyle(Color.text3)
                                }
                                Spacer()
                                if let b = s.bpm, b > 0 { Text("\(b)").monospacedDigit().foregroundStyle(Color.text3) }
                                KeyChip(key: s.key)
                                Text(fmtTime(s.duration)).monospacedDigit().foregroundStyle(Color.text3).frame(width: 44, alignment: .trailing)
                            }
                            .opacity(i < player.index ? 0.45 : 1)
                            .contentShape(Rectangle())
                            .onTapGesture(count: 2) { player.jump(i) }
                            .contextMenu { Button("Play") { player.jump(i) }; Button("Remove") { player.remove(at: i) }.disabled(i == player.index) }
                            .id(i)
                        }
                    }
                    .scrollContentBackground(.hidden)
                    .onAppear { proxy.scrollTo(max(0, player.index - 2), anchor: .top) }
                }
            }
        }
        .background(Color.bg)
    }
}
