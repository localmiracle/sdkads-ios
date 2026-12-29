import AppTrackingTransparency
import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// SDK Ads for iOS: banners, interstitials and rewarded ads from SDK Ads campaigns, next to Appodeal.
public enum SDKAds {
    /// Version reported by this build in SDK requests and the playable ad container.
    public static let version = "0.10.1"

    private static let lock = NSLock()
    private static var runtime: SdkRuntime?
    private static var pilotGroup: String?

    /// Initializes SDK Ads from sdkads.json in the app bundle (from the SDK Ads admin).
    /// Logs and does nothing if the file is missing or invalid. Calling it again only updates `userId`.
    public static func initialize(userId: String? = nil) {
        if let existing = currentRuntime() {
            existing.persistUserId(userId)
            return
        }
        guard let config = StartupTime.measure("reading sdkads.json", { AssetConfig.read() }) else {
            Log.sdk.warning("sdkads.json is missing from the app bundle; call SDKAds.initialize(config:)")
            return
        }
        do {
            try initialize(config: config, userId: userId)
        } catch {
            Log.sdk.error("SDK Ads not initialized: \(String(describing: error), privacy: .public)")
        }
    }

    /// Initializes SDK Ads with values from the SDK Ads admin. Throws `SDKAdsConfigError` if a value
    /// is invalid or `bundleId` is not this app's bundle identifier. Calling it again only updates
    /// `userId`. The signed config is downloaded in the background.
    public static func initialize(config: SDKAdsConfig, userId: String? = nil) throws {
        try StartupTime.measure("initialize") { try start(config: config, userId: userId) }
    }

    private static func start(config: SDKAdsConfig, userId: String?) throws {
        let normalized = try config.normalized()
        // The signed config names the app it was made for; a config of another app is refused.
        if let bundleId = Bundle.main.bundleIdentifier, bundleId != normalized.bundleId {
            throw SDKAdsConfigError("bundleId \(normalized.bundleId) is not this app (\(bundleId))")
        }
        let created: SdkRuntime
        lock.lock()
        if let existing = runtime {
            lock.unlock()
            existing.persistUserId(userId)
            return
        }
        created = SdkRuntime(config: normalized)
        runtime = created
        lock.unlock()

        created.persistUserId(userId)
        if normalized.testMode {
            Log.setVerbose(true)
            Log.sdk.warning("SDK Ads test mode is ON: impressions are not billed")
        }
        Log.debug("initialized: config \(normalized.configId), bundle \(normalized.bundleId), test mode \(normalized.testMode)")
        Task { @MainActor in
            // This part runs on the main thread too, so it counts as the start (ТЗ 10.2).
            StartupTime.measure("the start on the main thread") {
                PlacementRegistrar.attach(created)
                FullscreenGate.start()
                EventLog.shared.start()
                created.appConfig.start()
                PlayableShows.shared.attach(created)
                SdkStatusReporter.atLaunch(runtime: created)
            }
        }
        Task.detached {
            do {
                _ = try await created.session()
                created.appConfig.refresh(reason: "init")
            } catch {
                Log.sdk.warning("signed config not loaded yet (\(String(describing: error), privacy: .public)); will retry at the first ad request")
            }
        }
    }

    /// Placements of this build, banners and trigger points, including the ones not switched on
    /// yet (ТЗ 4.2). Call once at startup, before or after `initialize`. At the first launch of each
    /// build the SDK registers them on the server; new ones appear in the admin switched off.
    @MainActor
    public static func declarePlacements(_ placements: [SDKAdsPlacement]) {
        PlacementRegistrar.declare(placements.map(\.code))
    }

    /// Appodeal app key of this app from the SDK Ads config (set in the SDK Ads admin), for
    /// Appodeal.initialize(withApiKey:types:). Nil before SDK Ads is initialized or if the admin has no key.
    public static var appodealAppKey: String? {
        currentRuntime()?.config.appodealAppKey
    }

    public static func setUserId(_ userId: String) {
        currentRuntime()?.persistUserId(userId)
    }

