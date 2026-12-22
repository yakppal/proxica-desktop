import SwiftUI

/// The session sidebar shown on the left of every terminal window.
struct ProxicaSidebarView: View {
    weak var controller: TerminalController?

    @ObservedObject private var registry = ProxicaServices.shared.registry
    @ObservedObject private var library = ProxicaServices.shared.library
    @ObservedObject private var coordinator = ProxicaServices.shared.coordinator
    @ObservedObject private var sidebar = ProxicaServices.shared.sidebar
    @ObservedObject private var optionSync = ProxicaServices.shared.optionSync

    @State private var search = ""
    /// Project folders showing all sessions instead of the latest few.
    @State private var expandedFolders: Set<String> = []
    @State private var renaming: DiscoveredSession?
    @State private var renameText = ""
    /// The option prompt whose popover is open, by prompt id.
    @State private var shownPrompt: String?
    /// Prompts this window has already opened on its own.
    @State private var autoShown: Set<String> = []
    /// Session rows currently on screen.
    @State private var visibleRows: Set<String> = []
    @FocusState private var searchFocused: Bool

    private static let collapsedLimit = 5

    private var window: NSWindow? { controller?.window }
    private var group: ObjectIdentifier? { SessionCoordinator.group(of: window) }

    var body: some View {
        let listing = library.listing(search: search, showAutomated: sidebar.showAutomated,
                                      showArchived: sidebar.showArchived, showRemoved: sidebar.showRemoved)

        VStack(spacing: 0) {
            header(listing)
            Divider()
            if registry.lastScan == nil {
                placeholder("Looking for sessions…")
            } else if listing.favoriteFolders.isEmpty && listing.favoriteSessions.isEmpty && listing.groups.isEmpty {
                placeholder(search.isEmpty ? "No Claude Code, Codex, or Gemini CLI sessions yet." : "No sessions match “\(search)”.")
            } else {
                // Relative times ("2m") refresh on their own.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    list(listing, now: context.date)
                }
            }
            Divider()
            footer(listing)
        }
        .background(VisualEffectBackground())
        .onReceive(optionSync.$pending) { pending in autoShow(pending) }
        .alert("Rename Session", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $renameText)
            Button("Rename") {
                if let s = renaming { library.rename(s, to: renameText) }
                renaming = nil
            }
            Button("Use Original Title") {
                if let s = renaming { library.rename(s, to: "") }
                renaming = nil
            }
            Button("Cancel", role: .cancel) { renaming = nil }
        } message: {
            Text(renaming.map { "Original title: \($0.title)" } ?? "")
        }
    }

    /// Opens a new prompt's popover once, in the window its session is
    /// open in. Dismissed, it stays reachable from the row's badge.
    private func autoShow(_ pending: [String: OptionPrompt]) {
        guard sidebar.isVisible, shownPrompt == nil else { return }
        // Debug builds can open the prompt for any session, to check the
        // popover without a session running in this window.
        var anywhere = false
        #if DEBUG
        anywhere = ProcessInfo.processInfo.environment["PROXICA_OPTION_SYNC_AUTOSHOW"] == "1"
        #endif
        guard anywhere || window?.isKeyWindow == true else { return }
        for (key, p) in pending where !autoShown.contains(p.id) && visibleRows.contains(key) {
            guard let s = registry.session(id: key), anywhere || coordinator.isOpen(s, inGroup: group) else { continue }
            autoShown.insert(p.id)
            OptionSync.trace("autoShow \(p.id) in window \(window?.title ?? "-")")
            shownPrompt = p.id
            return
        }
    }

    // MARK: Sections

    /// Keys of every folder currently listed.
    private func folderKeys(_ listing: SessionLibrary.Listing) -> Set<String> {
        Set(listing.byCLI.flatMap { cg in cg.groups.map { cg.cli.rawValue + "|" + $0.folder } })
    }

    private func header(_ listing: SessionLibrary.Listing) -> some View {
        let keys = folderKeys(listing)
        let cliKeys = Set(listing.byCLI.map { "cli:" + $0.cli.rawValue })
        // "Expand" when every folder is folded already, else "Collapse".
        let allCollapsed = !keys.isEmpty && keys.isSubset(of: sidebar.collapsed)
        return HStack(spacing: 6) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search sessions", text: $search)
                    .textFieldStyle(.plain)
                    .focused($searchFocused)
                    .onChange(of: sidebar.searchRequest) { request in
                        guard let request, request.window == nil || request.window == window.map(ObjectIdentifier.init) else { return }
                        searchFocused = true
                    }
                if !search.isEmpty {
                    Button { search = "" } label: { Image(systemName: "xmark.circle.fill") }
                        .buttonStyle(.plain)
                        .foregroundStyle(.secondary)
                        .accessibilityLabel("Clear search")
                }
            }
            .padding(.horizontal, 7)
            .padding(.vertical, 5)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor).opacity(0.6)))

            Menu {
                ForEach(ProxicaMenus.availableCLIs, id: \.self) { cli in
                    Button("New \(cli.displayName) Session…") {
                        ProxicaServices.shared.menus?.startNewSession(cli, from: window)
                    }
                }
                Divider()
                Menu("Default Options") {
                    ForEach(ProxicaMenus.availableCLIs, id: \.self) { cli in
                        Button("\(cli.displayName)…") {
                            ProxicaServices.shared.menus?.editProfile(cli, folder: nil, from: window)
                        }
                    }
                }
            } label: {
                Image(systemName: "plus")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("New session")
            .accessibilityLabel("New session")

            Button {
                if allCollapsed {
                    sidebar.collapsed.subtract(keys.union(cliKeys))
                    expandedFolders.removeAll()
                } else {
                    // Fold folders but keep CLI sections open, so the folder
                    // list stays visible as an overview.
                    sidebar.collapsed.formUnion(keys)
                    sidebar.collapsed.subtract(cliKeys)
                }
            } label: {
                Image(systemName: allCollapsed ? "rectangle.expand.vertical" : "rectangle.compress.vertical")
            }
            .buttonStyle(.borderless)
            .disabled(keys.isEmpty)
            .help(allCollapsed ? "Expand All" : "Collapse All")
            .accessibilityLabel(allCollapsed ? "Expand all folders" : "Collapse all folders")

            Button {
                sidebar.isVisible = false
            } label: {
                Image(systemName: "sidebar.left")
            }
            .buttonStyle(.borderless)
            .help("Hide Sidebar (⌃⌘S)")
            .accessibilityLabel("Hide sidebar")
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
    }

    private var searching: Bool { !search.trimmingCharacters(in: .whitespaces).isEmpty }

    private func isCollapsed(_ key: String) -> Bool {
        !searching && sidebar.collapsed.contains(key)
    }

    private func list(_ listing: SessionLibrary.Listing, now: Date) -> some View {
        List {
            if !listing.favoriteFolders.isEmpty || !listing.favoriteSessions.isEmpty {
                Section {
                    ForEach(listing.favoriteFolders) { f in
                        let key = "fav|" + f.id
                        folderRow(f.cli, f.group, key: key, showCLI: true)
                        if !isCollapsed(key) {
                            sessionRows(f.group, key: key, now: now, indent: 14)
                        }
                    }
                    ForEach(listing.favoriteSessions) { row($0, now: now, showFolder: true, indent: 0, showCLI: true) }
                } header: {
                    Text("Favorites")
                }
            }
            // Each CLI is a card: its header, then its folders; the last
            // visible row closes the card.
            ForEach(listing.byCLI) { cg in
                let open = !isCollapsed("cli:" + cg.cli.rawValue) && !cg.groups.isEmpty
                Section {
                    cliHeader(cg)
                        .listRowBackground(CLICardPiece(cli: cg.cli, part: open ? .top : .single))
                    if open {
                        ForEach(cg.groups) { g in
                            let key = cg.cli.rawValue + "|" + g.folder
                            let last = g.id == cg.groups.last?.id
                            let folderOpen = !isCollapsed(key) && !g.sessions.isEmpty
                            folderRow(cg.cli, g, key: key, showCLI: false)
                                .listRowBackground(CLICardPiece(cli: cg.cli, part: last && !folderOpen ? .bottom : .middle))
                            if folderOpen {
                                sessionRows(g, key: key, now: now, indent: 14, card: cg.cli, closesCard: last)
                            }
                        }
                    }
                }
            }
        }
        .listStyle(.sidebar)
        .scrollContentBackground(.hidden)
    }

    private func folderRow(_ cli: CLIKind, _ g: SessionLibrary.ProjectGroup, key: String, showCLI: Bool) -> some View {
        let known = !g.folder.isEmpty
        let favorite = known && library.isFavoriteFolder(cli: cli, folder: g.folder)
        return ProxicaFolderRow(
            cli: cli,
            group: g,
            collapsed: isCollapsed(key),
            hasOwnOptions: known && library.hasOwnProfile(cli: cli, folder: g.folder),
            permissive: known && library.isFolderPermissive(cli: cli, folder: g.folder),
            showCLI: showCLI,
            favorite: favorite,
            onToggle: { sidebar.toggleCollapsed(key) },
            onNewChat: { coordinator.startNew(cli, in: g.folder, from: window) },
            onEdit: { ProxicaServices.shared.menus?.editProfile(cli, folder: g.folder, from: window) },
            onFavorite: { library.setFavoriteFolder(cli: cli, folder: g.folder, !favorite) },
            onLocate: { library.locateMovedFolder(g.folder, cli: cli, in: window) }
        )
    }

    /// Sessions of one folder, the latest few unless expanded or searching.
    @ViewBuilder
    /// `closesCard`: the last of these rows draws the bottom of `card`.
    private func sessionRows(_ g: SessionLibrary.ProjectGroup, key: String, now: Date, indent: CGFloat,
                             card: CLIKind? = nil, closesCard: Bool = false) -> some View {
        let expanded = expandedFolders.contains(key) || searching
        let shown = expanded ? g.sessions : Array(g.sessions.prefix(Self.collapsedLimit))
        let more = !expanded && g.sessions.count > Self.collapsedLimit
        ForEach(shown) { s in
            let part: CLICardPiece.Part = closesCard && !more && s.id == shown.last?.id ? .bottom : .middle
            row(s, now: now, showFolder: false, indent: indent, card: card, cardPart: part)
        }
        if more {
            Button("Show \(g.sessions.count - Self.collapsedLimit) more") {
                expandedFolders.insert(key)
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
            .font(.caption)
            .padding(.leading, indent + 16)
            .listRowBackground(card.map { CLICardPiece(cli: $0, part: closesCard ? .bottom : .middle) })
        }
    }

    /// The top of a CLI's card: logo, name, how much is there, what runs.
    private func cliHeader(_ cg: SessionLibrary.CLIGroup) -> some View {
        let key = "cli:" + cg.cli.rawValue
        let collapsed = isCollapsed(key)
        let sessions = cg.groups.flatMap(\.sessions)
        let busy = sessions.filter { $0.activity == .busy }.count
        let idle = sessions.filter { $0.activity == .idle }.count
        let folders = cg.groups.count
        return HStack(spacing: 8) {
            Button {
                sidebar.toggleCollapsed(key)
            } label: {
                HStack(spacing: 9) {
                    CLILogoTile(cli: cg.cli, size: 26)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(cg.cli.displayName)
                            .font(.system(size: 13, weight: .bold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text("\(Self.plural(folders, "folder")) · \(Self.plural(cg.count, "session"))")
                            .font(.system(size: 10.5))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    Spacer(minLength: 4)
                    if busy > 0 { StatusChip(count: busy, label: "busy", color: StatusColor.busy) }
                    if idle > 0 { StatusChip(count: idle, label: "idle", color: StatusColor.idle) }
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .foregroundStyle(.secondary)
                        .frame(width: 10)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(cg.cli.displayName), \(Self.plural(folders, "folder")), \(Self.plural(cg.count, "session")), \(busy) busy, \(idle) idle\(collapsed ? ", collapsed" : "")")

            Button {
                ProxicaServices.shared.menus?.editProfile(cg.cli, folder: nil, from: window)
            } label: {
                Image(systemName: "slider.horizontal.3")
            }
            .buttonStyle(.borderless)
            .help("\(cg.cli.displayName) options for all folders")
            .accessibilityLabel("\(cg.cli.displayName) default options")
        }
        .padding(.vertical, 5)
        .accessibilityActions {
            Button("Edit \(cg.cli.displayName) default options") {
                ProxicaServices.shared.menus?.editProfile(cg.cli, folder: nil, from: window)
            }
        }
    }

    private static func plural(_ n: Int, _ word: String) -> String {
        "\(n) \(word)" + (n == 1 ? "" : "s")
    }

    private func row(_ s: DiscoveredSession, now: Date, showFolder: Bool, indent: CGFloat, showCLI: Bool = false,
                     card: CLIKind? = nil, cardPart: CLICardPiece.Part = .middle) -> some View {
        let here = coordinator.isOpen(s, inGroup: group)
        let elsewhere = !here && coordinator.isOpenElsewhere(s, thanGroup: group)
        let favorite = library.isFavorite(s)
        return ProxicaSessionRow(
            session: s,
            name: library.displayName(s),
            favorite: favorite,
            showCLI: showCLI,
            archived: library.isArchived(s),
            permissive: library.isPermissive(s),
            openHere: here,
            openElsewhere: elsewhere,
            folder: showFolder ? s.cwd.map(FolderName.short) : nil,
            now: now,
            prompt: optionSync.prompt(for: s.id),
            shownPrompt: $shownPrompt,
            effort: s.process == nil ? nil : optionSync.efforts[s.id],
            onFavorite: { library.setFavorite(s, !favorite) }
        )
        .padding(.leading, indent)
        .contentShape(Rectangle())
        // A popover needs its row on screen; a prompt for a row further
        // down opens when the row scrolls into view.
        .onAppear {
            visibleRows.insert(s.id)
            autoShow(optionSync.pending)
        }
        .onDisappear { visibleRows.remove(s.id) }
        // Rows have no selection or highlight: a double click opens, and the
        // status dot shows what is running.
        .simultaneousGesture(TapGesture(count: 2).onEnded { coordinator.open(s, from: window) })
        .accessibilityAction { coordinator.open(s, from: window) }
        .listRowBackground(card.map { CLICardPiece(cli: $0, part: cardPart) })
        .contextMenu { contextMenu(s) }
    }

    @ViewBuilder
    private func contextMenu(_ s: DiscoveredSession) -> some View {
        if s.isPending {
            // A new chat has no transcript yet: nothing to resume, rename,
            // or move to the Trash until its first prompt.
            Button("Open") { coordinator.open(s, from: window) }
            Button("Edit Folder Options…") {
                if let cwd = s.cwd { ProxicaServices.shared.menus?.editProfile(s.cli, folder: cwd, from: window) }
            }
            .disabled(s.cwd == nil)
            if s.process == nil {
                Divider()
                Button("Remove") { ProxicaServices.shared.registry.removeDraft(key: s.id) }
            }
        } else {
            sessionMenu(s)
        }
    }

    @ViewBuilder
    private func sessionMenu(_ s: DiscoveredSession) -> some View {
        Button("Open") { coordinator.open(s, from: window) }
        Button("Open in New Tab") { coordinator.open(s, from: window, mode: .newTab) }
        Button("Open in New Window") { coordinator.open(s, from: window, mode: .newWindow) }
        Button("Edit Folder Options…") {
            if let cwd = s.cwd { ProxicaServices.shared.menus?.editProfile(s.cli, folder: cwd, from: window) }
        }
        .disabled(s.cwd == nil)
        Divider()
        if (s.projectHash != nil && s.cwd == nil) || (s.cwd != nil && !s.cwdExists) {
            Button("Locate Folder…") { library.locateFolder(for: s, in: window) }
            Divider()
        }
        Button("Rename…") {
            renameText = library.displayName(s)
            renaming = s
        }
        Button(library.isFavorite(s) ? "Remove from Favorites" : "Add to Favorites") { library.setFavorite(s, !library.isFavorite(s)) }
        Button(library.isArchived(s) ? "Unarchive" : "Archive") { library.setArchived(s, !library.isArchived(s)) }
        Divider()
        Button("Copy Resume Command") {
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(library.resumeCommandLine(s), forType: .string)
        }
        Button("Show Transcript in Finder") { NSWorkspace.shared.activateFileViewerSelecting([s.transcriptURL]) }
        Divider()
        Button("Move Transcript to Trash…") { library.moveToTrash(s, confirmIn: window) }
    }

    private func footer(_ listing: SessionLibrary.Listing) -> some View {
        let running = registry.sessions.filter { $0.process != nil }
        let busy = running.filter { $0.activity == .busy }.count
        return HStack(spacing: 10) {
            if !running.isEmpty {
                Label("\(busy) busy", systemImage: "circle.fill").foregroundStyle(busy > 0 ? StatusColor.busy : .secondary)
                Label("\(running.count - busy) idle", systemImage: "circle.fill").foregroundStyle(StatusColor.idle)
            } else {
                Text("No sessions running").foregroundStyle(.secondary)
            }
            Spacer()
            Menu {
                Toggle("Show Automated Sessions\(listing.hiddenAutomated > 0 ? " (\(listing.hiddenAutomated))" : "")", isOn: $sidebar.showAutomated)
                Toggle("Show Archived Sessions\(listing.hiddenArchived > 0 ? " (\(listing.hiddenArchived))" : "")", isOn: $sidebar.showArchived)
                Toggle("Show Removed Sessions\(listing.hiddenRemoved > 0 ? " (\(listing.hiddenRemoved))" : "")", isOn: $sidebar.showRemoved)
                Divider()
                Button("Refresh") { registry.rescan(after: 0) }
            } label: {
                Image(systemName: "line.3.horizontal.decrease.circle")
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()
            .help("Filters")
            .accessibilityLabel("Filters")
        }
        .labelStyle(CompactLabelStyle())
        .font(.caption)
        .padding(.horizontal, 12)
        .padding(.vertical, 7)
    }

    private func placeholder(_ text: String) -> some View {
        VStack {
            Spacer()
            Text(text)
                .multilineTextAlignment(.center)
                .foregroundStyle(.secondary)
                .padding(20)
            Spacer()
        }
        .frame(maxWidth: .infinity)
    }
}

/// One session in the sidebar.
struct ProxicaSessionRow: View {
    let session: DiscoveredSession
    let name: String
    let favorite: Bool
    /// Shown outside the session's CLI section (Favorites).
    let showCLI: Bool
    let archived: Bool
    let permissive: Bool
    let openHere: Bool
    let openElsewhere: Bool
    let folder: String?
    let now: Date
    /// An option changed in the session that its folder's options don't
    /// have; shown as a badge that opens the save prompt.
    var prompt: OptionPrompt? = nil
    var shownPrompt: Binding<String?> = .constant(nil)
    /// The effort level the running session is at, shown as a tag.
    var effort: String? = nil
    let onFavorite: () -> Void

    @State private var hovering = false
    @ObservedObject private var optionSync = ProxicaServices.shared.optionSync

    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            StatusDot(activity: session.activity, detached: session.process?.attached == false)
                .padding(.top, 5)
            if showCLI {
                CLIMark(cli: session.cli).padding(.top, 2)
            }

            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    Text(name)
                        .lineLimit(1)
                        .truncationMode(.tail)
                        .fontWeight(openHere ? .semibold : .regular)
                        .foregroundStyle(archived || !session.isAvailable ? .secondary : .primary)
                        .strikethrough(!session.isAvailable)
                    if let effort {
                        Text(effort)
                            .font(.caption2.weight(.medium))
                            .padding(.horizontal, 5)
                            .padding(.vertical, 1)
                            .background(Capsule().fill(Color.secondary.opacity(0.18)))
                            .foregroundStyle(.secondary)
                            .help("Effort level: \(effort)")
                            .accessibilityLabel("Effort \(effort)")
                    }
                }
                Text(subtitle)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
            }
            Spacer(minLength: 0)
            if let prompt {
                OptionPromptBadge { shownPrompt.wrappedValue = prompt.id }
                    .popover(isPresented: Binding(get: { shownPrompt.wrappedValue == prompt.id },
                                                  set: { if !$0, shownPrompt.wrappedValue == prompt.id { shownPrompt.wrappedValue = nil } }),
                             arrowEdge: .trailing) {
                        OptionPromptView(prompt: prompt,
                                         onSave: { always in shownPrompt.wrappedValue = nil; optionSync.save(prompt, always: always) },
                                         onNotNow: { shownPrompt.wrappedValue = nil; optionSync.dismiss(prompt) })
                    }
            }
            if openElsewhere {
                Image(systemName: "macwindow")
                    .foregroundStyle(.secondary)
                    .help("Open in another window")
            }
            if permissive {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Runs without permission prompts")
                    .accessibilityLabel("Runs without permission prompts")
            }
            if favorite || hovering, !session.isPending {
                FavoriteButton(on: favorite, action: onFavorite)
            }
        }
        .padding(.vertical, 2)
        .help(tooltip)
        .onHover { hovering = $0 }
        // The star only shows on hover; keep it reachable without a mouse.
        .accessibilityActions {
            if !session.isPending {
                Button(favorite ? "Remove from Favorites" : "Add to Favorites", action: onFavorite)
            }
        }
    }

    private var subtitle: String {
        var parts = [session.cli.shortName]
        switch session.activity {
        case .busy: parts.append("busy")
        case .idle: parts.append("idle")
        case .stopped: break
        }
        if !session.isAvailable { parts.append("removed") }
        if let p = session.process, p.tmuxSession != nil {
            parts.append(p.attached ? "tmux" : "tmux detached")
        }
        parts.append(RelativeTime.short(session.updatedAt, now: now))
        if let folder { parts.append(folder) }
        return parts.joined(separator: " · ")
    }

    private var tooltip: String {
        var lines = [name]
        if let p = session.firstPrompt, p != name { lines.append(p) }
        if let cwd = session.cwd { lines.append(cwd) }
        if let p = session.process {
            if let tmux = p.tmuxSession {
                lines.append(p.attached
                    ? "Running in tmux session “\(tmux)”"
                    : "Running in tmux session “\(tmux)” with no terminal attached. Click to attach.")
            } else if let tty = p.tty {
                lines.append("Running on \(tty)")
            }
        }
        return lines.joined(separator: "\n")
    }
}

/// A folder inside a CLI section. Clicking the name collapses it; on hover
/// it shows a new-chat button (starts the CLI here with the folder's
/// options) and an edit button (the folder's options).
struct ProxicaFolderRow: View {
    let cli: CLIKind
    let group: SessionLibrary.ProjectGroup
    let collapsed: Bool
    let hasOwnOptions: Bool
    let permissive: Bool
    /// Shown outside the folder's CLI section (Favorites).
    var showCLI = false
    var favorite = false
    let onToggle: () -> Void
    let onNewChat: () -> Void
    let onEdit: () -> Void
    let onFavorite: () -> Void
    /// Asks where a folder that no longer exists is now.
    var onLocate: (() -> Void)? = nil

    @State private var hovering = false

    private var known: Bool { !group.folder.isEmpty }
    private var missing: Bool { known && !group.folderExists }

    var body: some View {
        HStack(spacing: 4) {
            Button(action: onToggle) {
                HStack(spacing: 4) {
                    Image(systemName: collapsed ? "chevron.right" : "chevron.down")
                        .font(.system(size: 9, weight: .semibold))
                        .frame(width: 10)
                    if showCLI { CLIMark(cli: cli) }
                    Image(systemName: hasOwnOptions ? "folder.badge.gearshape" : "folder")
                        .font(.caption)
                        .help(hasOwnOptions ? "This folder has its own \(cli.displayName) options" : "")
                    Text(FolderName.short(group.folder))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if !group.folderExists {
                        Image(systemName: "exclamationmark.triangle")
                            .foregroundStyle(.orange)
                            .help(known ? "Folder no longer exists. Right-click › Locate Folder… if it was renamed or moved" : "Folder unknown")
                    }
                    Spacer(minLength: 4)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .help(known ? group.folder : "Folder unknown")
            .accessibilityLabel("\(FolderName.short(group.folder)), \(group.sessions.count) sessions\(collapsed ? ", collapsed" : "")")

            if permissive {
                Image(systemName: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
                    .help("Sessions here run without permission prompts")
                    .accessibilityLabel("Runs without permission prompts")
            }

            if known {
                Group {
                    Button(action: onNewChat) { Image(systemName: "square.and.pencil") }
                        .help("New \(cli.displayName) chat in this folder")
                        .accessibilityLabel("New \(cli.displayName) chat in \(FolderName.short(group.folder))")
                        .disabled(!group.folderExists)
                    Button(action: onEdit) { Image(systemName: "slider.horizontal.3") }
                        .help("\(cli.displayName) options for this folder")
                        .accessibilityLabel("\(cli.displayName) options for \(FolderName.short(group.folder))")
                }
                .buttonStyle(.borderless)
                .opacity(hovering ? 1 : 0)
                FavoriteButton(on: favorite, action: onFavorite)
                    .opacity(favorite || hovering ? 1 : 0)
            }

            Text("\(group.sessions.count)")
                .foregroundStyle(.tertiary)
                .frame(minWidth: 16, alignment: .trailing)
        }
        .font(.callout)
        .foregroundStyle(.secondary)
        .onHover { hovering = $0 }
        // The buttons only show on hover; keep them reachable without a mouse.
        .accessibilityActions {
            if known {
                Button("New \(cli.displayName) chat", action: onNewChat)
                Button("Edit \(cli.displayName) options", action: onEdit)
                Button(favorite ? "Remove from Favorites" : "Add to Favorites", action: onFavorite)
                if missing, let onLocate { Button("Locate folder", action: onLocate) }
            }
        }
        .contextMenu {
            if missing, let onLocate {
                Button("Locate Folder…", action: onLocate)
                Divider()
            }
            if known {
                Button("New \(cli.displayName) Chat Here", action: onNewChat)
                Button("Edit \(cli.displayName) Options…", action: onEdit)
                Divider()
                Button(favorite ? "Remove from Favorites" : "Add to Favorites", action: onFavorite)
            }
        }
    }
}

// MARK: - Small helpers

/// Star toggle for favorites: filled while starred.
struct FavoriteButton: View {
    let on: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: on ? "star.fill" : "star")
                .font(.caption)
                .foregroundStyle(on ? Color.yellow : Color.secondary)
        }
        .buttonStyle(.borderless)
        .help(on ? "Remove from Favorites" : "Add to Favorites")
        .accessibilityLabel(on ? "Remove from Favorites" : "Add to Favorites")
    }
}

/// A small colored mark identifying each CLI.
struct CLIMark: View {
    let cli: CLIKind

    var body: some View {
        Image(systemName: Self.symbol(cli))
            .font(.system(size: 10, weight: .semibold))
            .foregroundStyle(Self.color(cli))
            .frame(width: 14)
            .accessibilityHidden(true)
    }

    static func symbol(_ cli: CLIKind) -> String {
        switch cli {
        case .claude: return "asterisk"
        case .codex: return "chevron.left.forwardslash.chevron.right"
        case .gemini: return "sparkle"
        case .qwen: return "hexagon"
        case .kimi: return "moon"
        case .qoder: return "q.square"
        case .codebuddy: return "b.square"
        }
    }

    static func color(_ cli: CLIKind) -> Color {
        switch cli {
        case .claude: return Color(red: 0.85, green: 0.47, blue: 0.34)
        case .codex: return Color(nsColor: .labelColor)
        case .gemini: return Color(red: 0.36, green: 0.55, blue: 0.98)
        case .qwen: return Color(red: 0.42, green: 0.36, blue: 0.95)
        case .kimi: return Color(nsColor: .labelColor)
        case .qoder: return Color(red: 0.16, green: 0.72, blue: 0.56)
        case .codebuddy: return Color(red: 0.20, green: 0.55, blue: 0.95)
        }
    }
}

enum StatusColor {
    static let busy = Color(red: 0.94, green: 0.33, blue: 0.31)
    static let idle = Color(red: 0.29, green: 0.87, blue: 0.50)
    static let stopped = Color.secondary.opacity(0.45)

    static func of(_ a: SessionActivity) -> Color {
        switch a {
        case .busy: return busy
        case .idle: return idle
        case .stopped: return stopped
        }
    }
}

/// Filled dot for a session shown in a terminal; a ring when it runs in a
/// detached tmux session with no terminal showing it.
struct StatusDot: View {
    let activity: SessionActivity
    var detached = false

    var body: some View {
        Group {
            if detached {
                Circle().strokeBorder(StatusColor.of(activity), lineWidth: 1.5)
            } else {
                Circle().fill(StatusColor.of(activity))
            }
        }
        .frame(width: 8, height: 8)
        .accessibilityLabel(detached ? "\(activity.rawValue), detached" : activity.rawValue)
    }
}

enum FolderName {
    /// "~/work/yp/proxica" style, or "Unknown folder".
    static func short(_ path: String) -> String {
        guard !path.isEmpty else { return "Unknown folder" }
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        if path == home { return "~" }
        if path.hasPrefix(home + "/") { return "~" + path.dropFirst(home.count) }
        return path
    }
}

enum RelativeTime {
    static func short(_ date: Date, now: Date) -> String {
        let s = max(0, now.timeIntervalSince(date))
        switch s {
        case ..<60: return "now"
        case ..<3600: return "\(Int(s / 60))m"
        case ..<86400: return "\(Int(s / 3600))h"
        case ..<(86400 * 30): return "\(Int(s / 86400))d"
        case ..<(86400 * 365): return "\(Int(s / (86400 * 30)))mo"
        default: return "\(Int(s / (86400 * 365)))y"
        }
    }
}

private struct CompactLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) {
            configuration.icon.font(.system(size: 6))
            configuration.title
        }
    }
}

