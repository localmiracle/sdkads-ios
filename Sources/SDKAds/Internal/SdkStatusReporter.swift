import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// Tells the server how SDK Ads is built into the app (POST /api/v1/sdk-status): the SDK version,
/// whether Appodeal is there and which ad networks it has. The admin shows it next to the app.
///
/// The status is taken when SDK Ads is initialized (ТЗ 3.1), so an app that never asks for an ad
/// still tells whether Appodeal is in the build. Appodeal initializes in the background and lists
/// its ad networks only after that: if it is still initializing, it is given `settle`, and if it
/// was not ready by then either, the status is taken once more at the first ad request after it is
/// ready. An unchanged status is sent at most once a day per install; a failed send is retried on
/// the next launch.
@MainActor
enum SdkStatusReporter {
    nonisolated private static let timeout: TimeInterval = 10
    nonisolated private static let resendAfter: TimeInterval = 24 * 60 * 60
    /// How long Appodeal is given to initialize before a status without its networks is sent.
    nonisolated private static let settle: TimeInterval = 10

    /// A status was taken in this process.
    private static var taken = false
    /// A final status was taken: without Appodeal, or with Appodeal initialized.
    private static var final = false

    /// Call from `SDKAds.initialize`.
    static func atLaunch(runtime: SdkRuntime) {
        if !AppodealProbe.present() || AppodealProbe.initializedForAny() {
            report(runtime: runtime)
            return
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: UInt64(settle * 1_000_000_000))
            report(runtime: runtime)
        }
    }

    static func report(runtime: SdkRuntime) {
        if final { return }
        let present = AppodealProbe.present()
        let initialized = present && AppodealProbe.initializedForAny()
        if !present || initialized {
            final = true
        } else if taken {
            return
        }
        taken = true
        let status: SdkStatus
        do {
            status = try SdkStatus.create(
                sdkVersion: SDKAds.version,
                appodealPresent: present,
                appodealVersion: present ? AppodealProbe.version() : nil,
                appodealNetworks: initialized ? AppodealProbe.networks() : [],
                appodealInitialized: initialized,
                adapters: DirectNetworks.present()
            )
        } catch {
            Log.sdk.warning("SDK status not sent: \(String(describing: error), privacy: .public)")
            return
        }
        Task.detached { await send(runtime: runtime, status: status) }
    }

    nonisolated private static func send(runtime: SdkRuntime, status: SdkStatus) async {
        let fingerprint = status.fingerprint()
        let now = Date()
        if runtime.statusSentRecently(fingerprint: fingerprint, now: now, maxAge: resendAfter) { return }
        do {
            let session = try await runtime.session()
            guard let host = URL(string: session.endpoint)?.host?.lowercased(),
                  let url = URL(string: session.endpoint + "/api/v1/sdk-status") else { return }
            let body = try JSONSerialization.data(withJSONObject: status.fields())
            let response = try await SignedRequest.send(session: session, method: "POST", url: url, body: body, headers: ["Accept": "application/json"]) { headers in
                try await Http.postJson(url, body: body, headers: headers, maxBytes: 4_096, allowedHost: host, timeout: timeout)
            }
            if (200...299).contains(response.code) {
                runtime.rememberStatusSent(fingerprint: fingerprint, now: now)
            } else {
                if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
                Log.sdk.warning("SDK status rejected: HTTP \(response.code)")
            }
        } catch {
            Log.sdk.warning("SDK status not sent (\(String(describing: type(of: error)), privacy: .public)), will retry on the next launch")
        }
    }
}
