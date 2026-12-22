import SwiftUI

/// Asks whether an option changed in a running session should become the
/// folder's saved option. Shown as a popover from the session's row, or
/// from its tab when the sidebar is hidden.
struct OptionPromptView: View {
    let prompt: OptionPrompt
    let onSave: (OptionSync.AlwaysScope?) -> Void
    let onNotNow: () -> Void

    @State private var always = false
    @State private var scope: OptionSync.AlwaysScope = .session

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            VStack(alignment: .leading, spacing: 4) {
                Text("Keep \(prompt.option.displayValue) for this folder?")
                    .font(.headline)
                Text(detail)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(nil)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
            HStack(spacing: 6) {
                Toggle("Always save for", isOn: $always)
                    .toggleStyle(.checkbox)
                Picker("", selection: $scope) {
                    Text("this session").tag(OptionSync.AlwaysScope.session)
                    Text("all sessions").tag(OptionSync.AlwaysScope.all)
                }
                .labelsHidden()
                .fixedSize()
                .disabled(!always)
                .accessibilityLabel("Always save for")
            }
            .font(.callout)
            HStack(spacing: 8) {
                Button("Save") { onSave(always ? scope : nil) }
                    .keyboardShortcut(.defaultAction)
                    .frame(maxWidth: .infinity)
                Button("Not Now", action: onNotNow)
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.regular)
        }
        .padding(16)
        .frame(width: 300)
    }

    private var detail: String {
        let folder = (prompt.folder as NSString).lastPathComponent
        let what = Self.optionName(prompt.cli, prompt.option.name)
        if let saved = prompt.savedLabel {
            return "You switched the \(what) in this session. New chats in \(folder) still start with \(saved)."
        }
        return "You switched the \(what) in this session. New chats in \(folder) don’t set it."
    }

    static func optionName(_ cli: CLIKind, _ flag: String) -> String {
        switch flag {
        case "model": return "model"
        case "effort": return "effort level"
        case "permission-mode", "ask-for-approval": return "permission mode"
        case "remote-control": return "remote control"
        case "sandbox": return "sandbox"
        default: return "--" + flag + " option"
        }
    }
}

/// The blue badge on a session that has a change to save.
struct OptionPromptBadge: View {
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: "slider.horizontal.3")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 18, height: 18)
                .background(RoundedRectangle(cornerRadius: 5).fill(Color.accentColor))
        }
        .buttonStyle(.plain)
        .help("An option changed in this session")
        .accessibilityLabel("Option changed in this session")
    }
}
