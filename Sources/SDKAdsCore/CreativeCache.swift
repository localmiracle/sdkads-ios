import CryptoKit
import Foundation

/// One file of the creative cache, for the eviction decision.
public struct CachedCreative: Equatable {
    public let name: String
    public let bytes: Int64
    public let lastUsed: Date

    public init(name: String, bytes: Int64, lastUsed: Date) {
        self.name = name
        self.bytes = bytes
        self.lastUsed = lastUsed
    }
}

/// Rules of the on-device cache of SDK Ads creative files (ТЗ 10.2): which files may be
/// downloaded and kept, and which ones go when the cache is full.
public enum CreativeCachePolicy {
    public static let maxTotalBytes: Int64 = 50 * 1024 * 1024
    public static let maxFileBytes: Int64 = 20 * 1024 * 1024
    /// A creative older than this is downloaded again: the campaign may have replaced the file.
    public static let maxAge: TimeInterval = 7 * 86_400

    /// The scheme the ad page uses for a cached creative: `sdkads-creative://<sha256 of the URL>`.
    public static let scheme = "sdkads-creative"
    /// Query parameter the SDK adds to the ad page URL: this SDK serves cached creatives through `scheme`.
    public static let renderQuery = (name: "creative_scheme", value: scheme)

    private static let videoType = "video"

    /// The cache file name of a creative: SHA-256 hex of the exact creative_url string of the
    /// preload answer, the same string the ad page hashes. Never a re-encoded URL.
    public static func fileName(for creativeUrl: String) -> String {
        SHA256.hash(data: Data(creativeUrl.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// True when a file downloaded at `downloadedAt` must not be served any more: older than
    /// `maxAge`, of unknown age, or dated in the future (the clock was changed).
    public static func isExpired(downloadedAt: Date?, now: Date) -> Bool {
        guard let downloadedAt else { return true }
        let age = now.timeIntervalSince(downloadedAt)
        return age < -60 || age >= maxAge
    }

    /// Whether the sniffed type of a file fits the creative type of the preload answer: a video
    /// creative must be a video file, an image or GIF creative an image file.
    public static func matchesType(_ creativeType: String, sniffedMime: String?) -> Bool {
        guard let sniffedMime else { return false }
        return creativeType.lowercased() == videoType ? sniffedMime.hasPrefix("video/") : sniffedMime.hasPrefix("image/")
    }

    /// True for a name made by `fileName(for:)`: 64 lowercase hex digits, nothing that walks out of the directory.
    public static func isFileName(_ name: String) -> Bool {
        name.utf8.count == 64 && name.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// A creative or a redirect of it the SDK may download: HTTPS with a host and no user info.
    public static func downloadable(_ url: URL) -> Bool {
        guard url.scheme?.lowercased() == "https", let host = url.host, !host.isEmpty else { return false }
        return url.user == nil && url.password == nil
    }

    /// The MIME type to keep for a response, lowercased and without parameters, if it is an image or a video.
    public static func acceptedMimeType(_ contentType: String?) -> String? {
        guard let raw = contentType?.split(separator: ";").first?.trimmingCharacters(in: .whitespaces).lowercased(),
              raw.hasPrefix("image/") || raw.hasPrefix("video/"), raw.count > 6, raw.count <= 100 else {
            return nil
        }
        return raw
    }

    /// Whether a download may go on after the response headers: a declared size above the cap
    /// stops it at once. The body is counted while it is read as well, since the header can lie.
    public static func mayStart(expectedBytes: Int64?) -> Bool {
        guard let expectedBytes, expectedBytes >= 0 else { return true }
        return expectedBytes <= maxFileBytes
    }

    /// Videos only over Wi-Fi or another unmetered, unconstrained network; images and GIFs anywhere.
    public static func mayDownload(creativeType: String, unmeteredNetwork: Bool) -> Bool {
        creativeType.lowercased() != videoType || unmeteredNetwork
    }

    /// The files to delete, least recently used first, so that `entries` plus a new file of
    /// `incomingBytes` fit into `maxTotalBytes`. An entry named `replacing` is the file being
    /// written again and is always removed from the count.
    public static func evictions(entries: [CachedCreative], incomingBytes: Int64, replacing: String? = nil) -> [String] {
        let kept = entries.filter { $0.name != replacing }
        var total = kept.reduce(Int64(0)) { $0 + max(0, $1.bytes) } + max(0, incomingBytes)
        var evicted: [String] = []
        for entry in kept.sorted(by: { $0.lastUsed < $1.lastUsed || ($0.lastUsed == $1.lastUsed && $0.name < $1.name) }) {
            guard total > maxTotalBytes else { break }
            evicted.append(entry.name)
            total -= max(0, entry.bytes)
        }
        return evicted
    }
}

/// The real type of a creative file from its first bytes: the server's Content-Type is not
/// trusted, and the ad page is served the sniffed type.
public enum CreativeMime {
    /// Bytes `sniff` needs.
    public static let headBytes = 16

    public static func sniff(_ head: Data) -> String? {
        let bytes = [UInt8](head.prefix(headBytes))
        func at(_ offset: Int, _ expected: [UInt8]) -> Bool {
            bytes.count >= offset + expected.count && Array(bytes[offset..<offset + expected.count]) == expected
        }
        func ascii(_ offset: Int, _ text: String) -> Bool { at(offset, Array(text.utf8)) }
        if at(0, [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if at(0, [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]) { return "image/png" }
        if ascii(0, "GIF87a") || ascii(0, "GIF89a") { return "image/gif" }
        if ascii(0, "RIFF") && ascii(8, "WEBP") { return "image/webp" }
        if at(0, [0x1A, 0x45, 0xDF, 0xA3]) { return "video/webm" }
        if ascii(4, "ftyp") {
            if ascii(8, "avif") || ascii(8, "avis") { return "image/avif" }
            if ascii(8, "qt  ") { return "video/quicktime" }
            return bytes.count >= 12 ? "video/mp4" : nil
        }
        return nil
    }
}

/// The answer to a `Range` request header for a file of `size` bytes. Only one range is served,
/// enough for video players, which ask for `bytes=start-end` or `bytes=start-`.
public enum ByteRangeRequest: Equatable {
    case whole
    /// Inclusive byte offsets.
    case partial(start: Int64, end: Int64)
    case unsatisfiable

    public static func parse(_ header: String?, size: Int64) -> ByteRangeRequest {
        guard let header = header?.trimmingCharacters(in: .whitespaces), !header.isEmpty else { return .whole }
        let lower = header.lowercased()
        guard lower.hasPrefix("bytes="), size > 0 else { return size > 0 ? .whole : .unsatisfiable }
        let spec = lower.dropFirst(6)
        // Several ranges would need a multipart answer; the first one is what a player waits for.
        let first = spec.split(separator: ",", omittingEmptySubsequences: false).first.map(String.init) ?? ""
        let parts = first.split(separator: "-", maxSplits: 1, omittingEmptySubsequences: false).map { $0.trimmingCharacters(in: .whitespaces) }
        guard parts.count == 2 else { return .whole }
        if parts[0].isEmpty {
            guard let suffix = Int64(parts[1]), suffix > 0 else { return .unsatisfiable }
            return .partial(start: max(0, size - suffix), end: size - 1)
        }
        guard let start = Int64(parts[0]), start >= 0 else { return .whole }
        guard start < size else { return .unsatisfiable }
        if parts[1].isEmpty { return .partial(start: start, end: size - 1) }
        guard let end = Int64(parts[1]), end >= start else { return .whole }
        return .partial(start: start, end: min(end, size - 1))
    }
}
