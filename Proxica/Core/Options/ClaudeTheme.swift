import Foundation

/// A Claude Code custom theme made from a terminal theme, so the colors
/// Claude draws itself suit the tab it runs in.
///
/// Claude Code paints some colors on its own instead of using the
/// terminal's: in fullscreen mode, the mouse selection (`selectionBg`) and
/// the message backgrounds. Its default dark preset puts a navy selection
/// under the dark text of a light terminal theme, which makes selected text
/// unreadable. A theme file in `~/.claude/themes/` fixes that per session:
/// `claude --settings '{"theme":"custom:<slug>"}'` selects it for one run
/// without touching the user's own Claude theme, and Claude reloads the file
/// whenever it changes. Format:
/// code.claude.com/docs/en/terminal-config#create-a-custom-theme
enum ClaudeTheme {
    /// Minimum contrast of normal text on the selection. Claude has no
    /// selection text color, so selected text keeps its own.
    static let selectionContrast = 4.5

    /// Slug (file name without `.json`) for sessions in `folder`. One file
    /// per folder, so changing the folder's appearance restyles its running
    /// sessions.
    static func slug(folder: String) -> String {
        "proxica-" + GeminiSource.projectHash(for: folder).prefix(12)
    }

    /// The `--settings` value that selects `slug` for one session.
    static func settingsJSON(slug: String) -> String {
        #"{"theme":"custom:\#(slug)"}"#
    }

    /// The theme file for `theme`; nil keeps Claude's dark preset, which
    /// suits the terminal's own default dark colors.
    static func document(for theme: TerminalTheme?, name: String) -> [String: Any] {
        guard let t = theme else { return ["name": name, "base": "dark"] }
        var overrides: [String: String] = [
            "selectionBg": selection(for: t),
            "userMessageBackground": mix(t.background, t.foreground, 0.08),
            "userMessageBackgroundHover": mix(t.background, t.foreground, 0.14),
        ]
        if isHex(t.foreground) { overrides["text"] = t.foreground }
        return ["name": name, "base": t.isDark ? "dark" : "light", "overrides": overrides.filter { isHex($0.value) }]
    }

    /// `document` as file contents, stable so rewriting an unchanged theme
    /// produces identical bytes.
    static func fileData(for theme: TerminalTheme?, name: String) -> Data {
        let data = try? JSONSerialization.data(withJSONObject: document(for: theme, name: name),
                                               options: [.prettyPrinted, .sortedKeys])
        return (data ?? Data()) + Data("\n".utf8)
    }

    /// The theme's selection color, moved toward the background until text
    /// on it reaches `selectionContrast` (or as close as the theme allows).
    static func selection(for t: TerminalTheme) -> String {
        var s = t.selection.flatMap { isHex($0) ? $0 : nil } ?? mix(t.background, t.foreground, 0.25)
        for _ in 0..<20 {
            guard let c = TerminalTheme.contrast(t.foreground, s), c < selectionContrast else { break }
            let next = mix(s, t.background, 0.15)
            if next == s { break }
            s = next
        }
        return s
    }

    /// `a` moved `amount` (0...1) of the way to `b`; `a` when either is not
    /// a hex color.
    static func mix(_ a: String, _ b: String, _ amount: Double) -> String {
        guard let x = TerminalTheme.rgb(a), let y = TerminalTheme.rgb(b) else { return a }
        func c(_ p: Double, _ q: Double) -> Int { min(max(Int(((p + (q - p) * amount) * 255).rounded()), 0), 255) }
        return String(format: "#%02x%02x%02x", c(x.0, y.0), c(x.1, y.1), c(x.2, y.2))
    }

    private static func isHex(_ s: String) -> Bool { TerminalTheme.rgb(s) != nil }
}
