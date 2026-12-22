import AppKit

/// Anonymous usage analytics, sent to GA4 over the Measurement Protocol.
///
/// Active only in builds that carry `ProxicaGAMeasurementID` and
/// `ProxicaGAAPISecret` in Info.plist (scripts/build.sh adds them to
/// Release builds from .env) and while "Share anonymous usage data" is on in
/// Settings. The client id is a random UUID made on first launch. Events
/// carry counts and categories only (see AnalyticsPayload): never paths,
/// folder names, prompts, chat titles, or session ids.
@MainActor
final class ProxicaAnalytics {
    static let shared = ProxicaAnalytics()

    /// Settings › Advanced; on unless the user turns it off.
    static let enabledKey = "proxica.analytics.enabled"
    private static let clientIdKey = "proxica.analytics.clientId"
    private static let clisMonthKey = "proxica.analytics.clisMonth"

    private let endpoint: URL?
    private let sessionId = Int(Date().timeIntervalSince1970)
    /// Features already reported this launch: each is sent once per launch.
    private var featuresSent: Set<String> = []

    private init() {
        let info = Bundle.main.infoDictionary
        endpoint = AnalyticsPayload.endpoint(measurementId: info?["ProxicaGAMeasurementID"] as? String,
                                             apiSecret: info?["ProxicaGAAPISecret"] as? String)
    }

    private var isOn: Bool {
        endpoint != nil && (UserDefaults.standard.object(forKey: Self.enabledKey) as? Bool ?? true)
    }

    private var clientId: String {
        if let id = UserDefaults.standard.string(forKey: Self.clientIdKey) { return id }
        let id = UUID().uuidString.lowercased()
        UserDefaults.standard.set(id, forKey: Self.clientIdKey)
        return id
    }

    /// At launch: the app opened, and once a month which CLIs are installed.
    func start() {
        track(AnalyticsEvent(name: "app_open"))
        let month = AnalyticsPayload.monthKey(Date())
        guard isOn, UserDefaults.standard.string(forKey: Self.clisMonthKey) != month else { return }
        let env = SessionEnvironment.current
        track(AnalyticsPayload.installedCLIs(CLIKind.allCases.filter { env.hasData(for: $0) }))
        UserDefaults.standard.set(month, forKey: Self.clisMonthKey)
    }

    /// A session shown in a tab: `action` is focus, resume, attach, new or
    /// restore.
    func session(_ action: String, cli: CLIKind) {
        track(AnalyticsEvent(name: "session_open", params: ["action": .string(action), "cli": .string(cli.rawValue)]))
    }

    /// A feature used, reported once per launch.
    func feature(_ name: String) {
        guard featuresSent.insert(name).inserted else { return }
        track(AnalyticsEvent(name: "feature_use", params: ["feature": .string(name)]))
    }

    private func track(_ event: AnalyticsEvent) {
        guard isOn, let endpoint else { return }
        var request = URLRequest(url: endpoint)
        request.httpMethod = "POST"
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.httpBody = AnalyticsPayload.body(clientId: clientId, sessionId: sessionId, events: [event],
                                                 userProperties: Self.userProperties)
        URLSession.shared.dataTask(with: request).resume()
    }

    private static let userProperties: [String: String] = {
        let v = ProcessInfo.processInfo.operatingSystemVersion
        var arch = "arm64"
        #if arch(x86_64)
        arch = "x86_64"
        #endif
        return [
            "app_version": Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "unknown",
            "macos_version": "\(v.majorVersion).\(v.minorVersion)",
            "cpu_arch": arch,
        ]
    }()
}
