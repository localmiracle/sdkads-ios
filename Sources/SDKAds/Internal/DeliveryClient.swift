import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

struct AdFill: Equatable {
    let showUrl: URL
    let userId: String?
    /// The server's X-Request-Id of the answer, for the ad's SDK events.
    let requestId: String
    /// The `revenue` object of the answer, or 0 USD without one.
    let revenue: HouseRevenue
    /// Width to height of a native ad's main image, for the height of the card.
    let nativeImageRatio: Double
    /// An interactive ad: its rules, signed by the server for this delivery.
    var playable: PlayableSpec?
}

/// The server's answer for one slot. `fill` is set only for `.house`; `refreshSeconds` only for
/// a house banner whose placement refreshes. `serverFormat` is the placement's format from
/// X-Ad-Format, nil from an older server or without an answer. `fromServer` is false when the
/// server gave no decision (unreachable, timeout, an error or a foreign answer, a broken ad) and
/// the SDK fell back. `requestId` is the server's X-Request-Id, or one the SDK made without it.
struct DeliveryResult {
    let decision: AdDecision
    let requestId: String
    var fill: AdFill?
    var refreshSeconds: Int?
    var serverFormat: String?
    var fromServer: Bool
    /// X-Ad-Decision and X-No-Fill-Reason of the answer, for the debug panel and verbose logs.
    var decisionHeader: String?
    var noFillReason: String?
    /// The token of a `.network` decision, for the network's impression report.
    var networkToken: String?
    /// The viewer's country as the server saw it; picks the chain of networks.
    var geo: String?
    /// The ad of a network the chain asked directly, with a `.network` decision: the SDK shows it.
    var networkAd: NetworkAd?
    /// The networks of the chain were asked before this answer: they are not asked again.
    var networksAsked = false

    init(_ decision: AdDecision, requestId: String, fill: AdFill? = nil, refreshSeconds: Int? = nil, serverFormat: String? = nil, fromServer: Bool = true) {
        self.decision = decision
        self.requestId = requestId
        self.fill = fill
        self.refreshSeconds = refreshSeconds
        self.serverFormat = serverFormat
        self.fromServer = fromServer
    }
}

enum DeliveryClient {
    /// The SDK asks per slot while the app waits, so a slow answer must not hold the slot for long.
    private static let requestTimeout: TimeInterval = 4

    /// The app's version as the App Store shows it: placements can be on for some versions only.
    static let appVersion: String? = nonEmpty(Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String).map { String($0.prefix(64)) }