    /// Paying subscriber (ad-free). With the app's setting "Подписчики без рекламы" on (the default)
    /// the server shows such a user nothing, the slot is not handed to Appodeal either, and
    /// without an answer from the server the slot stays empty. Kept on the device until changed;
    /// call it whenever the subscription state is known, for example at every start.
    public static func setUser(premium: Bool) {
        ViewerState.setPremium(premium)
    }

    /// The user's answer to the consent dialogs (ТЗ 10.3), when the app asks itself: true means the
    /// user agreed to personalised ads under that law, false refused, nil not asked. With Google
    /// UMP or another IAB TCF v2 consent tool there is nothing to call for GDPR and CCPA: the SDK
    /// reads the values the tool stores. Pass the same answers to Appodeal, which has its own API.
    ///
    /// Without consent the SDK does not read the IDFA and the server serves the request
    /// non-personalised. In Brazil (LGPD) that is the case until `lgpd` is true.
    public static func setConsent(gdpr: Bool? = nil, ccpa: Bool? = nil, lgpd: Bool? = nil) {
        ViewerState.setConsent(gdpr: gdpr, ccpa: ccpa, lgpd: lgpd)
    }

    /// The user is a child (COPPA): ads are never personalised and the IDFA is not read.
    public static func setChildDirected(_ childDirected: Bool) {
        ViewerState.setChildDirected(childDirected)
    }

    /// Where the user is now, for contextual targeting (ТЗ 10.1): the screen, the league and the
    /// team, and whether the match is live. Keys of letters, digits and _ . : -, up to 64; any
    /// other value is not sent. Call when the screen changes; nil clears a field.
    public static func setContext(screen: String? = nil, league: String? = nil, team: String? = nil, live: Bool? = nil) {
        ViewerState.setScreen(ScreenContext(screen: screen, league: league, team: team, live: live))
    }

    /// What is on the screen now, in the app's own parameters: "genre": "puzzle", "section": "news",
    /// "league": "BRA1". A campaign may be shown only for some of their values. The keys are lowercase
    /// letters, digits and _, up to 32; the values as in the other setContext; up to 10 parameters,
    /// anything else is not sent. Every call replaces the whole context, an empty dictionary clears it.
    public static func setContext(_ values: [String: String]) {
        ViewerState.setScreen(ScreenContext(parameters: values))
    }

    /// Shows the App Tracking Transparency prompt (ТЗ 10.4) once, if the user has not answered
    /// yet, and calls `completion` on the main thread with whether tracking is allowed. The SDK
    /// reads the IDFA only after "Allow". Call it when the app is active, after your own consent
    /// dialog. The app's Info.plist must have NSUserTrackingUsageDescription; without it iOS would
    /// stop the app, so the SDK then does not ask and answers false.
    @MainActor
    public static func requestTrackingAuthorization(completion: (@MainActor (Bool) -> Void)? = nil) {
        let description = Bundle.main.object(forInfoDictionaryKey: "NSUserTrackingUsageDescription") as? String
        guard let description, !description.isEmpty else {
            Log.sdk.warning("NSUserTrackingUsageDescription is missing from Info.plist; the tracking prompt is not shown")
            completion?(false)
            return
        }
        ATTrackingManager.requestTrackingAuthorization { status in
            Task { @MainActor in completion?(status == .authorized) }
        }
    }

    /// What happens to interactive ads, games shown by `showRewarded`. Set it at every start of the app:
    /// a reward whose confirmation came after the ad was closed is given here. One listener, which the
    /// SDK keeps; nil removes it. Without one the app learns of the reward from `.finished` only.
    @MainActor
    public static func setInteractiveListener(_ listener: SDKAdsInteractiveListener?) {
        PlayableShows.shared.listen(listener)
    }

    /// The player has the reward with this `SDKAdsReward.id`. Needed with `setInteractiveListener`: a
    /// reward that is not confirmed comes again at the next start.
    public static func confirmReward(_ rewardId: String) {
        PlayableShows.shared.confirm(rewardId)
    }

