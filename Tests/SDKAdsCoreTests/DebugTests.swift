import XCTest
@testable import SDKAdsCore

final class DebugTests: XCTestCase {
    private let utc = TimeZone(identifier: "UTC") ?? .current

    private func item(_ id: Int) -> [String: Any] {
        ["event_id": "event-\(String(format: "%04d", id))", "event": "click", "device_ts": Int64(1_766_400_000_000)]
    }

    func testTestMarkersOnlyWhenOn() {
        XCTAssertEqual(TestMode.marked(["a": 1], testMode: true)["test"] as? Bool, true)
        XCTAssertNil(TestMode.marked(["a": 1], testMode: false)["test"])
        XCTAssertEqual(TestMode.queryParameter.name, "test")
        XCTAssertEqual(TestMode.queryParameter.value, "1")
    }

    func testConfigFlagTakesOnlyBooleans() {
        let json = try? JSONSerialization.jsonObject(with: Data(#"{"a": true, "b": false, "c": 1, "d": "true"}"#.utf8)) as? [String: Any]
        XCTAssertEqual(TestMode.configFlag(json?["a"]), true)
        XCTAssertEqual(TestMode.configFlag(json?["b"]), false)
        XCTAssertNil(TestMode.configFlag(json?["c"]))
        XCTAssertNil(TestMode.configFlag(json?["d"]))
        XCTAssertNil(TestMode.configFlag(nil))
    }

    func testTestEventsGoInTheirOwnBatches() {
        var queue = EventQueue()
        queue.append(item(1), test: true)
        queue.append(item(2))
        queue.append(item(3), test: true)
        let first = queue.nextBatch()
        XCTAssertEqual(first.compactMap { $0["event_id"] as? String }, ["event-0001", "event-0003"])
        let body = EventQueue.body(batch: first, sentAt: Date(timeIntervalSince1970: 1_766_400_001))
        XCTAssertEqual(body["test"] as? Bool, true)
        let sent = body["events"] as? [[String: Any]] ?? []
        XCTAssertEqual(sent.count, 2)
        XCTAssertTrue(sent.allSatisfy { $0[EventQueue.testMark] == nil })

        queue.handle(batch: first, status: 200)
        let second = queue.nextBatch()
        XCTAssertEqual(second.compactMap { $0["event_id"] as? String }, ["event-0002"])
        XCTAssertNil(EventQueue.body(batch: second, sentAt: Date())["test"])
    }

    func testTheTestMarkSurvivesTheFile() throws {
        var queue = EventQueue()
        queue.append(item(1), test: true)
        let data = try JSONSerialization.data(withJSONObject: queue.events)
        let restored = EventQueue(events: try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [[String: Any]]))
        XCTAssertEqual(EventQueue.body(batch: restored.nextBatch(), sentAt: Date())["test"] as? Bool, true)
    }

    func testMasking() {
        XCTAssertEqual(DebugMask.secret("abcdef1234567890"), "••••7890")
        XCTAssertEqual(DebugMask.secret("abcd"), "••••")
        XCTAssertEqual(DebugMask.secret(nil), "—")
        XCTAssertEqual(DebugMask.secret("  "), "—")
        XCTAssertEqual(DebugMask.hostAndPath(URL(string: "https://Api.SDKAds.online/c/abc?token=secret#x")), "api.sdkads.online/c/abc")
        XCTAssertEqual(DebugMask.hostAndPath(nil), "—")
        XCTAssertEqual(DebugMask.headerValue(" no_active_campaign "), "no_active_campaign")
        XCTAssertNil(DebugMask.headerValue("<script>"))
        XCTAssertNil(DebugMask.headerValue(String(repeating: "a", count: 65)))
    }

    func testRecentEventsKeepTheNewestFirst() {
        let events = RecentEvents(capacity: 3)
        XCTAssertTrue(events.snapshot().isEmpty)
        for index in 0..<5 {
            events.record(DebugEvent(at: Date(timeIntervalSince1970: TimeInterval(index)), kind: "e\(index)", placement: nil, source: nil, result: nil))
        }
        XCTAssertEqual(events.snapshot().map(\.kind), ["e4", "e3", "e2"])
        let two = RecentEvents(capacity: 3)
        two.record(DebugEvent(at: Date(), kind: "a", placement: nil, source: nil, result: nil))
        two.record(DebugEvent(at: Date(), kind: "b", placement: nil, source: nil, result: nil))
        XCTAssertEqual(two.snapshot().map(\.kind), ["b", "a"])
    }

    func testRecentEventsFromManyThreads() {
        let events = RecentEvents(capacity: 50)
        DispatchQueue.concurrentPerform(iterations: 1000) { index in
            events.record(DebugEvent(at: Date(), kind: "e\(index)", placement: nil, source: nil, result: nil))
        }
        XCTAssertEqual(events.snapshot().count, 50)
    }

    func testPlacementTraces() {
        let traces = PlacementTraces()
        traces.known("main_banner", format: "Banner")
        let request = DebugRequest(at: Date(), requestId: "req-00001", decision: "network", fromServer: true, noFillReason: nil,
                                   attempts: [DebugAttempt(source: "sdkads", result: "no_fill", latencyMs: 120)])
        traces.request("main_banner", format: "Banner", chain: .withNetwork, request: request)
        traces.attempt("main_banner", requestId: "req-00001", attempt: DebugAttempt(source: "appodeal", result: "fill", latencyMs: 900))
        traces.attempt("main_banner", requestId: "older-req", attempt: DebugAttempt(source: "appodeal", result: "no_fill", latencyMs: nil))
        traces.known("main_banner", format: "MREC")
        traces.known("after_match", format: nil)
        let snapshot = traces.snapshot()
        XCTAssertEqual(snapshot.map(\.key), ["after_match", "main_banner"])
        XCTAssertEqual(snapshot[1].format, "Banner")
        XCTAssertEqual(snapshot[1].lastRequest?.attempts.map(\.source), ["sdkads", "appodeal"])
        XCTAssertNil(snapshot[0].lastRequest)
    }

    func testPlacementTracesAreBounded() {
        let traces = PlacementTraces()
        for index in 0..<(PlacementTraces.maxPlacements + 50) { traces.known("p\(index)", format: nil) }
        XCTAssertEqual(traces.snapshot().count, PlacementTraces.maxPlacements)
        traces.known(String(repeating: "k", count: 500), format: nil)
        traces.known("   ", format: nil)
        XCTAssertTrue(traces.snapshot().allSatisfy { $0.key.count <= PlacementTraces.maxKeyLength && !$0.key.isEmpty })
    }

    func testChainText() {
        XCTAssertEqual(DebugChain.withNetwork.text(appodealPresent: true, premium: false), "SDK Ads → Appodeal")
        XCTAssertEqual(DebugChain.withNetwork.text(appodealPresent: false, premium: false), "только SDK Ads (Appodeal нет в приложении)")
        XCTAssertEqual(DebugChain.feed.text(appodealPresent: true, premium: false), "только SDK Ads (лента)")
        XCTAssertEqual(DebugChain.appOpen.text(appodealPresent: true, premium: false), "только SDK Ads (app open, у Appodeal его нет)")
        XCTAssertEqual(DebugChain.afterNetwork.text(appodealPresent: true, premium: false), "Appodeal → SDK Ads (после no-fill сети)")
        XCTAssertEqual(DebugChain.withNetwork.text(appodealPresent: true, premium: true), "без рекламы (подписчик)")
    }

    func testReportText() {
        let config = DebugConfig(sdkVersion: "0.5.0", platform: "iOS 26.0", initialized: true, appId: "app_1", endpointHost: "api.sdkads.online",
                                 bundleId: "com.example", issuedAt: 1_766_400_000, expiresAt: 1_767_000_000, testMode: true,
                                 appodealPresent: true, appodealNetworks: ["admob", "unity_ads"], appodealKeyMasked: DebugMask.secret("0123456789abcdef"))
        let request = DebugRequest(at: Date(timeIntervalSince1970: 1_766_400_000), requestId: "req-00001", decision: "none", fromServer: true,
                                   noFillReason: "no_active_campaign",
                                   attempts: [DebugAttempt(source: "sdkads", result: "no_fill", latencyMs: 85)])
        let placements = [
            DebugPlacement(key: "after_match", format: "Interstitial", chain: .withNetwork, lastRequest: request),
            DebugPlacement(key: "feed_main", format: "Banner, MREC", chain: nil, lastRequest: nil),
        ]
        let events = [DebugEvent(at: Date(timeIntervalSince1970: 1_766_400_005), kind: "source_attempt", placement: "after_match", source: "sdkads", result: "no_fill")]
        let report = DebugReport.build(config: config, placements: placements, events: events, timeZone: utc)
        XCTAssertEqual(report.sections.map(\.title), ["Конфиг", "Места показа", "Последние события"])
        let text = report.text()
        XCTAssertTrue(text.hasPrefix("SDK Ads — отладка\n\n== Конфиг ==\nВерсия SDK: 0.5.0"))
        XCTAssertTrue(text.contains("Тестовый режим: да"))
        XCTAssertTrue(text.contains("Конфиг выдан: 2025-12-22 10:40:00"))
        XCTAssertTrue(text.contains("Ключ Appodeal: ••••cdef"))
        XCTAssertFalse(text.contains("0123456789"))
        XCTAssertTrue(text.contains("Сети Appodeal: admob, unity_ads"))
        XCTAssertTrue(text.contains("after_match:\n    Формат: Interstitial\n    Цепочка: SDK Ads → Appodeal\n    Последний запрос: 2025-12-22 10:40:00\n    Решение: нет показа, причина: no_active_campaign\n    Попытки: sdkads — no_fill, 85 мс"))
        XCTAssertTrue(text.contains("feed_main:\n    Формат: Banner, MREC\n    Ещё не запрашивалось"))
        XCTAssertTrue(text.contains("10:40:05 source_attempt: after_match · sdkads · no_fill"))
    }

    func testReportNamesTheNetworkAskedDirectly() {
        var config = DebugConfig(sdkVersion: "0.5.0", platform: "iOS 26.0", initialized: true)
        func text(_ attempts: [DebugAttempt]) -> String {
            let request = DebugRequest(at: Date(), requestId: "req-00001", decision: "network", fromServer: true, noFillReason: nil, attempts: attempts)
            return DebugReport.build(config: config, placements: [DebugPlacement(key: "a", format: "Banner", chain: .withNetwork, lastRequest: request)], events: []).text()
        }
        let asked = [DebugAttempt(source: "sdkads", result: "no_fill", latencyMs: 1)]
        XCTAssertTrue(text(asked).contains("Решение: Appodeal (network)"))
        XCTAssertTrue(text(asked).contains("Сети напрямую: нет"))
        config.adapters = ["admob"]
        XCTAssertTrue(text(asked + [DebugAttempt(source: "admob", result: "fill", latencyMs: 2)]).contains("Решение: AdMob (network)"))
        XCTAssertTrue(text(asked).contains("Сети напрямую: AdMob"))
    }

    func testReportBeforeInitialization() {
        let report = DebugReport.build(config: DebugConfig(sdkVersion: "0.5.0", platform: "iOS", initialized: false), placements: [], events: [], timeZone: utc)
        let text = report.text()
        XCTAssertTrue(text.contains("App ID (pid): SDK не инициализирован"))
        XCTAssertTrue(text.contains("Плейсменты ещё не объявлены и не запрашивались"))
        XCTAssertTrue(text.contains("Событий пока нет"))
        let fallback = DebugRequest(at: Date(), requestId: "c_1", decision: "network", fromServer: false, noFillReason: nil, attempts: [])
        let withFallback = DebugReport.build(config: DebugConfig(sdkVersion: "0.5.0", platform: "iOS", initialized: true),
                                             placements: [DebugPlacement(key: "b", format: "Banner", chain: .withNetwork, lastRequest: fallback)], events: [], timeZone: utc)
        XCTAssertTrue(withFallback.text().contains("Решение: Appodeal (network) — без ответа сервера"))
    }

    func testReportShowsTheSdkConfig() {
        let appConfig = AppConfig(pid: "app_1", version: 4, draft: true, ttl: 900, placements: [
            "main_banner": PlacementConfig(format: "Banner", on: true), "news_feed": PlacementConfig(format: "Banner", on: false),
        ])
        var config = DebugConfig(sdkVersion: "0.5.0", platform: "iOS", initialized: true, appodealPresent: true, appConfig: appConfig,
                                 appConfigSource: "сервер", appConfigLoadedAt: Date(timeIntervalSince1970: 1_766_400_000), deviceId: "0f8e-device")
        let placements = [
            DebugPlacement(key: "main_banner", format: "Banner", chain: .withNetwork, lastRequest: nil),
            DebugPlacement(key: "news_feed", format: "Banner", chain: .feed, lastRequest: nil),
            DebugPlacement(key: "new_point", format: "Interstitial", chain: nil, lastRequest: nil),
        ]
        var text = DebugReport.build(config: config, placements: placements, events: [], timeZone: utc).text()
        XCTAssertTrue(text.contains("Версия конфига: 4 (черновик)"))
        XCTAssertTrue(text.contains("Конфиг загружен: 2025-12-22 10:40:00 (сервер)"))
        XCTAssertTrue(text.contains("Обновление (TTL): 15 мин"))
        XCTAssertTrue(text.contains("Вся реклама: включена"))
        XCTAssertTrue(text.contains("ID устройства: 0f8e-device"))
        XCTAssertTrue(text.contains("main_banner:\n    Формат: Banner\n    Цепочка: SDK Ads → Appodeal"))
        XCTAssertTrue(text.contains("news_feed:\n    Формат: Banner\n    Цепочка: выключено в конфиге"))
        XCTAssertTrue(text.contains("new_point:\n    Формат: Interstitial\n    Цепочка: нет в опубликованном конфиге"))

        config.appConfig = AppConfig(pid: "app_1", version: 5, kill: true, ttl: 90)
        config.appConfigSource = "сборка"
        config.appConfigLoadedAt = nil
        text = DebugReport.build(config: config, placements: placements, events: [], timeZone: utc).text()
        XCTAssertTrue(text.contains("Вся реклама: выключена выключателем"))
        XCTAssertTrue(text.contains("Конфиг загружен: сборка"))
        XCTAssertTrue(text.contains("Обновление (TTL): 90 с"))

        config.appConfig = nil
        text = DebugReport.build(config: config, placements: placements, events: [], timeZone: utc).text()
        XCTAssertTrue(text.contains("Версия конфига: нет"))
        XCTAssertTrue(text.contains("Конфиг загружен: нет"))
    }
}

final class StartupBudgetTests: XCTestCase {
    func testTheStartOfTheSdkIsHeldAgainstItsBudget() {
        // ТЗ 10.2: not more than 50 ms.
        XCTAssertEqual(StartupBudget.millis(nanos: 1), 1)
        XCTAssertEqual(StartupBudget.millis(nanos: 2_000_001), 3)
        XCTAssertFalse(StartupBudget.exceeded(50))
        XCTAssertTrue(StartupBudget.exceeded(51))
        XCTAssertEqual(StartupBudget.text(12), "12 мс (допустимо до 50 мс)")
        XCTAssertEqual(StartupBudget.text(80), "80 мс, это больше допустимых 50 мс")
    }
}
