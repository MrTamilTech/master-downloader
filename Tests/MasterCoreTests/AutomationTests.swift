import Foundation
import XCTest
@testable import MasterCore

final class AutomationTests: XCTestCase {
    func testRuleMatching() {
        var r = DownloadRule()
        r.hostContains = "youtu"
        XCTAssertTrue(r.matches(.init(url: "https://www.youtube.com/watch?v=1", hosts: ["youtube.com"], kind: "video", ext: "", size: nil)))
        XCTAssertTrue(r.matches(.init(url: "https://youtu.be/1", hosts: ["youtu.be"], kind: "video", ext: "", size: nil)))
        XCTAssertFalse(r.matches(.init(url: "https://vimeo.com/1", hosts: ["vimeo.com"], kind: "video", ext: "", size: nil)))
        r.kind = "audio"
        XCTAssertFalse(r.matches(.init(url: "https://youtu.be/1", hosts: ["youtu.be"], kind: "video", ext: "", size: nil)))

        var sw = DownloadRule()
        sw.extensions = "dmg, .pkg"
        XCTAssertTrue(sw.matches(.init(url: "https://x.com/a.dmg", hosts: ["x.com"], kind: "file", ext: "DMG", size: 5)))
        XCTAssertTrue(sw.matches(.init(url: "https://x.com/a.pkg", hosts: ["x.com"], kind: "file", ext: "pkg", size: 5)))
        XCTAssertFalse(sw.matches(.init(url: "https://x.com/a.zip", hosts: ["x.com"], kind: "file", ext: "zip", size: 5)))

        var big = DownloadRule()
        big.minSizeMB = 100; big.maxSizeMB = 500
        let mb: Int64 = 1_048_576
        XCTAssertTrue(big.matches(.init(url: "u", hosts: [], kind: "file", ext: "", size: 200 * mb)))
        XCTAssertFalse(big.matches(.init(url: "u", hosts: [], kind: "file", ext: "", size: 50 * mb)))
        XCTAssertFalse(big.matches(.init(url: "u", hosts: [], kind: "file", ext: "", size: 900 * mb)))
        XCTAssertFalse(big.matches(.init(url: "u", hosts: [], kind: "file", ext: "", size: nil)))

        var re = DownloadRule()
        re.urlRegex = #"/releases/.*\.zip$"#
        XCTAssertTrue(re.matches(.init(url: "https://github.com/a/b/releases/v1/x.zip", hosts: [], kind: "file", ext: "zip", size: nil)))
        XCTAssertFalse(re.matches(.init(url: "https://github.com/a/b/x.zip", hosts: [], kind: "file", ext: "zip", size: nil)))

        var off = sw; off.enabled = false
        XCTAssertFalse(off.matches(.init(url: "a.dmg", hosts: [], kind: "file", ext: "dmg", size: nil)))
        XCTAssertFalse(DownloadRule().matches(.init(url: "a", hosts: [], kind: "file", ext: "", size: nil)), "a rule with no conditions never matches")
        // first enabled wins
        var a = sw; a.name = "A"; var b = sw; b.name = "B"
        XCTAssertEqual(AutoRules.firstMatch([a, b], .init(url: "a.dmg", hosts: [], kind: "file", ext: "dmg", size: nil))?.name, "A")
    }

    func testRuleApply() {
        var r = DownloadRule()
        r.hostContains = "youtu"; r.quality = "1080"; r.container = "mp4"; r.folder = "/tmp/yt"; r.startPaused = true; r.speedLimit = 1000
        var o = AddOptions()
        AutoRules.apply(r, to: &o, kind: "video", settings: AppSettings())
        XCTAssertEqual(o.folder, "/tmp/yt")
        XCTAssertEqual(o.video?.quality, "1080")
        XCTAssertEqual(o.video?.container, "mp4")
        XCTAssertFalse(o.start)
        XCTAssertEqual(o.speedLimit, 1000)
        XCTAssertTrue(DownloadRule.presets.count >= 2)
    }

