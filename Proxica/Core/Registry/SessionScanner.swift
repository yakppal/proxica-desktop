import Foundation

/// Combines all sources into one list and attaches running processes.
/// Not thread-safe: use from one serial queue (SessionRegistry does).
final class SessionScanner {
    let env: SessionEnvironment
    let claude: ClaudeSource
    let codex: CodexSource
    let gemini: GeminiSource
    let qwen: QwenSource
    /// Qwen Code's older, Gemini-style hashed layout.
    let qwenLegacy: GeminiSource
    let kimi: KimiSource
    let qoder: ClaudeSource
    let codebuddy: ClaudeSource

    /// Renamed or moved folders, applied to every session's folder.
    private(set) var moves = FolderMoves()
    /// Moves learned from running sessions since the last scan.
    private var learnedMoves: [String: String] = [:]

    /// How recently a transcript must have changed for a running session
    /// without a live-status registry to count as busy rather than idle.
    var busyWindow: TimeInterval = 4

    init(env: SessionEnvironment = .current) {
        self.env = env
        claude = ClaudeSource(env: env)
        codex = CodexSource(env: env)
        gemini = GeminiSource(env: env)
        qwen = QwenSource(env: env)
        qwenLegacy = GeminiSource(env: env, cli: .qwen, tmpRoot: env.qwenTmp)
        kimi = KimiSource(env: env)
        qoder = ClaudeSource(env: env, cli: .qoder, projectsRoot: env.qoderProjects)
        codebuddy = ClaudeSource(env: env, cli: .codebuddy, projectsRoot: env.codebuddyProjects)
    }

    struct Result {
        var sessions: [DiscoveredSession]
        /// Folder hashes resolved during this scan (hash -> path), for the
        /// caller to persist. Gemini/Qwen use sha256, Kimi md5.
        var newFolderHashes: [String: String]
        /// Folder moves learned from running sessions (old -> new), for the
        /// caller to persist.
        var newFolderMoves: [String: String] = [:]
    }

    /// Seeds folder moves remembered from earlier runs, or set by the user.
    func remember(folderMoves: [String: String]) {
        for (old, new) in folderMoves { moves.add(old: old, new: new) }
    }

    /// Seeds folder hashes remembered from earlier runs.
    func remember(folderHashes: [String: String]) {
        gemini.remember(roots: folderHashes)
        qwenLegacy.remember(roots: folderHashes)
        kimi.remember(folders: folderHashes)
    }

    /// Assigns a user-chosen folder to a hashed project. Returns false when
    /// the folder does not match.
    func locate(hash: String, folder: String) -> Bool {
        let path = (folder as NSString).standardizingPath
        if hash.count == 32 || hash.hasPrefix("wd_") {
            return kimi.locate(key: hash, folder: path)
        }
        let a = gemini.locate(hash: hash, folder: path)
        let b = qwenLegacy.locate(hash: hash, folder: path)
        return a || b
    }

    func scan(now: Date = Date()) -> Result {
        let known = claude.scan() + codex.scan() + qwen.scan() + qoder.scan() + codebuddy.scan()
        var hashed = gemini.scan() + qwenLegacy.scan() + kimi.scan()

        // Folders are only stored as hashes for Gemini, old Qwen, and Kimi
        // Code; match them against folders every other session names.
        var newHashes: [String: String] = [:]
        let candidates = Array(Set(known.compactMap(\.cwd) + hashed.compactMap(\.cwd)))
        let unresolvedSha = Set(hashed.filter { $0.cwd == nil && $0.cli != .kimi }.compactMap(\.projectHash))
        if !unresolvedSha.isEmpty {
            newHashes.merge(gemini.resolve(hashes: unresolvedSha, candidates: candidates)) { a, _ in a }
            qwenLegacy.remember(roots: newHashes)
            gemini.remember(roots: newHashes)
        }
        if !kimi.unresolvedKeys.isEmpty {
            newHashes.merge(kimi.resolve(keys: kimi.unresolvedKeys, candidates: candidates)) { a, _ in a }
        }
        if !newHashes.isEmpty {
            for i in hashed.indices where hashed[i].cwd == nil {
                if let h = hashed[i].projectHash { hashed[i].cwd = newHashes[h] }
            }
        }

        var sessions = known + hashed
        learnedMoves = [:]
        attachProcesses(to: &sessions, now: now)
        for (old, new) in learnedMoves { moves.add(old: old, new: new) }
        if !moves.isEmpty {
            for i in sessions.indices { sessions[i].cwd = moves.apply(sessions[i].cwd) }
        }
        annotateTmux(&sessions)
        sessions.sort { $0.updatedAt > $1.updatedAt }
        return Result(sessions: sessions, newFolderHashes: newHashes, newFolderMoves: learnedMoves)
    }

    // MARK: Live state

