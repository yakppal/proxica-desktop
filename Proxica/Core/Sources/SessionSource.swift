import Foundation

/// Paths every source reads from. Tests point `home` at a temp directory
/// and pass no environment variables.
struct SessionEnvironment {
    var home: URL
    /// Environment variables that relocate CLI data (QWEN_HOME, ...).
    var variables: [String: String] = [:]

    static var current: SessionEnvironment {
        .init(home: FileManager.default.homeDirectoryForCurrentUser, variables: ProcessInfo.processInfo.environment)
    }

    private func dir(_ variable: String?, default relative: String) -> URL {
        if let variable, let v = variables[variable], !v.isEmpty {
            return URL(fileURLWithPath: (v as NSString).expandingTildeInPath, isDirectory: true)
        }
        return home.appendingPathComponent(relative, isDirectory: true)
    }

    var claudeProjects: URL { home.appendingPathComponent(".claude/projects", isDirectory: true) }
    var claudeRegistry: URL { home.appendingPathComponent(".claude/sessions", isDirectory: true) }
    /// Claude Code custom themes; Claude watches this folder and reloads edits.
    var claudeThemes: URL { home.appendingPathComponent(".claude/themes", isDirectory: true) }
    var codexSessions: URL { home.appendingPathComponent(".codex/sessions", isDirectory: true) }
    var codexIndex: URL { home.appendingPathComponent(".codex/session_index.jsonl") }
    var geminiTmp: URL { home.appendingPathComponent(".gemini/tmp", isDirectory: true) }

    /// Qwen Code: QWEN_HOME (default ~/.qwen); runtime data may be moved
    /// with QWEN_RUNTIME_DIR.
    var qwenHome: URL { dir("QWEN_HOME", default: ".qwen") }
    var qwenRuntime: URL { variables["QWEN_RUNTIME_DIR"].map { _ in dir("QWEN_RUNTIME_DIR", default: ".qwen") } ?? qwenHome }
    var qwenProjects: URL { qwenRuntime.appendingPathComponent("projects", isDirectory: true) }
    /// Older Qwen Code versions used Gemini CLI's hashed layout.
    var qwenTmp: URL { qwenRuntime.appendingPathComponent("tmp", isDirectory: true) }

    /// Kimi CLI (kimi-cli): KIMI_SHARE_DIR, default ~/.kimi.
    var kimiShare: URL { dir("KIMI_SHARE_DIR", default: ".kimi") }
    /// Kimi Code CLI (kimi-code): KIMI_CODE_HOME, default ~/.kimi-code.
    var kimiCodeHome: URL { dir("KIMI_CODE_HOME", default: ".kimi-code") }

    /// Qoder CLI: QODER_CONFIG_DIR, default ~/.qoder.
    var qoderProjects: URL { dir("QODER_CONFIG_DIR", default: ".qoder").appendingPathComponent("projects", isDirectory: true) }
    var codebuddyProjects: URL { home.appendingPathComponent(".codebuddy/projects", isDirectory: true) }

    /// The folder whose existence means the CLI has been used here.
    func dataRoot(for cli: CLIKind) -> URL {
        switch cli {
        case .claude: return home.appendingPathComponent(".claude", isDirectory: true)
        case .codex: return home.appendingPathComponent(".codex", isDirectory: true)
        case .gemini: return home.appendingPathComponent(".gemini", isDirectory: true)
        case .qwen: return qwenHome
        case .kimi: return FileManager.default.fileExists(atPath: kimiCodeHome.path) ? kimiCodeHome : kimiShare
        case .qoder: return qoderProjects.deletingLastPathComponent()
        case .codebuddy: return codebuddyProjects.deletingLastPathComponent()
        }
    }

    func hasData(for cli: CLIKind) -> Bool {
        FileManager.default.fileExists(atPath: dataRoot(for: cli).path)
    }

    /// Directories whose changes should trigger a rescan.
    var watchRoots: [URL] {
        [claudeProjects, claudeRegistry, codexSessions, codexIndex.deletingLastPathComponent(), geminiTmp,
         qwenProjects, qwenTmp, kimiShare, kimiCodeHome, qoderProjects, codebuddyProjects]
    }

    /// Paths inside the watch roots that hold session data. Anything else
    /// (logs, caches, SQLite files) must not cause rescans.
    var sessionDataPrefixes: [URL] {
        [claudeProjects, claudeRegistry, codexSessions, geminiTmp, qwenProjects, qwenTmp,
         kimiShare.appendingPathComponent("sessions"), kimiCodeHome.appendingPathComponent("sessions"),
         qoderProjects, codebuddyProjects]
    }

    var sessionDataFiles: [URL] {
        [codexIndex, kimiShare.appendingPathComponent("kimi.json"), kimiCodeHome.appendingPathComponent("kimi.json")]
    }
}

/// Identity of a file version, used to skip reparsing unchanged files.
struct FileStamp: Hashable {
    var mtime: Date
    var size: Int

    init?(_ url: URL) {
        guard let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]),
              let mtime = values.contentModificationDate,
              let size = values.fileSize
        else { return nil }
        self.mtime = mtime
        self.size = size
    }
}

/// Parse results cached per file across rescans.
final class ParseCache<Value> {
    private var entries: [URL: (FileStamp, Value?)] = [:]

    /// Returns the cached value when the file is unchanged, otherwise
    /// parses it and caches the result (including a nil "skip" result).
    func value(for url: URL, parse: (URL, FileStamp) -> Value?) -> Value? {
        guard let stamp = FileStamp(url) else { return nil }
        if let (cachedStamp, value) = entries[url], cachedStamp == stamp {
            return value
        }
        let value = parse(url, stamp)
        entries[url] = (stamp, value)
        return value
    }

    /// Drops entries for files that no longer exist.
    func retain(only urls: Set<URL>) {
        entries = entries.filter { urls.contains($0.key) }
    }
}

/// Shared text helpers for titles.
enum TitleText {
    /// Collapses whitespace and trims to a sidebar-friendly length.
    static func clean(_ text: String, limit: Int = 120) -> String {
        let collapsed = text
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
        if collapsed.count <= limit { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }

    /// Extracts plain text from a message `content` that is either a string
    /// or an array of parts like `[{"type":"text","text":"..."}]`.
    static func text(fromContent content: Any?) -> String? {
        if let s = content as? String { return s }
        if let parts = content as? [[String: Any]] {
            let texts = parts.compactMap { part -> String? in
                if let t = part["text"] as? String { return t }
                return nil
            }
            return texts.isEmpty ? nil : texts.joined(separator: " ")
        }
        return nil
    }
}

/// ISO-8601 parsing that accepts fractional seconds.
enum ISODate {
    private static let withFraction: ISO8601DateFormatter = {
        let f = ISO8601DateFormatter()
        f.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return f
    }()

    private static let plain = ISO8601DateFormatter()

    static func parse(_ s: String?) -> Date? {
        guard let s else { return nil }
        return withFraction.date(from: s) ?? plain.date(from: s)
    }
}
