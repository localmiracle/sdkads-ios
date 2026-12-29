import XCTest
@testable import SDKAdsCore

final class MRAIDVideoPolicyTests: XCTestCase {
    private let host = "sdkads.online"
    private let root = "https://sdkads.online/api/v1/playable/games/plg_0123456789abcdef0123456789abcdef01234567/"

    private func asset(_ path: String, gameURL: String, allowedHost: String) -> URL? {
        MRAIDVideoPolicy(gameURL: gameURL, allowedHost: allowedHost)?.asset(path)
    }

    func testOneRecentTouchPerAttempt() throws {
        var access = try XCTUnwrap(MRAIDVideoPolicy(gameURL: root + "index.html", allowedHost: host))
        let file = root + "intro.mp4"
        XCTAssertNil(access.take(file, now: 100))
        access.touch(100)
        XCTAssertNotNil(access.take(file, now: 2100))
        XCTAssertNil(access.take(file, now: 2100))
        access.touch(100)
        XCTAssertNil(access.take(file, now: 2101))
        access.touch(100)
        XCTAssertNil(access.take(file, now: 99))
        access.touch(100)
        access.touch(nil)
        XCTAssertNil(access.take(file, now: 101))
        access.touch(100)
        XCTAssertNil(access.take("invalid", now: 101))
        XCTAssertNil(access.take(file, now: 102))
    }

    func testOnlyMP4UnderTheSignedArchive() {
        for path in ["intro.mp4", "audio-visual/_01/file.v2.MP4"] {
            XCTAssertEqual(
                asset(root + path, gameURL: root + "index.html", allowedHost: host)?.absoluteString,
                root + path
            )
        }
        let rejected = [
            "video.mp4?src=x", "video.mp4#", "video.mp4#part", "a.mp4?x.mp4", "a.mp4#x.mp4", "file.webm",
            "x/../video.mp4", "x/./video.mp4", "/video.mp4", "a//b.mp4", ".hidden/x.mp4", "...mp4", "a..b.mp4",
            "a%2fb.mp4", "%2e%2e/video.mp4", "a\\b.mp4", "ad.mp4\n", "a b.mp4", "abc@xyz.mp4",
            "фильм.mp4", "x.mp4%00.mp4", "a/https://example.com/v.mp4", String(repeating: "a", count: 197) + ".mp4"
        ]
        for path in rejected {
            XCTAssertNil(asset(root + path, gameURL: root + "index.html", allowedHost: host), path)
        }
    }

    func testOriginFolderAndEntryMustMatch() {
        for altered in [
            "http://sdkads.online/api/v1/playable/games/plg_1/",
            "https://other.invalid/api/v1/playable/games/plg_1/",
            "https://sdkads.online:8443/api/v1/playable/games/plg_1/",
            "https://user:pass@sdkads.online/api/v1/playable/games/plg_1/",
            "https://sdkads.online/api/v1/playable/games/../", root + "folder/",
            "https://sdkads.online/other/", "https://sdkads.online/api/v1/playable/games//",
        ] {
            XCTAssertNil(asset(altered + "v.mp4", gameURL: altered + "index.html", allowedHost: host))
        }
        for item in ["https://sdkads.online/api/v1/playable/games/plg_2/v.mp4", "https://other.invalid/v.mp4", "file:///v.mp4"] {
            XCTAssertNil(asset(item, gameURL: root + "index.html", allowedHost: host))
        }
        for entry in ["", "other.html", "index.html?query", "index.html#hash"] {
            XCTAssertNil(asset(root + "a.mp4", gameURL: root + entry, allowedHost: host))
        }
    }
}
