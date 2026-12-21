import Foundation
import Network
import XCTest
@testable import MasterCore

final class Version32Tests: XCTestCase {
    // MARK: is it still the same file

    func testDatesThatMeanNothing() {
        let now = "Mon, 21 Dec 2026 10:00:00 GMT"
        XCTAssertEqual(SameFile.realDate("Mon, 21 Dec 2026 09:00:00 GMT", answered: now), "Mon, 21 Dec 2026 09:00:00 GMT")
        XCTAssertNil(SameFile.realDate("Mon, 21 Dec 2026 09:59:30 GMT", answered: now), "made for this answer")
        XCTAssertNil(SameFile.realDate("Tue, 22 Dec 2026 09:00:00 GMT", answered: now))
        XCTAssertNil(SameFile.realDate("yesterday", answered: now))
        XCTAssertNil(SameFile.realDate(nil, answered: now))
    }

    func testChanged() {
        func c(_ s: (Int64?, Int64?), _ t: (String?, String?), _ d: (String?, String?)) -> Bool {
            SameFile.changed(size: (s.0, s.1), tag: (t.0, t.1), date: (d.0, d.1))
        }
        XCTAssertTrue(c((10, 11), ("a", "a"), (nil, nil)))
        XCTAssertTrue(c((10, 10), ("a", "b"), ("x", "x")))
        XCTAssertFalse(c((10, 10), ("a", "a"), ("x", "y")), "the tag decides when both sides have one")
        XCTAssertTrue(c((10, 10), (nil, "b"), ("x", "y")))
        XCTAssertFalse(c((10, 10), ("a", nil), ("x", "x")))
        XCTAssertFalse(c((nil, 10), (nil, "b"), (nil, "y")), "a list from an older version knows no date")
    }

    func testSamplesStayInsideWhatIsOnDisk() {
        let segs = [Segment(start: 0, end: 999_999, pos: 300_000), Segment(start: 1_000_000, end: 1_999_999, pos: 1_000_000), Segment(start: 2_000_000, end: 2_999_999, pos: 2_000_010)]
        let r = SameFile.samples(segs)
        XCTAssertEqual(r.count, 3)
        for x in r { XCTAssertTrue(segs.contains { x.lowerBound >= $0.start && x.upperBound < $0.pos }, "\(x)") }
        XCTAssertTrue(SameFile.samples([Segment(start: 0, end: 99, pos: 0)]).isEmpty)
        XCTAssertEqual(SameFile.samples([Segment(start: 0, end: 99, pos: 1)]), [0...0])
    }

    // MARK: queue

    private func waiting(_ names: String, high: String = "") -> [Job] {
        names.enumerated().map { i, c in
            var j = Job(url: "https://e.com/\(c)", kind: .file, title: String(c), folder: "/tmp")
            j.id = String(c); j.status = .queued; j.createdAt = Date(timeIntervalSince1970: 1000 + Double(i)); j.priority = high.contains(c) ? 10 : 0
            return j
        }
    }
    private func order(_ j: [Job]) -> String { QueueOrder.waiting(j).map(\.id).joined() }

    func testMoves() {
        let q = waiting("abcde")
        XCTAssertEqual(order(QueueOrder.moved(q, ["c"], .up)), "acbde")
        XCTAssertEqual(order(QueueOrder.moved(q, ["c"], .down)), "abdce")
        XCTAssertEqual(order(QueueOrder.moved(q, ["d"], .next)), "dabce")
        XCTAssertEqual(order(QueueOrder.moved(q, ["b", "c"], .up)), "bcade")
        XCTAssertEqual(order(QueueOrder.moved(q, ["b", "c"], .down)), "adbce")
        XCTAssertEqual(order(QueueOrder.moved(q, ["e", "c"], .next)), "ceabd")
        XCTAssertEqual(order(QueueOrder.moved(q, ["a", "b"], .up)), "abcde")
    }

