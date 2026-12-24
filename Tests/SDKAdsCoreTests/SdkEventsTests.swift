import XCTest
@testable import SDKAdsCore

final class SdkEventsTests: XCTestCase {
    private let allowedKeys: Set<String> = [
        "event_id", "event", "device_ts", "request_id", "placement", "format", "source", "network_name", "ad_id",
        "result", "latency_ms", "quartile", "revenue", "currency", "revenue_precision", "app_version",
        "sdk_version", "os", "os_version", "network_type", "user_id", "consent",
    ]
    private let common = EventCommon(appVersion: "2.4.1", sdkVersion: "0.5.0", osVersion: "17.5", networkType: "wifi", userId: "u_42", consent: "unknown")
    private let at = Date(timeIntervalSince1970: 1_766_400_000)

    private func event(_ kind: SdkEventKind) -> SdkEvent {
        var event = SdkEvent(kind: kind, at: at, eventId: "0f8fad5b-d9cb-469f-a165-70867728950e")
        event.requestId = "dlv_abc12345"
        event.placement = "after_match"
        event.format = "Interstitial"
        event.source = .sdkads
        event.adId = "ad_7"
        return event
    }

    func testEveryKindEncodesOnlyAllowedKeys() throws {
        for kind in SdkEventKind.allCases {
            var item = event(kind)
            item.result = .fill
            item.latencyMs = 120
            item.quartile = 50
            item.revenue = 0.012
            let json = try XCTUnwrap(item.json(common: common), kind.rawValue)
            XCTAssertTrue(Set(json.keys).isSubset(of: allowedKeys), kind.rawValue)
            XCTAssertEqual(json["event"] as? String, kind.rawValue)
            XCTAssertEqual(json["device_ts"] as? Int64, 1_766_400_000_000)
            XCTAssertEqual(json["os"] as? String, "ios")
            XCTAssertEqual(json["consent"] as? String, "unknown")
            XCTAssertNotNil(try? JSONSerialization.data(withJSONObject: json))
            // Kind-specific keys only on their kind.
            XCTAssertEqual(json["result"] != nil, kind == .sourceAttempt, kind.rawValue)
            XCTAssertEqual(json["quartile"] != nil, kind == .videoQuartile, kind.rawValue)
            XCTAssertEqual(json["revenue"] != nil, kind == .revenue, kind.rawValue)
        }
    }

    func testRequiredValuesAndInvalidOptionalOnes() {
        XCTAssertNil(event(.sourceAttempt).json(common: common))
        XCTAssertNil(event(.videoQuartile).json(common: common))
        var quartile = event(.videoQuartile)
        quartile.quartile = 33
        XCTAssertNil(quartile.json(common: common))
        var revenue = event(.revenue)
        revenue.revenue = 11
        XCTAssertNil(revenue.json(common: common))
        revenue.revenue = 0.5
        revenue.currency = "usd"
        revenue.revenuePrecision = "exact"
        XCTAssertEqual(revenue.json(common: common)?["currency"] as? String, "USD")
        XCTAssertEqual(revenue.json(common: common)?["revenue_precision"] as? String, "exact")

        var odd = event(.impression)
        odd.placement = "Bad Key"
        odd.format = "Video"
        odd.requestId = "short"
        odd.networkName = "unity"
        let json = odd.json(common: EventCommon(appVersion: "", sdkVersion: "x", osVersion: nil, networkType: "5g", userId: nil, consent: "maybe"))
        for key in ["placement", "format", "request_id", "network_name", "app_version", "sdk_version", "network_type", "user_id", "consent", "os_version"] {
            XCTAssertNil(json?[key], key)
        }
        XCTAssertNil(SdkEvent(kind: .click, at: at, eventId: "bad id!").json(common: common))

        // The server's patterns for the common fields.
        let strange = event(.click).json(common: EventCommon(appVersion: "2.0 (beta)\n", sdkVersion: "0.5.0", osVersion: "17.5/x", networkType: "wifi", userId: "user@example.com", consent: "unknown"))
        XCTAssertNil(strange?["app_version"])
        XCTAssertNil(strange?["os_version"])
        XCTAssertNil(strange?["user_id"])
        let fine = event(.click).json(common: EventCommon(appVersion: "2.0 (beta)+1", sdkVersion: "0.5.0", osVersion: "17.5", networkType: "wifi", userId: "tg:12_a.b-c", consent: "unknown"))
        XCTAssertEqual(fine?["app_version"] as? String, "2.0 (beta)+1")
        XCTAssertEqual(fine?["os_version"] as? String, "17.5")
        XCTAssertEqual(fine?["user_id"] as? String, "tg:12_a.b-c")
        XCTAssertNil(event(.click).json(common: EventCommon(appVersion: nil, sdkVersion: "0.5.0", osVersion: nil, networkType: nil, userId: String(repeating: "a", count: 129), consent: nil))?["user_id"])
    }

