import AppKit

/// Proxica's menu bar: Proxica · File · Edit · View · Session · Window · Help.
///
/// Built at runtime from the upstream main menu. Upstream items are found by
/// action selector and moved, so they keep Ghostty's actions and the
/// shortcuts Ghostty syncs from its keybinds. A missing anchor is logged and
/// skipped; the rest of the layout still applies.
///
/// New shortcuts all use ⌘ so they never take a key from the terminal, and
/// avoid Ghostty's default keybinds (⌘K is clear screen, for example).
extension ProxicaMenus {
    func layOut(_ main: NSMenu) {
        if let app = main.items.first?.submenu { layOutApp(app) }
        if let file = topMenu(main, holding: "newTab:") { layOutFile(file) }
        if let view = topMenu(main, holding: "increaseFontSize:") { layOutView(view) }
        let window = NSApp.windowsMenu ?? topMenu(main, holding: "performMiniaturize:")
        if let window { layOutWindow(window) }
        insertSessionMenu(into: main, before: window)
        if let help = NSApp.helpMenu ?? topMenu(main, holding: "showHelp:") { layOutHelp(help) }
    }

    // MARK: Finding upstream items

    static func find(_ selector: String, in menu: NSMenu) -> NSMenuItem? {
        for item in menu.items {
            if item.action.map(NSStringFromSelector) == selector { return item }
            if let sub = item.submenu, let hit = find(selector, in: sub) { return hit }
        }
        return nil
    }

    private func topMenu(_ main: NSMenu, holding selector: String) -> NSMenu? {
        main.items.lazy.compactMap(\.submenu).first { Self.find(selector, in: $0) != nil }
    }

    /// Removes an upstream item from its menu so it can be placed elsewhere.
    private func take(_ selector: String, from menu: NSMenu) -> NSMenuItem? {
        guard let item = Self.find(selector, in: menu) else {
            ProxicaBootstrap.logger.warning("menu item \(selector, privacy: .public) not found; layout skips it")
            return nil
        }
        item.menu?.removeItem(item)
        return item
    }

    /// Removes the item whose submenu holds `selector` ("Select Split ▸").
    private func takeParent(of selector: String, from menu: NSMenu) -> NSMenuItem? {
        guard let parent = Self.find(selector, in: menu)?.menu,
              let item = menu.items.first(where: { $0.submenu === parent })
        else {
            ProxicaBootstrap.logger.warning("submenu with \(selector, privacy: .public) not found; layout skips it")
            return nil
        }
        menu.removeItem(item)
        return item
    }

