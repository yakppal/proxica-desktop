import AppKit
import OSLog

/// Entry point for all Proxica code. Called once by `ProxicaLoader` after
/// the app has finished launching. Everything Proxica adds starts here, so
/// upstream Ghostty files stay untouched.
@objc(ProxicaBootstrap)
final class ProxicaBootstrap: NSObject {
    static let logger = Logger(subsystem: Bundle.main.bundleIdentifier ?? "com.yakppal.proxica", category: "proxica")

    @objc static func run() {
        // Let upstream's own didFinishLaunching work settle first.
        DispatchQueue.main.async {
            ProxicaBranding.apply()
            ProxicaServices.shared.start()
            ProxicaTabDragWatcher.shared.start()
            ProxicaTabTitles.shared.start()
            ProxicaQuit.start()
            ProxicaAnalytics.shared.start()
            logger.info("Proxica bootstrap complete")
        }
    }
}