    /// Pilot group of this user, for example from Firebase Remote Config: 1-32 lowercase
    /// letters, digits or underscores. Sent with every ad request and with network impressions
    /// reported without a delivery token. Nil clears it; an invalid value is ignored and clears it.
    public static func setPilotGroup(_ group: String?) {
        let normalized = PilotGroup.normalize(group)
        if group != nil, normalized == nil {
            Log.sdk.warning("pilot group ignored: use 1-32 lowercase letters, digits or underscores")
        }
        lock.lock()
        pilotGroup = normalized
        lock.unlock()
    }

    /// Logs every impression with its revenue to Firebase Analytics as `custom_ad_impression`
    /// (ТЗ 5.4), when Firebase is in the app: SDK Ads ads at the campaign's rate, and the
    /// network's impressions reported with `reportNetworkImpression`. On by default; any thread,
    /// before or after `initialize`. The SDK never logs `ad_impression`.
    public static func setFirebaseAdRevenue(_ enabled: Bool) {
        FirebaseAdRevenue.setEnabled(enabled)
    }

    /// Verbose logs (ТЗ 10.2): os_log debug lines, category SDKAds, for each ad request and source
    /// attempt, each hand-off to Appodeal, the SDK events and their batches, the signed config
    /// and consent changes. Never tokens, signatures, the advertising id or the full Appodeal key.
    /// Off by default, on in test mode; any thread, before or after `initialize`.
    public static func setVerboseLogging(_ enabled: Bool) {
        Log.setVerbose(enabled)
    }

    /// Shows the debug panel (ТЗ 10.2) over `viewController`: the SDK's config, every placement
    /// of this run with its chain and last request, and the last 50 SDK events. Works in any
    /// build; the app decides when to open it, for example from a hidden gesture. The panel only
    /// reads what the SDK has in memory and makes no network call.
    @MainActor
    public static func presentDebugPanel(from viewController: UIViewController) {
        var host = viewController
        while let presented = host.presentedViewController, !presented.isBeingDismissed { host = presented }
        host.present(DebugPanelViewController.inNavigation(), animated: true)
    }

    /// Reports one impression served by the app's ad network with its revenue, from Appodeal's
    /// AppodealAdRevenueDelegate. Call it once per network impression, never for SDK Ads
    /// impressions. `placement` is the SDK Ads placement key of the slot; the impression is tied
    /// to the latest "network" answer for that placement, or reported with the pilot group if
    /// there was none (for example in a control group that does not ask SDK Ads).
    /// Only USD revenue between 0 and 10 per impression is accepted. Sending happens in the background.
    ///
    /// `networkName` is the ad network that won Appodeal's auction (`AppodealAdRevenue.networkName`,
    /// for example unity_ads) and `demandSource` the demand source behind it
    /// (`AppodealAdRevenue.demandSource`). Both are optional; a value the server would refuse is
    /// dropped with a log line, and the impression is still sent.
    public static func reportNetworkImpression(
        placement: String,
        revenue: Double,
        currency: String = "USD",
        precision: String? = nil,
        networkName: String? = nil,
        demandSource: String? = nil
    ) {
        guard let sdk = currentRuntime() else {
            Log.sdk.warning("network impression dropped: SDK Ads is not initialized")
            return
        }
        let key = placement.trimmingCharacters(in: .whitespacesAndNewlines)
        let impression: NetworkImpression
        do {
            impression = try NetworkImpression.create(
                eventId: UUID().uuidString.lowercased(),
                placement: key,
                deliveryToken: sdk.networkTokens.current(placement: key),
                pilotGroup: currentPilotGroup(),
                revenue: revenue,
                currency: currency,
                precision: precision,
                networkName: networkName,
                demandSource: demandSource
            )
        } catch {
            Log.sdk.warning("network impression dropped: \(String(describing: error), privacy: .public)")
            return
        }
        if networkName != nil, impression.networkName == nil {
            Log.sdk.warning("network name ignored: use up to 48 letters, digits, spaces, dots, dashes, underscores or brackets")
        }
        if demandSource != nil, impression.demandSource == nil {
            Log.sdk.warning("demand source ignored: use up to 64 letters, digits, spaces or . _ : / ( ) -")
        }
        let format = sdk.rememberedFormat(placement: key)?.format
        NetworkEvents.report(runtime: sdk, impression: impression)
        SdkEventsReporter.networkImpression(impression, format: format)
        FirebaseAdRevenue.network(impression, networkName: networkName, format: format)
    }

