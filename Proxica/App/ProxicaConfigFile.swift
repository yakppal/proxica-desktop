import AppKit
import GhosttyKit

/// Proxica's own terminal configuration file.
///
/// The terminal engine loads exactly this file (patch 0002 routes the app's
/// config path here), so Proxica no longer reads or writes Ghostty's config.
/// On first launch the user's existing Ghostty config is copied in once, so
/// fonts, keybindings, and themes carry over.
enum ProxicaConfigFile {
    static var directory: URL {
        FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Proxica", isDirectory: true)
    }

    static var url: URL { directory.appendingPathComponent("config") }
    static var path: String { url.path }

    /// Folder for per-folder appearance overrides applied to single tabs.
    static var overridesDirectory: URL { directory.appendingPathComponent("appearance", isDirectory: true) }

    /// Ensures the file exists and returns its path. Called by the app
    /// delegate before the terminal engine starts.
    static func prepare() -> String {
        let fm = FileManager.default
        try? fm.createDirectory(at: directory, withIntermediateDirectories: true)
        guard !fm.fileExists(atPath: path) else { return path }

        let home = fm.homeDirectoryForCurrentUser.path
        let candidates = [
            home + "/.config/ghostty/config.ghostty",
            home + "/.config/ghostty/config",
            home + "/Library/Application Support/com.mitchellh.ghostty/config.ghostty",
            home + "/Library/Application Support/com.mitchellh.ghostty/config",
        ]
        var text = "# Proxica terminal configuration.\n# Appearance is easiest to change in Proxica › Settings.\n\n"
        if let source = candidates.first(where: { fm.fileExists(atPath: $0) }),
           let imported = try? String(contentsOfFile: source, encoding: .utf8) {
            text += "# Imported from \(source) on first launch.\n\n" + imported
        }
        try? text.write(to: url, atomically: true, encoding: .utf8)
        return path
    }

    static func read() -> String {
        (try? String(contentsOf: url, encoding: .utf8)) ?? ""
    }

    /// Appearance set in Proxica Settings (the managed block only).
    static func defaultAppearance() -> TerminalAppearance {
        ConfigBlock.managed(in: read())
    }

    /// Appearance in effect for tabs without folder overrides, including
    /// values set by hand elsewhere in the file.
    static func effectiveAppearance() -> TerminalAppearance {
        ConfigBlock.effective(in: read())
    }

    /// Writes the Settings appearance and reloads every terminal.
    @MainActor
    static func saveDefaultAppearance(_ appearance: TerminalAppearance) {
        Task { @MainActor in ProxicaAnalytics.shared.feature("appearance") }
        let updated = ConfigBlock.write(appearance, into: read())
        try? updated.write(to: url, atomically: true, encoding: .utf8)
        (NSApp.delegate as? AppDelegate)?.ghostty.reloadConfig()
    }

    /// Opens the raw file in the user's text editor.
    static func reveal() {
        NSWorkspace.shared.open(url)
    }
}

/// Gives one terminal tab its own look by loading Proxica's config plus a
/// small override file into a config for that surface alone.
///
/// Only the terminal area changes. The window (titlebar, tab bar, sidebar,
/// transparency) keeps the app-wide look: see `ProxicaWindowStyle`.
@MainActor
enum SurfaceAppearance {
    static func apply(_ appearance: TerminalAppearance, to view: Ghostty.SurfaceView) {
        // Opacity is a window property; per-tab values would make the whole
        // window see-through, so it stays app-wide.
        var appearance = appearance
        appearance.backgroundOpacity = nil
        guard let surface = view.surface, !appearance.isEmpty else { return }
        let fm = FileManager.default
        try? fm.createDirectory(at: ProxicaConfigFile.overridesDirectory, withIntermediateDirectories: true)
        let override = ProxicaConfigFile.overridesDirectory.appendingPathComponent("\(view.id.uuidString).conf")
        let text = appearance.configLines().joined(separator: "\n") + "\n"
        guard (try? text.write(to: override, atomically: true, encoding: .utf8)) != nil,
              let cfg = ghostty_config_new()
        else { return }
        ghostty_config_load_file(cfg, ProxicaConfigFile.path)
        ghostty_config_load_file(cfg, override.path)
        ghostty_config_load_recursive_files(cfg)
        ghostty_config_finalize(cfg)
        ghostty_surface_update_config(surface, cfg)
        ghostty_config_free(cfg)
    }

    /// Goes back to the app-wide config for this tab.
    static func reset(_ view: Ghostty.SurfaceView) {
        guard let surface = view.surface, let app = (NSApp.delegate as? AppDelegate)?.ghostty,
              let config = app.config.config
        else { return }
        ghostty_surface_update_config(surface, config)
        try? FileManager.default.removeItem(at: ProxicaConfigFile.overridesDirectory.appendingPathComponent("\(view.id.uuidString).conf"))
    }
}

/// Keeps window chrome on the app-wide look when the focused tab has its
/// own folder appearance. Called from TerminalController.syncAppearance
/// (patches/0003-window-keeps-app-appearance.patch) and
/// TerminalWindow.preferredBackgroundColor
/// (patches/0006-window-chrome-keeps-app-color.patch).
@MainActor
enum ProxicaWindowStyle {
    /// Whether the titlebar and tab bar skip `surface`'s background color
    /// and use the app-wide one instead.
    static func keepsAppChrome(_ surface: Ghostty.SurfaceView) -> Bool {
        ProxicaServices.shared.coordinator.isStyled(surface.id)
    }

    static func windowAppearance(
        _ derived: Ghostty.SurfaceView.DerivedConfig,
        focused: Ghostty.SurfaceView?,
        app: Ghostty.Config
    ) -> Ghostty.SurfaceView.DerivedConfig {
        guard let focused, keepsAppChrome(focused) else { return derived }
        return Ghostty.SurfaceView.DerivedConfig(app)
    }
}