/// Native sidebar material, pinned to its unfocused look. Following the
/// window's focus made the sidebar translucent and near-white while the
/// window was active; the inactive state is the steadier gray.
private struct VisualEffectBackground: NSViewRepresentable {
    func makeNSView(context: Context) -> NSVisualEffectView {
        let v = NSVisualEffectView()
        v.material = .sidebar
        v.blendingMode = .behindWindow
        v.state = .inactive
        return v
    }

    func updateNSView(_ nsView: NSVisualEffectView, context: Context) {}
}

/// A CLI's logo in a filled tile, for section headers.
struct CLILogoTile: View {
    let cli: CLIKind
    var size: CGFloat = 26

    var body: some View {
        let fill = CLIMark.color(cli)
        RoundedRectangle(cornerRadius: size * 0.3)
            .fill(fill)
            .frame(width: size, height: size)
            .overlay(
                Image(systemName: CLIMark.symbol(cli))
                    .font(.system(size: size * 0.46, weight: .bold))
                    // Label-colored tiles (Codex, Kimi) flip with the appearance.
                    .foregroundStyle(Self.usesLabelColor(cli) ? Color(nsColor: .windowBackgroundColor) : .white)
            )
            .accessibilityHidden(true)
    }

    private static func usesLabelColor(_ cli: CLIKind) -> Bool {
        cli == .codex || cli == .kimi
    }
}