    private func attachProcesses(to sessions: inout [DiscoveredSession], now: Date) {
        var index: [String: Int] = [:]
        for (i, s) in sessions.enumerated() { index[s.id] = i }

        let table = ProcessTable.snapshot()
        var ttyByPid: [Int32: String] = [:]
        for p in table { if let t = p.tty { ttyByPid[p.pid] = t } }

        var pending: [DiscoveredSession] = []

        // Claude: the registry names the exact session, even before its
        // transcript exists.
        for entry in claude.registry() {
            let process = SessionProcess(
                pid: entry.pid,
                tty: ttyByPid[entry.pid],
                activity: ClaudeSource.activity(fromRegistryStatus: entry.status)
            )
            if let i = index[DiscoveredSession.key(cli: .claude, cliSessionId: entry.sessionId)] {
                sessions[i].process = process
                learnMove(recorded: sessions[i].cwd, live: entry.cwd)
            } else {
                pending.append(Self.pending(.claude, id: entry.sessionId, cwd: entry.cwd, origin: entry.entrypoint,
                                            started: entry.startedAt ?? now, process: process, env: env))
            }
        }

        // Everything else: match by resume argument, else by folder.
        for proc in CLIProcessFinder.find(in: table) {
            let target: Int?
            if let arg = proc.sessionIdArgument,
               let i = index[DiscoveredSession.key(cli: proc.cli, cliSessionId: arg)] {
                target = i
            } else {
                target = newestSession(for: proc, in: sessions)
            }
            guard let i = target, sessions[i].process == nil else {
                // A new chat with nothing written yet. Resumed sessions that
                // could not be matched are left out rather than shown as new.
                if target == nil, !proc.resumes {
                    let process = SessionProcess(pid: proc.pid, tty: proc.tty, activity: .idle)
                    pending.append(Self.pending(proc.cli, id: proc.sessionIdArgument ?? "new-\(proc.pid)", cwd: proc.cwd,
                                                origin: nil, started: proc.startTime, process: process, env: env))
                }
                continue
            }
            let recent = now.timeIntervalSince(sessions[i].updatedAt) < busyWindow
            sessions[i].process = SessionProcess(pid: proc.pid, tty: proc.tty, activity: recent ? .busy : .idle)
            // Matched by its id, so the process's folder is this session's.
            if proc.sessionIdArgument != nil { learnMove(recorded: sessions[i].cwd, live: proc.cwd) }
        }
        sessions += pending
    }

    /// A running session whose recorded folder no longer exists, while its
    /// process runs in another folder: the folder was renamed or moved (the
    /// process's working directory follows the rename).
    private func learnMove(recorded: String?, live: String?) {
        guard let recorded, let live, recorded != live,
              moves.apply(recorded) != live,
              !FolderAccess.folderExists(recorded), FolderAccess.folderExists(live)
        else { return }
        learnedMoves[recorded] = live
    }

    private static func pending(_ cli: CLIKind, id: String, cwd: String?, origin: String?, started: Date,
                                process: SessionProcess, env: SessionEnvironment) -> DiscoveredSession {
        var s = DiscoveredSession(cli: cli, cliSessionId: id, cwd: cwd, title: "New chat", firstPrompt: nil,
                                  updatedAt: started, transcriptURL: URL(fileURLWithPath: "/dev/null"),
                                  projectHash: nil, origin: origin)
        s.process = process
        s.isPending = true
        return s
    }

    /// Marks running sessions that live in tmux panes, and whether anyone is
    /// attached. One `tmux list-panes` call per scan, only when needed.
    private func annotateTmux(_ sessions: inout [DiscoveredSession]) {
        guard sessions.contains(where: { $0.process?.tty != nil }) else { return }
        let panes = TmuxProbe.panes()
        guard !panes.isEmpty else { return }
        for i in sessions.indices {
            guard let tty = sessions[i].process?.tty, let pane = panes[tty] else { continue }
            sessions[i].process?.tmuxSession = pane.session
            sessions[i].process?.attached = pane.attached
        }
    }

    /// The most recently updated session of the process's CLI in its folder
    /// that was touched after the process started.
    private func newestSession(for proc: CLIProcess, in sessions: [DiscoveredSession]) -> Int? {
        guard let cwd = proc.cwd else { return nil }
        let sha = GeminiSource.projectHash(for: cwd)
        let md5 = KimiSource.md5(cwd)
        var best: Int?
        for (i, s) in sessions.enumerated() where s.cli == proc.cli && s.process == nil {
            let sameFolder = s.cwd == cwd || s.projectHash == sha || s.projectHash == md5
            guard sameFolder, s.updatedAt >= proc.startTime.addingTimeInterval(-1) else { continue }
            if best == nil || s.updatedAt > sessions[best!].updatedAt { best = i }
        }
        return best
    }
}
