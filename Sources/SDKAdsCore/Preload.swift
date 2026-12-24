import Foundation

/// The look-ahead answer of GET /api/v1/ad?preload=1 (ТЗ 5.2): which creative a full-screen
/// placement would show now, so the SDK can download it into its creative cache before the ad
/// page needs it. The server records nothing.
public enum PreloadAnswer {
    private static let creativeTypes: Set<String> = ["image", "gif", "video"]
    private static let maxUrlLength = 2048

    /// The creative to fetch, its type (image, gif or video) and the exact creative_url string,
    /// which names the cache file, from a 200 answer: HTTPS with a host, no user info, a known type.
    public static func creative(statusCode: Int, body: Data) -> (url: URL, type: String, raw: String)? {
        guard statusCode == 200,
              let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let type = json["creative_type"] as? String, creativeTypes.contains(type),
              let raw = json["creative_url"] as? String, raw.utf8.count <= maxUrlLength,
              let url = URL(string: raw), CreativeCachePolicy.downloadable(url) else {
            return nil
        }
        return (url, type, raw)
    }
}

/// One preload per placement at a time, and at most one per `interval` per placement, so a
/// trigger point that calls preload often does not fetch the creative again and again.
public struct PreloadThrottle {
    public static let interval: TimeInterval = 60

    private var running = Set<String>()
    private var startedAt: [String: TimeInterval] = [:]

    public init() {}

    /// True if a preload of `placement` may start at `now` (monotonic seconds); it is then counted
    /// as running until `finish`.
    public mutating func begin(_ placement: String, now: TimeInterval) -> Bool {
        guard !running.contains(placement) else { return false }
        if let last = startedAt[placement], now - last < Self.interval, now >= last { return false }
        running.insert(placement)
        startedAt[placement] = now
        return true
    }

    public mutating func finish(_ placement: String) {
        running.remove(placement)
    }
}
