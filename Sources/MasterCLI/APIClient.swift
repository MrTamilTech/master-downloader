import Foundation

// MARK: - Errors

enum CLIError: Error, CustomStringConvertible {
    /// The app isn't running (no api.json, or nothing listening on the port).
    case notRunning
    /// The token was rejected (401/403).
    case unauthorized(String)
    /// The API answered with a non-2xx status.
    case api(status: Int, message: String, body: JSON?)
    /// Bad command-line usage / bad tool arguments.
    case usage(String)
    /// Anything else, already phrased for humans.
    case message(String)

    static let notRunningText = "Master Downloader isn't running — open Master Downloader.app"

    var description: String {
        switch self {
        case .notRunning: return CLIError.notRunningText
        case .unauthorized(let m): return m
        case .api(_, let m, _): return m
        case .usage(let m): return m
        case .message(let m): return m
        }
    }
}

// MARK: - Configuration

struct APIConfig {
    var base: URL
    var token: String?

    /// Default directory holding api.json; `MASTERDL_HOME` overrides it.
    static var homeDirectory: URL {
        let env = ProcessInfo.processInfo.environment
        if let home = env["MASTERDL_HOME"], !home.isEmpty {
            return URL(fileURLWithPath: (home as NSString).expandingTildeInPath, isDirectory: true)
        }
        return URL(fileURLWithPath: NSHomeDirectory(), isDirectory: true)
            .appendingPathComponent("Library/Application Support/Master Downloader", isDirectory: true)
    }

    /// Resolution order: MASTERDL_API (+ MASTERDL_TOKEN) → api.json in MASTERDL_HOME / Application Support.
    static func load() throws -> APIConfig {
        let env = ProcessInfo.processInfo.environment
        let fileURL = homeDirectory.appendingPathComponent("api.json")
        var file: JSON?
        if let data = try? Data(contentsOf: fileURL) { file = try? JSON.parse(data) }
        let fileToken = file?["token"]?.text
        let envToken = env["MASTERDL_TOKEN"].flatMap { $0.isEmpty ? nil : $0 }

        if let api = env["MASTERDL_API"], !api.isEmpty {
            var s = api.trimmingCharacters(in: .whitespaces)
            while s.hasSuffix("/") { s.removeLast() }
            if !s.contains("://") { s = "http://" + s }
            guard let url = URL(string: s) else { throw CLIError.usage("MASTERDL_API is not a valid URL: \(api)") }
            return APIConfig(base: url, token: envToken ?? fileToken)
        }

        guard let file else { throw CLIError.notRunning }
        guard let port = file["port"]?.int, port > 0, port < 65536 else {
            throw CLIError.message("\(fileURL.path) has no valid \"port\" — restart Master Downloader.app")
        }
        return APIConfig(base: URL(string: "http://127.0.0.1:\(port)")!, token: envToken ?? fileToken)
    }
}

// MARK: - Client

struct AddResult {
    var job: JSON
    var count: Int
    /// True when the API answered 409 (link already in Master Downloader) and returned the existing job.
    var duplicate: Bool
    var duplicateMessage: String?
}

struct WaitResult {
    var job: JSON
    var timedOut: Bool
}

/// Thin async wrapper around the Master Downloader local HTTP API (docs/API.md).
final class LocalAPI {
    let config: APIConfig
    let source: String
    private let session: URLSession

    static let terminalStatuses: Set<String> = ["completed", "failed", "canceled"]
    /// Statuses after which the payload is on disk (a seeding torrent is complete).
    static let finishedStatuses: Set<String> = ["completed", "failed", "canceled", "seeding"]

    init(config: APIConfig, source: String) {
        self.config = config
        self.source = source
        let cfg = URLSessionConfiguration.ephemeral
        cfg.timeoutIntervalForRequest = 60
        cfg.timeoutIntervalForResource = 7 * 24 * 3600
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        cfg.httpMaximumConnectionsPerHost = 8
        cfg.connectionProxyDictionary = [:]  // never route 127.0.0.1 through a proxy
        session = URLSession(configuration: cfg)
    }

    static func connect(source: String) throws -> LocalAPI {
        LocalAPI(config: try APIConfig.load(), source: source)
    }

    // MARK: Raw request

    struct Response {
        var status: Int
        var data: Data
        var json: JSON?
    }

