import CryptoKit
import Foundation

/// Who a placement is switched on for (ТЗ 4.3: by country, by app version, for a share of the
/// audience), as the SDK config carries it. Our server decides this for every request; the SDK
/// applies the same rule only when the server gave no answer (ТЗ 11.3), before it lets a network
/// take the slot. The rule repeats the server's (placement_access.py): the same countries, the
/// same reading of versions and the same place of a viewer in the audience.
public struct AudienceRule: Equatable {
    public enum GeoMode: String {
        case only, except
    }

    /// The placement's ID on the server: the share of the audience is counted by it.
    public let placementId: String
    /// Nil: no rule on countries.
    public let geoMode: GeoMode?
    public let geos: Set<String>
    public let minVersion: String?
    public let maxVersion: String?
    /// The share of the audience, 0...99; nil: everybody.
    public let percent: Int?
    /// A rule the SDK could not read: nobody passes it.
    public let unreadable: Bool

    public init(placementId: String, geoMode: GeoMode? = nil, geos: Set<String> = [], minVersion: String? = nil, maxVersion: String? = nil,
                percent: Int? = nil, unreadable: Bool = false) {
        self.placementId = placementId
        self.geoMode = geoMode
        self.geos = geos
        self.minVersion = minVersion
        self.maxVersion = maxVersion
        self.percent = percent
        self.unreadable = unreadable
    }

    /// A rule that lets nobody in: what an unreadable rule becomes.
    public static let nobody = AudienceRule(placementId: "", unreadable: true)

    /// Whether the placement is on for this viewer. `geo` is the country our server told last (or
    /// the app passed), `appVersion` the app's version, `userId` the viewer's ID from our server.
    /// What cannot be checked does not pass: a rule on countries without a country, on versions
    /// without a readable version, on a share without the viewer's ID.
    public func allows(geo: String?, appVersion: String?, userId: String?) -> Bool {
        if unreadable { return false }
        let country = ViewerGeo.parse(geo)
        switch geoMode {
        case .only:
            guard let country, geos.contains(country) else { return false }
        case .except:
            if let country, geos.contains(country) { return false }
        case nil:
            break
        }
        if minVersion != nil || maxVersion != nil {
            guard let version = Self.parseVersion(appVersion) else { return false }
            if let minVersion {
                guard let low = Self.parseVersion(minVersion), !version.lexicographicallyPrecedes(low) else { return false }
            }
            if let maxVersion {
                guard let high = Self.parseVersion(maxVersion), !high.lexicographicallyPrecedes(version) else { return false }
            }
        }
        if let percent, percent < 100 {
            guard let userId, !userId.isEmpty, Self.bucket(placementId: placementId, userId: userId) < percent else { return false }
        }
        return true
    }

    private static let leadingVersion = try! NSRegularExpression(pattern: "\\A[ \\t\\n\\r\\f\\x0B]*v?([0-9]{1,6}(?:\\.[0-9]{1,6}){0,3})")

    /// Leading numbers of an app version, "2.10.1 (345)" as [2, 10, 1, 0]; nil when there are none.
    public static func parseVersion(_ value: String?) -> [Int]? {
        guard let value, let match = leadingVersion.firstMatch(in: value, options: [], range: NSRange(value.startIndex..., in: value)),
              let range = Range(match.range(at: 1), in: value) else { return nil }
        let parts = value[range].split(separator: ".").compactMap { Int($0) }
        return parts + Array(repeating: 0, count: 4 - parts.count)
    }

    /// The viewer's place 0...99 in the placement's audience, the same number the server gets.
    public static func bucket(placementId: String, userId: String) -> Int {
        let digest = SHA256.hash(data: Data("\(placementId):\(userId)".utf8))
        let head = digest.prefix(8).reduce(UInt64(0)) { ($0 << 8) | UInt64($1) }
        return Int(head % 100)
    }
}
