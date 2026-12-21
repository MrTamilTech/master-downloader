import Foundation
import Network

/// "Play now": a loopback HTTP server that serves a torrent file's bytes while it downloads.
/// Range requests are answered with 206; each chunk waits until the pieces covering it are on disk,
/// and piece deadlines follow the player's position (start, rolling window, tail for the mp4 moov atom).
public final class TorrentStreamer: @unchecked Sendable {
    public static let shared = TorrentStreamer()

    private let queue = DispatchQueue(label: "masterdl.torrent.stream")
    private var listener: NWListener?
    private var port: UInt16 = 0
    private var infoCache: [String: TorrentStreamInfo] = [:]
    private let lock = NSLock()
    private let chunk = 256 * 1024

    private init() {}

    /// Starts the server on first use. The URL stays valid until the torrent is removed.
    public func streamURL(hash: String, fileIndex: Int, name: String) async throws -> URL {
        guard let info = TorrentEngine.shared.streamInfo(hash, file: fileIndex) else {
            throw VideoError.failed("The torrent has no metadata yet")
        }
        cache(hash, fileIndex, info)
        TorrentEngine.shared.streamSeek(hash, file: fileIndex, offset: 0, window: window(info), clear: true)
        let port = try await ensureListener()
        let enc = name.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? "video"
        return URL(string: "http://127.0.0.1:\(port)/s/\(hash)/\(fileIndex)/\(enc)")!
    }

    private func cache(_ hash: String, _ file: Int, _ info: TorrentStreamInfo) {
        lock.lock(); infoCache["\(hash)/\(file)"] = info; lock.unlock()
    }

    private func info(_ hash: String, _ file: Int) -> TorrentStreamInfo? {
        lock.lock(); let c = infoCache["\(hash)/\(file)"]; lock.unlock()
        if let c { return c }
        guard let i = TorrentEngine.shared.streamInfo(hash, file: file) else { return nil }
        cache(hash, file, i)
        return i
    }

    /// About 24 MB ahead of the playhead, between 4 and 64 pieces.
    private func window(_ i: TorrentStreamInfo) -> Int { max(4, min(64, Int(24 << 20) / Int(max(i.piece_length, 1)))) }

