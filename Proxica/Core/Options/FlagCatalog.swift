import Foundation

/// One command-line flag, as described by a CLI's `--help`.
struct FlagSpec: Codable, Hashable, Identifiable {
    enum Arity: String, Codable {
        /// `--flag`
        case boolean
        /// `--flag <value>`
        case single
        /// `--flag <a> <b>` (commander `<x...>`, yargs `[array]`)
        case multiple
        /// `--flag a --flag b` (clap "repeatable")
        case repeated
    }

    var id: String { name }
    /// Canonical long name without dashes, e.g. "add-dir".
    var name: String
    /// Every spelling, e.g. ["-m", "--model"].
    var spellings: [String]
    var arity: Arity
    /// Placeholder shown by the CLI, e.g. "directories..." or "MODEL".
    var valueName: String?
    /// Allowed values when the CLI lists them.
    var choices: [String]
    var help: String
    var deprecated: Bool
    /// `--flag [value]`: the value may be omitted.
    var optionalValue: Bool = false
}

/// Parses `--help` output of commander.js (Claude Code, Qwen, Kimi...),
/// clap (Codex), and yargs (Gemini CLI) into flag specs.
enum FlagCatalog {
    static func parse(_ help: String) -> [FlagSpec] {
        let lines = help.replacingOccurrences(of: "\r", with: "").components(separatedBy: "\n")
        guard let start = lines.firstIndex(where: { isSectionHeader($0) && isOptionsHeader($0) }) else { return [] }

        var specs: [FlagSpec] = []
        var head: String?
        var body: [String] = []
        func flush() {
            if let h = head, let spec = makeSpec(head: h, body: body) { specs.append(spec) }
            head = nil
            body = []
        }

        for line in lines[(start + 1)...] {
            if isSectionHeader(line) { break }
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            let indent = line.prefix { $0 == " " }.count
            if trimmed.hasPrefix("-"), indent <= 8, trimmed.count > 1, trimmed.dropFirst().first != " " {
                flush()
                head = trimmed
            } else if head != nil {
                body.append(trimmed)
            }
        }
        flush()

        // Keep the first spec per name (some CLIs list aliases twice).
        var seen = Set<String>()
        return specs.filter { seen.insert($0.name).inserted }
    }

    // MARK: Pieces

    private static func isSectionHeader(_ line: String) -> Bool {
        guard let first = line.first, first != " ", first != "\t" else { return false }
        return line.trimmingCharacters(in: .whitespaces).hasSuffix(":")
    }

    private static func isOptionsHeader(_ line: String) -> Bool {
        let t = line.trimmingCharacters(in: .whitespaces).lowercased()
        return t == "options:" || t == "flags:" || t == "global options:"
    }

    /// Splits "-c, --config <key=value>  Override ..." into the flag part and
    /// the inline description (separated by two or more spaces).
    private static func splitHead(_ line: String) -> (String, String) {
        if let r = line.range(of: #"\s{2,}"#, options: .regularExpression) {
            return (String(line[..<r.lowerBound]), String(line[r.upperBound...]))
        }
        return (line, "")
    }

    private static func makeSpec(head line: String, body: [String]) -> FlagSpec? {
        let (flagPart, inline) = splitHead(line)

        // Names and the value placeholder.
        var spellings: [String] = []
        var placeholder: String?
        var optionalValue = false
        let scanner = flagPart.replacingOccurrences(of: ",", with: " ").split(separator: " ").map(String.init)
        for token in scanner {
            if token.hasPrefix("-"), placeholder == nil {
                // "--flag=<v>" style.
                if let eq = token.firstIndex(of: "=") {
                    spellings.append(String(token[..<eq]))
                    placeholder = String(token[token.index(after: eq)...])
                } else {
                    spellings.append(token)
                }
            } else if placeholder == nil {
                placeholder = token
            } else {
                placeholder! += " " + token
            }
        }
        let longs = spellings.filter { $0.hasPrefix("--") }
        guard !longs.isEmpty else { return nil }

        var valueName: String?
        if var p = placeholder {
            if p.hasPrefix("[") { optionalValue = true }
            p = p.trimmingCharacters(in: CharacterSet(charactersIn: "<>[]"))
            valueName = p.isEmpty ? nil : p
        }

        var help = ([inline] + body).joined(separator: " ")
        help = help.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        // yargs type tags.
        let yargsType = firstMatch(#"\[(boolean|string|array|number|count)\]"#, in: help)
        let deprecated = help.contains("[deprecated") || help.lowercased().hasPrefix("deprecated")

        var choices: [String] = []
        if let list = firstMatch(#"\(choices:\s*([^)]*)\)"#, in: help) ?? firstMatch(#"\[choices:\s*([^\]]*)\]"#, in: help) {
            choices = quotedValues(list)
        } else if let list = firstMatch(#"\[possible values:\s*([^\]]*)\]"#, in: help) {
            choices = list.split(separator: ",").map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
        } else if help.contains("Possible values:") {
            // clap long help: "Possible values: - on-request: ... - never: ..."
            let after = help.components(separatedBy: "Possible values:").last ?? ""
            let regex = try! NSRegularExpression(pattern: #"(?:^|\s)-\s+([A-Za-z0-9_\-]+):"#)
            let ns = after as NSString
            choices = regex.matches(in: after, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
        }

        let arity: FlagSpec.Arity
        if let t = yargsType {
            arity = t == "boolean" || t == "count" ? .boolean : (t == "array" ? .multiple : .single)
        } else if valueName == nil {
            arity = .boolean
        } else if valueName!.hasSuffix("...") {
            arity = .multiple
        } else if help.lowercased().contains("repeatable") {
            arity = .repeated
        } else {
            arity = .single
        }

        // Clean display help: drop yargs/clap annotations.
        let cleaned = help
            .replacingOccurrences(of: #"\s*\[(boolean|string|array|number|count)\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[default:[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[(choices|possible values):[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\(choices:[^)]*\)"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*\[deprecated[^\]]*\]"#, with: "", options: .regularExpression)
            .replacingOccurrences(of: #"\s*Possible values:.*$"#, with: "", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)

        return FlagSpec(
            name: canonicalName(longs),
            spellings: spellings,
            arity: arity,
            valueName: valueName,
            choices: choices,
            help: cleaned,
            deprecated: deprecated,
            optionalValue: optionalValue && arity == .single
        )
    }

    /// Prefers the kebab-case spelling ("--allowed-tools" over
    /// "--allowedTools") and the longer one ("--background" over "--bg").
    private static func canonicalName(_ longs: [String]) -> String {
        let names = longs.map { String($0.dropFirst(2)) }
        let kebab = names.filter { $0 == $0.lowercased() }
        let pool = kebab.isEmpty ? names : kebab
        return pool.max { $0.count < $1.count } ?? names[0]
    }

    private static func firstMatch(_ pattern: String, in text: String) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: 1), in: text)
        else { return nil }
        return String(text[r])
    }

    /// `"a", "b", default: "c"` -> ["a", "b"]
    private static func quotedValues(_ list: String) -> [String] {
        let head = list.components(separatedBy: "default:").first ?? list
        let regex = try! NSRegularExpression(pattern: #""([^"]*)""#)
        let ns = head as NSString
        return regex.matches(in: head, range: NSRange(location: 0, length: ns.length)).map { ns.substring(with: $0.range(at: 1)) }
    }
}
