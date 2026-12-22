import Combine
import CoreServices
import Foundation

/// The app-wide, always-current list of AI sessions.
///
/// Proxica's SQLite index is the list the sidebar starts from: it is shown
/// at once on launch, then synced with the CLIs' own session folders.
/// Scans run on a private serial queue. File-system events on the CLIs'
/// session folders trigger a debounced rescan; process-exit notifications
/// and a slow timer refresh live state, which produces no file events for
/// most CLIs. Each scan writes only changed rows back to the index.
final class SessionRegistry: ObservableObject {
    @Published private(set) var sessions: [DiscoveredSession] = []
    @Published private(set) var lastScan: Date?
    /// True once a real scan has run. The cached list shown at launch has no
    /// process state, so "not running" can't be trusted before this.
    @Published private(set) var hasLiveState = false

    /// Called on the main queue with folder hashes (Gemini, old Qwen, Kimi)
    /// resolved during a scan, for the caller to persist.
    var onNewFolderHashes: (([String: String]) -> Void)?
    /// Called on the main queue with folder moves (old -> new) learned from
    /// running sessions, for the caller to persist.
    var onNewFolderMoves: (([String: String]) -> Void)?

    private let scanner: SessionScanner
    private let store: MetadataStore?
    /// The index as last written to SQLite, without process state.
    private var index: [String: DiscoveredSession] = [:]
    /// Chats started from Proxica without a transcript yet, by key.
    private var drafts: [String: SessionDraft] = [:]
    private let queue = DispatchQueue(label: "com.yakppal.proxica.session-scan", qos: .utility)
    private var stream: FSEventStreamRef?
    private var timer: DispatchSourceTimer?
    private var pending: DispatchWorkItem?
    /// One exit watcher per running session process, so a closed session
    /// updates at once instead of at the next periodic check.
    private var exitWatchers: [Int32: DispatchSourceProcess] = [:]

    init(env: SessionEnvironment = .current, store: MetadataStore? = nil) {
        scanner = SessionScanner(env: env)
        self.store = store
    }

    deinit { stop() }

    /// Seeds folder hashes remembered from earlier runs.
    func remember(folderHashes: [String: String]) {
        queue.async { self.scanner.remember(folderHashes: folderHashes) }
    }

    /// Seeds folder moves remembered from earlier runs.
    func remember(folderMoves: [String: String]) {
        queue.async { self.scanner.remember(folderMoves: folderMoves) }
    }

    /// Records a chat Proxica just started, so it is listed before (and
    /// even without) its first prompt.
    func addDraft(_ draft: SessionDraft) {
        queue.async {
            self.drafts[draft.key] = draft
            self.store?.saveDraft(draft)
            self.scanNow()
        }
    }

    /// Forgets a chat that never got a transcript.
    func removeDraft(key: String) {
        queue.async {
            guard self.drafts.removeValue(forKey: key) != nil else { return }
            self.store?.deleteDrafts(keys: [key])
            self.scanNow()
        }
    }

    /// Records that the folder `old` is now at `new` and rescans.
    func relocate(folder old: String, to new: String) {
        queue.async { self.scanner.remember(folderMoves: [old: new]) }
        rescan()
    }

