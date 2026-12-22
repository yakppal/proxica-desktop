import AppKit
import Combine

/// Knows which terminal surface shows which session, and opens or focuses
/// sessions in terminal tabs.
///
/// A surface belongs to a session when Proxica launched it for that session,
/// or when the session's CLI process runs on the surface's tty (the user
/// typed `claude --resume ...` in a tab themselves).
@MainActor
final class SessionCoordinator: ObservableObject {
    struct Location {
        weak var controller: TerminalController?
        weak var surface: Ghostty.SurfaceView?
        /// Identity of the window's tab group, so all tabs of one window
        /// count as "this window".
        var group: ObjectIdentifier
    }

    /// sessionKey -> where it is open (surfaces held weakly).
    private(set) var locations: [String: [Location]] = [:]
    /// sessionKey -> tab groups it is open in. Published separately so the
    /// sidebar only redraws when this changes.
    @Published private(set) var openGroups: [String: [ObjectIdentifier]] = [:]
    /// surface id -> session key, for the tab strip and the Session menu.
    @Published private(set) var surfaceSessions: [UUID: String] = [:]

    private let registry: SessionRegistry
    private let library: SessionLibrary
    /// Surfaces Proxica launched: surface id -> session key.
    private var launched: [UUID: String] = [:]
    /// Surfaces opened for a folder: their look follows that folder's
    /// appearance options.
    private var styled: [UUID: (cli: CLIKind, folder: String)] = [:]
    private var cancellables: Set<AnyCancellable> = []
    private var timer: Timer?

    init(registry: SessionRegistry, library: SessionLibrary) {
        self.registry = registry
        self.library = library
    }

    // MARK: Restore

    private static let linksKey = "proxica.surfaceSessions"
    /// Surface id -> session key saved by the previous run.
    private var restoredLinks: [UUID: String] = [:]
    /// Restore is attempted once, shortly after launch.
    private var restoreDeadline = Date().addingTimeInterval(30)

    /// Restored surfaces still reopening, shown by the restore overlay.
    let restoreStatus = RestoreStatus()
    private enum RestoreStep { case waiting, typed(Date) }
    private var restoring: [UUID: RestoreStep] = [:]
    private var restoreTimer: Timer?
    private var restoreShownAt: Date?
    /// How long the overlay stays up at least. Debug builds read it from
    /// PROXICA_DEMO_RESTORE_SECONDS, for demo recordings: a fast restore is
    /// over before a viewer can read the overlay.
    private static let restoreMinimum: TimeInterval = {
        #if DEBUG
        return ProcessInfo.processInfo.environment["PROXICA_DEMO_RESTORE_SECONDS"].flatMap(TimeInterval.init) ?? 0
        #else
        return 0
        #endif
    }()
    /// How long a typed command may take to bring its CLI up.
    private static let startLimit: TimeInterval = 10

    func start() {
        let saved = UserDefaults.standard.dictionary(forKey: Self.linksKey) as? [String: String] ?? [:]
        restoredLinks = Dictionary(uniqueKeysWithValues: saved.compactMap { k, v in UUID(uuidString: k).map { ($0, v) } })
        launched.merge(restoredLinks) { current, _ in current }
        // AppKit restores windows before Proxica starts; give them a beat.
        // Progress is tracked from now: on a fast launch every command is
        // typed within that beat, and the overlay would have nothing left to
        // wait for.
        if !restoredLinks.isEmpty {
            restoring = Dictionary(uniqueKeysWithValues: restoredLinks.keys.map { ($0, RestoreStep.waiting) })
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.beginRestoreProgress() }
        }

