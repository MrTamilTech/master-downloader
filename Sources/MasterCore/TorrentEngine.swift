import Foundation
import CTorrent

public struct TorrentStatus: Decodable, Sendable {
    public var info_hash: String
    public var name: String
    public var state: String
    public var progress: Double
    public var total_wanted: Int64
    public var total_wanted_done: Int64
    public var total_size: Int64
    public var download_rate: Double
    public var upload_rate: Double
    public var num_peers: Int
    public var num_seeds: Int
    public var has_metadata: Bool
    public var paused: Bool
    public var finished: Bool
    public var seeding: Bool
    public var save_path: String
    public var total_upload: Int64
    public var total_download: Int64
    public var ratio: Double
    public var error: String
}

public struct TorrentPeer: Decodable, Sendable, Identifiable {
    public var ip: String
    public var port: Int
    public var client: String
    public var down_rate: Double
    public var up_rate: Double
    public var local_ip: String
    public var progress: Double
    public var seed: Bool
    public var id: String { "\(ip):\(port)" }
}

public struct TorrentEvent: Decodable, Sendable {
    public var type: String
    public var message: String
    public var info_hash: String
}

public struct TorrentMeta: Decodable, Sendable {
    public var name: String?
    public var info_hash: String?
    public var total_size: Int64?
    public var files: [FileRow]?
    public var error: String?
    public struct FileRow: Decodable, Sendable { public var index: Int; public var path: String; public var size: Int64 }
}

/// libtorrent session (DHT, PEX, LSD, uTP, UPnP/NAT-PMP, encryption, multi-network outgoing connections).
public final class TorrentEngine: @unchecked Sendable {
    public static let shared = TorrentEngine()
    private let queue = DispatchQueue(label: "masterdl.torrent")
    private var session: OpaquePointer?

    private init() {}

    private func settingsJSON(_ s: AppSettings) -> String {
        var d: [String: Any] = [
            "listen_port": s.torrentPort, "dht": s.torrentDHT, "lsd": s.torrentLSD, "upnp": s.torrentUPnP,
            "natpmp": s.torrentUPnP, "encryption": s.torrentEncryption,
            "download_limit": Int(s.torrentDownloadLimit), "upload_limit": Int(s.torrentUploadLimit),
            "max_connections": 500, "state_path": Paths.torrentState.path,
        ]
        // Encryption mode (the old bool still turns it off) and proxy.
        d["enc_mode"] = s.torrentEncryption ? s.torrentEncryptionMode : "off"
        for (k, v) in TorrentProxy.settings(s.proxyURL) { d[k] = v }
        let nets = NetworkMonitor.shared.activeInterfaces().map(\.name)
        // Several networks: libtorrent round-robins outgoing peer connections across them.
        let spread = s.torrentMultiNetwork && s.multiNetwork && nets.count > 1
        d["outgoing_interfaces"] = spread ? nets.joined(separator: ",") : ""
        // libtorrent sends every outgoing uTP peer through one UDP socket (in practice the
        // Wi-Fi one), so only TCP peers get spread. With several networks, dial TCP only;
        // peers that reach us over uTP still work.
        d["outgoing_utp"] = !spread
        let data = (try? JSONSerialization.data(withJSONObject: d)) ?? Data("{}".utf8)
        return String(decoding: data, as: UTF8.self)
    }

    private func ensure() -> OpaquePointer? {
        if let session { return session }
        let js = settingsJSON(SettingsStore.shared.current)
        session = js.withCString { ct_session_new($0) }
        if let session, let path = TorrentBlocklist.cachedPath {
            TorrentBlocklist.setRules(Int(path.withCString { ct_set_blocklist(session, $0) }))
        }
        return session
    }

    private func take(_ p: UnsafeMutablePointer<CChar>?) -> String {
        guard let p else { return "" }
        defer { ct_free(p) }
        return String(cString: p)
    }

    private func decode<T: Decodable>(_ s: String, as: T.Type) -> T? {
        try? JSONDecoder().decode(T.self, from: Data(s.utf8))
    }

    public func applySettings() {
        queue.async {
            guard let s = self.session else { return }
            let js = self.settingsJSON(SettingsStore.shared.current)
            js.withCString { ct_session_apply(s, $0) }
        }
    }

    public struct AddRequest: Sendable {
        public var magnet: String?
        public var torrentPath: String?
        public var savePath: String
        public var paused = false
        public var sequential = false
        public var resumePath: String?
        public init(magnet: String? = nil, torrentPath: String? = nil, savePath: String) {
            self.magnet = magnet
            self.torrentPath = torrentPath
            self.savePath = savePath
        }
    }