    func testTemplate() {
        var c = RenameTemplate.Context()
        c.title = "My Song"; c.site = "youtube.com"; c.quality = "1080p"; c.ext = "mp4"; c.id = "abcdef123456"; c.kind = "video"; c.n = 7
        c.date = Date(timeIntervalSince1970: 1_700_000_000)
        let out = RenameTemplate.render("{title}-{quality}-{n}", c)
        XCTAssertEqual(out, "My Song-1080p-7.mp4")
        XCTAssertEqual(RenameTemplate.render("{site} {title}.{ext}", c), "youtube.com My Song.mp4")
        XCTAssertEqual(RenameTemplate.render("{kind}_{id}", c), "video_abcdef12.mp4")
        let d = RenameTemplate.render("{date}_{time}", c)
        XCTAssertTrue(d.range(of: #"^\d{4}-\d{2}-\d{2}_\d{2}-\d{2}-\d{2}\.mp4$"#, options: .regularExpression) != nil, d)
        c.quality = ""
        XCTAssertEqual(RenameTemplate.render("{title} [{quality}]", c), "My Song.mp4")
        c.title = "a/b:c"
        XCTAssertEqual(RenameTemplate.render("{title}", c), "a-b-c.mp4")
    }

    func testSafeRename() throws {
        let dir = NSTemporaryDirectory() + "mdl-rename-\(UUID().uuidString)"
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let a = dir + "/a.txt", b = dir + "/b.txt"
        try "A".write(toFile: a, atomically: true, encoding: .utf8)
        try "B".write(toFile: b, atomically: true, encoding: .utf8)
        let new = try AutoRunner.rename(a, to: "b.txt")
        XCTAssertEqual((new as NSString).lastPathComponent, "b (2).txt")
        XCTAssertEqual(try String(contentsOfFile: b), "B", "existing file untouched")
        XCTAssertEqual(try String(contentsOfFile: new), "A")
    }

    func testRSSPodcast() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <rss version="2.0"><channel><title>My Podcast</title><link>https://p.example</link>
        <item><title>Episode 2</title><link>https://p.example/2</link><guid isPermaLink="false">ep-2</guid>
        <pubDate>Mon, 02 Jan 2023 10:00:00 +0000</pubDate>
        <enclosure url="https://cdn.example/ep2.mp3" length="123" type="audio/mpeg"/></item>
        <item><title><![CDATA[Episode 1 & more]]></title><guid>ep-1</guid>
        <enclosure url="https://cdn.example/ep1.mp3" type="audio/mpeg"/></item>
        </channel></rss>
        """
        let f = try XCTUnwrap(FeedParser.parse(Data(xml.utf8)))
        XCTAssertEqual(f.title, "My Podcast")
        XCTAssertEqual(f.items.count, 2)
        XCTAssertEqual(f.items[0].guid, "ep-2")
        XCTAssertEqual(f.items[0].downloadURL, "https://cdn.example/ep2.mp3")
        XCTAssertNotNil(f.items[0].date)
        XCTAssertEqual(f.items[1].title, "Episode 1 & more")
        XCTAssertEqual(f.detectedKind, "podcast")
    }

    func testRSSTorrent() throws {
        let xml = """
        <rss version="2.0" xmlns:torrent="http://xmlns.ezrss.it/0.1/"><channel><title>Tracker</title>
        <item><title>Ubuntu 24.04</title><link>https://t.example/view/1</link><guid>g1</guid>
        <torrent:magnetURI><![CDATA[magnet:?xt=urn:btih:ABCDEF&dn=ubuntu]]></torrent:magnetURI></item>
        <item><title>Debian</title><link>https://t.example/dl/2.torrent</link><guid>g2</guid>
        <enclosure url="https://t.example/dl/2.torrent" type="application/x-bittorrent"/></item>
        </channel></rss>
        """
        let f = try XCTUnwrap(FeedParser.parse(Data(xml.utf8)))
        XCTAssertEqual(f.items[0].downloadURL, "magnet:?xt=urn:btih:ABCDEF&dn=ubuntu")
        XCTAssertEqual(f.items[1].downloadURL, "https://t.example/dl/2.torrent")
        XCTAssertEqual(f.detectedKind, "torrent")
    }

    func testYouTubeAtom() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <feed xmlns:yt="http://www.youtube.com/xml/schemas/2015" xmlns:media="http://search.yahoo.com/mrss/" xmlns="http://www.w3.org/2005/Atom">
        <link rel="self" href="http://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv"/>
        <id>yt:channel:UCabcdefghijklmnopqrstuv</id><title>Some Channel</title>
        <entry><id>yt:video:VID1</id><yt:videoId>VID1</yt:videoId><title>First video</title>
        <link rel="alternate" href="https://www.youtube.com/watch?v=VID1"/>
        <published>2024-05-01T12:00:00+00:00</published><updated>2024-05-02T12:00:00+00:00</updated>
        <media:group><media:title>First video</media:title><media:content url="https://www.youtube.com/v/VID1?version=3" type="application/x-shockwave-flash"/></media:group></entry>
        </feed>
        """
        let f = try XCTUnwrap(FeedParser.parse(Data(xml.utf8)))
        XCTAssertEqual(f.title, "Some Channel")
        XCTAssertEqual(f.items.count, 1)
        XCTAssertEqual(f.items[0].guid, "yt:video:VID1")
        XCTAssertEqual(f.items[0].link, "https://www.youtube.com/watch?v=VID1")
        XCTAssertNotNil(f.items[0].date)
        XCTAssertEqual(YouTubeFeed.directFeedURL("https://www.youtube.com/channel/UCabcdefghijklmnopqrstuv"),
                       "https://www.youtube.com/feeds/videos.xml?channel_id=UCabcdefghijklmnopqrstuv")
        XCTAssertEqual(YouTubeFeed.channelID(inHTML: "x \"channelId\":\"UCabcdefghijklmnopqrstuv\" y"), "UCabcdefghijklmnopqrstuv")
        XCTAssertNil(YouTubeFeed.directFeedURL("https://www.youtube.com/@name"))
    }

    func testFeedFilters() {
        XCTAssertTrue(FeedStore.passes(title: "Show S01E02 1080p", include: "1080p", exclude: ""))
        XCTAssertFalse(FeedStore.passes(title: "Show S01E02 720p", include: "1080p", exclude: ""))
        XCTAssertFalse(FeedStore.passes(title: "Show CAM 1080p", include: "1080p", exclude: "cam|ts"))
        XCTAssertTrue(FeedStore.passes(title: "anything", include: "", exclude: ""))
        XCTAssertFalse(FeedStore.passes(title: "anything", include: "^$", exclude: ""))
    }

    func testStatsAggregation() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let now = cal.date(from: DateComponents(year: 2025, month: 3, day: 15, hour: 12))!
        func day(_ d: Int, _ m: Int = 3) -> Date { cal.date(from: DateComponents(year: 2025, month: m, day: d, hour: 8))! }
        let r = [
            StatRecord(id: "1", date: day(15), bytes: 1000, kind: "file", site: "a.com", networks: ["en0": 600, "en1": 400], seconds: 10),
            StatRecord(id: "2", date: day(15), bytes: 500, kind: "video", site: "youtube.com", networks: ["en0": 500], seconds: 5),
            StatRecord(id: "3", date: day(14), bytes: 200, kind: "file", site: "a.com", networks: [:], seconds: 0),
            StatRecord(id: "4", date: day(20, 2), bytes: 100, kind: "file", site: "b.com", networks: [:], seconds: 1),
            StatRecord(id: "5", date: day(1, 1), bytes: 9999, kind: "file", site: "old.com", networks: [:], seconds: 1),
        ]
        let days = StatsMath.perDay(r, days: 30, now: now, calendar: cal)
        XCTAssertEqual(days.reduce(0) { $0 + $1.bytes }, 1000 + 500 + 200 + 100)   // 5th record is outside the 30 days
        XCTAssertEqual(days.filter { $0.day == cal.startOfDay(for: day(15)) }.count, 2)
        XCTAssertEqual(StatsMath.perNetwork(r).first?.name, "en0")
        XCTAssertEqual(StatsMath.perNetwork(r).first?.bytes, 1100)
        XCTAssertEqual(StatsMath.topSites(r, limit: 2).map(\.site), ["old.com", "a.com"])
        let t = StatsMath.totals(r, now: now, calendar: cal)
        XCTAssertEqual(t.allBytes, 11799)
        XCTAssertEqual(t.monthBytes, 1700)
        XCTAssertEqual(t.monthCount, 3)
        XCTAssertEqual(t.averageSpeed, Double(1000 + 500 + 100 + 9999) / 17.0, accuracy: 0.001)
    }

