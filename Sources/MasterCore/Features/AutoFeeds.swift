import Combine
import Foundation

public struct FeedItem: Codable, Hashable, Sendable, Identifiable {
    public var id: String          // guid
    public var title: String
    public var link: String        // what gets downloaded
    public var date: Date?
    /// "new", "queued", "filtered", "existing", "duplicate", "error: …"
    public var status: String

    public init(id: String, title: String, link: String, date: Date?, status: String) {
        self.id = id; self.title = title; self.link = link; self.date = date; self.status = status
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(String.self, forKey: .id) ?? ""
        title = try c.decodeIfPresent(String.self, forKey: .title) ?? ""
        link = try c.decodeIfPresent(String.self, forKey: .link) ?? ""
        date = try c.decodeIfPresent(Date.self, forKey: .date)
        status = try c.decodeIfPresent(String.self, forKey: .status) ?? "new"
    }
}

public struct Feed: Codable, Identifiable, Sendable {
    public var id: String = UUID().uuidString
    public var url: String                 // what the user pasted
    public var resolvedURL: String         // the real feed URL
    public var name: String
    /// "podcast", "torrent", "youtube", "generic"
    public var kind: String = "generic"
    public var include: String = ""        // regex on the title; empty = everything
    public var exclude: String = ""
    public var intervalMinutes: Int = 60
    public var folder: String = ""
    public var enabled: Bool = true
    public var onlyNew: Bool = true
    public var seen: [String] = []
    public var items: [FeedItem] = []      // most recent first, capped
    public var lastChecked: Date?
    public var lastError: String?

    public init(url: String, resolvedURL: String, name: String) {
        self.url = url; self.resolvedURL = resolvedURL; self.name = name
    }
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let url = try c.decodeIfPresent(String.self, forKey: .url) ?? ""
        self.init(url: url, resolvedURL: try c.decodeIfPresent(String.self, forKey: .resolvedURL) ?? url,
                  name: try c.decodeIfPresent(String.self, forKey: .name) ?? "Feed")
        if let v = try c.decodeIfPresent(String.self, forKey: .id) { id = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .kind) { kind = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .include) { include = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .exclude) { exclude = v }
        if let v = try c.decodeIfPresent(Int.self, forKey: .intervalMinutes) { intervalMinutes = v }
        if let v = try c.decodeIfPresent(String.self, forKey: .folder) { folder = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .enabled) { enabled = v }
        if let v = try c.decodeIfPresent(Bool.self, forKey: .onlyNew) { onlyNew = v }
        if let v = try c.decodeIfPresent([String].self, forKey: .seen) { seen = v }
        if let v = try c.decodeIfPresent([FeedItem].self, forKey: .items) { items = v }
        lastChecked = try c.decodeIfPresent(Date.self, forKey: .lastChecked)
        lastError = try c.decodeIfPresent(String.self, forKey: .lastError)
    }
}

// MARK: parsing

public struct ParsedItem: Sendable, Equatable {
    public var guid = ""
    public var title = ""
    public var link = ""
    public var enclosureURL = ""
    public var enclosureType = ""
    public var magnet = ""
    public var date: Date?

    /// Magnet first, then the enclosure, then the page link.
    public var downloadURL: String {
        if !magnet.isEmpty { return magnet }
        if !enclosureURL.isEmpty { return enclosureURL }
        return link
    }
    public var key: String { !guid.isEmpty ? guid : (!downloadURL.isEmpty ? downloadURL : title) }
}

public struct ParsedFeed: Sendable {
    public var title = ""
    public var items: [ParsedItem] = []

    /// podcast (audio/video enclosures), torrent (magnet / .torrent), else generic. YouTube is decided by URL.
    public var detectedKind: String {
        if items.contains(where: { !$0.magnet.isEmpty || $0.enclosureType.contains("bittorrent") || $0.enclosureURL.lowercased().hasSuffix(".torrent") || $0.link.lowercased().hasSuffix(".torrent") }) { return "torrent" }
        if items.contains(where: { !$0.enclosureURL.isEmpty && ($0.enclosureType.hasPrefix("audio") || $0.enclosureType.hasPrefix("video") || $0.enclosureType.isEmpty) }) { return "podcast" }
        return "generic"
    }
}

