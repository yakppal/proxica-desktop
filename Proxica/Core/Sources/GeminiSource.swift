import CryptoKit
import Foundation

/// Discovers Gemini CLI sessions.
///
/// Layouts:
///   gemini-cli 0.20:
///     ~/.gemini/tmp/<sha256(project root)>/chats/session-<ts>-<short>.json
///       {"sessionId","projectHash","startTime","lastUpdated","messages":[...]}
///   gemini-cli 0.61 (both may exist for one session):
///     ~/.gemini/tmp/<project name>/.project_root      the project path
///     ~/.gemini/tmp/<project name>/chats/session-<ts>-<short>.jsonl
///       header {"sessionId","projectHash","startTime","lastUpdated","kind"},
///       then message records ({"id","type","content",...}) and
///       {"$set": {...}} patches (messages, lastUpdated, summary).
///
/// In the old layout the project root is only stored as a hash, so the
/// folder is recovered by hashing candidate directories. `gemini --resume
/// <uuid>` must run in that folder because sessions are listed per project.
///
/// Also reads Qwen Code's older layout (~/.qwen/tmp/<sha256>/chats), which
/// Qwen inherited from Gemini CLI.
final class GeminiSource {
    let env: SessionEnvironment
    let cli: CLIKind
    let tmpRoot: URL
    private let cache = ParseCache<Parsed>()
    /// hash -> path, filled by `resolve(hashes:candidates:)`, `remember`,
    /// and folders the user locates by hand.
    private(set) var knownRoots: [String: String] = [:]

    convenience init(env: SessionEnvironment) {
        self.init(env: env, cli: .gemini, tmpRoot: env.geminiTmp)
    }

    init(env: SessionEnvironment, cli: CLIKind, tmpRoot: URL) {
        self.env = env
        self.cli = cli
        self.tmpRoot = tmpRoot
    }

    struct Parsed {
        var sessionId: String
        var projectHash: String
        var firstPrompt: String?
        var lastUpdated: Date?
        /// Gemini's own name for the chat (0.61 `$set.summary`).
        var summary: String? = nil
    }

