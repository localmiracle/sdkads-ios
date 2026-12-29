import Foundation
#if SWIFT_PACKAGE
import SDKAdsCore
#endif

/// The server's word on a reward.
enum PlayableAnswer {
    case granted(SDKAdsReward)
    case refused(String)
}

/// Shows of interactive ads on their way to the server (ТЗ playable 8.3, 9): the events of the game, the
/// request for the reward and the app's confirmation. Each show is a file in Application
/// Support/sdkads/games (not backed up) until the server has all of it, so a reward survives a lost
/// connection and a restart. The server gives one reward for a show however often it is asked.
///
/// Sendable by confinement: `shows`, `runtime` and every `Show` are only touched on `queue`, what is
/// marked @MainActor only on the main thread.
final class PlayableShows: @unchecked Sendable {
    static let shared = PlayableShows()

    private static let timeout: TimeInterval = 5
    private static let gather: TimeInterval = 2
    private static let maxWait: TimeInterval = 60
    private static let batch = 100
    /// The server takes the events of a show for a day.
    private static let unfinishedKept: TimeInterval = 24 * 3_600
    /// A reward the app has not taken is offered to it for this long.
    private static let rewardKept: TimeInterval = 30 * 24 * 3_600

    /// Names a show for the screen.
    struct Handle: Sendable {
        let id: String
        let placement: String
    }

    private final class Show: @unchecked Sendable {
        let id: String
        var state: [String: Any]
        var signals: [[String: Any]]
        var attempts = 0
        var sending = false
        /// Grows with every new wait, so an older one does nothing.
        var wait = 0
        var waiting = false

        init(id: String, state: [String: Any]) {
            self.id = id
            self.state = state
            signals = state["signals"] as? [[String: Any]] ?? []
        }

        var placement: String { state["placement"] as? String ?? "" }
        var startedAt: Date { Date(timeIntervalSince1970: state["at"] as? Double ?? 0) }
        func text(_ key: String) -> String? { nonEmpty(state[key] as? String) }
        func flag(_ key: String) -> Bool { state[key] as? Bool ?? false }

        var reward: SDKAdsReward? {
            guard let raw = state["reward"] as? [String: Any], let id = raw["id"] as? String else { return nil }
            return SDKAdsReward(id: id, type: raw["type"] as? String ?? "", amount: raw["amount"] as? Int ?? 1, test: flag("test"))
        }
    }