    /// Shows an SDK Ads interstitial over `viewController`. Empty `placement` means the interstitial
    /// placement from the SDK Ads config. `completion` is called once, on the main thread, after the
    /// ad screen is gone: on `.network` show Appodeal's interstitial in this slot.
    ///
    /// No full-screen ad the user does not expect (ТЗ 10.3): the result is `.noFill`, with a log
    /// line, when `viewController` is not on screen or is going away, already presents something
    /// (pass the screen on top), another SDK Ads full-screen ad is up, or the app became active
    /// less than 10 s ago. Rewarded and app open ads follow the same rules except the 10 s one.
    @MainActor
    public static func showInterstitial(
        from viewController: UIViewController,
        placement: String = "",
        geo: String = "",
        userId: String? = nil,
        completion: @escaping (SDKAdsShowResult) -> Void
    ) {
        showFullscreen(from: viewController, placement: placement, geo: geo, userId: userId, format: .interstitial, afterNetworkNoFill: false, completion: completion)
    }

    /// Shows an SDK Ads rewarded ad. Grant the reward only on `.finished(rewarded: true, ...)`.
    @MainActor
    public static func showRewarded(
        from viewController: UIViewController,
        placement: String = "",
        geo: String = "",
        userId: String? = nil,
        completion: @escaping (SDKAdsShowResult) -> Void
    ) {
        showFullscreen(from: viewController, placement: placement, geo: geo, userId: userId, format: .rewarded, afterNetworkNoFill: false, completion: completion)
    }

    /// App open ad (ТЗ 2): a full-screen ad at a point the app chooses when it starts or comes back
    /// from the background, for example while its own loading screen is up. Store policies do not
    /// allow a full-screen ad the user does not expect, so call it only where the app waits anyway.
    /// Appodeal has no app open ad: without an SDK Ads campaign it comes from a network asked
    /// directly (AdMob), if the placement's chain has one, else the result is `.noFill`.
    @MainActor
    public static func showAppOpen(
        from viewController: UIViewController,
        placement: String,
        geo: String = "",
        userId: String? = nil,
        completion: @escaping (SDKAdsShowResult) -> Void
    ) {
        showFullscreen(from: viewController, placement: placement, geo: geo, userId: userId, format: .appOpen, afterNetworkNoFill: false, completion: completion)
    }

    /// Shows an SDK Ads interstitial in a slot that was handed to the app's ad network
    /// (`.network`) when that network had no ad for it, for example from Appodeal's
    /// interstitialDidFailToLoadAd or when Appodeal.isReadyForShow(with: .interstitial) is false.
    /// The result is `.finished` or `.noFill`, never `.network`.
    @MainActor
    public static func showInterstitialAfterNetworkNoFill(
        from viewController: UIViewController,
        placement: String = "",
        geo: String = "",
        userId: String? = nil,
        completion: @escaping (SDKAdsShowResult) -> Void
    ) {
        showFullscreen(from: viewController, placement: placement, geo: geo, userId: userId, format: .interstitial, afterNetworkNoFill: true, completion: completion)
    }

    /// Like `showInterstitialAfterNetworkNoFill`, for a rewarded slot.
    @MainActor
    public static func showRewardedAfterNetworkNoFill(
        from viewController: UIViewController,
        placement: String = "",
        geo: String = "",
        userId: String? = nil,
        completion: @escaping (SDKAdsShowResult) -> Void
    ) {
        showFullscreen(from: viewController, placement: placement, geo: geo, userId: userId, format: .rewarded, afterNetworkNoFill: true, completion: completion)
    }

