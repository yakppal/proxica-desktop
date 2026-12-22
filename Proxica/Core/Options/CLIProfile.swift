import Foundation

/// Saved options for one CLI in one folder (or the CLI's "All folders"
/// default). Every session under that folder starts and resumes with them.
struct CLIProfile: Codable, Equatable {
    struct Setting: Codable, Hashable {
        /// Empty for a boolean flag that is on. For multi-value flags,
        /// values are separated by newlines or commas.
        var value: String
        var arity: FlagSpec.Arity
    }

    var cli: CLIKind
    /// Flag name (without dashes) -> setting. Absent means "not passed".
    var settings: [String: Setting] = [:]
    /// Flags passed on resume even though the CLI restores them itself.
    var alwaysApply: Set<String> = []
    /// Appended verbatim, as typed in a shell.
    var extraArguments = ""
    /// Terminal look for sessions of this folder; nil fields inherit the
    /// Proxica-wide appearance.
    var appearance: TerminalAppearance?

    init(cli: CLIKind) {
        self.cli = cli
    }

    enum Launch { case new, resume }

    var isEmpty: Bool {
        settings.isEmpty && extraArguments.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    /// Arguments for starting or resuming, each value shell-quoted.
    func arguments(for launch: Launch) -> [String] {
        let curation = FlagCuration.for(cli)
        var args: [String] = []
        for name in settings.keys.sorted() {
            guard let setting = settings[name] else { continue }
            if launch == .resume {
                if curation.newOnly.contains(name) { continue }
                if !passOnResume(name, setting) { continue }
            }
            args += render(name, setting)
        }
        let extra = extraArguments.trimmingCharacters(in: .whitespacesAndNewlines)
        if !extra.isEmpty { args.append(extra) }
        return args
    }

    /// Claude restores the model, agent, and permission modes other than
    /// bypassPermissions and plan (code.claude.com/docs/en/sessions). Passing
    /// them again would undo a /model or mode change made mid-session.
    private func passOnResume(_ name: String, _ setting: Setting) -> Bool {
        if alwaysApply.contains(name) { return true }
        guard FlagCuration.for(cli).restoredOnResume.contains(name) else { return true }
        if name == "permission-mode" {
            return ["bypassPermissions", "plan"].contains(setting.value)
        }
        return false
    }

    private func render(_ name: String, _ s: Setting) -> [String] {
        let flag = "--" + name
        switch s.arity {
        case .boolean:
            return [flag]
        case .single:
            let v = s.value.trimmingCharacters(in: .whitespacesAndNewlines)
            return v.isEmpty ? [] : [flag, ShellQuote.quote(v)]
        case .multiple:
            let values = Self.split(s.value)
            return values.isEmpty ? [] : [flag] + values.map(ShellQuote.quote)
        case .repeated:
            return Self.split(s.value).flatMap { [flag, ShellQuote.quote($0)] }
        }
    }

    static func split(_ value: String) -> [String] {
        value.components(separatedBy: CharacterSet(charactersIn: ",\n"))
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
    }

    /// Whether the options let the CLI act without asking.
    var isPermissive: Bool {
        for (name, s) in settings {
            if name.contains("dangerously") || name == "yolo" || name == "approve-for-me" { return true }
            switch (name, s.value) {
            case ("permission-mode", "bypassPermissions"), ("permission-mode", "dontAsk"),
                 ("sandbox", "danger-full-access"), ("ask-for-approval", "never"), ("approval-mode", "yolo"):
                return true
            default: break
            }
        }
        let extra = extraArguments.lowercased()
        return extra.contains("--dangerously") || extra.contains("--yolo")
            || extra.split(separator: " ").contains("-y")
    }
}
