import Foundation

/// What a Metalink (v3 or v4) document says about its first file.
public struct MetalinkFile: Sendable, Equatable {
    public var name: String?
    public var size: Int64?
    /// Normalised algorithm ("sha256", "sha1", "md5") -> lower-case hex.
    public var hashes: [String: String] = [:]
    /// http(s) URLs, best first.
    public var urls: [URL] = []

    public var primary: URL? { urls.first }
    public var mirrors: [URL] { Array(urls.dropFirst()) }
    /// "sha256:..." (or the strongest hash present).
    public var checksum: String? {
        for algo in ["sha256", "sha1", "md5"] { if let h = hashes[algo] { return "\(algo):\(h)" } }
        return nil
    }
}

public enum Metalink {
    public static func looksLikeMetalink(_ url: URL) -> Bool {
        ["meta4", "metalink"].contains(url.pathExtension.lowercased())
    }

    public static func parse(_ data: Data) -> MetalinkFile? {
        let delegate = Parser()
        let p = XMLParser(data: data)
        p.delegate = delegate
        p.parse()
        guard !delegate.candidates.isEmpty else { return nil }
        var f = delegate.file
        // v4: lower priority number is better; v3: higher preference is better (mapped to the same scale). Stable for ties.
        let order = delegate.candidates.enumerated().sorted {
            let a = $0.element.rank, b = $1.element.rank
            return a != b ? a < b : $0.offset < $1.offset
        }
        var seen = Set<String>()
        f.urls = order.compactMap { c in seen.insert(c.element.url.absoluteString).inserted ? c.element.url : nil }
        return f
    }

    /// Downloads and parses a metalink document (through the proxy when given).
    public static func fetch(_ url: URL, headers: [String: String] = [:], proxy: String? = nil) async throws -> MetalinkFile? {
        var req = URLRequest(url: url)
        req.timeoutInterval = 25
        for (k, v) in headers where k.lowercased() != "range" { req.setValue(v, forHTTPHeaderField: k) }
        let (data, resp) = try await Probe.session(for: proxy).data(for: req)
        if let http = resp as? HTTPURLResponse, http.statusCode >= 400 { throw HTTPError.status(http.statusCode) }
        guard data.count < 4 << 20 else { throw HTTPError.badResponse("metalink too large") }
        return parse(data)
    }

    fileprivate struct Candidate { var url: URL; var rank: Double }

    private final class Parser: NSObject, XMLParserDelegate {
        var file = MetalinkFile()
        var candidates: [Candidate] = []
        private var inFirstFile = false
        private var doneFile = false
        private var text = ""
        private var hashType = ""
        private var urlRank = 0.0
        private var urlOK = true

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            let n = name.lowercased()
            text = ""
            if n == "file", !doneFile {
                inFirstFile = true
                file.name = a["name"].map { FileNames.sanitize(($0 as NSString).lastPathComponent) }
            }
            guard inFirstFile else { return }
            if n == "hash" { hashType = (a["type"] ?? "").lowercased() }
            if n == "url" {
                let type = (a["type"] ?? "").lowercased()
                urlOK = type.isEmpty || type == "http" || type == "https"
                if let pr = a["priority"].flatMap(Double.init) { urlRank = pr }               // v4: lower first
                else if let pf = a["preference"].flatMap(Double.init) { urlRank = 1000 - pf } // v3: higher first
                else { urlRank = 500 }
            }
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            let n = name.lowercased()
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if inFirstFile {
                switch n {
                case "size": file.size = Int64(t)
                case "hash":
                    let algo = hashType.replacingOccurrences(of: "-", with: "")
                    if ["sha256", "sha1", "md5"].contains(algo), !t.isEmpty, file.hashes[algo] == nil { file.hashes[algo] = t.lowercased() }
                case "url":
                    if urlOK, let u = URL(string: t), ["http", "https"].contains(u.scheme?.lowercased() ?? "") {
                        candidates.append(Candidate(url: u, rank: urlRank))
                    }
                case "file": inFirstFile = false; doneFile = true
                default: break
                }
            }
            text = ""
        }
    }
}