    /// Asks the server what to show in `placement`. Network failures throw; the caller falls back
    /// with `DeliveryDecision.fallback`. `offer` tells the server what Appodeal can do with the
    /// slot: when it cannot take it, the server answers with a campaign or nothing; in an auction
    /// placement its ready ad and predicted eCPM compete with our campaigns. The caller records a
    /// `.network` answer with its token once a network takes the slot. `runsChain`: the SDK knows the
    /// placements' chains from its config and runs them itself; without it the server treats the app
    /// as one that has only Appodeal. `offlineNetworkAllowed` decides a network fallback that is not
    /// the server's decision; false leaves the slot empty. `clientRequestId` is the request id
    /// when the answer has no X-Request-Id.
    static func request(
        runtime: SdkRuntime,
        placement: String,
        format: SlotFormat,
        clientRequestId: String,
        geo: String,
        userId: String?,
        pilotGroup: String?,
        offer: NetworkOffer,
        extraQuery: [(String, String)] = [],
        runsChain: Bool = false,
        offlineNetworkAllowed: @escaping () -> Bool = { true }
    ) async throws -> DeliveryResult {
        let call = try await get(
            runtime: runtime, path: "/api/v1/ad", placement: placement, geo: geo, userId: userId,
            pilotGroup: pilotGroup, extra: offer.queryParameters().map { ($0.name, $0.value) } + extraQuery + (runsChain ? [("chain", "1")] : []) + [("playable", "3")]
        )
        let response = call.response
        let serverFormat = TriggerSlot.adFormat(response.header(TriggerSlot.adFormatHeader))
        if let serverFormat { runtime.rememberFormat(placement: placement, format: serverFormat) }
        // A decision of the server itself: a success that carries a header only our server sends,
        // not an error page or a proxy's answer. Only then its every-N rule replaces the remembered one.
        let decided = (200...299).contains(response.code)
            && (response.header(DeliveryDecision.decisionHeader) != nil || response.header(TriggerSlot.adFormatHeader) != nil)
        if decided {
            TriggerCounters.rememberEveryN(placement: placement, TriggerEveryN.parse(response.header(TriggerEveryN.header)))
        }
        let viewerGeo = decided ? ViewerGeo.parse(response.header(ViewerGeo.header)) : nil
        runtime.rememberGeo(viewerGeo)
        // Only the server's own decision names the request; a proxy's answer gets the SDK's id.
        let requestId = (decided ? SdkEvent.requestId(header: response.header("X-Request-Id")) : nil) ?? clientRequestId
        let decisionHeader = DebugMask.headerValue(response.header(DeliveryDecision.decisionHeader))
        let noFillReason = DebugMask.headerValue(response.header("X-No-Fill-Reason"))
        func traced(_ result: DeliveryResult) -> DeliveryResult {
            var result = result
            result.decisionHeader = decisionHeader
            result.noFillReason = noFillReason
            result.geo = viewerGeo
            if result.decision == .network, decided {
                result.networkToken = DeliveryDecision.networkToken(response.header(DeliveryDecision.deliveryTokenHeader))
            }
            return result
        }
        let networkAvailable = offer.available
        var decision = DeliveryDecision.fromResponse(
            statusCode: response.code,
            decisionHeader: response.header(DeliveryDecision.decisionHeader),
            networkAvailable: networkAvailable
        )
        if decision == .network, !decided, !offlineNetworkAllowed() { decision = .none }
        guard decision == .house else { return traced(DeliveryResult(decision, requestId: requestId, serverFormat: serverFormat, fromServer: decided)) }
        guard let fill = houseFill(runtime: runtime, body: response.body, headerUserId: response.header("X-User-Id"), host: call.host, requestId: requestId) else {
            var fallback = DeliveryDecision.fallback(networkAvailable: networkAvailable)
            if fallback == .network, !offlineNetworkAllowed() { fallback = .none }
            if fallback == .network {
                Log.debug("fallback to Appodeal for \(placement): the house answer had no usable ad")
            }
            return traced(DeliveryResult(fallback, requestId: requestId, serverFormat: serverFormat, fromServer: false))
        }
        return traced(DeliveryResult(
            .house,
            requestId: requestId,
            fill: fill,
            refreshSeconds: DeliveryDecision.refreshSeconds(response.header(DeliveryDecision.refreshHeader)),
            serverFormat: serverFormat,
            fromServer: decided
        ))
    }

    /// Where the feed placement puts its ads for this user (GET /api/v1/feed). Nil when the
    /// placement is off for the user or the answer is not a usable layout; network failures throw.
    static func feed(runtime: SdkRuntime, placement: String, geo: String, userId: String?, pilotGroup: String?) async throws -> FeedLayout? {
        let response = try await get(runtime: runtime, path: "/api/v1/feed", placement: placement, geo: geo, userId: userId, pilotGroup: pilotGroup, extra: []).response
        guard response.code == 200 else { return nil }
        return FeedLayout.parse(response.body)
    }

    /// The creative a placement would show now (GET /api/v1/ad?preload=1). The server records
    /// nothing and counts no trigger for it.
    static func preload(runtime: SdkRuntime, placement: String, pilotGroup: String?, offer: NetworkOffer) async throws -> (url: URL, type: String, raw: String)? {
        var extra = offer.queryParameters().map { ($0.name, $0.value) }
        extra.append(("preload", "1"))
        let call = try await get(runtime: runtime, path: "/api/v1/ad", placement: placement, geo: "", userId: nil, pilotGroup: pilotGroup, extra: extra)
        if let serverFormat = TriggerSlot.adFormat(call.response.header(TriggerSlot.adFormatHeader)) {
            runtime.rememberFormat(placement: placement, format: serverFormat)
        }
        return PreloadAnswer.creative(statusCode: call.response.code, body: call.response.body)
    }