    func testMovePastAnotherPriority() {
        let q = waiting("abc", high: "b")
        XCTAssertEqual(order(q), "bac")
        XCTAssertEqual(order(QueueOrder.moved(q, ["a"], .up)), "abc")
        XCTAssertEqual(order(QueueOrder.moved(q, ["c"], .next)), "cba")
        XCTAssertEqual(order(QueueOrder.moved(q, ["b"], .down)), "abc")
    }

    func testWhatCanMove() {
        let q = waiting("abc")
        XCTAssertEqual(QueueOrder.moves(["a"], in: q), [.down])
        XCTAssertEqual(QueueOrder.moves(["c"], in: q), [.up, .next])
        XCTAssertEqual(QueueOrder.moves(["b"], in: q), [.up, .down, .next])
        XCTAssertEqual(QueueOrder.moves(["a", "b", "c"], in: q), [])
        XCTAssertEqual(QueueOrder.moves(["x"], in: q), [])
        var later = Job(url: "https://e.com/z", kind: .file, title: "z", folder: "/tmp")
        later.id = "z"; later.status = .queued
        XCTAssertEqual(order(QueueOrder.moved(q, ["a"], .down) + [later]), "bacz", "what is added later still comes last")
    }

    // MARK: sound language

    private func sound(_ lang: String?, _ pref: Int?, note: String? = nil) -> MediaFormat {
        MediaFormat(id: "1", ext: "m4a", height: nil, fps: nil, vcodec: nil, acodec: "mp4a", size: 5, note: note, language: lang, languagePreference: pref)
    }

    func testLanguages() {
        let l = AudioLanguage.list([sound("hi", -1), sound("en", 10), sound("en", 10), sound("es-419", -1), sound(nil, nil), sound("x]", 1)])
        XCTAssertEqual(l.map(\.code), ["en", "es-419", "hi"])
        XCTAssertEqual(l.map(\.original), [true, false, false])
        XCTAssertEqual(AudioLanguage.list([sound("ta", nil), sound("hi", nil, note: "Hindi original, medium")]).first, AudioLanguage(code: "hi", original: true))
        for bad in ["", "e", "und", "en]", "-en", "a b", "../x", String(repeating: "a", count: 30)] { XCTAssertNil(AudioLanguage.safe(bad), bad) }
    }

    func testLanguageArguments() {
        func f(_ o: VideoOptions, name: String? = nil) -> (String, String) {
            let a = VideoEngine.shared.arguments(url: "https://example.com/v", options: o, folder: "/tmp/x", filename: name)
            return (a[a.firstIndex(of: "-f")! + 1], a[a.firstIndex(of: "-o")! + 1])
        }
        var o = VideoOptions()
        XCTAssertEqual(f(o).0, "bv*+ba/b")
        o.audioLanguage = "hi"
        XCTAssertTrue(f(o).0.hasPrefix("bv+ba[language=hi]/") && f(o).0.hasSuffix("/bv*+ba/b"))
        XCTAssertTrue(f(o).1.contains(" (hi).%(ext)s"), f(o).1)
        XCTAssertFalse(f(o, name: "Mine.mp4").1.contains("(hi)"))
        o.audioFormat = "mp3"
        XCTAssertTrue(f(o).0.hasPrefix("ba[language=hi]/"))
        o.audioLanguage = "hi]/b"
        XCTAssertEqual(f(o).0, "ba/b")
    }

    // MARK: new version

