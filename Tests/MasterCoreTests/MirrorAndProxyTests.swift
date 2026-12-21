import CryptoKit
import Foundation
import XCTest
@testable import MasterCore

final class MirrorAndProxyTests: XCTestCase {
    // MARK: Metalink

    func testMetalink4() throws {
        let xml = """
        <?xml version="1.0" encoding="UTF-8"?>
        <metalink xmlns="urn:ietf:params:xml:ns:metalink">
          <generator>test</generator>
          <file name="example.iso">
            <size>1048576</size>
            <hash type="md5">D41D8CD98F00B204E9800998ECF8427E</hash>
            <hash type="sha-256">ABCDEF0123456789abcdef0123456789abcdef0123456789abcdef0123456789</hash>
            <url location="de" priority="2">https://b.example.com/example.iso</url>
            <url location="us" priority="1">https://a.example.com/example.iso</url>
            <url priority="3">ftp://c.example.com/example.iso</url>
            <metaurl mediatype="torrent">https://a.example.com/example.iso.torrent</metaurl>
          </file>
          <file name="second.iso"><url>https://z.example.com/second.iso</url></file>
        </metalink>
        """
        let f = try XCTUnwrap(Metalink.parse(Data(xml.utf8)))
        XCTAssertEqual(f.name, "example.iso")
        XCTAssertEqual(f.size, 1_048_576)
        XCTAssertEqual(f.primary?.absoluteString, "https://a.example.com/example.iso")
        XCTAssertEqual(f.mirrors.map(\.absoluteString), ["https://b.example.com/example.iso"])
        XCTAssertEqual(f.checksum, "sha256:abcdef0123456789abcdef0123456789abcdef0123456789abcdef0123456789")
        XCTAssertTrue(Metalink.looksLikeMetalink(URL(string: "https://x.org/a.meta4")!))
        XCTAssertTrue(Metalink.looksLikeMetalink(URL(string: "https://x.org/a.metalink")!))
        XCTAssertFalse(Metalink.looksLikeMetalink(URL(string: "https://x.org/a.iso")!))
    }

    func testMetalink3() throws {
        let xml = """
        <?xml version="1.0" encoding="utf-8"?>
        <metalink version="3.0" xmlns="http://www.metalinker.org/">
          <files>
            <file name="tool.zip">
              <size>2048</size>
              <verification>
                <hash type="sha1">0123456789abcdef0123456789abcdef01234567</hash>
                <hash type="sha256">00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff</hash>
              </verification>
              <resources>
                <url type="http" preference="50">http://low.example.com/tool.zip</url>
                <url type="https" preference="100">https://high.example.com/tool.zip</url>
                <url type="ftp" preference="100">ftp://ftp.example.com/tool.zip</url>
                <url type="bittorrent" preference="100">http://t.example.com/tool.torrent</url>
              </resources>
            </file>
          </files>
        </metalink>
        """
        let f = try XCTUnwrap(Metalink.parse(Data(xml.utf8)))
        XCTAssertEqual(f.name, "tool.zip")
        XCTAssertEqual(f.size, 2048)
        XCTAssertEqual(f.urls.map(\.absoluteString), ["https://high.example.com/tool.zip", "http://low.example.com/tool.zip"])
        XCTAssertEqual(f.checksum, "sha256:00112233445566778899aabbccddeeff00112233445566778899aabbccddeeff")
        XCTAssertEqual(f.hashes["sha1"], "0123456789abcdef0123456789abcdef01234567")
        XCTAssertNil(Metalink.parse(Data("<html></html>".utf8)))
    }

    // MARK: Proxy

    func testProxyParsing() {
        let http = ProxySpec.parse("http://proxy.local:3128")
        XCTAssertEqual(http, ProxySpec(kind: .http, host: "proxy.local", port: 3128, username: nil, password: nil))
        let socks = ProxySpec.parse("socks5://bob:p%40ss@10.0.0.2:1081")
        XCTAssertEqual(socks, ProxySpec(kind: .socks5, host: "10.0.0.2", port: 1081, username: "bob", password: "p@ss"))
        XCTAssertEqual(ProxySpec.parse("socks5://host")?.port, 1080)
        XCTAssertEqual(ProxySpec.parse("proxy.local:8888")?.kind, .http)
        XCTAssertEqual(ProxySpec.parse("  socks5h://h:9  ")?.kind, .socks5)
        XCTAssertNil(ProxySpec.parse(""))
        XCTAssertNil(ProxySpec.parse("ftp://h:21"))
        XCTAssertNil(ProxySpec.parse("http://h:99999"))
        XCTAssertEqual(ProxySpec.effective(job: " socks5://a:1 "), " socks5://a:1 ".trimmingCharacters(in: .whitespaces))
    }

