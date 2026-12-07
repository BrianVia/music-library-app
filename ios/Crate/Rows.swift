import SwiftUI

extension View {
    /// The dark record-shop list: no system grey, warm separators.
    func crateList() -> some View {
        listStyle(.plain).scrollContentBackground(.hidden).background(Color.bg).listRowSeparatorTint(Color.line)
    }
}

struct TrackRow: View {
    let song: Song
    var number: Int? = nil   // album pages show the track number instead of art
    var playing = false
    var body: some View {
        HStack(spacing: 12) {
            if let number {
                Group {
                    if playing { Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(Color.amber) }
                    else { Text("\(number)").font(.callout.monospacedDigit()).foregroundStyle(Color.text3) }
                }
                .frame(width: 26)
            } else {
                Artwork(id: song.coverArt, url: song.image.flatMap(URL.init(string:)), size: 120, corner: 4).frame(width: 46, height: 46)
                    .overlay { if playing { Image(systemName: "speaker.wave.2.fill").font(.caption).foregroundStyle(Color.amber).shadow(radius: 3) } }
            }
            VStack(alignment: .leading, spacing: 2) {
                Text(song.title).font(.body.weight(.medium)).foregroundStyle(playing ? Color.amber : Color.text1).lineLimit(1)
                HStack(spacing: 4) {
                    if Downloads.shared.file(song.id) != nil { Image(systemName: "arrow.down.circle.fill").font(.caption2).foregroundStyle(Color.amber.opacity(0.8)) }
                    Text([song.artist, number == nil ? song.album : nil].compactMap { $0 }.joined(separator: " · "))
                        .font(.caption).foregroundStyle(Color.text3).lineLimit(1)
                }
            }
            Spacer(minLength: 6)
            VStack(alignment: .trailing, spacing: 4) {
                HStack(spacing: 6) {
                    if let b = song.bpm, b > 0 { Text("\(b)").font(.caption.weight(.semibold).monospacedDigit()).foregroundStyle(Color.text2) }
                    KeyChip(key: song.key)
                }
                if let r = song.userRating, r > 0 {
                    Text(String(repeating: "★", count: r)).font(.system(size: 9)).foregroundStyle(Color.star)
                } else {
                    Text(fmtTime(song.duration)).font(.caption2.monospacedDigit()).foregroundStyle(Color.text3)
                }
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Rows for a list of songs inside a List: tap plays from there, swipe to queue, long-press for the rest.
struct Tracks: View {
    let songs: [Song]
    var numbered = false
    var recent: Recent? = nil
    /// Swipe-to-delete for playlists you can edit; gets the row's index in `songs`.
    var onRemove: ((Int) -> Void)? = nil
    var body: some View {
        let now = Now.id
        ForEach(Array(songs.enumerated()), id: \.offset) { i, s in
            Button { Player.shared.play(songs, from: i); if let r = recent { Recents.note(r) } } label: {
                TrackRow(song: s, number: numbered ? (s.track ?? i + 1) : nil, playing: s.id == now)
            }
            .buttonStyle(.plain)
            .contextMenu { SongMenu(song: s) }
            .swipeActions(edge: .leading) {
                Button { Player.shared.playNext([s]) } label: { Label("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") }.tint(Color.amber)
            }
            .swipeActions(edge: .trailing) {
                if let onRemove { Button(role: .destructive) { onRemove(i) } label: { Label("Remove", systemImage: "trash") } }
                Button { Player.shared.enqueue([s]) } label: { Label("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") }.tint(Color.bg4)
            }
        }
        .listRowBackground(Color.clear)
    }
}

struct SongMenu: View {
    let song: Song
    var body: some View {
        Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { Player.shared.playNext([song]) }
        Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { Player.shared.enqueue([song]) }
        if song.bpm ?? 0 > 0, song.key != nil {
            Button("Start Mix from Here", systemImage: "dial.medium") { Player.shared.mix(from: Library.shared.song(song.id) ?? song) }
        }
        Button("Add to Playlist…", systemImage: "music.note.list") { Router.shared.adding = [song] }
        Divider()
        if let a = song.albumId { Button("Go to Album", systemImage: "square.stack") { Router.shared.go(.album(a)) } }
        if let a = song.artistId { Button("Go to Artist", systemImage: "music.mic") { Router.shared.go(.artist(a)) } }
        Menu("Rate", systemImage: "star") {
            ForEach((1...5).reversed(), id: \.self) { n in
                Button(String(repeating: "★", count: n)) { Library.shared.rate(Library.shared.song(song.id) ?? song, n) }
            }
        }
        Divider()
        DownloadMenuItem(songs: [song])
    }
}

struct DownloadMenuItem: View {
    let songs: [Song]
    var body: some View {
        if songs.allSatisfy({ Downloads.shared.file($0.id) != nil }) {
            Button("Remove Download", systemImage: "trash", role: .destructive) { Downloads.shared.remove(songs) }
        } else {
            Button("Download", systemImage: "arrow.down.circle") { Downloads.shared.add(songs) }
        }
    }
}

/// Art-forward page top: big cover, the cover's colour bleeding into the background.
struct Header<Actions: View>: View {
    var cover: String?
    var kicker: String
    var crumbs: String? = nil
    var title: String
    var subtitle: String? = nil
    var meta: String
    var round = false
    @ViewBuilder var actions: Actions

    var body: some View {
        VStack(spacing: 8) {
            Artwork(id: cover, size: 800, corner: round ? 999 : 8).frame(width: 240, height: 240)
                .shadow(color: .black.opacity(0.55), radius: 26, y: 16).padding(.bottom, 10)
            HStack(spacing: 6) {
                Text(kicker.uppercased()).font(.system(size: 11, weight: .semibold)).kerning(1.5).foregroundStyle(Color.text2)
                if let crumbs { Text("· \(crumbs)").font(.system(size: 11, weight: .medium)).foregroundStyle(Color.text3).lineLimit(1) }
            }
            Text(title).font(.serif(30, .medium)).foregroundStyle(Color.text1).multilineTextAlignment(.center).lineLimit(3).minimumScaleFactor(0.7)
            if let subtitle { Text(subtitle).font(.serif(18).italic()).foregroundStyle(Color.text2).multilineTextAlignment(.center) }
            Text(meta).font(.footnote).foregroundStyle(Color.text3)
            HStack(spacing: 12) { actions }.padding(.top, 10)
        }
        .frame(maxWidth: .infinity)
        .padding(.horizontal, 20).padding(.top, 4).padding(.bottom, 14)
        .background(alignment: .top) {
            RadialGradient(colors: [(Tint.color(cover) ?? .clear).opacity(0.5), .clear], center: .top, startRadius: 0, endRadius: 420)
                .frame(height: 700).offset(y: -260).allowsHitTesting(false)
        }
        .task(id: cover) { await Tint.load(cover) }
        .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
    }
}

struct PlayActions: View {
    let songs: [Song]
    var recent: Recent? = nil
    var body: some View {
        Button { Player.shared.play(songs); if let r = recent { Recents.note(r) } } label: { pill("Play", "play.fill", fill: Color.amber, ink: Color.amberInk) }
            .buttonStyle(.borderless).disabled(songs.isEmpty)
        Button { Player.shared.shuffle(songs); if let r = recent { Recents.note(r) } } label: { pill("Shuffle", "shuffle", fill: Color.white.opacity(0.09), ink: Color.text1) }
            .buttonStyle(.borderless).disabled(songs.isEmpty)
        DownloadButton(songs: songs)
        Menu {
            Button("Play Next", systemImage: "text.line.first.and.arrowtriangle.forward") { Player.shared.playNext(songs) }
            Button("Add to Queue", systemImage: "text.line.last.and.arrowtriangle.forward") { Player.shared.enqueue(songs) }
            Button("Add to Playlist…", systemImage: "music.note.list") { Router.shared.adding = songs }
        } label: {
            Image(systemName: "ellipsis").font(.title3.weight(.semibold)).frame(width: 40, height: 46).foregroundStyle(Color.text2)
        }
        .disabled(songs.isEmpty)
    }
    private func pill(_ t: String, _ icon: String, fill: Color, ink: Color) -> some View {
        Label(t, systemImage: icon).font(.body.weight(.semibold)).frame(maxWidth: .infinity).padding(.vertical, 12)
            .background(Capsule().fill(fill)).foregroundStyle(ink)
    }
}

/// Download everything here; shows progress while it works and a filled icon when all of it is on the phone.
struct DownloadButton: View {
    let songs: [Song]
    var body: some View {
        let d = Downloads.shared
        let have = songs.filter { d.file($0.id) != nil }.count
        let busy = songs.contains { d.busy($0.id) }
        let all = !songs.isEmpty && have == songs.count
        Menu {
            if all { Button("Remove \(songs.count) Downloads", systemImage: "trash", role: .destructive) { d.remove(songs) } }
            else { Button("Download \(songs.count - have) Songs", systemImage: "arrow.down.circle") { d.add(songs) } }
        } label: {
            Group {
                if busy { ProgressView(value: Double(have), total: Double(max(1, songs.count))).progressViewStyle(.circular).tint(Color.amber) }
                else { Image(systemName: all ? "arrow.down.circle.fill" : "arrow.down.circle").font(.title2) }
            }
            .frame(width: 46, height: 46)
            .foregroundStyle(all ? Color.amber : Color.text2)
        }
        .disabled(songs.isEmpty)
        .accessibilityLabel(all ? "Downloaded" : "Download")
    }
}

struct AlbumTile: View {
    let album: Album
    var body: some View {
        NavigationLink(value: Route.album(album.id)) {
            VStack(alignment: .leading, spacing: 6) {
                Artwork(id: album.coverArt, size: 400, corner: 6)
                Text(album.name).font(.subheadline.weight(.semibold)).foregroundStyle(Color.text1).lineLimit(1)
                Text([album.artist, album.year.map(String.init)].compactMap { $0 }.joined(separator: " · "))
                    .font(.caption).foregroundStyle(Color.text3).lineLimit(1)
            }
        }
        .buttonStyle(.plain)
        .contextMenu { AlbumMenu(album: album) }
    }
}

struct Shelf: View {
    var title: String
    var albums: [Album]?
    var body: some View {
        if albums?.isEmpty != true {
            VStack(alignment: .leading, spacing: 10) {
                Text(title).font(.serif(22, .medium)).foregroundStyle(Color.text1).padding(.horizontal, 20)
                ScrollView(.horizontal, showsIndicators: false) {
                    LazyHStack(alignment: .top, spacing: 14) {
                        ForEach(albums ?? []) { AlbumTile(album: $0).frame(width: 148) }
                    }
                    .padding(.horizontal, 20)
                }
                .frame(height: 200)
            }
            .padding(.vertical, 8)
            .listRowInsets(EdgeInsets()).listRowBackground(Color.clear).listRowSeparator(.hidden)
        }
    }
}

struct ArtistRow: View {
    let artist: Artist
    var body: some View {
        NavigationLink(value: Route.artist(artist.id)) {
            HStack(spacing: 12) {
                Artwork(id: artist.coverArt, size: 120, corner: 999).frame(width: 44, height: 44)
                VStack(alignment: .leading, spacing: 1) {
                    Text(artist.name).foregroundStyle(Color.text1)
                    if let n = artist.albumCount { Text("\(n) album\(n == 1 ? "" : "s")").font(.caption).foregroundStyle(Color.text3) }
                }
            }
        }
        .listRowBackground(Color.clear)
    }
}

struct Failed: View {
    let message: String
    var retry: () async -> Void
    var body: some View {
        ContentUnavailableView {
            Label("Couldn't load", systemImage: "wifi.exclamationmark")
        } description: { Text(message) } actions: {
            Button("Try Again") { Task { await retry() } }
        }
    }
}
