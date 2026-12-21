import Foundation

/// A Torznab (Jackett / Prowlarr compatible) search source the user added. None ship by default.
public struct TorznabSource: Codable, Hashable, Sendable, Identifiable {
    public var id: String = UUID().uuidString
    public var name: String = ""
    public var url: String = ""
    public var apiKey: String = ""
    public init(id: String = UUID().uuidString, name: String = "", url: String = "", apiKey: String = "") {
        self.id = id; self.name = name; self.url = url; self.apiKey = apiKey
    }
    public init(from decoder: Decoder) throws {
        self.init()
        let c = try decoder.container(keyedBy: CodingKeys.self)
        if let v = try c.decodeIfPresent(String.self, forKey: .id) { id = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .name) { name = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .url) { url = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .apiKey) { apiKey = v }
    }
}

public struct TorrentSearchResult: Identifiable, Hashable, Sendable {
    public var id: String
    public var title: String
    public var size: Int64
    public var seeders: Int
    public var peers: Int
    public var source: String
    public var date: Date?
    /// Magnet link, or a .torrent URL.
    public var link: String
    public var sortDate: Date { date ?? .distantPast }
}

public enum TorznabClient {
    /// `<url>?t=search&q=…&apikey=…` (keeps any query the URL already has).
    public static func searchURL(_ src: TorznabSource, query: String) -> URL? {
        guard var c = URLComponents(string: src.url.trimmingCharacters(in: .whitespacesAndNewlines)) else { return nil }
        var items = (c.queryItems ?? []).filter { !["t", "q", "apikey", "extended"].contains($0.name) }
        items += [URLQueryItem(name: "t", value: "search"), URLQueryItem(name: "q", value: query), URLQueryItem(name: "extended", value: "1")]
        if !src.apiKey.isEmpty { items.append(URLQueryItem(name: "apikey", value: src.apiKey)) }
        c.queryItems = items
        return c.url
    }

    /// Searches every source in parallel; failures come back as messages, not exceptions.
    public static func search(_ sources: [TorznabSource], query: String) async -> (results: [TorrentSearchResult], errors: [String]) {
        await withTaskGroup(of: (Result<[TorrentSearchResult], Error>, String).self) { group in
            for s in sources {
                group.addTask {
                    do {
                        guard let url = searchURL(s, query: query) else { throw VideoError.failed("bad URL") }
                        var req = URLRequest(url: url, timeoutInterval: 25)
                        req.setValue("Master Downloader", forHTTPHeaderField: "User-Agent")
                        let (data, resp) = try await URLSession.shared.data(for: req)
                        if let h = resp as? HTTPURLResponse, h.statusCode >= 400 { throw VideoError.failed("HTTP \(h.statusCode)") }
                        return (.success(try parse(xml: data, source: s.name.isEmpty ? (url.host ?? "source") : s.name)), s.name)
                    } catch {
                        return (.failure(error), s.name)
                    }
                }
            }
            var all: [TorrentSearchResult] = [], errs: [String] = []
            for await (r, name) in group {
                switch r {
                case .success(let rows): all += rows
                case .failure(let e): errs.append("\(name.isEmpty ? "Source" : name): \(e.localizedDescription)")
                }
            }
            return (all, errs)
        }
    }

    /// Parses a Torznab / RSS response. Throws the server's `<error description=…>` when it sent one.
    public static func parse(xml: Data, source: String) throws -> [TorrentSearchResult] {
        let d = Parser(source: source)
        let p = XMLParser(data: xml)
        p.delegate = d
        p.parse()
        if let e = d.serverError { throw VideoError.failed(e) }
        if d.items.isEmpty, let e = p.parserError, d.sawRoot == false { throw VideoError.failed("Not a Torznab feed (\(e.localizedDescription))") }
        return d.items
    }

    private final class Parser: NSObject, XMLParserDelegate {
        let source: String
        var items: [TorrentSearchResult] = []
        var serverError: String?
        var sawRoot = false
        private var inItem = false
        private var text = ""
        private var cur: [String: String] = [:]
        private var attrs: [String: String] = [:]

        init(source: String) { self.source = source }

        static let dateFormats: [DateFormatter] = ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz"].map {
            let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = $0; return f
        }

        func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String]) {
            sawRoot = true
            text = ""
            if name == "error" { serverError = a["description"] ?? "error \(a["code"] ?? "")" }
            if name == "item" { inItem = true; cur = [:]; attrs = [:] }
            guard inItem else { return }
            if name == "enclosure" { cur["enclosure"] = a["url"]; cur["enclosureLength"] = a["length"] }
            if name.hasSuffix(":attr"), let k = a["name"], let v = a["value"] { attrs[k] = v }
        }

        func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
        func parser(_ parser: XMLParser, foundCDATA b: Data) { text += String(decoding: b, as: UTF8.self) }

        func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
            guard inItem else { return }
            let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
            switch name {
            case "title", "link", "guid", "pubDate", "size": cur[name] = t
            case "item":
                inItem = false
                let title = cur["title"] ?? ""
                let candidates = [attrs["magneturl"], cur["enclosure"], cur["link"], cur["guid"]].compactMap { $0 }.filter { !$0.isEmpty }
                guard !title.isEmpty, let link = candidates.first(where: { $0.hasPrefix("magnet:") }) ?? candidates.first(where: { $0.hasPrefix("http") }) else { return }
                let seeders = Int(attrs["seeders"] ?? "") ?? 0
                let peers: Int
                if let l = Int(attrs["leechers"] ?? "") { peers = l }
                else if let p = Int(attrs["peers"] ?? "") { peers = max(0, p - seeders) }
                else { peers = 0 }
                let size = Int64(attrs["size"] ?? cur["size"] ?? cur["enclosureLength"] ?? "") ?? 0
                let date = cur["pubDate"].flatMap { s in Parser.dateFormats.lazy.compactMap { $0.date(from: s) }.first }
                items.append(TorrentSearchResult(id: link + "|" + source, title: title, size: size, seeders: seeders, peers: peers,
                                                 source: source, date: date, link: link))
            default: break
            }
        }
    }
}