/// RSS 2.0 and Atom, via XMLParser.
public final class FeedParser: NSObject, XMLParserDelegate {
    private var feed = ParsedFeed()
    private var cur: ParsedItem?
    private var text = ""
    private var depth = 0
    private var gotTitle = false

    public static func parse(_ data: Data) -> ParsedFeed? {
        let p = FeedParser()
        let x = XMLParser(data: data)
        x.delegate = p
        x.shouldProcessNamespaces = false
        x.shouldResolveExternalEntities = false
        guard x.parse() || !p.feed.items.isEmpty else { return nil }
        return p.feed
    }

    public func parser(_ parser: XMLParser, didStartElement name: String, namespaceURI: String?, qualifiedName: String?, attributes a: [String: String] = [:]) {
        text = ""
        let n = name.lowercased()
        if n == "item" || n == "entry" { cur = ParsedItem(); return }
        guard cur != nil else { return }
        switch n {
        case "link":
            // Atom: <link href=… rel=alternate|enclosure/>. RSS: text content.
            if let href = a["href"] {
                let rel = a["rel"] ?? "alternate"
                if rel == "enclosure" { cur?.enclosureURL = href; cur?.enclosureType = a["type"] ?? "" }
                else if rel == "alternate", cur?.link.isEmpty == true { cur?.link = href }
            }
        case "enclosure":
            if let u = a["url"] { cur?.enclosureURL = u; cur?.enclosureType = (a["type"] ?? "").lowercased() }
        case "media:content":
            if cur?.enclosureURL.isEmpty == true, let u = a["url"], !u.contains("/vi/") { cur?.enclosureURL = u; cur?.enclosureType = (a["type"] ?? "").lowercased() }
        default: break
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters s: String) { text += s }
    public func parser(_ parser: XMLParser, foundCDATA b: Data) { text += String(decoding: b, as: UTF8.self) }

    public func parser(_ parser: XMLParser, didEndElement name: String, namespaceURI: String?, qualifiedName: String?) {
        let n = name.lowercased()
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if n == "item" || n == "entry" {
            if var c = cur {
                if c.magnet.isEmpty, c.link.hasPrefix("magnet:") { c.magnet = c.link }
                if c.magnet.isEmpty, c.guid.hasPrefix("magnet:") { c.magnet = c.guid }
                feed.items.append(c)
            }
            cur = nil
            return
        }
        guard cur != nil else {
            if n == "title", !gotTitle, !t.isEmpty { feed.title = t; gotTitle = true }
            return
        }
        switch n {
        case "title": if cur?.title.isEmpty == true { cur?.title = t }
        case "link": if cur?.link.isEmpty == true, !t.isEmpty { cur?.link = t }
        case "guid", "id": if cur?.guid.isEmpty == true { cur?.guid = t }
        case "pubdate", "published", "updated", "dc:date":
            if cur?.date == nil { cur?.date = Self.parseDate(t) }
        case "torrent:magneturi", "magneturi": cur?.magnet = t
        default: break
        }
    }

    static func parseDate(_ s: String) -> Date? {
        let iso = ISO8601DateFormatter()
        if let d = iso.date(from: s) { return d }
        iso.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        if let d = iso.date(from: s) { return d }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        for fmt in ["EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, d MMM yyyy HH:mm:ss Z"] {
            f.dateFormat = fmt
            if let d = f.date(from: s) { return d }
        }
        return nil
    }
}

// MARK: YouTube

public enum YouTubeFeed {
    public static func feedURL(channelID: String) -> String { "https://www.youtube.com/feeds/videos.xml?channel_id=\(channelID)" }

    /// URLs that already contain the id: /channel/UC…, /playlist?list=…, feeds/videos.xml…
    public static func directFeedURL(_ s: String) -> String? {
        guard let u = URL(string: s), let host = u.host?.lowercased(), host.hasSuffix("youtube.com") else { return nil }
        if u.path.hasPrefix("/feeds/videos.xml") { return s }
        if let r = u.path.range(of: "/channel/") {
            let id = String(u.path[r.upperBound...]).split(separator: "/").first.map(String.init) ?? ""
            if id.hasPrefix("UC") { return feedURL(channelID: id) }
        }
        if u.path == "/playlist", let list = URLComponents(url: u, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "list" })?.value {
            return "https://www.youtube.com/feeds/videos.xml?playlist_id=\(list)"
        }
        return nil
    }

