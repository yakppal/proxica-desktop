import XCTest
@testable import ProxicaCore

final class AnalyticsPayloadTests: XCTestCase {
    private func json(_ data: Data) throws -> [String: Any] {
        try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testBodyCarriesClientSessionAndEngagement() throws {
        let body = AnalyticsPayload.body(
            clientId: "c-1",
            sessionId: 1_790_000_000,
            events: [
                AnalyticsEvent(name: "app_open"),
                AnalyticsEvent(name: "session_open", params: ["action": .string("resume"), "cli": .string("claude")]),
            ],
            userProperties: ["app_version": "1.0.0"]
        )
        let obj = try json(body)
        XCTAssertEqual(obj["client_id"] as? String, "c-1")
        XCTAssertEqual((obj["user_properties"] as? [String: [String: String]])?["app_version"]?["value"], "1.0.0")

        let events = try XCTUnwrap(obj["events"] as? [[String: Any]])
        XCTAssertEqual(events.map { $0["name"] as? String }, ["app_open", "session_open"])
        let params = try XCTUnwrap(events[1]["params"] as? [String: Any])
        XCTAssertEqual(params["action"] as? String, "resume")
        XCTAssertEqual(params["cli"] as? String, "claude")
        // GA4 counts a user as active only with these two on each event.
        XCTAssertEqual(params["session_id"] as? Int, 1_790_000_000)
        XCTAssertEqual(params["engagement_time_msec"] as? Int, 100)
    }

    func testEndpointNeedsBothKeys() {
        XCTAssertNil(AnalyticsPayload.endpoint(measurementId: "", apiSecret: "s"))
        XCTAssertNil(AnalyticsPayload.endpoint(measurementId: "G-X", apiSecret: nil))
        let url = AnalyticsPayload.endpoint(measurementId: "G-ABC123", apiSecret: "se&cret")
        XCTAssertEqual(url?.host, "www.google-analytics.com")
        XCTAssertEqual(url?.path, "/mp/collect")
        let items = URLComponents(url: url!, resolvingAgainstBaseURL: false)?.queryItems ?? []
        XCTAssertEqual(items.first { $0.name == "measurement_id" }?.value, "G-ABC123")
        XCTAssertEqual(items.first { $0.name == "api_secret" }?.value, "se&cret")
    }

    func testMonthKeyIsUTCYearMonth() {
        // 2026-09-30 23:30 UTC is still September, whatever the local zone.
        XCTAssertEqual(AnalyticsPayload.monthKey(Date(timeIntervalSince1970: 1_790_811_000)), "2026-09")
        XCTAssertEqual(AnalyticsPayload.monthKey(Date(timeIntervalSince1970: 1_790_812_900)), "2026-10")
    }

    func testInstalledCLIsAreSortedAndCounted() {
        let event = AnalyticsPayload.installedCLIs([.gemini, .claude, .codex])
        XCTAssertEqual(event.name, "clis_installed")
        XCTAssertEqual(event.params["clis"], .string("claude,codex,gemini"))
        XCTAssertEqual(event.params["count"], .int(3))
    }
}
