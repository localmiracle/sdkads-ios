import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The debug panel (ТЗ 10.2): the SDK's config, its placements and the last SDK events, read
/// from memory each time it opens or «Обновить» is tapped. Everything is shown as plain text.
@MainActor
final class DebugPanelViewController: UITableViewController {
    private var report = DebugReport(sections: [])
    private var copyButton: UIBarButtonItem?

    static func inNavigation() -> UINavigationController {
        UINavigationController(rootViewController: DebugPanelViewController(style: .insetGrouped))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        title = DebugReport.title
        tableView.allowsSelection = false
        tableView.register(UITableViewCell.self, forCellReuseIdentifier: Self.cellId)
        navigationItem.leftBarButtonItem = UIBarButtonItem(title: "Закрыть", style: .done, target: self, action: #selector(close))
        let copy = UIBarButtonItem(title: "Скопировать", style: .plain, target: self, action: #selector(copyReport))
        copyButton = copy
        // In the bottom toolbar both stay visible; in the navigation bar one folds into a menu.
        toolbarItems = [
            UIBarButtonItem(title: "Обновить", style: .plain, target: self, action: #selector(refresh)),
            UIBarButtonItem(barButtonSystemItem: .flexibleSpace, target: nil, action: nil),
            copy,
        ]
        refresh()
    }

    override func viewWillAppear(_ animated: Bool) {
        super.viewWillAppear(animated)
        navigationController?.setToolbarHidden(false, animated: false)
    }

    @objc private func refresh() {
        report = Self.currentReport()
        tableView.reloadData()
    }

    /// Only on the user's tap: the panel never writes to the clipboard by itself.
    @objc private func copyReport() {
        UIPasteboard.general.string = report.text()
        copyButton?.title = "Скопировано"
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in
            self?.copyButton?.title = "Скопировать"
        }
    }

    @objc private func close() {
        dismiss(animated: true)
    }

    override func numberOfSections(in tableView: UITableView) -> Int {
        report.sections.count
    }

    override func tableView(_ tableView: UITableView, titleForHeaderInSection section: Int) -> String? {
        report.sections.indices.contains(section) ? report.sections[section].title : nil
    }

    override func tableView(_ tableView: UITableView, numberOfRowsInSection section: Int) -> Int {
        report.sections.indices.contains(section) ? report.sections[section].rows.count : 0
    }

    override func tableView(_ tableView: UITableView, cellForRowAt indexPath: IndexPath) -> UITableViewCell {
        let cell = tableView.dequeueReusableCell(withIdentifier: Self.cellId, for: indexPath)
        guard report.sections.indices.contains(indexPath.section),
              report.sections[indexPath.section].rows.indices.contains(indexPath.row) else { return cell }
        let row = report.sections[indexPath.section].rows[indexPath.row]
        var content = UIListContentConfiguration.subtitleCell()
        content.text = row.label
        content.textProperties.font = .preferredFont(forTextStyle: .subheadline)
        content.textProperties.color = .secondaryLabel
        content.secondaryText = row.value
        content.secondaryTextProperties.font = .preferredFont(forTextStyle: .body)
        content.secondaryTextProperties.color = .label
        content.secondaryTextProperties.numberOfLines = 0
        content.textToSecondaryTextVerticalPadding = 4
        cell.contentConfiguration = content
        return cell
    }

    private static let cellId = "row"

    /// What the SDK has now; no network call and no download.
    private static func currentReport() -> DebugReport {
        let runtime = SDKAds.currentRuntime()
        let loaded = runtime?.loadedConfig()
        let consent = ViewerState.consent()
        let appodealPresent = AppodealProbe.present()
        let appodealInitialized = appodealPresent && AppodealProbe.initializedForAny()
        let appConfig = runtime?.appConfig.snapshot()
        let sourceText: String?
        switch appConfig?.source {
        case .server?: sourceText = "сервер"
        case .cache?: sourceText = "кеш"
        case .bundle?: sourceText = "сборка"
        case nil: sourceText = nil
        }
        let config = DebugConfig(
            sdkVersion: SDKAds.version,
            platform: "iOS \(UIDevice.current.systemVersion)",
            initialized: runtime != nil,
            appId: loaded?.appId,
            endpointHost: loaded?.endpointHost,
            bundleId: runtime?.config.bundleId ?? Bundle.main.bundleIdentifier,
            issuedAt: loaded?.issuedAt,
            expiresAt: loaded?.expiresAt,
            testMode: SDKAds.testMode(),
            verboseLogs: Log.verbose,
            premium: ViewerState.premium(),
            gdprPresent: consent.gdpr != nil || consent.iabGdprApplies != nil,
            ccpaPresent: consent.ccpa != nil || nonEmpty(consent.iabUsPrivacy) != nil,
            coppa: consent.childDirected,
            tcfPresent: consent.iabGdprApplies != nil || nonEmpty(consent.iabPurposeConsents) != nil,
            advertisingIdAllowed: consent.allowsAdvertisingId(),
            appodealPresent: appodealPresent,
            appodealInitialized: appodealInitialized,
            appodealVersion: appodealPresent ? AppodealProbe.version() : nil,
            appodealNetworks: appodealInitialized ? AppodealProbe.networks().sorted() : [],
            appodealKeyMasked: DebugMask.secret(runtime?.config.appodealAppKey),
            appConfig: appConfig?.config,
            appConfigSource: sourceText,
            appConfigLoadedAt: appConfig?.fetchedAt,
            deviceId: runtime?.deviceId(),
            geo: runtime?.viewerGeo(),
            adapters: DirectNetworks.present(),
            startupMs: StartupTime.spentMs()
        )
        if let config = runtime?.config {
            // Placements named in the SDK Ads config are known even before their first request.
            let configured: [(String?, SlotFormat)] = [
                (config.bannerPlacement, .banner), (config.interstitialPlacement, .interstitial), (config.rewardedPlacement, .rewarded),
            ]
            for case let (key?, format) in configured { DebugState.placements.known(key, format: format.serverName) }
        }
        let report = DebugReport.build(config: config, placements: DebugState.placements.snapshot(), events: DebugState.events.snapshot())
        let game = PlayableShows.shared.lastLog
        return game.isEmpty ? report : DebugReport(sections: report.sections + [DebugReport.Section(title: "Последняя игра", rows: game)])
    }
}