    /// A point of the scenario that may show a full-screen ad (ТЗ 4.1), for example
    /// `SDKAds.trigger("after_match_close", from: self)`. The app does not choose the format: the
    /// placement's format on the server does. An SDK Ads interstitial or app open ad is shown over
    /// `viewController`. A rewarded or embedded placement shows nothing from a trigger, neither an
    /// SDK Ads ad nor the network: a rewarded ad needs the user's own request.
    ///
    /// `completion` is called once on the main thread: on `.network(placement:format:)` show
    /// Appodeal in that format (interstitial only, Appodeal has no app open ad). When the placement
    /// is off or its frequency limit is reached the
    /// result is `.noFill` and nothing happens. The rules of `showInterstitial` against unexpected
    /// full-screen ads apply. Declare the point with `SDKAdsPlacement.trigger` so the first call
    /// asks Appodeal about the right ad type; later calls use the format the server named.
    @MainActor
    public static func trigger(
        _ placement: String,
        from viewController: UIViewController,
        geo: String = "",
        userId: String? = nil,
        completion: ((SDKAdsTriggerResult) -> Void)? = nil
    ) {
        guard let key = nonEmpty(placement) else {
            Log.sdk.warning("trigger without a placement key: nothing to show")
            DispatchQueue.main.async { completion?(.noFill) }
            return
        }
        let done: (SDKAdsTriggerResult) -> Void = { result in
            if case .noFill = result {} else { TriggerCounters.shown(placement: key) }
            completion?(result)
        }
        // Without SDK Ads there is no config, and without a config every slot is off (ТЗ 4.4).
        guard let sdk = currentRuntime() else {
            Log.sdk.info("trigger \(key, privacy: .public) skipped: SDK Ads is not initialized")
            DispatchQueue.main.async { completion?(.noFill) }
            return
        }
        // The kill switch or the placement off in the SDK config: nothing, and no trigger counted.
        guard ConfigRules.gate(sdk.appConfig.current(), placement: key) == .ask else {
            Log.debug("trigger \(key) skipped: ads are off for it in the SDK config")
            sdk.appConfig.refreshIfStale()
            DispatchQueue.main.async { done(.noFill) }
            return
        }
        let guess = formatGuess(runtime: sdk, placement: key)
        // A placement known to be rewarded or embedded: nothing to show, so nothing to ask.
        guard TriggerSlot.showable(guess.format), let requested = SDKAdsPlacement.TriggerFormat(serverName: guess.format) else {
            Log.sdk.info("trigger \(key, privacy: .public) skipped: a \(guess.format, privacy: .public) placement is not shown from a trigger point")
            DispatchQueue.main.async { done(.noFill) }
            return
        }
        if let refusal = FullscreenGate.refusal(format: guess.known ? requested.slot : nil, host: viewController, checkFocus: false) {
            Log.sdk.info("trigger \(key, privacy: .public) skipped: \(refusal.reason, privacy: .public)")
            DispatchQueue.main.async { done(.noFill) }
            return
        }
        // The local copy of the server's trigger count (ТЗ 6.3), as the server counts: calls that
        // passed the checks above. A show starts it again; without the server's decision the
        // "every N-th trigger" rule is applied with it.
        let triggersBefore = TriggerCounters.countTrigger(placement: key)
        let offlineAllowed = {
            TriggerCounters.offlineAllows(placement: key, triggersBefore: triggersBefore, configEveryN: sdk.appConfig.current()?.placements[key]?.everyN)
        }
        SlotDecisions.resolve(
            runtime: sdk, placement: key, format: requested.slot, geo: geo, userId: userId,
            afterNetworkNoFill: false, extraQuery: [TriggerSlot.triggerQuery], offlineNetworkAllowed: offlineAllowed,
            isWanted: { [weak viewController] in viewController.map { FullscreenGate.refusal(format: nil, host: $0, checkFocus: false) == nil } ?? false }
        ) { [weak viewController] result in
            guard let host = viewController, result.decision != .none else {
                result.networkAd?.release()
                done(.noFill)
                return
            }
            if result.decision == .house, let fill = result.fill {
                guard let shown = TriggerSlot.houseFormat(answered: result.serverFormat, requested: requested.serverName).flatMap(SDKAdsPlacement.TriggerFormat.init(serverName:)) else {
                    Log.sdk.warning("trigger \(key, privacy: .public): a \(result.serverFormat ?? requested.serverName, privacy: .public) ad is not shown from a trigger point")
                    done(.noFill)
                    return
                }
                if let refusal = FullscreenGate.refusal(format: shown.slot, host: host, checkFocus: true) {
                    Log.sdk.info("trigger \(key, privacy: .public) not shown: \(refusal.reason, privacy: .public)")
                    done(.noFill)
                    return
                }
                let screen = FullscreenAdViewController(showUrl: fill.showUrl, requestId: fill.requestId, revenue: fill.revenue, placement: key, format: shown.slot, networkAllowed: !result.networksAsked, playable: fill.playable) { outcome in
                    done(SDKAdsTriggerResult(outcome, format: shown))
                }
                screen.host = host
                host.present(screen, animated: true)
                return
            }
            // Never a rewarded or embedded slot, and the server may name another format than the
            // one Appodeal was asked about.
            guard let network = TriggerSlot.networkFormat(answered: result.serverFormat, requested: requested.serverName)
                .flatMap(SDKAdsPlacement.TriggerFormat.init(serverName:)),
                result.networkAd != nil || AppodealProbe.canServe(network.slot) else {
                result.networkAd?.release()
                done(.noFill)
                return
            }
            if let refusal = FullscreenGate.refusal(format: network.slot, host: host, checkFocus: true) {
                Log.sdk.info("trigger \(key, privacy: .public) not handed to the network: \(refusal.reason, privacy: .public)")
                result.networkAd?.release()
                done(.noFill)
                return
            }
            if let ad = result.networkAd {
                ad.show(from: host) { done(SDKAdsTriggerResult($0, format: network)) }
                return
            }
            done(.network(placement: key, format: network))
        }
    }

