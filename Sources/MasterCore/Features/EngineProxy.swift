import Foundation
import Network

/// A parsed proxy setting: "http://host:port" (HTTP CONNECT) or "socks5://[user:pass@]host:port".
public struct ProxySpec: Equatable, Sendable {
    public enum Kind: String, Sendable { case http, https, socks5 }
    public var kind: Kind
    public var host: String
    public var port: UInt16
    public var username: String?
    public var password: String?

    public static func parse(_ raw: String) -> ProxySpec? {
        var s = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty else { return nil }
        if !s.contains("://") { s = "http://" + s }
        guard let c = URLComponents(string: s), let host = c.host, !host.isEmpty, let scheme = c.scheme?.lowercased() else { return nil }
        let kind: Kind
        switch scheme {
        case "http": kind = .http
        case "https": kind = .https
        case "socks5", "socks5h", "socks": kind = .socks5
        default: return nil
        }
        let defaultPort = kind == .http ? 8080 : kind == .https ? 443 : 1080
        let port = c.port ?? defaultPort
        guard (1...65535).contains(port) else { return nil }
        return ProxySpec(kind: kind, host: host, port: UInt16(port), username: c.user?.isEmpty == false ? c.user : nil, password: c.password)
    }

    /// The proxy a download uses: per-job wins over the global setting. nil = direct.
    public static func effective(job: String?) -> String? {
        if let j = job?.trimmingCharacters(in: .whitespaces), !j.isEmpty { return j }
        let g = SettingsStore.shared.current.proxyURL.trimmingCharacters(in: .whitespaces)
        return g.isEmpty ? nil : g
    }

    public var display: String { "\(kind.rawValue)://\(host):\(port)" }

    var configuration: ProxyConfiguration {
        let ep = NWEndpoint.hostPort(host: NWEndpoint.Host(host), port: NWEndpoint.Port(rawValue: port)!)
        var cfg: ProxyConfiguration
        switch kind {
        case .socks5: cfg = ProxyConfiguration(socksv5Proxy: ep)
        case .http: cfg = ProxyConfiguration(httpCONNECTProxy: ep)
        case .https: cfg = ProxyConfiguration(httpCONNECTProxy: ep, tlsOptions: NWProtocolTLS.Options())
        }
        if let username { cfg.applyCredential(username: username, password: password ?? "") }
        return cfg
    }

    /// Fetches a tiny page through the proxy: "Works via ... (230 ms)" or the error.
    public static func test(_ raw: String) async -> String {
        guard let spec = parse(raw) else { return "Not a valid proxy address (use http://host:port or socks5://host:port)" }
        let started = Date()
        var req = URLRequest(url: URL(string: "https://www.apple.com/library/test/success.html")!)
        req.timeoutInterval = 15
        do {
            let (_, resp) = try await Probe.session(for: raw).data(for: req)
            let code = (resp as? HTTPURLResponse)?.statusCode ?? 0
            guard code < 400 else { return "Proxy answered, but the test page returned HTTP \(code)" }
            return "Works via \(spec.display) (\(Int(Date().timeIntervalSince(started) * 1000)) ms)"
        } catch {
            return "Failed: \(error.localizedDescription)"
        }
    }
}
