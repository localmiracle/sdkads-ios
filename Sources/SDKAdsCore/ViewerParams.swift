import Foundation

/// The user's privacy choices (ТЗ 10.3), the same rules as `ConsentInput` on Android. What the app
/// passed with `SDKAds.setConsent` wins; for GDPR and CCPA the SDK otherwise reads the IAB values a
/// consent tool (Google UMP or any IAB TCF v2 CMP) stores in the standard user defaults:
/// IABTCF_gdprApplies, IABTCF_PurposeConsents and IABUSPrivacy_String.
///
/// Each flag is true: the user agreed to personalised ads under that law, false: refused, nil: not asked.
public struct ConsentInput: Equatable {
    public var gdpr: Bool?
    public var ccpa: Bool?
    public var lgpd: Bool?
    public var childDirected: Bool
    public var iabGdprApplies: Int?
    public var iabPurposeConsents: String?
    public var iabUsPrivacy: String?

    public init(gdpr: Bool? = nil, ccpa: Bool? = nil, lgpd: Bool? = nil, childDirected: Bool = false,
                iabGdprApplies: Int? = nil, iabPurposeConsents: String? = nil, iabUsPrivacy: String? = nil) {
        self.gdpr = gdpr
        self.ccpa = ccpa
        self.lgpd = lgpd
        self.childDirected = childDirected
        self.iabGdprApplies = iabGdprApplies
        self.iabPurposeConsents = iabPurposeConsents
        self.iabUsPrivacy = iabUsPrivacy
    }

    private static let personalisedAdsPurposes = [1, 3, 4]
    private static let usPrivacyPattern = Pattern("1[NY-][NY-][NY-]")

    public var gdprApplies: Bool? {
        switch iabGdprApplies {
        case 1: return true
        case 0: return false
        default: return gdpr != nil ? true : nil
        }
    }

    /// Consent for personalised ads under GDPR. From TCF: purposes 1 (store and access information
    /// on the device), 3 (create a personalised ads profile) and 4 (select personalised ads).
    public var gdprConsent: Bool? {
        if let gdpr { return gdpr }
        guard let purposes = iabPurposeConsents.map(Array.init) else { return nil }
        return Self.personalisedAdsPurposes.allSatisfy { $0 <= purposes.count && purposes[$0 - 1] == "1" }
    }

    /// IAB US Privacy string; the third letter Y means the user opted out of sale.
    public var usPrivacy: String? {
        if let ccpa { return ccpa ? "1YNN" : "1YYN" }
        guard let value = iabUsPrivacy?.trimmingCharacters(in: .whitespacesAndNewlines).uppercased(),
              Self.usPrivacyPattern.matches(value) else { return nil }
        return value
    }

    /// Whether the advertising ID may be collected (ТЗ 10.3): only after a positive answer, never
    /// when nothing is known. A positive answer is GDPR consent, GDPR does not apply (as the
    /// consent tool decided), LGPD consent, or a CCPA notice without opt-out; no refusal under any
    /// law. The server checks the user's country again (GDPR countries need GDPR consent, Brazil LGPD).
    public func allowsAdvertisingId() -> Bool {
        if childDirected { return false }
        if gdprApplies == true && gdprConsent != true { return false }
        let us = usPrivacy.map { Array($0)[2] }
        if us == "Y" || lgpd == false { return false }
        return (gdprApplies == true && gdprConsent == true) || gdprApplies == false || lgpd == true || us == "N"
    }

    public func queryParameters() -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        if let applies = gdprApplies {
            result.append(("gdpr", flag(applies)))
            if applies, let consent = gdprConsent { result.append(("gdpr_consent", flag(consent))) }
        }
        if let usPrivacy { result.append(("us_privacy", usPrivacy)) }
        if childDirected { result.append(("coppa", "1")) }
        if let lgpd { result.append(("lgpd_consent", flag(lgpd))) }
        return result
    }
}

/// What is on the screen, for contextual targeting (ТЗ 10.1 setContext). The four fields go under
/// their own names, as in SDK versions before `values`; the app's other parameters go together in "ctx".
public struct ScreenContext: Equatable {
    public var screen: String?
    public var league: String?
    public var team: String?
    public var live: Bool?
    public var values: [String: String]