/// "● 2 idle" in the status color.
struct StatusChip: View {
    let count: Int
    let label: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(color).frame(width: 6, height: 6)
            Text("\(count) \(label)").font(.system(size: 10.5, weight: .medium)).lineLimit(1)
        }
        .foregroundStyle(color)
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill(color.opacity(0.15)))
        .fixedSize()
    }
}

/// One row's slice of a CLI card: the rounded top with the CLI-colored
/// edge, a plain middle, the rounded bottom, or a whole card in one row.
struct CLICardPiece: View {
    enum Part { case top, middle, bottom, single }

    let cli: CLIKind
    let part: Part

    private static let radius: CGFloat = 10
    private static let inset: CGFloat = 8

    var body: some View {
        let roundsTop = part == .top || part == .single
        let roundsBottom = part == .bottom || part == .single
        let shape = CardSliceShape(top: roundsTop ? Self.radius : 0, bottom: roundsBottom ? Self.radius : 0)
        shape
            .fill(Color.primary.opacity(0.055))
            .overlay(alignment: .top) {
                if roundsTop {
                    Rectangle().fill(CLIMark.color(cli)).frame(height: 2)
                }
            }
            .clipShape(shape)
            .padding(.horizontal, Self.inset)
    }
}

/// A rectangle with its top and/or bottom corners rounded.
private struct CardSliceShape: Shape {
    let top: CGFloat
    let bottom: CGFloat

