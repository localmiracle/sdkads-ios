import Foundation
import os
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

enum Log {
    static let sdk = Logger(subsystem: "online.sdkads", category: "SDKAds")

    private static let lock = NSLock()
    private static var verboseOn = false

    static var verbose: Bool {
        lock.lock()
        defer { lock.unlock() }
        return verboseOn
    }

    static func setVerbose(_ value: Bool) {
        lock.lock()
        verboseOn = value
        lock.unlock()
    }

    /// A debug line of the verbose logs (ТЗ 10.2); the message is built only when they are on.
    /// Callers never put secrets in it: no tokens, signatures, advertising id, full Appodeal key
    /// or URLs with a query.
    static func debug(_ message: @autoclosure () -> String) {
        guard verbose else { return }
        let text = message()
        sdk.debug("\(text, privacy: .public)")
    }
}

/// What the debug panel reads (ТЗ 10.2): kept in memory for this run only.
enum DebugState {
    static let events = RecentEvents(capacity: 50)
    static let placements = PlacementTraces()
}
