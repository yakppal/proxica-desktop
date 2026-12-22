import Foundation

/// Discovers Claude Code sessions, and sessions of CLIs that copy Claude
/// Code's transcript layout (Qoder CLI, CodeBuddy Code).
///
/// Layout (Claude Code 2.1.x):
///   ~/.claude/projects/<cwd slug>/<session uuid>.jsonl   transcripts
///   ~/.claude/projects/<slug>/<uuid>/subagents/*.jsonl   subagents (ignored)
///   ~/.claude/sessions/<pid>.json                        running sessions
///
/// The slug is derived from the cwd at session start and goes stale when a
/// directory is renamed, so the cwd is read from the transcript itself.
final class ClaudeSource {
    let env: SessionEnvironment
    let cli: CLIKind
    /// The `projects` folder holding one subfolder per project.
    let projectsRoot: URL
    private let cache = ParseCache<Parsed>()

    /// Claude Code itself.
    convenience init(env: SessionEnvironment) {
        self.init(env: env, cli: .claude, projectsRoot: env.claudeProjects)
    }

    /// A CLI with Claude Code's layout, e.g. Qoder CLI or CodeBuddy Code.
    init(env: SessionEnvironment, cli: CLIKind, projectsRoot: URL) {
        self.env = env
        self.cli = cli
        self.projectsRoot = projectsRoot
    }

    /// Claude uses UUID file names. The Claude-style clones are only known
    /// from their docs, so accept any plain id, but never subagent files.
    private func isSessionFileName(_ id: String) -> Bool {
        if cli == .claude { return UUID(uuidString: id) != nil }
        guard !id.isEmpty, !id.hasPrefix("agent-") else { return false }
        return id.unicodeScalars.allSatisfy { CharacterSet.alphanumerics.contains($0) || $0 == "-" || $0 == "_" }
    }

    struct Parsed {
        var cwd: String
        var title: String
        var firstPrompt: String?
        /// "cli" for interactive sessions, "sdk-cli" for `claude -p` and SDK
        /// runs, "claude-desktop" for the desktop app.
        var entrypoint: String?
    }

