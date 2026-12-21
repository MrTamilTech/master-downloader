import Foundation
import XCTest
@testable import MasterCore

final class TorrentFeatureTests: XCTestCase {
    private func tempDir() throws -> URL {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-tv2-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: d, withIntermediateDirectories: true)
        return d
    }

    func testCreateThenInspect() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let src = root.appendingPathComponent("Album")
        try FileManager.default.createDirectory(at: src.appendingPathComponent("sub"), withIntermediateDirectories: true)
        let a = Data((0..<100_000).map { UInt8($0 % 251) }), b = Data(repeating: 7, count: 33_333)
        try a.write(to: src.appendingPathComponent("a.bin"))
        try b.write(to: src.appendingPathComponent("sub/b.bin"))
        let out = root.appendingPathComponent("Album.torrent")

        var req = TorrentEngine.CreateRequest(source: src.path, output: out.path)
        req.trackers = ["udp://tracker.example.org:1337/announce"]
        req.comment = "unit test"
        req.isPrivate = true
        let r = try TorrentEngine.createTorrent(req)
        XCTAssertEqual(r.files, 2)
        XCTAssertEqual(r.totalSize, Int64(a.count + b.count))

        let meta = try XCTUnwrap(TorrentEngine.inspect(torrentFile: out.path))
        XCTAssertNil(meta.error)
        XCTAssertEqual(meta.name, "Album")
        XCTAssertEqual(meta.total_size, Int64(a.count + b.count))
        XCTAssertEqual(meta.info_hash, r.infoHash)
        let files = (meta.files ?? []).sorted { $0.path < $1.path }
        XCTAssertEqual(files.map(\.path), ["Album/a.bin", "Album/sub/b.bin"])
        XCTAssertEqual(files.map(\.size), [Int64(a.count), Int64(b.count)])
    }

    func testCreateSingleFileAndEmptyFolder() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let f = root.appendingPathComponent("one.txt")
        try Data("hello torrent".utf8).write(to: f)
        let r = try TorrentEngine.createTorrent(.init(source: f.path, output: root.appendingPathComponent("one.torrent").path))
        XCTAssertEqual(r.files, 1)
        XCTAssertEqual(r.totalSize, 13)
        let empty = root.appendingPathComponent("empty")
        try FileManager.default.createDirectory(at: empty, withIntermediateDirectories: true)
        XCTAssertThrowsError(try TorrentEngine.createTorrent(.init(source: empty.path, output: root.appendingPathComponent("e.torrent").path)))
    }

    func testBlocklistParsesBothFormats() throws {
        let root = try tempDir()
        defer { try? FileManager.default.removeItem(at: root) }
        let list = root.appendingPathComponent("list.txt")
        try """
        # comment
        001.002.003.000 - 001.002.003.255 , 000 , Evil Corp
        010.000.000.001 - 010.000.000.009 , 200 , Allowed range
        Some Org:192.168.5.1-192.168.5.20
        8.8.8.0-8.8.8.255
        not a rule
        """.write(to: list, atomically: true, encoding: .utf8)
        // No session needed: the count is returned either way (allowed ranges and junk are skipped).
        XCTAssertEqual(TorrentEngine.shared.setBlocklist(list.path), 3)
    }

    /// MASTERDL_BLOCKLIST_URL=http://127.0.0.1:…/list.dat.gz (a gzip eMule list with 2 rules) and MASTERDL_HOME.
    func testBlocklistDownloadGzip() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["MASTERDL_BLOCKLIST_URL"] != nil && env["MASTERDL_HOME"] != nil)
        SettingsStore.shared.update { $0.torrentBlocklistURL = env["MASTERDL_BLOCKLIST_URL"]! }
        let n = await TorrentBlocklist.refresh()
        XCTAssertNil(TorrentBlocklist.lastError)
        XCTAssertEqual(n, 2)
        XCTAssertEqual(TorrentBlocklist.ruleCount, 2)
        XCTAssertNotNil(TorrentBlocklist.cachedPath)
        SettingsStore.shared.update { $0.torrentBlocklistURL = "" }
        let cleared = await TorrentBlocklist.refresh()
        XCTAssertEqual(cleared, 0)
    }

    func testProxyParsing() {
        XCTAssertEqual(TorrentProxy.settings("")["proxy_type"] as? String, "none")
        let h = TorrentProxy.settings("http://10.0.0.1:3128")
        XCTAssertEqual(h["proxy_type"] as? String, "http"); XCTAssertEqual(h["proxy_port"] as? Int, 3128)
        let s = TorrentProxy.settings("socks5://bob:p%40ss@proxy.local:1081")
        XCTAssertEqual(s["proxy_type"] as? String, "socks5_pw")
        XCTAssertEqual(s["proxy_host"] as? String, "proxy.local")
        XCTAssertEqual(s["proxy_user"] as? String, "bob"); XCTAssertEqual(s["proxy_pass"] as? String, "p@ss")
        XCTAssertEqual(TorrentProxy.settings("socks5://h:9")["proxy_type"] as? String, "socks5")
    }

    func testTorznabParsing() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0" xmlns:torznab="http://torznab.com/schemas/2015/feed">
          <channel><title>Test</title>
            <item>
              <title>Sintel (2010) 1080p</title>
              <guid>https://idx.example/details/1</guid>
              <link>https://idx.example/dl/1.torrent</link>
              <pubDate>Fri, 06 Nov 2026 10:30:00 +0000</pubDate>
              <size>1073741824</size>
              <enclosure url="https://idx.example/dl/1.torrent" length="1073741824" type="application/x-bittorrent"/>
              <torznab:attr name="seeders" value="120"/>
              <torznab:attr name="peers" value="150"/>
              <torznab:attr name="magneturl" value="magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&amp;dn=Sintel"/>
            </item>
            <item>
              <title><![CDATA[Other & Thing]]></title>
              <link>https://idx.example/dl/2.torrent</link>
              <enclosure url="https://idx.example/dl/2.torrent" length="2048" type="application/x-bittorrent"/>
              <torznab:attr name="seeders" value="3"/>
              <torznab:attr name="leechers" value="9"/>
            </item>
            <item><title>No link</title></item>
          </channel>
        </rss>
        """
        let rows = try TorznabClient.parse(xml: Data(xml.utf8), source: "Fixture")
        XCTAssertEqual(rows.count, 2)
        XCTAssertEqual(rows[0].title, "Sintel (2010) 1080p")
        XCTAssertTrue(rows[0].link.hasPrefix("magnet:?xt=urn:btih:08ada5a7"))
        XCTAssertEqual(rows[0].size, 1_073_741_824)
        XCTAssertEqual(rows[0].seeders, 120)
        XCTAssertEqual(rows[0].peers, 30)
        XCTAssertEqual(rows[0].source, "Fixture")
        XCTAssertNotNil(rows[0].date)
        XCTAssertEqual(rows[1].title, "Other & Thing")
        XCTAssertEqual(rows[1].link, "https://idx.example/dl/2.torrent")
        XCTAssertEqual(rows[1].size, 2048)
        XCTAssertEqual(rows[1].peers, 9)

        let err = #"<?xml version="1.0"?><error code="100" description="Incorrect user credentials"/>"#
        XCTAssertThrowsError(try TorznabClient.parse(xml: Data(err.utf8), source: "x"))

        let u = try XCTUnwrap(TorznabClient.searchURL(TorznabSource(name: "J", url: "http://localhost:9117/api/v2.0/indexers/all/results/torznab/", apiKey: "k"), query: "sin tel"))
        XCTAssertTrue(u.absoluteString.contains("t=search") && u.absoluteString.contains("apikey=k") && u.absoluteString.contains("q=sin%20tel"))
    }

    /// Live: Sintel magnet → stream the mp4 → ranged GET. MASTERDL_TORRENT_TEST=1 and MASTERDL_HOME=<temp dir> required.
    func testLiveSintelStream() async throws {
        let env = ProcessInfo.processInfo.environment
        try XCTSkipUnless(env["MASTERDL_TORRENT_TEST"] == "1" && env["MASTERDL_HOME"] != nil, "set MASTERDL_TORRENT_TEST=1 and MASTERDL_HOME")
        SettingsStore.shared.update { $0.torrentPort = 6992 }
        let save = try tempDir()
        defer { try? FileManager.default.removeItem(at: save) }
        let magnet = "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&dn=Sintel&tr=udp%3A%2F%2Fexplodie.org%3A6969&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337%2Fannounce&tr=wss%3A%2F%2Ftracker.webtorrent.dev"
        let eng = TorrentEngine.shared
        let hash = try eng.add(.init(magnet: magnet, savePath: save.path))
        defer { eng.remove(hash, deleteFiles: true) }

        var files: [TorrentFileEntry] = []
        for _ in 0..<240 {
            files = eng.files(hash)
            if !files.isEmpty { break }
            try await Task.sleep(nanoseconds: 500_000_000)
        }
        XCTAssertFalse(files.isEmpty, "no metadata within 120 s")
        let mp4 = try XCTUnwrap(files.filter { $0.path.lowercased().hasSuffix(".mp4") }.max { $0.size < $1.size })
        print("TORRENT FILES:", files.map { "\($0.path) \($0.size)" })

        eng.streamPrepare(hash, file: mp4.index)
        let url = try await TorrentStreamer.shared.streamURL(hash: hash, fileIndex: mp4.index, name: (mp4.path as NSString).lastPathComponent)
        print("STREAM URL:", url)
        var req = URLRequest(url: url, timeoutInterval: 180)
        req.setValue("bytes=0-1048575", forHTTPHeaderField: "Range")
        let t0 = Date()
        let data: Data, resp: URLResponse
        do { (data, resp) = try await URLSession.shared.data(for: req) } catch { print("REQUEST FAILED:", error); throw error }
        let http = try XCTUnwrap(resp as? HTTPURLResponse)
        print("RANGE 0-1048575: status \(http.statusCode), \(data.count) bytes in \(String(format: "%.1f", Date().timeIntervalSince(t0))) s, Content-Range \(http.value(forHTTPHeaderField: "Content-Range") ?? "-")")
        XCTAssertEqual(http.statusCode, 206)
        XCTAssertEqual(data.count, 1_048_576)
        XCTAssertEqual(http.value(forHTTPHeaderField: "Content-Range"), "bytes 0-1048575/\(mp4.size)")
        // An mp4 starts with an ftyp box.
        XCTAssertEqual(String(decoding: data[4..<8], as: UTF8.self), "ftyp")

        // Seek near the end (moov / tail) and make sure it also answers.
        var tail = URLRequest(url: url, timeoutInterval: 180)
        tail.setValue("bytes=-65536", forHTTPHeaderField: "Range")
        let (td, tr) = try await URLSession.shared.data(for: tail)
        print("RANGE tail: status \((tr as? HTTPURLResponse)?.statusCode ?? 0), \(td.count) bytes")
        XCTAssertEqual((tr as? HTTPURLResponse)?.statusCode, 206)
        XCTAssertEqual(td.count, 65536)

        let pieces = eng.pieceStates(hash)
        print("PIECES:", pieces?.have ?? -1, "of", pieces?.pieces ?? -1)
        XCTAssertGreaterThan(pieces?.have ?? 0, 0)
        print("TRACKERS:", eng.trackers(hash).map { "\($0.url) \($0.status)" })
        XCTAssertFalse(eng.trackers(hash).isEmpty)
    }
}