        registry.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refresh()
                self?.resumeRestoredSurfaces()
            }
            .store(in: &cancellables)
        // The first real scan may leave the list unchanged; restore then too.
        registry.$hasLiveState
            .filter { $0 }
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in
                self?.refresh()
                self?.resumeRestoredSurfaces()
            }
            .store(in: &cancellables)

        let center = NotificationCenter.default
        for name in [NSWindow.didBecomeKeyNotification, NSWindow.willCloseNotification, NSWindow.didBecomeMainNotification] {
            center.publisher(for: name)
                .debounce(for: .milliseconds(100), scheduler: DispatchQueue.main)
                .sink { [weak self] _ in self?.refresh() }
                .store(in: &cancellables)
        }

        // App-wide config reloads reset every tab's config; re-apply folder
        // appearance afterwards. Tab-level changes carry the surface as the
        // object and are ignored, which also avoids re-applying in a loop.
        center.publisher(for: .ghosttyConfigDidChange)
            .filter { $0.object == nil }
            .debounce(for: .milliseconds(300), scheduler: DispatchQueue.main)
            .sink { [weak self] _ in self?.restyleAll() }
            .store(in: &cancellables)
        library.$profiles
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in DispatchQueue.main.async { self?.restyleAll() } }
            .store(in: &cancellables)

        // Tabs move between windows without a notification we can rely on.
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { [weak self] _ in self?.refresh() }
    }

    static func group(of window: NSWindow?) -> ObjectIdentifier? {
        guard let window else { return nil }
        if let tg = window.tabGroup { return ObjectIdentifier(tg) }
        return ObjectIdentifier(window)
    }

    /// The session a surface shows, if any.
    func session(for surface: Ghostty.SurfaceView) -> DiscoveredSession? {
        surfaceSessions[surface.id].flatMap(registry.session(id:))
    }

    /// The session of a tab: its focused pane's, else the first pane that
    /// shows one.
    func session(in controller: TerminalController) -> DiscoveredSession? {
        if let focused = controller.focusedSurface, let s = session(for: focused) { return s }
        for surface in controller.surfaceTree { if let s = session(for: surface) { return s } }
        return nil
    }

    func isOpen(_ s: DiscoveredSession, inGroup group: ObjectIdentifier?) -> Bool {
        guard let group else { return false }
        return openGroups[s.id]?.contains(group) ?? false
    }

    func isOpenElsewhere(_ s: DiscoveredSession, thanGroup group: ObjectIdentifier?) -> Bool {
        openGroups[s.id]?.contains { $0 != group } ?? false
    }

    // MARK: Mapping

    func refresh() {
        var byTTY: [String: String] = [:]
        for s in registry.sessions {
            if let tty = s.process?.tty { byTTY[tty] = s.id }
        }

        var next: [String: [Location]] = [:]
        var alive = Set<UUID>()
        for controller in TerminalController.all {
            guard let window = controller.window, let group = Self.group(of: window) else { continue }
            for surface in controller.surfaceTree {
                alive.insert(surface.id)
                let tty = surface.surfaceModel?.ttyName.map { ($0 as NSString).lastPathComponent }
                // A live process on the tty is the truth; the launch record
                // covers the moments before the CLI starts and after it exits.
                guard let key = tty.flatMap({ byTTY[$0] }) ?? launched[surface.id] else { continue }
                next[key, default: []].append(Location(controller: controller, surface: surface, group: group))
            }
        }
        launched = launched.filter { alive.contains($0.key) }
        styled = styled.filter { alive.contains($0.key) }

        locations = next
        var bySurface: [UUID: String] = [:]
        for (key, locs) in next {
            for loc in locs { if let id = loc.surface?.id { bySurface[id] = key } }
        }
        if bySurface != surfaceSessions { surfaceSessions = bySurface }
        saveLinks()
        let groups = next.mapValues { $0.map(\.group) }
        if groups != openGroups { openGroups = groups }
    }

    private func saveLinks() {
        var links: [String: String] = [:]
        for (key, locs) in locations {
            for loc in locs { if let id = loc.surface?.id { links[id.uuidString] = key } }
        }
        for (id, key) in launched where links[id.uuidString] == nil { links[id.uuidString] = key }
        // Keep links of surfaces not restored yet so a slow restore still works.
        if Date() < restoreDeadline {
            for (id, key) in restoredLinks where links[id.uuidString] == nil { links[id.uuidString] = key }
        }
        UserDefaults.standard.set(links, forKey: Self.linksKey)
    }

    /// After a relaunch, Ghostty restores windows with the same surface ids
    /// but only a shell in each. Reopen the session each restored surface
    /// showed, once, if its shell is idle at a prompt and the session is not
    /// already running somewhere else: resume a chat with a transcript, and
    /// start a chat that never got its first prompt again, as opening it
    /// from the sidebar does.
    private func resumeRestoredSurfaces() {
        // Wait for a real scan: the cached list has no processes, so every
        // session would look free to resume, even one running elsewhere.
        guard !restoredLinks.isEmpty, registry.hasLiveState else { return }
        guard Date() < restoreDeadline else { restoredLinks = [:]; endRestoreProgress(); return }

        for controller in TerminalController.all {
            for surface in controller.surfaceTree {
                guard let key = restoredLinks[surface.id],
                      let model = surface.surfaceModel,
                      Self.isShellIdle(foregroundPID: model.foregroundPID)
                else { continue }

                if let session = registry.session(id: key) {
                    guard session.process == nil, let cwd = session.cwd, session.cwdExists else {
                        restoring[surface.id] = nil
                        continue
                    }
                    restoredLinks[surface.id] = nil
                    let profile = library.profile(cli: session.cli, folder: cwd)
                    if !session.isPending {
                        let resume = SessionCommand.resume(session, profile: profile)
                        reopen(surface, model: model, command: resume, key: key, cli: session.cli, folder: cwd, profile: profile)
                    } else if SessionCommand.takesSessionId(session.cli) {
                        // No transcript to resume: start it again with its id.
                        let draft = SessionDraft(cli: session.cli, sessionId: session.cliSessionId, folder: cwd)
                        registry.addDraft(draft)
                        let (command, _) = SessionCommand.new(session.cli, profile: profile, sessionId: session.cliSessionId, folder: cwd)
                        reopen(surface, model: model, command: command, key: draft.key, cli: session.cli, folder: cwd, profile: profile)
                    } else {
                        startFresh(session.cli, in: surface, model: model, folder: cwd, replacing: key)
                    }
                    continue
                }

                // A new chat of a CLI that assigns its own id is known only by
                // its process ("new-<pid>"), which the quit ended. Start a
                // fresh chat of that CLI where the tab was.
                let parts = key.split(separator: ":", maxSplits: 1).map(String.init)
                guard parts.count == 2, parts[1].hasPrefix("new-"), let cli = CLIKind(rawValue: parts[0]),
                      let folder = surface.pwd, FolderAccess.folderExists(folder)
                else {
                    restoring[surface.id] = nil
                    continue
                }
                restoredLinks[surface.id] = nil
                startFresh(cli, in: surface, model: model, folder: folder, replacing: nil)
            }
        }
    }

    // MARK: Restore progress

    /// Shows the restore overlay while restored surfaces with a session
    /// reopen. Surfaces of links whose tab was closed never appear and are
    /// not waited for.
    private func beginRestoreProgress(attempt: Int = 0) {
        let present = Set(TerminalController.all.flatMap { $0.surfaceTree.map(\.id) })
        guard restoring.keys.contains(where: present.contains) else {
            // The windows may come back later than the beat; look again for
            // a couple of seconds.
            if attempt < 10, !restoring.isEmpty {
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { [weak self] in
                    self?.beginRestoreProgress(attempt: attempt + 1)
                }
            } else {
                restoring = [:]
            }
            return
        }
        restoring = restoring.filter { present.contains($0.key) }
        restoreStatus.skip = { [weak self] in self?.endRestoreProgress() }
        let t = Timer(timeInterval: 0.3, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.updateRestoreProgress() }
        }
        RunLoop.main.add(t, forMode: .common)
        restoreTimer = t
        restoreShownAt = Date()
        updateRestoreProgress()
    }

    /// A surface is done once its CLI runs (the shell is no longer in the
    /// foreground), when its command had time to start, when it closes, or
    /// when restore gives up.
    private func updateRestoreProgress() {
        guard restoreTimer != nil else { return }
        let surfaces = Dictionary(TerminalController.all.flatMap { $0.surfaceTree.map { ($0.id, $0) } },
                                  uniquingKeysWith: { a, _ in a })
        let now = Date()
        for (id, step) in restoring {
            guard let surface = surfaces[id] else { restoring[id] = nil; continue }
            guard case .typed(let at) = step else { continue }
            let foreground = surface.surfaceModel?.foregroundPID
            if (foreground != nil && !Self.isShellIdle(foregroundPID: foreground)) || now.timeIntervalSince(at) > Self.startLimit {
                restoring[id] = nil
            }
        }
        if now >= restoreDeadline { restoring = [:] }
        guard !restoring.isEmpty else {
            if let shown = restoreShownAt, now.timeIntervalSince(shown) < Self.restoreMinimum,
               let total = restoreStatus.progress?.total {
                restoreStatus.progress = RestoreStatus.Progress(done: total, total: total)
                return
            }
            endRestoreProgress()
            return
        }
        let total = restoreStatus.progress?.total ?? restoring.count
        let progress = RestoreStatus.Progress(done: max(0, total - restoring.count), total: total)
        if restoreStatus.progress != progress { restoreStatus.progress = progress }
    }

    /// Clears the overlay and gives the keyboard back to each window's
    /// focused terminal. Restoring itself carries on if it was skipped.
    private func endRestoreProgress() {
        restoreTimer?.invalidate()
        restoreTimer = nil
        restoring = [:]
        guard restoreStatus.progress != nil else { return }
        restoreStatus.progress = nil
        DispatchQueue.main.async {
            for controller in TerminalController.all {
                if let surface = controller.focusedSurface { Ghostty.moveFocus(to: surface) }
            }
        }
    }

    /// Starts a new chat in a restored surface for a CLI that takes no
    /// session id. It replaces this folder's leftover "New chat" drafts of
    /// that CLI (and `replacing`), which nothing can reopen.
    private func startFresh(_ cli: CLIKind, in surface: Ghostty.SurfaceView, model: Ghostty.Surface,
                            folder: String, replacing key: String?) {
        for s in registry.sessions where s.isPending && s.process == nil && s.cli == cli && s.cwd == folder {
            registry.removeDraft(key: s.id)
        }
        if let key { registry.removeDraft(key: key) }
        let draft = SessionDraft(cli: cli, sessionId: nil, folder: folder)
        registry.addDraft(draft)
        let profile = library.profile(cli: cli, folder: folder)
        let (command, _) = SessionCommand.new(cli, profile: profile, folder: folder)
        reopen(surface, model: model, command: command, key: draft.key, cli: cli, folder: folder, profile: profile)
        registry.rescan(after: 1)
    }

    /// Types `cd <folder> && <command>` at a restored surface's prompt.
    private func reopen(_ surface: Ghostty.SurfaceView, model: Ghostty.Surface, command: String, key: String,
                        cli: CLIKind, folder: String, profile: CLIProfile) {
        let themed = withClaudeTheme(command, cli: cli, folder: folder, profile: profile)
        let line = "cd \(ShellQuote.quote(folder)) && \(themed)"
        _ = model.perform(action: "text:" + Self.escapeForTextAction(line) + "\\r")
        launched[surface.id] = key
        if restoring[surface.id] != nil { restoring[surface.id] = .typed(Date()) }
        ProxicaAnalytics.shared.session("restore", cli: cli)
        ProxicaAnalytics.shared.feature("restore_on_launch")
        style(surface, cli: cli, folder: folder)
    }

    /// True when the foreground process of the tty is a shell, i.e. the user
    /// is at a prompt rather than running something.
    private static func isShellIdle(foregroundPID: Int?) -> Bool {
        guard let pid = foregroundPID else { return false }
        let shells: Set<String> = ["zsh", "-zsh", "bash", "-bash", "fish", "-fish", "sh", "nu", "login"]
        let name = ProcessTable.snapshot().first { $0.pid == Int32(pid) }?.command ?? ""
        return shells.contains(name)
    }

    /// Ghostty's `text:` action parses Zig string escapes; escape backslashes
    /// so the command reaches the shell verbatim.
    private static func escapeForTextAction(_ s: String) -> String {
        s.replacingOccurrences(of: "\\", with: "\\\\")
    }

    // MARK: Opening

    enum OpenMode {
        /// Focus an existing tab, else open a new tab in the given window.
        case automatic
        case newTab
        case newWindow
    }

    /// Opens a session: focuses its tab if open, otherwise resumes it with
    /// its folder's options.
    func open(_ s: DiscoveredSession, from window: NSWindow?, mode: OpenMode = .automatic) {
        refresh()
        guard s.isAvailable else {
            alert("This session can no longer be resumed",
                  "\(s.cli.displayName) deleted its transcript:\n\(s.transcriptURL.path)\n\nProxica keeps it in the list as history.")
            return
        }
        if mode == .automatic, let loc = bestLocation(for: s, near: window) {
            focus(loc)
            ProxicaAnalytics.shared.session("focus", cli: s.cli)
            return
        }

        // A session running in tmux is re-attached, not started twice.
        if let tmux = s.process?.tmuxSession, locations[s.id] == nil {
            let folder = s.cwd.flatMap { FolderAccess.folderExists($0) ? $0 : nil } ?? NSHomeDirectory()
            launch(command: "tmux attach -t \(ShellQuote.quote(tmux))", cwd: folder, sessionKey: s.id,
                   from: window, newWindow: mode == .newWindow, style: s.cwd.map { (s.cli, $0) })
            library.markOpened(s)
            ProxicaAnalytics.shared.session("attach", cli: s.cli)
            return
        }

        // A chat that never got a transcript and isn't running: start it
        // again (with the same id where the CLI takes one).
        if s.isPending, s.process == nil, let folder = s.cwd {
            guard s.cwdExists else {
                alert("The folder for this chat no longer exists", "\(folder)\n\nRight-click the folder and choose Locate Folder… if it was moved.")
                return
            }
            if SessionCommand.takesSessionId(s.cli) {
                startNew(s.cli, in: folder, from: window,
                         reusing: SessionDraft(cli: s.cli, sessionId: s.cliSessionId, folder: folder))
            } else {
                // No id to reuse: a fresh chat takes this draft's place.
                registry.removeDraft(key: s.id)
                startNew(s.cli, in: folder, from: window)
            }
            return
        }

        // Nothing to resume before the first prompt: only its own tab can
        // show it.
        if s.isPending {
            alert("This new chat is running in another terminal",
                  "\(s.cli.displayName) started it\(s.process?.tty.map { " on \($0)" } ?? ""). Switch to that terminal to use it; after its first message it can be opened here too.")
            return
        }

        guard let cwd = s.cwd else {
            alert("Can’t find the folder for this session",
                  "\(s.cli.displayName) stored only a hash of its project folder. Right-click the session and choose Locate Folder… to pick it.")
            return
        }
        guard s.cwdExists else {
            alert("The folder for this session no longer exists",
                  "\(cwd)\n\nMove or rename the folder back, then try again.")
            return
        }

        if s.process != nil, locations[s.id] == nil {
            let a = NSAlert()
            a.messageText = "This session is running in another terminal"
            a.informativeText = "\(s.cli.displayName) is already running it\(s.process?.tty.map { " on \($0)" } ?? ""). Opening it here starts a second copy of the same conversation."
            a.addButton(withTitle: "Open Anyway")
            a.addButton(withTitle: "Cancel")
            guard a.runModal() == .alertFirstButtonReturn else { return }
        }

        let profile = library.profile(cli: s.cli, folder: cwd)
        ProxicaAnalytics.shared.session("resume", cli: s.cli)
        launch(command: withClaudeTheme(SessionCommand.resume(s, profile: profile), cli: s.cli, folder: cwd, profile: profile),
               cwd: cwd, sessionKey: s.id, from: window,
               newWindow: mode == .newWindow, style: (s.cli, cwd))
        library.markOpened(s)
    }

    /// Starts a new session of `cli` in `folder` with the folder's options.
    func startNew(_ cli: CLIKind, in folder: String, from window: NSWindow?, reusing draft: SessionDraft? = nil) {
        let sessionId = draft?.sessionId ?? (SessionCommand.takesSessionId(cli) ? UUID().uuidString.lowercased() : nil)
        let profile = library.profile(cli: cli, folder: folder)
        let (newCommand, _) = SessionCommand.new(cli, profile: profile, sessionId: sessionId, folder: folder)
        let command = withClaudeTheme(newCommand, cli: cli, folder: folder, profile: profile)
        // Recorded now: the CLI writes nothing until the first prompt.
        let record = draft.map { d -> SessionDraft in
            var d = d
            d.createdAt = Date()
            return d
        } ?? SessionDraft(cli: cli, sessionId: sessionId, folder: folder)
        registry.addDraft(record)
        ProxicaAnalytics.shared.session("new", cli: cli)
        launch(command: command, cwd: folder, sessionKey: record.key, from: window, newWindow: false, style: (cli, folder))
        registry.rescan(after: 1)
    }

    /// Opens a tab typing `command`; returns the new surface's id.
    @discardableResult
    private func launch(command: String, cwd: String, sessionKey: String?, from window: NSWindow?, newWindow: Bool,
                        style: (CLIKind, String)? = nil) -> UUID? {
        guard let ghostty = (NSApp.delegate as? AppDelegate)?.ghostty else { return nil }

        var config = Ghostty.SurfaceConfiguration()
        config.workingDirectory = cwd
        // Typed into the user's interactive shell rather than run as the
        // surface command: shell init (nvm, PATH) applies, the command lands
        // in history, and the tab stays open at a prompt when the CLI exits.
        config.initialInput = command + "\n"
        if let sessionKey { config.environmentVariables["PROXICA_SESSION_ID"] = sessionKey }

        let parent = window ?? NSApp.keyWindow
        let controller: TerminalController?
        if newWindow || parent == nil {
            controller = TerminalController.newWindow(ghostty, withBaseConfig: config, withParent: parent)
        } else {
            controller = TerminalController.newTab(ghostty, from: parent, withBaseConfig: config)
        }

        let surface = controller?.surfaceTree.first(where: { _ in true })
        if let sessionKey, let surface { launched[surface.id] = sessionKey }
        if let style, let surface {
            // The core surface is created with the view; give it a moment.
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.15) { [weak self, weak surface] in
                if let surface { self?.style(surface, cli: style.0, folder: style.1) }
            }
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) { [weak self] in self?.refresh() }
        return surface?.id
    }

    /// Adds the flag that gives a Claude session the folder's terminal
    /// theme, so the colors Claude draws itself (selection, message
    /// backgrounds) stay readable. See ClaudeThemeSync.
    private func withClaudeTheme(_ command: String, cli: CLIKind, folder: String, profile: CLIProfile) -> String {
        guard let argument = ClaudeThemeSync.argument(cli: cli, folder: folder, profile: profile) else { return command }
        return command + " " + argument
    }

    // MARK: Appearance

    /// Whether Proxica gave this tab a folder appearance.
    func isStyled(_ surfaceID: UUID) -> Bool { styled[surfaceID] != nil }

    /// Applies the folder's appearance to a tab and remembers the link so it
    /// is re-applied after config reloads and option edits.
    private func style(_ surface: Ghostty.SurfaceView, cli: CLIKind, folder: String) {
        let profile = library.profile(cli: cli, folder: folder)
        ClaudeThemeSync.refresh(cli: cli, folder: folder, profile: profile)
        let appearance = profile.appearance ?? TerminalAppearance()
        let wasStyled = styled[surface.id] != nil
        styled[surface.id] = (cli, folder)
        if appearance.isEmpty {
            if wasStyled { SurfaceAppearance.reset(surface) }
        } else {
            SurfaceAppearance.apply(appearance, to: surface)
        }
    }

    private func restyleAll() {
        guard !styled.isEmpty else { return }
        for controller in TerminalController.all {
            for surface in controller.surfaceTree {
                if let link = styled[surface.id] { style(surface, cli: link.cli, folder: link.folder) }
            }
        }
    }

    /// The tab windows a session is open in (one per tab, since every tab
    /// is its own NSWindow).
    func windows(showing sessionKey: String) -> [NSWindow] {
        (locations[sessionKey] ?? []).compactMap { $0.surface?.window }
    }

    private func bestLocation(for s: DiscoveredSession, near window: NSWindow?) -> Location? {
        let all = (locations[s.id] ?? []).filter { $0.surface != nil }
        let here = Self.group(of: window)
        return all.first { $0.group == here } ?? all.first
    }

    private func focus(_ loc: Location) {
        guard let controller = loc.controller, let surface = loc.surface else { return }
        controller.window?.makeKeyAndOrderFront(nil)
        controller.focusSurface(surface)
    }

    private func alert(_ title: String, _ info: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = info
        a.runModal()
    }
}
