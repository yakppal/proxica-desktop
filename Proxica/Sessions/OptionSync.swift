import Combine
import Foundation
import OSLog

/// Notices options changed inside a running session (`/model` in Claude
/// Code, an approval policy in Codex, ...) and offers to save them to the
/// folder's options, so new chats there start the same way.
///
/// One prompt per session at a time. A prompt answered or dismissed stays
/// settled until that option takes yet another value. Sessions (or every
/// session) can opt into saving without asking.
@MainActor
final class OptionSync: ObservableObject {
    /// The prompt to show per session key.
    @Published private(set) var pending: [String: OptionPrompt] = [:]
    /// The effort level each running session is at ("medium", "max"), by
    /// session key, for CLIs that record it.
    @Published private(set) var efforts: [String: String] = [:]
    /// Sessions whose changes save without asking.
    @Published private(set) var alwaysSaveSessions: Set<String> {
        didSet { defaults.set(Array(alwaysSaveSessions), forKey: Keys.sessions) }
    }
    /// Every session's changes save without asking (Settings › Advanced).
    @Published var alwaysSaveAll: Bool {
        didSet {
            defaults.set(alwaysSaveAll, forKey: Keys.all)
            if alwaysSaveAll { saveAllPending() }
        }
    }

    enum Keys {
        static let all = "proxica.optionSync.alwaysSaveAll"
        static let sessions = "proxica.optionSync.alwaysSaveSessions"
        static let settled = "proxica.optionSync.settled"
    }

    enum AlwaysScope { case session, all }

    private let registry: SessionRegistry
    private let library: SessionLibrary
    private let defaults = UserDefaults.standard
    /// Changes found per session key, from the last read of its transcript.
    private var changes: [String: [ObservedOption]] = [:]
    /// The value last answered (saved or dismissed) per session and flag,
    /// keyed "<session key>|<flag>". A prompt for that same value stays
    /// quiet; a different value, even one answered earlier, asks again.
    private var settled: [String: String] {
        didSet {
            if settled.count > 500 { settled = Dictionary(uniqueKeysWithValues: Array(settled.suffix(400))) }
            defaults.set(settled, forKey: Keys.settled)
        }
    }
    /// Transcript version last read per session key, and when.
    private var read: [String: (FileStamp, Date)] = [:]
    private let queue = DispatchQueue(label: "com.yakppal.proxica.option-sync", qos: .utility)
    private var cancellables: Set<AnyCancellable> = []
    /// Transcripts grow with every token while a turn runs; one read per
    /// session per this interval is enough.
    private static let readInterval: TimeInterval = 2

    init(registry: SessionRegistry, library: SessionLibrary) {
        self.registry = registry
        self.library = library
        alwaysSaveSessions = Set(defaults.stringArray(forKey: Keys.sessions) ?? [])
        alwaysSaveAll = defaults.bool(forKey: Keys.all)
        settled = defaults.dictionary(forKey: Keys.settled) as? [String: String] ?? [:]
    }

