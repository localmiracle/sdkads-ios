import Foundation

public struct NetworkImpressionError: Error, Equatable, CustomStringConvertible {
    public let description: String
}

/// One impression served by the ad network, checked against what POST /api/v1/network-events accepts.
public struct NetworkImpression: Equatable {
    /// Same bound as the server: more than this for one impression is a bug, not revenue.
    public static let maxRevenue = 10.0

    private static let eventIdPattern = Pattern("[A-Za-z0-9_-]{8,64}")
    private static let placementPattern = Pattern("[a-z][a-z0-9_]{1,159}")
    private static let precisionPattern = Pattern("[a-z_]{1,32}")
    private static let networkNamePattern = Pattern("[a-z0-9][a-z0-9 _.()-]{0,47}")
    private static let demandSourcePattern = Pattern("[A-Za-z0-9][A-Za-z0-9 _.:()/-]{0,63}")

    public let eventId: String
    public let placement: String
    public let deliveryToken: String?
    public let pilotGroup: String?
    public let revenue: Double
    public let currency: String
    public let precision: String?
    /// Ad network that won the mediation's auction, lowercased, for example "unity ads".
    public let networkName: String?
    /// Demand source behind that network, as the mediation reported it.
    public let demandSource: String?
    /// The chain's network that was asked directly; nil: Appodeal.
    public let network: EventSource?

    /// Builds a report or throws `NetworkImpressionError` saying why the server would reject it.
    /// An unrecognised precision, network name or demand source is dropped rather than
    /// failing the whole report: the revenue matters more than the label.
    public static func create(
        eventId: String,
        placement: String,
        deliveryToken: String?,
        pilotGroup: String?,
        revenue: Double,
        currency: String,
        precision: String?,
        networkName: String? = nil,
        demandSource: String? = nil,
        network: EventSource? = nil
    ) throws -> NetworkImpression {
        guard eventIdPattern.matches(eventId) else { throw NetworkImpressionError(description: "Invalid event id") }
        let key = placement.trimmed
        guard placementPattern.matches(key) else { throw NetworkImpressionError(description: "Invalid placement key: \(placement)") }
        guard revenue.isFinite, revenue >= 0, revenue <= maxRevenue else {
            throw NetworkImpressionError(description: "Revenue must be between 0 and \(maxRevenue), got \(revenue)")
        }
        let code = currency.trimmed.uppercased()
        guard code == "USD" else { throw NetworkImpressionError(description: "Only USD revenue is accepted, got \(currency)") }
        return NetworkImpression(
            eventId: eventId,
            placement: key,
            deliveryToken: DeliveryDecision.networkToken(deliveryToken),
            pilotGroup: PilotGroup.normalize(pilotGroup),
            revenue: revenue,
            currency: code,
            precision: precision.map { $0.trimmed.lowercased() }.flatMap { precisionPattern.matches($0) ? $0 : nil },
            networkName: clean(networkName).map { $0.lowercased() }.flatMap { networkNamePattern.matches($0) ? $0 : nil },
            demandSource: clean(demandSource).flatMap { demandSourcePattern.matches($0) ? $0 : nil },
            network: network
        )
    }

    /// Request body. With a delivery token the server takes placement, group and viewer from the token.
    public func fields() -> [String: Any] {
        var fields: [String: Any] = [
            "event_id": eventId,
            "placement": placement,
            "revenue": revenue,
            "currency": currency,
        ]
        if let deliveryToken { fields["delivery_token"] = deliveryToken }
        if let pilotGroup { fields["pilot_group"] = pilotGroup }
        if let precision { fields["revenue_precision"] = precision }
        if let networkName { fields["network_name"] = networkName }
        if let demandSource { fields["demand_source"] = demandSource }
        if let network { fields["network"] = network.rawValue }
        return fields
    }

    /// Collapses runs of whitespace, so "Unity  Ads " and "Unity Ads" are one network.
    private static func clean(_ value: String?) -> String? {
        guard let value else { return nil }
        let words = value.split(whereSeparator: { $0.isWhitespace })
        return words.isEmpty ? nil : words.joined(separator: " ")
    }
}

/// The latest network delivery token per placement.
///
/// The network's revenue callback is not tied to our request, so a network impression is
/// attributed to the most recent "network" decision for its placement. A token is dropped
/// when a later network decision came without one (server unreachable), and is not used
/// after `maxAge`, just before the server stops accepting it. Safe to use from any thread.
public final class NetworkTokens {
    /// The server accepts a network token for 24 hours.
    public static let defaultMaxAge: TimeInterval = 23 * 60 * 60

    private let maxAge: TimeInterval
    private let lock = NSLock()
    private var tokens: [String: (token: String, receivedAt: Date)] = [:]

    public init(maxAge: TimeInterval = NetworkTokens.defaultMaxAge) {
        self.maxAge = maxAge
    }

    public func record(placement: String, token: String?, now: Date = Date()) {
        lock.lock()
        defer { lock.unlock() }
        if let token { tokens[placement] = (token, now) } else { tokens[placement] = nil }
    }

    public func current(placement: String, now: Date = Date()) -> String? {
        lock.lock()
        defer { lock.unlock() }
        guard let entry = tokens[placement] else { return nil }
        if now.timeIntervalSince(entry.receivedAt) >= maxAge {
            tokens[placement] = nil
            return nil
        }
        return entry.token
    }
}