    func request(_ method: String, _ path: String, query: [String: String] = [:], body: JSON? = nil,
                 timeout: TimeInterval = 30, allowStatus: Set<Int> = []) async throws -> Response
    {
        var comps = URLComponents(url: config.base, resolvingAgainstBaseURL: false)!
        comps.path = (comps.path.hasSuffix("/") ? String(comps.path.dropLast()) : comps.path) + path
        if !query.isEmpty {
            comps.queryItems = query.keys.sorted().map { URLQueryItem(name: $0, value: query[$0]) }
        }
        guard let url = comps.url else { throw CLIError.message("Bad request URL for \(path)") }
        var req = URLRequest(url: url, timeoutInterval: timeout)
        req.httpMethod = method
        req.setValue("application/json", forHTTPHeaderField: "Accept")
        req.setValue("masterdl-\(source)/\(CLIInfo.version)", forHTTPHeaderField: "User-Agent")
        if let token = config.token { req.setValue(token, forHTTPHeaderField: "X-MasterDL-Token") }
        if let body {
            req.setValue("application/json", forHTTPHeaderField: "Content-Type")
            req.httpBody = Data(body.serialized().utf8)
        }

        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch let e as URLError {
            switch e.code {
            case .cannotConnectToHost, .cannotFindHost, .networkConnectionLost, .notConnectedToInternet,
                 .dnsLookupFailed, .resourceUnavailable:
                throw CLIError.notRunning
            case .timedOut:
                throw CLIError.message("Master Downloader didn't answer within \(Int(timeout))s (\(method) \(path))")
            case .cancelled:
                throw CancellationError()
            default:
                throw CLIError.message("Couldn't reach Master Downloader at \(config.base.absoluteString): \(e.localizedDescription)")
            }
        }
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let json = data.isEmpty ? nil : try? JSON.parse(data)
        if (200..<300).contains(status) || allowStatus.contains(status) {
            return Response(status: status, data: data, json: json)
        }
        let serverMessage = json?["error"]?.text
            ?? String(data: data.prefix(300), encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines)
        switch status {
        case 401, 403:
            throw CLIError.unauthorized(
                "Master Downloader rejected the API token (HTTP \(status)\(serverMessage.map { ": \($0)" } ?? "")). "
                    + "Restart Master Downloader.app, or check MASTERDL_TOKEN / api.json.")
        default:
            let m = (serverMessage?.isEmpty == false ? serverMessage! : "HTTP \(status)")
            throw CLIError.api(status: status, message: m, body: json)
        }
    }

    private func expectJSON(_ r: Response, _ what: String) throws -> JSON {
        guard let j = r.json else { throw CLIError.message("Master Downloader sent an unreadable response for \(what)") }
        return j
    }

    private static func pathID(_ id: String) -> String {
        var allowed = CharacterSet.urlPathAllowed
        allowed.remove("/")
        return id.addingPercentEncoding(withAllowedCharacters: allowed) ?? id
    }

    // MARK: Endpoints

    func health() async throws -> JSON {
        try expectJSON(try await request("GET", "/health", timeout: 10), "/health")
    }

    func probe(_ url: String) async throws -> (JSON, Data) {
        let r = try await request("POST", "/probe", body: ["url": .string(url)], timeout: 180)
        return (try expectJSON(r, "/probe"), r.data)
    }

    func add(_ body: [String: JSON]) async throws -> AddResult {
        var body = body
        if body["source"] == nil { body["source"] = .string(source) }
        let r = try await request("POST", "/add", body: .object(body), timeout: 120, allowStatus: [409])
        let j = try expectJSON(r, "/add")
        if r.status == 409 {
            guard let job = j["job"], job["id"]?.text != nil else {
                throw CLIError.api(status: 409, message: j["error"]?.text ?? "Already in Master Downloader", body: j)
            }
            return AddResult(job: job, count: 1, duplicate: true, duplicateMessage: j["error"]?.text)
        }
        guard let job = j["job"] else { throw CLIError.message("Master Downloader's /add response had no job") }
        return AddResult(job: job, count: j["count"]?.int ?? 1, duplicate: false, duplicateMessage: nil)
    }

    func jobs(status: String? = nil, limit: Int? = nil) async throws -> ([JSON], Data) {
        var q: [String: String] = [:]
        if let status { q["status"] = status }
        if let limit { q["limit"] = String(limit) }
        let r = try await request("GET", "/jobs", query: q)
        return (try expectJSON(r, "/jobs")["jobs"]?.array ?? [], r.data)
    }

    func job(_ id: String) async throws -> (JSON, Data) {
        let r = try await request("GET", "/jobs/\(Self.pathID(id))")
        guard let job = try expectJSON(r, "/jobs/{id}")["job"] else { throw CLIError.message("No job in response") }
        return (job, r.data)
    }

