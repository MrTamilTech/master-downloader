import Foundation

// Torrent: shared value types, proxy parsing and the per-second hook.

public struct TorrentPieceStates: Decodable, Sendable {
    public var pieces: Int
    public var have: Int
    /// Per bucket: percent of its pieces on disk (0...100).
    public var map: [Int]
    /// Per bucket: 1 when one of its pieces is being downloaded right now.
    public var active: [Int]
}

public struct TorrentTracker: Decodable, Sendable, Identifiable, Hashable {
    public var url: String
    public var tier: Int
    public var status: String      // Working, Updating, Contacting, Error, Not contacted
    public var message: String
    public var seeds: Int          // -1 = unknown
    public var peers: Int
    public var fails: Int
    public var id: String { url }
}

struct TorrentStreamInfo: Decodable {
    var abs_path: String = ""
    var size: Int64 = 0
    var piece_length: Int64 = 1
    var first_piece: Int64 = 0
    var last_piece: Int64 = 0
    var file_offset: Int64 = 0
    var num_pieces: Int = 0
    var error: String?
}

/// "http://h:p" or "socks5://[u:p@]h:p" → the proxy_* keys the C++ session settings understand.
public enum TorrentProxy {
    public static func settings(_ raw: String) -> [String: Any] {
        let t = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !t.isEmpty, let u = URL(string: t.contains("://") ? t : "http://" + t), let host = u.host, !host.isEmpty else {
            return ["proxy_type": "none"]
        }
        let scheme = (u.scheme ?? "http").lowercased()
        let hasAuth = !(u.user ?? "").isEmpty
        let type: String
        switch scheme {
        case "socks4": type = "socks4"
        case "socks5", "socks5h", "socks": type = hasAuth ? "socks5_pw" : "socks5"
        default: type = hasAuth ? "http_pw" : "http"
        }
        let port = u.port ?? (scheme.hasPrefix("socks") ? 1080 : 8080)
        return ["proxy_type": type, "proxy_host": host, "proxy_port": port,
                "proxy_user": u.user?.removingPercentEncoding ?? "", "proxy_pass": u.password?.removingPercentEncoding ?? ""]
    }
}

public enum Torrent {
    /// Called every second from DownloadManager.pollTorrents.
    @MainActor public static func tick() {
        TorrentBlocklist.tick()
    }

    public static let videoExtensions: Set<String> = ["mp4", "m4v", "mkv", "mov", "avi", "webm", "wmv", "flv", "ts", "m2ts", "mpg", "mpeg", "ogv"]

    public static func isVideo(_ path: String) -> Bool {
        videoExtensions.contains((path as NSString).pathExtension.lowercased())
    }

    /// Video files of a torrent, largest first.
    public static func videoFiles(_ job: Job) -> [TorrentFileEntry] {
        (job.torrentFiles ?? []).filter { isVideo($0.path) }.sorted { $0.size > $1.size }
    }
}
