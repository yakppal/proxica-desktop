import Foundation

/// Keeps a Claude Code theme file per folder in step with the folder's
/// terminal theme (see ClaudeTheme), and gives Claude sessions the flag
/// that selects it.
@MainActor
enum ClaudeThemeSync {
    /// The `--settings` argument for a Claude session in `folder`, after
    /// writing its theme file; nil when the session keeps the user's own
    /// Claude theme: another CLI, no terminal theme set anywhere, a
    /// light/dark theme pair, or a folder that passes its own `--settings`.
    static func argument(cli: CLIKind, folder: String, profile: CLIProfile) -> String? {
        guard cli == .claude, !passesOwnSettings(profile) else { return nil }
        guard let value = themeValue(profile), let theme = ThemeCatalog.theme(value) else { return nil }
        let slug = ClaudeTheme.slug(folder: folder)
        guard write(slug: slug, theme: theme, name: name(value, folder)) else { return nil }
        return "--settings " + ShellQuote.quote(ClaudeTheme.settingsJSON(slug: slug))
    }

    /// Rewrites the folder's theme file if a session was started with one,
    /// so running Claude sessions follow an appearance change.
    static func refresh(cli: CLIKind, folder: String, profile: CLIProfile) {
        guard cli == .claude else { return }
        let slug = ClaudeTheme.slug(folder: folder)
        guard FileManager.default.fileExists(atPath: url(slug).path) else { return }
        let value = themeValue(profile)
        _ = write(slug: slug, theme: value.flatMap(ThemeCatalog.theme), name: name(value, folder))
    }

    /// The folder's theme, else the one set in Proxica Settings.
    private static func themeValue(_ profile: CLIProfile) -> String? {
        let value = profile.appearance?.theme ?? ProxicaConfigFile.effectiveAppearance().theme
        return value?.isEmpty == false ? value : nil
    }

    private static func passesOwnSettings(_ profile: CLIProfile) -> Bool {
        profile.settings["settings"] != nil || profile.extraArguments.contains("--settings")
    }

    private static func name(_ value: String?, _ folder: String) -> String {
        let theme = ThemeCatalog.displayName(value) ?? "Default"
        return "Proxica · \(theme) · \(FolderName.short(folder))"
    }

    private static func url(_ slug: String) -> URL {
        SessionEnvironment.current.claudeThemes.appendingPathComponent(slug + ".json")
    }

    /// Writes only when the contents change, so Claude does not reload for
    /// nothing. Returns false when the file could not be written.
    private static func write(slug: String, theme: TerminalTheme?, name: String) -> Bool {
        let file = url(slug)
        let data = ClaudeTheme.fileData(for: theme, name: name)
        if (try? Data(contentsOf: file)) == data { return true }
        do {
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try data.write(to: file, options: .atomic)
            return true
        } catch {
            ProxicaBootstrap.logger.error("writing Claude theme failed: \(String(describing: error), privacy: .public)")
            return false
        }
    }
}