    /// One long-poll round (server caps at 3600 s).
    func wait(_ id: String, timeout: Int) async throws -> WaitResult {
        let t = max(1, min(timeout, 3600))
        let r = try await request("GET", "/jobs/\(Self.pathID(id))/wait", query: ["timeout": String(t)],
                                  timeout: TimeInterval(t) + 30)
        let j = try expectJSON(r, "/jobs/{id}/wait")
        guard let job = j["job"] else { throw CLIError.message("No job in /wait response") }
        return WaitResult(job: job, timedOut: j["timed_out"]?.bool ?? false)
    }

    /// Long-polls in rounds of `chunk` seconds until the job is finished or `timeout` elapses
    /// (`timeout` nil = forever). `progress` is called after each unfinished round.
    func waitUntilFinished(_ id: String, timeout: Double?, chunk: Int,
                           progress: ((JSON) async -> Void)? = nil) async throws -> WaitResult
    {
        let deadline = timeout.map { Date().addingTimeInterval($0) }
        while true {
            try Task.checkCancellation()
            var round = chunk
            if let deadline {
                let left = deadline.timeIntervalSinceNow
                if left <= 0 {
                    let (job, _) = try await self.job(id)
                    return WaitResult(job: job, timedOut: !Self.finishedStatuses.contains(job["status"]?.string ?? ""))
                }
                round = max(1, min(chunk, Int(left.rounded(.up))))
            }
            let r = try await wait(id, timeout: round)
            let status = r.job["status"]?.string ?? ""
            if Self.finishedStatuses.contains(status) { return WaitResult(job: r.job, timedOut: false) }
            if let deadline, deadline.timeIntervalSinceNow <= 0 { return WaitResult(job: r.job, timedOut: true) }
            await progress?(r.job)
        }
    }

    func control(_ id: String, _ action: String, body: [String: JSON]? = nil, timeout: TimeInterval = 30) async throws -> JSON {
        let r = try await request("POST", "/jobs/\(Self.pathID(id))/\(action)", body: body.map(JSON.object), timeout: timeout)
        return try expectJSON(r, action)["job"] ?? .null
    }

    /// Starts an offline transcription of a finished download. wait=false returns at once; poll the job's `transcribeStatus`.
    func transcribeJob(_ id: String, language: String?, wait: Bool = false) async throws -> JSON {
        var body: [String: JSON] = ["wait": .bool(wait)]
        if let language { body["language"] = .string(language) }
        let r = try await request("POST", "/jobs/\(Self.pathID(id))/transcribe", body: .object(body), timeout: wait ? 3600 : 30)
        return try expectJSON(r, "transcribe")["job"] ?? .null
    }

    /// Transcribes any local media file; waits for the .srt.
    func transcribeFile(_ path: String, language: String?) async throws -> String {
        var body: [String: JSON] = ["path": .string(path)]
        if let language { body["language"] = .string(language) }
        let r = try await request("POST", "/transcribe", body: .object(body), timeout: 3600)
        guard let srt = try expectJSON(r, "transcribe")["srt"]?.string else { throw CLIError.message("No subtitle file was returned") }
        return srt
    }

    func remove(_ id: String, deleteFiles: Bool) async throws {
        _ = try await request("DELETE", "/jobs/\(Self.pathID(id))", query: deleteFiles ? ["delete_files": "1"] : [:])
    }

    func setFilePriorities(_ id: String, _ priorities: [Int]) async throws -> JSON {
        let body: JSON = ["priorities": .array(priorities.map { .number(Double($0)) })]
        let r = try await request("POST", "/jobs/\(Self.pathID(id))/files", body: body)
        return try expectJSON(r, "files")["job"] ?? .null
    }

    func networks() async throws -> ([JSON], Data) {
        let r = try await request("GET", "/networks")
        return (try expectJSON(r, "/networks")["networks"]?.array ?? [], r.data)
    }

    // MARK: ID resolution

    /// Accepts a full job id or any unique prefix of one (as shown by `masterdl list`).
    func resolveID(_ raw: String) async throws -> String {
        let id = raw.trimmingCharacters(in: .whitespaces)
        guard !id.isEmpty else { throw CLIError.usage("Missing download id") }
        if id.count >= 32 { return id }
        let (all, _) = try await jobs(limit: 5000)
        let lower = id.lowercased()
        let matches = all.compactMap { $0["id"]?.string }.filter { $0.lowercased().hasPrefix(lower) }
        if matches.count == 1 { return matches[0] }
        if matches.isEmpty {
            // Maybe the server uses short ids itself; let it decide.
            if all.contains(where: { $0["id"]?.string == id }) { return id }
            throw CLIError.message("No download matches id \"\(id)\" — see `masterdl list`")
        }
        throw CLIError.message("Id \"\(id)\" is ambiguous (\(matches.count) downloads match) — use more characters")
    }
}
