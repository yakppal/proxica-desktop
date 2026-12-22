import AppKit
import SwiftUI

/// Proxica › Settings: the default terminal appearance for every session,
/// and access to the raw config file.
struct ProxicaSettingsView: View {
    @State private var appearance = ProxicaConfigFile.defaultAppearance()
    @State private var saveWork: DispatchWorkItem?
    @AppStorage(ProxicaAnalytics.enabledKey) private var shareUsage = true
    @ObservedObject private var optionSync = ProxicaServices.shared.optionSync

    var body: some View {
        TabView {
            appearanceTab
                .tabItem { Label("Appearance", systemImage: "textformat") }
            advancedTab
                .tabItem { Label("Advanced", systemImage: "gearshape.2") }
        }
        .padding(20)
        .frame(width: 680, height: 820)
    }

    private var appearanceTab: some View {
        VStack(alignment: .leading, spacing: 12) {
            TerminalPreview(appearance: appearance.over(builtIn), folder: "~/work/proxica",
                            head: ["claude", "--resume", "4b3d…"])
                .clipShape(RoundedRectangle(cornerRadius: 10))
                .frame(maxHeight: 130)
            Text("Default look for every session. A folder can change it in its options (the sliders button on a folder).")
                .font(.callout)
                .foregroundStyle(.secondary)
            ScrollView {
                AppearanceEditor(appearance: $appearance, inherited: builtIn, inheritedLabel: "Default",
                                 themeScope: "Every session, unless its folder picks another theme", themeUseLabel: "Use as Default")
                    .padding(.trailing, 8)
            }
        }
        .onChange(of: appearance) { newValue in scheduleSave(newValue) }
    }

    /// What applies when a field is not set here: values set by hand
    /// elsewhere in the config file, else nothing (the terminal's defaults).
    private var builtIn: TerminalAppearance {
        ConfigBlock.effective(in: ConfigBlock.write(TerminalAppearance(), into: ProxicaConfigFile.read()))
    }

    private var advancedTab: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Configuration file").font(.headline)
            Text(ProxicaConfigFile.path)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
            Text("Everything the terminal supports can be set in this file (keybindings, shell integration, window behavior, and more). Settings made on the Appearance tab are kept in a marked block at the end of the file.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Open Config File") { ProxicaConfigFile.reveal() }
                Button("Reload Configuration") { (NSApp.delegate as? AppDelegate)?.ghostty.reloadConfig() }
            }
            Divider().padding(.vertical, 4)
            Text("Options changed in a session").font(.headline)
            Text("When you switch the model, permission mode, or remote control inside a running session, Proxica offers to save it to the folder’s options so new chats start the same way.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Toggle("Save changes without asking, in every session", isOn: $optionSync.alwaysSaveAll)
            if !optionSync.alwaysSaveSessions.isEmpty {
                HStack {
                    Text("\(optionSync.alwaysSaveSessions.count) sessions save without asking.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                    Button("Ask Again") { optionSync.askEverySessionAgain() }
                }
            }
            Divider().padding(.vertical, 4)
            Toggle("Share anonymous usage data", isOn: $shareUsage)
            Text("Helps improve Proxica: app launches, sessions opened per CLI, features used, and once a month which CLIs are installed, with the app and macOS version. Never folder names, paths, prompts, or chat titles.")
                .font(.callout)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            Spacer()
            Text("Proxica's terminal engine is Ghostty (MIT License).")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func scheduleSave(_ value: TerminalAppearance) {
        saveWork?.cancel()
        let work = DispatchWorkItem { ProxicaConfigFile.saveDefaultAppearance(value) }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.4, execute: work)
    }
}

/// The single Settings window.
@MainActor
enum ProxicaSettingsWindow {
    private static var window: NSWindow?

    static func show() {
        if window == nil {
            let w = NSWindow(contentViewController: NSHostingController(rootView: ProxicaSettingsView()))
            w.title = "Proxica Settings"
            w.styleMask = [.titled, .closable, .miniaturizable]
            w.isReleasedWhenClosed = false
            w.center()
            window = w
        }
        window?.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }
}