    /// Returns the info hash.
    public func add(_ r: AddRequest) throws -> String {
        try queue.sync {
            guard let s = ensure() else { throw VideoError.failed("Torrent engine failed to start") }
            var d: [String: Any] = ["save_path": r.savePath, "paused": r.paused, "sequential": r.sequential]
            if let m = r.magnet { d["magnet"] = m }
            if let t = r.torrentPath { d["torrent_path"] = t }
            if let rp = r.resumePath, FileManager.default.fileExists(atPath: rp) { d["resume_path"] = rp }
            let js = String(decoding: try JSONSerialization.data(withJSONObject: d), as: UTF8.self)
            let out = take(js.withCString { ct_add(s, $0) })
            let obj = (try? JSONSerialization.jsonObject(with: Data(out.utf8))) as? [String: Any]
            if let e = obj?["error"] as? String { throw VideoError.failed(e) }
            guard let h = obj?["info_hash"] as? String else { throw VideoError.failed("Torrent add failed") }
            return h
        }
    }

    public func statuses() -> [TorrentStatus] {
        queue.sync {
            guard let s = session else { return [] }
            return decode(take(ct_status_all(s)), as: [TorrentStatus].self) ?? []
        }
    }

    public func files(_ hash: String) -> [TorrentFileEntry] {
        struct Row: Decodable { var index: Int; var path: String; var size: Int64; var progress_bytes: Int64; var priority: Int }
        return queue.sync {
            guard let s = session else { return [] }
            let rows = decode(take(hash.withCString { ct_files(s, $0) }), as: [Row].self) ?? []
            return rows.map { TorrentFileEntry(index: $0.index, path: $0.path, size: $0.size, progressBytes: $0.progress_bytes, priority: $0.priority) }
        }
    }

    public func peers(_ hash: String) -> [TorrentPeer] {
        queue.sync {
            guard let s = session else { return [] }
            return decode(take(hash.withCString { ct_peers(s, $0) }), as: [TorrentPeer].self) ?? []
        }
    }

    public func events() -> [TorrentEvent] {
        queue.sync {
            guard let s = session else { return [] }
            return decode(take(ct_pop_events(s)), as: [TorrentEvent].self) ?? []
        }
    }

    public func setPriorities(_ hash: String, _ priorities: [Int]) {
        queue.sync {
            guard let s = session else { return }
            let js = "[" + priorities.map(String.init).joined(separator: ",") + "]"
            _ = hash.withCString { h in js.withCString { ct_set_file_priorities(s, h, $0) } }
        }
    }

    public func pause(_ hash: String) { queue.sync { if let s = session { _ = hash.withCString { ct_pause(s, $0) } } } }
    public func resume(_ hash: String) { queue.sync { if let s = session { _ = hash.withCString { ct_resume(s, $0) } } } }
    public func setSequential(_ hash: String, _ on: Bool) { queue.sync { if let s = session { _ = hash.withCString { ct_set_sequential(s, $0, on ? 1 : 0) } } } }
    public func setLimits(_ hash: String, down: Int, up: Int) { queue.sync { if let s = session { _ = hash.withCString { ct_set_limits(s, $0, Int32(down), Int32(up)) } } } }

    public func remove(_ hash: String, deleteFiles: Bool) {
        queue.sync {
            if let s = session { _ = hash.withCString { ct_remove(s, $0, deleteFiles ? 1 : 0) } }
        }
        try? FileManager.default.removeItem(at: Paths.torrentResume.appendingPathComponent("\(hash).fastresume"))
    }

    /// Keeps a .torrent copy once metadata exists, so the job survives restarts without the swarm.
    public func saveTorrentFile(_ hash: String) -> String? {
        let path = Paths.torrentFiles.appendingPathComponent("\(hash).torrent").path
        if FileManager.default.fileExists(atPath: path) { return path }
        let ok = queue.sync { () -> Int32 in
            guard let s = session else { return 0 }
            return hash.withCString { h in path.withCString { ct_save_torrent_file(s, h, $0) } }
        }
        return ok == 1 ? path : nil
    }

    public func saveResumeData() {
        queue.sync {
            guard let s = session else { return }
            Paths.torrentResume.path.withCString { ct_save_resume_all(s, $0) }
        }
    }

    public func shutdown() {
        queue.sync {
            guard let s = session else { return }
            Paths.torrentResume.path.withCString { ct_session_free(s, $0) }
            session = nil
        }
    }

    // MARK: (piece map, trackers, streaming, blocklist, create)

    public func pieceStates(_ hash: String, buckets: Int = 300) -> TorrentPieceStates? {
        queue.sync {
            guard let s = session else { return nil }
            return decode(take(hash.withCString { ct_piece_states(s, $0, Int32(buckets)) }), as: TorrentPieceStates.self)
        }
    }

