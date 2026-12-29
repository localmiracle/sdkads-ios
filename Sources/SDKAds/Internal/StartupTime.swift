import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// What SDKAds.initialize and the start that follows it cost the main thread (ТЗ 10.2: not more
/// than 50 ms of the app's start). Everything else of the start runs in the background. The parts
/// are added up: the log and the debug panel show the sum, and a start over the budget is a warning, once.
enum StartupTime {
    private static let lock = NSLock()
    private static var nanos: UInt64 = 0
    private static var measured = false
    private static var warned = false

    /// Milliseconds spent so far, or nil before the first measured part.
    static func spentMs() -> Int? {
        lock.lock()
        defer { lock.unlock() }
        return measured ? StartupBudget.millis(nanos: nanos) : nil
    }

    /// Runs `block` and counts its time as `part` of the start.
    static func measure<T>(_ part: String, _ block: () throws -> T) rethrows -> T {
        let start = DispatchTime.now().uptimeNanoseconds
        defer { add(DispatchTime.now().uptimeNanoseconds &- start, part: part) }
        return try block()
    }

    private static func add(_ spent: UInt64, part: String) {
        lock.lock()
        nanos += spent
        measured = true
        let total = StartupBudget.millis(nanos: nanos)
        let warn = StartupBudget.exceeded(total) && !warned
        if warn { warned = true }
        lock.unlock()
        // One line per part, so the number can be read from the log of any build (ТЗ 11.3: the app's start).
        Log.sdk.info("\(part, privacy: .public) took \(StartupBudget.millis(nanos: spent), privacy: .public) ms, the start \(total, privacy: .public) ms in all")
        if warn {
            Log.sdk.warning("SDK Ads initialization took \(total, privacy: .public) ms on the main thread, over the \(StartupBudget.ms, privacy: .public) ms it may add to the app's start")
        }
    }
}
