import AppKit
import SwiftUI

/// Font families the terminal can use, found the way the terminal engine
/// finds them: every installed face CoreText marks monospaced (the same
/// query as `ghostty +list-fonts`), grouped by family name, which is what
/// `font-family` matches. Symbol-only fonts are left out because they
/// cannot be the primary font.
enum FontCatalog {
    /// Used when no font is set: the terminal engine's embedded font.
    static let builtInFamily = "JetBrains Mono"

    private static let preferred = [
        "JetBrains Mono", "JetBrainsMono Nerd Font Mono", "SF Mono", "Menlo", "Fira Code", "Cascadia Code",
        "Cascadia Mono", "Hack", "Iosevka", "IBM Plex Mono", "D2Coding", "Source Code Pro", "Monaco",
    ]

    /// Well-known coding fonts, shown as buttons when installed.
    static var popular: [String] {
        let installed = Set(monospacedFamilies)
        return Array(preferred.filter(installed.contains).prefix(4))
    }

    static var monospacedFamilies: [String] {
        if let cached { return cached }
        startObserving()
        let families = discover()
        cached = families
        return families
    }

    private static var cached: [String]?
    private static var observer: NSObjectProtocol?

    /// Fonts installed or removed while Proxica runs show up next time.
    private static func startObserving() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(
            forName: NSFont.fontSetChangedNotification, object: nil, queue: .main
        ) { _ in cached = nil }
    }

    /// SF Mono ships inside Terminal.app, which loads it for itself only.
    /// Loading those files for this process too lets the picker list it and
    /// the terminal render it. Apple's license rules out bundling a copy,
    /// so nothing is copied; without Terminal.app this does nothing.
    /// Called before the terminal engine starts
    /// (patches/0002-proxica-config-file.patch).
    static func registerTerminalAppFonts() {
        let folder = URL(fileURLWithPath: "/System/Applications/Utilities/Terminal.app/Contents/Resources/Fonts", isDirectory: true)
        guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil) else { return }
        for file in files where ["otf", "ttf"].contains(file.pathExtension.lowercased()) {
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(file as CFURL, .process, &error) {
                let reason = error.map { String(describing: $0.takeRetainedValue()) } ?? "unknown"
                ProxicaBootstrap.logger.error("loading \(file.lastPathComponent, privacy: .public) failed: \(reason, privacy: .public)")
            }
        }
    }

    private static func discover() -> [String] {
        let traits = [kCTFontSymbolicTrait: CTFontSymbolicTraits.traitMonoSpace.rawValue] as CFDictionary
        let query = CTFontDescriptorCreateWithAttributes([kCTFontTraitsAttribute: traits] as CFDictionary)
        let collection = CTFontCollectionCreateWithFontDescriptors([query] as CFArray, nil)
        let faces = (CTFontCollectionCreateMatchingFontDescriptors(collection) as? [CTFontDescriptor]) ?? []

        var families = Set<String>()
        for face in faces {
            guard let family = CTFontDescriptorCopyAttribute(face, kCTFontFamilyNameAttribute) as? String,
                  !family.hasPrefix("."), !families.contains(family),
                  coversBasicLatin(face)
            else { continue }
            families.insert(family)
        }
        return families.sorted { $0.localizedCaseInsensitiveCompare($1) == .orderedAscending }
    }

    /// Printable ASCII, minus the space some fonts leave out.
    private static let basicLatin = CharacterSet(charactersIn: Unicode.Scalar(0x21)!...Unicode.Scalar(0x7E)!)

    private static func coversBasicLatin(_ face: CTFontDescriptor) -> Bool {
        guard let set = CTFontDescriptorCopyAttribute(face, kCTFontCharacterSetAttribute) as? CharacterSet else { return false }
        return basicLatin.isSubset(of: set)
    }
}

/// Themes the terminal can use: the ones bundled with the terminal engine,
/// the user's own Ghostty themes, and themes made in Proxica. A bundled or
/// Ghostty theme is set by name; a Proxica theme by its absolute path
/// (the terminal accepts both), so it never shadows a bundled name.
enum ThemeCatalog {
    struct Entry: Hashable {
        /// What goes in the `theme` setting.
        let value: String
        let name: String
        let isCustom: Bool
    }

    /// Where themes made in Proxica live.
    static var customDirectory: URL {
        ProxicaConfigFile.directory.appendingPathComponent("themes", isDirectory: true)
    }

