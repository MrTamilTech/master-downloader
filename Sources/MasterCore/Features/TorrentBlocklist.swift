import Foundation

/// IP blocklist: downloads `settings.torrentBlocklistURL` (plain or gzip; eMule .dat or P2P text),
/// loads it into the libtorrent ip_filter and refreshes it daily.
public enum TorrentBlocklist {
    struct Meta: Codable { var url: String; var fetchedAt: Date; var rules: Int }

    private static let lock = NSLock()
    private static var meta: Meta? = {
        (try? Data(contentsOf: metaFile)).flatMap { try? JSONDecoder().decode(Meta.self, from: $0) }
    }()
    private static var inFlight = false
    private static var lastAttempt = Date.distantPast
    private static var error: String?

    private static func locked<R>(_ f: () -> R) -> R { lock.lock(); defer { lock.unlock() }; return f() }

    private static var dataFile: URL { Paths.dir("torrent").appendingPathComponent("blocklist.dat") }
    private static var metaFile: URL { Paths.dir("torrent").appendingPathComponent("blocklist.json") }

    public static var ruleCount: Int { lock.lock(); defer { lock.unlock() }; return meta?.rules ?? 0 }
    public static var lastUpdated: Date? { lock.lock(); defer { lock.unlock() }; return meta?.fetchedAt }
    public static var lastError: String? { lock.lock(); defer { lock.unlock() }; return error }
    public static var isUpdating: Bool { lock.lock(); defer { lock.unlock() }; return inFlight }

    /// The downloaded list, applied when the session starts.
    static var cachedPath: String? {
        let url = SettingsStore.shared.current.torrentBlocklistURL
        lock.lock(); defer { lock.unlock() }
        guard !url.isEmpty, meta?.url == url, FileManager.default.fileExists(atPath: dataFile.path) else { return nil }
        return dataFile.path
    }

    static func setRules(_ n: Int) {
        lock.lock()
        if var m = meta { m.rules = max(0, n); meta = m; save(m) }
        lock.unlock()
    }

    private static func save(_ m: Meta) {
        try? JSONEncoder().encode(m).write(to: metaFile, options: .atomic)
    }

    /// Once a day, and when the URL changes. Cheap enough to call every second.
    @MainActor static func tick() {
        let url = SettingsStore.shared.current.torrentBlocklistURL
        lock.lock()
        let due: Bool
        if url.isEmpty { due = meta != nil }
        else if inFlight || Date().timeIntervalSince(lastAttempt) < 3600 { due = false }
        else { due = meta?.url != url || Date().timeIntervalSince(meta?.fetchedAt ?? .distantPast) > 86400 }
        lock.unlock()
        if due { Task.detached { await refresh() } }
    }

    /// Downloads and applies the list. Returns the rule count (0 when the URL is empty, which clears the filter).
    @discardableResult
    public static func refresh() async -> Int {
        let raw = SettingsStore.shared.current.torrentBlocklistURL.trimmingCharacters(in: .whitespacesAndNewlines)
        let busy: Bool = locked {
            if inFlight { return true }
            inFlight = true; lastAttempt = Date(); error = nil
            return false
        }
        if busy { return ruleCount }
        defer { locked { inFlight = false } }

        if raw.isEmpty {
            TorrentEngine.shared.setBlocklist("")
            try? FileManager.default.removeItem(at: dataFile)
            try? FileManager.default.removeItem(at: metaFile)
            locked { meta = nil }
            return 0
        }
        do {
            guard let url = URL(string: raw), ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw VideoError.failed("Blocklist URL must be http(s)") }
            var req = URLRequest(url: url, timeoutInterval: 90)
            req.setValue("Master Downloader", forHTTPHeaderField: "User-Agent")
            let (tmp, resp) = try await URLSession.shared.download(for: req)
            defer { try? FileManager.default.removeItem(at: tmp) }
            if let http = resp as? HTTPURLResponse, http.statusCode >= 400 { throw VideoError.failed("Blocklist server answered \(http.statusCode)") }
            let text = try plainFile(from: tmp)
            defer { try? FileManager.default.removeItem(at: text) }
            let count = TorrentEngine.shared.setBlocklist(text.path)
            guard count > 0 else {
                TorrentEngine.shared.setBlocklist(cachedPath ?? "")   // put the previous list back
                throw VideoError.failed("No usable rules found in that list")
            }
            try? FileManager.default.removeItem(at: dataFile)
            try FileManager.default.moveItem(at: text, to: dataFile)
            let m = Meta(url: raw, fetchedAt: Date(), rules: count)
            locked { meta = m; save(m) }
            return count
        } catch {
            locked { self.error = error.localizedDescription }
            return ruleCount
        }
    }

    /// Returns a plain-text copy (gunzips when the file starts with the gzip magic bytes).
    static func plainFile(from src: URL) throws -> URL {
        let out = Paths.dir("torrent").appendingPathComponent("blocklist-\(UUID().uuidString).tmp")
        let head = try FileHandle(forReadingFrom: src).read(upToCount: 2) ?? Data()
        if head == Data([0x1f, 0x8b]) {
            FileManager.default.createFile(atPath: out.path, contents: nil)
            let p = Process()
            p.executableURL = URL(fileURLWithPath: "/usr/bin/gunzip")
            p.arguments = ["-c", src.path]
            p.standardOutput = try FileHandle(forWritingTo: out)
            p.standardError = FileHandle.nullDevice
            try p.run()
            p.waitUntilExit()
            guard p.terminationStatus == 0 else { throw VideoError.failed("The blocklist is not valid gzip data") }
        } else {
            try FileManager.default.copyItem(at: src, to: out)
        }
        return out
    }
}