    func menuItem(_ title: String, _ action: Selector, key: String = "", _ modifiers: NSEvent.ModifierFlags = .command,
                  represented: Any? = nil) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
        item.keyEquivalentModifierMask = modifiers
        item.target = self
        item.representedObject = represented
        return item
    }

    private func submenuItem(_ title: String, _ items: [NSMenuItem]) -> NSMenuItem {
        let item = NSMenuItem(title: title, action: nil, keyEquivalent: "")
        let menu = NSMenu(title: title)
        items.forEach(menu.addItem)
        item.submenu = menu
        return item
    }

    /// Drops separators left leading, trailing, or doubled by moved items.
    private func tidySeparators(_ menu: NSMenu) {
        var previousWasSeparator = true
        for item in menu.items {
            if item.isSeparatorItem, previousWasSeparator { menu.removeItem(item); continue }
            if !item.isHidden { previousWasSeparator = item.isSeparatorItem }
        }
        while let last = menu.items.last, last.isSeparatorItem { menu.removeItem(last) }
    }

    // MARK: Proxica

    private func layOutApp(_ app: NSMenu) {
        guard let settings = Self.find("openSettings:", in: app) else { return }
        let defaults = CLIKind.allCases.map { menuItem("\($0.displayName)…", #selector(editDefaults(_:)), represented: $0.rawValue) }
        app.insertItem(submenuItem("Default Folder Options", defaults), at: app.index(of: settings) + 1)
    }

    // MARK: File

    private func layOutFile(_ file: NSMenu) {
        guard let newTab = Self.find("newTab:", in: file) else { return }
        let with = CLIKind.allCases.map { menuItem("\($0.displayName)…", #selector(newSession(_:)), represented: $0.rawValue) }
        let items = [
            .separator(),
            menuItem("New Chat…", #selector(newChat(_:)), key: "n", [.command, .shift]),
            menuItem("New Chat Here", #selector(newChatHere(_:)), key: "n", [.command, .option]),
            submenuItem("New Chat With", with),
        ]
        var index = file.index(of: newTab) + 1
        for item in items {
            file.insertItem(item, at: index)
            index += 1
        }
    }

    // MARK: View

    private func layOutView(_ view: NSMenu) {
        // ⌃⌘S is the standard macOS sidebar shortcut; ⌘0 is taken by
        // Ghostty's Reset Font Size.
        let top = [
            menuItem("Show Session Sidebar", #selector(toggleSidebar(_:)), key: "s", [.command, .control]),
            menuItem("Show Automated Sessions", #selector(toggleShowAutomated(_:))),
            menuItem("Show Archived Sessions", #selector(toggleShowArchived(_:))),
            menuItem("Show Removed Sessions", #selector(toggleShowRemoved(_:))),
            .separator(),
        ]
        for (i, item) in top.enumerated() { view.insertItem(item, at: i) }

        if let inspector = take("toggleTerminalInspector:", from: view) {
            view.addItem(.separator())
            view.addItem(submenuItem("Developer", [inspector]))
        }
        tidySeparators(view)
    }

    // MARK: Window

    private func layOutWindow(_ window: NSMenu) {
        // Splits: Ghostty's split navigation and resizing, in one submenu
        // where "Zoom Split" used to start.
        let anchor = Self.find("splitZoom:", in: window).map { window.index(of: $0) } ?? window.items.count
        var splits = ["splitZoom:", "splitMoveFocusPrevious:", "splitMoveFocusNext:"].compactMap { take($0, from: window) }
        splits += [takeParent(of: "splitMoveFocusAbove:", from: window), takeParent(of: "equalizeSplits:", from: window)].compactMap { $0 }

        // Tabs: AppKit inserts its tab items into the Window menu on its
        // own. Proxica shows the same actions in a submenu and hides
        // AppKit's copies whenever they appear.
        tabItems = [
            ("Show Previous Tab", "selectPreviousTab:", "\t", NSEvent.ModifierFlags([.control, .shift])),
            ("Show Next Tab", "selectNextTab:", "\t", NSEvent.ModifierFlags.control),
            ("Move Tab to New Window", "moveTabToNewWindow:", "", NSEvent.ModifierFlags.command),
            ("Merge All Windows", "mergeAllWindows:", "", NSEvent.ModifierFlags.command),
        ].map { title, selector, key, mods in
            let item = NSMenuItem(title: title, action: NSSelectorFromString(selector), keyEquivalent: key)
            item.keyEquivalentModifierMask = mods
            return item  // no target: the key window handles and validates it
        }

        var index = min(anchor, window.items.count)
        window.insertItem(.separator(), at: index)
        window.insertItem(submenuItem("Tabs", tabItems), at: index + 1)
        index += 2
        if !splits.isEmpty {
            window.insertItem(submenuItem("Splits", splits), at: index)
        }

        // "Use as Default" saves the Float on Top state as the default for
        // new windows; say so.
        Self.find("useAsDefault:", in: window)?.title = "Float New Windows the Same Way"

        hideSystemTabItems(in: window)
        // AppKit also hides and shows its own items (display moves, window
        // sets) as state changes; tidy again whenever the menu opens.
        if window.delegate == nil { window.delegate = self }
        menuObservers.append(NotificationCenter.default.addObserver(
            forName: NSMenu.didAddItemNotification, object: window, queue: .main
        ) { [weak self, weak window] _ in
            MainActor.assumeIsolated {
                if let window { self?.hideSystemTabItems(in: window) }
            }
        })
        tidySeparators(window)
    }

    /// Hides the tab items AppKit adds to the Window menu; the Tabs
    /// submenu has them. Hidden items take no part in shortcut matching.
    private func hideSystemTabItems(in window: NSMenu) {
        let selectors: Set<String> = ["selectPreviousTab:", "selectNextTab:", "moveTabToNewWindow:", "mergeAllWindows:"]
        for item in window.items where !item.isHidden && !tabItems.contains(where: { $0 === item }) {
            if let action = item.action, selectors.contains(NSStringFromSelector(action)) { item.isHidden = true }
        }
        hideRedundantSeparators(in: window)
    }

    /// Hides separators that would show doubled, leading, or trailing once
    /// hidden items are left out. Hidden rather than removed, since AppKit
    /// owns some of them.
    private func hideRedundantSeparators(in menu: NSMenu) {
        var previousVisibleIsSeparator = true
        var lastVisibleSeparator: NSMenuItem?
        for item in menu.items {
            if item.isSeparatorItem {
                item.isHidden = previousVisibleIsSeparator
                if !item.isHidden { previousVisibleIsSeparator = true; lastVisibleSeparator = item }
            } else if !item.isHidden {
                previousVisibleIsSeparator = false
                lastVisibleSeparator = nil
            }
        }
        lastVisibleSeparator?.isHidden = true
    }

    // MARK: Session

    private func insertSessionMenu(into main: NSMenu, before window: NSMenu?) {
        let recent = NSMenu(title: "Open Recent")
        recent.delegate = self
        recentMenu = recent
        let favorites = NSMenu(title: "Favorites")
        favorites.delegate = self
        favoritesMenu = favorites
        let recentItem = NSMenuItem(title: "Open Recent", action: nil, keyEquivalent: "")
        recentItem.submenu = recent
        let favoritesItem = NSMenuItem(title: "Favorites", action: nil, keyEquivalent: "")
        favoritesItem.submenu = favorites

        let items = [
            menuItem("Rename…", #selector(renameSession(_:))),
            menuItem("Add to Favorites", #selector(toggleSessionFavorite(_:))),
            menuItem("Archive", #selector(toggleSessionArchived(_:))),
            menuItem("Folder Options…", #selector(sessionFolderOptions(_:))),
            .separator(),
            menuItem("Copy Resume Command", #selector(copyResumeCommand(_:))),
            menuItem("Show Transcript in Finder", #selector(showTranscript(_:))),
            menuItem("Move Transcript to Trash…", #selector(trashTranscript(_:))),
            .separator(),
            recentItem,
            favoritesItem,
            .separator(),
            menuItem("Find Session…", #selector(findSession(_:)), key: "o", [.command, .shift]),
        ]
        let session = submenuItem("Session", items)
        let index = window.flatMap { w in main.items.firstIndex { $0.submenu === w } } ?? max(main.items.count - 1, 0)
        main.insertItem(session, at: index)
    }

    /// Rebuilds Open Recent and Favorites each time they open.
    func menuNeedsUpdate(_ menu: NSMenu) {
        if menu === recentMenu { fillRecent(menu) }
        if menu === favoritesMenu { fillFavorites(menu) }
        if menu === NSApp.windowsMenu { hideSystemTabItems(in: menu) }
    }

    // MARK: Help

    private func layOutHelp(_ help: NSMenu) {
        help.addItem(menuItem("Proxica Help", #selector(openHelp(_:))))
        help.addItem(.separator())
        help.addItem(menuItem("Acknowledgements", #selector(showAcknowledgements(_:))))
    }
}
