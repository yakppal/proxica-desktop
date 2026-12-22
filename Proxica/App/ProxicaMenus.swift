import AppKit
import SwiftUI

/// Proxica's menu bar, built on the upstream main menu. The layout lives in
/// ProxicaMenuLayout.swift, the Session menu's actions in
/// ProxicaSessionMenu.swift.
@MainActor
final class ProxicaMenus: NSObject, NSMenuItemValidation, NSMenuDelegate {
    weak var services: ProxicaServices?
    /// Session › Open Recent and Session › Favorites, rebuilt when opened.
    var recentMenu: NSMenu?
    var favoritesMenu: NSMenu?
    /// Window › Tabs items that stand in for the ones AppKit inserts.
    var tabItems: [NSMenuItem] = []
    var menuObservers: [NSObjectProtocol] = []

    init(services: ProxicaServices) {
        self.services = services
    }

    func install() {
        guard let main = NSApp.mainMenu else { return }
        retargetAppMenu(main)
        layOut(main)
    }

    /// CLIs offered for new sessions: the main three always, the others once
    /// they have been used on this Mac.
    static var availableCLIs: [CLIKind] {
        let env = SessionEnvironment.current
        return CLIKind.allCases.filter { $0.isPrimary || env.hasData(for: $0) }
    }

    /// Points upstream app-menu items at Proxica: Settings opens Proxica
    /// Settings instead of Ghostty's config file, About shows Proxica, and
    /// the link to Ghostty's documentation is removed.
    private func retargetAppMenu(_ menu: NSMenu) {
        for item in menu.items {
            switch item.action.map(NSStringFromSelector) {
            case "openConfig:":
                item.title = "Settings…"
                item.target = self
                item.action = #selector(openSettings(_:))
            case "showAbout:":
                item.title = "About Proxica"
                item.target = self
                item.action = #selector(showAbout(_:))
            case "showHelp:":
                item.isHidden = true
            default:
                break
            }
            if let sub = item.submenu { retargetAppMenu(sub) }
        }
    }

    @objc func openSettings(_ sender: Any?) {
        ProxicaSettingsWindow.show()
    }

    @objc func showAbout(_ sender: Any?) {
        let credits = NSMutableAttributedString(
            string: "AI coding sessions, one sidebar.\n\nTerminal engine: Ghostty, © Mitchell Hashimoto and Ghostty contributors, MIT License.",
            attributes: [.font: NSFont.systemFont(ofSize: 11), .foregroundColor: NSColor.secondaryLabelColor]
        )
        NSApp.orderFrontStandardAboutPanel(options: [
            .applicationName: "Proxica",
            .credits: credits,
        ])
        NSApp.activate(ignoringOtherApps: true)
    }

    @objc func toggleSidebar(_ sender: Any?) {
        services?.sidebar.isVisible.toggle()
    }

    @objc func newSession(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let cli = CLIKind(rawValue: raw) else { return }
        startNewSession(cli, from: NSApp.keyWindow)
    }

