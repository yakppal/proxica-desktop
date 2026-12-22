import Foundation

/// An option a session is using now, as the flag that would set it.
struct ObservedOption: Hashable {
    /// Flag name without dashes ("model", "remote-control").
    var name: String
    var setting: CLIProfile.Setting
    /// What to show the user ("Fable 5.1"), when it differs from the value.
    var label: String?

    var displayValue: String { label ?? setting.value }
}

/// Reads the options a session changed while running, from the records
/// each CLI writes into its own transcript.
///
/// Only changes the user made in the session count: a value that differs
/// from what the session started with, or an explicit command such as
/// Claude Code's `/model`. Formats are undocumented and per CLI version;
/// anything that doesn't parse is ignored.
enum SessionOptionReader {
    /// How far back to look. Claude's tool-result records run to hundreds
    /// of kilobytes, and a change must still be seen on the next read.
    static let tailBytes = 2 << 20

    /// Options `session` changed since it started, latest value per flag.
    static func changes(in session: DiscoveredSession) -> [ObservedOption] {
        switch session.cli {
        case .claude, .qoder, .codebuddy: return claudeChanges(session.transcriptURL)
        case .codex: return codexChanges(session.transcriptURL)
        case .gemini, .qwen: return geminiChanges(session.transcriptURL)
        case .kimi: return []
        }
    }

    // MARK: Claude Code

    /// Claude Code records `/model` as a command echo followed by its output
    /// ("Set model to `Fable 5.1` …"), `/remote-control` as a local_command
    /// system record (confirmed by a bridge_status record), and the
    /// permission mode in effect on every typed prompt (`permissionMode` on
    /// the user record; the standalone `permission-mode` records are not
    /// updated by shift+tab, so they are ignored).
    private static let claudeNeedles = [
        // No "/" in the needles: JSON writers may escape it as "\/".
        "Set model to", "remote-control<", "\"bridge_status\"", "\"permissionMode\":", "Set effort level to",
    ].map { Data($0.utf8) }

    static func claudeChanges(_ url: URL) -> [ObservedOption] {
        var firstMode: String?
        LineReader.forEachHeadLine(of: url, maxBytes: 2 << 20) { line in
            guard LineReader.contains(line, anyOf: [claudeNeedles[3]]), let rec = LineReader.json(line) else { return true }
            firstMode = promptMode(rec)
            return firstMode == nil
        }
        return claudeChanges(tail: LineReader.tailLines(of: url, maxBytes: tailBytes, containingAny: claudeNeedles), firstMode: firstMode)
    }

    /// The permission mode a typed prompt ran under. Claude writes
    /// "default" for the mode `--permission-mode` calls "manual".
    static func promptMode(_ rec: [String: Any]) -> String? {
        guard rec["type"] as? String == "user", let mode = rec["permissionMode"] as? String else { return nil }
        return mode == "default" ? "manual" : mode
    }

    static func claudeChanges(tail: [Data], firstMode: String?) -> [ObservedOption] {
        var model: ObservedOption?
        var effort: ObservedOption?
        var remoteControl = false
        var lastMode: String?
        for line in tail {
            guard let rec = LineReader.json(line) else { continue }
            let type = rec["type"] as? String
            if let mode = promptMode(rec) { lastMode = mode }
            if type == "system" {
                if rec["subtype"] as? String == "local_command",
                   (rec["content"] as? String)?.contains("/remote-control<") == true {
                    remoteControl = true
                } else if rec["subtype"] as? String == "bridge_status" {
                    remoteControl = true
                }
                continue
            }
            if type == "user", let text = TitleText.text(fromContent: (rec["message"] as? [String: Any])?["content"]) {
                if let m = claudeModel(fromCommandOutput: text) { model = m }
                if let e = claudeEffort(fromCommandOutput: text) { effort = e }
            }
        }
        var result: [ObservedOption] = []
        if let model { result.append(model) }
        if let effort { result.append(effort) }
        if remoteControl {
            result.append(ObservedOption(name: "remote-control", setting: .init(value: "", arity: .boolean), label: "on"))
        }
        // Plan mode is toggled constantly mid-task; never offer to save it.
        if let lastMode, let firstMode, lastMode != firstMode, lastMode != "plan", firstMode != "plan" {
            result.append(ObservedOption(name: "permission-mode", setting: .init(value: lastMode, arity: .single),
                                         label: FlagCuration.claude.choiceLabel(lastMode)))
        }
        return result
    }

    /// "Set model to `Fable 5.1` and saved as your default…" → model
    /// "fable". Only the families `claude --model` accepts by alias.
    static func claudeModel(fromCommandOutput text: String) -> ObservedOption? {
        guard let range = text.range(of: "Set model to `"),
              let end = text[range.upperBound...].firstIndex(of: "`")
        else { return nil }
        let shown = String(text[range.upperBound..<end])
        let family = shown.split(separator: " ").first.map { $0.lowercased() } ?? ""
        guard ["fable", "opus", "sonnet", "haiku"].contains(family) else { return nil }
        return ObservedOption(name: "model", setting: .init(value: family, arity: .single), label: shown)
    }

    /// "Set effort level to max (this session only): …" → effort "max".
    static func claudeEffort(fromCommandOutput text: String) -> ObservedOption? {
        guard let range = text.range(of: "Set effort level to ") else { return nil }
        let level = text[range.upperBound...].prefix { $0.isLetter }.lowercased()
        guard effortLevels.contains(level) else { return nil }
        return ObservedOption(name: "effort", setting: .init(value: level, arity: .single), label: nil)
    }

