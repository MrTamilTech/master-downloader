import Foundation
import Network

/// Local JSON API on 127.0.0.1 for the browser extension, the `masterdl` CLI and the MCP server (docs/API.md).
public final class APIServer: @unchecked Sendable {
    public static let shared = APIServer()
    public static let version = "3.2.0"

    private var listener: NWListener?
    private let queue = DispatchQueue(label: "masterdl.api", attributes: .concurrent)
    public private(set) var port: Int = 0
    public private(set) var token: String = ""

    /// UI hook for POST /open: (url, action, startAt, title, referrer, cookies)
    public var onOpen: (@MainActor (String, String, Double?, String?, String?, String?) -> Void)?

    private init() {}

    public func start() {
        let s = SettingsStore.shared.current
        token = Self.loadOrCreateToken()
        for candidate in [s.apiPort, s.apiPort + 1, s.apiPort + 2, s.apiPort + 3] {
            do {
                let params = NWParameters.tcp
                params.requiredLocalEndpoint = NWEndpoint.hostPort(host: "127.0.0.1", port: NWEndpoint.Port(rawValue: UInt16(candidate))!)
                params.allowLocalEndpointReuse = true
                let l = try NWListener(using: params)
                l.newConnectionHandler = { [weak self] c in self?.accept(c) }
                l.start(queue: queue)
                listener = l
                port = candidate
                break
            } catch {
                continue
            }
        }
        let info: [String: Any] = ["port": port, "token": token, "version": Self.version, "pid": ProcessInfo.processInfo.processIdentifier]
        if let d = try? JSONSerialization.data(withJSONObject: info, options: [.prettyPrinted]) {
            try? d.write(to: Paths.apiInfoFile, options: .atomic)
            chmod(Paths.apiInfoFile.path, 0o600)
        }
    }

    static func loadOrCreateToken() -> String {
        if let d = try? Data(contentsOf: Paths.apiInfoFile),
           let j = try? JSONSerialization.jsonObject(with: d) as? [String: Any], let t = j["token"] as? String, t.count >= 32 {
            return t
        }
        var bytes = [UInt8](repeating: 0, count: 32)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return bytes.map { String(format: "%02x", $0) }.joined()
    }

    // MARK: connection handling

