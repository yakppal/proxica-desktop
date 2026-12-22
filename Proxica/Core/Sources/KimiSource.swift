import CryptoKit
import Foundation

/// Discovers Kimi sessions from both generations of Moonshot's CLI.
///
/// kimi-cli (src/kimi_cli/{share,metadata,session}.py):
///   $KIMI_SHARE_DIR|~/.kimi/kimi.json
///       {"work_dirs": [{"path", "kaos", "last_session_id"}]}
///   ~/.kimi/sessions/<md5(path)>/<session uuid>/   ("<kaos>_<md5>" for non-local kaos)
///       context.jsonl, wire.jsonl, state.json {custom_title, ...}
///   wire.jsonl lines are {"type","payload"} envelopes; the first
///   {"type":"TurnBegin","payload":{"user_input": str | [parts]}} is the
///   first prompt, which Kimi also uses as the default title.
///
/// Kimi Code (@moonshot-ai/kimi-code 2.1): $KIMI_CODE_HOME|~/.kimi-code/
///   session_index.jsonl   {"sessionId","sessionDir","workDir"} per session
///   sessions/wd_<slug(folder name)>_<sha256(path)[0:12]>/ses_<id>/
///       state.json (older: session-meta/state.json)
///           {"id","version":2,"cwd","createdAt","updatedAt" (ms),"title",
///            "titleKind","isCustomTitle","lastPrompt","custom",...}
///       agents/main/wire.jsonl: {"type":"turn.prompt","input":[parts],
///           "origin":{"kind":"user"}} opens each user turn
///   Child sessions carry custom.child_session_kind = "child".
///   kimi-cli (above) is deprecated in favor of it.
///
/// Resume: `kimi -S <session id>` from the project folder; Kimi Code refuses
/// to resume a session from another folder.
final class KimiSource {
    let env: SessionEnvironment
    /// work-dir key -> folder, from kimi.json and resolved hashes.
    private(set) var knownFolders: [String: String] = [:]
    private var cache: [URL: (signature: [Date], parsed: Parsed?)] = [:]

    init(env: SessionEnvironment) {
        self.env = env
    }

    struct Parsed {
        var title: String
        var firstPrompt: String?
        var updatedAt: Date
        var primaryFile: URL
        /// The folder state.json records (Kimi Code).
        var cwd: String?
    }