    func testBatteryCapCombines() {
        XCTAssertEqual(Limiters.combine(0, 0), 0)
        XCTAssertEqual(Limiters.combine(5, 0), 5)
        XCTAssertEqual(Limiters.combine(0, 7), 7)
        XCTAssertEqual(Limiters.combine(5, 7), 5)
        XCTAssertEqual(Limiters.combine(9, 7), 7)
    }

    // MARK: data cap + stats

    private func date(_ y: Int, _ m: Int, _ d: Int) -> Date {
        Calendar.current.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    private func tempFile() -> URL {
        FileManager.default.temporaryDirectory.appendingPathComponent("netusage-\(UUID().uuidString).json")
    }

    func testPeriodKey() {
        XCTAssertEqual(DataCap.periodKey(date(2026, 11, 20), resetDay: 1), "2026-11-01")
        XCTAssertEqual(DataCap.periodKey(date(2026, 11, 4), resetDay: 5), "2026-10-05")
        XCTAssertEqual(DataCap.periodKey(date(2026, 11, 5), resetDay: 5), "2026-11-05")
        XCTAssertEqual(DataCap.periodKey(date(2027, 1, 2), resetDay: 15), "2026-12-15")
        XCTAssertEqual(DataCap.periodKey(date(2026, 3, 3), resetDay: 40), "2026-02-28")   // clamped to 28
    }

    func testDataCapAccountingAndRollover() throws {
        let file = tempFile()
        defer { try? FileManager.default.removeItem(at: file) }
        let cap = DataCap(file: file)
        cap.resetDayOverride = 1
        cap.capOverrideGB = ["en0": 0.001, "en9": 0]     // 1 MB cap on en0, none on en9
        let nov = date(2026, 11, 10)
        cap.add(network: "en0", bytes: 400_000, at: nov)
        cap.add(network: "en9", bytes: 5_000_000_000, at: nov)
        XCTAssertEqual(cap.usage("en0", at: nov), 400_000)
        XCTAssertFalse(cap.capReached("en0", at: nov))
        cap.add(network: "en0", bytes: 600_000, at: nov)
        XCTAssertTrue(cap.capReached("en0", at: nov))
        XCTAssertFalse(cap.capReached("en9", at: nov), "no cap set means never reached")
        // persisted
        cap.flush()
        let reloaded = DataCap(file: file)
        reloaded.resetDayOverride = 1
        XCTAssertEqual(reloaded.usage("en0", at: nov), 1_000_000)
        // a new month starts from zero and lifts the cap
        let dec = date(2026, 12, 2)
        XCTAssertEqual(reloaded.usage("en0", at: dec), 0)
        reloaded.capOverrideGB = ["en0": 0.001]
        XCTAssertFalse(reloaded.capReached("en0", at: dec))
        reloaded.add(network: "en0", bytes: 7, at: dec)
        XCTAssertEqual(reloaded.allUsage(at: dec), ["en0": 7])
        // custom reset day: Dec 10 is still the period that began Nov 15
        let c = DataCap(file: tempFile())
        c.resetDayOverride = 15
        c.add(network: "en0", bytes: 10, at: date(2026, 11, 20))
        XCTAssertEqual(c.usage("en0", at: date(2026, 12, 10)), 10)
        XCTAssertEqual(c.usage("en0", at: date(2026, 12, 16)), 0)
    }

    func testNetworkStatsRing() {
        let stats = NetworkStats()
        let t0 = Date(timeIntervalSince1970: 1_800_000_000)
        stats.record(network: "enX", bytes: 1000, at: t0)
        stats.record(network: "enX", bytes: 500, at: t0.addingTimeInterval(1))
        stats.record(network: "enX", bytes: 250, at: t0.addingTimeInterval(1.5))
        stats.record(network: "enX", bytes: 40, at: t0.addingTimeInterval(5))
        let s = stats.series("enX", at: t0.addingTimeInterval(6))   // window ends at t0+5
        XCTAssertEqual(s.count, 120)
        XCTAssertEqual(s[119], 40)
        XCTAssertEqual(s[119 - 5], 1000)
        XCTAssertEqual(s[119 - 4], 750)
        XCTAssertEqual(s.reduce(0, +), 1790)
        // everything ages out after 120 s
        XCTAssertEqual(stats.series("enX", at: t0.addingTimeInterval(200)).reduce(0, +), 0)
        XCTAssertEqual(stats.currentSpeed("enX", at: t0.addingTimeInterval(6)), 20)
        XCTAssertEqual(stats.series("unknown").reduce(0, +), 0)
    }

    @MainActor
    func testSingleInstanceLockAndBattery() throws {
        // Never lock the real app's file: run with MASTERDL_HOME=<temp dir>.
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_HOME"] != nil, "set MASTERDL_HOME to a temp dir")
        let path = Paths.appSupport.appendingPathComponent("engine.lock").path
        let other = open(path, O_RDWR | O_CREAT, 0o644)
        XCTAssertGreaterThanOrEqual(other, 0)
        XCTAssertEqual(flock(other, LOCK_EX | LOCK_NB), 0)
        XCTAssertFalse(EngineExtras.appDidLaunch(), "lock held elsewhere: this launch must refuse")
        flock(other, LOCK_UN)
        close(other)
        XCTAssertTrue(EngineExtras.appDidLaunch(), "free lock: launch proceeds")
        print("ON BATTERY:", EngineExtras.powerOnBattery())
        EngineExtras.tick()   // must not crash with default settings
        XCTAssertEqual(EngineExtras.onBattery, EngineExtras.powerOnBattery())
    }

    // MARK: live (MASTERDL_NET_TEST=1)

    private func sha256(of path: String) throws -> String {
        let h = try FileHandle(forReadingFrom: URL(fileURLWithPath: path))
        defer { try? h.close() }
        var hasher = SHA256()
        while let d = try h.read(upToCount: 4 << 20), !d.isEmpty { hasher.update(data: d) }
        return hasher.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private func run(_ d: SegmentedDownloader) async -> Result<Void, Error> {
        await withCheckedContinuation { c in
            d.onFinish = { c.resume(returning: $0) }
            d.start()
        }
    }

    /// Two real mirrors of the same GNU tarball: bytes must arrive from both, with matching size and sha256.
    func testLiveMirrorDownload() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_NET_TEST"] != nil)
        _ = NetworkMonitor.shared
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let a = URL(string: "https://ftp.gnu.org/gnu/bash/bash-5.2.tar.gz")!
        let b = URL(string: "https://mirrors.kernel.org/gnu/bash/bash-5.2.tar.gz")!
        let bad = URL(string: "https://mirrors.kernel.org/gnu/bash/no-such-file-\(UUID().uuidString).tar.gz")!
        let p = try await Probe.run(a)
        let usable = await EngineMirrors.usable(candidates: [b.absoluteString, bad.absoluteString, a.absoluteString], primary: p, headers: [:], proxy: nil)
        XCTAssertEqual(usable.map(\.host), ["mirrors.kernel.org"], "the 404 mirror and the duplicate of the primary are dropped")

        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-mirror-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("bash.tar.gz").path
        let d = SegmentedDownloader(url: p.finalURL, headers: ["User-Agent": p.userAgent], finalPath: path, total: p.size,
                                    resumable: p.resumable, segments: nil, speedLimit: nil, mirrors: usable)
        if case .failure(let e) = await run(d) { return XCTFail("download failed: \(e)") }
        let per = d.bytesBySource()
        print("MIRROR BYTES:", per.map { "\($0.url.host ?? "?"): \($0.bytes)" })
        XCTAssertEqual(per.count, 2)
        XCTAssertTrue(per.allSatisfy { $0.bytes > 0 }, "both mirrors should have served bytes")
        XCTAssertGreaterThanOrEqual(per.reduce(0) { $0 + $1.bytes }, p.size ?? .max, "hedged ranges may be fetched twice")
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64, p.size)
        XCTAssertEqual(try sha256(of: path), "a139c166df7ff4471c5e0733051642ee5556c1cc8a4a78f145583c5c81ab32fb")
    }

