import AppKit
import Combine

/// Discovered sessions merged with Proxica's own metadata (renames,
/// favorites, archive), plus the grouping and filtering the sidebar shows.
final class SessionLibrary: ObservableObject {
    @Published private(set) var meta: [String: MetadataStore.SessionMeta] = [:]

    let registry: SessionRegistry
    private let store: MetadataStore?

    init(registry: SessionRegistry, store: MetadataStore?) {
        self.registry = registry
        self.store = store
        meta = store?.allMeta() ?? [:]
        profiles = store?.allProfiles() ?? [:]
        favorites = store?.allFavorites() ?? []
    }

    // MARK: Reading

    func displayName(_ s: DiscoveredSession) -> String {
        if let name = meta[s.id]?.customName, !name.isEmpty { return name }
        return s.title
    }

    // MARK: Favorites

    /// Starred folders and sessions, in the order they were starred.
    @Published private(set) var favorites: [MetadataStore.Favorite] = []

    func isFavorite(_ s: DiscoveredSession) -> Bool {
        favorites.contains(.init(kind: .session, cli: s.cli, key: s.cliSessionId))
    }

    func isFavoriteFolder(cli: CLIKind, folder: String) -> Bool {
        favorites.contains(.init(kind: .folder, cli: cli, key: folder))
    }

    func setFavorite(_ s: DiscoveredSession, _ on: Bool) {
        setFavorite(.init(kind: .session, cli: s.cli, key: s.cliSessionId), on)
    }

    func setFavoriteFolder(cli: CLIKind, folder: String, _ on: Bool) {
        guard !folder.isEmpty else { return }
        setFavorite(.init(kind: .folder, cli: cli, key: folder), on)
    }

    /// Called when a folder is starred, so the sidebar can show its new
    /// Favorites entry collapsed.
    var onFolderStarred: ((CLIKind, String) -> Void)?

    private func setFavorite(_ f: MetadataStore.Favorite, _ on: Bool) {
        guard favorites.contains(f) != on else { return }
        if on { favorites.append(f) } else { favorites.removeAll { $0 == f } }
        store?.setFavorite(f, on: on)
        if on, f.kind == .folder { onFolderStarred?(f.cli, f.key) }
    }

    // MARK: Folder profiles

    /// Saved profiles keyed "<cli>|<folder>"; folder "" is the CLI default.
    @Published private(set) var profiles: [String: CLIProfile] = [:]

    private static func profileKey(_ cli: CLIKind, _ folder: String) -> String { cli.rawValue + "|" + folder }

    /// Options sessions of `cli` in `folder` start and resume with: the
    /// folder's own, else the CLI's All-folders default, else none.
    func profile(cli: CLIKind, folder: String?) -> CLIProfile {
        if let folder, let own = profiles[Self.profileKey(cli, folder)] { return own }
        return profiles[Self.profileKey(cli, "")] ?? CLIProfile(cli: cli)
    }

    func hasOwnProfile(cli: CLIKind, folder: String) -> Bool {
        profiles[Self.profileKey(cli, folder)] != nil
    }

    /// Saves options for a folder, or the default when `folder` is nil.
    func saveProfile(_ profile: CLIProfile, folder: String?) {
        Task { @MainActor in ProxicaAnalytics.shared.feature("folder_options") }
        let f = folder ?? ""
        profiles[Self.profileKey(profile.cli, f)] = profile
        store?.saveProfile(profile, folder: f)
    }

    /// Removes a folder's own options so it follows the default again.
    func resetProfile(cli: CLIKind, folder: String) {
        profiles[Self.profileKey(cli, folder)] = nil
        store?.deleteProfile(cli: cli, folder: folder)
    }

    /// Drops a deleted theme from every saved profile's appearance.
    func clearTheme(_ value: String) {
        for (key, var profile) in profiles where profile.appearance?.theme == value {
            profile.appearance?.theme = nil
            let folder = key.range(of: "|").map { String(key[$0.upperBound...]) } ?? ""
            saveProfile(profile, folder: folder.isEmpty ? nil : folder)
        }
    }

    /// "cd <folder> && <resume command>" with the folder's options, to paste
    /// into any terminal.
    func resumeCommandLine(_ s: DiscoveredSession) -> String {
        (s.cwd.map { "cd \(SessionCommand.shellQuote($0)) && " } ?? "")
            + SessionCommand.resume(s, profile: profile(cli: s.cli, folder: s.cwd))
    }

    /// True when the session's folder options let the CLI act without asking.
    func isPermissive(_ s: DiscoveredSession) -> Bool { profile(cli: s.cli, folder: s.cwd).isPermissive }

    func isFolderPermissive(cli: CLIKind, folder: String) -> Bool { profile(cli: cli, folder: folder).isPermissive }

    func isArchived(_ s: DiscoveredSession) -> Bool { meta[s.id]?.archived ?? false }