    public static func isYouTube(_ s: String) -> Bool { (URL(string: s)?.host?.lowercased() ?? "").hasSuffix("youtube.com") }

    /// Finds the channel id in a channel page's HTML.
    public static func channelID(inHTML html: String) -> String? {
        let patterns = [#"<link rel="canonical" href="https://www\.youtube\.com/channel/(UC[\w-]{20,})""#,
                        #""channelId":"(UC[\w-]{20,})""#,
                        #"channel_id=(UC[\w-]{20,})"#,
                        #""externalId":"(UC[\w-]{20,})""#,
                        #"youtube\.com/channel/(UC[\w-]{20,})"#]
        for p in patterns {
            if let re = try? NSRegularExpression(pattern: p), let m = re.firstMatch(in: html, range: NSRange(html.startIndex..., in: html)),
               let r = Range(m.range(at: 1), in: html) { return String(html[r]) }
        }
        return nil
    }
}

// MARK: store + poller

public struct FeedError: LocalizedError {
    public var errorDescription: String?
    init(_ s: String) { errorDescription = s }
}

@MainActor
public final class FeedStore: ObservableObject {
    public static let shared = FeedStore()
    @Published public private(set) var feeds: [Feed] = []
    @Published public private(set) var checking: Set<String> = []
    private var loaded = false
    private var timer: Timer?
    public static var file: URL { Paths.appSupport.appendingPathComponent("feeds.json") }

    public func load() {
        guard !loaded else { return }
        loaded = true
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        if let d = try? Data(contentsOf: Self.file), let f = try? dec.decode([Feed].self, from: d) { feeds = f }
    }

    func startPolling() {
        load()
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 60, repeats: true) { _ in Task { @MainActor in await FeedStore.shared.checkDue() } }
        Task { try? await Task.sleep(nanoseconds: 8_000_000_000); await checkDue() }
    }

    public func checkDue() async {
        for f in feeds where f.enabled && !checking.contains(f.id) {
            let due = f.lastChecked.map { Date().timeIntervalSince($0) >= Double(max(1, f.intervalMinutes)) * 60 } ?? true
            if due { await check(f.id) }
        }
    }

    public func update(_ id: String, _ change: (inout Feed) -> Void) {
        guard let i = feeds.firstIndex(where: { $0.id == id }) else { return }
        change(&feeds[i])
        save()
    }

    public func remove(_ id: String) { feeds.removeAll { $0.id == id }; save() }

    private func save() {
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let d = try? enc.encode(feeds) { try? d.write(to: Self.file, options: .atomic) }
    }

    static func fetch(_ urlString: String) async throws -> Data {
        guard let u = URL(string: urlString), u.scheme == "http" || u.scheme == "https" else { throw FeedError("Not a web address") }
        var req = URLRequest(url: u, timeoutInterval: 30)
        req.setValue(SettingsStore.shared.current.userAgent, forHTTPHeaderField: "User-Agent")
        req.setValue("application/rss+xml, application/atom+xml, application/xml, text/xml, */*", forHTTPHeaderField: "Accept")
        let (data, resp) = try await URLSession.shared.data(for: req)
        if let h = resp as? HTTPURLResponse, !(200..<300).contains(h.statusCode) { throw FeedError("HTTP \(h.statusCode)") }
        return data
    }

    /// Turns whatever the user pasted into a feed URL (resolving YouTube @handles by reading the page).
    public static func resolve(_ input: String) async throws -> String {
        var s = input.trimmingCharacters(in: .whitespacesAndNewlines)
        if s.hasPrefix("feed://") { s = "https://" + s.dropFirst(7) }
        if !s.contains("://") { s = "https://" + s }
        if let d = YouTubeFeed.directFeedURL(s) { return d }
        if YouTubeFeed.isYouTube(s) {
            let html = String(decoding: try await fetch(s), as: UTF8.self)
            guard let id = YouTubeFeed.channelID(inHTML: html) else { throw FeedError("Could not find the channel id on that page") }
            return YouTubeFeed.feedURL(channelID: id)
        }
        return s
    }