    static func md5(_ path: String) -> String {
        Insecure.MD5.hash(data: Data(path.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    /// Kimi Code's folder key (encodeWorkDirKey): the folder name as a slug
    /// and the start of the path's sha256.
    static func workDirKey(for path: String) -> String {
        var normalized = path.replacingOccurrences(of: "\\", with: "/")
        while normalized.hasSuffix("/") { normalized.removeLast() }
        let name = normalized.split(separator: "/", omittingEmptySubsequences: false).last.map(String.init) ?? normalized
        let dashed = name.lowercased().replacingOccurrences(of: "[^a-z0-9._-]+", with: "-", options: .regularExpression)
        let trim = { (s: String) in s.replacingOccurrences(of: "^-+|-+$", with: "", options: .regularExpression) }
        var slug = trim(String(trim(dashed).prefix(40)))
        if slug.isEmpty || slug == "." || slug == ".." { slug = "workspace" }
        let hash = SHA256.hash(data: Data(normalized.utf8)).map { String(format: "%02x", $0) }.joined()
        return "wd_\(slug)_\(hash.prefix(12))"
    }

    /// True when `path` is the folder a session-directory key stands for:
    /// Kimi Code's wd_ key, or kimi-cli's md5 (optionally "<kaos>_"-prefixed).
    static func key(_ key: String, matches path: String) -> Bool {
        if key.hasPrefix("wd_") { return workDirKey(for: path) == key }
        let hash = md5(path)
        return key == hash || key.hasSuffix("_" + hash)
    }

    var roots: [URL] { [env.kimiShare, env.kimiCodeHome] }

    // MARK: Folders

    /// Reads kimi.json in both homes: the exact folder for each work dir key.
    func loadWorkDirs() {
        for root in roots {
            guard let data = try? Data(contentsOf: root.appendingPathComponent("kimi.json")),
                  let obj = LineReader.json(data),
                  let dirs = obj["work_dirs"] as? [[String: Any]]
            else { continue }
            for d in dirs {
                guard let path = d["path"] as? String else { continue }
                let hash = Self.md5(path)
                let kaos = d["kaos"] as? String ?? "local"
                let key = (kaos.isEmpty || kaos == "local") ? hash : "\(kaos)_\(hash)"
                knownFolders[key] = path
            }
        }
    }

    func remember(folders: [String: String]) {
        knownFolders.merge(folders) { current, _ in current }
    }

    /// Records a folder the user picked for a key. False when it doesn't match.
    @discardableResult
    func locate(key: String, folder: String) -> Bool {
        let path = (folder as NSString).standardizingPath
        guard Self.key(key, matches: path) else { return false }
        knownFolders[key] = path
        return true
    }

    /// Kimi Code's session_index.jsonl: session id -> folder.
    private func sessionIndex() -> [String: String] {
        var result: [String: String] = [:]
        LineReader.forEachHeadLine(of: env.kimiCodeHome.appendingPathComponent("session_index.jsonl"), maxBytes: 8 << 20) { line in
            if let rec = LineReader.json(line), let id = rec["sessionId"] as? String,
               let dir = rec["workDir"] as? String, !dir.isEmpty {
                result[id] = dir
            }
            return true
        }
        return result
    }

    /// Matches unresolved work-dir keys against candidate folders and their
    /// ancestors. Pure hashing, no file-system access.
    @discardableResult
    func resolve(keys: Set<String>, candidates: [String]) -> [String: String] {
        var pending = keys.subtracting(knownFolders.keys)
        guard !pending.isEmpty else { return [:] }
        var found: [String: String] = [:]
        var tried = Set<String>()
        for path in candidates + [env.home.path] {
            var p = (path as NSString).standardizingPath
            while p.count > 1, !pending.isEmpty {
                if tried.insert(p).inserted {
                    for key in pending where Self.key(key, matches: p) {
                        pending.remove(key)
                        found[key] = p
                    }
                }
                p = (p as NSString).deletingLastPathComponent
            }
        }
        knownFolders.merge(found) { current, _ in current }
        return found
    }

    // MARK: Scanning

    /// Work-dir keys seen in the last scan whose folder is unknown.
    private(set) var unresolvedKeys: Set<String> = []

    func scan() -> [DiscoveredSession] {
        loadWorkDirs()
        let index = sessionIndex()
        let fm = FileManager.default
        var sessions: [DiscoveredSession] = []
        var seen = Set<URL>()
        var unresolved = Set<String>()

        for root in roots {
            let sessionsDir = root.appendingPathComponent("sessions", isDirectory: true)
            guard let keyDirs = try? fm.contentsOfDirectory(at: sessionsDir, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for keyDir in keyDirs {
                let key = keyDir.lastPathComponent
                guard let sessionDirs = try? fm.contentsOfDirectory(at: keyDir, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles]) else { continue }
                for dir in sessionDirs where (try? dir.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory == true {
                    seen.insert(dir)
                    guard let parsed = parsed(dir) else { continue }
                    let cwd = parsed.cwd ?? index[dir.lastPathComponent] ?? knownFolders[key]
                    if let cwd, knownFolders[key] == nil, Self.key(key, matches: cwd) { knownFolders[key] = cwd }
                    if cwd == nil { unresolved.insert(key) }
                    sessions.append(DiscoveredSession(
                        cli: .kimi,
                        cliSessionId: dir.lastPathComponent,
                        cwd: cwd,
                        title: parsed.title,
                        firstPrompt: parsed.firstPrompt,
                        updatedAt: parsed.updatedAt,
                        transcriptURL: parsed.primaryFile,
                        projectHash: key,
                        origin: root == env.kimiCodeHome ? "kimi-code" : "kimi-cli",
                        process: nil
                    ))
                }
            }
        }
        cache = cache.filter { seen.contains($0.key) }
        unresolvedKeys = unresolved
        return sessions
    }

    /// The files that describe a session, newest-first irrelevant.
    private static func files(in dir: URL) -> [URL] {
        var urls = ["state.json", "session-meta/state.json", "wire.jsonl", "context.jsonl"].map { dir.appendingPathComponent($0) }
        let agents = dir.appendingPathComponent("agents", isDirectory: true)
        if let agentDirs = try? FileManager.default.contentsOfDirectory(at: agents, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) {
            urls += agentDirs.map { $0.appendingPathComponent("wire.jsonl") }
        }
        return urls.filter { FileManager.default.fileExists(atPath: $0.path) }
    }

    private func parsed(_ dir: URL) -> Parsed? {
        let files = Self.files(in: dir)
        let signature = files.map { FileStamp($0)?.mtime ?? .distantPast }
        if let cached = cache[dir], cached.signature == signature { return cached.parsed }
        let result = Self.parse(dir: dir, files: files)
        cache[dir] = (signature, result)
        return result
    }

    static func parse(dir: URL, files: [URL]) -> Parsed? {
        guard !files.isEmpty else { return nil }

        var title: String?
        var cwd: String?
        var lastPrompt: String?
        var stateUpdated: Date?
        let stateFile = files.first { $0.lastPathComponent == "state.json" }
        if let stateFile, let data = try? Data(contentsOf: stateFile), let state = LineReader.json(data) {
            let custom = state["custom"] as? [String: Any]
            // A child session is part of its parent's conversation.
            if custom?["child_session_kind"] as? String == "child" { return nil }
            title = (state["custom_title"] as? String) ?? (state["title"] as? String)
            if title?.trimmingCharacters(in: .whitespaces).isEmpty == true { title = nil }
            // As Kimi Code's recoverCwd: cwd, then workDir, then custom.cwd.
            cwd = [state["cwd"], state["workDir"], custom?["cwd"]].lazy
                .compactMap { $0 as? String }.first { !$0.isEmpty }
            lastPrompt = (state["lastPrompt"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            if lastPrompt?.isEmpty == true { lastPrompt = nil }
            if let ms = state["updatedAt"] as? NSNumber, ms.doubleValue > 0 {
                stateUpdated = Date(timeIntervalSince1970: ms.doubleValue / 1000)
            }
        }

        var firstPrompt: String?
        for file in files where file.lastPathComponent == "wire.jsonl" {
            firstPrompt = firstTurn(in: file)
            if firstPrompt != nil { break }
        }
        if firstPrompt == nil {
            firstPrompt = firstContextPrompt(in: dir.appendingPathComponent("context.jsonl"))
        }
        if firstPrompt == nil { firstPrompt = lastPrompt }

        // A session nobody typed into is an empty launch.
        guard let shown = title ?? firstPrompt else { return nil }

        let stamps = files.compactMap { f in FileStamp(f).map { (f, $0.mtime) } }
        let newest = stamps.max { $0.1 < $1.1 }
        let primary = files.first { $0.lastPathComponent == "wire.jsonl" } ?? files[0]
        return Parsed(
            title: TitleText.clean(shown),
            firstPrompt: firstPrompt.map { TitleText.clean($0, limit: 500) },
            updatedAt: stateUpdated ?? newest?.1 ?? .distantPast,
            primaryFile: primary,
            cwd: cwd
        )
    }

    /// The first thing the user typed: Kimi Code's first user-origin
    /// `turn.prompt`, or kimi-cli's first TurnBegin, whose envelopes may be
    /// top-level {"type","payload"} or wrapped as {"message": {...}}.
    static func firstTurn(in wire: URL) -> String? {
        var result: String?
        LineReader.forEachHeadLine(of: wire, maxBytes: 1 << 20) { line in
            guard LineReader.contains(line, anyOf: [Data("TurnBegin".utf8), Data("turn.prompt".utf8)]),
                  let rec = LineReader.json(line)
            else { return true }
            if rec["type"] as? String == "turn.prompt" {
                guard (rec["origin"] as? [String: Any])?["kind"] as? String == "user",
                      let text = TitleText.text(fromContent: rec["input"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                      !text.isEmpty
                else { return true }
                result = text
                return false
            }
            let envelope = (rec["message"] as? [String: Any]) ?? rec
            guard envelope["type"] as? String == "TurnBegin",
                  let payload = envelope["payload"] as? [String: Any],
                  let text = TitleText.text(fromContent: payload["user_input"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty
            else { return true }
            result = text
            return false
        }
        return result
    }

    /// First user message of context.jsonl ({"role":"user","content":...}).
    static func firstContextPrompt(in context: URL) -> String? {
        var result: String?
        LineReader.forEachHeadLine(of: context, maxBytes: 1 << 20) { line in
            guard let rec = LineReader.json(line), rec["role"] as? String == "user",
                  let text = TitleText.text(fromContent: rec["content"])?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !text.isEmpty, !text.hasPrefix("<")
            else { return true }
            result = text
            return false
        }
        return result
    }
}
