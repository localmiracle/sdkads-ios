import Foundation

/// The placement's "every N-th trigger" rule (ТЗ 6.3). The server counts the user's triggers and
/// decides; the SDK keeps a local copy of the count so the rule still holds when the server
/// cannot be reached and the slot would otherwise go straight to the network.
public enum TriggerEveryN {
    public static let header = "X-Trigger-Every-N"

    /// N from the header, nil when it is missing or not a number from 2 to 1000 (no rule).
    public static func parse(_ header: String?) -> Int? {
        guard let value = header?.trimmed, let n = Int(value), (2...1000).contains(n) else { return nil }
        return n
    }

    /// The server applies the rule only when the user saw a full-screen ad this recently.
    public static let window: TimeInterval = 86_400

    /// Whether an offline trigger may go to the network, as the server decides: always when there
    /// was no show in the last `window` (or none at all), else only the N-th trigger since that
    /// show. `triggersSinceShow` does not count the trigger being decided.
    public static func offlineAllows(triggersSinceShow: Int, everyN: Int?, lastShowAt: Date?, now: Date) -> Bool {
        guard let everyN, let lastShowAt else { return true }
        let age = now.timeIntervalSince(lastShowAt)
        if age >= window || age < 0 { return true }
        return max(0, triggersSinceShow) + 1 >= everyN
    }
}
