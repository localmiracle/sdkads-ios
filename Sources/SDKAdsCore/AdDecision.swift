import Foundation

/// What the app should do with an ad slot.
public enum AdDecision: Equatable {
    /// Show the SDK Ads campaign returned by the server.
    case house
    /// Hand the slot to the app's ad network.
    case network
    /// Advertising is switched off for this app or placement: show nothing.
    case none
}

public enum DeliveryDecision {
    public static let decisionHeader = "X-Ad-Decision"
    public static let deliveryTokenHeader = "X-Delivery-Token"
    public static let refreshHeader = "X-Refresh-Seconds"
    /// Bounds of the banner refresh the admin allows.
    public static let refreshRange = 10...600

    private static let maxTokenLength = 2048
    private static let token = Pattern("[A-Za-z0-9_.-]+")

    /// Decision for a delivery response. Only an explicit "none" from the server suppresses the
    /// slot: errors, unknown answers and servers that predate the header all fall back to the
    /// network, so an SDK Ads outage never costs the app its network revenue.
    /// A 200 still has to carry a usable ad; the caller downgrades it to `.network` if not.
    public static func fromResponse(statusCode: Int, decisionHeader: String?) -> AdDecision {
        if statusCode == 200 { return .house }
        if statusCode == 204, decisionHeader?.trimmed.lowercased() == "none" { return .none }
        return .network
    }

    /// `fromResponse` for an app whose ad network may not be able to take the slot: when
    /// `networkAvailable` is false (Appodeal missing from the build or not initialized for this
    /// ad type), "network" becomes `.none`, because handing the slot over would show nothing.
    public static func fromResponse(statusCode: Int, decisionHeader: String?, networkAvailable: Bool) -> AdDecision {
        withoutUnavailableNetwork(fromResponse(statusCode: statusCode, decisionHeader: decisionHeader), networkAvailable)
    }

    /// What to do when SDK Ads gave no usable answer: errors, timeouts, broken ads.
    public static func fallback(networkAvailable: Bool) -> AdDecision {
        withoutUnavailableNetwork(.network, networkAvailable)
    }

    private static func withoutUnavailableNetwork(_ decision: AdDecision, _ networkAvailable: Bool) -> AdDecision {
        decision == .network && !networkAvailable ? .none : decision
    }

    /// Seconds after which a shown SDK Ads banner asks for its slot again, from the response
    /// header; nil when the placement has no refresh or the value is not one the admin allows.
    public static func refreshSeconds(_ header: String?) -> Int? {
        guard let value = header?.trimmed, let seconds = Int(value), refreshRange.contains(seconds) else { return nil }
        return seconds
    }

    /// The network delivery token from the response header, or nil if it is missing or malformed.
    public static func networkToken(_ header: String?) -> String? {
        guard let value = header?.trimmed, !value.isEmpty, value.utf8.count <= maxTokenLength, token.matches(value) else {
            return nil
        }
        return value
    }
}

public enum PilotGroup {
    private static let pattern = Pattern("[a-z0-9_]{1,32}")

    /// The group name if the server accepts it (lowercase letters, digits, underscore, 1-32 chars).
    public static func normalize(_ raw: String?) -> String? {
        guard let value = raw?.trimmed, pattern.matches(value) else { return nil }
        return value
    }
}

extension String {
    /// Like Kotlin's trim(): whitespace and line breaks at both ends.
    var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}
