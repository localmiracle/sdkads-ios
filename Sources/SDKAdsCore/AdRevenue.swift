import Foundation

/// The revenue of one SDK Ads impression at the campaign's rate (ТЗ 5.4), from the `revenue`
/// object of the house answer. Without it, or when it is malformed (value not a number, negative or
/// above the network revenue cap, or a currency that is not three letters), the impression is
/// worth 0 USD with precision "undefined": the impression is still logged. No currency means USD.
public struct HouseRevenue: Equatable {
    public static let unknown = HouseRevenue(value: 0, currency: "USD", precision: "undefined")

    private static let currencyPattern = Pattern("[A-Z]{3}")
    private static let precisionPattern = Pattern("[a-z_]{1,32}")

    public let value: Double
    public let currency: String
    public let precision: String

    public init(value: Double, currency: String, precision: String) {
        self.value = value
        self.currency = currency
        self.precision = precision
    }

    public static func parse(_ object: Any?) -> HouseRevenue {
        guard let object = object as? [String: Any], let number = object["value"] as? NSNumber,
              CFGetTypeID(number) != CFBooleanGetTypeID() else { return .unknown }
        let value = number.doubleValue
        guard value.isFinite, value >= 0, value <= NetworkImpression.maxRevenue else { return .unknown }
        var currency = "USD"
        if let raw = object["currency"], !(raw is NSNull) {
            guard let code = (raw as? String)?.trimmed.uppercased(), currencyPattern.matches(code) else { return .unknown }
            currency = code
        }
        let precision = (object["precision"] as? String)?.trimmed
        return HouseRevenue(
            value: value,
            currency: currency,
            precision: precision.flatMap { precisionPattern.matches($0) ? $0 : nil } ?? "undefined"
        )
    }
}

/// The Firebase Analytics event `custom_ad_impression` (ТЗ 5.4), with Firebase's standard
/// ad-impression parameter names.
public enum FirebaseAdImpression {
    public static let eventName = "custom_ad_impression"
    public static let sdkAdsPlatform = "SDK Ads"
    public static let appodealPlatform = "Appodeal"
    /// Firebase cuts longer parameter values.
    public static let maxValueLength = 100

    /// `format` is the server's spelling (Banner, MREC, AppOpen, …); it becomes lower snake case,
    /// and an unknown one is left out.
    public static func parameters(platform: String, source: String, format: String?, placement: String, value: Double, currency: String) -> [String: Any] {
        var result: [String: Any] = [
            "ad_platform": cut(platform),
            "ad_source": cut(source),
            "ad_unit_name": cut(placement),
            "value": value.isFinite ? value : 0,
            "currency": cut(currency.uppercased()),
        ]
        if let name = format.flatMap(adFormat) { result["ad_format"] = name }
        return result
    }

    /// `ad_source` of a network impression: the name the app passed, only trimmed (Firebase
    /// reports show it as the app sends it), or Appodeal without one.
    public static func networkSource(_ networkName: String?) -> String {
        let name = networkName?.trimmed ?? ""
        return name.isEmpty ? appodealPlatform : String(name.prefix(maxValueLength))
    }

    public static func adFormat(_ serverFormat: String) -> String? {
        switch serverFormat {
        case CodePlacement.bannerFormat: return "banner"
        case CodePlacement.mrecFormat: return "mrec"
        case CodePlacement.nativeFormat: return "native"
        case CodePlacement.interstitialFormat: return "interstitial"
        case CodePlacement.rewardedFormat: return "rewarded"
        case CodePlacement.appOpenFormat: return "app_open"
        default: return nil
        }
    }

    private static func cut(_ value: String) -> String {
        String(value.prefix(maxValueLength))
    }
}

/// Keys already logged, the most recent `capacity` of them: an impression is logged once even if
/// its page or the app reports it twice. Thread-safe.
public final class RecentKeys {
    private let capacity: Int
    private let lock = NSLock()
    private var keys = Set<String>()
    private var order: [String] = []

    public init(capacity: Int = 500) {
        self.capacity = max(1, capacity)
    }

    /// True if `key` was not among the recent keys; it is one of them from now on.
    public func insert(_ key: String) -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard keys.insert(key).inserted else { return false }
        order.append(key)
        if order.count > capacity {
            keys.remove(order.removeFirst())
        }
        return true
    }
}
