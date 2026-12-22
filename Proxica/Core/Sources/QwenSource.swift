import Foundation

/// Discovers Qwen Code sessions (current layout).
///
/// Layout (qwen-code, packages/core chatRecordingService + storage):
///   $QWEN_RUNTIME_DIR|$QWEN_HOME|~/.qwen/projects/<sanitizeCwd(root)>/chats/<sessionId>.jsonl
///     one ChatRecord per line: {uuid, parentUuid, sessionId, timestamp,
///     type: user|assistant|tool_result|system, subtype?, message, cwd, version}
///     custom titles: {type: system, subtype: custom_title,
///                     systemPayload: {customTitle, titleSource}}
///   sanitizeCwd replaces every non-alphanumeric character with "-".
///
/// Older versions used Gemini CLI's hashed `tmp/` layout; GeminiSource reads
/// those. Resume: `qwen --resume <sessionId>` from the project folder.
final class QwenSource {
    let env: SessionEnvironment
    private let cache = ParseCache<Parsed>()

    init(env: SessionEnvironment) {
        self.env = env
    }

    struct Parsed {
        var sessionId: String
        var cwd: String
        var title: String
        var firstPrompt: String?
    }

    private static let headNeedles = [#""cwd""#, #""type":"user""#, #""type": "user""#].map { Data($0.utf8) }
    private static let titleNeedles = [#""custom_title""#].map { Data($0.utf8) }

    /// Qwen Code's project folder name for a path.
    static func sanitize(_ path: String) -> String {
        String(path.unicodeScalars.map { scalar -> Character in
            (scalar.isASCII && CharacterSet.alphanumerics.contains(scalar)) ? Character(scalar) : "-"
        })
    }

    func scan() -> [DiscoveredSession] {
        let fm = FileManager.default
        guard let projectDirs = try? fm.contentsOfDirectory(at: env.qwenProjects, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
        else { return [] }

        var seen = Set<URL>()
        var sessions: [DiscoveredSession] = []
        for dir in projectDirs {
            let chats = dir.appendingPathComponent("chats", isDirectory: true)
            guard let files = try? fm.contentsOfDirectory(at: chats, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else { continue }
            for file in files where file.pathExtension == "jsonl" {
                seen.insert(file)
                guard let parsed = cache.value(for: file, parse: { url, _ in Self.parse(url) }),
                      let stamp = FileStamp(file)
                else { continue }
                sessions.append(DiscoveredSession(
                    cli: .qwen,
                    cliSessionId: parsed.sessionId,
                    cwd: parsed.cwd,
                    title: parsed.title,
                    firstPrompt: parsed.firstPrompt,
                    updatedAt: stamp.mtime,
                    transcriptURL: file,
                    origin: nil,
                    process: nil
                ))
            }
        }
        cache.retain(only: seen)
        return sessions
    }

    static func parse(_ url: URL) -> Parsed? {
        var sessionId: String?
        var cwd: String?
        var firstPrompt: String?

        LineReader.forEachHeadLine(of: url, maxBytes: 2 << 20) { line in
            guard LineReader.contains(line, anyOf: headNeedles), let rec = LineReader.json(line) else { return true }
            if sessionId == nil { sessionId = rec["sessionId"] as? String }
            if cwd == nil, let c = rec["cwd"] as? String, !c.isEmpty { cwd = c }
            if firstPrompt == nil, rec["type"] as? String == "user", let text = promptText(rec) {
                firstPrompt = text
            }
            return sessionId == nil || cwd == nil || firstPrompt == nil
        }

        let id = sessionId ?? url.deletingPathExtension().lastPathComponent
        guard let cwd, firstPrompt != nil else { return nil }

        var customTitle: String?
        for line in LineReader.tailLines(of: url, containingAny: titleNeedles).reversed() {
            guard let rec = LineReader.json(line), rec["subtype"] as? String == "custom_title" else { continue }
            let payload = rec["systemPayload"] as? [String: Any]
            if let t = payload?["customTitle"] as? String, !t.isEmpty { customTitle = t; break }
        }

        return Parsed(
            sessionId: id,
            cwd: cwd,
            title: TitleText.clean(customTitle ?? firstPrompt ?? "Qwen Code session"),
            firstPrompt: firstPrompt.map { TitleText.clean($0, limit: 500) }
        )
    }

    /// Text of a user record: `message.parts[].text` (Gemini-style) or
    /// `message.content`.
    static func promptText(_ rec: [String: Any]) -> String? {
        guard let message = rec["message"] as? [String: Any] else { return nil }
        let text = TitleText.text(fromContent: message["parts"]) ?? TitleText.text(fromContent: message["content"])
        guard let t = text?.trimmingCharacters(in: .whitespacesAndNewlines), !t.isEmpty else { return nil }
        // Slash-command echoes and injected context are not prompts.
        if t.hasPrefix("/") || t.hasPrefix("<") { return nil }
        return t
    }
}
