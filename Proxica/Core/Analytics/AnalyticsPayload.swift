import Foundation

/// One GA4 event. Parameters are counts and categories only: never paths,
/// folder names, prompts, chat titles, or session ids.
struct AnalyticsEvent: Equatable {
    var name: String
    var params: [String: AnalyticsValue] = [:]
}

enum AnalyticsValue: Equatable {
    case string(String)
    case int(Int)

    var json: Any {
        switch self {
        case .string(let s): return s
        case .int(let i): return i
        }
    }
}

/// Builds GA4 Measurement Protocol requests
/// (https://developers.google.com/analytics/devguides/collection/protocol/ga4).
enum AnalyticsPayload {
    static func endpoint(measurementId: String?, apiSecret: String?) -> URL? {
        guard let measurementId, !measurementId.isEmpty, let apiSecret, !apiSecret.isEmpty else { return nil }
        var c = URLComponents(string: "https://www.google-analytics.com/mp/collect")
        c?.queryItems = [
            URLQueryItem(name: "measurement_id", value: measurementId),
            URLQueryItem(name: "api_secret", value: apiSecret),
        ]
        return c?.url
    }

    /// The request body. GA4 counts a user as active, and groups events into
    /// a session, only when each event carries `session_id` and
    /// `engagement_time_msec`.
    static func body(clientId: String, sessionId: Int, events: [AnalyticsEvent],
                     userProperties: [String: String]) -> Data {
        let obj: [String: Any] = [
            "client_id": clientId,
            "user_properties": userProperties.mapValues { ["value": $0] },
            "events": events.map { e -> [String: Any] in
                var params = e.params.mapValues(\.json)
                params["session_id"] = sessionId
                params["engagement_time_msec"] = 100
                return ["name": e.name, "params": params]
            },
        ]
        return (try? JSONSerialization.data(withJSONObject: obj, options: [.sortedKeys])) ?? Data()
    }

    /// "2026-09": the UTC month, for sending something at most monthly.
    static func monthKey(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC")!
        let c = calendar.dateComponents([.year, .month], from: date)
        return String(format: "%04d-%02d", c.year ?? 0, c.month ?? 0)
    }

    /// Which CLIs have data on this Mac, as one sorted list plus a count.
    static func installedCLIs(_ clis: [CLIKind]) -> AnalyticsEvent {
        let names = clis.map(\.rawValue).sorted()
        return AnalyticsEvent(name: "clis_installed", params: [
            "clis": .string(names.joined(separator: ",")),
            "count": .int(names.count),
        ])
    }
}