    /// Headless runs: `claude -p` / SDK sessions and `codex exec`.
    static func isAutomated(_ s: DiscoveredSession) -> Bool {
        switch s.cli {
        case .claude: return s.origin == "sdk-cli"
        case .codex: return s.origin == "exec"
        case .gemini, .qwen, .kimi, .qoder, .codebuddy: return false
        }
    }

    struct ProjectGroup: Identifiable {
        var id: String { folder }
        /// Absolute folder, or "" for sessions whose folder is unknown.
        var folder: String
        var sessions: [DiscoveredSession]
        var latest: Date
        var folderExists: Bool
    }

    /// All sessions of one CLI, split into project folders.
    struct CLIGroup: Identifiable {
        var id: String { cli.rawValue }
        var cli: CLIKind
        var groups: [ProjectGroup]
        var count: Int
        var running: Int
    }

    /// A starred folder, with that CLI's sessions in it.
    struct FavoriteFolder: Identifiable {
        var id: String { cli.rawValue + "|" + group.folder }
        var cli: CLIKind
        var group: ProjectGroup
    }

    struct Listing {
        /// Starred folders then starred sessions, each in star order. Their
        /// sessions also stay in their CLI section.
        var favoriteFolders: [FavoriteFolder] = []
        var favoriteSessions: [DiscoveredSession] = []
        /// Folder grouping across all CLIs.
        var groups: [ProjectGroup]
        /// CLI sections, each with its folders. Always in CLI order; CLIs
        /// with no visible sessions are left out.
        var byCLI: [CLIGroup]
        var hiddenAutomated: Int
        var hiddenArchived: Int
        var hiddenRemoved: Int = 0
    }

