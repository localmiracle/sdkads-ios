import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// What `FullscreenGuard` needs to know about the app (ТЗ 10.3): when it first became active, the
/// screen the ad would cover, and whether an SDK Ads full-screen ad is up already.
@MainActor
enum FullscreenGate {
    private static var firstActiveAt: TimeInterval?
    private static var observer: NSObjectProtocol?
    private static var showing = 0
    /// The full-screen ad of a directly asked network that is on screen.
    static var networkAd: NetworkAd?

    /// Starts watching for the app's first activation; called at initialization. If the app is
    /// active already the time is taken from now, which can only make the delay longer.
    static func start() {
        guard observer == nil, firstActiveAt == nil else { return }
        if UIApplication.shared.applicationState == .active {
            firstActiveAt = ProcessInfo.processInfo.systemUptime
            return
        }
        observer = NotificationCenter.default.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { _ in
            MainActor.assumeIsolated {
                if firstActiveAt == nil { firstActiveAt = ProcessInfo.processInfo.systemUptime }
                if let observer { NotificationCenter.default.removeObserver(observer) }
                observer = nil
            }
        }
    }

    /// Why a full-screen ad in `format` must not cover `host` now, or nil; a nil `format` is not
    /// known yet and skips the start delay. `checkFocus` is false before the server is asked: a
    /// sheet or alert on top may be closing right now, and the screen is checked again before the
    /// ad is shown.
    static func refusal(format: SlotFormat?, host: UIViewController?, checkFocus: Bool) -> FullscreenRefusal? {
        start()
        networkAd?.finishIfGone()
        let onScreen = host.map(isOnScreen) ?? false
        return FullscreenGuard.refusal(
            format: format?.serverName,
            now: ProcessInfo.processInfo.systemUptime,
            firstActiveAt: firstActiveAt,
            onScreen: onScreen,
            focused: !checkFocus || host?.presentedViewController == nil,
            anotherAdShowing: showing > 0 || networkAd != nil
        )
    }

    static func adShown() {
        showing += 1
    }

    static func adGone() {
        showing = max(0, showing - 1)
    }

    /// In a window, not going away, and the app not in the background. An inactive app is let
    /// through: at launch the first screen appears before the app becomes active, which is where
    /// an app open ad belongs.
    private static func isOnScreen(_ host: UIViewController) -> Bool {
        guard UIApplication.shared.applicationState != .background, host.viewIfLoaded?.window != nil else { return false }
        var current: UIViewController? = host
        while let controller = current {
            if controller.isBeingDismissed || controller.isMovingFromParent { return false }
            current = controller.parent
        }
        return true
    }
}
