import Foundation
import Network

public enum HTTPError: LocalizedError {
    case badURL, closed, timeout, badResponse(String), status(Int), notResumable, cancelled
    public var errorDescription: String? {
        switch self {
        case .badURL: "Invalid URL"
        case .closed: "Connection closed"
        case .timeout: "Connection timed out"
        case .badResponse(let s): "Bad response: \(s)"
        case .status(let c): "Server answered HTTP \(c)"
        case .notResumable: "Server does not support resuming"
        case .cancelled: "Cancelled"
        }
    }
}

public struct HTTPHead: Sendable {
    public var status: Int
    public var headers: [String: String]   // lower-cased names
    public subscript(_ k: String) -> String? { headers[k.lowercased()] }
    public var contentLength: Int64? { self["content-length"].flatMap { Int64($0.trimmingCharacters(in: .whitespaces)) } }
    public var chunked: Bool { self["transfer-encoding"]?.lowercased().contains("chunked") ?? false }
    public var keepAlive: Bool { !(self["connection"]?.lowercased().contains("close") ?? false) }
    /// "bytes 100-199/1000" → (100, 199, 1000)
    public var contentRange: (start: Int64, end: Int64, total: Int64?)? {
        guard let v = self["content-range"]?.lowercased(), v.hasPrefix("bytes ") else { return nil }
        let rest = v.dropFirst(6)
        let parts = rest.split(separator: "/")
        guard let range = parts.first else { return nil }
        let se = range.split(separator: "-")
        guard se.count == 2, let s = Int64(se[0]), let e = Int64(se[1]) else { return nil }
        let total = parts.count > 1 ? Int64(parts[1]) : nil
        return (s, e, total)
    }
}

/// HTTP/1.1 over Network.framework, pinned to one network interface.
/// This is what lets a single download pull bytes over Wi-Fi and Ethernet at the same time.
public final class HTTPConnection: @unchecked Sendable {
    public let host: String
    public let port: UInt16
    public let secure: Bool
    public let interfaceName: String?
    private let conn: NWConnection
    private let queue: DispatchQueue
    private var buffer = Data()
    private(set) var open = false
    public private(set) var reusable = false
    private var lastActivity = Date()

