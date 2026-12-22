import Foundation

/// Shell commands that start or resume each CLI with a folder's options.
enum SessionCommand {
    /// Resume command, passing the profile's options that the CLI does not
    /// restore by itself.
    static func resume(_ s: DiscoveredSession, profile: CLIProfile?) -> String {
        let flags = (profile?.cli == s.cli ? profile?.arguments(for: .resume) : nil) ?? []
        guard !flags.isEmpty else { return resume(s) }
        let joined = flags.joined(separator: " ")
        // `codex resume [OPTIONS] [SESSION_ID]`: options go before the id.
        if s.cli == .codex { return "codex resume \(joined) \(shellQuote(s.cliSessionId))" }
        return resume(s) + " " + joined
    }

    static func resume(_ s: DiscoveredSession) -> String {
        let id = shellQuote(s.cliSessionId)
        switch s.cli {
        case .claude: return "claude --resume \(id)"
        case .codex: return "codex resume \(id)"
        case .gemini: return "gemini --resume \(id)"
        case .qwen: return "qwen --resume \(id)"
        case .kimi: return "kimi -S \(id)"
        case .qoder: return "qoder -r \(id)"
        case .codebuddy: return "codebuddy --resume \(id)"
        }
    }

    /// Command for a new session and, when it can be known up front, the
    /// session key it will have. Claude Code and Qoder accept a chosen id;
    /// the others assign theirs and are matched by tty once running.
    /// CLIs that accept `--session-id` for a new chat, so Proxica knows the
    /// session's id before the CLI writes anything.
    static func takesSessionId(_ cli: CLIKind) -> Bool {
        cli == .claude || cli == .qoder || cli == .codebuddy
    }

    /// CLIs whose `-n, --name` sets the session's display name.
    static func takesName(_ cli: CLIKind) -> Bool {
        cli == .claude || cli == .qoder
    }

    /// `sessionId`: reuse an id (reopening a chat that never got a
    /// transcript); a new one is made when nil. `folder`: names the session
    /// after the folder's last component when the options set no name.
    static func new(_ cli: CLIKind, profile: CLIProfile?, sessionId: String? = nil,
                    folder: String? = nil) -> (String, String?) {
        var parts = [cli.binary]
        var key: String?
        if takesSessionId(cli) {
            let id = sessionId ?? UUID().uuidString.lowercased()
            parts += ["--session-id", id]
            key = DiscoveredSession.key(cli: cli, cliSessionId: id)
        }
        let options = profile?.cli == cli ? profile : nil
        if let options { parts += options.arguments(for: .new) }
        if takesName(cli), let name = folderName(folder), !setsName(options) {
            parts += ["--name", shellQuote(name)]
        }
        return (parts.joined(separator: " "), key)
    }

    private static func folderName(_ folder: String?) -> String? {
        guard let folder else { return nil }
        let name = URL(fileURLWithPath: folder).lastPathComponent
        return name.isEmpty || name == "/" ? nil : name
    }

    /// Whether the options already name the session, as a setting or in the
    /// extra arguments.
    private static func setsName(_ profile: CLIProfile?) -> Bool {
        guard let profile else { return false }
        if let s = profile.settings["name"], !s.value.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return true
        }
        return profile.extraArguments.split(whereSeparator: \.isWhitespace).contains {
            $0 == "-n" || $0 == "--name" || $0.hasPrefix("--name=")
        }
    }

    static func shellQuote(_ s: String) -> String { ShellQuote.quote(s) }
}

enum ShellQuote {
    /// Quotes a value for a POSIX shell unless it is plainly safe.
    static func quote(_ s: String) -> String {
        let safe = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "-_.:/@%+=,~"))
        if !s.isEmpty, s.unicodeScalars.allSatisfy(safe.contains), !s.hasPrefix("~") { return s }
        return "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }
}