    func start(processRefreshInterval: TimeInterval = 3) {
        // Show the cached index immediately; the first scan refines it.
        queue.async {
            let cached = self.store?.allSessions() ?? []
            self.index = Dictionary(cached.map { ($0.id, $0) }, uniquingKeysWith: { a, _ in a })
            let savedDrafts = self.store?.allDrafts() ?? []
            self.drafts = Dictionary(savedDrafts.map { ($0.key, $0) }, uniquingKeysWith: { a, _ in a })
            guard !cached.isEmpty || !savedDrafts.isEmpty else { return }
            let moves = self.scanner.moves
            let sorted = (cached + savedDrafts.map(\.session)).sorted { $0.updatedAt > $1.updatedAt }.map { s in
                var s = s
                s.cwd = moves.apply(s.cwd)
                return s
            }
            DispatchQueue.main.async {
                if self.lastScan == nil {
                    self.sessions = sorted
                    self.lastScan = Date()
                }
            }
        }
        rescan()
        startWatching()

        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + processRefreshInterval, repeating: processRefreshInterval, leeway: .milliseconds(500))
        timer.setEventHandler { [weak self] in self?.scanNow() }
        timer.resume()
        self.timer = timer
    }

    func stop() {
        timer?.cancel()
        timer = nil
        for source in exitWatchers.values { source.cancel() }
        exitWatchers = [:]
        if let stream {
            FSEventStreamStop(stream)
            FSEventStreamInvalidate(stream)
            FSEventStreamRelease(stream)
        }
        stream = nil
    }

    /// Schedules a rescan, coalescing bursts of calls within `delay`.
    func rescan(after delay: TimeInterval = 0.25) {
        queue.async {
            self.pending?.cancel()
            let work = DispatchWorkItem { [weak self] in self?.scanNow() }
            self.pending = work
            self.queue.asyncAfter(deadline: .now() + delay, execute: work)
        }
    }

    /// Assigns a user-chosen folder to a hashed project (Gemini, old Qwen,
    /// Kimi). Returns false when the folder does not match the hash.
    func locateFolder(hash: String, folder: String) -> Bool {
        let ok = queue.sync { scanner.locate(hash: hash, folder: folder) }
        if ok { rescan(after: 0) }
        return ok
    }

    /// Forgets a session entirely (after the user moved it to the Trash).
    func forget(key: String) {
        queue.async {
            self.index[key] = nil
            self.store?.deleteSession(key: key)
        }
        rescan(after: 0)
    }

    /// Looks up a session by its Proxica key.
    func session(id: String) -> DiscoveredSession? {
        sessions.first { $0.id == id }
    }

    private func scanNow() {
        let result = scanner.scan()
        watchExits(of: Set(result.sessions.compactMap { $0.process?.pid }))
        let previous = index
        let sync = SessionSync.merge(index: index, scanned: result.sessions)
        index = sync.index
        store?.upsertSessions(sync.changed)
        // History rows are not rescanned; moves apply to them here.
        let moves = scanner.moves
        var merged = moves.isEmpty ? sync.merged : sync.merged.map { s in
            var s = s
            s.cwd = moves.apply(s.cwd)
            return s
        }

        // Drafts: listed until the CLI's own session appears.
        if !drafts.isEmpty {
            let newKeys = Set(sync.changed.filter { previous[$0.id] == nil }.map(\.id))
            let current = drafts.values.map { d -> SessionDraft in
                var d = d
                d.folder = moves.apply(d.folder) ?? d.folder
                return d
            }
            let outcome = DraftResolver.resolve(current, scanned: result.sessions, newKeys: newKeys)
            if !outcome.superseded.isEmpty {
                for d in outcome.superseded { drafts[d.key] = nil }
                store?.deleteDrafts(keys: outcome.superseded.map(\.key))
            }
            merged = (merged + outcome.rows).sorted { $0.updatedAt > $1.updatedAt }
        }
        DispatchQueue.main.async {
            if !self.hasLiveState { self.hasLiveState = true }
            if self.sessions != merged { self.sessions = merged }
            self.lastScan = Date()
            if !result.newFolderHashes.isEmpty { self.onNewFolderHashes?(result.newFolderHashes) }
            if !result.newFolderMoves.isEmpty { self.onNewFolderMoves?(result.newFolderMoves) }
        }
    }

    // MARK: Process exits

    /// Keeps a kqueue exit watcher on exactly the given pids. Runs on `queue`.
    private func watchExits(of pids: Set<Int32>) {
        for (pid, source) in exitWatchers where !pids.contains(pid) {
            source.cancel()
            exitWatchers[pid] = nil
        }
        for pid in pids where exitWatchers[pid] == nil {
            let source = DispatchSource.makeProcessSource(identifier: pid, eventMask: .exit, queue: queue)
            source.setEventHandler { [weak self] in
                guard let self else { return }
                self.exitWatchers[pid]?.cancel()
                self.exitWatchers[pid] = nil
                self.rescan(after: 0.05)
            }
            source.resume()
            exitWatchers[pid] = source
        }
    }

    // MARK: FSEvents

    /// Paths inside the watched roots that actually hold session data.
    /// ~/.codex also holds busy SQLite logs that must not cause rescans.
    private lazy var relevantPrefixes: [String] = scanner.env.sessionDataPrefixes.map { $0.path + "/" }
    private lazy var relevantFiles: Set<String> = Set(scanner.env.sessionDataFiles.map(\.path))

    private func isRelevant(_ path: String) -> Bool {
        if relevantFiles.contains(path) { return true }
        if path.hasSuffix("/subagents") || path.contains("/subagents/") { return false }
        return relevantPrefixes.contains { path.hasPrefix($0) }
    }

    private func startWatching() {
        let paths = scanner.env.watchRoots
            .map(\.path)
            .filter { FileManager.default.fileExists(atPath: $0) } as CFArray

        var context = FSEventStreamContext(
            version: 0,
            info: Unmanaged.passUnretained(self).toOpaque(),
            retain: nil, release: nil, copyDescription: nil)

        let callback: FSEventStreamCallback = { _, info, count, paths, _, _ in
            guard let info else { return }
            let registry = Unmanaged<SessionRegistry>.fromOpaque(info).takeUnretainedValue()
            let list = unsafeBitCast(paths, to: NSArray.self) as? [String] ?? []
            if list.prefix(count).contains(where: registry.isRelevant) {
                registry.rescan()
            }
        }

        guard let stream = FSEventStreamCreate(
            kCFAllocatorDefault, callback, &context, paths,
            FSEventStreamEventId(kFSEventStreamEventIdSinceNow),
            0.2,
            FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagNoDefer | kFSEventStreamCreateFlagUseCFTypes)
        ) else { return }

        FSEventStreamSetDispatchQueue(stream, queue)
        FSEventStreamStart(stream)
        self.stream = stream
    }
}
