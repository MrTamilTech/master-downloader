import Foundation
import Network
import Darwin

/// Phone remote: a tiny LAN web server with a mobile page and a token-guarded
/// proxy to the local API. Off by default; only private-network clients are served.
///
/// Wiring: call `RemoteServer.shared.start()` once at launch. It then polls the settings every 2 s and
/// starts / stops / re-binds the listener itself (so `apply()` is optional).
public final class RemoteServer: @unchecked Sendable {
    public static let shared = RemoteServer()
    public static let cookieName = "mdl_remote"

    private let queue = DispatchQueue(label: "masterdl.remote", attributes: .concurrent)
    private let lock = NSLock()
    private var listener: NWListener?
    private var timer: DispatchSourceTimer?
    private var runningPort = 0
    private var _status = "Off"

    private init() {}

    /// Human readable state for the settings UI ("Off", "Listening on 47914", "Port 47914 is busy").
    public var status: String { lock.lock(); defer { lock.unlock() }; return _status }
    public var isRunning: Bool { lock.lock(); defer { lock.unlock() }; return listener != nil }

    /// Idempotent. Starts the settings poll.
    public func start() {
        lock.lock()
        let already = timer != nil
        lock.unlock()
        if already { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now(), repeating: 2)
        t.setEventHandler { [weak self] in self?.apply() }
        lock.lock(); timer = t; lock.unlock()
        t.resume()
    }

    /// Re-read the settings and start, stop or re-bind the listener. Safe to call at any time.
    public func apply() {
        var s = SettingsStore.shared.current
        if s.remoteEnabled && s.remoteToken.isEmpty {
            let t = Self.generateToken()
            SettingsStore.shared.update { if $0.remoteToken.isEmpty { $0.remoteToken = t } }
            s = SettingsStore.shared.current
        }
        let port = s.remotePort
        lock.lock()
        let current = listener
        let cur = runningPort
        lock.unlock()
        guard s.remoteEnabled, (1024...65535).contains(port) else {
            if current != nil { stopListener() }
            setStatus(s.remoteEnabled ? "Invalid port" : "Off")
            return
        }
        if current != nil && cur == port { return }
        if current != nil { stopListener() }
        startListener(port: port)
    }

    private func setStatus(_ s: String) { lock.lock(); _status = s; lock.unlock() }

    private func stopListener() {
        lock.lock()
        let l = listener
        listener = nil
        runningPort = 0
        lock.unlock()
        l?.cancel()
    }

    private func startListener(port: Int) {
        do {
            let params = NWParameters.tcp
            params.allowLocalEndpointReuse = true
            let l = try NWListener(using: params, on: NWEndpoint.Port(rawValue: UInt16(port))!)
            l.newConnectionHandler = { [weak self] c in self?.accept(c) }
            l.stateUpdateHandler = { [weak self] st in
                guard let self else { return }
                switch st {
                case .ready: self.setStatus("Listening on port \(port)")
                case .failed(let e):
                    self.setStatus("Port \(port) unavailable (\(e.localizedDescription))")
                    self.lock.lock()
                    if self.runningPort == port { self.listener = nil; self.runningPort = 0 }
                    self.lock.unlock()
                    l.cancel()
                default: break
                }
            }
            lock.lock(); listener = l; runningPort = port; lock.unlock()
            setStatus("Starting…")
            l.start(queue: queue)
        } catch {
            setStatus("Port \(port) unavailable (\(error.localizedDescription))")
        }
    }

    // MARK: tokens & addresses

    public static func generateToken() -> String {
        let alphabet = Array("ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-_")
        var bytes = [UInt8](repeating: 0, count: 24)
        _ = SecRandomCopyBytes(kSecRandomDefault, bytes.count, &bytes)
        return String(bytes.map { alphabet[Int($0) & 63] })
    }

    /// RFC 1918, link-local, ULA and loopback. Bytes are 4 (IPv4) or 16 (IPv6).
    public static func isPrivate(_ b: [UInt8]) -> Bool {
        if b.count == 16 {
            if b[0..<10].allSatisfy({ $0 == 0 }) && b[10] == 0xff && b[11] == 0xff { return isPrivate(Array(b[12...])) } // ::ffff:a.b.c.d
            if b[0..<15].allSatisfy({ $0 == 0 }) && b[15] == 1 { return true }       // ::1
            if b[0] == 0xfe && (b[1] & 0xc0) == 0x80 { return true }                  // fe80::/10
            return (b[0] & 0xfe) == 0xfc                                              // fc00::/7
        }
        guard b.count == 4 else { return false }
        switch (b[0], b[1]) {
        case (10, _), (127, _), (192, 168), (169, 254): return true
        case (172, 16...31): return true
        default: return false
        }
    }