    private func ensureListener() async throws -> UInt16 {
        lock.lock()
        if let l = listener, l.state == .ready, port != 0 { let p = port; lock.unlock(); return p }
        lock.unlock()
        let params = NWParameters.tcp
        params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: .any)
        let l = try NWListener(using: params)
        l.newConnectionHandler = { [weak self] c in
            c.start(queue: self?.queue ?? .global())
            Task { await self?.serve(c) }
        }
        let p: UInt16 = try await withCheckedThrowingContinuation { cont in
            let done = Locked(false)
            l.stateUpdateHandler = { state in
                guard !done.get() else { return }
                switch state {
                case .ready: done.set(true); cont.resume(returning: l.port?.rawValue ?? 0)
                case .failed(let e): done.set(true); cont.resume(throwing: e)
                default: break
                }
            }
            l.start(queue: queue)
        }
        lock.lock(); listener = l; port = p; lock.unlock()
        return p
    }

    // MARK: connection

    private final class Alive: @unchecked Sendable { var ok = true }

    private func serve(_ c: NWConnection) async {
        let alive = Alive()
        c.stateUpdateHandler = { s in
            switch s { case .failed, .cancelled: alive.ok = false; default: break }
        }
        defer { c.cancel() }
        guard let req = await readRequest(c) else { return }
        // A GET has no body, so anything arriving here is EOF or an error: the player went away.
        c.receive(minimumIncompleteLength: 1, maximumLength: 1) { _, _, complete, error in
            if complete || error != nil { alive.ok = false }
        }
        let lines = req.components(separatedBy: "\r\n")
        let parts = (lines.first ?? "").split(separator: " ").map(String.init)
        guard parts.count >= 2, ["GET", "HEAD"].contains(parts[0]) else { return await send(c, status: "405 Method Not Allowed", headers: [:], body: nil) }
        var headers: [String: String] = [:]
        for l in lines.dropFirst() {
            if let i = l.firstIndex(of: ":") { headers[l[..<i].lowercased()] = l[l.index(after: i)...].trimmingCharacters(in: .whitespaces) }
        }
        // /s/<hash>/<fileIndex>/<name>
        let path = parts[1].split(separator: "?").first.map(String.init) ?? parts[1]
        let seg = path.split(separator: "/").map(String.init)
        guard seg.count >= 4, seg[0] == "s", let file = Int(seg[2]), let info = info(seg[1], file) else {
            return await send(c, status: "404 Not Found", headers: [:], body: nil)
        }
        let hash = seg[1]
        let size = info.size
        let name = (seg.dropFirst(3).joined(separator: "/")).removingPercentEncoding ?? "video"
        var start: Int64 = 0, end = size - 1
        var status = "200 OK"
        if let r = headers["range"], r.lowercased().hasPrefix("bytes=") {
            let spec = r.dropFirst(6).split(separator: ",").first.map(String.init) ?? ""
            let ab = spec.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map(String.init)
            if ab.count == 2 {
                if ab[0].isEmpty, let n = Int64(ab[1]) { start = max(0, size - n) }
                else if let a = Int64(ab[0]) { start = a; if let b = Int64(ab[1]) { end = min(b, size - 1) } }
                else { start = -1 }
            }
            if start < 0 || start >= size || end < start {
                return await send(c, status: "416 Range Not Satisfiable", headers: ["Content-Range": "bytes */\(size)"], body: nil)
            }
            status = "206 Partial Content"
        }
        var h: [String: String] = ["Content-Type": Self.mime(name), "Accept-Ranges": "bytes", "Content-Length": "\(end - start + 1)", "Cache-Control": "no-store"]
        if status.hasPrefix("206") { h["Content-Range"] = "bytes \(start)-\(end)/\(size)" }
        if size == 0 { h["Content-Length"] = "0" }
        await send(c, status: status, headers: h, body: nil, closeAfter: parts[0] == "HEAD" || size == 0)
        guard parts[0] == "GET", size > 0 else { return }

        let eng = TorrentEngine.shared
        let win = window(info)
        eng.streamSeek(hash, file: file, offset: start, window: win, clear: true)
        var pos = start
        var lastPiece = (info.file_offset + pos) / max(info.piece_length, 1)
        var fh: FileHandle?
        defer { try? fh?.close() }
        while pos <= end, alive.ok {
            let len = Int(min(Int64(chunk), end - pos + 1))
            // Wait for the pieces; the deadlines are already set, so this is mostly network time.
            // Give up after 60 s without any new data, or as soon as the torrent is paused or removed.
            var lastProgress = Date(), lastCheck = Date(), lastDone: Int64 = -1
            while alive.ok {
                guard let have = eng.haveRange(hash, file: file, offset: pos, length: Int64(len)) else { return }
                if have { break }
                let now = Date()
                if now.timeIntervalSince(lastCheck) >= 1 {
                    lastCheck = now
                    guard let st = eng.statuses().first(where: { $0.info_hash.lowercased() == hash.lowercased() }), !st.paused else { return }
                    if st.total_wanted_done != lastDone { lastDone = st.total_wanted_done; lastProgress = now }
                }
                if now.timeIntervalSince(lastProgress) > 60 { return }
                try? await Task.sleep(nanoseconds: 150_000_000)
            }
            guard alive.ok else { return }
            var data = Data()
            for attempt in 0..<40 where alive.ok {
                if fh == nil { fh = FileHandle(forReadingAtPath: info.abs_path) }
                if let f = fh {
                    try? f.seek(toOffset: UInt64(pos))
                    data = (try? f.read(upToCount: len)) ?? Data()
                    if data.count == len { break }
                }
                if attempt == 39 { return }
                try? await Task.sleep(nanoseconds: 100_000_000)   // the write may still be landing on disk
            }
            guard data.count == len, await sendBody(c, data) else { return }
            pos += Int64(len)
            let piece = (info.file_offset + pos) / max(info.piece_length, 1)
            if piece != lastPiece {
                lastPiece = piece
                eng.streamSeek(hash, file: file, offset: pos, window: win, clear: false)
            }
        }
    }

    private func readRequest(_ c: NWConnection) async -> String? {
        var buf = Data()
        let end = Data("\r\n\r\n".utf8)
        while buf.count < 16384 {
            let part: Data? = await withCheckedContinuation { cont in
                c.receive(minimumIncompleteLength: 1, maximumLength: 4096) { d, _, _, e in cont.resume(returning: e == nil ? d : nil) }
            }
            guard let part, !part.isEmpty else { return nil }
            buf.append(part)
            if buf.range(of: end) != nil { return String(decoding: buf, as: UTF8.self) }
        }
        return nil
    }

    private func send(_ c: NWConnection, status: String, headers: [String: String], body: Data?, closeAfter: Bool = true) async {
        var head = "HTTP/1.1 \(status)\r\n"
        for (k, v) in headers { head += "\(k): \(v)\r\n" }
        if headers["Content-Length"] == nil { head += "Content-Length: \(body?.count ?? 0)\r\n" }
        head += "Connection: close\r\n\r\n"
        _ = await sendBody(c, Data(head.utf8) + (body ?? Data()))
    }

    private func sendBody(_ c: NWConnection, _ d: Data) async -> Bool {
        await withCheckedContinuation { cont in
            c.send(content: d, completion: .contentProcessed { cont.resume(returning: $0 == nil) })
        }
    }

    static func mime(_ name: String) -> String {
        switch (name as NSString).pathExtension.lowercased() {
        case "mp4", "m4v": return "video/mp4"
        case "mkv": return "video/x-matroska"
        case "webm": return "video/webm"
        case "mov": return "video/quicktime"
        case "avi": return "video/x-msvideo"
        case "ts", "m2ts": return "video/mp2t"
        case "mpg", "mpeg": return "video/mpeg"
        case "mp3": return "audio/mpeg"
        case "m4a": return "audio/mp4"
        case "flac": return "audio/flac"
        default: return "application/octet-stream"
        }
    }
}
