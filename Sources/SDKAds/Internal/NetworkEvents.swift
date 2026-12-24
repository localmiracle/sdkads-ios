import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Sends the ad network's impressions to POST /api/v1/network-events.
///
/// Reports are retried in memory after a network error or a server error. Every report
/// carries its own event ID, so a retry of a report that did arrive is not counted twice.
/// Reports still undelivered when the app is killed are lost.
enum NetworkEvents {
    private static let timeout: TimeInterval = 10
    private static let retryDelays: [UInt64] = [5, 30]

    static func report(runtime: SdkRuntime, impression: NetworkImpression) {
        Task.detached {
            var attempt = 0
            while await shouldRetry(send(runtime: runtime, impression: impression)) {
                guard attempt < retryDelays.count else {
                    Log.sdk.warning("network impression for \(impression.placement, privacy: .public) not delivered after \(attempt + 1) attempts")
                    return
                }
                try? await Task.sleep(nanoseconds: retryDelays[attempt] * 1_000_000_000)
                attempt += 1
            }
        }
    }

    private enum Outcome {
        case delivered
        case rejected
        case retry
    }

    private static func shouldRetry(_ outcome: Outcome) -> Bool {
        outcome == .retry
    }

    private static func send(runtime: SdkRuntime, impression: NetworkImpression) async -> Outcome {
        do {
            let session = try await runtime.session()
            guard let host = URL(string: session.endpoint)?.host?.lowercased(),
                  let url = URL(string: session.endpoint + "/api/v1/network-events") else { return .rejected }
            let body = try JSONSerialization.data(withJSONObject: TestMode.marked(impression.fields(), testMode: runtime.config.testMode))
            let response = try await SignedRequest.send(session: session, method: "POST", url: url, body: body, headers: ["Accept": "application/json"]) { headers in
                try await Http.postJson(url, body: body, headers: headers, maxBytes: 4_096, allowedHost: host, timeout: timeout)
            }
            Log.debug("network impression for \(impression.placement) sent: HTTP \(response.code)")
            switch response.code {
            case 200...299:
                return .delivered
            case 429, 500...:
                return .retry
            case 401:
                // The token was replaced in the admin: the retry uses the new config from the site.
                if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
                return .retry
            default:
                Log.sdk.warning("network impression for \(impression.placement, privacy: .public) rejected: HTTP \(response.code)")
                return .rejected
            }
        } catch {
            return .retry
        }
    }
}