    func testUnzip() throws {
        let dir = NSTemporaryDirectory() + "mdl-zip-\(UUID().uuidString)"
        let src = dir + "/src"
        try FileManager.default.createDirectory(atPath: src, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        try "hello".write(toFile: src + "/hello.txt", atomically: true, encoding: .utf8)
        let zip = dir + "/pack.zip"
        let z = Shell.run("/usr/bin/ditto", ["-c", "-k", "--keepParent", src, zip])
        XCTAssertEqual(z.code, 0, z.err)
        XCTAssertTrue(AutoRunner.isArchive(zip))
        let (dest, msg) = AutoRunner.unzip(zip, deleteArchive: false)
        let d = try XCTUnwrap(dest, msg)
        XCTAssertEqual((d as NSString).lastPathComponent, "pack")
        XCTAssertEqual(try String(contentsOfFile: d + "/src/hello.txt"), "hello")
        // tar.gz
        let tgz = dir + "/t.tar.gz"
        XCTAssertEqual(Shell.run("/usr/bin/tar", ["-czf", tgz, "-C", src, "hello.txt"]).code, 0)
        let (d2, m2) = AutoRunner.unzip(tgz, deleteArchive: false)
        XCTAssertEqual(try String(contentsOfFile: XCTUnwrap(d2, m2) + "/hello.txt"), "hello")
        // script env + timeout path
        let (code, out) = AutoRunner.runScript("echo $MDL_TITLE:$MDL_KIND", env: ["MDL_TITLE": "T", "MDL_KIND": "file"], cwd: dir)
        XCTAssertEqual(code, 0)
        XCTAssertEqual(out, "T:file")
    }
}
