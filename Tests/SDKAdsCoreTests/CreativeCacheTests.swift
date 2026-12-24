import XCTest
@testable import SDKAdsCore

final class CreativeCacheTests: XCTestCase {
    private let mb: Int64 = 1024 * 1024

    func testFileNameIsSha256OfTheExactUrlString() {
        let name = CreativeCachePolicy.fileName(for: "https://cdn.example.com/a.png")
        XCTAssertEqual(name.count, 64)
        XCTAssertTrue(CreativeCachePolicy.isFileName(name))
        XCTAssertEqual(CreativeCachePolicy.fileName(for: "abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
        XCTAssertEqual(CreativeCachePolicy.fileName(for: ""), "e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855")
        // The string as the server sent it, not as URL(string:) would spell it again.
        XCTAssertNotEqual(CreativeCachePolicy.fileName(for: "https://cdn.example.com/a b.png"), CreativeCachePolicy.fileName(for: "https://cdn.example.com/a%20b.png"))
        XCTAssertFalse(CreativeCachePolicy.isFileName("../" + String(name.dropFirst(3))))
        XCTAssertFalse(CreativeCachePolicy.isFileName(name.uppercased()))
        XCTAssertFalse(CreativeCachePolicy.isFileName(String(name.dropLast())))
    }

    func testOnlyHttpsWithAHostAndNoUserInfoIsDownloaded() {
        XCTAssertTrue(CreativeCachePolicy.downloadable(URL(string: "https://cdn.example.com/a.mp4")!))
        XCTAssertFalse(CreativeCachePolicy.downloadable(URL(string: "http://cdn.example.com/a.mp4")!))
        XCTAssertFalse(CreativeCachePolicy.downloadable(URL(string: "https://u:p@cdn.example.com/a.mp4")!))
        XCTAssertFalse(CreativeCachePolicy.downloadable(URL(string: "https:///a.mp4")!))
    }

    func testOnlyImagesAndVideosAreKept() {
        XCTAssertEqual(CreativeCachePolicy.acceptedMimeType("image/PNG"), "image/png")
        XCTAssertEqual(CreativeCachePolicy.acceptedMimeType("video/mp4; codecs=avc1"), "video/mp4")
        XCTAssertNil(CreativeCachePolicy.acceptedMimeType("text/html"))
        XCTAssertNil(CreativeCachePolicy.acceptedMimeType("image/"))
        XCTAssertNil(CreativeCachePolicy.acceptedMimeType(nil))
    }

    func testFilesExpireAfterSevenDays() {
        let now = Date()
        XCTAssertFalse(CreativeCachePolicy.isExpired(downloadedAt: now.addingTimeInterval(-6 * 86_400), now: now))
        XCTAssertTrue(CreativeCachePolicy.isExpired(downloadedAt: now.addingTimeInterval(-7 * 86_400), now: now))
        XCTAssertTrue(CreativeCachePolicy.isExpired(downloadedAt: nil, now: now))
        XCTAssertTrue(CreativeCachePolicy.isExpired(downloadedAt: now.addingTimeInterval(3600), now: now))
        XCTAssertFalse(CreativeCachePolicy.isExpired(downloadedAt: now.addingTimeInterval(30), now: now))
    }

    func testSniffedTypeMustFitTheCreative() {
        func bytes(_ values: [UInt8]) -> Data { Data(values) }
        func ascii(_ text: String) -> Data { Data(text.utf8) }
        XCTAssertEqual(CreativeMime.sniff(bytes([0xFF, 0xD8, 0xFF, 0xE0])), "image/jpeg")
        XCTAssertEqual(CreativeMime.sniff(bytes([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A, 0])), "image/png")
        XCTAssertEqual(CreativeMime.sniff(ascii("GIF89a....")), "image/gif")
        XCTAssertEqual(CreativeMime.sniff(ascii("RIFF\u{0}\u{0}\u{0}\u{0}WEBPVP8 ")), "image/webp")
        XCTAssertEqual(CreativeMime.sniff(bytes([0x1A, 0x45, 0xDF, 0xA3, 0x01])), "video/webm")
        XCTAssertEqual(CreativeMime.sniff(ascii("\u{0}\u{0}\u{0}\u{18}ftypisom")), "video/mp4")
        XCTAssertEqual(CreativeMime.sniff(ascii("\u{0}\u{0}\u{0}\u{14}ftypqt  ")), "video/quicktime")
        XCTAssertEqual(CreativeMime.sniff(ascii("\u{0}\u{0}\u{0}\u{1c}ftypavif")), "image/avif")
        XCTAssertNil(CreativeMime.sniff(ascii("<!doctype html>")))
        XCTAssertNil(CreativeMime.sniff(ascii("<svg xmlns=")))
        XCTAssertNil(CreativeMime.sniff(bytes([0xFF, 0xD8])))
        XCTAssertTrue(CreativeCachePolicy.matchesType("video", sniffedMime: "video/mp4"))
        XCTAssertFalse(CreativeCachePolicy.matchesType("video", sniffedMime: "image/png"))
        XCTAssertTrue(CreativeCachePolicy.matchesType("gif", sniffedMime: "image/gif"))
        XCTAssertFalse(CreativeCachePolicy.matchesType("image", sniffedMime: "video/mp4"))
        XCTAssertFalse(CreativeCachePolicy.matchesType("image", sniffedMime: nil))
    }

    func testSizeCapPerFile() {
        XCTAssertTrue(CreativeCachePolicy.mayStart(expectedBytes: nil))
        XCTAssertTrue(CreativeCachePolicy.mayStart(expectedBytes: -1))
        XCTAssertTrue(CreativeCachePolicy.mayStart(expectedBytes: 20 * mb))
        XCTAssertFalse(CreativeCachePolicy.mayStart(expectedBytes: 20 * mb + 1))
    }

    func testVideoOnlyOnUnmeteredNetwork() {
        XCTAssertTrue(CreativeCachePolicy.mayDownload(creativeType: "video", unmeteredNetwork: true))
        XCTAssertFalse(CreativeCachePolicy.mayDownload(creativeType: "video", unmeteredNetwork: false))
        XCTAssertTrue(CreativeCachePolicy.mayDownload(creativeType: "image", unmeteredNetwork: false))
        XCTAssertTrue(CreativeCachePolicy.mayDownload(creativeType: "gif", unmeteredNetwork: false))
    }

    func testLeastRecentlyUsedGoFirstPastTheLimit() {
        let now = Date()
        let entries = [
            CachedCreative(name: "new", bytes: 20 * mb, lastUsed: now),
            CachedCreative(name: "old", bytes: 15 * mb, lastUsed: now.addingTimeInterval(-100)),
            CachedCreative(name: "mid", bytes: 10 * mb, lastUsed: now.addingTimeInterval(-50)),
        ]
        XCTAssertEqual(CreativeCachePolicy.evictions(entries: entries, incomingBytes: 5 * mb), [])
        XCTAssertEqual(CreativeCachePolicy.evictions(entries: entries, incomingBytes: 6 * mb), ["old"])
        XCTAssertEqual(CreativeCachePolicy.evictions(entries: entries, incomingBytes: 20 * mb), ["old"])
        let small = [
            CachedCreative(name: "a", bytes: 10 * mb, lastUsed: now.addingTimeInterval(-30)),
            CachedCreative(name: "b", bytes: 15 * mb, lastUsed: now.addingTimeInterval(-20)),
            CachedCreative(name: "c", bytes: 20 * mb, lastUsed: now.addingTimeInterval(-10)),
        ]
        XCTAssertEqual(CreativeCachePolicy.evictions(entries: small, incomingBytes: 20 * mb), ["a", "b"])
        // Writing a file again does not count its old copy.
        XCTAssertEqual(CreativeCachePolicy.evictions(entries: entries, incomingBytes: 20 * mb, replacing: "new"), [])
    }

    func testRangeRequests() {
        XCTAssertEqual(ByteRangeRequest.parse(nil, size: 100), .whole)
        XCTAssertEqual(ByteRangeRequest.parse("bytes=0-1", size: 100), .partial(start: 0, end: 1))
        XCTAssertEqual(ByteRangeRequest.parse("bytes=10-", size: 100), .partial(start: 10, end: 99))
        XCTAssertEqual(ByteRangeRequest.parse("bytes=90-500", size: 100), .partial(start: 90, end: 99))
        XCTAssertEqual(ByteRangeRequest.parse("bytes=-30", size: 100), .partial(start: 70, end: 99))
        XCTAssertEqual(ByteRangeRequest.parse("bytes=-300", size: 100), .partial(start: 0, end: 99))
        XCTAssertEqual(ByteRangeRequest.parse("bytes=0-1, 5-9", size: 100), .partial(start: 0, end: 1))
        XCTAssertEqual(ByteRangeRequest.parse("bytes=100-", size: 100), .unsatisfiable)
        XCTAssertEqual(ByteRangeRequest.parse("bytes=-0", size: 100), .unsatisfiable)
        XCTAssertEqual(ByteRangeRequest.parse("bytes=5-1", size: 100), .whole)
        XCTAssertEqual(ByteRangeRequest.parse("items=0-1", size: 100), .whole)
    }
}

final class TriggerEveryNTests: XCTestCase {
    func testHeader() {
        XCTAssertEqual(TriggerEveryN.parse("3"), 3)
        XCTAssertEqual(TriggerEveryN.parse(" 2 "), 2)
        XCTAssertNil(TriggerEveryN.parse("1"))
        XCTAssertNil(TriggerEveryN.parse("1001"))
        XCTAssertNil(TriggerEveryN.parse("x"))
        XCTAssertNil(TriggerEveryN.parse(nil))
    }

    func testOfflineOnlyTheNthTriggerSinceARecentShowGoesToTheNetwork() {
        let now = Date()
        let recent = now.addingTimeInterval(-3600)
        func allows(_ calls: Int, _ n: Int?, _ last: Date? = recent) -> Bool {
            TriggerEveryN.offlineAllows(triggersSinceShow: calls, everyN: n, lastShowAt: last, now: now)
        }
        XCTAssertTrue(allows(0, nil))
        XCTAssertFalse(allows(0, 3))
        XCTAssertFalse(allows(1, 3))
        XCTAssertTrue(allows(2, 3))
        XCTAssertTrue(allows(7, 3))
        XCTAssertFalse(allows(-4, 2))
        // As on the server: the rule needs a show in the last 24 h.
        XCTAssertTrue(allows(0, 3, nil))
        XCTAssertTrue(allows(0, 3, now.addingTimeInterval(-86_400)))
        XCTAssertFalse(allows(0, 3, now.addingTimeInterval(-86_399)))
    }
}
