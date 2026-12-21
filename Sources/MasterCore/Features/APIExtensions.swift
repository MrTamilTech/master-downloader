import Foundation

/// API routes. Called for any path the core router does not know.
/// Return nil to fall through to 404.
enum APIExtensions {
    static func route(_ r: APIServer.Request) async throws -> (Int, Any)? {
        // Safety net: if nobody called RemoteServer.shared.start() at launch, the first unknown API call does.
        RemoteServer.shared.start()
        switch (r.method, r.path) {
        case ("GET", "/remote"):
            // Local status for the CLI / UI: {"enabled":bool,"running":bool,"status":"…","port":n}
            let s = SettingsStore.shared.current
            return (200, ["enabled": s.remoteEnabled, "running": RemoteServer.shared.isRunning,
                          "status": RemoteServer.shared.status, "port": s.remotePort])
        case ("POST", "/torrent/stream"):
            // {"id": jobID, "file": index} → {"url": "http://127.0.0.1:…"} streamable while it downloads.
            guard let id = r.json["id"] as? String else { throw APIError("id required") }
            let file = r.json["file"] as? Int ?? 0
            let url = try await DownloadManager.shared.streamTorrentFile(id, fileIndex: file)
            return (200, ["url": url.absoluteString])
        default:
            return nil
        }
    }
}