    func testAppodealEventsCarryTheNetwork() {
        var item = event(.sourceAttempt)
        item.source = .appodeal
        item.result = .noFill
        item.latencyMs = 700_000
        item.networkName = "unity ads"
        let json = item.json(common: common)
        XCTAssertEqual(json?["source"] as? String, "appodeal")
        XCTAssertEqual(json?["network_name"] as? String, "unity ads")
        XCTAssertEqual(json?["result"] as? String, "no_fill")
        XCTAssertNil(json?["latency_ms"])
    }

    func testRequestIds() {
        let generated = SdkEvent.clientRequestId(UUID(uuidString: "0F8FAD5B-D9CB-469F-A165-70867728950E") ?? UUID())
        XCTAssertEqual(generated, "c_0f8fad5bd9cb469fa16570867728950e")
        XCTAssertEqual(SdkEvent.requestId(header: " dlv_1a2b3c4d "), "dlv_1a2b3c4d")
        XCTAssertNil(SdkEvent.requestId(header: "dlv 1"))
        XCTAssertNil(SdkEvent.requestId(header: nil))
    }

    func testEventConsent() {
        XCTAssertEqual(ConsentInput().eventConsent, "unknown")
        XCTAssertEqual(ConsentInput(gdpr: true).eventConsent, "granted")
        XCTAssertEqual(ConsentInput(gdpr: false).eventConsent, "denied")
        XCTAssertEqual(ConsentInput(gdpr: true, childDirected: true).eventConsent, "denied")
        XCTAssertEqual(ConsentInput(lgpd: false).eventConsent, "denied")
        XCTAssertEqual(ConsentInput(ccpa: true).eventConsent, "granted")
        XCTAssertEqual(ConsentInput(ccpa: false).eventConsent, "denied")
    }
}

final class EventQueueTests: XCTestCase {
    private func item(_ id: Int, ts: Int64 = 1_766_400_000_000) -> [String: Any] {
        ["event_id": "event-\(String(format: "%04d", id))", "event": "click", "device_ts": ts]
    }

    private func ids(_ events: [[String: Any]]) -> [String] {
        events.compactMap { $0["event_id"] as? String }
    }

    func testAtMost2000TheOldestGo() {
        var queue = EventQueue()
        for id in 0..<2005 { queue.append(item(id)) }
        XCTAssertEqual(queue.count, 2000)
        XCTAssertEqual(ids(queue.events).first, "event-0005")
        queue.append(["event": "click"])
        XCTAssertEqual(queue.count, 2000)
    }

    func testOlderThan72HoursIsDropped() {
        let now = Date(timeIntervalSince1970: 1_766_400_000)
        let nowMs = EventTime.ms(now)
        var queue = EventQueue(events: [item(1, ts: nowMs - 72 * 3_600_000 - 1), item(2, ts: nowMs - 71 * 3_600_000), ["broken": true]])
        XCTAssertEqual(queue.count, 2)
        XCTAssertTrue(queue.prune(now: now))
        XCTAssertEqual(ids(queue.events), ["event-0002"])
        XCTAssertFalse(queue.prune(now: now))
    }

    func testBatchesOfAHundredOldestFirst() {
        var queue = EventQueue()
        for id in 0..<250 { queue.append(item(id)) }
        let batch = queue.nextBatch()
        XCTAssertEqual(batch.count, 100)
        XCTAssertEqual(ids(batch).first, "event-0000")
        queue.handle(batch: batch, status: 200)
        XCTAssertEqual(queue.count, 150)
        XCTAssertEqual(ids(queue.nextBatch()).first, "event-0100")
        let body = EventQueue.body(batch: batch, sentAt: Date(timeIntervalSince1970: 1_766_400_001))
        XCTAssertEqual(body["sent_at"] as? Int64, 1_766_400_001_000)
        XCTAssertEqual((body["events"] as? [[String: Any]])?.count, 100)
    }

