import Foundation
import UIKit
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The SDK's raw event log (ТЗ 9.1, 9.2): events wait in a file in Application Support/sdkads
/// (not backed up) and go to POST /api/v1/sdk-events in batches, every 30 s while the app is in
/// front, at once from 20 events, after an impression or a click, and when the app goes to the
/// background. Without network they wait up to 72 h. All disk and network work runs on one
/// serial queue; a failure here is logged and never touches the ads.
///
/// Sendable by confinement: the queue state is only touched on `queue`, the observers only on
/// the main thread, and `handoffs` locks itself.
final class EventLog: @unchecked Sendable {
    static let shared = EventLog()

    private static let timeout: TimeInterval = 15

    let handoffs = NetworkHandoffs()

    private let queue = DispatchQueue(label: "online.sdkads.events", qos: .utility)
    private let fileManager = FileManager()
    private var pending: EventQueue?
    private var sending = false
    private var retryAt = Date.distantPast
    private var timerArmed = false
    private var foreground = true
    private var flushWaiters: [() -> Void] = []
    /// A flush asked for while a batch was in flight: it runs right after that batch.
    private var flushAgain = false
    /// Unsaved changes; writes are grouped to one per `saveDelay`.
    private var dirty = false
    private var saveScheduled = false
    private static let saveDelay: TimeInterval = 0.5
    private var observers: [NSObjectProtocol] = []

    private lazy var file: URL? = {
        guard let support = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        var directory = support.appendingPathComponent("sdkads", isDirectory: true)
        do {
            try fileManager.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        } catch {
            Log.sdk.info("event log directory not ready (\(String(describing: error), privacy: .public))")
            return nil
        }
        return directory.appendingPathComponent("events.json")
    }()

    /// Queues `event`; `flushNow` sends at once (impressions and clicks are billing events).
    func record(_ event: SdkEvent, flushNow: Bool = false) {
        let common = Self.common()
        // Fixed for the run; kept with the event, so it is sent with the mode it was recorded in.
        let test = SDKAds.testMode()
        DebugState.events.record(DebugEvent(
            at: Date(timeIntervalSince1970: TimeInterval(event.deviceTs) / 1000), kind: event.kind.rawValue,
            placement: event.placement, source: event.source?.rawValue, result: event.result?.rawValue
        ))
        queue.async {
            guard let encoded = event.json(common: common) else {
                Log.sdk.info("event \(event.kind.rawValue, privacy: .public) not logged: invalid values")
                return
            }
            Log.debug("SDK event queued: \(event.kind.rawValue)\(event.placement.map { " \($0)" } ?? "")\(event.source.map { " \($0.rawValue)" } ?? "")\(event.result.map { " \($0.rawValue)" } ?? "")")
            var state = self.load()
            state.append(encoded, test: test)
            self.pending = state
            self.dirty = true
            if flushNow || state.count >= EventQueue.flushCount {
                self.flush()
            } else {
                self.scheduleSave()
                self.armTimer()
            }
        }
    }