    func testUpdateAnswer() {
        XCTAssertTrue(UpdateCheck.isNewer("3.10.0", than: "3.9.2"))
        XCTAssertFalse(UpdateCheck.isNewer("3.2.0", than: "3.2.0"))
        XCTAssertFalse(UpdateCheck.isNewer("3.2", than: "3.2.0"))
        XCTAssertFalse(UpdateCheck.isNewer("nightly", than: "3.2.0"))
        func r(_ tag: String, _ file: String, _ extra: String = "") -> String {
            #"{"tag_name":"\#(tag)","html_url":"https://github.com/MrTamilTech/master-downloader/releases/tag/\#(tag)","assets":[{"name":"\#(file)"}]\#(extra)}"#
        }
        let list = "[" + [r("v3.4.0", "MasterDownloader-3.4.0-windows-setup.exe"), r("v4.0.0", "MasterDownloader-4.0.0-mac.zip", #","prerelease":true"#),
                          r("v3.3.0", "MasterDownloader-3.3.0-mac.zip"), r("v3.2.9", "MasterDownloader-3.2.9-mac.zip")].joined(separator: ",") + "]"
        XCTAssertEqual(UpdateCheck.parse(Data(list.utf8))?.version, "3.3.0")
        let evil = r("v9.0.0", "x-mac.zip").replacingOccurrences(of: "https://github.com/MrTamilTech", with: "https://evil.example")
        XCTAssertEqual(UpdateCheck.parse(Data("[\(evil)]".utf8))?.page, "https://github.com/MrTamilTech/master-downloader/releases")
        XCTAssertNil(UpdateCheck.parse(Data(#"{"message":"rate limit"}"#.utf8)))
    }

    func testFreeSpace() {
        XCTAssertGreaterThan(DiskSpace.free(at: "/tmp/not-there-\(UUID().uuidString)/deeper") ?? 0, 0, "a folder that is not made yet")
    }

    // MARK: a new link, against a real server

    @MainActor func testNewLinkCarriesOnOnlyWithTheSameFile() async throws {
        let size = 3 << 20, have: Int64 = 1 << 20
        let real = Data((0..<size).map { UInt8(truncatingIfNeeded: $0 &* 31 &+ $0 >> 8) })
        var other = real; other[100] ^= 1
        let server = try TinyServer(files: ["/same": real, "/other": other, "/short": real.prefix(2 << 20) + Data(), "/page": Data("<html><body>Sign in</body></html>".utf8)])
        defer { server.stop() }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("mdl32-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let part = dir.appendingPathComponent("f.bin.masterdl")
        var half = real.prefix(Int(have)) + Data(); half.append(Data(count: size - Int(have)))
        try half.write(to: part)

        let m = DownloadManager.shared
        var j = Job(url: "http://old.example/f.bin?expired", kind: .file, title: "f.bin", folder: dir.path)
        j.filename = "f.bin"; j.status = .failed; j.error = "HTTP 403"; j.totalBytes = Int64(size); j.resumable = true
        j.cookies = "secret=1"; j.headers = ["Authorization": "Bearer x", "X-Keep": "1"]
        j.segments = [Segment(start: 0, end: Int64(size) - 1, pos: have)]; j.downloadedBytes = have
        m.restore([j])
        defer { m.remove(j.id) }

        for (path, word) in [("/other", "different file"), ("/short", "different file"), ("/page", "web page"), ("/gone", "404")] {
            do { try await m.refreshLink(j.id, to: server.base + path); XCTFail("\(path) was taken") }
            catch { XCTAssertTrue(error.localizedDescription.contains(word), "\(path): \(error.localizedDescription)") }
            XCTAssertEqual(m.job(j.id)?.url, j.url)
            XCTAssertEqual(m.job(j.id)?.status, .failed)
        }
        do { try await m.refreshLink(j.id, to: "ftp://e.com/x"); XCTFail("ftp was taken") } catch {}
        XCTAssertFalse(server.seen.contains("secret") || server.seen.contains("Bearer"), "the old site's sign-in went to another host")

        server.clear()
        try await m.refreshLink(j.id, to: server.base + "/same")
        XCTAssertEqual(m.job(j.id)?.url, server.base + "/same")
        XCTAssertNil(m.job(j.id)?.cookies)
        XCTAssertEqual(m.job(j.id)?.headers, ["X-Keep": "1"])
        let done = dir.appendingPathComponent("f.bin")
        for _ in 0..<100 where m.job(j.id)?.status != .completed { try await Task.sleep(nanoseconds: 100_000_000) }
        XCTAssertEqual(m.job(j.id)?.status, .completed, m.job(j.id)?.error ?? "")
        XCTAssertEqual(try Data(contentsOf: done), real)
        // Only the probe and the samples may touch what was already there.
        let asked = server.seen.components(separatedBy: "\r\n").compactMap { l -> (Int, Int)? in
            guard l.lowercased().hasPrefix("range: bytes=") else { return nil }
            let n = l.split(separator: "=")[1].split(separator: "-").compactMap { Int($0) }
            return n.count == 2 ? (n[0], n[1]) : (n[0], size)
        }
        XCTAssertFalse(asked.isEmpty)
        for (from, to) in asked where from < Int(have) { XCTAssertLessThanOrEqual(to - from, 64 << 10, "it started over instead of carrying on") }
    }
}

/// Serves a few files with ranges, one request per connection.
private final class TinyServer: @unchecked Sendable {
    let base: String
    private let l: NWListener, q = DispatchQueue(label: "tiny"), files: [String: Data], lock = NSLock()
    private var log = ""
    var seen: String { lock.withLock { log } }
    func clear() { lock.withLock { log = "" } }
    func stop() { l.cancel() }

    init(files: [String: Data]) throws {
        self.files = files
        let l = try NWListener(using: .tcp, on: .any)
        self.l = l
        let ready = DispatchSemaphore(value: 0)
        l.stateUpdateHandler = { if case .ready = $0 { ready.signal() } }
        var handle: ((NWConnection) -> Void)?
        l.newConnectionHandler = { handle?($0) }
        let q = self.q
        l.start(queue: q)
        ready.wait()
        base = "http://127.0.0.1:\(l.port!.rawValue)"
        handle = { [weak self] c in c.start(queue: q); self?.read(c, Data()) }
    }

    private func read(_ c: NWConnection, _ got: Data) {
        c.receive(minimumIncompleteLength: 1, maximumLength: 65536) { [weak self] d, _, end, _ in
            guard let self, let d else { c.cancel(); return }
            let all = got + d
            guard let text = String(data: all, encoding: .utf8), text.contains("\r\n\r\n") else { return end ? c.cancel() : self.read(c, all) }
            self.answer(c, text)
        }
    }

    private func answer(_ c: NWConnection, _ text: String) {
        let first = text.split(separator: " "), path = String(first[1])
        lock.withLock { log += text }
        guard let f = files[path] else { return send(c, "404 Not Found", [:], Data(), head: false) }
        var h = ["Content-Type": path == "/page" ? "text/html" : "application/octet-stream", "Accept-Ranges": "bytes"]
        var body = f, code = "200 OK"
        if let r = text.range(of: #"(?i)range: bytes=\d+-\d*"#, options: .regularExpression) {
            let n = text[r].split(separator: "=")[1].split(separator: "-").map { Int($0)! }
            let to = min(n.count > 1 ? n[1] : f.count - 1, f.count - 1)
            body = f.subdata(in: n[0]..<to + 1)
            h["Content-Range"] = "bytes \(n[0])-\(to)/\(f.count)"
            code = "206 Partial Content"
        }
        send(c, code, h, body, head: first[0] == "HEAD")
    }

    private func send(_ c: NWConnection, _ code: String, _ h: [String: String], _ body: Data, head: Bool) {
        var s = "HTTP/1.1 \(code)\r\nContent-Length: \(body.count)\r\nConnection: close\r\n"
        for (k, v) in h { s += "\(k): \(v)\r\n" }
        c.send(content: Data((s + "\r\n").utf8) + (head ? Data() : body), contentContext: .finalMessage, isComplete: true, completion: .contentProcessed { _ in c.cancel() })
    }
}
