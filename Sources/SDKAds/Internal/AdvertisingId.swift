import AdSupport
import AppTrackingTransparency
import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The IDFA, only when the user allowed tracking in the App Tracking Transparency prompt (ТЗ 10.4).
/// Before the prompt, after a refusal or with tracking restricted, iOS gives all zeros and the
/// SDK sends nothing. Callers ask only when the user's consent allows it (ViewerState).
enum AdvertisingId {
    static func current() -> String? {
        guard ATTrackingManager.trackingAuthorizationStatus == .authorized else { return nil }
        return ViewerParams.advertisingId(ASIdentifierManager.shared().advertisingIdentifier.uuidString)
    }
}
