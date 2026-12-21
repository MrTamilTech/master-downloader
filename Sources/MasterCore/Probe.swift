import Foundation

public struct ProbeResult: Sendable {
    public var finalURL: URL
    public var status: Int
    public var size: Int64?
    public var resumable: Bool
    public var filename: String?
    public var mimeType: String?
    public var etag: String?
    public var lastModified: String?
    /// The User-Agent the server accepted (some reject browsers, others reject everything else).
    public var userAgent: String = ""
    public var isHTML: Bool { (mimeType ?? "").contains("html") }
    public var isTorrent: Bool { (mimeType ?? "").contains("bittorrent") || finalURL.pathExtension.lowercased() == "torrent" }
}

/// Asks the server about a file without downloading it: size, resume support, name, redirects.
public enum Probe {
    static let session: URLSession = makeSession(proxy: nil)
    private static let proxied = Locked<[String: URLSession]>([:])

    static func makeSession(proxy: ProxySpec?) -> URLSession {
        let c = URLSessionConfiguration.ephemeral
        c.timeoutIntervalForRequest = 25
        c.httpShouldSetCookies = false
        if let proxy { c.proxyConfigurations = [proxy.configuration] }
        return URLSession(configuration: c)
    }

    /// The session for a proxy setting ("" / nil / unparsable = direct).
    static func session(for proxy: String?) -> URLSession {
        guard let proxy, let spec = ProxySpec.parse(proxy) else { return session }
        return proxied.mutate { m in
            if let s = m[proxy] { return s }
            let s = makeSession(proxy: spec)
            m[proxy] = s
            return s
        }
    }

    public static let plainAgent = "Master Downloader/1.0 (Macintosh; Apple Silicon)"

    public static func run(_ url: URL, headers: [String: String] = [:], cookies: String? = nil, proxy: String? = nil) async throws -> ProbeResult {
        let agents = headers["User-Agent"] != nil ? [headers["User-Agent"]!] : [SettingsStore.shared.current.userAgent, plainAgent]
        var lastError: Error = HTTPError.closed
        for ua in agents {
            var h = headers
            h["User-Agent"] = ua
            do {
                var r = try await runOnce(url, headers: h, cookies: cookies, proxy: proxy)
                r.userAgent = ua
                return r
            } catch {
                lastError = error
            }
        }
        throw lastError
    }

    static func runOnce(_ url: URL, headers: [String: String], cookies: String?, proxy: String? = nil) async throws -> ProbeResult {
        do {
            return try await attempt(url, method: "GET", headers: headers, cookies: cookies, proxy: proxy)
        } catch let e as HTTPError {
            throw e
        } catch {
            // The default network may not reach this server: ask over every other network (not through a proxy).
            if proxy == nil { for iface in NetworkMonitor.shared.activeInterfaces() {
                if let r = try? await viaInterface(url, iface: iface.name, headers: headers, cookies: cookies) { return r }
            } }
            // Some servers drop a 1-byte range request: try HEAD.
            if let r = try? await attempt(url, method: "HEAD", headers: headers, cookies: cookies, proxy: proxy) { return r }
            throw error
        }
    }

    static func viaInterface(_ start: URL, iface: String, headers: [String: String], cookies: String?) async throws -> ProbeResult {
        var target = start
        var hdr = headers
        hdr["Range"] = "bytes=0-0"
        if let cookies, !cookies.isEmpty { hdr["Cookie"] = cookies }
        for _ in 0..<8 {
            guard let c = HTTPConnection(url: target, interface: NetworkMonitor.shared.nwInterface(iface)) else { throw HTTPError.badURL }
            try await c.connect(timeout: 10)
            let head = try await c.request(target: target, headers: hdr)
            c.close()
            if [301, 302, 303, 307, 308].contains(head.status), let loc = head["location"],
               let next = URL(string: loc, relativeTo: target)?.absoluteURL {
                target = next
                continue
            }
            if head.status >= 400 { throw HTTPError.status(head.status) }
            var size: Int64?
            var resumable = false
            if head.status == 206, let cr = head.contentRange { size = cr.total; resumable = cr.total != nil }
            else { size = head.contentLength }
            let name = FileNames.fromContentDisposition(head["content-disposition"]) ?? FileNames.fromURL(target)
            return ProbeResult(finalURL: target, status: head.status, size: size, resumable: resumable, filename: name,
                               mimeType: head["content-type"]?.lowercased(), etag: head["etag"],
                               lastModified: SameFile.realDate(head["last-modified"], answered: head["date"]))
        }
        throw HTTPError.badResponse("too many redirects")
    }

    static func attempt(_ url: URL, method: String, headers: [String: String], cookies: String?, proxy: String? = nil) async throws -> ProbeResult {
        var req = URLRequest(url: url)
        req.httpMethod = method
        req.setValue("bytes=0-0", forHTTPHeaderField: "Range")
        req.setValue("identity", forHTTPHeaderField: "Accept-Encoding")
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        if let cookies, !cookies.isEmpty { req.setValue(cookies, forHTTPHeaderField: "Cookie") }
        let (bytes, response) = try await Self.session(for: proxy).bytes(for: req)
        bytes.task.cancel()
        guard let http = response as? HTTPURLResponse else { throw HTTPError.badResponse("not HTTP") }
        let h = http.allHeaderFields.reduce(into: [String: String]()) { $0[String(describing: $1.key).lowercased()] = String(describing: $1.value) }
        var size: Int64?
        var resumable = false
        if http.statusCode == 206, let cr = h["content-range"], let total = cr.split(separator: "/").last.flatMap({ Int64($0) }) {
            size = total
            resumable = true
        } else if http.statusCode == 200 {
            size = h["content-length"].flatMap { Int64($0) }
            if size == 0 { size = nil }
        } else if http.statusCode >= 400 {
            throw HTTPError.status(http.statusCode)
        }
        let finalURL = http.url ?? url
        let name = FileNames.fromContentDisposition(h["content-disposition"]) ?? FileNames.fromURL(finalURL)
        return ProbeResult(finalURL: finalURL, status: http.statusCode, size: size, resumable: resumable,
                           filename: name, mimeType: h["content-type"]?.lowercased(), etag: h["etag"],
                           lastModified: SameFile.realDate(h["last-modified"], answered: h["date"]))
    }
}
