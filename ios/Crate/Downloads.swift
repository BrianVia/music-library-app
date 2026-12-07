import Foundation

/// Songs saved on the phone for offline play: the untouched original, named <song id>.<suffix>.
/// The file list on disk is the only state, so there is nothing to get out of sync.
@MainActor @Observable final class Downloads {
    static let shared = Downloads()
    private(set) var files: [String: URL] = [:]
    private(set) var waiting: [Song] = []
    private(set) var active: Set<String> = []
    private(set) var failed = 0
    private let dir: URL

    private init() {
        var d = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appending(path: "Downloads")
        try? FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        var v = URLResourceValues(); v.isExcludedFromBackup = true
        try? d.setResourceValues(v)   // re-downloadable, so keep it out of iCloud backups
        dir = d
        for f in (try? FileManager.default.contentsOfDirectory(at: d, includingPropertiesForKeys: nil)) ?? [] where !f.lastPathComponent.hasPrefix(".") {
            files[f.deletingPathExtension().lastPathComponent] = f
        }
    }

    func file(_ id: String) -> URL? { files[id] }
    func busy(_ id: String) -> Bool { active.contains(id) || waiting.contains { $0.id == id } }
    var pending: Int { waiting.count + active.count }

    func add(_ songs: [Song]) {
        waiting += songs.filter { files[$0.id] == nil && !busy($0.id) }
        pump()
    }

    func remove(_ songs: [Song]) {
        let ids = Set(songs.map(\.id))
        waiting.removeAll { ids.contains($0.id) }
        for id in ids { if let f = files.removeValue(forKey: id) { try? FileManager.default.removeItem(at: f) } }
    }

    var bytes: Int64 {
        files.values.reduce(0) { $0 + Int64((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }

    /// Three at a time. ponytail: plain URLSession, so downloads pause when iOS suspends the app;
    /// a background URLSession if big batches need to finish with the screen off.
    private func pump() {
        while active.count < 3, !waiting.isEmpty {
            let s = waiting.removeFirst()
            active.insert(s.id)
            Task {
                await fetch(s)
                active.remove(s.id)
                pump()
            }
        }
    }

    private func fetch(_ s: Song) async {
        guard let url = API.stream(s.id) else { return }
        do {
            let (tmp, resp) = try await URLSession.shared.download(from: url)
            guard (resp as? HTTPURLResponse)?.statusCode == 200 else { throw URLError(.badServerResponse) }
            let dest = dir.appending(path: "\(s.id).\(s.suffix ?? "mp3")")
            try? FileManager.default.removeItem(at: dest)
            try FileManager.default.moveItem(at: tmp, to: dest)
            files[s.id] = dest
        } catch { failed += 1 }
    }
}