    public init?(url: URL, interface: NWInterface?, proxy: ProxySpec? = nil) {
        guard let host = url.host, let scheme = url.scheme?.lowercased() else { return nil }
        self.host = host
        self.secure = scheme == "https"
        self.port = UInt16(url.port ?? (secure ? 443 : 80))
        self.interfaceName = interface?.name
        let tcp = NWProtocolTCP.Options()
        tcp.noDelay = true
        tcp.connectionTimeout = 20
        tcp.enableKeepalive = true
        let tls: NWProtocolTLS.Options?
        if secure {
            let t = NWProtocolTLS.Options()
            sec_protocol_options_add_tls_application_protocol(t.securityProtocolOptions, "http/1.1")
            tls = t
        } else {
            tls = nil
        }
        let params = NWParameters(tls: tls, tcp: tcp)
        if let proxy {
            // Proxied downloads use a single path (the system picks the route), not a pinned interface.
            let ctx = NWParameters.PrivacyContext(description: "masterdl-proxy")
            ctx.proxyConfigurations = [proxy.configuration]
            params.setPrivacyContext(ctx)
        } else if let interface, !Self.isLocalHost(host) {
            params.requiredInterface = interface
        }
        // Loopback is only for this Mac's own servers (localhost downloads) and local proxies.
        if proxy == nil, !Self.isLocalHost(host) { params.prohibitedInterfaceTypes = [.loopback] }
        self.queue = DispatchQueue(label: "masterdl.http.\(host).\(interface?.name ?? "any")")
        self.conn = NWConnection(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: self.port)!, using: params)
    }

    deinit {
        watchdog?.cancel()
        conn.cancel()
    }

    /// localhost / 127.x / ::1 — never pinned to Wi-Fi or Ethernet (that is what made local downloads hang).
    static func isLocalHost(_ h: String) -> Bool {
        let x = h.lowercased().trimmingCharacters(in: CharacterSet(charactersIn: "[]"))
        return x == "localhost" || x.hasSuffix(".localhost") || x.hasPrefix("127.") || x == "::1"
    }

    public func connect(timeout: TimeInterval = 25) async throws {
        let once = Locked(false)
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            func finish(_ r: Result<Void, Error>) {
                if once.mutate({ v in let was = v; v = true; return was }) { return }
                cont.resume(with: r)
            }
            conn.stateUpdateHandler = { state in
                switch state {
                case .ready: finish(.success(()))
                case .failed(let e): finish(.failure(e))
                case .cancelled: finish(.failure(HTTPError.cancelled))
                case .waiting(let e):
                    // No route on this interface (cable unplugged, Wi-Fi off): give up quickly.
                    finish(.failure(e))
                default: break
                }
            }
            conn.start(queue: queue)
            queue.asyncAfter(deadline: .now() + timeout) { finish(.failure(HTTPError.timeout)) }
        }
        open = true
    }

    public func close() {
        open = false
        reusable = false
        watchdog?.cancel()
        watchdog = nil
        conn.cancel()
    }

    private func send(_ data: Data) async throws {
        try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Void, Error>) in
            conn.send(content: data, completion: .contentProcessed { err in
                if let err { cont.resume(throwing: err) } else { cont.resume() }
            })
        }
    }

    /// The read in progress: when to give up on it, and how to end it.
    private struct Waiting: @unchecked Sendable {
        var deadline: DispatchTime
        var end: (Result<Data?, Error>) -> Void
    }
    private let waiting = Locked<Waiting?>(nil)
    private var watchdog: DispatchSourceTimer?

    /// One timer for the whole connection. (A timer for each read piled up by the thousand, kept memory,
    /// and cut healthy connections 45 s after any read.)
    private func startWatchdog() {
        guard watchdog == nil else { return }
        let t = DispatchSource.makeTimerSource(queue: queue)
        t.schedule(deadline: .now() + 5, repeating: 5, leeway: .seconds(1))
        t.setEventHandler { [weak self] in
            guard let self, let late = self.waiting.mutate({ w -> Waiting? in
                guard let now = w, now.deadline <= .now() else { return nil }
                w = nil
                return now
            }) else { return }
            late.end(.failure(HTTPError.timeout))
            self.conn.cancel()
        }
        t.resume()
        watchdog = t
    }

    /// Next bytes from the socket; nil at EOF.
    private func receiveMore(timeout: TimeInterval = 45) async throws -> Data? {
        startWatchdog()
        return try await withCheckedThrowingContinuation { (cont: CheckedContinuation<Data?, Error>) in
            waiting.set(Waiting(deadline: .now() + timeout) { cont.resume(with: $0) })
            conn.receive(minimumIncompleteLength: 1, maximumLength: 512 * 1024) { [waiting] data, _, complete, err in
                // Whoever takes the waiting read ends it, so it ends exactly once.
                guard let mine = waiting.mutate({ w -> Waiting? in defer { w = nil }; return w }) else { return }
                if let data, !data.isEmpty { mine.end(.success(data)); return }
                if let err { mine.end(.failure(err)); return }
                mine.end(.success(complete ? nil : Data()))
            }
        }
    }

    public func request(method: String = "GET", target: URL, headers: [String: String]) async throws -> HTTPHead {
        reusable = false
        var path = target.path(percentEncoded: true)
        if path.isEmpty { path = "/" }
        if let q = target.query(percentEncoded: true) { path += "?" + q }
        var hostHeader = host.contains(":") ? "[\(host)]" : host
        if (secure && port != 443) || (!secure && port != 80) { hostHeader += ":\(port)" }
        var lines = ["\(method) \(path) HTTP/1.1", "Host: \(hostHeader)"]
        var hasAccept = false
        for (k, v) in headers {
            let lk = k.lowercased()
            if ["host", "connection", "accept-encoding", "content-length", "transfer-encoding"].contains(lk) { continue }
            if lk == "accept" { hasAccept = true }
            lines.append("\(k): \(v)")
        }
        if !hasAccept { lines.append("Accept: */*") }
        lines.append("Accept-Encoding: identity")
        lines.append("Connection: keep-alive")
        let raw = lines.joined(separator: "\r\n") + "\r\n\r\n"
        try await send(Data(raw.utf8))

        // Read until the end of the headers.
        let sep = Data("\r\n\r\n".utf8)
        while true {
            if let r = buffer.range(of: sep) {
                let headData = buffer.subdata(in: buffer.startIndex..<r.lowerBound)
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                guard let text = String(data: headData, encoding: .isoLatin1) else { throw HTTPError.badResponse("headers") }
                var linesIn = text.components(separatedBy: "\r\n")
                let statusLine = linesIn.removeFirst()
                let parts = statusLine.split(separator: " ", maxSplits: 2)
                guard parts.count >= 2, parts[0].hasPrefix("HTTP/"), let code = Int(parts[1]) else {
                    throw HTTPError.badResponse(statusLine)
                }
                var h: [String: String] = [:]
                for l in linesIn {
                    guard let c = l.firstIndex(of: ":") else { continue }
                    let k = l[..<c].trimmingCharacters(in: .whitespaces).lowercased()
                    let v = l[l.index(after: c)...].trimmingCharacters(in: .whitespaces)
                    h[k] = v
                }
                if code == 100 { continue }
                return HTTPHead(status: code, headers: h)
            }
            guard let more = try await receiveMore() else { throw HTTPError.closed }
            buffer.append(more)
            if buffer.count > 256 * 1024 { throw HTTPError.badResponse("headers too large") }
        }
    }

    /// Streams the body to `sink`. The sink returns false to stop early (connection is then not reused).
    /// Returns true when the whole body was read.
    @discardableResult
    public func readBody(_ head: HTTPHead, sink: (Data) async throws -> Bool) async throws -> Bool {
        if head.chunked {
            return try await readChunked(sink: sink)
        }
        if let len = head.contentLength {
            var remaining = len
            while remaining > 0 {
                if buffer.isEmpty {
                    guard let more = try await receiveMore() else { throw HTTPError.closed }
                    buffer.append(more)
                    if more.isEmpty { continue }
                }
                let take = Int(min(Int64(buffer.count), remaining))
                let piece = buffer.prefix(take)
                buffer.removeFirst(take)
                remaining -= Int64(take)
                if try await !sink(Data(piece)) { return false }
            }
            reusable = head.keepAlive
            return true
        }
        // Until the server closes.
        if !buffer.isEmpty {
            let piece = buffer
            buffer.removeAll()
            if try await !sink(piece) { return false }
        }
        while let more = try await receiveMore() {
            if more.isEmpty { continue }
            if try await !sink(more) { return false }
        }
        return true
    }

    private func readLine() async throws -> String {
        let crlf = Data("\r\n".utf8)
        while true {
            if let r = buffer.range(of: crlf) {
                let line = String(decoding: buffer.subdata(in: buffer.startIndex..<r.lowerBound), as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex..<r.upperBound)
                return line
            }
            guard let more = try await receiveMore() else { throw HTTPError.closed }
            buffer.append(more)
        }
    }

    private func readChunked(sink: (Data) async throws -> Bool) async throws -> Bool {
        while true {
            let sizeLine = try await readLine()
            let hex = sizeLine.split(separator: ";").first.map(String.init)?.trimmingCharacters(in: .whitespaces) ?? ""
            guard var size = Int64(hex, radix: 16) else { throw HTTPError.badResponse("chunk size") }
            if size == 0 {
                // trailers
                while try await !readLine().isEmpty {}
                reusable = true
                return true
            }
            while size > 0 {
                if buffer.isEmpty {
                    guard let more = try await receiveMore() else { throw HTTPError.closed }
                    buffer.append(more)
                    continue
                }
                let take = Int(min(Int64(buffer.count), size))
                let piece = buffer.prefix(take)
                buffer.removeFirst(take)
                size -= Int64(take)
                if try await !sink(Data(piece)) { return false }
            }
            _ = try await readLine()
        }
    }
}
