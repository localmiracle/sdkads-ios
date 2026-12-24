import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The local copy of the "every N-th trigger" rule (ТЗ 6.3), kept in the app's defaults next to
/// the remembered formats: N per placement from the server's last X-Trigger-Every-N, the trigger
/// calls since the last full-screen show and the time of that show. Without the server it decides alone.
enum TriggerCounters {
    private static let lock = NSLock()
    private static let defaults = UserDefaults.standard
    private static let everyNKey = "online.sdkads.trigger_every_n"
    private static let countKey = "online.sdkads.trigger_counts"
    private static let lastShowKey = "online.sdkads.trigger_last_show"
    /// A bound on what an app with many generated keys can store in the defaults.
    private static let maxPlacements = 200

    /// N from a server decision for `placement`; nil (no header) forgets the rule.
    static func rememberEveryN(placement: String, _ n: Int?) {
        lock.lock()
        defer { lock.unlock() }
        var rules = defaults.dictionary(forKey: everyNKey) as? [String: Int] ?? [:]
        guard rules[placement] != n else { return }
        if n != nil, rules[placement] == nil, rules.count >= maxPlacements { rules.removeAll() }
        rules[placement] = n
        defaults.set(rules, forKey: everyNKey)
    }

    /// Whether a trigger without the server's decision may go to the network; logs why not.
    /// `triggersBefore` is what `countTrigger` returned for this call. N is the server's last
    /// header, else `configEveryN` from the SDK config.
    static func offlineAllows(placement: String, triggersBefore: Int, configEveryN: Int?, now: Date = Date()) -> Bool {
        lock.lock()
        let everyN = (defaults.dictionary(forKey: everyNKey) as? [String: Int])?[placement] ?? configEveryN
        let lastShow = (defaults.dictionary(forKey: lastShowKey) as? [String: Double])?[placement].map(Date.init(timeIntervalSince1970:))
        lock.unlock()
        if TriggerEveryN.offlineAllows(triggersSinceShow: triggersBefore, everyN: everyN, lastShowAt: lastShow, now: now) { return true }
        Log.sdk.info("trigger \(placement, privacy: .public) not handed to the network offline: only every \(everyN ?? 0, privacy: .public)th trigger after a show may show an ad")
        return false
    }

    /// Counts one trigger call and returns how many came before it since the last show.
    static func countTrigger(placement: String) -> Int {
        lock.lock()
        defer { lock.unlock() }
        var counts = defaults.dictionary(forKey: countKey) as? [String: Int] ?? [:]
        let before = max(0, counts[placement] ?? 0)
        if counts[placement] == nil, counts.count >= maxPlacements { counts.removeAll() }
        counts[placement] = min(before + 1, 1_000_000)
        defaults.set(counts, forKey: countKey)
        return before
    }

    /// A full-screen ad was shown for `placement`: an SDK Ads ad or the network's.
    static func shown(placement: String, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        var counts = defaults.dictionary(forKey: countKey) as? [String: Int] ?? [:]
        if counts[placement] != nil {
            counts[placement] = nil
            defaults.set(counts, forKey: countKey)
        }
        var shows = defaults.dictionary(forKey: lastShowKey) as? [String: Double] ?? [:]
        if shows[placement] == nil, shows.count >= maxPlacements { shows.removeAll() }
        shows[placement] = now.timeIntervalSince1970
        defaults.set(shows, forKey: lastShowKey)
    }
}