    func testAnswersRetryWithBackoffOrDrop() {
        var queue = EventQueue()
        for id in 0..<3 { queue.append(item(id)) }
        let batch = queue.nextBatch()
        XCTAssertEqual(queue.retryDelay, 0)
        XCTAssertFalse(queue.handle(batch: batch, status: 503))
        XCTAssertEqual(queue.count, 3)
        XCTAssertEqual(queue.retryDelay, 30)
        queue.handle(batch: batch, status: nil)
        XCTAssertEqual(queue.retryDelay, 60)
        queue.handle(batch: batch, status: 429)
        XCTAssertEqual(queue.retryDelay, 120)
        for _ in 0..<10 { queue.handle(batch: batch, status: 500) }
        XCTAssertEqual(queue.retryDelay, 900)
        queue.handle(batch: batch, status: 202)
        XCTAssertEqual(queue.count, 0)
        XCTAssertEqual(queue.retryDelay, 0)

        queue.append(item(9))
        XCTAssertTrue(queue.handle(batch: queue.nextBatch(), status: 422))
        XCTAssertEqual(queue.count, 0)

        // A rotated token: the batch waits for the new one.
        queue.append(item(10))
        XCTAssertFalse(queue.handle(batch: queue.nextBatch(), status: 401))
        XCTAssertEqual(queue.count, 1)
        XCTAssertEqual(queue.retryDelay, 30)
        XCTAssertTrue(queue.handle(batch: queue.nextBatch(), status: 403))
        XCTAssertEqual(queue.count, 0)
    }

    func testOnlyTheSentBatchIsRemoved() {
        var queue = EventQueue()
        queue.append(item(1))
        let batch = queue.nextBatch()
        queue.append(item(2))
        queue.handle(batch: batch, status: 200)
        XCTAssertEqual(ids(queue.events), ["event-0002"])
    }
}

final class ViewabilityTests: XCTestCase {
    func testHalfTheAreaForOneSecondWithoutABreak() {
        var meter = ViewabilityMeter()
        XCTAssertFalse(meter.sample(fraction: 0.6, video: false, now: 10))
        XCTAssertFalse(meter.sample(fraction: 0.6, video: false, now: 10.9))
        XCTAssertFalse(meter.sample(fraction: 0.4, video: false, now: 11.0))
        XCTAssertFalse(meter.sample(fraction: 0.5, video: false, now: 11.1))
        XCTAssertFalse(meter.sample(fraction: 0.5, video: false, now: 12.0))
        XCTAssertTrue(meter.sample(fraction: 0.5, video: false, now: 12.1))
        XCTAssertFalse(meter.sample(fraction: 1, video: false, now: 20))
    }

    func testVideoNeedsTwoSeconds() {
        var meter = ViewabilityMeter()
        XCTAssertFalse(meter.sample(fraction: 1, video: true, now: 0))
        XCTAssertFalse(meter.sample(fraction: 1, video: true, now: 1.5))
        XCTAssertTrue(meter.sample(fraction: 1, video: true, now: 2))
    }

    func testVisibleFraction() {
        let view = CGRect(x: 0, y: 700, width: 320, height: 200)
        XCTAssertEqual(ViewabilityMeter.visibleFraction(of: view, clippedBy: [CGRect(x: 0, y: 0, width: 390, height: 844)]), 0.72, accuracy: 0.001)
        XCTAssertEqual(ViewabilityMeter.visibleFraction(of: view, clippedBy: [CGRect(x: 0, y: 0, width: 390, height: 844), CGRect(x: 0, y: 0, width: 390, height: 750)]), 0.25, accuracy: 0.001)
        XCTAssertEqual(ViewabilityMeter.visibleFraction(of: view, clippedBy: [CGRect(x: 0, y: 0, width: 390, height: 600)]), 0)
        XCTAssertEqual(ViewabilityMeter.visibleFraction(of: .zero, clippedBy: []), 0)
    }
}

final class NetworkHandoffsTests: XCTestCase {
    func testTheNetworkAnswersOncePerHandoff() throws {
        let handoffs = NetworkHandoffs()
        let at = Date(timeIntervalSince1970: 1_000)
        handoffs.record(placement: "after_match", requestId: "dlv_12345678", format: "Interstitial", at: at)
        let taken = try XCTUnwrap(handoffs.take(placement: "after_match", now: at.addingTimeInterval(2.5)))
        XCTAssertEqual(taken.requestId, "dlv_12345678")
        XCTAssertEqual(NetworkHandoffs.latencyMs(taken, now: at.addingTimeInterval(2.5)), 2500)
        XCTAssertNil(handoffs.take(placement: "after_match", now: at))
        handoffs.record(placement: "old", requestId: "dlv_12345678", format: nil, at: at)
        XCTAssertNil(handoffs.take(placement: "old", now: at.addingTimeInterval(4000)))
    }
}
