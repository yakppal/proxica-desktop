import Foundation

/// A terminal color theme in the terminal's theme-file format:
/// `background = #1e1e2e`, `palette = 2=#a6e3a1`, and so on. Keys Proxica
/// does not edit (cursor-text, selection-foreground, ...) are kept, so a
/// duplicated theme stays complete.
struct TerminalTheme: Equatable {
    /// Display name of a theme made in Proxica. Stored in a comment header,
    /// so renaming never changes the file path settings refer to.
    var name: String?
    var background = "#1e1e1e"
    var foreground = "#d4d4d4"
    var cursor: String?
    var selection: String?
    /// The 16 ANSI colors: 0-7 normal, 8-15 bright.
    var palette: [String] = TerminalTheme.xtermPalette
    var extras: [Extra] = []

    struct Extra: Equatable {
        var key: String
        var value: String
    }

    static let nameHeader = "# Proxica theme: "

    static let xtermPalette = [
        "#000000", "#cd0000", "#00cd00", "#cdcd00", "#0000ee", "#cd00cd", "#00cdcd", "#e5e5e5",
        "#7f7f7f", "#ff0000", "#00ff00", "#ffff00", "#5c5cff", "#ff00ff", "#00ffff", "#ffffff",
    ]

    static let paletteNames = ["Black", "Red", "Green", "Yellow", "Blue", "Magenta", "Cyan", "White"]

    static func parse(_ text: String) -> TerminalTheme {
        var t = TerminalTheme()
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            if line.hasPrefix(nameHeader) {
                let name = line.dropFirst(nameHeader.count).trimmingCharacters(in: .whitespaces)
                t.name = name.isEmpty ? nil : name
                continue
            }
            guard !line.hasPrefix("#"), let eq = line.firstIndex(of: "=") else { continue }
            let key = line[..<eq].trimmingCharacters(in: .whitespaces)
            let value = line[line.index(after: eq)...].trimmingCharacters(in: .whitespaces)
            switch key {
            case "background": t.background = normalized(value)
            case "foreground": t.foreground = normalized(value)
            case "cursor-color": t.cursor = normalized(value)
            case "selection-background": t.selection = normalized(value)
            case "palette":
                let parts = value.split(separator: "=", maxSplits: 1).map { $0.trimmingCharacters(in: .whitespaces) }
                if parts.count == 2, let i = Int(parts[0]), (0..<16).contains(i) { t.palette[i] = normalized(parts[1]) }
            default:
                t.extras.append(Extra(key: key, value: value))
            }
        }
        return t
    }

    /// Theme-file text; `parse(text())` gives back the same theme.
    func text() -> String {
        var lines: [String] = []
        if let name { lines.append(Self.nameHeader + name) }
        lines += palette.enumerated().map { "palette = \($0.offset)=\($0.element)" }
        lines.append("background = \(background)")
        lines.append("foreground = \(foreground)")
        if let cursor { lines.append("cursor-color = \(cursor)") }
        if let selection { lines.append("selection-background = \(selection)") }
        lines += extras.map { "\($0.key) = \($0.value)" }
        return lines.joined(separator: "\n") + "\n"
    }

    /// Value of a key Proxica keeps but does not edit, e.g. "cursor-text".
    func extra(_ key: String) -> String? { extras.last { $0.key == key }?.value }

    /// True for themes with a dark background.
    var isDark: Bool { (Self.luminance(background) ?? 0) < 0.2 }

    /// WCAG contrast ratio of text on the background, 1...21.
    var textContrast: Double? { Self.contrast(foreground, background) }

    static func contrast(_ a: String, _ b: String) -> Double? {
        guard let la = luminance(a), let lb = luminance(b) else { return nil }
        return (max(la, lb) + 0.05) / (min(la, lb) + 0.05)
    }

    /// WCAG relative luminance of a `#rrggbb` color.
    static func luminance(_ hex: String) -> Double? {
        guard let (r, g, b) = rgb(hex) else { return nil }
        func linear(_ c: Double) -> Double { c <= 0.03928 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4) }
        return 0.2126 * linear(r) + 0.7152 * linear(g) + 0.0722 * linear(b)
    }

    /// Components 0...1 of `#rrggbb` (the leading # is optional).
    static func rgb(_ hex: String) -> (Double, Double, Double)? {
        var s = hex.trimmingCharacters(in: .whitespaces)
        if s.hasPrefix("#") { s.removeFirst() }
        guard s.count == 6, let v = UInt32(s, radix: 16) else { return nil }
        return (Double((v >> 16) & 0xff) / 255, Double((v >> 8) & 0xff) / 255, Double(v & 0xff) / 255)
    }

    /// `#rrggbb` in lowercase when the value is a hex color; anything else
    /// (a named color) is kept as written.
    static func normalized(_ value: String) -> String {
        let s = value.trimmingCharacters(in: .whitespaces)
        let bare = s.hasPrefix("#") ? String(s.dropFirst()) : s
        guard bare.count == 6, UInt32(bare, radix: 16) != nil else { return s }
        return "#" + bare.lowercased()
    }

    /// A file name for a theme called `name`: path separators and the
    /// light/dark separator `:` are not allowed in theme values.
    static func fileName(for name: String) -> String {
        var s = name.trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "/", with: "-")
            .replacingOccurrences(of: ":", with: "-")
        while s.hasPrefix(".") { s.removeFirst() }
        return s.isEmpty ? "Theme" : s
    }
}