    func path(in r: CGRect) -> Path {
        var p = Path()
        p.move(to: CGPoint(x: r.minX, y: r.minY + top))
        if top > 0 { p.addArc(center: CGPoint(x: r.minX + top, y: r.minY + top), radius: top, startAngle: .degrees(180), endAngle: .degrees(270), clockwise: false) }
        p.addLine(to: CGPoint(x: r.maxX - top, y: r.minY))
        if top > 0 { p.addArc(center: CGPoint(x: r.maxX - top, y: r.minY + top), radius: top, startAngle: .degrees(270), endAngle: .degrees(0), clockwise: false) }
        p.addLine(to: CGPoint(x: r.maxX, y: r.maxY - bottom))
        if bottom > 0 { p.addArc(center: CGPoint(x: r.maxX - bottom, y: r.maxY - bottom), radius: bottom, startAngle: .degrees(0), endAngle: .degrees(90), clockwise: false) }
        p.addLine(to: CGPoint(x: r.minX + bottom, y: r.maxY))
        if bottom > 0 { p.addArc(center: CGPoint(x: r.minX + bottom, y: r.maxY - bottom), radius: bottom, startAngle: .degrees(90), endAngle: .degrees(180), clockwise: false) }
        p.closeSubpath()
        return p
    }
}