    /// Loads the placement's ad ahead. For a full-screen placement whose chain asks a network
    /// directly (AdMob) that network's ad is loaded and kept for up to an hour. For our campaigns it
    /// downloads in the background the creative the placement would show now (ТЗ 5.2, 10.2) into
    /// the SDK's creative cache, so the ad is ready when its slot comes: call it a little before,
    /// for example when a match card opens. Any placement: full-screen, banner or feed (a feed
    /// calls it itself once its layout has loaded). Nothing is shown or counted. Only an image,
    /// GIF or video file is downloaded, a video only on Wi-Fi or another unmetered network. One
    /// preload per placement at a time and at most one per minute; errors are only logged.
    @MainActor
    public static func preload(_ placement: String) {
        guard let key = nonEmpty(placement) else { return }
        guard let sdk = currentRuntime() else {
            Log.sdk.info("preload for \(key, privacy: .public) skipped: SDK Ads is not initialized")
            return
        }
        guard ConfigRules.gate(sdk.appConfig.current(), placement: key) == .ask else {
            Log.debug("preload for \(key) skipped: ads are off for it in the SDK config")
            return
        }
        let guess = formatGuess(runtime: sdk, placement: key)
        let format = SlotFormat.allCases.first { $0.serverName == guess.format } ?? .interstitial
        CreativePreloader.preload(runtime: sdk, placement: key, format: format)
    }

    // MARK: Internal

    static func currentRuntime() -> SdkRuntime? {
        lock.lock()
        defer { lock.unlock() }
        return runtime
    }

    /// Test mode of the initialized SDK; off before `initialize`.
    static func testMode() -> Bool {
        currentRuntime()?.config.testMode ?? false
    }

