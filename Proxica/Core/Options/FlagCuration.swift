import Foundation

/// Proxica's hand-made layer over the flags read from `--help`: which to
/// hide, how to group and label them, and how they behave on resume.
/// Flags not listed here still appear, in "Other", with the CLI's help text.
enum FlagGroup: String, CaseIterable, Identifiable {
    case permissions = "Permissions"
    case model = "Model"
    case context = "Context & Files"
    case mcp = "MCP & Plugins"
    case session = "Session"
    case integrations = "Integrations"
    case debug = "Debugging"
    case other = "Other"

    var id: String { rawValue }
}

struct FlagCuration {
    /// Script-only, per-run, or session-selecting flags that make no sense
    /// as saved folder options.
    var hidden: Set<String>
    var groups: [String: FlagGroup]
    var labels: [String: String]
    /// Flags the CLI restores itself on resume; not passed again unless the
    /// user marks them "always apply".
    var restoredOnResume: Set<String>
    /// Flags that only affect starting a new session.
    var newOnly: Set<String>
    /// Flags shown first, on the Essentials page, in this order.
    var essentials: [String] = []
    /// Values offered as buttons when the help text lists no choices.
    var suggestions: [String: [String]] = [:]
    /// Friendly names for choice values.
    var choiceLabels: [String: String] = [:]
    /// Preferred order of choice values (least to most permissive).
    var choiceOrder: [String] = []
    /// Flags whose values are folders (rendered as folder chips).
    var folderFlags: Set<String> = []

    static let common: Set<String> = [
        "help", "version", "print", "prompt", "resume", "continue", "session", "session-id",
        "output-format", "input-format", "list-sessions", "delete-session",
    ]

    static func `for`(_ cli: CLIKind) -> FlagCuration {
        switch cli {
        case .claude:
            return claude
        case .qoder, .codebuddy:
            // Qoder and CodeBuddy copy Claude Code's CLI, so reuse its
            // grouping, but not its resume rules: what they restore is
            // unverified, so every option is passed again.
            var c = claude
            c.restoredOnResume = []
            return c
        case .codex: return codex
        case .gemini, .qwen: return gemini
        case .kimi: return FlagCuration(hidden: common, groups: [:], labels: [:], restoredOnResume: [], newOnly: [])
        }
    }

    static let claude = FlagCuration(
        hidden: common.union([
            "json-schema", "include-partial-messages", "replay-user-messages", "fork-session", "from-pr",
            "teleport", "cloud", "background", "no-session-persistence", "max-budget-usd",
            "permission-prompt-tool", "include-hook-events", "environment", "file", "forward-subagent-text",
            "system-prompt-snapshot",
        ]),
        groups: [
            "dangerously-skip-permissions": .permissions, "allow-dangerously-skip-permissions": .permissions,
            "permission-mode": .permissions, "permission-prompts": .permissions, "allowed-tools": .permissions,
            "disallowed-tools": .permissions, "tools": .permissions, "restricted": .permissions, "safe-mode": .permissions,
            "model": .model, "fallback-model": .model, "effort": .model, "betas": .model, "autocompact": .model,
            "add-dir": .context, "append-system-prompt": .context, "system-prompt": .context, "settings": .context,
            "setting-sources": .context, "agent": .context, "agents": .context, "bare": .context,
            "exclude-dynamic-system-prompt-sections": .context,
            "mcp-config": .mcp, "strict-mcp-config": .mcp, "plugin-dir": .mcp, "plugin-url": .mcp,
            "name": .session, "worktree": .session, "tmux": .session, "brief": .session,
            "prompt-suggestions": .session, "disable-slash-commands": .session,
            "ide": .integrations, "chrome": .integrations, "no-chrome": .integrations, "remote-control": .integrations,
            "remote-control-session-name-prefix": .integrations, "ax-screen-reader": .integrations,
            "debug": .debug, "debug-file": .debug, "verbose": .debug,
        ],
        labels: [
            "dangerously-skip-permissions": "Skip all permission prompts",
            "allow-dangerously-skip-permissions": "Allow switching to skip-permissions",
            "permission-mode": "Permission mode",
            "allowed-tools": "Allowed tools", "disallowed-tools": "Disallowed tools",
            "model": "Model", "fallback-model": "Fallback model", "effort": "Effort",
            "add-dir": "Extra folders", "append-system-prompt": "Append to system prompt",
            "system-prompt": "Replace system prompt", "mcp-config": "MCP config", "strict-mcp-config": "Only this MCP config",
            "plugin-dir": "Plugin folder", "worktree": "Git worktree", "ide": "Connect to IDE",
        ],
        // code.claude.com/docs/en/sessions: "What a resumed session restores".
        // permission-mode is restored except bypassPermissions and plan,
        // handled in CLIProfile.
        restoredOnResume: ["model", "agent", "permission-mode"],
        newOnly: ["name", "worktree", "tmux"],
        essentials: ["permission-mode", "model", "effort", "add-dir", "worktree", "ide"],
        suggestions: ["model": ["fable", "opus", "sonnet", "haiku"], "effort": ["low", "medium", "high", "xhigh", "max"],
                      "fallback-model": ["opus", "sonnet", "haiku"]],
        choiceLabels: ["manual": "Ask", "acceptEdits": "Accept edits", "plan": "Plan", "auto": "Auto",
                       "dontAsk": "Don’t ask", "bypassPermissions": "Bypass"],
        choiceOrder: ["manual", "plan", "acceptEdits", "auto", "dontAsk", "bypassPermissions"],
        folderFlags: ["add-dir", "plugin-dir"]
    )

