import Foundation
import XCTest
@testable import MasterCore

/// Unit tests run always. Live tests need MASTERDL_VIDEO_TEST=1 (network, yt-dlp, ffmpeg) and should be
/// run with MASTERDL_HOME pointing at a temp folder.
final class VideoFeatureTests: XCTestCase {
    static let bunny = "https://www.youtube.com/watch?v=aqz-KE-bpKQ"
    static let zoo = "https://www.youtube.com/watch?v=jNQXAC9IVRw"

    private func args(_ o: VideoOptions, proxy: String? = nil) -> [String] {
        VideoEngine.shared.arguments(url: "https://example.com/v", options: o, folder: "/tmp/x", filename: nil, proxy: proxy)
    }

    private func values(_ a: [String], after flag: String) -> [String] {
        a.indices.filter { a[$0] == flag && $0 + 1 < a.count }.map { a[$0 + 1] }
    }

    // MARK: unit

    func testSeveralClipsOnePass() {
        var o = VideoOptions()
        o.clips = [ClipRange(start: 10, end: 14, label: "a"), ClipRange(start: 30, end: 33.5), ClipRange(start: 60, end: nil)]
        let a = args(o)
        XCTAssertEqual(values(a, after: "--download-sections"), ["*10.000-14.000", "*30.000-33.500", "*60.000-inf"])
        XCTAssertTrue(a.contains("--force-keyframes-at-cuts"))
        let template = values(a, after: "-o").first ?? ""
        XCTAssertTrue(template.contains("%(section_start)s-%(section_end)s"), template)
        XCTAssertTrue(o.isClip)
        XCTAssertEqual(o.allClips.count, 3)
    }

    func testFastCutOmitsKeyframeFlag() {
        var o = VideoOptions()
        o.preciseCut = false
        o.clips = [ClipRange(start: 1, end: 5)]
        XCTAssertFalse(args(o).contains("--force-keyframes-at-cuts"))
    }

    func testLegacySingleClipUnchanged() {
        var o = VideoOptions()
        o.clipStart = 80
        o.clipEnd = 125
        let a = args(o)
        XCTAssertEqual(values(a, after: "--download-sections"), ["*80.000-125.000"])
        XCTAssertTrue((values(a, after: "-o").first ?? "").contains("(clip 01m20s-02m05s)"))
    }

    func testTranslatedSubtitleArgs() {
        var o = VideoOptions()
        o.translateSubtitlesTo = "ta"
        o.captionSource = "en"
        var a = args(o)
        XCTAssertEqual(values(a, after: "--sub-langs"), ["ta-en"])
        XCTAssertTrue(a.contains("--write-auto-subs"))
        XCTAssertEqual(values(a, after: "--convert-subs"), ["srt"])
        XCTAssertFalse(a.contains("--embed-subs"), "kept as .srt unless Embed subtitles is on")
        o.subtitles = true
        o.subtitleLanguages = "en"
        a = args(o)
        XCTAssertEqual(values(a, after: "--sub-langs"), ["en,ta-en"])
        XCTAssertTrue(a.contains("--embed-subs"))
        o.captionSource = nil
        XCTAssertEqual(values(args(o), after: "--sub-langs"), ["en,ta,ta-.*"])
        o.captionSource = "ta"
        XCTAssertEqual(values(args(o), after: "--sub-langs"), ["en,ta,ta-orig"])
        o.translateSubtitlesTo = ""
        o.subtitles = false
        XCTAssertFalse(args(o).contains("--write-auto-subs"))
    }

    func testSplitChaptersAndProxy() {
        var o = VideoOptions()
        o.splitChapters = true
        var a = args(o, proxy: "socks5://127.0.0.1:1080")
        XCTAssertTrue(a.contains("--split-chapters"))
        XCTAssertTrue(values(a, after: "-o").contains { $0.hasPrefix("chapter:") })
        XCTAssertEqual(values(a, after: "--proxy"), ["socks5://127.0.0.1:1080"])
        o.clips = [ClipRange(start: 1, end: 2)]
        a = args(o)
        XCTAssertFalse(a.contains("--split-chapters"), "clips are already parts")
    }

