import Foundation
import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// What the app told the SDK about the user (ТЗ 4.3, 10.1, 10.3) and what the SDK reads from the
/// device, sent with every ad request. The subscriber flag and the app's consent flags are kept in
/// the user defaults, so an ad asked for at the next cold start already follows them; the screen
/// context lives only while the app runs.
enum ViewerState {
    private static let premiumKey = "sdkads.viewer_premium"
    private static let gdprKey = "sdkads.consent_gdpr"
    private static let ccpaKey = "sdkads.consent_ccpa"
    private static let lgpdKey = "sdkads.consent_lgpd"
    private static let childKey = "sdkads.consent_child"

    private static let lock = NSLock()
    private static var screenContext = ScreenContext()
    private static var deviceType: String?
    private static let defaults = UserDefaults.standard

    static func setPremium(_ value: Bool) {
        defaults.set(value, forKey: premiumKey)
        Log.debug("premium set: \(value)")
    }

    static func premium() -> Bool {
        defaults.bool(forKey: premiumKey)
    }

    static func setConsent(gdpr: Bool?, ccpa: Bool?, lgpd: Bool?) {
        write(gdpr, gdprKey)
        write(ccpa, ccpaKey)
        write(lgpd, lgpdKey)
        Log.debug("consent set: gdpr \(describe(gdpr)), ccpa \(describe(ccpa)), lgpd \(describe(lgpd))")
    }

    static func setChildDirected(_ value: Bool) {
        defaults.set(value, forKey: childKey)
        Log.debug("child-directed (COPPA) set: \(value)")
    }

    private static func describe(_ value: Bool?) -> String {
        value.map { $0 ? "agreed" : "refused" } ?? "not asked"
    }

    /// UIDevice is read on the main thread; requests are built off it, so the answer is kept.
    @MainActor
    static func noteDevice() {
        let type = ViewerParams.deviceType(isPad: UIDevice.current.userInterfaceIdiom == .pad)
        lock.lock()
        deviceType = type
        lock.unlock()
    }

    static func setScreen(_ context: ScreenContext) {
        lock.lock()
        screenContext = context
        lock.unlock()
    }

    /// The app's flags with the IAB values a consent tool (Google UMP or another IAB TCF v2 CMP)
    /// stored in the standard user defaults.
    static func consent() -> ConsentInput {
        let applies = defaults.object(forKey: "IABTCF_gdprApplies") as? NSNumber
        return ConsentInput(
            gdpr: read(gdprKey),
            ccpa: read(ccpaKey),
            lgpd: read(lgpdKey),
            childDirected: defaults.bool(forKey: childKey),
            iabGdprApplies: applies.map(\.intValue).flatMap { $0 == 0 || $0 == 1 ? $0 : nil },
            iabPurposeConsents: defaults.string(forKey: "IABTCF_PurposeConsents"),
            iabUsPrivacy: defaults.string(forKey: "IABUSPrivacy_String")
        )
    }

    static func queryParameters() -> [(String, String)] {
        var result: [(String, String)] = []
        if premium() { result.append(("premium", "1")) }
        let consent = consent()
        result.append(contentsOf: consent.queryParameters().map { ($0.name, $0.value) })
        let version = ProcessInfo.processInfo.operatingSystemVersion
        if let os = ViewerParams.osVersion("\(version.majorVersion).\(version.minorVersion)") {
            result.append(("os_version", os))
        }
        let locale = Locale.current
        if let language = ViewerParams.language(languageCode: locale.languageCode, regionCode: locale.regionCode) {
            result.append(("lang", language))
        }
        if let offset = ViewerParams.utcOffsetMinutes(secondsFromGMT: TimeZone.current.secondsFromGMT()) {
            result.append(("utc_offset", String(offset)))
        }
        lock.lock()
        let screen = screenContext
        let device = deviceType
        lock.unlock()
        if let device { result.append(("device", device)) }
        result.append(contentsOf: screen.queryParameters().map { ($0.name, $0.value) })
        if consent.allowsAdvertisingId(), let adId = AdvertisingId.current() {
            result.append(("ad_id", adId))
        }
        return result
    }

    private static func read(_ key: String) -> Bool? {
        (defaults.object(forKey: key) as? NSNumber)?.boolValue
    }

    private static func write(_ value: Bool?, _ key: String) {
        if let value { defaults.set(value, forKey: key) } else { defaults.removeObject(forKey: key) }
    }
}