    @discardableResult
    public func add(_ input: String, onlyNew: Bool = true) async throws -> Feed {
        load()
        let resolved = try await Self.resolve(input)
        if feeds.contains(where: { $0.resolvedURL == resolved }) { throw FeedError("This feed is already added") }
        let data = try await Self.fetch(resolved)
        guard let parsed = FeedParser.parse(data), !(parsed.items.isEmpty && parsed.title.isEmpty) else { throw FeedError("That address is not an RSS or Atom feed") }
        var f = Feed(url: input, resolvedURL: resolved, name: parsed.title.isEmpty ? (Links.host(resolved) ?? "Feed") : parsed.title)
        f.kind = YouTubeFeed.isYouTube(resolved) ? "youtube" : parsed.detectedKind
        f.onlyNew = onlyNew
        f.lastChecked = Date()
        if onlyNew {
            f.seen = parsed.items.map(\.key)
            f.items = parsed.items.prefix(30).map { FeedItem(id: $0.key, title: $0.title, link: $0.downloadURL, date: $0.date, status: "existing") }
        }
        feeds.insert(f, at: 0)
        save()
        AutoLog.shared.add("feed added: \(f.name) (\(f.kind), \(parsed.items.count) items\(onlyNew ? ", existing marked seen" : ""))")
        if !onlyNew { await check(f.id) }
        return f
    }

    /// Does the title pass the include/exclude filters?
    public nonisolated static func passes(title: String, include: String, exclude: String) -> Bool {
        func hit(_ p: String) -> Bool {
            guard let re = try? NSRegularExpression(pattern: p, options: [.caseInsensitive]) else { return false }
            return re.firstMatch(in: title, range: NSRange(title.startIndex..., in: title)) != nil
        }
        if !include.isEmpty, !hit(include) { return false }
        if !exclude.isEmpty, hit(exclude) { return false }
        return true
    }

    public func check(_ id: String) async {
        guard let f = feeds.first(where: { $0.id == id }), !checking.contains(id) else { return }
        checking.insert(id)
        defer { checking.remove(id) }
        do {
            let data = try await Self.fetch(f.resolvedURL)
            guard let parsed = FeedParser.parse(data) else { throw FeedError("Could not read the feed") }
            let seen = Set(f.seen)
            let fresh = parsed.items.filter { !seen.contains($0.key) }
            var newItems: [FeedItem] = []
            var newSeen: [String] = []
            // Oldest first so downloads queue in publishing order.
            for it in fresh.reversed() {
                newSeen.append(it.key)
                var item = FeedItem(id: it.key, title: it.title, link: it.downloadURL, date: it.date, status: "new")
                if it.downloadURL.isEmpty { item.status = "error: no link" }
                else if !Self.passes(title: it.title, include: f.include, exclude: f.exclude) { item.status = "filtered" }
                else {
                    var o = AddOptions()
                    o.source = .api
                    if !f.folder.isEmpty { o.folder = (f.folder as NSString).expandingTildeInPath }
                    do {
                        try await DownloadManager.shared.add(url: it.downloadURL, options: o)
                        item.status = "queued"
                        AutoLog.shared.add("feed \(f.name): queued \(it.title)")
                    } catch is DuplicateError { item.status = "duplicate" }
                    catch { item.status = "error: \(error.localizedDescription)" }
                }
                newItems.append(item)
            }
            update(id) {
                if $0.name.isEmpty { $0.name = parsed.title }
                if $0.kind == "generic" { $0.kind = parsed.detectedKind }
                $0.seen = Array(($0.seen + newSeen).suffix(3000))
                $0.items = Array((newItems.reversed() + $0.items).prefix(40))
                $0.lastChecked = Date()
                $0.lastError = nil
            }
            AutoLog.shared.add("feed \(f.name): checked, \(parsed.items.count) items, \(fresh.count) new")
        } catch {
            update(id) { $0.lastChecked = Date(); $0.lastError = error.localizedDescription }
            AutoLog.shared.add("feed \(f.name): \(error.localizedDescription)")
        }
    }
}