    static let effortLevels = ["low", "medium", "high", "xhigh", "max"]

    /// The effort level the session is running at now: Claude Code stamps
    /// every reply with it, Codex every turn.
    static func currentEffort(in session: DiscoveredSession) -> String? {
        switch session.cli {
        case .claude, .qoder, .codebuddy:
            for line in LineReader.tailLines(of: session.transcriptURL, maxBytes: tailBytes, containingAny: [Data("\"effort\":\"".utf8)]).reversed() {
                guard let rec = LineReader.json(line), rec["type"] as? String == "assistant",
                      let effort = rec["effort"] as? String, !effort.isEmpty
                else { continue }
                return effort
            }
            return nil
        case .codex:
            for line in LineReader.tailLines(of: session.transcriptURL, maxBytes: tailBytes, containingAny: [codexNeedle]).reversed() {
                guard let rec = LineReader.json(line), rec["type"] as? String == "turn_context",
                      let effort = (rec["payload"] as? [String: Any])?["effort"] as? String, !effort.isEmpty
                else { continue }
                return effort
            }
            return nil
        default:
            return nil
        }
    }

    // MARK: Codex

    /// Codex writes a `turn_context` record per turn with the model,
    /// approval policy and sandbox in effect. A change is a value that
    /// differs from the first turn's.
    private static let codexNeedle = Data("\"turn_context\"".utf8)

    static func codexChanges(_ url: URL) -> [ObservedOption] {
        var first: [String: String]?
        LineReader.forEachHeadLine(of: url, maxBytes: 1 << 20) { line in
            guard LineReader.contains(line, anyOf: [codexNeedle]), let rec = LineReader.json(line),
                  rec["type"] as? String == "turn_context"
            else { return true }
            first = codexValues(rec)
            return false
        }
        guard let first,
              let lastLine = LineReader.tailLines(of: url, maxBytes: tailBytes, containingAny: [codexNeedle]).last(where: {
                  LineReader.json($0)?["type"] as? String == "turn_context"
              }),
              let last = LineReader.json(lastLine)
        else { return [] }
        return codexChanges(first: first, last: codexValues(last))
    }

    static func codexValues(_ rec: [String: Any]) -> [String: String] {
        let p = rec["payload"] as? [String: Any] ?? [:]
        var v: [String: String] = [:]
        if let m = p["model"] as? String { v["model"] = m }
        if let a = p["approval_policy"] as? String { v["ask-for-approval"] = a }
        if let s = (p["sandbox_policy"] as? [String: Any])?["type"] as? String { v["sandbox"] = s }
        return v
    }

    static func codexChanges(first: [String: String], last: [String: String]) -> [ObservedOption] {
        last.compactMap { name, value in
            guard let before = first[name], before != value else { return nil }
            return ObservedOption(name: name, setting: .init(value: value, arity: .single),
                                  label: FlagCuration.codex.choiceLabel(value))
        }
        .sorted { $0.name < $1.name }
    }

    // MARK: Gemini CLI

    /// Gemini CLI (0.61 jsonl layout) stamps each reply with its model; a
    /// change is a reply model that differs from the first reply's.
    private static let geminiNeedle = Data("\"type\":\"gemini\"".utf8)

    static func geminiChanges(_ url: URL) -> [ObservedOption] {
        guard url.pathExtension == "jsonl" else { return [] }
        var first: String?
        LineReader.forEachHeadLine(of: url, maxBytes: 1 << 20) { line in
            guard LineReader.contains(line, anyOf: [geminiNeedle]), let rec = LineReader.json(line),
                  rec["type"] as? String == "gemini"
            else { return true }
            first = rec["model"] as? String
            return first == nil
        }
        guard let first,
              let lastLine = LineReader.tailLines(of: url, maxBytes: tailBytes, containingAny: [geminiNeedle]).last(where: {
                  LineReader.json($0)?["type"] as? String == "gemini"
              }),
              let last = LineReader.json(lastLine)?["model"] as? String,
              last != first
        else { return [] }
        return [ObservedOption(name: "model", setting: .init(value: last, arity: .single), label: nil)]
    }
}

/// A change worth asking about: the session uses `option`, the folder's
/// saved options say otherwise.
struct OptionPrompt: Identifiable, Hashable {
    var sessionKey: String
    var cli: CLIKind
    var folder: String
    var option: ObservedOption
    /// The folder's saved value, shown as what new chats still use.
    var savedLabel: String?

    /// Stable per session, flag and value, so a dismissed prompt stays
    /// dismissed until the value changes again.
    var id: String { sessionKey + "|" + option.name + "=" + option.setting.value }

    /// Changes in `session` that its folder's options don't match.
    static func prompts(for session: DiscoveredSession, changes: [ObservedOption], profile: CLIProfile) -> [OptionPrompt] {
        guard let folder = session.cwd else { return [] }
        return changes.compactMap { option in
            let saved = profile.settings[option.name]
            if let saved, saved.value == option.setting.value { return nil }
            let curation = FlagCuration.for(session.cli)
            return OptionPrompt(sessionKey: session.id, cli: session.cli, folder: folder, option: option,
                                savedLabel: saved.map { $0.arity == .boolean ? "on" : curation.choiceLabel($0.value) })
        }
    }
}