    // Byte patterns that pre-filter lines before JSON parsing. Spaced
    // variants cover clones that pretty-print keys.
    private static let headNeedles = [#""cwd":"#, #""cwd" :"#, #""type":"user""#, #""type": "user""#].map { Data($0.utf8) }
    private static let tailNeedles = ["custom-title", "ai-title", "summary", "last-prompt", "customTitle"]
        .flatMap { [#""type":"\#($0)""#, #""type": "\#($0)""#, #""\#($0)""#] }
        .map { Data($0.utf8) }

    /// One entry of ~/.claude/sessions/<pid>.json.
    struct RegistryEntry {
        var pid: Int32
        var sessionId: String
        var cwd: String?
        var status: String?
        /// "cli" for an interactive run, "sdk-cli" for an automated one.
        var entrypoint: String?
        var startedAt: Date?
    }

    func scan() -> [DiscoveredSession] {
        let fm = FileManager.default
        guard let projectDirs = try? fm.contentsOfDirectory(
            at: projectsRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var seen = Set<URL>()
        var sessions: [DiscoveredSession] = []
        for dir in projectDirs {
            guard (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true,
                  let files = try? fm.contentsOfDirectory(
                      at: dir,
                      includingPropertiesForKeys: [.contentModificationDateKey, .fileSizeKey],
                      options: [.skipsHiddenFiles]
                  )
            else { continue }

            for file in files where file.pathExtension == "jsonl" {
                let id = file.deletingPathExtension().lastPathComponent
                guard isSessionFileName(id) else { continue }
                seen.insert(file)
                guard let parsed = cache.value(for: file, parse: { url, _ in Self.parse(url) }),
                      let stamp = FileStamp(file)
                else { continue }
                sessions.append(DiscoveredSession(
                    cli: cli,
                    cliSessionId: id,
                    cwd: parsed.cwd,
                    title: parsed.title,
                    firstPrompt: parsed.firstPrompt,
                    updatedAt: stamp.mtime,
                    transcriptURL: file,
                    origin: parsed.entrypoint,
                    process: nil
                ))
            }
        }
        cache.retain(only: seen)
        return sessions
    }

    /// Running Claude processes from the registry. Entries whose process is
    /// gone are ignored (Claude leaves them behind after crashes).
    func registry() -> [RegistryEntry] {
        guard cli == .claude, let files = try? FileManager.default.contentsOfDirectory(
            at: env.claudeRegistry,
            includingPropertiesForKeys: nil,
            options: [.skipsHiddenFiles]
        ) else { return [] }

        return files.compactMap { file -> RegistryEntry? in
            guard file.pathExtension == "json",
                  let data = try? Data(contentsOf: file),
                  let obj = LineReader.json(data),
                  let pid = (obj["pid"] as? NSNumber)?.int32Value,
                  let sessionId = obj["sessionId"] as? String,
                  ProcessTable.isAlive(pid)
            else { return nil }
            return RegistryEntry(
                pid: pid,
                sessionId: sessionId,
                cwd: obj["cwd"] as? String,
                status: obj["status"] as? String,
                entrypoint: obj["entrypoint"] as? String,
                startedAt: (obj["startedAt"] as? NSNumber).map { Date(timeIntervalSince1970: $0.doubleValue / 1000) }
            )
        }
    }

    /// Claude writes "busy" while a turn runs and "idle" at the prompt.
    /// "shell" means a background shell task is running while Claude waits
    /// for input, so it counts as idle.
    static func activity(fromRegistryStatus status: String?) -> SessionActivity {
        status == "busy" ? .busy : .idle
    }

    // MARK: Parsing

    static func parse(_ url: URL) -> Parsed? {
        var cwd: String?
        var firstPrompt: String?
        var entrypoint: String?

        LineReader.forEachHeadLine(of: url, maxBytes: 2 << 20) { line in
            guard LineReader.contains(line, anyOf: headNeedles),
                  let rec = LineReader.json(line)
            else { return true }
            if cwd == nil, let c = rec["cwd"] as? String, !c.isEmpty { cwd = c }
            if rec["type"] as? String == "user" {
                if entrypoint == nil { entrypoint = rec["entrypoint"] as? String }
                if firstPrompt == nil, let text = userPrompt(rec) { firstPrompt = text }
            }
            return cwd == nil || firstPrompt == nil
        }

        // A transcript with no user prompt and no cwd has nothing to resume.
        guard let cwd else { return nil }

        var customTitle: String?
        var aiTitle: String?
        var lastPrompt: String?
        for line in LineReader.tailLines(of: url, containingAny: tailNeedles).reversed() {
            guard let rec = LineReader.json(line), let type = rec["type"] as? String else { continue }
            switch type {
            case "custom-title" where customTitle == nil:
                customTitle = rec["customTitle"] as? String
            case "ai-title" where aiTitle == nil:
                aiTitle = rec["aiTitle"] as? String
            case "summary" where aiTitle == nil:
                aiTitle = rec["summary"] as? String
            case "last-prompt" where lastPrompt == nil:
                lastPrompt = rec["lastPrompt"] as? String
            default:
                break
            }
            if customTitle != nil { break }
        }

        let raw = [customTitle, aiTitle, firstPrompt, lastPrompt]
            .compactMap { $0 }
            .first { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
        guard let raw else {
            // Opened and closed without a prompt: nothing worth listing.
            return nil
        }

        return Parsed(
            cwd: cwd,
            title: TitleText.clean(raw),
            firstPrompt: firstPrompt.map { TitleText.clean($0, limit: 500) },
            entrypoint: entrypoint
        )
    }

    /// The typed prompt of a user record, or nil for tool results, slash
    /// command echoes, and injected meta messages.
    static func userPrompt(_ rec: [String: Any]) -> String? {
        if rec["isMeta"] as? Bool == true { return nil }
        if rec["isSidechain"] as? Bool == true { return nil }
        guard let message = rec["message"] as? [String: Any] else { return nil }

        if let parts = message["content"] as? [[String: Any]],
           parts.contains(where: { $0["type"] as? String == "tool_result" }) {
            return nil
        }
        guard let text = TitleText.text(fromContent: message["content"])?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty
        else { return nil }

        let noise = ["<command-", "<local-command", "<system-reminder", "<bash-", "Caveat:", "[Request interrupted"]
        if noise.contains(where: { text.hasPrefix($0) }) { return nil }
        return text
    }
}