    static func isPrivate(_ ep: NWEndpoint) -> Bool {
        guard case .hostPort(let host, _) = ep else { return false }
        switch host {
        case .ipv4(let a): return isPrivate(Array(a.rawValue))
        case .ipv6(let a): return isPrivate(Array(a.rawValue))
        default: return false
        }
    }

    /// Private IPv4 addresses of this Mac (en0 Wi-Fi first), plus "<name>.local" when known.
    public static func lanHosts() -> [String] {
        var out: [(String, String)] = []
        var ifap: UnsafeMutablePointer<ifaddrs>?
        if getifaddrs(&ifap) == 0 {
            var p = ifap
            while let i = p {
                defer { p = i.pointee.ifa_next }
                guard let sa = i.pointee.ifa_addr, sa.pointee.sa_family == UInt8(AF_INET),
                      Int32(i.pointee.ifa_flags) & IFF_UP != 0, Int32(i.pointee.ifa_flags) & IFF_LOOPBACK == 0 else { continue }
                let name = String(cString: i.pointee.ifa_name)
                guard name.hasPrefix("en") || name.hasPrefix("bridge") else { continue }
                var buf = [CChar](repeating: 0, count: Int(INET_ADDRSTRLEN))
                var addr = sa.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
                inet_ntop(AF_INET, &addr, &buf, socklen_t(INET_ADDRSTRLEN))
                let ip = String(cString: buf)
                let parts = ip.split(separator: ".").compactMap { UInt8($0) }
                if isPrivate(parts) { out.append((name, ip)) }
            }
            freeifaddrs(ifap)
        }
        out.sort { $0.0 < $1.0 }
        var hosts = out.map { $0.1 }
        let h = ProcessInfo.processInfo.hostName
        if h.hasSuffix(".local") { hosts.append(h) }
        return hosts
    }

    public static func url(host: String, port: Int, token: String) -> String { "http://\(host):\(port)/?t=\(token)" }

    // MARK: connections

    private func accept(_ c: NWConnection) {
        guard Self.isPrivate(c.endpoint) else { c.cancel(); return }
        c.start(queue: queue)
        var buffer = Data()
        c.stateUpdateHandler = { _ in }
        func readMore() {
            c.receive(minimumIncompleteLength: 1, maximumLength: 1 << 16) { [weak self] data, _, complete, err in
                guard let self else { return }
                if let data { buffer.append(data) }
                if let req = APIServer.Request.parse(buffer) {
                    Task { await self.handle(req, on: c) }
                    return
                }
                if complete || err != nil || buffer.count > (1 << 20) { c.cancel(); return }
                readMore()
            }
        }
        // Drop idle connections.
        queue.asyncAfter(deadline: .now() + 20) { if buffer.isEmpty { c.cancel() } }
        readMore()
    }

    private func send(_ c: NWConnection, _ status: Int, type: String, body: Data, extra: [String] = []) {
        let reason = [200: "OK", 400: "Bad Request", 401: "Unauthorized", 403: "Forbidden", 404: "Not Found", 409: "Conflict"][status] ?? "Error"
        var head = "HTTP/1.1 \(status) \(reason)\r\nContent-Type: \(type)\r\nContent-Length: \(body.count)\r\nConnection: close\r\nCache-Control: no-store\r\n"
        head += "X-Content-Type-Options: nosniff\r\nReferrer-Policy: no-referrer\r\nX-Frame-Options: DENY\r\n"
        for e in extra { head += e + "\r\n" }
        var out = Data((head + "\r\n").utf8)
        out.append(body)
        c.send(content: out, completion: .contentProcessed { _ in c.cancel() })
    }

    private func sendJSON(_ c: NWConnection, _ status: Int, _ obj: Any, extra: [String] = []) {
        let body = (try? JSONSerialization.data(withJSONObject: obj, options: [.fragmentsAllowed])) ?? Data("{}".utf8)
        send(c, status, type: "application/json; charset=utf-8", body: body, extra: extra)
    }

    static func cookie(_ headers: [String: String], _ name: String) -> String? {
        for part in (headers["cookie"] ?? "").split(separator: ";") {
            let kv = part.trimmingCharacters(in: .whitespaces).split(separator: "=", maxSplits: 1).map(String.init)
            if kv.count == 2, kv[0] == name { return kv[1] }
        }
        return nil
    }