    func testLiveRecordingArgs() {
        var o = VideoOptions()
        o.isLive = true
        o.liveMaxSeconds = 90
        var a = args(o)
        XCTAssertEqual(values(a, after: "--downloader"), ["ffmpeg"])
        XCTAssertEqual(values(a, after: "--downloader-args"), ["ffmpeg:-progress pipe:2 -stats_period 2 -t 90"])
        o.liveFromStart = true
        a = args(o)
        XCTAssertTrue(a.contains("--live-from-start"))
        XCTAssertFalse(a.contains("--downloader"))
        XCTAssertEqual(values(a, after: "--download-sections"), ["*0-90.000"])
    }

    func testOldJobsStillDecode() throws {
        // A VideoOptions saved by v1 has none of the v2 keys.
        let old = #"{"quality":"720","container":"mp4","preciseCut":true,"subtitles":false,"subtitleLanguages":"en","embedThumbnail":true,"embedMetadata":true,"embedChapters":true,"sponsorBlock":false,"liveFromStart":false}"#
        let o = try JSONDecoder().decode(VideoOptions.self, from: Data(old.utf8))
        XCTAssertNil(o.clips)
        XCTAssertFalse(o.isClip)
        let round = try JSONDecoder().decode(VideoOptions.self, from: JSONEncoder().encode({ var v = o; v.clips = [ClipRange(start: 1, end: 2, label: "x")]; return v }()))
        XCTAssertEqual(round.clips?.first?.label, "x")
    }

    func testClipNaming() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let f1 = dir.appendingPathComponent("Video (clip 10-14).mp4").path
        let f2 = dir.appendingPathComponent("Video (clip 30-33.5).mp4").path
        for f in [f1, f2] { FileManager.default.createFile(atPath: f, contents: Data("x".utf8)) }
        let out = VideoEngine.nameClips([f1, f2], ranges: [ClipRange(start: 10, end: 14, label: "Intro"), ClipRange(start: 30, end: 33.5)])
        XCTAssertEqual((out[0] as NSString).lastPathComponent, "Video – Intro.mp4")
        XCTAssertEqual((out[1] as NSString).lastPathComponent, "Video (clip 00m30s-00m33s).mp4")
        XCTAssertTrue(out.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    func testWhisperModelLookupUsesSetting() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = dir.appendingPathComponent("ggml-custom.bin").path
        FileManager.default.createFile(atPath: model, contents: Data("x".utf8))
        let before = SettingsStore.shared.current.whisperModel
        SettingsStore.shared.update { $0.whisperModel = model }
        defer { SettingsStore.shared.update { $0.whisperModel = before } }
        XCTAssertEqual(Whisper.findModel(), model)
    }

