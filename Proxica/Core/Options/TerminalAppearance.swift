import Foundation

/// Terminal look: font, theme, cursor, padding. Every field is optional;
/// nil means "inherit" (from the defaults, or from the terminal's own
/// built-in defaults for the defaults themselves).
///
/// Values map 1:1 to terminal config keys, written in the config file's
/// `key = value` format.
struct TerminalAppearance: Codable, Equatable {
    var fontFamily: String?
    var fontSize: Double?
    var fontThicken: Bool?
    var theme: String?
    var backgroundOpacity: Double?
    var cursorStyle: String?
    var cursorBlink: Bool?
    var paddingX: Int?
    var paddingY: Int?
    /// Extra line height in percent, e.g. 10 for "adjust-cell-height = 10%".
    var lineHeight: Int?

    static let cursorStyles = ["block", "bar", "underline", "block_hollow"]

    var isEmpty: Bool { self == TerminalAppearance() }

    /// Fields set here win over `base`.
    func over(_ base: TerminalAppearance) -> TerminalAppearance {
        TerminalAppearance(
            fontFamily: fontFamily ?? base.fontFamily,
            fontSize: fontSize ?? base.fontSize,
            fontThicken: fontThicken ?? base.fontThicken,
            theme: theme ?? base.theme,
            backgroundOpacity: backgroundOpacity ?? base.backgroundOpacity,
            cursorStyle: cursorStyle ?? base.cursorStyle,
            cursorBlink: cursorBlink ?? base.cursorBlink,
            paddingX: paddingX ?? base.paddingX,
            paddingY: paddingY ?? base.paddingY,
            lineHeight: lineHeight ?? base.lineHeight
        )
    }

    /// Config lines for the fields that are set.
    func configLines() -> [String] {
        var lines: [String] = []
        if let f = fontFamily, !f.isEmpty {
            // font-family is a list; the empty value clears inherited ones.
            lines += ["font-family = \"\"", "font-family = \(Self.quote(f))"]
        }
        if let s = fontSize { lines.append("font-size = \(Self.number(s))") }
        if let b = fontThicken { lines.append("font-thicken = \(b)") }
        if let t = theme, !t.isEmpty { lines.append("theme = \(Self.quote(t))") }
        if let o = backgroundOpacity { lines.append("background-opacity = \(Self.number(o))") }
        if let c = cursorStyle, !c.isEmpty { lines.append("cursor-style = \(c)") }
        if let b = cursorBlink { lines.append("cursor-style-blink = \(b)") }
        if let x = paddingX { lines.append("window-padding-x = \(x)") }
        if let y = paddingY { lines.append("window-padding-y = \(y)") }
        if let h = lineHeight { lines.append("adjust-cell-height = \(h)%") }
        return lines
    }

    /// Reads the keys this type knows from config text; later lines win,
    /// like the terminal's own loader.
    static func parse(_ text: String) -> TerminalAppearance {
        var a = TerminalAppearance()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            var value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
            switch key {
            case "font-family": a.fontFamily = value.isEmpty ? nil : value
            case "font-size": a.fontSize = Double(value)
            case "font-thicken": a.fontThicken = value == "true"
            case "theme": a.theme = value.isEmpty ? nil : value
            case "background-opacity": a.backgroundOpacity = Double(value)
            case "cursor-style": a.cursorStyle = value.isEmpty ? nil : value
            case "cursor-style-blink": a.cursorBlink = value == "true" ? true : (value == "false" ? false : nil)
            case "window-padding-x": a.paddingX = Int(value.split(separator: ",").first ?? "")
            case "window-padding-y": a.paddingY = Int(value.split(separator: ",").first ?? "")
            case "adjust-cell-height": a.lineHeight = Int(value.replacingOccurrences(of: "%", with: ""))
            default: break
            }
        }
        return a
    }

    private static func number(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%g", d)
    }

    private static func quote(_ s: String) -> String {
        "\"" + s.replacingOccurrences(of: "\"", with: "") + "\""
    }
}

/// The part of Proxica's config file that Proxica Settings owns. It sits at
/// the end of the file so it wins over earlier lines; everything else in the
/// file is the user's and is left untouched.
enum ConfigBlock {
    static let begin = "# >>> Proxica appearance (edited in Proxica Settings; changes here are overwritten) >>>"
    static let end = "# <<< Proxica appearance <<<"

    /// The appearance currently in effect: the whole file parsed, so a value
    /// the user set by hand outside the block still shows.
    static func effective(in text: String) -> TerminalAppearance {
        TerminalAppearance.parse(text)
    }

    /// Only what the managed block sets.
    static func managed(in text: String) -> TerminalAppearance {
        guard let r = range(in: text) else { return TerminalAppearance() }
        return TerminalAppearance.parse(String(text[r]))
    }

    /// Replaces (or appends) the managed block.
    static func write(_ appearance: TerminalAppearance, into text: String) -> String {
        var body = text
        if let r = range(in: body) {
            body.removeSubrange(r)
        }
        while body.hasSuffix("\n\n") { body.removeLast() }
        let lines = appearance.configLines()
        guard !lines.isEmpty else { return body.hasSuffix("\n") || body.isEmpty ? body : body + "\n" }
        if !body.isEmpty, !body.hasSuffix("\n") { body += "\n" }
        if !body.isEmpty { body += "\n" }
        return body + ([begin] + lines + [end]).joined(separator: "\n") + "\n"
    }

    private static func range(in text: String) -> Range<String.Index>? {
        guard let b = text.range(of: begin) else { return nil }
        guard let e = text.range(of: end, range: b.upperBound..<text.endIndex) else {
            return b.lowerBound..<text.endIndex
        }
        var upper = e.upperBound
        if upper < text.endIndex, text[upper] == "\n" { upper = text.index(after: upper) }
        return b.lowerBound..<upper
    }
}