    /// Asks for a folder, then shows that folder's options, where Save & New
    /// Chat starts the session.
    func startNewSession(_ cli: CLIKind, from window: NSWindow?) {
        Self.rememberCLI(cli)
        let host = window ?? NSApp.keyWindow
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.prompt = "Choose"
        panel.message = "Choose the project folder for the new \(cli.displayName) session."
        if let pwd = (host?.windowController as? BaseTerminalController)?.focusedSurface?.pwd {
            panel.directoryURL = URL(fileURLWithPath: pwd, isDirectory: true)
        }
        let run = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url else { return }
            // After the panel's sheet has gone: a window shows one sheet at
            // a time.
            DispatchQueue.main.async { self?.editProfile(cli, folder: url.path, from: host) }
        }
        if let host { panel.beginSheetModal(for: host, completionHandler: run) } else { run(panel.runModal()) }
    }

    /// Shows the options sheet for `cli` in `folder`, or for the CLI's
    /// All-folders defaults when `folder` is nil.
    func editProfile(_ cli: CLIKind, folder: String?, from window: NSWindow?) {
        guard let services else { return }
        let library = services.library
        let host = window ?? NSApp.keyWindow
        let own = folder.map { library.hasOwnProfile(cli: cli, folder: $0) } ?? true
        let sample = folder.flatMap { f in services.registry.sessions.first { $0.cli == cli && $0.cwd == f && $0.isAvailable } }

        var sheetWindow: NSWindow?
        let close = { [weak host] in
            guard let sheetWindow else { return }
            if let host { host.endSheet(sheetWindow) } else { sheetWindow.close() }
        }
        let view = ProfileEditorSheet(
            cli: cli,
            folder: folder,
            profile: library.profile(cli: cli, folder: folder),
            usingDefaults: !own,
            sampleSession: sample,
            catalog: services.catalog,
            // A folder inherits the CLI default's appearance, which in turn
            // inherits Proxica Settings.
            inheritedAppearance: folder == nil
                ? ProxicaConfigFile.effectiveAppearance()
                : (library.profile(cli: cli, folder: nil).appearance ?? TerminalAppearance()).over(ProxicaConfigFile.effectiveAppearance()),
            onSave: { profile in
                close()
                library.saveProfile(profile, folder: folder)
            },
            onSaveAndStart: folder.map { f in
                { profile in
                    close()
                    library.saveProfile(profile, folder: f)
                    services.coordinator.startNew(cli, in: f, from: host)
                }
            },
            onReset: (folder != nil && own) ? {
                close()
                if let folder { library.resetProfile(cli: cli, folder: folder) }
            } : nil,
            onEditDefaults: folder == nil ? nil : { [weak self] in
                close()
                DispatchQueue.main.async { self?.editProfile(cli, folder: nil, from: host) }
            },
            onCancel: { close() }
        )
        let w = NSWindow(contentViewController: NSHostingController(rootView: view))
        w.title = "\(cli.displayName) Options"
        sheetWindow = w
        if let host { host.beginSheet(w) } else { w.center(); w.makeKeyAndOrderFront(nil) }
    }

    func validateMenuItem(_ item: NSMenuItem) -> Bool {
        guard let services, let action = item.action else { return true }
        let sidebar = services.sidebar
        let library = services.library
        let session = currentSession
        switch action {
        case #selector(toggleSidebar(_:)):
            item.title = sidebar.isVisible ? "Hide Session Sidebar" : "Show Session Sidebar"
        case #selector(toggleShowAutomated(_:)):
            item.state = sidebar.showAutomated ? .on : .off
        case #selector(toggleShowArchived(_:)):
            item.state = sidebar.showArchived ? .on : .off
        case #selector(toggleShowRemoved(_:)):
            item.state = sidebar.showRemoved ? .on : .off
        case #selector(newChatHere(_:)), #selector(sessionFolderOptions(_:)):
            return session?.cwd != nil
        case #selector(toggleSessionFavorite(_:)):
            item.title = session.map(library.isFavorite) == true ? "Remove from Favorites" : "Add to Favorites"
            return session.map { !$0.isPending } ?? false
        case #selector(toggleSessionArchived(_:)):
            item.title = session.map(library.isArchived) == true ? "Unarchive" : "Archive"
            return session.map { !$0.isPending } ?? false
        case #selector(renameSession(_:)):
            return session.map { !$0.isPending } ?? false
        case #selector(copyResumeCommand(_:)), #selector(showTranscript(_:)), #selector(trashTranscript(_:)):
            // These need the transcript.
            return session.map { !$0.isPending && $0.isAvailable } ?? false
        default:
            break
        }
        return true
    }
}

extension Sequence where Element: Hashable {
    /// Elements in order with later duplicates removed.
    func uniqued() -> [Element] {
        var seen = Set<Element>()
        return filter { seen.insert($0).inserted }
    }
}