    /// A mirror that dies mid-way: its ranges are picked up by the other source.
    func testLiveDeadMirrorFallsBack() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_NET_TEST"] != nil)
        _ = NetworkMonitor.shared
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let a = URL(string: "https://ftp.gnu.org/gnu/bash/bash-5.2.tar.gz")!
        let bad = URL(string: "https://mirrors.kernel.org/gnu/bash/no-such-file-\(UUID().uuidString).tar.gz")!
        let p = try await Probe.run(a)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-mirror-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("bash.tar.gz").path
        // Skip probing on purpose: hand the downloader a mirror that 404s.
        let d = SegmentedDownloader(url: p.finalURL, headers: ["User-Agent": p.userAgent], finalPath: path, total: p.size,
                                    resumable: p.resumable, segments: nil, speedLimit: nil, mirrors: [bad])
        if case .failure(let e) = await run(d) { return XCTFail("download failed: \(e)") }
        let per = d.bytesBySource()
        print("FALLBACK BYTES:", per.map { "\($0.url.host ?? "?"): \($0.bytes) dead=\($0.dead)" })
        XCTAssertEqual(per[1].bytes, 0)
        XCTAssertTrue(per[1].dead)
        XCTAssertEqual(try sha256(of: path), "a139c166df7ff4471c5e0733051642ee5556c1cc8a4a78f145583c5c81ab32fb")
    }

    private static let proxyScript = """
    import socket, struct, sys, threading
    log = open(sys.argv[2], "a", buffering=1)
    def pipe(a, b):
        try:
            while True:
                d = a.recv(65536)
                if not d: break
                b.sendall(d)
        except Exception: pass
        finally:
            for s in (a, b):
                try: s.shutdown(socket.SHUT_RDWR)
                except Exception: pass
    def handle(c):
        try:
            first = c.recv(1, socket.MSG_PEEK)
            if first == b"\\x05":
                c.recv(1); n = c.recv(1)[0]; c.recv(n); c.sendall(b"\\x05\\x00")
                h = c.recv(4)
                if h[3] == 1: host = socket.inet_ntoa(c.recv(4))
                elif h[3] == 3: host = c.recv(c.recv(1)[0]).decode()
                else: host = socket.inet_ntop(socket.AF_INET6, c.recv(16))
                port = struct.unpack(">H", c.recv(2))[0]
                kind = "socks5"
            else:
                buf = b""
                while b"\\r\\n\\r\\n" not in buf: buf += c.recv(4096)
                line = buf.split(b"\\r\\n")[0].decode().split()
                host, port = line[1].rsplit(":", 1); port = int(port)
                kind = "connect"
            up = socket.create_connection((host, port))
            if kind == "socks5": c.sendall(b"\\x05\\x00\\x00\\x01\\x00\\x00\\x00\\x00\\x00\\x00")
            else: c.sendall(b"HTTP/1.1 200 Connection established\\r\\n\\r\\n")
            log.write("%s %s:%d\\n" % (kind, host, port))
            t = threading.Thread(target=pipe, args=(up, c), daemon=True); t.start()
            pipe(c, up)
        except Exception as e:
            log.write("error %r\\n" % (e,))
            c.close()
    srv = socket.socket(); srv.setsockopt(socket.SOL_SOCKET, socket.SO_REUSEADDR, 1)
    srv.bind(("127.0.0.1", int(sys.argv[1]))); srv.listen(64)
    print("ready", flush=True)
    while True:
        conn, _ = srv.accept()
        threading.Thread(target=handle, args=(conn,), daemon=True).start()
    """

    /// Downloads through a throwaway SOCKS5 (and HTTP CONNECT) proxy written in Python and checks it saw the connection.
    func testLiveProxyDownload() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_NET_TEST"] != nil)
        let work = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-proxy-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: work, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: work) }
        let script = work.appendingPathComponent("proxy.py")
        try Self.proxyScript.write(to: script, atomically: true, encoding: .utf8)
        let python = ["/opt/homebrew/bin/python3", "/usr/bin/python3", "/Library/Frameworks/Python.framework/Versions/3.14/bin/python3"].first { FileManager.default.isExecutableFile(atPath: $0) }
        let py = try XCTUnwrap(python)

        for (scheme, port) in [("socks5", 47991 + 10), ("http", 47991 + 11)] {
            let log = work.appendingPathComponent("\(scheme).log")
            FileManager.default.createFile(atPath: log.path, contents: nil)
            let proc = Process()
            proc.executableURL = URL(fileURLWithPath: py)
            proc.arguments = ["-I", script.path, "\(port)", log.path]
            let out = Pipe()
            proc.standardOutput = out
            try proc.run()
            defer { proc.terminate() }
            _ = out.fileHandleForReading.availableData   // waits for "ready"

            let url = URL(string: "https://ftp.gnu.org/gnu/bash/bash-5.2.tar.gz")!
            let proxy = "\(scheme)://127.0.0.1:\(port)"
            let p = try await Probe.run(url, proxy: proxy)
            XCTAssertEqual(p.size, 10_950_833)
            let path = work.appendingPathComponent("bash-\(scheme).tar.gz").path
            let d = SegmentedDownloader(url: p.finalURL, headers: ["User-Agent": p.userAgent], finalPath: path, total: p.size,
                                        resumable: p.resumable, segments: nil, speedLimit: nil, proxy: proxy)
            let nets = Locked<Set<String>>([])
            d.onProgress = { s in nets.mutate { $0.formUnion(s.networks.keys) } }
            if case .failure(let e) = await run(d) { return XCTFail("\(scheme) download failed: \(e)") }
            let seen = try String(contentsOf: log, encoding: .utf8)
            print("PROXY(\(scheme)) saw:", seen.split(separator: "\n").prefix(3), "networks:", nets.get())
            XCTAssertTrue(seen.contains("ftp.gnu.org:443"), "\(scheme) proxy never saw the connection: \(seen)")
            XCTAssertEqual(nets.get(), ["default"], "a proxied download must use a single path")
            XCTAssertEqual(try sha256(of: path), "a139c166df7ff4471c5e0733051642ee5556c1cc8a4a78f145583c5c81ab32fb")
        }
    }
}
