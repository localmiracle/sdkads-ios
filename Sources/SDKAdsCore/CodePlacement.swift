import Foundation

/// A placement key the server would refuse, or a format the slot type does not take.
public struct CodePlacementError: Error, CustomStringConvertible {
    public let description: String
    public init(_ description: String) { self.description = description }
}

/// A placement the app's code has, registered on the server at the first launch of a build
/// (POST /api/v1/sdk/placements, ТЗ 4.2). New placements appear in the admin switched off.
///
/// The slot types follow ТЗ 4.1: `embeddedType` is a slot in the screen layout (banner, MREC,
/// native), `triggerType` is a point of the scenario (interstitial, rewarded, app open), `feedType`
/// is a list with ads between its items (banner, MREC, native).
public struct CodePlacement: Equatable {
    public static let embeddedType = "embedded"
    public static let triggerType = "trigger"
    public static let feedType = "feed"
    public static let bannerFormat = "Banner"
    public static let mrecFormat = "MREC"
    public static let nativeFormat = "Native"
    public static let interstitialFormat = "Interstitial"
    public static let rewardedFormat = "Rewarded"
    public static let appOpenFormat = "AppOpen"
    public static let maxPerRequest = 100

    private static let order = [bannerFormat, mrecFormat, nativeFormat, interstitialFormat, rewardedFormat, appOpenFormat]
    private static let typeFormats: [String: Set<String>] = [
        embeddedType: [bannerFormat, mrecFormat, nativeFormat],
        triggerType: [interstitialFormat, rewardedFormat, appOpenFormat],
        feedType: [bannerFormat, mrecFormat, nativeFormat],
    ]
    private static let keyPattern = Pattern("[a-z][a-z0-9_]{1,159}")
    private static let appVersionPattern = Pattern("[0-9A-Za-z][0-9A-Za-z ._+()-]{0,63}")

    public let key: String
    public let type: String
    /// Server format names in a fixed order: Banner, MREC, Native, Interstitial, Rewarded, AppOpen.
    public let formats: [String]

    public static func create(key: String, type: String, formats: [String]) throws -> CodePlacement {
        guard keyPattern.matches(key) else {
            throw CodePlacementError("placement key must be lowercase letters, digits and _, starting with a letter: \(key)")
        }
        guard let allowed = typeFormats[type] else { throw CodePlacementError("unknown slot type \(type)") }
        guard !formats.isEmpty else { throw CodePlacementError("a placement needs at least one format: \(key)") }
        guard formats.allSatisfy(allowed.contains) else {
            throw CodePlacementError("\(type) slots take only \(order.filter(allowed.contains).joined(separator: ", ")): \(key)")
        }
        return CodePlacement(key: key, type: type, formats: order.filter(formats.contains))
    }

    public static func embedded(_ key: String, formats: [String] = [bannerFormat]) throws -> CodePlacement {
        try create(key: key, type: embeddedType, formats: formats)
    }

    public static func trigger(_ key: String, formats: [String]) throws -> CodePlacement {
        try create(key: key, type: triggerType, formats: formats)
    }

    public static func feed(_ key: String, formats: [String] = [nativeFormat]) throws -> CodePlacement {
        try create(key: key, type: feedType, formats: formats)
    }

    /// One line per placement; a placement whose line was sent for this build is not sent again.
    public var fingerprint: String { "\(key)|\(type)|\(formats.joined(separator: ","))" }

    public func fields() -> [String: Any] {
        ["key": key, "type": type, "formats": formats]
    }

    /// The same slot seen again, for example declared and then used with one more format.
    public func merged(with other: CodePlacement) -> CodePlacement {
        guard other.key == key, other.type == type else { return self }
        return CodePlacement(key: key, type: type, formats: Self.order.filter { formats.contains($0) || other.formats.contains($0) })
    }

    /// The app version as the server takes it, or nil: such a build is not registered.
    public static func appVersion(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), appVersionPattern.matches(value) else { return nil }
        return value
    }

    /// Body of POST /api/v1/sdk/placements.
    public static func body(platform: String, sdkVersion: String, appVersion: String, placements: [CodePlacement]) -> [String: Any] {
        [
            "platform": platform,
            "sdk_version": sdkVersion,
            "app_version": appVersion,
            "placements": placements.map { $0.fields() },
        ]
    }
}
