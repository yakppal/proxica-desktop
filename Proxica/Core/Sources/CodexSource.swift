import Foundation

/// Discovers Codex CLI sessions.
///
/// Layout (codex-cli 0.15x):
///   ~/.codex/sessions/YYYY/MM/DD/rollout-<ts>-<uuid>.jsonl
///       first line: {"type":"session_meta","payload":{"id","cwd","source",...}}
///   ~/.codex/session_index.jsonl
///       {"id","thread_name","updated_at"} per rename; last entry wins
final class CodexSource {
    let env: SessionEnvironment
    private let cache = ParseCache<Parsed>()

    init(env: SessionEnvironment) {
        self.env = env
    }

    struct Parsed {
        var id: String
        var cwd: String
        var firstPrompt: String?
        var origin: String?
    }

    func scan() -> [DiscoveredSession] {
        let names = threadNames()
        let fm = FileManager.default
        guard let walker = fm.enumerator(
            at: env.codexSessions,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else { return [] }

        var seen = Set<URL>()
        var sessions: [DiscoveredSession] = []
        for case let file as URL in walker {
            let name = file.lastPathComponent
            guard name.hasPrefix("rollout-"), file.pathExtension == "jsonl" else { continue }
            seen.insert(file)
            guard let parsed = cache.value(for: file, parse: { url, _ in Self.parse(url) }),
                  let stamp = FileStamp(file)
            else { continue }

            let title = names[parsed.id] ?? parsed.firstPrompt ?? "Codex session"
            sessions.append(DiscoveredSession(
                cli: .codex,
                cliSessionId: parsed.id,
                cwd: parsed.cwd,
                title: TitleText.clean(title),
                firstPrompt: parsed.firstPrompt,
                updatedAt: stamp.mtime,
                transcriptURL: file,
                origin: parsed.origin,
                process: nil
            ))
        }
        cache.retain(only: seen)
        return sessions
    }

    /// Latest thread name per session id from session_index.jsonl.
    func threadNames() -> [String: String] {
        guard let data = try? Data(contentsOf: env.codexIndex) else { return [:] }
        var names: [String: String] = [:]
        for line in data.split(separator: 0x0A) {
            guard let rec = LineReader.json(Data(line)),
                  let id = rec["id"] as? String,
                  let name = rec["thread_name"] as? String,
                  !name.isEmpty
            else { continue }
            names[id] = name
        }
        return names
    }

    static func parse(_ url: URL) -> Parsed? {
        var meta: [String: Any]?
        var firstPrompt: String?

        LineReader.forEachHeadLine(of: url, maxBytes: 1 << 20) { line in
            guard let rec = LineReader.json(line) else { return true }
            let payload = rec["payload"] as? [String: Any]
            switch rec["type"] as? String {
            case "session_meta":
                meta = payload
            case "response_item":
                if firstPrompt == nil,
                   payload?["type"] as? String == "message",
                   payload?["role"] as? String == "user",
                   let text = TitleText.text(fromContent: payload?["content"]),
                   isTypedPrompt(text) {
                    firstPrompt = text
                }
            case "event_msg":
                if firstPrompt == nil,
                   payload?["type"] as? String == "user_message",
                   let text = payload?["message"] as? String,
                   isTypedPrompt(text) {
                    firstPrompt = text
                }
            default:
                break
            }
            return meta == nil || firstPrompt == nil
        }

        guard let meta,
              let id = (meta["id"] as? String) ?? (meta["session_id"] as? String),
              let cwd = meta["cwd"] as? String
        else { return nil }

        // Sub-agent threads are resumed through their parent.
        if meta["thread_source"] as? String == "subagent" { return nil }

        return Parsed(
            id: id,
            cwd: cwd,
            firstPrompt: firstPrompt.map { TitleText.clean($0, limit: 500) },
            origin: meta["source"] as? String
        )
    }

    /// Codex injects environment and instruction blocks as user messages.
    static func isTypedPrompt(_ text: String) -> Bool {
        let t = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if t.isEmpty { return false }
        let injected = ["<environment_context", "<user_instructions", "<INSTRUCTIONS", "# AGENTS.md", "<permissions", "<collaboration_mode"]
        return !injected.contains { t.hasPrefix($0) }
    }
}