    private func accept(_ c: NWConnection) {
        c.start(queue: queue)
        var buffer = Data()
        func readMore() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 20) { [weak self] data, _, complete, err in
                guard let self else { return }
                if let data { buffer.append(data) }
                if let req = Request.parse(buffer) {
                    Task { await self.handle(req, on: c) }
                    return
                }
                if complete || err != nil || buffer.count > 8 << 20 { c.cancel(); return }
                readMore()
            }
        }
        readMore()
    }

    struct Request {
        var method: String
        var path: String
        var query: [String: String]
        var headers: [String: String]
        var body: Data

        static func parse(_ d: Data) -> Request? {
            guard let r = d.range(of: Data("\r\n\r\n".utf8)) else { return nil }
            let head = String(decoding: d[d.startIndex..<r.lowerBound], as: UTF8.self)
            var lines = head.components(separatedBy: "\r\n")
            let first = lines.removeFirst().split(separator: " ")
            guard first.count >= 2 else { return nil }
            var headers: [String: String] = [:]
            for l in lines {
                guard let c = l.firstIndex(of: ":") else { continue }
                headers[l[..<c].lowercased()] = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
            }
            let length = Int(headers["content-length"] ?? "0") ?? 0
            let bodyStart = r.upperBound
            guard d.count - bodyStart >= length else { return nil }
            let body = d.subdata(in: bodyStart..<(bodyStart + length))
            let target = String(first[1])
            let comps = URLComponents(string: "http://x" + target)
            var q: [String: String] = [:]
            for item in comps?.queryItems ?? [] { q[item.name] = item.value ?? "" }
            return Request(method: String(first[0]).uppercased(), path: comps?.path ?? target, query: q, headers: headers, body: body)
        }

        var json: [String: Any] { (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] ?? [:] }
    }

    static func isExtensionOrigin(_ o: String) -> Bool {
        o.hasPrefix("chrome-extension://") || o.hasPrefix("moz-extension://") || o.hasPrefix("safari-web-extension://")
    }

    private func respond(_ c: NWConnection, _ status: Int, _ obj: Any, origin: String?) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
        var head = "HTTP/1.1 \(status) \(status < 400 ? "OK" : "Error")\r\nContent-Type: application/json; charset=utf-8\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        if let origin, Self.isExtensionOrigin(origin) {
            head += "Access-Control-Allow-Origin: \(origin)\r\nAccess-Control-Allow-Headers: Content-Type, X-MasterDL-Token\r\nAccess-Control-Allow-Methods: GET, POST, DELETE, OPTIONS\r\nAccess-Control-Allow-Private-Network: true\r\n"
        }
        head += "\r\n"
        var out = Data(head.utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func handle(_ r: Request, on c: NWConnection) async {
        let origin = r.headers["origin"]
        if let origin, !Self.isExtensionOrigin(origin) {
            respond(c, 403, ["error": "Origin not allowed"], origin: nil)
            return
        }
        if r.method == "OPTIONS" { respond(c, 204, [:] as [String: Any], origin: origin); return }
        // Routes that take local file paths never get the extension-origin no-token exemption.
        let needsToken = origin == nil || Self.requiresToken(r.method, r.path)
        if needsToken && r.headers["x-masterdl-token"] != token && r.path != "/health" {
            respond(c, 401, ["error": "Missing or wrong X-MasterDL-Token (see ~/Library/Application Support/Master Downloader/api.json)"], origin: nil)
            return
        }
        do {
            let (status, obj) = try await route(r)
            respond(c, status, obj, origin: origin)
        } catch let d as DuplicateError {
            respond(c, 409, ["error": d.localizedDescription, "job": Self.encode(d.existing)], origin: origin)
        } catch {
            respond(c, 400, ["error": (error as? LocalizedError)?.errorDescription ?? error.localizedDescription], origin: origin)
        }
    }

    /// POST /transcribe and POST /torrent/stream take local paths/ids: always token-gated.
    static func requiresToken(_ method: String, _ path: String) -> Bool {
        let p = "/" + path.split(separator: "/").joined(separator: "/")
        return method.uppercased() == "POST" && (p == "/transcribe" || p == "/torrent/stream")
    }

    // MARK: routes

    func route(_ r: Request) async throws -> (Int, Any) {
        let parts = r.path.split(separator: "/").map(String.init)
        let m = await DownloadManager.shared
        switch (r.method, parts.first ?? "") {
        case ("GET", "health"):
            let tools = await m.tools
            let nets = await m.networks.count
            return (200, ["ok": true, "app": "Master Downloader", "version": Self.version, "networks": nets,
                          "tools": ["ytdlp": tools.ytdlp != nil, "ffmpeg": tools.ffmpeg != nil]])
        case ("GET", "sites"):
            return (200, ["media_hosts": Links.mediaHosts])
        case ("GET", "networks"):
            let nets = await m.networks
            return (200, ["networks": nets.map { ["name": $0.name, "displayName": $0.displayName, "type": $0.type, "addresses": $0.addresses, "enabled": $0.enabled] }])
        case ("POST", "probe"):
            guard let url = r.json["url"] as? String else { throw APIError("url required") }
            let info = try await LinkResolver.resolve(url)
            return (200, Self.encode(info))
        case ("POST", "add"):
            return try await add(r.json)
        case ("POST", "transcribe"):
            // Transcribe any local media file; waits for the .srt (can take minutes).
            guard let path = r.json["path"] as? String, !path.isEmpty else { throw APIError("path required") }
            let srt = try await Whisper.transcribe(file: (path as NSString).expandingTildeInPath, language: r.json["language"] as? String)
            return (200, ["srt": srt, "path": (path as NSString).expandingTildeInPath])
        case ("POST", "open"):
            let j = r.json
            guard let url = j["url"] as? String else { throw APIError("url required") }
            let action = j["action"] as? String ?? "add"
            let start = (j["start_at"] as? Double) ?? (j["start_at"] as? Int).map(Double.init)
            if let h = onOpen {
                await MainActor.run { h(url, action, start, j["title"] as? String, j["referrer"] as? String, j["cookies"] as? String) }
            }
            return (200, ["ok": true])
        case ("GET", "jobs") where parts.count == 1:
            let limit = Int(r.query["limit"] ?? "") ?? 200
            var list = await m.jobs
            if let st = r.query["status"], !st.isEmpty { list = list.filter { $0.status.rawValue == st } }
            return (200, ["jobs": list.prefix(limit).map(Self.encode)])
        case (_, "jobs") where parts.count >= 2:
            let id = try await resolveID(parts[1])
            let action = parts.count >= 3 ? parts[2] : ""
            switch (r.method, action) {
            case ("GET", ""):
                guard let j = await m.job(id) else { throw APIError("No such job") }
                return (200, ["job": Self.encode(j)])
            case ("GET", "wait"):
                let timeout = min(Double(r.query["timeout"] ?? "600") ?? 600, 3600)
                let deadline = Date().addingTimeInterval(timeout)
                while Date() < deadline {
                    guard let j = await m.job(id) else { throw APIError("No such job") }
                    if [.completed, .failed, .canceled, .seeding].contains(j.status) { return (200, ["job": Self.encode(j), "timed_out": false]) }
                    try await Task.sleep(nanoseconds: 500_000_000)
                }
                guard let j = await m.job(id) else { throw APIError("No such job") }
                return (200, ["job": Self.encode(j), "timed_out": true])
            case ("POST", "pause"): await m.pause(id)
            case ("POST", "resume"): await m.resume(id)
            case ("POST", "retry"): await m.retry(id)
            case ("POST", "link"):
                guard let url = r.json["url"] as? String, !url.isEmpty else { throw APIError("url required") }
                try await m.refreshLink(id, to: url)
            case ("POST", "move"):
                guard let to = QueueMove(rawValue: r.json["to"] as? String ?? "") else { throw APIError("to must be up, down or next") }
                guard await m.job(id)?.status == .queued else { throw APIError("Only downloads that wait in line can be moved") }
                await m.moveInQueue([id], to)
            // ===== video =====
            case ("POST", "stop"):
                guard await m.stopRecording(id) else { throw APIError("This download isn't a live recording in progress") }
                // Give ffmpeg a moment to close the file so the reply already shows the finished job.
                for _ in 0..<30 {
                    try await Task.sleep(nanoseconds: 300_000_000)
                    guard let j = await m.job(id), j.status.isActive else { break }
                }
            case ("POST", "transcribe"):
                let lang = r.json["language"] as? String
                guard Whisper.cli != nil else { throw WhisperError.noCLI }
                guard Whisper.findModel() != nil else { throw WhisperError.noModel }
                if r.json["wait"] as? Bool == true {
                    try await m.transcribeNow(id, language: lang)
                } else {
                    guard let j = await m.job(id), j.outputPath != nil else { throw APIError("This job has no finished file to transcribe") }
                    await m.transcribe(id, language: lang)
                }
            case ("POST", "split_chapters"):
                _ = try await m.splitByChapters(id)
            // ===== end video =====
            case ("POST", "files"):
                guard let p = r.json["priorities"] as? [Int] else { throw APIError("priorities required") }
                await m.setTorrentFiles(id, priorities: p)
            case ("DELETE", ""):
                let del = r.query["delete_files"] == "1" || r.query["delete_files"] == "true"
                await m.remove(id, deleteFiles: del)
                return (200, ["ok": true])
            default:
                throw APIError("Unknown endpoint \(r.method) \(r.path)")
            }
            guard let j = await m.job(id) else { return (200, ["ok": true]) }
            return (200, ["job": Self.encode(j)])
        default:
            if let extra = try await APIExtensions.route(r) { return extra }
            return (404, ["error": "Unknown endpoint \(r.method) \(r.path)"])
        }
    }

    /// Accepts a full id or a unique prefix (the CLI shows 8 characters).
    private func resolveID(_ s: String) async throws -> String {
        let ids = await DownloadManager.shared.jobs.map(\.id)
        if ids.contains(s) { return s }
        let matches = ids.filter { $0.lowercased().hasPrefix(s.lowercased()) }
        guard matches.count == 1 else { throw APIError(matches.isEmpty ? "No such job" : "Ambiguous id") }
        return matches[0]
    }

    private func add(_ j: [String: Any]) async throws -> (Int, Any) {
        guard let url = j["url"] as? String, !url.isEmpty else { throw APIError("url required") }
        var o = AddOptions()
        switch j["kind"] as? String ?? "auto" {
        case "file": o.kind = .file
        case "video": o.kind = .video
        case "audio": o.kind = .audio
        case "torrent": o.kind = .torrent
        default: break
        }
        let s = SettingsStore.shared.current
        var v = VideoOptions()
        v.quality = j["quality"] as? String ?? (j["quality"] as? Int).map(String.init) ?? s.defaultQuality
        v.container = j["container"] as? String ?? s.defaultContainer
        v.preciseCut = j["precise"] as? Bool ?? s.preciseClips
        v.subtitles = j["subtitles"] as? Bool ?? s.embedSubtitles
        v.subtitleLanguages = s.subtitleLanguages
        v.sponsorBlock = j["sponsorblock"] as? Bool ?? s.sponsorBlock
        if let a = j["audio_format"] as? String, !a.isEmpty { v.audioFormat = a; if o.kind == nil { o.kind = .audio } }
        if o.kind == .audio && v.audioFormat == nil { v.audioFormat = s.defaultAudioFormat }
        if let l = j["audio_language"] as? String, !l.isEmpty {
            guard AudioLanguage.safe(l) != nil else { throw APIError("audio_language must be a language code such as en, hi or es-419") }
            v.audioLanguage = l
        }
        v.clipStart = Self.seconds(j["clip_start"])
        v.clipEnd = Self.seconds(j["clip_end"])
        // ===== video =====
        if let list = j["clips"] as? [[String: Any]] {
            let parsed = list.compactMap { c -> ClipRange? in
                guard let s0 = Self.seconds(c["start"]) else { return nil }
                let e0 = Self.seconds(c["end"])
                if let e0, e0 <= s0 { return nil }
                return ClipRange(start: s0, end: e0, label: (c["label"] as? String).flatMap { $0.isEmpty ? nil : $0 })
            }
            if parsed.count != list.count { throw APIError("Every clip needs a start before its end (seconds or m:ss)") }
            v.clips = parsed
        }
        if let b = j["split_chapters"] as? Bool { v.splitChapters = b }
        if let t = j["translate_subs"] as? String { v.translateSubtitlesTo = t.trimmingCharacters(in: .whitespaces) }
        if let b = j["live_from_start"] as? Bool { v.liveFromStart = b }
        v.liveMaxSeconds = Self.seconds(j["live_duration"])
        // ===== end video =====
        o.video = v
        if let items = j["playlist_items"] as? [Int] { o.playlistSelection = items }
        o.torrentPriorities = j["torrent_files"] as? [Int]
        o.folder = (j["folder"] as? String).map { ($0 as NSString).expandingTildeInPath }
        o.filename = j["filename"] as? String
        o.start = j["start"] as? Bool ?? true
        o.checksum = j["checksum"] as? String
        o.headers = j["headers"] as? [String: String]
        o.cookies = j["cookies"] as? String
        o.referrer = j["referrer"] as? String
        if let ref = o.referrer { o.headers = (o.headers ?? [:]).merging(["Referer": ref]) { a, _ in a } }
        o.allowDuplicate = j["allow_duplicate"] as? Bool ?? false
        o.source = JobSource(rawValue: j["source"] as? String ?? "api") ?? .api
        if let at = j["schedule_at"] as? String { o.scheduledAt = ISO8601DateFormatter().date(from: at) }
        let m = await DownloadManager.shared
        let job = try await m.add(url: url, options: o)
        return (200, ["job": Self.encode(job)])
    }

    static func seconds(_ any: Any?) -> Double? {
        if let d = any as? Double { return d }
        if let i = any as? Int { return Double(i) }
        guard let s = any as? String, !s.isEmpty else { return nil }
        let parts = s.split(separator: ":").compactMap { Double($0) }
        return parts.reduce(0) { $0 * 60 + $1 }
    }

    static let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.dateEncodingStrategy = .iso8601
        return e
    }()

    public static func encode(_ j: Job) -> [String: Any] {
        var d = ((try? JSONSerialization.jsonObject(with: encoder.encode(j))) as? [String: Any]) ?? [:]
        d["progress"] = j.progress
        d.removeValue(forKey: "segments")
        d.removeValue(forKey: "cookies")
        d.removeValue(forKey: "headers")
        return d
    }

    static func encode(_ i: LinkInfo) -> [String: Any] {
        var d = ((try? JSONSerialization.jsonObject(with: encoder.encode(i))) as? [String: Any]) ?? [:]
        d.removeValue(forKey: "previewHeaders")
        d["audioLanguages"] = AudioLanguage.list(i.formats).map { ["code": $0.code, "original": $0.original] as [String: Any] }
        if var f = d["formats"] as? [Any], f.count > 40 { f = Array(f.suffix(40)); d["formats"] = f }
        return d
    }
}

struct APIError: LocalizedError {
    let message: String
    init(_ m: String) { message = m }
    var errorDescription: String? { message }
}
