import Foundation
import XCTest
@testable import MasterCore

final class ReviewFixTests: XCTestCase {
    // 1. Metalink path traversal
    func testMetalinkNameCannotEscape() throws {
        let xml = #"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name="../../Library/LaunchAgents/x.plist"><url>https://e.com/a</url></file></metalink>"#
        let f = try XCTUnwrap(Metalink.parse(Data(xml.utf8)))
        XCTAssertEqual(f.name, "x.plist")
        let dots = #"<metalink xmlns="urn:ietf:params:xml:ns:metalink"><file name=".."><url>https://e.com/a</url></file></metalink>"#
        XCTAssertEqual(try XCTUnwrap(Metalink.parse(Data(dots.utf8))).name, "download")
    }

    func testContainedPath() {
        XCTAssertNotNil(FileNames.contained(folder: "/tmp/dl", name: "a.zip"))
        XCTAssertNil(FileNames.contained(folder: "/tmp/dl", name: "../x.plist"))
        XCTAssertNil(FileNames.contained(folder: "/tmp/dl", name: "../../Library/x"))
        XCTAssertNil(FileNames.contained(folder: "/tmp/dl", name: ".."))
        // An existing folder spelled with /private (macOS drops that prefix only for paths that exist).
        let real = "/private/tmp/masterdl-\(UUID().uuidString)"
        try? FileManager.default.createDirectory(atPath: real, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: real) }
        XCTAssertNotNil(FileNames.contained(folder: real, name: "a.zip"))
        XCTAssertNil(FileNames.contained(folder: real, name: "../x.plist"))
    }

    // 4. token for path-taking routes
    func testPathRoutesNeedToken() {
        XCTAssertTrue(APIServer.requiresToken("POST", "/transcribe"))
        XCTAssertTrue(APIServer.requiresToken("POST", "/torrent/stream"))
        XCTAssertFalse(APIServer.requiresToken("POST", "/add"))
        XCTAssertFalse(APIServer.requiresToken("GET", "/jobs"))
    }

    // 6. rule lookup by id, falling back to name
    @MainActor func testRuleLookup() {
        var a = DownloadRule(); a.name = "Same"; a.id = "id-a"
        var b = DownloadRule(); b.name = "Same"; b.id = "id-b"
        var j = Job(url: "https://e.com/x", kind: .file, title: "x", folder: "/tmp")
        j.ruleApplied = "id-b"
        XCTAssertEqual(Automation.rule(for: j, in: [a, b])?.id, "id-b")
        j.ruleApplied = "Same"   // old saved value: the name
        XCTAssertEqual(Automation.rule(for: j, in: [a, b])?.id, "id-a")
        j.ruleApplied = nil
        XCTAssertNil(Automation.rule(for: j, in: [a, b]))
    }

    // 7. side files follow a rename
    @MainActor func testSideFilesFollowRename() throws {
        let dir = NSTemporaryDirectory() + "rf-" + UUID().uuidString
        try FileManager.default.createDirectory(atPath: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(atPath: dir) }
        let old = dir + "/clip.mp4", new = dir + "/Better.mp4"
        for n in ["clip.mp4", "clip.en.srt", "clip.srt"] { FileManager.default.createFile(atPath: dir + "/" + n, contents: Data("x".utf8)) }
        var j = Job(url: "https://e.com/x", kind: .video, title: "x", folder: dir)
        j.subtitlePaths = [dir + "/clip.en.srt"]; j.transcriptPath = dir + "/clip.srt"
        let r = Automation.moveSideFiles(of: j, from: old, to: new)
        XCTAssertEqual(r.subs, [dir + "/Better.en.srt"])
        XCTAssertEqual(r.transcript, dir + "/Better.srt")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir + "/Better.en.srt"))
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir + "/clip.srt"))
    }

    // 13. settings survive a missing field in a nested rule / nested dictionaries merge
    func testSettingsKeepOthersWhenRuleFieldMissing() throws {
        var s = AppSettings()
        s.downloadFolder = "/tmp/custom-folder"
        var r = DownloadRule(); r.name = "R"; r.hostContains = "x.com"
        s.rules = [r]
        let data = try JSONEncoder().encode(s)
        var obj = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        var rules = try XCTUnwrap(obj["rules"] as? [[String: Any]])
        rules[0].removeValue(forKey: "renameTemplate")
        rules[0].removeValue(forKey: "after")
        obj["rules"] = rules
        let broken = try JSONSerialization.data(withJSONObject: obj)
        let back = try XCTUnwrap(JSONMerge.decode(AppSettings.self, from: broken, defaults: AppSettings()))
        XCTAssertEqual(back.downloadFolder, "/tmp/custom-folder")
        XCTAssertEqual(back.rules.count, 1)
        XCTAssertEqual(back.rules[0].hostContains, "x.com")
        XCTAssertEqual(back.rules[0].renameTemplate, "")
        XCTAssertTrue(back.rules[0].after.isEmpty)
    }

    func testNestedMerge() {
        let m = JSONMerge.merge(["a": ["x": 1, "y": 2], "b": 1], ["a": ["x": 9]])
        let a = m["a"] as? [String: Int]
        XCTAssertEqual(a?["x"], 9); XCTAssertEqual(a?["y"], 2); XCTAssertEqual(m["b"] as? Int, 1)
    }

    func testFeedAndTorznabTolerant() throws {
        let f = try JSONDecoder().decode(Feed.self, from: Data(#"{"url":"https://e.com/rss","name":"N"}"#.utf8))
        XCTAssertEqual(f.name, "N"); XCTAssertEqual(f.intervalMinutes, 60); XCTAssertTrue(f.enabled)
        let t = try JSONDecoder().decode(TorznabSource.self, from: Data(#"{"name":"T"}"#.utf8))
        XCTAssertEqual(t.name, "T"); XCTAssertEqual(t.url, "")
    }

    func testVersion2SettingsKeepTheirValues() throws {
        let old = #"{"notchEnabled":false,"notchShowProgress":false,"notchLinkCardSeconds":15,"notchSize":"medium","accent":"violet","duplicateAction":"ask","maxConcurrent":7,"hotkeys":{"toggleNotch":"","pasteLink":"cmd+opt+D"}}"#
        let s = try XCTUnwrap(AppSettings.read(Data(old.utf8)))
        XCTAssertFalse(s.linkCardEnabled)
        XCTAssertFalse(s.menuBarShowsProgress)
        XCTAssertEqual(s.linkCardSeconds, 15)
        XCTAssertEqual(s.panelSize, "medium")
        XCTAssertEqual(s.accent, "yellow")
        XCTAssertEqual(s.duplicateAction, "rename")
        XCTAssertEqual(s.hotkeys, ["togglePanel": "", "pasteLink": "cmd+opt+D"])
        // Names written by version 3 win over old ones.
        let both = try XCTUnwrap(AppSettings.read(Data(#"{"notchEnabled":false,"linkCardEnabled":true}"#.utf8)))
        XCTAssertTrue(both.linkCardEnabled)
    }
}