    private let queue = DispatchQueue(label: "online.sdkads.games", qos: .utility)
    private var runtime: SdkRuntime?
    private var shows: [String: Show] = [:]
    private lazy var directory: URL? = {
        let files = FileManager.default
        guard let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask).first else { return nil }
        var directory = support.appendingPathComponent("sdkads/games", isDirectory: true)
        do {
            try files.createDirectory(at: directory, withIntermediateDirectories: true)
            var values = URLResourceValues()
            values.isExcludedFromBackup = true
            try directory.setResourceValues(values)
        } catch {
            Log.sdk.info("game shows directory not ready (\(String(describing: error), privacy: .public))")
            return nil
        }
        return directory
    }()

    @MainActor private var listener: SDKAdsInteractiveListener?
    @MainActor private var offered = Set<String>()
    @MainActor private var waiting: [String: (PlayableAnswer) -> Void] = [:]
    /// The last show, for the debug panel: a row for each event.
    @MainActor private(set) var lastLog: [DebugReport.Row] = []

    private init() {}

    func attach(_ sdk: SdkRuntime) {
        queue.async {
            guard self.runtime == nil else { return }
            self.runtime = sdk
            let files = self.directory.flatMap { try? FileManager.default.contentsOfDirectory(at: $0, includingPropertiesForKeys: nil) } ?? []
            for file in files where file.pathExtension == "json" {
                let id = file.deletingPathExtension().lastPathComponent
                guard self.shows[id] == nil else { continue }
                guard let data = try? Data(contentsOf: file), let state = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                let show = Show(id: id, state: state)
                let age = Date().timeIntervalSince(show.startedAt)
                guard age >= 0, age <= (show.reward == nil ? Self.unfinishedKept : Self.rewardKept) else {
                    try? FileManager.default.removeItem(at: file)
                    continue
                }
                // The process ended in the middle of the show: it is over.
                show.state["finished"] = true
                self.shows[id] = show
            }
            self.shows.values.forEach(self.sync)
            self.offerRewards()
        }
    }

    /// A show of `deliveryId` begins; `deliveryToken` opens it on the server.
    @MainActor
    func begin(_ sdk: SdkRuntime, placement: String, deliveryId: String, deliveryToken: String, revisionId: String) -> Handle {
        lastLog = []
        let test = sdk.config.testMode
        queue.async {
            if self.runtime == nil { self.runtime = sdk }
            let show = Show(id: deliveryId, state: [
                "at": Date().timeIntervalSince1970, "placement": placement, "delivery_token": deliveryToken, "revision": revisionId, "test": test,
            ])
            self.shows[deliveryId] = show
            self.sync(show)
        }
        return Handle(id: deliveryId, placement: placement)
    }

    @MainActor
    func add(_ handle: Handle, _ signal: PlayableSignal) {
        let refused = signal.reason.map { "отклонено: \($0)" }
        lastLog = Array((lastLog + [DebugReport.Row(label: String(format: "%.1f с", Double(signal.visibleMs) / 1_000), value: [signal.name, refused].compactMap { $0 }.joined(separator: ", "))]).suffix(40))
        Log.debug("game \(handle.placement): \(signal.name)\(signal.reason.map { " refused: \($0)" } ?? "")")
        var item: [String: Any] = [
            "event_id": signal.eventId, "seq": signal.seq, "source": signal.fromGame ? "game" : "sdk", "name": signal.name,
            "payload": signal.payload, "visible_ms": signal.visibleMs,
        ]
        if let reason = signal.reason { item["reason"] = reason }
        with(handle) { show in
            show.signals.append(item)
            if !show.waiting, !show.sending { self.schedule(show, after: Self.gather) }
        }
    }

    /// Asks for the reward; the answer comes on the main thread unless `stopWaiting` comes first.
    @MainActor
    func claim(_ handle: Handle, onAnswer: @escaping (PlayableAnswer) -> Void) {
        waiting[handle.id] = onAnswer
        with(handle) { show in
            show.state["claim"] = true
            self.save(show)
            self.sync(show)
        }
    }

    /// The ad closes without the server's word: a later reward goes to the listener.
    @MainActor
    func stopWaiting(_ handle: Handle) {
        waiting[handle.id] = nil
    }

    /// The show is over; what is left of it still goes to the server.
    @MainActor
    func finish(_ handle: Handle) {
        with(handle) { show in
            show.state["finished"] = true
            self.save(show)
            self.sync(show)
        }
    }

    /// The player has the reward.
    func confirm(_ rewardId: String) {
        queue.async {
            guard let show = self.shows.values.first(where: { $0.reward?.id == rewardId }) else { return }
            show.state["confirmed"] = true
            self.save(show)
            self.sync(show)
        }
    }

    @MainActor
    func listen(_ listener: SDKAdsInteractiveListener?) {
        self.listener = listener
        queue.async { self.offerRewards() }
    }

    @MainActor
    func tell(_ what: (SDKAdsInteractiveListener) -> Void) {
        if let listener { what(listener) }
    }

    /// Gives the app a reward of a show it is waiting for.
    @MainActor
    func give(_ handle: Handle, _ reward: SDKAdsReward) {
        offered.insert(reward.id)
        // Without a listener the result of the show is all the app gets.
        guard let listener else {
            confirm(reward.id)
            return
        }
        listener.onUserEarnedReward(placement: handle.placement, reward: reward)
    }

    // MARK: On `queue`

    private func with(_ handle: Handle, _ block: @escaping (Show) -> Void) {
        queue.async {
            if let show = self.shows[handle.id] { block(show) }
        }
    }

    private func offerRewards() {
        for show in shows.values where show.flag("finished") && !show.flag("confirmed") {
            guard let reward = show.reward else { continue }
            offer(reward, placement: show.placement)
        }
    }

    private func offer(_ reward: SDKAdsReward, placement: String) {
        DispatchQueue.main.async {
            guard let listener = self.listener, self.offered.insert(reward.id).inserted else { return }
            listener.onUserEarnedReward(placement: placement, reward: reward)
        }
    }

    /// Sends what there is, one request after another, until the server has it or does not answer.
    private func sync(_ show: Show) {
        guard !show.sending, shows[show.id] === show, let runtime else { return }
        show.wait += 1
        show.waiting = false
        let asks = show.flag("claim") && show.reward == nil
        guard let session = show.text("session"), let token = show.text("token") else {
            send(show, runtime, "/api/v1/ad-sessions", ["delivery_token": show.text("delivery_token") ?? ""]) { answer in
                guard let id = answer["session_id"] as? String, let token = answer["token"] as? String else { return false }
                show.state["session"] = id
                show.state["token"] = token
                return true
            }
            return
        }
        let path = "/api/v1/ad-sessions/\(QueryString.escape(session))"
        if show.signals.count > Self.batch || (!show.signals.isEmpty && !asks) {
            let batch = Array(show.signals.prefix(Self.batch))
            send(show, runtime, path + "/events", ["token": token, "signals": batch]) { _ in
                show.signals.removeFirst(batch.count)
                return true
            }
        } else if asks {
            let count = show.signals.count
            send(show, runtime, path + "/reward", ["token": token, "revision_id": show.text("revision") ?? "", "signals": show.signals]) { answer in
                self.answered(show, answer, sent: count)
            }
        } else if let reward = show.reward, show.flag("confirmed"), !show.flag("acked") {
            send(show, runtime, path + "/reward/ack", ["token": token, "reward_id": reward.id]) { _ in
                show.state["acked"] = true
                return true
            }
        } else if show.flag("finished"), show.reward == nil || show.flag("acked") {
            // Not before the end: the player may go on after the reward, and the close is still to come.
            forget(show)
        } else {
            save(show)
        }
    }

    private func answered(_ show: Show, _ answer: [String: Any], sent: Int) -> Bool {
        if answer["status"] as? String == "granted" {
            guard let id = answer["reward_id"] as? String, let reward = answer["reward"] as? [String: Any] else { return false }
            show.signals.removeFirst(sent)
            show.state["reward"] = ["id": id, "type": reward["type"] as? String ?? "", "amount": reward["amount"] as? Int ?? 1] as [String: Any]
            // On disk before the app hears of it.
            save(show)
            if let reward = show.reward { tell(show, .granted(reward)) }
        } else {
            show.signals.removeFirst(sent)
            show.state["claim"] = false
            let reason = answer["reason"] as? String ?? "refused"
            Log.sdk.warning("\(show.placement, privacy: .public): no reward, \(reason, privacy: .public)")
            tell(show, .refused(reason))
        }
        return true
    }

    private func tell(_ show: Show, _ answer: PlayableAnswer) {
        let (id, placement) = (show.id, show.placement)
        DispatchQueue.main.async {
            if let waiting = self.waiting.removeValue(forKey: id) {
                waiting(answer)
            } else if case .granted(let reward) = answer {
                self.offer(reward, placement: placement)
            }
        }
    }

    /// `onDone` takes a 2xx answer on `queue`; false when it is not one of our server's.
    private func send(_ show: Show, _ runtime: SdkRuntime, _ path: String, _ body: [String: Any], onDone: @escaping ([String: Any]) -> Bool) {
        guard let data = try? JSONSerialization.data(withJSONObject: body) else {
            forget(show)
            return
        }
        show.sending = true
        Task.detached(priority: .userInitiated) {
            let (status, answer) = await Self.post(path, data, runtime: runtime)
            self.queue.async {
                show.sending = false
                switch status {
                case .some(200...299):
                    guard let object = (try? JSONSerialization.jsonObject(with: answer)) as? [String: Any], onDone(object) else {
                        self.retry(show)
                        return
                    }
                    show.attempts = 0
                    self.sync(show)
                // 401: the install token was refused, not the show; it waits for a token that works.
                case .none, .some(401), .some(408), .some(429), .some(500...599):
                    self.retry(show)
                case .some(let code):
                    Log.sdk.warning("game events refused: HTTP \(code)")
                    self.refused(show)
                }
            }
        }
    }

    private func retry(_ show: Show) {
        save(show)
        show.attempts += 1
        if show.reward == nil, Date().timeIntervalSince(show.startedAt) > Self.unfinishedKept {
            forget(show)
            return
        }
        schedule(show, after: min(pow(2, Double(min(show.attempts - 1, 6))), Self.maxWait))
    }

    /// The server will not take this show at all; a reward it gave before stays.
    private func refused(_ show: Show) {
        if show.flag("claim"), show.reward == nil { tell(show, .refused("invalid_session")) }
        guard show.reward != nil, !show.flag("confirmed") else {
            forget(show)
            return
        }
        show.signals = []
        save(show)
    }

    private func schedule(_ show: Show, after delay: TimeInterval) {
        show.wait += 1
        show.waiting = true
        let wait = show.wait
        queue.asyncAfter(deadline: .now() + delay) {
            if show.wait == wait { self.sync(show) }
        }
    }

    private func file(_ show: Show) -> URL? {
        directory?.appendingPathComponent("\(QueryString.escape(show.id)).json")
    }

    private func save(_ show: Show) {
        guard shows[show.id] === show, let file = file(show) else { return }
        show.state["signals"] = show.signals
        do {
            try JSONSerialization.data(withJSONObject: show.state).write(to: file, options: .atomic)
        } catch {
            Log.sdk.info("game show not saved (\(String(describing: error), privacy: .public))")
        }
    }

    private func forget(_ show: Show) {
        shows[show.id] = nil
        if let file = file(show) { try? FileManager.default.removeItem(at: file) }
    }

    /// The HTTP status of the answer, nil without one, and its body.
    private static func post(_ path: String, _ data: Data, runtime: SdkRuntime) async -> (Int?, Data) {
        do {
            let session = try await runtime.session()
            guard let host = URL(string: session.endpoint)?.host?.lowercased(), let url = URL(string: session.endpoint + path) else { return (nil, Data()) }
            let response = try await SignedRequest.send(session: session, method: "POST", url: url, body: data, headers: ["Accept": "application/json"]) { headers in
                try await Http.postJson(url, body: data, headers: headers, maxBytes: 16_384, allowedHost: host, timeout: timeout)
            }
            if SignedRequest.tokenRefused(response) { await runtime.tokenRejected(session.accessToken) }
            return (response.code, response.body)
        } catch {
            return (nil, Data())
        }
    }
}
