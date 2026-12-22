import AppKit

/// Asks on quit whether to reopen the tabs and their sessions next launch,
/// like macOS's "Reopen windows when logging back in" on shut down. The same
/// dialog warns about tabs still running something, replacing upstream's
/// confirmation. Called from `applicationShouldTerminate` (patch 0008);
/// shut down, restart, log out, and update installs never get here.
@MainActor
enum ProxicaQuit {
    /// The checkbox's last choice, shown ticked or not next time.
    private static let reopenKey = "proxica.resumeOnRestore"
    /// Set by a "don't reopen" quit, read by the next launch's window
    /// restoration (patch 0008), cleared once that launch is done.
    private static let skipRestoreKey = "proxica.skipRestoreOnce"
    private static let keepWindowsKey = "NSQuitAlwaysKeepsWindows"

    private static var reopens: Bool {
        UserDefaults.standard.object(forKey: reopenKey) as? Bool ?? true
    }

    /// True while launching after a "don't reopen" quit.
    nonisolated static var skipsRestore: Bool {
        UserDefaults.standard.bool(forKey: skipRestoreKey)
    }

    private static var windowSaveState: String {
        (NSApp.delegate as? AppDelegate)?.ghostty.config.windowSaveState ?? ""
    }

    /// AppKit decides whether to keep the window state before it asks
    /// `applicationShouldTerminate` and has already saved it by then, so
    /// the dialog can neither turn saving on nor discard what was saved.
    /// Instead saving stays on for the whole run (upstream resets it from
    /// window-save-state at launch and on every config reload), and a "don't
    /// reopen" answer skips restoration on the next launch only. Runs after
    /// launch, when restoration is done, so that flag is cleared here.
    static func start() {
        UserDefaults.standard.removeObject(forKey: skipRestoreKey)
        keepWindowState()
        NotificationCenter.default.addObserver(forName: .ghosttyConfigDidChange, object: nil, queue: .main) { note in
            guard note.object == nil else { return }
            MainActor.assumeIsolated { keepWindowState() }
        }
    }

    private static func keepWindowState() {
        guard windowSaveState != "never" else { return }
        UserDefaults.ghostty.set(true, forKey: keepWindowsKey)
    }

    /// The reply for `applicationShouldTerminate`, or nil to leave the quit
    /// to upstream (with `window-save-state = never` there is nothing to
    /// reopen, so there is nothing to ask).
    static func confirm(windowSaveState: String) -> NSApplication.TerminateReply? {
        guard windowSaveState != "never" else { return nil }

        let busy = TerminalController.all.filter { $0.surfaceTree.contains { $0.needsConfirmQuit } }.count
        let alert = NSAlert()
        alert.messageText = "Quit Proxica?"
        switch busy {
        case 0: break
        case 1: alert.informativeText = "A tab is still running a program. Quitting stops it."
        default: alert.informativeText = "\(busy) tabs are still running programs. Quitting stops them."
        }
        alert.addButton(withTitle: "Quit")
        alert.addButton(withTitle: "Cancel")
        alert.buttons[0].hasDestructiveAction = busy > 0
        alert.showsSuppressionButton = true
        alert.suppressionButton?.title = "Reopen tabs and sessions when Proxica opens again"
        alert.suppressionButton?.state = reopens ? .on : .off
        centerIcon(of: alert)

        guard alert.runModal() == .alertFirstButtonReturn else { return .terminateCancel }

        let reopen = alert.suppressionButton?.state == .on
        UserDefaults.standard.set(reopen, forKey: reopenKey)
        UserDefaults.standard.set(!reopen, forKey: skipRestoreKey)
        return .terminateNow
    }

    /// NSAlert puts its icon at the left edge. It lays out with frames, once,
    /// so after an early layout() the icon can be moved to the middle and
    /// runModal() leaves it there.
    private static func centerIcon(of alert: NSAlert) {
        alert.layout()
        guard let content = alert.window.contentView,
              let icon = imageView(showing: alert.icon, in: content)
        else { return }
        icon.frame.origin.x = ((content.bounds.width - icon.frame.width) / 2).rounded()
    }

    private static func imageView(showing image: NSImage?, in view: NSView) -> NSImageView? {
        if let imageView = view as? NSImageView, imageView.image === image { return imageView }
        for subview in view.subviews {
            if let hit = imageView(showing: image, in: subview) { return hit }
        }
        return nil
    }
}
