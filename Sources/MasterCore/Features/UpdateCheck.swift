import Foundation

/// Asks GitHub for the newest release of this app. Nothing is sent along and nothing is installed.
public enum UpdateCheck {
    public struct Release: Codable, Equatable, Sendable {
        public var version: String
        public var page: String
    }

    static let repo = "MrTamilTech/master-downloader"

    /// The newest finished release that has a Mac app in it: a release may be for Windows only.
    static func parse(_ data: Data) -> Release? {
        let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] ?? []
        var best: Release?
        for j in list where j["draft"] as? Bool != true && j["prerelease"] as? Bool != true {
            let files = (j["assets"] as? [[String: Any]] ?? []).compactMap { $0["name"] as? String }
            guard let tag = j["tag_name"] as? String, files.contains(where: { $0.hasSuffix("-mac.zip") }) else { continue }
            let v = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
            guard !numbers(v).isEmpty, best.map({ isNewer(v, than: $0.version) }) ?? true else { continue }
            // Only ever a page of this repository, whatever the answer says.
            let page = j["html_url"] as? String ?? ""
            best = Release(version: v, page: page.hasPrefix("https://github.com/\(repo)/") ? page : "https://github.com/\(repo)/releases")
        }
        return best
    }

    /// "3.10.0" -> [3, 10, 0]; empty when it is not a version.
    static func numbers(_ v: String) -> [Int] {
        let n = v.prefix { $0 != "-" }.split(separator: ".", omittingEmptySubsequences: false).map { Int($0) }
        return n.contains(nil) ? [] : n.compactMap { $0 }
    }

    public static func isNewer(_ a: String, than b: String) -> Bool {
        let x = numbers(a), y = numbers(b)
        guard !x.isEmpty, !y.isEmpty else { return false }
        for i in 0..<max(x.count, y.count) {
            let (p, q) = (i < x.count ? x[i] : 0, i < y.count ? y[i] : 0)
            if p != q { return p > q }
        }
        return false
    }

    public static func latest() async throws -> Release {
        var req = URLRequest(url: URL(string: "https://api.github.com/repos/\(repo)/releases?per_page=20")!, timeoutInterval: 20)
        req.setValue("application/vnd.github+json", forHTTPHeaderField: "Accept")
        req.setValue("Master Downloader", forHTTPHeaderField: "User-Agent")
        let (data, response) = try await URLSession(configuration: .ephemeral).data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200, let r = parse(data) else { throw HTTPError.status(code) }
        return r
    }
}
