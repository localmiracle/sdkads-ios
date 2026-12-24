import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The authentication headers of a call to the SDK Ads server (ТЗ 9.3): signed with the config's
/// access token, which is not sent. A config without an app id cannot be signed; it then sends
/// the token as before. Called where the request is built, never on the main thread.
enum SignedRequest {
    private static let vpnCacheTime: TimeInterval = 10
    private static let lock = NSLock()
    private static var vpnCache: (value: Bool, at: TimeInterval)?
    private static let clock = SigningClock()

    static var isSimulator: Bool {
        #if targetEnvironment(simulator)
        return true
        #else
        return false
        #endif
    }

    private static func headers(session: BootstrapDocument, method: String, url: URL, query: [(String, String)] = [], body: Data = Data()) -> [String: String] {
        guard !session.appId.isEmpty else { return ["X-Bootstrap-Token": session.accessToken] }
        return RequestSigning.headers(
            appId: session.appId,
            key: session.accessToken,
            method: method,
            path: url.path,
            query: query,
            body: body,
            time: clock.signingTime(now: Date()),
            nonce: RequestSigning.nonce(),
            emulator: isSimulator,
            vpn: vpnActive()
        )
    }

    /// Sends a request with the signed headers and `headers`. When the server refuses the
    /// signature's time (401 with its own time), the clock offset is taken and the request is
    /// signed and sent once more. `perform` must not follow redirects: headers signed for one URL
    /// never go to another, and a redirect answer throws `HttpError.redirected` (no signed
    /// endpoint redirects).
    static func send(
        session: BootstrapDocument,
        method: String,
        url: URL,
        query: [(String, String)] = [],
        body: Data = Data(),
        headers: [String: String],
        _ perform: ([String: String]) async throws -> HttpResponse
    ) async throws -> HttpResponse {
        let first = try notRedirected(await perform(self.headers(session: session, method: method, url: url, query: query, body: body).merging(headers) { $1 }))
        guard first.code == 401, !session.appId.isEmpty,
              clock.adjust(serverTime: first.header(SigningClock.serverTimeHeader), now: Date()) else { return first }
        Log.sdk.info("device clock differs from the server's; request signed again with the server's time")
        return try notRedirected(await perform(self.headers(session: session, method: method, url: url, query: query, body: body).merging(headers) { $1 }))
    }

    private static func notRedirected(_ response: HttpResponse) throws -> HttpResponse {
        // 304 is an answer: what the caller already has is still current.
        guard response.code == 304 || !(300...399).contains(response.code) else { throw HttpError.redirected }
        return response
    }

    /// A 401 that refused the access token itself, not the signature's time: only then the
    /// config is downloaded again.
    static func tokenRefused(_ response: HttpResponse) -> Bool {
        response.code == 401 && response.header(SigningClock.serverTimeHeader) == nil
    }

    /// From the system proxy settings, read at most every 10 s.
    private static func vpnActive() -> Bool {
        let now = ProcessInfo.processInfo.systemUptime
        lock.lock()
        if let vpnCache, now - vpnCache.at >= 0, now - vpnCache.at < vpnCacheTime {
            lock.unlock()
            return vpnCache.value
        }
        lock.unlock()
        let settings = CFNetworkCopySystemProxySettings()?.takeRetainedValue() as? [String: Any]
        let scoped = (settings?["__SCOPED__"] as? [String: Any]).map { Array($0.keys) } ?? []
        let value = VpnInterfaces.active(scopedInterfaces: scoped)
        lock.lock()
        vpnCache = (value, now)
        lock.unlock()
        return value
    }
}