    func testChapterSplitWithFFmpeg() throws {
        guard let ffmpeg = Tools.ffmpeg else { throw XCTSkip("ffmpeg missing") }
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("vt-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let src = dir.appendingPathComponent("src.mp4").path
        let meta = dir.appendingPathComponent("meta.txt").path
        try ";FFMETADATA1\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=0\nEND=2000\ntitle=One\n[CHAPTER]\nTIMEBASE=1/1000\nSTART=2000\nEND=5000\ntitle=Two\n".write(toFile: meta, atomically: true, encoding: .utf8)
        let r = Shell.run(ffmpeg, ["-y", "-v", "error", "-f", "lavfi", "-i", "testsrc=d=5:s=160x120:r=10", "-f", "lavfi", "-i", "sine=d=5", "-i", meta,
                                   "-map_metadata", "2", "-g", "10", "-shortest", "-c:v", "libx264", "-c:a", "aac", src])
        XCTAssertEqual(r.code, 0, r.err)
        let ch = VideoPost.embeddedChapters(of: src)
        XCTAssertEqual(ch.map(\.title), ["One", "Two"])
        let parts = try VideoPost.split(src, chapters: ch)
        XCTAssertEqual(parts.count, 2)
        XCTAssertTrue(parts.allSatisfy { FileManager.default.fileExists(atPath: $0) })
    }

    // MARK: live (MASTERDL_VIDEO_TEST=1)

    private var live: Bool { ProcessInfo.processInfo.environment["MASTERDL_VIDEO_TEST"] == "1" }

    private func tempDir() -> String {
        let d = FileManager.default.temporaryDirectory.appendingPathComponent("vt-live-\(UUID().uuidString)").path
        try? FileManager.default.createDirectory(atPath: d, withIntermediateDirectories: true)
        return d
    }

    private func duration(_ path: String) -> Double {
        let d = Shell.run(Tools.ffprobe ?? "/opt/homebrew/bin/ffprobe", ["-v", "error", "-show_entries", "format=duration", "-of", "csv=p=0", path]).out
        return Double(d.trimmingCharacters(in: .whitespacesAndNewlines)) ?? -1
    }

    func testLiveTwoClipsInOneJob() async throws {
        try XCTSkipUnless(live)
        var o = VideoOptions()
        o.quality = "360"
        o.clips = [ClipRange(start: 10, end: 14, label: "first"), ClipRange(start: 30, end: 33.5)]
        let dir = tempDir()
        let (run, task) = try VideoEngine.shared.download(url: Self.bunny, options: o, folder: dir, filename: nil,
                                                          progress: { p in print("PROGRESS", p.phase, p.fraction ?? -1) }, log: { _ in })
        _ = try await task.value
        print("CLIP FILES", run.outputPaths)
        XCTAssertEqual(run.outputPaths.count, 2)
        XCTAssertEqual(duration(run.outputPaths[0]), 4.0, accuracy: 0.2)
        XCTAssertEqual(duration(run.outputPaths[1]), 3.5, accuracy: 0.2)
        XCTAssertTrue((run.outputPaths[0] as NSString).lastPathComponent.contains("first"))
    }

    func testLiveTranslatedSubtitles() async throws {
        try XCTSkipUnless(live)
        var o = VideoOptions()
        o.quality = "360"
        o.translateSubtitlesTo = "ta"
        o.captionSource = "en"
        let dir = tempDir()
        let (run, task) = try VideoEngine.shared.download(url: Self.zoo, options: o, folder: dir, filename: nil, progress: { _ in }, log: { print("LOG", $0) })
        let path = try await task.value
        let subs = VideoPost.subtitleFiles(for: path) ?? []
        print("SUBS", subs, run.outputPaths)
        // YouTube often answers translated captions with "429 Too Many Requests"; the video itself must still be there.
        guard let first = subs.first else { throw XCTSkip("the site sent no translated captions this time") }
        let size = (try? FileManager.default.attributesOfItem(atPath: first)[.size] as? Int64) ?? 0
        XCTAssertGreaterThan(size ?? 0, 0)
        print(try String(contentsOfFile: first, encoding: .utf8).prefix(300))
    }

    func testLiveTranscribe10sClip() async throws {
        try XCTSkipUnless(live)
        if Whisper.findModel() == nil {
            print("Downloading base model into", Whisper.modelsFolder.path)
            let p = try await Whisper.downloadBaseModel { f in if Int(f * 100) % 20 == 0 { print("MODEL", Int(f * 100)) } }
            print("MODEL SAVED", p)
        }
        var o = VideoOptions()
        o.quality = "360"
        o.clips = [ClipRange(start: 0, end: 10)]
        let dir = tempDir()
        let (_, task) = try VideoEngine.shared.download(url: Self.zoo, options: o, folder: dir, filename: nil, progress: { _ in }, log: { _ in })
        let path = try await task.value
        let srt = try await Whisper.transcribe(file: path, language: "en") { print("TRANSCRIBE", Int($0 * 100)) }
        let text = try String(contentsOfFile: srt, encoding: .utf8)
        print("SRT:", text)
        XCTAssertFalse(text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        XCTAssertEqual((srt as NSString).deletingPathExtension, (path as NSString).deletingPathExtension)
    }

    func testLiveRecordingStopsCleanly() async throws {
        try XCTSkipUnless(live)
        let url = ProcessInfo.processInfo.environment["MASTERDL_LIVE_URL"] ?? "https://www.youtube.com/watch?v=4xDzrJKXOOY"
        var o = VideoOptions()
        o.quality = "360"
        o.isLive = true
        let dir = tempDir()
        let got = Locked<Double>(0)
        let (run, task) = try VideoEngine.shared.download(url: url, options: o, folder: dir, filename: nil, jobID: "test-live",
                                                          progress: { p in if let r = p.recorded { got.set(r) } }, log: { _ in })
        try await Task.sleep(nanoseconds: 25_000_000_000)
        XCTAssertTrue(VideoEngine.shared.stopRecording(jobID: "test-live"))
        let path = try await task.value
        print("RECORDED", path, duration(path), "progress said", got.get())
        XCTAssertGreaterThan(duration(path), 5)
        XCTAssertGreaterThan(got.get(), 1, "recorded time was reported")
        _ = run
    }
}