    /// Filters and groups sessions for the sidebar.
    func listing(search: String, showAutomated: Bool, showArchived: Bool, showRemoved: Bool = false) -> Listing {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        var hiddenAutomated = 0
        var hiddenArchived = 0
        var hiddenRemoved = 0

        let matches = { (s: DiscoveredSession) -> Bool in
            guard !query.isEmpty else { return true }
            let haystack = [self.displayName(s), s.title, s.firstPrompt ?? "", s.cwd ?? "", s.cli.rawValue]
                .joined(separator: "\n").lowercased()
            return haystack.contains(query)
        }

        let visible = registry.sessions.filter { s in
            // Running sessions always show, whatever the filters say.
            let running = s.process != nil
            // A new chat from an automated run (claude -p) is not a chat.
            if s.isPending, Self.isAutomated(s) { return false }
            if !s.isAvailable, !showRemoved { hiddenRemoved += 1; return false }
            if !running, !showArchived, isArchived(s) { hiddenArchived += 1; return false }
            if !running, !showAutomated, Self.isAutomated(s) { hiddenAutomated += 1; return false }
            return matches(s)
        }

        // Starring a session is explicit, so the automated and archived
        // filters don't hide it; a deleted transcript does.
        let sessionsByKey = Dictionary(registry.sessions.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
        var favoriteFolders: [FavoriteFolder] = []
        var favoriteSessions: [DiscoveredSession] = []
        for f in favorites {
            switch f.kind {
            case .session:
                guard let s = sessionsByKey[DiscoveredSession.key(cli: f.cli, cliSessionId: f.key)],
                      s.isAvailable, matches(s)
                else { continue }
                favoriteSessions.append(s)
            case .folder:
                let sessions = visible.filter { $0.cli == f.cli && $0.cwd == f.key }
                if !query.isEmpty, sessions.isEmpty, !f.key.lowercased().contains(query) { continue }
                favoriteFolders.append(FavoriteFolder(cli: f.cli, group: ProjectGroup(
                    folder: f.key,
                    sessions: sessions.sorted(by: Self.order),
                    latest: sessions.map(\.updatedAt).max() ?? .distantPast,
                    folderExists: FolderAccess.folderExists(f.key)
                )))
            }
        }

        let byCLI = CLIKind.allCases.compactMap { cli -> CLIGroup? in
            let sessions = visible.filter { $0.cli == cli }
            guard !sessions.isEmpty else { return nil }
            return CLIGroup(
                cli: cli,
                groups: Self.folderGroups(sessions),
                count: sessions.count,
                running: sessions.filter { $0.process != nil }.count
            )
        }

        return Listing(
            favoriteFolders: favoriteFolders,
            favoriteSessions: favoriteSessions,
            groups: Self.folderGroups(visible),
            byCLI: byCLI,
            hiddenAutomated: hiddenAutomated,
            hiddenArchived: hiddenArchived,
            hiddenRemoved: hiddenRemoved
        )
    }

    private static func folderGroups(_ sessions: [DiscoveredSession]) -> [ProjectGroup] {
        Dictionary(grouping: sessions) { $0.cwd ?? "" }
            .map { folder, sessions in
                ProjectGroup(
                    folder: folder,
                    sessions: sessions.sorted(by: order),
                    latest: sessions.map(\.updatedAt).max() ?? .distantPast,
                    folderExists: !folder.isEmpty && FolderAccess.folderExists(folder)
                )
            }
            .sorted { $0.latest > $1.latest }
    }

    /// Running sessions first, then most recent.
    private static func order(_ a: DiscoveredSession, _ b: DiscoveredSession) -> Bool {
        if (a.process != nil) != (b.process != nil) { return a.process != nil }
        return a.updatedAt > b.updatedAt
    }

    // MARK: Writing

    /// Lets the user point a session whose folder is only known as a hash
    /// (Gemini CLI, older Qwen Code, Kimi) at its folder.
    /// Saves folder moves (old -> new). Folder options and favorites move
    /// with the folder, so they are reloaded.
    func recordFolderMoves(_ moves: [String: String]) {
        guard let store, !moves.isEmpty else { return }
        for (old, new) in moves { store.saveFolderMove(old: old, new: new) }
        profiles = store.allProfiles()
        favorites = store.allFavorites()
    }

    /// Asks where a folder that no longer exists is now, e.g. after it was
    /// renamed while no session from it was running.
    func locateMovedFolder(_ folder: String, cli: CLIKind, in window: NSWindow?) {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "“\(FolderName.short(folder))” no longer exists. Choose where it is now; its \(cli.displayName) sessions and folder options move with it."
        let handle = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url, let self else { return }
            let new = (url.path as NSString).standardizingPath
            guard new != folder else { return }
            self.recordFolderMoves([folder: new])
            self.registry.relocate(folder: folder, to: new)
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
    }

    func locateFolder(for s: DiscoveredSession, in window: NSWindow?) {
        if s.projectHash == nil, let cwd = s.cwd {
            locateMovedFolder(cwd, cli: s.cli, in: window)
            return
        }
        guard let hash = s.projectHash else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.prompt = "Choose"
        panel.message = "Choose the folder where this \(s.cli.displayName) session was started."
        let handle = { [weak self] (response: NSApplication.ModalResponse) in
            guard response == .OK, let url = panel.url, let self else { return }
            if self.registry.locateFolder(hash: hash, folder: url.path) {
                self.store?.addGeminiRoots([hash: (url.path as NSString).standardizingPath])
            } else {
                let a = NSAlert()
                a.messageText = "That folder doesn’t match this session"
                a.informativeText = "\(s.cli.displayName) recorded a different folder for it. Choose the folder where you ran `\(s.cli.binary)`."
                a.runModal()
            }
        }
        if let window { panel.beginSheetModal(for: window, completionHandler: handle) } else { handle(panel.runModal()) }
    }

    func rename(_ s: DiscoveredSession, to name: String) {
        update(s) { $0.customName = name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? nil : name }
    }

    func setArchived(_ s: DiscoveredSession, _ archived: Bool) { update(s) { $0.archived = archived } }
    func markOpened(_ s: DiscoveredSession) { update(s) { $0.lastOpened = Date() } }

    private func update(_ s: DiscoveredSession, _ change: (inout MetadataStore.SessionMeta) -> Void) {
        update(key: s.id, change)
    }

    private func update(key: String, _ change: (inout MetadataStore.SessionMeta) -> Void) {
        var m = meta[key] ?? .init()
        change(&m)
        meta[key] = m == .init() ? nil : m
        do {
            try store?.setMeta(m, for: key)
        } catch {
            ProxicaBootstrap.logger.error("saving session metadata failed: \(String(describing: error), privacy: .public)")
        }
    }

    /// Moves the session's transcript (and Claude's per-session folder of
    /// subagent transcripts) to the Trash. Returns false when the user
    /// cancels or the move fails.
    @discardableResult
    func moveToTrash(_ s: DiscoveredSession, confirmIn window: NSWindow?) -> Bool {
        let alert = NSAlert()
        alert.alertStyle = .warning
        alert.messageText = "Move “\(displayName(s))” to the Trash?"
        var info = "The \(s.cli.displayName) transcript will be moved to the Trash:\n\(s.transcriptURL.path)"
        if s.process != nil {
            info += "\n\nThis session is running. The running CLI keeps working, but it can no longer be resumed."
        }
        alert.informativeText = info
        alert.addButton(withTitle: "Move to Trash")
        alert.addButton(withTitle: "Cancel")
        guard alert.runModal() == .alertFirstButtonReturn else { return false }

        var urls = [s.transcriptURL]
        if s.cli == .claude {
            let dir = s.transcriptURL.deletingPathExtension()
            if FileManager.default.fileExists(atPath: dir.path) { urls.append(dir) }
        }
        do {
            for url in urls { try FileManager.default.trashItem(at: url, resultingItemURL: nil) }
        } catch {
            NSAlert(error: error).runModal()
            return false
        }
        update(s) { $0 = .init() }
        setFavorite(s, false)
        // Deleted on purpose: drop it from the index instead of keeping it
        // as removed history.
        registry.forget(key: s.id)
        return true
    }
}