    static let codex = FlagCuration(
        hidden: common.union(["cd", "image", "last", "all", "include-non-interactive"]),
        groups: [
            "sandbox": .permissions, "ask-for-approval": .permissions, "approve-for-me": .permissions,
            "dangerously-bypass-approvals-and-sandbox": .permissions, "dangerously-bypass-hook-trust": .permissions,
            "model": .model, "oss": .model, "local-provider": .model, "profile": .model,
            "add-dir": .context, "search": .context, "config": .context, "enable": .context, "disable": .context,
            "strict-config": .context,
            "worktree": .session, "no-alt-screen": .session,
            "remote": .integrations, "remote-auth-token-env": .integrations,
        ],
        labels: [
            "sandbox": "Sandbox", "ask-for-approval": "Approval policy",
            "dangerously-bypass-approvals-and-sandbox": "Skip approvals and sandbox",
            "model": "Model", "profile": "Config profile", "add-dir": "Extra folders", "search": "Web search",
            "config": "Config override (key=value)",
        ],
        restoredOnResume: [],
        newOnly: ["worktree"],
        essentials: ["sandbox", "ask-for-approval", "model", "add-dir", "search", "dangerously-bypass-approvals-and-sandbox"],
        choiceLabels: ["read-only": "Read only", "workspace-write": "Workspace write", "danger-full-access": "Full access",
                       "on-request": "On request", "never": "Never"],
        choiceOrder: ["read-only", "workspace-write", "danger-full-access", "on-request", "never"],
        folderFlags: ["add-dir"]
    )

    static let gemini = FlagCuration(
        hidden: common.union(["prompt-interactive", "list-extensions", "experimental-acp", "acp"]),
        groups: [
            "yolo": .permissions, "approval-mode": .permissions, "sandbox": .permissions,
            "allowed-tools": .permissions, "allowed-mcp-server-names": .mcp,
            "model": .model,
            "include-directories": .context, "extensions": .mcp,
            "screen-reader": .integrations, "debug": .debug,
        ],
        labels: [
            "yolo": "Auto-accept all actions (YOLO)", "approval-mode": "Approval mode", "sandbox": "Sandbox",
            "model": "Model", "include-directories": "Extra folders", "allowed-tools": "Allowed tools",
        ],
        restoredOnResume: [],
        newOnly: [],
        essentials: ["approval-mode", "model", "include-directories", "sandbox", "yolo"],
        choiceLabels: ["default": "Ask", "auto_edit": "Auto edit", "yolo": "YOLO"],
        choiceOrder: ["default", "auto_edit", "yolo"],
        folderFlags: ["include-directories"]
    )

    /// Essentials that exist in this CLI version; falls back to model and
    /// permission flags for CLIs without curation.
    func essentialSpecs(_ specs: [FlagSpec]) -> [FlagSpec] {
        let byName = Dictionary(specs.map { ($0.name, $0) }, uniquingKeysWith: { a, _ in a })
        let listed = essentials.compactMap { byName[$0] }
        if !listed.isEmpty { return listed }
        return specs.filter { !hidden.contains($0.name) && ($0.name == "model" || $0.name.contains("permission") || $0.name.contains("approval")) }
    }

    func choiceLabel(_ value: String) -> String { choiceLabels[value] ?? value }

    /// Choices from help text (in curated order), else curated suggestions.
    func options(for spec: FlagSpec) -> [String] {
        guard !spec.choices.isEmpty else { return suggestions[spec.name] ?? [] }
        let rank = Dictionary(choiceOrder.enumerated().map { ($1, $0) }, uniquingKeysWith: { a, _ in a })
        return spec.choices.enumerated()
            .sorted { (rank[$0.element] ?? 100 + $0.offset) < (rank[$1.element] ?? 100 + $1.offset) }
            .map(\.element)
    }

    func group(of name: String) -> FlagGroup { groups[name] ?? .other }
    func label(of spec: FlagSpec) -> String { labels[spec.name] ?? "--" + spec.name }

    /// Flags shown in the editor, in group order, hidden and deprecated ones
    /// removed.
    func visible(_ specs: [FlagSpec]) -> [(FlagGroup, [FlagSpec])] {
        let shown = specs.filter { !hidden.contains($0.name) && !$0.deprecated }
        return FlagGroup.allCases.compactMap { g in
            let items = shown.filter { group(of: $0.name) == g }
            return items.isEmpty ? nil : (g, items)
        }
    }
}
