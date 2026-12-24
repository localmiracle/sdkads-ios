import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Registers the placements of this build on the server (POST /api/v1/sdk/placements, ТЗ 4.2):
/// the ones the app declared with `SDKAds.declarePlacements` and the ones it uses. A placement sent
/// for this app version is not sent again; a new build sends them once more with its version.
///
/// Placements noted within a short while go in one request. A failed send is retried at the next
/// noted placement after a pause, and at the next launch.
@MainActor
enum PlacementRegistrar {
    nonisolated private static let timeout: TimeInterval = 10
    nonisolated private static let batchDelayNanoseconds: UInt64 = 2_000_000_000
    private static let retryAfter: TimeInterval = 600

    private static var known: [String: CodePlacement] = [:]
    /// Trigger formats the app declared per key, apart from the ones it used: a trigger point
    /// asks Appodeal about its single declared format.
    private static var declaredTriggers: [String: [String]] = [:]
    private static var order: [String] = []
    /// Fingerprints the server already has for this build, so a used placement costs nothing more.
    private static var confirmed = Set<String>()
    private static var runtime: SdkRuntime?
    private static var scheduled = false
    private static var failedAt: Date?

    static func declare(_ placements: [CodePlacement]) {
        placements.forEach(add)
        for placement in placements where placement.type == CodePlacement.triggerType {
            declaredTriggers[placement.key] = placement.formats
        }
        schedule()
    }

    static func declaredTriggerFormats(_ key: String) -> [String] {
        declaredTriggers[key] ?? []
    }

    /// The SDK is ready to send: called once it is initialized.
    static func attach(_ runtime: SdkRuntime) {
        self.runtime = runtime
        schedule()
    }

    /// The app asked for an ad in `key`: a placement it has, declared or not.
    static func used(runtime: SdkRuntime, key: String, format: SlotFormat) {
        let placement = format.embedded
            ? try? CodePlacement.embedded(key, formats: [format.serverName])
            : try? CodePlacement.trigger(key, formats: [format.serverName])
        guard let placement else { return }
        add(placement)
        self.runtime = runtime
        schedule()
    }

    /// The app shows a feed with this key. Its ad cells may take every embedded format, so an
    /// undeclared feed is registered with all of them; a declared one keeps its own list.
    static func usedFeed(runtime: SdkRuntime, key: String) {
        if known[key] == nil, let placement = try? CodePlacement.feed(key, formats: [CodePlacement.bannerFormat, CodePlacement.mrecFormat, CodePlacement.nativeFormat]) {
            add(placement)
        }
        self.runtime = runtime
        schedule()
    }

    private static func add(_ placement: CodePlacement) {
        DebugState.placements.known(placement.key, format: placement.formats.joined(separator: ", "))
        if let existing = known[placement.key] {
            known[placement.key] = existing.merged(with: placement)
        } else {
            known[placement.key] = placement
            order.append(placement.key)
        }
    }

    private static func pending() -> [CodePlacement] {
        order.compactMap { known[$0] }.filter { !confirmed.contains($0.fingerprint) }
    }

    private static func schedule() {
        guard let runtime, !scheduled, !pending().isEmpty else { return }
        if let failedAt, Date().timeIntervalSince(failedAt) < retryAfter { return }
        scheduled = true
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: batchDelayNanoseconds)
            await send(runtime: runtime)
        }
    }

    private static func send(runtime: SdkRuntime) async {
        scheduled = false
        guard let appVersion = CodePlacement.appVersion(DeliveryClient.appVersion) else {
            failedAt = Date()
            Log.sdk.warning("placements not registered: the app version cannot be read")
            return
        }
        confirmed.formUnion(runtime.sentPlacements(appVersion: appVersion))
        let waiting = pending()
        guard !waiting.isEmpty else { return }
        let batch = Array(waiting.prefix(CodePlacement.maxPerRequest))
        let body = CodePlacement.body(platform: "ios", sdkVersion: SDKAds.version, appVersion: appVersion, placements: batch)
        if await post(runtime: runtime, body: body) {
            let fingerprints = batch.map(\.fingerprint)
            runtime.rememberPlacementsSent(appVersion: appVersion, fingerprints: fingerprints)
            confirmed.formUnion(fingerprints)
            if waiting.count > batch.count { schedule() }
        } else {
            failedAt = Date()
        }
    }

    nonisolated private static func post(runtime: SdkRuntime, body: [String: Any]) async -> Bool {
        do {
            let session = try await runtime.session()
            guard let host = URL(string: session.endpoint)?.host?.lowercased(),
                  let url = URL(string: session.endpoint + "/api/v1/sdk/placements") else { return false }
            let data = try JSONSerialization.data(withJSONObject: body)
            let response = try await SignedRequest.send(session: session, method: "POST", url: url, body: data, headers: ["Accept": "application/json"]) { headers in
                try await Http.postJson(url, body: data, headers: headers, maxBytes: 4_096, allowedHost: host, timeout: timeout)
            }
            if (200...299).contains(response.code) { return true }
            if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
            Log.sdk.warning("placements rejected: HTTP \(response.code)")
        } catch {
            Log.sdk.warning("placements not registered (\(String(describing: type(of: error)), privacy: .public)), will retry later")
        }
        return false
    }
}
