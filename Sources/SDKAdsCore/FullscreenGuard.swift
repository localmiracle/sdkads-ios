import Foundation

/// Why a full-screen ad is not shown right now.
public enum FullscreenRefusal: Equatable {
    /// The screen it would cover is not on screen, is going away, or the app is in the background.
    case notOnScreen
    /// The screen already shows something on top (an alert, a sheet).
    case screenBusy
    /// The app became active less than `FullscreenGuard.startDelay` ago.
    case tooSoonAfterStart
    /// Another SDK Ads full-screen ad is on screen.
    case anotherAdShowing

    public var reason: String {
        switch self {
        case .notOnScreen: return "the screen is not on screen or the app is in the background"
        case .screenBusy: return "the screen already presents something"
        case .tooSoonAfterStart: return "the app became active less than \(Int(FullscreenGuard.startDelay)) s ago"
        case .anotherAdShowing: return "another SDK Ads full-screen ad is on screen"
        }
    }
}

/// No full-screen ad the user does not expect (ТЗ 10.3, Google Play and App Store policies).
///
/// The start delay applies to interstitials only: app open is the format meant for the start, and
/// a rewarded ad is shown only because the user asked for it.
public enum FullscreenGuard {
    public static let startDelay: TimeInterval = 10

    /// `now` and `firstActiveAt` are on the same monotonic clock (system uptime); `firstActiveAt` is
    /// nil until the app has been active once. `format` is the server format name, nil while it is
    /// not known yet (a trigger point before the server answered): the start delay is then checked
    /// once the format is known.
    public static func refusal(
        format: String?,
        now: TimeInterval,
        firstActiveAt: TimeInterval?,
        onScreen: Bool,
        focused: Bool,
        anotherAdShowing: Bool
    ) -> FullscreenRefusal? {
        if anotherAdShowing { return .anotherAdShowing }
        if !onScreen { return .notOnScreen }
        if !focused { return .screenBusy }
        if format == CodePlacement.interstitialFormat {
            guard let firstActiveAt, now - firstActiveAt >= startDelay else { return .tooSoonAfterStart }
        }
        return nil
    }
}