    /// The format a trigger point asks about: the server's last X-Ad-Format, else the format in
    /// the SDK config, else what the app declared.
    @MainActor
    private static func formatGuess(runtime: SdkRuntime, placement: String) -> (format: String, known: Bool) {
        let remembered = runtime.rememberedFormat(placement: placement)
        let configured = runtime.appConfig.current()?.placements[placement]?.format
        return TriggerSlot.requestFormat(
            remembered: remembered?.format ?? configured,
            // The config is current: its format is never stale.
            rememberedAge: remembered != nil ? remembered?.age : 0,
            declared: PlacementRegistrar.declaredTriggerFormats(placement)
        )
    }

    static func currentPilotGroup() -> String? {
        lock.lock()
        defer { lock.unlock() }
        return pilotGroup
    }

    @MainActor
    private static func showFullscreen(
        from viewController: UIViewController,
        placement: String,
        geo: String,
        userId: String?,
        format: SlotFormat,
        afterNetworkNoFill: Bool,
        completion: @escaping (SDKAdsShowResult) -> Void
    ) {
        let sdk = currentRuntime()
        // The SDK Ads config names the interstitial and rewarded placements; app open needs its key.
        let configured: String?
        switch format {
        case .rewarded: configured = sdk?.config.rewardedPlacement
        case .interstitial: configured = sdk?.config.interstitialPlacement
        default: configured = nil
        }
        let label = nonEmpty(placement) ?? configured ?? format.name
        if afterNetworkNoFill, let key = nonEmpty(placement) ?? configured {
            SdkEventsReporter.networkNoFill(placement: key, format: format)
        }
        // A full-screen show restarts the every-N count of its placement, as on the server.
        let counted = nonEmpty(placement) ?? configured
        let completion: (SDKAdsShowResult) -> Void = { result in
            if let counted, result != .noFill { TriggerCounters.shown(placement: counted) }
            completion(result)
        }
        if let refusal = FullscreenGate.refusal(format: format, host: viewController, checkFocus: false) {
            Log.sdk.info("\(format.name, privacy: .public) \(label, privacy: .public) skipped: \(refusal.reason, privacy: .public)")
            DispatchQueue.main.async { completion(.noFill) }
            return
        }
        // Without SDK Ads or a placement key there is no config for the slot: it is off (ТЗ 4.4).
        guard let sdk, let key = nonEmpty(placement) ?? configured else {
            Log.sdk.info("\(format.name, privacy: .public) \(label, privacy: .public) skipped: \(sdk == nil ? "SDK Ads is not initialized" : "no placement key", privacy: .public)")
            DispatchQueue.main.async { completion(.noFill) }
            return
        }
        SlotDecisions.resolve(
            runtime: sdk, placement: key, format: format, geo: geo, userId: userId, afterNetworkNoFill: afterNetworkNoFill,
            isWanted: { [weak viewController] in viewController.map { FullscreenGate.refusal(format: nil, host: $0, checkFocus: false) == nil } ?? false }
        ) { [weak viewController] result in
            guard let host = viewController else {
                result.networkAd?.release()
                completion(.noFill)
                return
            }
            if result.decision == .none || (afterNetworkNoFill && result.fill == nil) {
                completion(.noFill)
                return
            }
            // Checked again now that the answer is here: the screen may have changed meanwhile.
            if let refusal = FullscreenGate.refusal(format: format, host: host, checkFocus: true) {
                Log.sdk.info("\(format.name, privacy: .public) \(key, privacy: .public) not shown: \(refusal.reason, privacy: .public)")
                // An ad of a network is kept for the next request.
                result.networkAd?.release()
                completion(.noFill)
                return
            }
            if let ad = result.networkAd {
                ad.show(from: host, onDone: completion)
                return
            }
            guard result.decision == .house, let fill = result.fill else {
                completion(.network(placement: key))
                return
            }
            let screen = FullscreenAdViewController(
                showUrl: fill.showUrl,
                requestId: fill.requestId,
                revenue: fill.revenue,
                placement: key,
                format: format,
                networkAllowed: !afterNetworkNoFill && !result.networksAsked,
                playable: fill.playable,
                completion: completion
            )
            screen.host = host
            host.present(screen, animated: true)
        }
    }
}