    /// GET on the delivery host with the slot's query (user, device, app version, pilot group,
    /// consent and screen context) and the delivery token.
    private static func get(
        runtime: SdkRuntime,
        path: String,
        placement: String,
        geo: String,
        userId: String?,
        pilotGroup: String?,
        extra: [(String, String)]
    ) async throws -> (response: HttpResponse, host: String) {
        let session = try await runtime.session()
        let deviceId = runtime.deviceId()
        let resolvedUser = nonEmpty(userId) ?? runtime.rememberedUserId()
        var query: [(String, String)] = [("placement", placement)]
        if let geo = nonEmpty(geo) { query.append(("geo", geo)) }
        if let resolvedUser { query.append(("user_id", resolvedUser)) }
        query.append(("device_id", deviceId))
        if let appVersion { query.append(("app_version", appVersion)) }
        if let pilotGroup { query.append(("pilot_group", pilotGroup)) }
        query.append(contentsOf: extra)
        // Part of the signed query; never test=0.
        if runtime.config.testMode { query.append(TestMode.queryParameter) }
        query.append(contentsOf: ViewerState.queryParameters())

        guard let endpoint = URL(string: session.endpoint), let host = endpoint.host?.lowercased(),
              let url = URL(string: session.endpoint + path + "?" + QueryString.encode(query)) else {
            throw HttpError.unexpectedHost
        }
        let response = try await SignedRequest.send(
            session: session, method: "GET", url: url, query: query, headers: ["Accept": "application/json", "X-Device-Id": deviceId]
        ) { headers in
            try await Http.get(url, headers: headers, maxBytes: 65_536, allowedHost: host, timeout: requestTimeout, followRedirects: false)
        }
        if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
        runtime.persistUserId(response.header("X-User-Id"))
        return (response, host)
    }

    /// The ad from a 200 answer, if its show_url is HTTPS on the delivery host itself.
    private static func houseFill(runtime: SdkRuntime, body: Data, headerUserId: String?, host: String, requestId: String) -> AdFill? {
        guard let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any] else { return nil }
        let bodyUserId = nonEmpty(json["user_id"] as? String)
        runtime.persistUserId(bodyUserId ?? headerUserId)
        guard let raw = nonEmpty(json["show_url"] as? String), let url = URL(string: raw),
              url.scheme?.lowercased() == "https", url.host?.lowercased() == host, Http.hasDefaultPort(url) else {
            return nil
        }
        var playable: PlayableSpec?
        if let envelope = json["interactive_spec"], !(envelope is NSNull) {
            // A game whose rules are not signed by our server is not shown.
            playable = (envelope as? [String: Any]).flatMap { try? JSONSerialization.data(withJSONObject: $0) }.flatMap {
                PlayableSpecVerifier.verify(envelope: $0, publicKey: runtime.config.publicKey, deliveryId: json["delivery_id"] as? String ?? "")
            }
            guard playable != nil else {
                Log.sdk.warning("interactive ad refused: its rules are not signed by the server")
                return nil
            }
        }
        let imageRatio = BannerSlot.parseImageRatio((json["native"] as? [String: Any])?["image_ratio"] as? Double)
        return AdFill(
            showUrl: url, userId: bodyUserId, requestId: requestId, revenue: HouseRevenue.parse(json["revenue"]), nativeImageRatio: imageRatio,
            playable: playable
        )
    }
}

enum QueryString {
    /// Unreserved characters of RFC 3986, ASCII only; everything else is percent-encoded.
    private static let unreserved = CharacterSet(charactersIn: "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789-._~")

    static func encode(_ pairs: [(String, String)]) -> String {
        pairs.map { escape($0.0) + "=" + escape($0.1) }.joined(separator: "&")
    }

    static func escape(_ value: String) -> String {
        value.addingPercentEncoding(withAllowedCharacters: unreserved) ?? ""
    }
}