    public func trackers(_ hash: String) -> [TorrentTracker] {
        queue.sync {
            guard let s = session else { return [] }
            return decode(take(hash.withCString { ct_trackers(s, $0) }), as: [TorrentTracker].self) ?? []
        }
    }

    @discardableResult
    public func replaceTrackers(_ hash: String, urls: [String]) -> Bool {
        let js = String(decoding: (try? JSONSerialization.data(withJSONObject: ["urls": urls])) ?? Data("{}".utf8), as: UTF8.self)
        return queue.sync {
            guard let s = session else { return false }
            return hash.withCString { h in js.withCString { ct_replace_trackers(s, h, $0) } } == 1
        }
    }

    func streamInfo(_ hash: String, file: Int) -> TorrentStreamInfo? {
        queue.sync {
            guard let s = session else { return nil }
            let info = decode(take(hash.withCString { ct_stream_info(s, $0, Int32(file)) }), as: TorrentStreamInfo.self)
            return info?.error == nil ? info : nil
        }
    }

    func streamPrepare(_ hash: String, file: Int) {
        queue.sync { if let s = session { _ = hash.withCString { ct_stream_prepare(s, $0, Int32(file)) } } }
    }

    /// true = on disk, false = not yet, nil = torrent or file gone.
    func haveRange(_ hash: String, file: Int, offset: Int64, length: Int64) -> Bool? {
        queue.sync {
            guard let s = session else { return nil }
            let r = hash.withCString { ct_have_range(s, $0, Int32(file), offset, length) }
            return r < 0 ? nil : r == 1
        }
    }

    func streamSeek(_ hash: String, file: Int, offset: Int64, window: Int, clear: Bool) {
        queue.sync { if let s = session { _ = hash.withCString { ct_stream_seek(s, $0, Int32(file), offset, Int32(window), clear ? 1 : 0) } } }
    }

    /// Loads a blocklist file into the session filter ("" clears). Without a session it only counts the rules
    /// (the cached file is applied when the session starts). Returns the rule count, -1 on error.
    @discardableResult
    func setBlocklist(_ path: String) -> Int {
        // Parse (slow) outside the queue; only the cheap swap runs inside it.
        guard let list = path.withCString({ ct_blocklist_parse($0) }) else { return -1 }
        defer { ct_blocklist_free(list) }
        return queue.sync { Int(ct_blocklist_apply(session, list)) }
    }

    public struct CreateRequest: Sendable {
        public var source: String
        public var output: String
        public var trackers: [String] = []
        public var pieceSize = 0
        public var isPrivate = false
        public var comment = ""
        public init(source: String, output: String) { self.source = source; self.output = output }
    }
    public struct CreateResult: Sendable { public var path: String; public var infoHash: String; public var totalSize: Int64; public var files: Int }

    /// Hashes the source and writes a .torrent. Blocking: call from a background task.
    public static func createTorrent(_ r: CreateRequest) throws -> CreateResult {
        let d: [String: Any] = ["source": r.source, "output": r.output, "trackers": r.trackers, "piece_size": r.pieceSize,
                                "private": r.isPrivate, "comment": r.comment]
        let js = String(decoding: try JSONSerialization.data(withJSONObject: d), as: UTF8.self)
        guard let p = js.withCString({ ct_create_torrent($0) }) else { throw VideoError.failed("Create torrent failed") }
        defer { ct_free(p) }
        let obj = (try? JSONSerialization.jsonObject(with: Data(String(cString: p).utf8))) as? [String: Any]
        if let e = obj?["error"] as? String { throw VideoError.failed(e) }
        return CreateResult(path: obj?["path"] as? String ?? r.output, infoHash: obj?["info_hash"] as? String ?? "",
                            totalSize: (obj?["total_size"] as? NSNumber)?.int64Value ?? 0, files: (obj?["files"] as? NSNumber)?.intValue ?? 0)
    }

    public static func inspect(torrentFile path: String) -> TorrentMeta? {
        guard let p = path.withCString({ ct_inspect_torrent($0) }) else { return nil }
        defer { ct_free(p) }
        return try? JSONDecoder().decode(TorrentMeta.self, from: Data(String(cString: p).utf8))
    }

    public static func resumePath(_ hash: String) -> String {
        Paths.torrentResume.appendingPathComponent("\(hash).fastresume").path
    }

    /// "magnet:?xt=urn:btih:HASH&dn=Name" → (hash, name)
    public static func parseMagnet(_ m: String) -> (hash: String?, name: String?) {
        guard let comps = URLComponents(string: m) else { return (nil, nil) }
        let items = comps.queryItems ?? []
        let name = items.first { $0.name == "dn" }?.value
        let xt = items.first { $0.name == "xt" && ($0.value ?? "").hasPrefix("urn:btih:") }?.value
        return (xt.map { String($0.dropFirst("urn:btih:".count)).lowercased() }, name)
    }
}