    static func projectHash(for path: String) -> String {
        SHA256.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Seeds known project roots (from the Proxica store).
    func remember(roots: [String: String]) {
        knownRoots.merge(roots) { current, _ in current }
    }

    /// Matches unresolved project hashes against candidate folders and their
    /// ancestors. Pure hashing: it never touches the file system, because
    /// listing folders like ~/Documents or ~/Desktop triggers macOS privacy
    /// prompts. Folders that cannot be matched are located by the user.
    /// Returns newly resolved hash -> path pairs.
    @discardableResult
    func resolve(hashes: Set<String>, candidates: [String]) -> [String: String] {
        var pending = hashes.subtracting(knownRoots.keys)
        guard !pending.isEmpty else { return [:] }

        var found: [String: String] = [:]
        var tried = Set<String>()
        var paths = candidates
        paths.append(env.home.path)
        for path in paths {
            var p = (path as NSString).standardizingPath
            while p.count > 1, !pending.isEmpty {
                if tried.insert(p).inserted {
                    let h = Self.projectHash(for: p)
                    if pending.remove(h) != nil { found[h] = p }
                }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        knownRoots.merge(found) { current, _ in current }
        return found
    }

    /// Records a folder the user picked for a project hash. Returns false
    /// when the folder does not hash to it.
    @discardableResult
    func locate(hash: String, folder: String) -> Bool {
        let path = (folder as NSString).standardizingPath
        guard Self.projectHash(for: path) == hash else { return false }
        knownRoots[hash] = path
        return true
    }

    func scan() -> [DiscoveredSession] {
        let fm = FileManager.default
        guard let hashDirs = try? fm.contentsOfDirectory(
            at: tmpRoot,
            includingPropertiesForKeys: [.isDirectoryKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var seen = Set<URL>()
        // One session can be written in both layouts: keep the newest copy.
        var byId: [String: DiscoveredSession] = [:]
        for dir in hashDirs {
            // Named project folders (0.61) state their root.
            if let root = Self.projectRoot(in: dir) {
                let hash = Self.projectHash(for: root)
                if knownRoots[hash] == nil { knownRoots[hash] = root }
            }
            let chats = dir.appendingPathComponent("chats", isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for file in files where ["json", "jsonl"].contains(file.pathExtension) && file.lastPathComponent.hasPrefix("session-") {
                seen.insert(file)
                guard let parsed = cache.value(for: file, parse: { url, _ in Self.parse(url) }),
                      let stamp = FileStamp(file)
                else { continue }
                let session = DiscoveredSession(
                    cli: cli,
                    cliSessionId: parsed.sessionId,
                    cwd: knownRoots[parsed.projectHash],
                    title: TitleText.clean(parsed.summary ?? parsed.firstPrompt ?? "\(cli.displayName) session"),
                    firstPrompt: parsed.firstPrompt,
                    updatedAt: parsed.lastUpdated ?? stamp.mtime,
                    transcriptURL: file,
                    projectHash: parsed.projectHash,
                    origin: nil,
                    process: nil
                )
                if let other = byId[parsed.sessionId], other.updatedAt >= session.updatedAt { continue }
                byId[parsed.sessionId] = session
            }
        }
        cache.retain(only: seen)
        return Array(byId.values)
    }

    /// The path in a named project folder's `.project_root`.
    static func projectRoot(in dir: URL) -> String? {
        guard let text = try? String(contentsOf: dir.appendingPathComponent(".project_root"), encoding: .utf8) else { return nil }
        let path = text.trimmingCharacters(in: .whitespacesAndNewlines)
        return path.hasPrefix("/") ? path : nil
    }

    static func parse(_ url: URL) -> Parsed? {
        url.pathExtension == "jsonl" ? parseLines(url) : parseDocument(url)
    }

    /// The first thing the user typed. Gemini sends its own
    /// `<session_context>` block as the first user message; skip it.
    private static func firstPrompt(in messages: [[String: Any]]) -> String? {
        messages.lazy
            .filter { $0["type"] as? String == "user" }
            .compactMap { TitleText.text(fromContent: $0["content"]) }
            .first {
                let t = $0.trimmingCharacters(in: .whitespacesAndNewlines)
                return !t.isEmpty && !t.hasPrefix("<session_context>")
            }
    }

    /// gemini-cli 0.61 `.jsonl`: header line, then records and patches.
    private static func parseLines(_ url: URL) -> Parsed? {
        var header: [String: Any]?
        var messages: [[String: Any]] = []
        var prompt: String?
        LineReader.forEachHeadLine(of: url) { line in
            guard let obj = LineReader.json(line) else { return true }
            if header == nil { header = obj; return true }
            if let set = obj["$set"] as? [String: Any] {
                if let list = set["messages"] as? [[String: Any]] { messages = list }
            } else if obj["type"] != nil {
                messages.append(obj)
            }
            prompt = firstPrompt(in: messages)
            return prompt == nil
        }
        guard let header,
              let sessionId = header["sessionId"] as? String,
              let hash = header["projectHash"] as? String,
              (header["kind"] as? String ?? "main") == "main",
              let prompt
        else { return nil }

        // lastUpdated and summary are patched as the chat goes on: take the
        // latest of each near the end of the file.
        var lastUpdated = ISODate.parse(header["lastUpdated"] as? String)
        var summary: String?
        var dated = false
        for line in LineReader.tailLines(of: url, maxBytes: 64 * 1024).reversed() {
            guard let set = LineReader.json(line)?["$set"] as? [String: Any] else { continue }
            if !dated, let date = ISODate.parse(set["lastUpdated"] as? String) {
                lastUpdated = max(date, lastUpdated ?? date)
                dated = true
            }
            if summary == nil, let text = set["summary"] as? String,
               !text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
                summary = text
            }
            if dated, summary != nil { break }
        }
        return Parsed(sessionId: sessionId, projectHash: hash,
                      firstPrompt: TitleText.clean(prompt, limit: 500), lastUpdated: lastUpdated,
                      summary: summary)
    }

    /// gemini-cli 0.20 `.json`: one document.
    private static func parseDocument(_ url: URL) -> Parsed? {
        guard let data = try? Data(contentsOf: url),
              let obj = LineReader.json(data),
              let sessionId = obj["sessionId"] as? String,
              let hash = obj["projectHash"] as? String
        else { return nil }

        let firstPrompt = firstPrompt(in: obj["messages"] as? [[String: Any]] ?? [])

        // Sessions with no user message are empty launches.
        guard firstPrompt != nil else { return nil }

        return Parsed(
            sessionId: sessionId,
            projectHash: hash,
            firstPrompt: firstPrompt.map { TitleText.clean($0, limit: 500) },
            lastUpdated: ISODate.parse(obj["lastUpdated"] as? String)
        )
    }
}
