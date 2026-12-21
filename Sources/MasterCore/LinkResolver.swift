import Foundation

/// Works out what any link is: a file, a video/audio page (via yt-dlp), a playlist, or a torrent.
public enum LinkResolver {
    public static func resolve(_ raw: String, headers: [String: String] = [:], cookies: String? = nil) async throws -> LinkInfo {
        let s = raw.trimmingCharacters(in: .whitespacesAndNewlines)

        if Links.isMagnet(s) {
            let (hash, name) = TorrentEngine.parseMagnet(s)
            var info = LinkInfo(kind: .torrent, url: s)
            info.title = name ?? hash.map { "Torrent \($0.prefix(8))" } ?? "Torrent"
            info.infoHash = hash
            return info
        }

        if s.hasPrefix("/") || s.hasPrefix("file://") {
            let path = s.hasPrefix("file://") ? (URL(string: s)?.path ?? s) : s
            if path.lowercased().hasSuffix(".torrent") { return try torrentFile(path, url: s) }
            throw VideoError.unsupported("Only .torrent files can be opened from disk")
        }

        guard let url = URL(string: s), let scheme = url.scheme?.lowercased(), ["http", "https", "ftp"].contains(scheme) else {
            throw VideoError.unsupported("That doesn't look like a link")
        }

        // Media sites: straight to yt-dlp.
        if Links.looksLikeMediaPage(s) && !Links.looksLikeFile(s) {
            do { return try await VideoEngine.shared.probe(s) } catch {
                // Fall through: maybe a direct file on that host.
                if let p = try? await Probe.run(url, headers: headers, cookies: cookies), !p.isHTML {
                    return fileInfo(p, url: s)
                }
                throw error
            }
        }

        let probe: ProbeResult
        do {
            // A server that accepts connections but never answers must not leave "Checking link" spinning for minutes.
            probe = try await withTimeout(45) { try await Probe.run(url, headers: headers, cookies: cookies) }
        } catch HTTPError.timeout {
            throw VideoError.unsupported("The server didn't answer within 45 seconds. Check the link, or try again later.")
        } catch {
            if let info = try? await VideoEngine.shared.probe(s) { return info }
            throw error
        }

        if probe.isTorrent {
            let tmp = Paths.dir("tmp").appendingPathComponent(UUID().uuidString + ".torrent")
            var req = URLRequest(url: probe.finalURL)
            for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
            let (data, _) = try await URLSession.shared.data(for: req)
            try data.write(to: tmp)
            return try torrentFile(tmp.path, url: s)
        }

        if probe.isHTML {
            // A web page: let yt-dlp find the media on it (its generic extractor also finds embedded players).
            do { return try await VideoEngine.shared.probe(s) } catch {
                throw VideoError.unsupported("No downloadable file or video was found on this page.")
            }
        }

        // Media files can still be clipped / converted.
        if let mime = probe.mimeType, mime.hasPrefix("video/") || mime.contains("mpegurl") || mime.contains("dash+xml") {
            var info = fileInfo(probe, url: s)
            if mime.contains("mpegurl") || mime.contains("dash") { info.kind = .media }
            info.previewURL = probe.finalURL.absoluteString
            return info
        }
        return fileInfo(probe, url: s)
    }

    static func fileInfo(_ p: ProbeResult, url: String) -> LinkInfo {
        var info = LinkInfo(kind: .file, url: url)
        info.finalURL = p.finalURL.absoluteString
        info.filename = p.filename
        info.title = p.filename
        info.size = p.size
        info.mimeType = p.mimeType
        info.resumable = p.resumable
        info.etag = p.etag
        info.lastModified = p.lastModified
        info.site = p.finalURL.host
        return info
    }

    static func torrentFile(_ path: String, url: String) throws -> LinkInfo {
        guard let meta = TorrentEngine.inspect(torrentFile: path), meta.error == nil else {
            throw VideoError.unsupported("Not a valid .torrent file")
        }
        var info = LinkInfo(kind: .torrent, url: path)
        info.title = meta.name
        info.size = meta.total_size
        info.infoHash = meta.info_hash
        info.torrentFiles = meta.files?.map { TorrentFileEntry(index: $0.index, path: $0.path, size: $0.size) }
        info.finalURL = url
        return info
    }
}