    /// Parameters in one request; the server reads no more.
    public static let maxValues = 10

    public init(screen: String? = nil, league: String? = nil, team: String? = nil, live: Bool? = nil, values: [String: String] = [:]) {
        self.screen = screen
        self.league = league
        self.team = team
        self.live = live
        self.values = values
    }

    /// The app's parameters by key: "league": "BRA1", "genre": "puzzle", "live": "true".
    public init(parameters: [String: String]) {
        let own: Set<String> = ["screen", "league", "team", "live"]
        self.init(
            screen: parameters["screen"],
            league: parameters["league"],
            team: parameters["team"],
            live: parameters["live"].flatMap { Bool($0.trimmingCharacters(in: .whitespacesAndNewlines)) },
            values: parameters.filter { !own.contains($0.key) }
        )
    }

    public func queryParameters() -> [(name: String, value: String)] {
        var result: [(name: String, value: String)] = []
        if let value = ViewerParams.contextValue(screen) { result.append(("screen", value)) }
        if let value = ViewerParams.contextValue(league) { result.append(("league", value)) }
        if let value = ViewerParams.contextValue(team) { result.append(("team", value)) }
        if let live { result.append(("live", flag(live))) }
        let pairs = values.compactMap { key, raw in
            ViewerParams.isContextKey(key) ? ViewerParams.contextValue(raw).map { (key, $0) } : nil
        }
        if !pairs.isEmpty {
            let sent = pairs.sorted { $0.0 < $1.0 }.prefix(Self.maxValues - result.count)
            result.append(("ctx", sent.map { "\($0.0):\($0.1)" }.joined(separator: ",")))
        }
        return result
    }
}

public enum ViewerParams {
    private static let contextPattern = Pattern("[A-Za-z0-9][A-Za-z0-9_.:-]{0,63}")
    private static let contextKeyPattern = Pattern("[a-z][a-z0-9_]{0,31}")
    private static let osVersionPattern = Pattern("[0-9]{1,3}(\\.[0-9]{1,3}){0,3}")
    private static let languagePattern = Pattern("[a-z]{2,3}")
    private static let regionPattern = Pattern("[A-Z]{2}")
    private static let adIdPattern = Pattern("[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")
    private static let zeroAdId = "00000000-0000-0000-0000-000000000000"
    public static let minUtcOffset = -12 * 60
    public static let maxUtcOffset = 14 * 60

    /// A key such as "match" or "BRA1", or nil: the server takes letters, digits and _ . : - only.
    public static func contextValue(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), contextPattern.matches(value) else { return nil }
        return value
    }

    /// A parameter's name such as "genre": lowercase letters, digits and _.
    public static func isContextKey(_ raw: String) -> Bool { contextKeyPattern.matches(raw) }

    public static func osVersion(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines), osVersionPattern.matches(value) else { return nil }
        return value
    }

    /// Interface language as "ru" or "pt-BR".
    public static func language(languageCode: String?, regionCode: String?) -> String? {
        guard let language = languageCode?.lowercased(), languagePattern.matches(language) else { return nil }
        if let region = regionCode?.uppercased(), regionPattern.matches(region) { return "\(language)-\(region)" }
        return language
    }

    /// Local time offset from UTC in minutes.
    public static func utcOffsetMinutes(secondsFromGMT: Int) -> Int? {
        let minutes = secondsFromGMT / 60
        return (minUtcOffset...maxUtcOffset).contains(minutes) ? minutes : nil
    }

    /// Phone or tablet (ТЗ 7.2): an iPad, or an iPhone app running on one, is a tablet.
    public static func deviceType(isPad: Bool) -> String { isPad ? "tablet" : "phone" }

    /// A real advertising ID, or nil for a malformed one or the all-zero ID without tracking permission.
    public static func advertisingId(_ raw: String?) -> String? {
        guard let value = raw?.trimmingCharacters(in: .whitespacesAndNewlines).lowercased(),
              adIdPattern.matches(value), value != zeroAdId else { return nil }
        return value
    }
}

private func flag(_ value: Bool) -> String { value ? "1" : "0" }
