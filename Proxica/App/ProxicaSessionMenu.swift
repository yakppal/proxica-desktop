import AppKit

/// Actions behind Proxica's own menu items: new chats, sidebar filters, the
/// Session menu (which acts on the focused tab's session), and Help.
extension ProxicaMenus {
    private static let lastCLIKey = "proxica.newChat.lastCLI"

    /// The terminal window menu actions apply to: the main window, since a
    /// sheet or panel may be key.
    var terminalWindow: NSWindow? {
        [NSApp.mainWindow, NSApp.keyWindow].compactMap { $0 }.first { $0.windowController is TerminalController }
    }

    /// The session shown in the focused tab, if any.
    var currentSession: DiscoveredSession? {
        (terminalWindow?.windowController as? TerminalController).flatMap { services?.coordinator.session(in: $0) }
    }

    static func rememberCLI(_ cli: CLIKind) {
        UserDefaults.standard.set(cli.rawValue, forKey: lastCLIKey)
    }

    // MARK: New chats

    /// Asks for the CLI (defaulting to the last one used), then the folder.
    @objc func newChat(_ sender: Any?) {
        let host = terminalWindow
        let clis = CLIKind.allCases
        let popup = NSPopUpButton(frame: NSRect(x: 0, y: 0, width: 220, height: 26), pullsDown: false)
        popup.addItems(withTitles: clis.map(\.displayName))
        let last = UserDefaults.standard.string(forKey: Self.lastCLIKey).flatMap(CLIKind.init(rawValue:)) ?? .claude
        popup.selectItem(at: clis.firstIndex(of: last) ?? 0)

        let alert = NSAlert()
        alert.messageText = "New Chat"
        alert.informativeText = "Choose the CLI, then the project folder, then check that folder's options before the chat starts."
        alert.accessoryView = popup
        alert.addButton(withTitle: "Choose Folder…")
        alert.addButton(withTitle: "Cancel")
        let proceed = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .alertFirstButtonReturn else { return }
            let cli = clis[max(popup.indexOfSelectedItem, 0)]
            // The folder panel is a sheet too; open it once this one is gone.
            DispatchQueue.main.async { self?.startNewSession(cli, from: host) }
        }
        if let host { alert.beginSheetModal(for: host, completionHandler: proceed) } else { proceed(alert.runModal()) }
    }

    /// A new chat with the focused tab's CLI in its folder.
    @objc func newChatHere(_ sender: Any?) {
        guard let s = currentSession, let cwd = s.cwd else { return }
        Self.rememberCLI(s.cli)
        services?.coordinator.startNew(s.cli, in: cwd, from: terminalWindow)
    }

    @objc func editDefaults(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let cli = CLIKind(rawValue: raw) else { return }
        editProfile(cli, folder: nil, from: terminalWindow)
    }

    // MARK: Sidebar filters

    @objc func toggleShowAutomated(_ sender: Any?) { services?.sidebar.showAutomated.toggle() }
    @objc func toggleShowArchived(_ sender: Any?) { services?.sidebar.showArchived.toggle() }
    @objc func toggleShowRemoved(_ sender: Any?) { services?.sidebar.showRemoved.toggle() }

    // MARK: Session

    @objc func renameSession(_ sender: Any?) {
        guard let library = services?.library, let s = currentSession else { return }
        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 280, height: 24))
        field.stringValue = library.displayName(s)
        let alert = NSAlert()
        alert.messageText = "Rename Session"
        alert.informativeText = "Only Proxica shows this name; \(s.cli.displayName) keeps its own title."
        alert.accessoryView = field
        alert.addButton(withTitle: "Rename")
        alert.addButton(withTitle: "Cancel")
        alert.window.initialFirstResponder = field
        let apply = { (response: NSApplication.ModalResponse) in
            guard response == .alertFirstButtonReturn else { return }
            library.rename(s, to: field.stringValue)
        }
        if let host = terminalWindow { alert.beginSheetModal(for: host, completionHandler: apply) } else { apply(alert.runModal()) }
    }

    @objc func toggleSessionFavorite(_ sender: Any?) {
        guard let library = services?.library, let s = currentSession else { return }
        library.setFavorite(s, !library.isFavorite(s))
    }

    @objc func toggleSessionArchived(_ sender: Any?) {
        guard let library = services?.library, let s = currentSession else { return }
        library.setArchived(s, !library.isArchived(s))
    }

    @objc func sessionFolderOptions(_ sender: Any?) {
        guard let s = currentSession, let cwd = s.cwd else { return }
        editProfile(s.cli, folder: cwd, from: terminalWindow)
    }

    @objc func copyResumeCommand(_ sender: Any?) {
        guard let library = services?.library, let s = currentSession else { return }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(library.resumeCommandLine(s), forType: .string)
    }

    @objc func showTranscript(_ sender: Any?) {
        guard let s = currentSession else { return }
        NSWorkspace.shared.activateFileViewerSelecting([s.transcriptURL])
    }

    @objc func trashTranscript(_ sender: Any?) {
        guard let library = services?.library, let s = currentSession else { return }
        _ = library.moveToTrash(s, confirmIn: terminalWindow)
    }

    @objc func findSession(_ sender: Any?) {
        guard let sidebar = services?.sidebar else { return }
        let host = terminalWindow
        host?.makeKeyAndOrderFront(nil)
        sidebar.isVisible = true
        sidebar.searchRequest = SidebarState.SearchRequest(window: host.map(ObjectIdentifier.init))
    }

    // MARK: Open Recent and Favorites

    func fillRecent(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let services else { return }
        let recent = services.registry.sessions
            .filter { $0.isAvailable && !$0.isPending && !SessionLibrary.isAutomated($0) }
            .sorted { $0.updatedAt > $1.updatedAt }
            .prefix(10)
        for s in recent { menu.addItem(sessionItem(s)) }
        if recent.isEmpty { menu.addItem(placeholder("No Recent Sessions")) }
    }

    func fillFavorites(_ menu: NSMenu) {
        menu.removeAllItems()
        guard let services else { return }
        for f in services.library.favorites {
            switch f.kind {
            case .folder:
                menu.addItem(menuItem("New \(f.cli.displayName) Chat in \(FolderName.short(f.key))",
                                      #selector(startFavoriteFolder(_:)), represented: "\(f.cli.rawValue)|\(f.key)"))
            case .session:
                let key = DiscoveredSession.key(cli: f.cli, cliSessionId: f.key)
                if let s = services.registry.session(id: key), s.isAvailable { menu.addItem(sessionItem(s)) }
            }
        }
        if menu.items.isEmpty { menu.addItem(placeholder("No Favorites")) }
    }

    private func sessionItem(_ s: DiscoveredSession) -> NSMenuItem {
        let name = services?.library.displayName(s) ?? s.title
        let short = name.count > 60 ? String(name.prefix(59)) + "…" : name
        let item = menuItem(short, #selector(openSessionItem(_:)), represented: s.id)
        item.toolTip = [s.cli.displayName, s.cwd.map(FolderName.short)].compactMap { $0 }.joined(separator: " · ")
        return item
    }

    private func placeholder(_ title: String) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        item.isEnabled = false
        return item
    }

    @objc func openSessionItem(_ sender: NSMenuItem) {
        guard let services, let id = sender.representedObject as? String, let s = services.registry.session(id: id) else { return }
        services.coordinator.open(s, from: terminalWindow)
    }

    @objc func startFavoriteFolder(_ sender: NSMenuItem) {
        guard let raw = sender.representedObject as? String, let bar = raw.firstIndex(of: "|"),
              let cli = CLIKind(rawValue: String(raw[..<bar]))
        else { return }
        Self.rememberCLI(cli)
        services?.coordinator.startNew(cli, in: String(raw[raw.index(after: bar)...]), from: terminalWindow)
    }

    // MARK: Help

    @objc func openHelp(_ sender: Any?) {
        NSWorkspace.shared.open(ProxicaBranding.helpURL)
    }

    @objc func showAcknowledgements(_ sender: Any?) {
        let alert = NSAlert()
        alert.messageText = "Acknowledgements"
        let text = "Proxica's terminal engine is Ghostty.\n\n" + ProxicaBranding.ghosttyLicense
            + "\n\n\nProxica encrypts its database with SQLCipher.\n\n" + ProxicaBranding.sqlcipherLicense
        // Two licenses outgrow an alert's text: show them in a scroll view.
        let scroll = NSTextView.scrollableTextView()
        scroll.frame = NSRect(x: 0, y: 0, width: 460, height: 320)
        if let view = scroll.documentView as? NSTextView {
            view.string = text
            view.isEditable = false
            view.font = .systemFont(ofSize: NSFont.smallSystemFontSize)
            view.textContainerInset = NSSize(width: 4, height: 6)
        }
        alert.accessoryView = scroll
        alert.addButton(withTitle: "OK")
        alert.runModal()
    }
}