    /// Follows the app between front and background; called once at initialization. The log
    /// lives as long as the app, so the observers are never removed.
    @MainActor
    func start() {
        guard observers.isEmpty else { return }
        let center = NotificationCenter.default
        observers = [
            center.addObserver(forName: UIApplication.didEnterBackgroundNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setForeground(false) }
            },
            center.addObserver(forName: UIApplication.didBecomeActiveNotification, object: nil, queue: .main) { [weak self] _ in
                MainActor.assumeIsolated { self?.setForeground(true) }
            },
        ]
        if UIApplication.shared.applicationState == .background { setForeground(false) }
    }

    /// The app came to the front or went to the background. In the background the queue is sent
    /// once, inside a short background task.
    @MainActor
    private func setForeground(_ value: Bool) {
        guard !value else {
            queue.async {
                self.foreground = true
                self.armTimer()
            }
            return
        }
        let application = UIApplication.shared
        var task = UIBackgroundTaskIdentifier.invalid
        let end = {
            guard task != .invalid else { return }
            application.endBackgroundTask(task)
            task = .invalid
        }
        task = application.beginBackgroundTask(withName: "online.sdkads.events") { end() }
        queue.async {
            self.foreground = false
            self.flush { DispatchQueue.main.async { MainActor.assumeIsolated { end() } } }
        }
    }

    // MARK: Queue (runs on `queue`)

    private func load() -> EventQueue {
        if let pending { return pending }
        var state = EventQueue()
        if let file, let data = try? Data(contentsOf: file) {
            if let array = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] {
                state = EventQueue(events: array)
            } else {
                Log.sdk.info("event log file unreadable; starting empty")
            }
        }
        state.prune(now: Date())
        pending = state
        return state
    }

    private func scheduleSave() {
        guard !saveScheduled else { return }
        saveScheduled = true
        queue.asyncAfter(deadline: .now() + Self.saveDelay) {
            self.saveScheduled = false
            self.save()
        }
    }

    private func save() {
        guard dirty, let file, let events = pending?.events else { return }
        dirty = false
        do {
            let data = try JSONSerialization.data(withJSONObject: events)
            // .atomic writes a temporary file and renames it over the old one.
            try data.write(to: file, options: .atomic)
        } catch {
            Log.sdk.info("event log not saved (\(String(describing: error), privacy: .public))")
        }
    }

    private func flush(completion: (() -> Void)? = nil) {
        if let completion { flushWaiters.append(completion) }
        var state = load()
        if state.prune(now: Date()) {
            pending = state
            dirty = true
        }
        // On disk before anything is sent, and before the app may be suspended in the background.
        save()
        guard !sending else {
            flushAgain = true
            return
        }
        let batch = state.nextBatch()
        guard !batch.isEmpty, Date() >= retryAt, let runtime = SDKAds.currentRuntime() else {
            finishWaiters()
            armTimer()
            return
        }
        sending = true
        let body = EventQueue.body(batch: batch, sentAt: Date())
        Task.detached(priority: .utility) {
            let status = await Self.post(body, runtime: runtime)
            self.queue.async { self.sent(batch, status: status) }
        }
    }

    private func sent(_ batch: [[String: Any]], status: Int?) {
        sending = false
        Log.debug("SDK events batch sent: \(batch.count) events, \(status.map { "HTTP \($0)" } ?? "no answer")")
        var state = load()
        if state.handle(batch: batch, status: status) {
            Log.sdk.warning("\(batch.count) SDK events refused by the server (HTTP \(status ?? 0)), not sent again")
        }
        pending = state
        dirty = true
        save()
        retryAt = state.failures > 0 ? Date().addingTimeInterval(state.retryDelay) : .distantPast
        let again = flushAgain
        flushAgain = false
        if state.failures == 0, state.count > 0, again || state.count >= EventQueue.flushCount || !foreground {
            flush()
            return
        }
        finishWaiters()
        armTimer()
    }

    private func finishWaiters() {
        let waiters = flushWaiters
        flushWaiters = []
        waiters.forEach { $0() }
    }

    /// The next regular send: 30 s from now, or when the backoff ends, while the app is in front.
    private func armTimer() {
        guard !timerArmed, foreground, (pending?.count ?? 0) > 0 else { return }
        timerArmed = true
        let delay = max(EventQueue.flushInterval, retryAt.timeIntervalSinceNow)
        queue.asyncAfter(deadline: .now() + delay) {
            self.timerArmed = false
            guard self.foreground else { return }
            self.flush()
        }
    }

    /// The HTTP status of the answer, nil without one.
    private static func post(_ body: [String: Any], runtime: SdkRuntime) async -> Int? {
        do {
            let session = try await runtime.session()
            guard let host = URL(string: session.endpoint)?.host?.lowercased(),
                  let url = URL(string: session.endpoint + "/api/v1/sdk-events") else { return nil }
            let data = try JSONSerialization.data(withJSONObject: body)
            let response = try await SignedRequest.send(session: session, method: "POST", url: url, body: data, headers: ["Accept": "application/json"]) { headers in
                try await Http.postJson(url, body: data, headers: headers, maxBytes: 4_096, allowedHost: host, timeout: timeout)
            }
            // A replaced token: later batches use the new config from the publisher site.
            if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
            return response.code
        } catch {
            return nil
        }
    }

    private static func common() -> EventCommon {
        let version = ProcessInfo.processInfo.operatingSystemVersion
        return EventCommon(
            appVersion: DeliveryClient.appVersion,
            sdkVersion: SDKAds.version,
            osVersion: ViewerParams.osVersion("\(version.majorVersion).\(version.minorVersion)"),
            networkType: NetworkPath.type(),
            userId: SDKAds.currentRuntime()?.rememberedUserId(),
            consent: ViewerState.consent().eventConsent
        )
    }
}