    func start() {
        registry.$sessions
            .receive(on: DispatchQueue.main)
            .sink { [weak self] sessions in self?.check(sessions) }
            .store(in: &cancellables)
        // Saved options changed by hand: a pending prompt may now be moot.
        library.$profiles
            .dropFirst()
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.refresh() }
            .store(in: &cancellables)
    }

    func prompt(for sessionKey: String) -> OptionPrompt? { pending[sessionKey] }

    // MARK: Answers

    /// Saves the option to the folder's options and, with `always`, stops
    /// asking for this session or for every session.
    func save(_ p: OptionPrompt, always: AlwaysScope? = nil) {
        var profile = library.profile(cli: p.cli, folder: p.folder)
        profile.settings[p.option.name] = p.option.setting
        library.saveProfile(profile, folder: p.folder)
        ProxicaBootstrap.logger.notice("option sync: saved \(p.option.name, privacy: .public)=\(p.option.setting.value, privacy: .public) for \(p.cli.rawValue, privacy: .public) in folder")
        Self.trace("saved \(p.option.name)=\(p.option.setting.value) for \(p.cli.rawValue) in \(p.folder)")
        Task { @MainActor in ProxicaAnalytics.shared.feature("option_sync_save") }
        settle(p)
        switch always {
        case .session: alwaysSaveSessions.insert(p.sessionKey)
        case .all: alwaysSaveAll = true
        case nil: break
        }
        refresh()
    }

    func dismiss(_ p: OptionPrompt) {
        settle(p)
        refresh()
    }

    private func settle(_ p: OptionPrompt) {
        settled[p.sessionKey + "|" + p.option.name] = p.option.setting.value
    }

    private func isSettled(_ p: OptionPrompt) -> Bool {
        settled[p.sessionKey + "|" + p.option.name] == p.option.setting.value
    }

    /// Settings: ask again for every session that opted out.
    func askEverySessionAgain() {
        alwaysSaveSessions = []
    }

    // MARK: Watching

    private func check(_ sessions: [DiscoveredSession]) {
        let running = sessions.filter { $0.process != nil && !$0.isPending && $0.cwd != nil }
        let keys = Set(running.map(\.id))
        Self.trace("check: \(running.count) running \(running.map(\.id))")
        for key in changes.keys where !keys.contains(key) {
            changes[key] = nil
            read[key] = nil
        }
        for key in efforts.keys where !keys.contains(key) { efforts[key] = nil }
        let now = Date()
        var work: [(DiscoveredSession, CLIProfile)] = []
        for s in running {
            guard let stamp = FileStamp(s.transcriptURL) else { continue }
            if let (last, at) = read[s.id], last == stamp || now.timeIntervalSince(at) < Self.readInterval { continue }
            read[s.id] = (stamp, now)
            work.append((s, library.profile(cli: s.cli, folder: s.cwd)))
        }
        if !work.isEmpty {
            queue.async {
                let found = work.map { s, _ in (s.id, SessionOptionReader.changes(in: s)) }
                let efforts = work.map { s, _ in (s.id, SessionOptionReader.currentEffort(in: s)) }
                Self.trace("read " + found.map { "\($0.0): \($0.1.map(\.name))" }.joined(separator: "; "))
                DispatchQueue.main.async { [weak self] in
                    guard let self else { return }
                    for (key, effort) in efforts where self.efforts[key] != effort { self.efforts[key] = effort }
                    // The reader sees only the tail of a transcript, so a
                    // change found earlier stays known until the same flag
                    // takes a newer value or the session stops.
                    for (key, options) in found {
                        var merged = self.changes[key] ?? []
                        for option in options {
                            merged.removeAll { $0.name == option.name }
                            merged.append(option)
                        }
                        self.changes[key] = merged
                    }
                    self.refresh()
                }
            }
        }
        refresh()
    }

    /// Recomputes `pending` from the changes found and the saved options.
    private func refresh() {
        var next: [String: OptionPrompt] = [:]
        var autosave: [OptionPrompt] = []
        for (key, options) in changes {
            guard let s = registry.session(id: key), s.process != nil else { continue }
            let profile = library.profile(cli: s.cli, folder: s.cwd)
            let differing = OptionPrompt.prompts(for: s, changes: options, profile: profile)
            if alwaysSaveAll || alwaysSaveSessions.contains(key) {
                // Opted in: every value the saved options don't have yet
                // is saved, answered before or not.
                autosave += differing
            } else if let first = differing.first(where: { !isSettled($0) }) {
                next[key] = first
            }
        }
        if !autosave.isEmpty {
            for p in autosave { save(p) }
            return
        }
        if pending != next {
            pending = next
            let summary = next.values.map { "\($0.sessionKey) \($0.option.name)=\($0.option.setting.value)" }.sorted().joined(separator: ", ")
            ProxicaBootstrap.logger.notice("option sync: pending [\(summary, privacy: .public)]")
            Self.trace("pending [\(summary)]")
        }
    }

    /// Debug builds append a trace to PROXICA_OPTION_SYNC_LOG, for checking
    /// the feature against real CLIs without a debugger.
    static func trace(_ line: @autoclosure () -> String) {
        #if DEBUG
        guard let path = ProcessInfo.processInfo.environment["PROXICA_OPTION_SYNC_LOG"], !path.isEmpty else { return }
        let text = "\(Date()) \(line())\n"
        if let h = FileHandle(forWritingAtPath: path) {
            h.seekToEndOfFile()
            h.write(Data(text.utf8))
            try? h.close()
        } else {
            try? text.write(toFile: path, atomically: true, encoding: .utf8)
        }
        #endif
    }

    private func saveAllPending() {
        for p in pending.values { save(p) }
    }
}
