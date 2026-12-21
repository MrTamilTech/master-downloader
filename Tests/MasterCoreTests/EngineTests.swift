import CryptoKit
import Foundation
import XCTest
@testable import MasterCore

final class EngineTests: XCTestCase {
    func testLinkHelpers() {
        XCTAssertEqual(Links.expandPattern("f[01-03].zip"), ["f01.zip", "f02.zip", "f03.zip"])
        XCTAssertEqual(Links.extract(from: "see https://a.com/x.zip and magnet:?xt=urn:btih:abc&dn=Z").count, 2)
        XCTAssertEqual(FileNames.fromContentDisposition("attachment; filename*=UTF-8''na%20me.pdf"), "na me.pdf")
        XCTAssertTrue(Links.looksLikeMediaPage("https://in.pinterest.com/pin/123/"))
        XCTAssertTrue(Links.isDownloadable("https://youtu.be/abc"))
        XCTAssertFalse(Links.isDownloadable("https://example.com/about"))
    }

    func testNetworksVisible() async throws {
        _ = NetworkMonitor.shared
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let nets = NetworkMonitor.shared.interfaces()
        print("NETWORKS:", nets.map { "\($0.name)=\($0.displayName)/\($0.type) \($0.addresses)" })
        XCTAssertFalse(nets.isEmpty)
    }

    /// Real download over every network (set MASTERDL_NET_TEST=1 to run).
    func testMultiNetworkDownload() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_NET_TEST"] == "1")
        _ = NetworkMonitor.shared
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let url = URL(string: ProcessInfo.processInfo.environment["MASTERDL_TEST_URL"] ?? "https://ash-speed.hetzner.com/100MB.bin")!
        let p = try await Probe.run(url)
        print("PROBE", p.finalURL, p.size ?? -1, p.resumable)
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-test-\(UUID().uuidString)")
        let path = dir.appendingPathComponent("file.bin").path
        let d = SegmentedDownloader(url: p.finalURL, headers: ["User-Agent": p.userAgent], finalPath: path, total: p.size, resumable: p.resumable, segments: nil, speedLimit: nil)
        let last = Locked<FileProgress?>(nil)
        d.onProgress = { snap in
            last.set(snap)
            print(String(format: "%.1f%%  %@  conns=%d  ", Double(snap.downloaded) / Double(max(snap.total ?? 1, 1)) * 100, Format.speed(snap.speed), snap.connections),
                  snap.networks.map { "\($0.key): \(Format.bytes($0.value.bytes)) @ \(Format.speed($0.value.speed))" }.sorted())
        }
        let started = Date()
        let result: Result<Void, Error> = await withCheckedContinuation { c in
            d.onFinish = { c.resume(returning: $0) }
            d.start()
        }
        if case .failure(let e) = result { XCTFail("download failed: \(e)") }
        let size = try FileManager.default.attributesOfItem(atPath: path)[.size] as? Int64
        XCTAssertEqual(size, p.size)
        print("DONE in", Date().timeIntervalSince(started), "s; networks:", last.get()?.networks.mapValues { Format.bytes($0.bytes) } ?? [:])
        try? FileManager.default.removeItem(at: dir)
    }
}

final class VideoTests: XCTestCase {
    /// MASTERDL_VIDEO_TEST=1: probe YouTube and download a 5-second precise clip.
    func testYouTubeProbeAndClip() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_VIDEO_TEST"] == "1")
        let url = ProcessInfo.processInfo.environment["MASTERDL_VIDEO_URL"] ?? "https://www.youtube.com/watch?v=jNQXAC9IVRw"
        let info = try await LinkResolver.resolve(url)
        print("INFO", info.kind, info.title ?? "-", info.duration ?? -1, info.qualities, info.previewURL != nil)
        XCTAssertEqual(info.kind, .media)
        var o = VideoOptions()
        o.quality = "720"
        o.clipStart = 3
        o.clipEnd = 8
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-clip-\(UUID().uuidString)").path
        let (_, task) = try VideoEngine.shared.download(url: url, options: o, folder: dir, filename: nil,
            progress: { p in print("PROGRESS", p.phase, p.fraction ?? -1) }, log: { l in print("LOG", l) })
        let path = try await task.value
        print("OUTPUT", path)
        XCTAssertTrue(FileManager.default.fileExists(atPath: path))
        if let ffprobe = Tools.ffprobe {
            let d = Shell.run(ffprobe, ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]).out
            print("CLIP DURATION", d)
            XCTAssertEqual(Double(d.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0, 5, accuracy: 0.6)
        }
    }
}

final class TorrentTests: XCTestCase {
    /// MASTERDL_TORRENT_TEST=1: magnet → metadata → bytes flowing.
    func testMagnetDownloads() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["MASTERDL_TORRENT_TEST"] == "1")
        _ = NetworkMonitor.shared
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let magnet = "magnet:?xt=urn:btih:08ada5a7a6183aae1e09d831df6748d566095a10&dn=Sintel&tr=udp%3A%2F%2Fexplodie.org%3A6969&tr=udp%3A%2F%2Ftracker.opentrackr.org%3A1337&tr=wss%3A%2F%2Ftracker.webtorrent.dev&ws=https%3A%2F%2Fwebtorrent.io%2Ftorrents%2F"
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("masterdl-torrent-\(UUID().uuidString)").path
        let hash = try TorrentEngine.shared.add(.init(magnet: magnet, savePath: dir))
        print("HASH", hash)
        var best: TorrentStatus?
        for i in 0..<90 {
            try await Task.sleep(nanoseconds: 1_000_000_000)
            for e in TorrentEngine.shared.events() { print("EVENT", e.type, e.message) }
            guard let st = TorrentEngine.shared.statuses().first(where: { $0.info_hash == hash }) else { continue }
            best = st
            if i % 5 == 0 { print("STATUS", st.state, st.num_peers, String(format: "%.1f%%", st.progress * 100), Format.speed(st.download_rate)) }
            if st.has_metadata && st.total_wanted_done > 5_000_000 { break }
        }
        let files = TorrentEngine.shared.files(hash)
        print("FILES", files.map { "\($0.path) \(Format.bytes($0.size))" })
        let peers = TorrentEngine.shared.peers(hash)
        print("PEER LOCAL IPS", Set(peers.map(\.local_ip)))
        XCTAssertTrue(best?.has_metadata ?? false)
        XCTAssertGreaterThan(best?.total_wanted_done ?? 0, 0)
        TorrentEngine.shared.remove(hash, deleteFiles: true)
    }
}
