import Foundation
import XCTest
@testable import MasterCore

final class RemoteTests: XCTestCase {
    func testPrivateAddresses() {
        for ip in [[10, 0, 0, 5], [172, 16, 0, 1], [172, 31, 255, 1], [192, 168, 1, 20], [169, 254, 3, 3], [127, 0, 0, 1]] as [[UInt8]] {
            XCTAssertTrue(RemoteServer.isPrivate(ip), "\(ip)")
        }
        for ip in [[8, 8, 8, 8], [172, 32, 0, 1], [172, 15, 0, 1], [192, 169, 1, 1], [100, 64, 0, 1], [1, 1, 1, 1]] as [[UInt8]] {
            XCTAssertFalse(RemoteServer.isPrivate(ip), "\(ip)")
        }
        let mapped: [UInt8] = [0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xff, 0xff, 192, 168, 0, 9]
        XCTAssertTrue(RemoteServer.isPrivate(mapped))
        var publicMapped = mapped; publicMapped[12] = 8
        XCTAssertFalse(RemoteServer.isPrivate(publicMapped))
        XCTAssertTrue(RemoteServer.isPrivate([0xfe, 0x80] + [UInt8](repeating: 0, count: 13) + [1]))
        XCTAssertTrue(RemoteServer.isPrivate([0xfd] + [UInt8](repeating: 1, count: 15)))
        XCTAssertFalse(RemoteServer.isPrivate([0x20, 0x01] + [UInt8](repeating: 0, count: 14)))
    }

    func testToken() {
        let a = RemoteServer.generateToken(), b = RemoteServer.generateToken()
        XCTAssertEqual(a.count, 24)
        XCTAssertNotEqual(a, b)
        XCTAssertNil(a.rangeOfCharacter(from: CharacterSet(charactersIn: "-_ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789").inverted))
        XCTAssertTrue(RemoteServer.same(a, a))
        XCTAssertFalse(RemoteServer.same(a, b))
        XCTAssertFalse(RemoteServer.same(a, String(a.dropLast())))
    }

    func testCookieAndSanitize() throws {
        XCTAssertEqual(RemoteServer.cookie(["cookie": "a=1; mdl_remote=abc; b=2"], "mdl_remote"), "abc")
        XCTAssertNil(RemoteServer.cookie([:], "mdl_remote"))
        let body = Data(#"{"url":"https://x.test/a.zip","folder":"/etc","headers":{"A":"b"},"quality":"720"}"#.utf8)
        let j = try XCTUnwrap(JSONSerialization.jsonObject(with: RemoteServer.sanitizeAdd(body)) as? [String: Any])
        XCTAssertEqual(j["url"] as? String, "https://x.test/a.zip")
        XCTAssertEqual(j["quality"] as? String, "720")
        XCTAssertNil(j["folder"]); XCTAssertNil(j["headers"])
        XCTAssertTrue(RemoteServer.proxyAllowed("GET", ["jobs"]))
        XCTAssertTrue(RemoteServer.proxyAllowed("GET", ["jobs", "1"]))
        XCTAssertTrue(RemoteServer.proxyAllowed("POST", ["add"]))
        XCTAssertTrue(RemoteServer.proxyAllowed("POST", ["jobs", "1", "retry"]))
        XCTAssertTrue(RemoteServer.proxyAllowed("DELETE", ["jobs", "1"]))
        XCTAssertFalse(RemoteServer.proxyAllowed("GET", ["open"]))
        XCTAssertFalse(RemoteServer.proxyAllowed("POST", ["jobs", "1", "split_chapters"]))
        XCTAssertFalse(RemoteServer.proxyAllowed("POST", ["jobs", "1", "transcribe"]))
        XCTAssertFalse(RemoteServer.proxyAllowed("POST", ["transcribe"]))
        XCTAssertFalse(RemoteServer.proxyAllowed("DELETE", ["jobs"]))
        var q = ["delete_files": "1", "x": "y"]
        let stripped = RemoteServer.stripDeleteFlag(query: &q, body: Data(#"{"delete_files":true,"a":1}"#.utf8))
        XCTAssertEqual(q, ["x": "y"])
        let sj = try XCTUnwrap(JSONSerialization.jsonObject(with: stripped) as? [String: Any])
        XCTAssertNil(sj["delete_files"]); XCTAssertEqual(sj["a"] as? Int, 1)
    }

    func testRequestParsingKeepsTokenQuery() throws {
        let raw = Data("GET /?t=abc HTTP/1.1\r\nHost: x\r\n\r\n".utf8)
        let r = try XCTUnwrap(APIServer.Request.parse(raw))
        XCTAssertEqual(r.path, "/")
        XCTAssertEqual(r.query["t"], "abc")
    }

    func testPageIsEmbedded() {
        XCTAssertTrue(RemotePage.html.contains("/api"))
        XCTAssertTrue(RemotePage.html.contains("Add link"))
    }
}