    private static var namedDirectories: [URL] {
        var dirs: [URL] = []
        if let res = Bundle.main.resourceURL { dirs.append(res.appendingPathComponent("ghostty/themes")) }
        dirs.append(FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".config/ghostty/themes"))
        return dirs
    }

    private static var cachedEntries: [Entry]?
    private static var cache: [String: TerminalTheme] = [:]

    /// Every theme, sorted by name.
    static var entries: [Entry] {
        if let cachedEntries { return cachedEntries }
        let fm = FileManager.default
        var names = Set<String>()
        for dir in namedDirectories {
            let items = (try? fm.contentsOfDirectory(atPath: dir.path)) ?? []
            names.formUnion(items.filter { !$0.hasPrefix(".") })
        }
        var all = names.map { Entry(value: $0, name: $0, isCustom: false) }
        let custom = (try? fm.contentsOfDirectory(atPath: customDirectory.path)) ?? []
        for file in custom where !file.hasPrefix(".") {
            let path = customDirectory.appendingPathComponent(file).path
            all.append(Entry(value: path, name: theme(path)?.name ?? file, isCustom: true))
        }
        all.sort { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
        cachedEntries = all
        return all
    }

    static func isCustom(_ value: String?) -> Bool {
        guard let value else { return false }
        return value.hasPrefix(customDirectory.path + "/")
    }

    /// The name to show for a `theme` setting.
    static func displayName(_ value: String?) -> String? {
        guard let value else { return nil }
        if isCustom(value) { return theme(value)?.name ?? (value as NSString).lastPathComponent }
        return value
    }

    /// The theme a `theme` setting refers to. Light/dark pairs
    /// ("light:X,dark:Y") have no single look and return nil.
    static func theme(_ value: String?) -> TerminalTheme? {
        guard let value, !value.contains(":") || value.hasPrefix("/") else { return nil }
        if let hit = cache[value] { return hit }
        let file = value.hasPrefix("/")
            ? URL(fileURLWithPath: value)
            : namedDirectories.map { $0.appendingPathComponent(value) }.first { FileManager.default.fileExists(atPath: $0.path) }
        guard let file, let text = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        let t = TerminalTheme.parse(text)
        cache[value] = t
        return t
    }

    /// Writes a Proxica theme and returns its `theme` value. Saving over
    /// `existing` keeps its file, so settings that use it follow the edit.
    static func save(_ theme: TerminalTheme, over existing: String?) throws -> String {
        let fm = FileManager.default
        try fm.createDirectory(at: customDirectory, withIntermediateDirectories: true)
        let url: URL
        if let existing, isCustom(existing) {
            url = URL(fileURLWithPath: existing)
        } else {
            let base = TerminalTheme.fileName(for: theme.name ?? "Theme")
            var candidate = customDirectory.appendingPathComponent(base)
            var n = 2
            while fm.fileExists(atPath: candidate.path) {
                candidate = customDirectory.appendingPathComponent("\(base) \(n)")
                n += 1
            }
            url = candidate
        }
        try theme.text().write(to: url, atomically: true, encoding: .utf8)
        invalidate()
        return url.path
    }

    static func delete(_ value: String) throws {
        guard isCustom(value) else { return }
        try FileManager.default.removeItem(atPath: value)
        invalidate()
    }

    static func invalidate() {
        cachedEntries = nil
        cache = [:]
    }

    struct Colors {
        var background = Color(nsColor: .textBackgroundColor)
        var foreground = Color(nsColor: .textColor)
        var green: Color?
        var blue: Color?
        var dim: Color?
        var red: Color?
        var yellow: Color?

        var swatches: [Color] { [red, green, yellow, blue].compactMap { $0 } }
    }

    /// Background, foreground, and a few palette colors of a theme.
    static func colors(_ value: String?) -> Colors {
        guard let t = theme(value) else { return Colors() }
        return colors(of: t)
    }

    static func colors(of t: TerminalTheme) -> Colors {
        var c = Colors()
        c.background = color(t.background) ?? c.background
        c.foreground = color(t.foreground) ?? c.foreground
        c.red = color(t.palette[1])
        c.green = color(t.palette[2])
        c.yellow = color(t.palette[3])
        c.blue = color(t.palette[4])
        c.dim = color(t.palette[8])
        return c
    }

    static func color(_ hex: String?) -> Color? {
        guard let hex, let (r, g, b) = TerminalTheme.rgb(hex) else { return nil }
        return Color(red: r, green: g, blue: b)
    }

    /// `#rrggbb` for a color picked in the UI.
    static func hex(_ color: Color) -> String {
        let c = NSColor(color).usingColorSpace(.sRGB) ?? .black
        let v = [c.redComponent, c.greenComponent, c.blueComponent].map { min(max(Int(($0 * 255).rounded()), 0), 255) }
        return String(format: "#%02x%02x%02x", v[0], v[1], v[2])
    }
}
