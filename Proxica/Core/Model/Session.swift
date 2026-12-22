import Foundation

/// The AI CLIs Proxica manages. Order is the sidebar's section order.
enum CLIKind: String, Codable, CaseIterable, Hashable {
    case claude
    case codex
    case gemini
    case qwen
    case kimi
    case qoder
    case codebuddy

    var displayName: String {
        switch self {
        case .claude: return "Claude Code"
        case .codex: return "Codex"
        case .gemini: return "Gemini CLI"
        case .qwen: return "Qwen Code"
        case .kimi: return "Kimi Code"
        case .qoder: return "Qoder CLI"
        case .codebuddy: return "CodeBuddy Code"
        }
    }

    /// Short lowercase label used in rows ("claude · idle · 2m").
    var shortName: String { rawValue }

    /// The command that starts the CLI.
    var binary: String {
        switch self {
        case .claude: return "claude"
        case .codex: return "codex"
        case .gemini: return "gemini"
        case .qwen: return "qwen"
        case .kimi: return "kimi"
        case .qoder: return "qoder"
        case .codebuddy: return "codebuddy"
        }
    }

    /// Always offered for new sessions; the others only once their data
    /// folder exists (the CLI has been used on this Mac).
    var isPrimary: Bool { self == .claude || self == .codex || self == .gemini }
}

/// What a session is doing right now, as far as Proxica can tell.
enum SessionActivity: String, Codable, Hashable {
    /// A CLI process for this session is running and working.
    case busy
    /// A CLI process for this session is running and waiting for input.
    case idle
    /// Not running anywhere Proxica can see.
    case stopped
}

/// A live CLI process attached to a session.
struct SessionProcess: Hashable, Codable {
    var pid: Int32
    /// Terminal device name without "/dev/", e.g. "ttys012". Nil when the
    /// process has no controlling terminal (IDE extensions, daemons).
    var tty: String?
    var activity: SessionActivity
    /// tmux session hosting the CLI, when it runs inside tmux.
    var tmuxSession: String?
    /// False when inside tmux and no tmux client is attached: the CLI keeps
    /// running but no terminal window shows it.
    var attached: Bool = true
}

/// One AI CLI session found on disk.
struct DiscoveredSession: Identifiable, Hashable {
    /// Stable Proxica key: "<cli>:<cliSessionId>".
    var id: String { Self.key(cli: cli, cliSessionId: cliSessionId) }

    var cli: CLIKind
    /// The CLI's own session id (the value passed to its resume flag).
    var cliSessionId: String
    /// Directory the session belongs to. Nil when it cannot be resolved
    /// (a Gemini project hash with no matching folder yet).
    var cwd: String?
    /// Title shown in the sidebar, before any Proxica rename.
    var title: String
    /// First real user prompt, for search and tooltips.
    var firstPrompt: String?
    var updatedAt: Date
    var transcriptURL: URL
    /// Gemini only: sha256 of the project root, used to resolve `cwd`.
    var projectHash: String?
    /// Where the session was started from, when the CLI records it
    /// (e.g. "cli", "vscode").
    var origin: String?
    /// Set when a process for this session is running.
    var process: SessionProcess?
    /// False when the CLI deleted the transcript (e.g. Claude's 30-day
    /// cleanup). Proxica keeps the row as history; it can't be resumed.
    var isAvailable = true
    /// A running CLI that has not written a transcript yet (a new chat
    /// before its first prompt). Listed as a new chat, never stored, and
    /// replaced by the real session once the transcript appears.
    var isPending = false

    var activity: SessionActivity { process?.activity ?? .stopped }

    static func key(cli: CLIKind, cliSessionId: String) -> String {
        "\(cli.rawValue):\(cliSessionId)"
    }

    /// Whether the working directory still exists. Protected folders
    /// (Desktop, Documents, cloud drives) are assumed to exist, since
    /// checking them would raise a macOS privacy prompt.
    var cwdExists: Bool {
        guard let cwd else { return false }
        return FolderAccess.folderExists(cwd)
    }
}
