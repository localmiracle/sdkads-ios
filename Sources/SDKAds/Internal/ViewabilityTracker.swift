import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Measures one shown ad view for a viewable impression (MRC, ТЗ 9.1): every 100 ms on the main
/// thread, the share of the view inside its window and every clipping ancestor, while the app is
/// active and the view is shown. Holds the view weakly; stops once it fired, when the view
/// leaves its window, has not reached one 10 s after the impression, is gone, or on `stop()`.
@MainActor
final class ViewabilityTracker {
    private static let interval: TimeInterval = 0.1
    /// A view that never reaches a window this long after the impression is not measured.
    private static let windowWait: TimeInterval = 10

    private weak var view: UIView?
    private let video: Bool
    private let onViewable: () -> Void
    private var meter = ViewabilityMeter()
    private var timer: Timer?
    private var wasInWindow = false
    private var startedAt: TimeInterval = 0

    init(view: UIView, video: Bool, onViewable: @escaping () -> Void) {
        self.view = view
        self.video = video
        self.onViewable = onViewable
    }

    func start() {
        guard timer == nil else { return }
        startedAt = ProcessInfo.processInfo.systemUptime
        let created = Timer(timeInterval: Self.interval, repeats: true) { [weak self] timer in
            MainActor.assumeIsolated {
                guard let self else {
                    timer.invalidate()
                    return
                }
                self.sample()
            }
        }
        // Common modes: the measurement goes on while the user scrolls a list.
        RunLoop.main.add(created, forMode: .common)
        timer = created
        sample()
    }

    func stop() {
        timer?.invalidate()
        timer = nil
    }

    private func sample() {
        guard let view else {
            stop()
            return
        }
        let now = ProcessInfo.processInfo.systemUptime
        let inWindow = view.window != nil
        let leftWindow = wasInWindow && !inWindow
        let neverShown = !wasInWindow && !inWindow && now - startedAt >= Self.windowWait
        if leftWindow || neverShown {
            stop()
            return
        }
        wasInWindow = wasInWindow || inWindow
        if meter.sample(fraction: Self.visibleFraction(view), video: video, now: now) {
            stop()
            onViewable()
        }
    }

    /// The share of `view` the user can see now; 0 unless the app is active, or when it or an
    /// ancestor is hidden.
    private static func visibleFraction(_ view: UIView) -> Double {
        guard UIApplication.shared.applicationState == .active, let window = view.window, !window.isHidden else { return 0 }
        var clips = [window.bounds]
        var current: UIView? = view
        while let item = current {
            if item.isHidden || item.alpha <= 0.01 { return 0 }
            if item !== view, item.clipsToBounds || item is UIScrollView {
                clips.append(item.convert(item.bounds, to: window))
            }
            current = item.superview
        }
        return ViewabilityMeter.visibleFraction(of: view.convert(view.bounds, to: window), clippedBy: clips)
    }
}