    /// Constant-time compare.
    static func same(_ a: String, _ b: String) -> Bool {
        let x = Array(a.utf8), y = Array(b.utf8)
        guard x.count == y.count else { return false }
        var d: UInt8 = 0
        for i in 0..<x.count { d |= x[i] ^ y[i] }
        return d == 0
    }

    /// Paths the phone may reach through /api (no /open, no extension routes).
    /// Only list/add/pause/resume/retry/list-removal. No file deletion, transcribe, split_chapters, open, probe...
    static func proxyAllowed(_ method: String, _ parts: [String]) -> Bool {
        switch (method.uppercased(), parts.count, parts.first ?? "") {
        case ("GET", 1, "jobs"), ("GET", 2, "jobs"), ("DELETE", 2, "jobs"), ("POST", 1, "add"): return true
        case ("POST", 3, "jobs"): return ["pause", "resume", "retry"].contains(parts[2])
        default: return false
        }
    }

    /// Drops any `delete_files` flag (query or JSON body) so the phone can never remove files from disk.
    static func stripDeleteFlag(query: inout [String: String], body: Data) -> Data {
        for k in query.keys where k.lowercased() == "delete_files" { query.removeValue(forKey: k) }
        guard var j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return body }
        let bad = j.keys.filter { $0.lowercased() == "delete_files" }
        guard !bad.isEmpty else { return body }
        for k in bad { j.removeValue(forKey: k) }
        return (try? JSONSerialization.data(withJSONObject: j)) ?? body
    }

    /// The phone can queue links, not choose folders, headers or cookies on the Mac.
    static func sanitizeAdd(_ body: Data) -> Data {
        guard var j = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return body }
        for k in ["folder", "filename", "headers", "cookies", "referrer", "checksum", "schedule_at", "mirrors", "proxy"] { j.removeValue(forKey: k) }
        return (try? JSONSerialization.data(withJSONObject: j)) ?? body
    }

    private func handle(_ r: APIServer.Request, on c: NWConnection) async {
        let s = SettingsStore.shared.current
        guard s.remoteEnabled, !s.remoteToken.isEmpty else { sendJSON(c, 403, ["error": "Remote is off"]); return }
        // Cross-site requests: a browser-sent Origin must be this very host.
        if let origin = r.headers["origin"], let host = r.headers["host"],
           URL(string: origin)?.host.map({ $0.lowercased() }) != host.split(separator: ":").first.map({ String($0).lowercased() }) {
            sendJSON(c, 403, ["error": "Origin not allowed"]); return
        }
        let viaQuery = r.query["t"].map { Self.same($0, s.remoteToken) } ?? false
        let viaCookie = Self.cookie(r.headers, Self.cookieName).map { Self.same($0, s.remoteToken) } ?? false
        guard viaQuery || viaCookie else {
            sendJSON(c, 401, ["error": "Open the link from the Master Downloader settings (QR code) on this phone."]); return
        }
        var extra: [String] = []
        if viaQuery {
            extra.append("Set-Cookie: \(Self.cookieName)=\(s.remoteToken); Path=/; Max-Age=31536000; HttpOnly; SameSite=Strict")
        }
        let parts = r.path.split(separator: "/").map(String.init)
        if parts.first == "api" {
            guard Self.proxyAllowed(r.method, Array(parts.dropFirst())) else { sendJSON(c, 404, ["error": "Unknown endpoint"], extra: extra); return }
            var q = r.query; q.removeValue(forKey: "t")
            let cleanBody = Self.stripDeleteFlag(query: &q, body: r.body)
            let isAdd = parts.count == 2 && parts[1] == "add"
            let req = APIServer.Request(method: r.method, path: "/" + parts.dropFirst().joined(separator: "/"), query: q,
                                        headers: [:], body: isAdd ? Self.sanitizeAdd(cleanBody) : cleanBody)
            do {
                let (status, obj) = try await APIServer.shared.route(req)
                sendJSON(c, status, obj, extra: extra)
            } catch let d as DuplicateError {
                sendJSON(c, 409, ["error": d.localizedDescription, "job": APIServer.encode(d.existing)], extra: extra)
            } catch {
                sendJSON(c, 400, ["error": (error as? LocalizedError)?.errorDescription ?? error.localizedDescription], extra: extra)
            }
            return
        }
        if r.method == "GET", r.path == "/" || r.path == "/index.html" {
            send(c, 200, type: "text/html; charset=utf-8", body: Data(RemotePage.html.utf8), extra: extra)
            return
        }
        sendJSON(c, 404, ["error": "Not found"], extra: extra)
    }
}
