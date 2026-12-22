import AppKit
import SwiftUI

/// Edits the options and look one CLI uses in one folder, or the CLI's
/// "All folders" defaults.
///
/// Layout: a live terminal preview on top showing the exact command (flag
/// chips you can click or remove), a category list on the left (Essentials,
/// every option group read from the CLI's `--help`, Appearance), and the
/// selected page on the right.
struct ProfileEditorSheet: View {
    let cli: CLIKind
    /// nil edits the "All folders" default profile.
    let folder: String?
    /// True when the folder has no options of its own yet.
    let usingDefaults: Bool
    /// A session in the folder, for the resume preview.
    let sampleSession: DiscoveredSession?
    @ObservedObject var catalog: CatalogService
    /// Appearance inherited when a field is not set for this profile.
    let inheritedAppearance: TerminalAppearance
    let onSave: (CLIProfile) -> Void
    let onSaveAndStart: ((CLIProfile) -> Void)?
    let onReset: (() -> Void)?
    let onEditDefaults: (() -> Void)?
    let onCancel: () -> Void

    @State private var profile: CLIProfile
    @State private var search = ""
    @State private var page: Page = .essentials
    @State private var highlighted: String?
    @State private var previewResume = false

    enum Page: Hashable {
        case essentials
        case group(FlagGroup)
        case appearance
    }

    init(
        cli: CLIKind, folder: String?, profile: CLIProfile, usingDefaults: Bool,
        sampleSession: DiscoveredSession?, catalog: CatalogService,
        inheritedAppearance: TerminalAppearance,
        onSave: @escaping (CLIProfile) -> Void,
        onSaveAndStart: ((CLIProfile) -> Void)?,
        onReset: (() -> Void)?,
        onEditDefaults: (() -> Void)? = nil,
        onCancel: @escaping () -> Void
    ) {
        self.cli = cli
        self.folder = folder
        self.usingDefaults = usingDefaults
        self.sampleSession = sampleSession
        self.catalog = catalog
        self.inheritedAppearance = inheritedAppearance
        self.onSave = onSave
        self.onSaveAndStart = onSaveAndStart
        self.onReset = onReset
        self.onEditDefaults = onEditDefaults
        self.onCancel = onCancel
        _profile = State(initialValue: profile)
    }

    private var curation: FlagCuration { FlagCuration.for(cli) }

    private var flags: [FlagSpec] {
        if case .ready(_, let f) = catalog.state(cli) { return f }
        return []
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            preview
            Divider()
            HStack(spacing: 0) {
                nav.frame(width: 214)
                Divider()
                content.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
            Divider()
            footer
        }
        .frame(width: 980, height: 800)
        .onAppear { catalog.ensure(cli) }
    }

    // MARK: Header

    private var header: some View {
        HStack(spacing: 12) {
            CLIMark(cli: cli).scaleEffect(1.4).frame(width: 26, height: 26)
                .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .controlBackgroundColor)))
            VStack(alignment: .leading, spacing: 2) {
                Text("\(cli.displayName) options").font(.headline)
                Text(folder.map(FolderName.short) ?? "All folders · used by folders without their own options")
                    .font(.system(.caption, design: folder == nil ? .default : .monospaced))
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if folder != nil {
                if usingDefaults {
                    Text("Following All-folders defaults").font(.caption).foregroundStyle(.secondary)
                }
                if let onEditDefaults {
                    Button("Edit All-Folders Defaults…", action: onEditDefaults)
                        .buttonStyle(.link)
                        .font(.caption)
                }
            }
            if case .ready(let version, _) = catalog.state(cli) {
                Text(version)
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
                    .lineLimit(1)
                    .frame(maxWidth: 160, alignment: .trailing)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }

    // MARK: Preview (command + look)

    private var preview: some View {
        let resume = previewResume && sampleSession != nil
        return TerminalPreview(
            appearance: { var a = (profile.appearance ?? TerminalAppearance()).over(inheritedAppearance); a.backgroundOpacity = inheritedAppearance.backgroundOpacity; return a }(),
            folder: folder,
            head: headWords(resume: resume),
            chips: chips(resume: resume),
            extra: profile.extraArguments.trimmingCharacters(in: .whitespacesAndNewlines),
            onChipTap: { reveal($0) },
            onChipRemove: { profile.settings[$0] = nil },
            trailing: AnyView(
                Picker("", selection: $previewResume) {
                    Text("New chat").tag(false)
                    Text("Resume").tag(true)
                }
                .pickerStyle(.segmented)
                .labelsHidden()
                .frame(width: 170)
                .disabled(sampleSession == nil)
                .help(sampleSession == nil ? "No session in this folder yet" : "Preview what clicking a session runs")
            )
        )
        .frame(minHeight: 104, maxHeight: 170)
        .clipped()
    }

    private func headWords(resume: Bool) -> [String] {
        if resume, let s = sampleSession {
            let words = SessionCommand.resume(s).split(separator: " ").map(String.init)
            return words.map { $0 == s.cliSessionId ? String($0.prefix(8)) + "…" : $0 }
        }
        return cli == .claude || cli == .qoder ? [cli.binary, "--session-id", "<new>"] : [cli.binary]
    }

    private func chips(resume: Bool) -> [(name: String, text: String, risky: Bool)] {
        let passed = resume ? Set(profile.arguments(for: .resume)) : nil
        return profile.settings.keys.sorted().compactMap { name in
            guard let s = profile.settings[name] else { return nil }
            if let passed, !passed.contains("--" + name) { return nil }
            let values = s.arity == .multiple || s.arity == .repeated ? CLIProfile.split(s.value).joined(separator: " ") : s.value
            let text = values.isEmpty ? "--" + name : "--\(name) \(values)"
            return (name, text, Self.isRisky(name, s.value))
        }
    }

    static func isRisky(_ name: String, _ value: String) -> Bool {
        if name.contains("dangerously") || name == "yolo" || name == "approve-for-me" { return true }
        return ["bypassPermissions", "dontAsk", "danger-full-access", "never", "yolo"].contains(value)
            && ["permission-mode", "sandbox", "ask-for-approval", "approval-mode"].contains(name)
    }

    // MARK: Navigation

    private var nav: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search \(visibleFlagCount) options", text: $search).textFieldStyle(.plain)
            }
            .padding(7)
            .background(RoundedRectangle(cornerRadius: 7).fill(Color(nsColor: .textBackgroundColor).opacity(0.7)))
            .padding(.bottom, 8)

            navItem(.essentials, "Essentials", icon: "star", count: curation.essentialSpecs(flags).filter { profile.settings[$0.name] != nil }.count)
            ForEach(curation.visible(flags), id: \.0) { group, specs in
                navItem(.group(group), group.rawValue, icon: Self.icon(group), count: specs.filter { profile.settings[$0.name] != nil }.count,
                        warn: specs.contains { s in profile.settings[s.name].map { Self.isRisky(s.name, $0.value) } ?? false })
            }
            Divider().padding(.vertical, 6)
            navItem(.appearance, "Appearance", icon: "textformat", count: appearanceCount)
            Spacer()
        }
        .padding(12)
        .background(Color(nsColor: .underPageBackgroundColor).opacity(0.5))
    }

    private var visibleFlagCount: Int { curation.visible(flags).reduce(0) { $0 + $1.1.count } }

    private var appearanceCount: Int {
        guard let a = profile.appearance else { return 0 }
        let fields: [Any?] = [a.fontFamily, a.fontSize, a.fontThicken, a.theme, a.backgroundOpacity, a.cursorStyle, a.cursorBlink, a.paddingX, a.paddingY, a.lineHeight]
        return fields.compactMap { $0 }.count
    }

    private func navItem(_ target: Page, _ title: String, icon: String, count: Int, warn: Bool = false) -> some View {
        let selected = page == target && search.isEmpty
        return Button {
            search = ""
            page = target
        } label: {
            HStack(spacing: 8) {
                Image(systemName: icon).frame(width: 18).foregroundStyle(warn ? .orange : .secondary)
                Text(title)
                Spacer()
                if count > 0 {
                    Text("\(count)")
                        .font(.caption2.weight(.semibold))
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(warn ? Color.orange.opacity(0.25) : Color.secondary.opacity(0.18)))
                        .foregroundStyle(warn ? .orange : .secondary)
                }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 6)
            .background(RoundedRectangle(cornerRadius: 7).fill(selected ? Color.accentColor.opacity(0.22) : .clear))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    private static func icon(_ group: FlagGroup) -> String {
        switch group {
        case .permissions: return "checkmark.shield"
        case .model: return "cpu"
        case .context: return "folder"
        case .mcp: return "puzzlepiece.extension"
        case .session: return "clock"
        case .integrations: return "arrow.triangle.2.circlepath"
        case .debug: return "ladybug"
        case .other: return "ellipsis.circle"
        }
    }

    /// Jumps to the page holding a flag and highlights it.
    private func reveal(_ name: String) {
        search = ""
        if curation.essentialSpecs(flags).contains(where: { $0.name == name }) {
            page = .essentials
        } else {
            page = .group(curation.group(of: name))
        }
        highlighted = name
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.6) { if highlighted == name { highlighted = nil } }
    }

    // MARK: Content

    @ViewBuilder
    private var content: some View {
        if case .appearance = page, search.isEmpty {
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    pageTitle("Appearance", "How the terminal area of these sessions looks. The window, tab bar, and sidebar keep Proxica’s look. Unset fields follow \(folder == nil ? "Proxica Settings" : "the defaults").")
                    AppearanceEditor(appearance: appearanceBinding, inherited: inheritedAppearance,
                                     inheritedLabel: folder == nil ? "Settings" : "Default",
                                     includesWindowSettings: false,
                                     themeScope: folder.map { "\(cli.displayName) sessions in \(FolderName.short($0))" } ?? "\(cli.displayName) sessions in every folder without its own theme",
                                     themeUseLabel: folder == nil ? "Use for All Folders" : "Use for This Folder")
                }
                .padding(22)
            }
        } else {
            switch catalog.state(cli) {
            case .loading:
                VStack(spacing: 8) {
                    ProgressView()
                    Text("Reading `\(cli.binary) --help`…").foregroundStyle(.secondary)
                }
            case .failed(let message):
                VStack(spacing: 10) {
                    Text(message).foregroundStyle(.secondary)
                    Button("Try Again") { catalog.ensure(cli, force: true) }
                    extraArgumentsField.frame(width: 440)
                }
            case .ready:
                ScrollViewReader { proxy in
                    ScrollView {
                        VStack(alignment: .leading, spacing: 12) {
                            optionsPage
                        }
                        .padding(22)
                    }
                    .onChange(of: highlighted) { name in
                        if let name { withAnimation { proxy.scrollTo(name, anchor: .center) } }
                    }
                }
            }
        }
    }

    @ViewBuilder
    private var optionsPage: some View {
        let q = search.trimmingCharacters(in: .whitespaces).lowercased()
        if !q.isEmpty {
            let hits = curation.visible(flags).flatMap(\.1).filter { s in
                s.name.contains(q) || s.help.lowercased().contains(q) || curation.label(of: s).lowercased().contains(q)
            }
            pageTitle("Search", hits.isEmpty ? "No options match “\(search)”." : "\(hits.count) matching options")
            ForEach(hits) { optionCard($0) }
        } else if case .group(let g) = page {
            let specs = curation.visible(flags).first { $0.0 == g }?.1 ?? []
            pageTitle(g.rawValue, "\(specs.count) options from `\(cli.binary) --help`.")
            ForEach(specs) { optionCard($0) }
        } else {
            pageTitle("Essentials", "The options most folders need. Everything else is under its category.")
            ForEach(curation.essentialSpecs(flags)) { optionCard($0) }
            extraArgumentsField
        }
    }

    private func pageTitle(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(title).font(.title2.weight(.semibold))
            Text(subtitle).foregroundStyle(.secondary)
        }
        .padding(.bottom, 4)
    }

    private var extraArgumentsField: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Extra arguments").font(.subheadline.weight(.semibold))
            TextField("", text: $profile.extraArguments, prompt: Text("Anything else, as typed in a shell"))
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
    }

    private func optionCard(_ spec: FlagSpec) -> some View {
        OptionCard(
            spec: spec,
            curation: curation,
            setting: Binding(get: { profile.settings[spec.name] }, set: { profile.settings[spec.name] = $0 }),
            alwaysApply: Binding(
                get: { profile.alwaysApply.contains(spec.name) },
                set: { on in if on { profile.alwaysApply.insert(spec.name) } else { profile.alwaysApply.remove(spec.name) } }
            ),
            highlighted: highlighted == spec.name
        )
        .id(spec.name)
    }

    private var appearanceBinding: Binding<TerminalAppearance> {
        Binding(
            get: { profile.appearance ?? TerminalAppearance() },
            set: { profile.appearance = $0.isEmpty ? nil : $0 }
        )
    }

    // MARK: Footer

    private var footer: some View {
        HStack(spacing: 10) {
            if profile.isPermissive {
                Label("Runs commands and edits files without asking", systemImage: "exclamationmark.shield.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            } else {
                Text(folder == nil ? "Applies to every folder without its own options" : "Applies to new chats and resumed sessions in this folder")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            Spacer()
            if let onReset {
                Button("Use All-Folders Defaults", action: onReset)
            }
            Button("Cancel", role: .cancel, action: onCancel)
                .keyboardShortcut(.cancelAction)
            Button("Save") { onSave(profile) }
                .keyboardShortcut(onSaveAndStart == nil ? .defaultAction : KeyboardShortcut("s", modifiers: .command))
            if let onSaveAndStart {
                Button("Save & New Chat") { onSaveAndStart(profile) }
                    .keyboardShortcut(.defaultAction)
            }
        }
        .padding(.horizontal, 18)
        .padding(.vertical, 12)
    }
}

/// One option: label, flag, help, and a control shaped by the flag type.
private struct OptionCard: View {
    let spec: FlagSpec
    let curation: FlagCuration
    @Binding var setting: CLIProfile.Setting?
    @Binding var alwaysApply: Bool
    let highlighted: Bool

    private var risky: Bool { spec.name.contains("dangerously") || spec.name == "yolo" }
    private var isSet: Bool { setting != nil }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(curation.label(of: spec)).fontWeight(.semibold)
                    Text("--" + spec.name).font(.system(.caption, design: .monospaced)).foregroundStyle(.secondary)
                }
                Spacer()
                if spec.arity == .boolean || spec.optionalValue {
                    Toggle("", isOn: Binding(get: { isSet }, set: { setting = $0 ? .init(value: "", arity: .boolean) : nil }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                        .tint(risky ? .red : nil)
                } else if isSet {
                    Button { setting = nil } label: { Label("Clear", systemImage: "xmark.circle.fill").labelStyle(.iconOnly) }
                        .buttonStyle(.borderless)
                        .foregroundStyle(.secondary)
                        .help("Don’t pass --\(spec.name)")
                        .accessibilityLabel("Clear --\(spec.name)")
                } else {
                    Text("Not set").font(.caption).foregroundStyle(.tertiary)
                }
            }
            if spec.optionalValue {
                if isSet {
                    TextField("", text: Binding(
                        get: { setting?.value ?? "" },
                        set: { setting = .init(value: $0, arity: $0.isEmpty ? .boolean : .single) }
                    ), prompt: Text("\(spec.valueName ?? "value") (optional)"))
                    .textFieldStyle(.roundedBorder)
                    .font(.system(.body, design: .monospaced))
                    .frame(maxWidth: 320)
                }
            } else if spec.arity != .boolean {
                valueControl
            }
            if !spec.help.isEmpty {
                Text(spec.help).font(.caption).foregroundStyle(.secondary).lineLimit(3).help(spec.help)
            }
            if isSet, curation.restoredOnResume.contains(spec.name) {
                Toggle(spec.name == "permission-mode"
                       ? "Also apply when resuming (Claude restores the session’s own mode, except Bypass and Plan)"
                       : "Also apply when resuming (Claude keeps the session’s own value)",
                       isOn: $alwaysApply)
                    .toggleStyle(.checkbox)
                    .font(.caption)
            }
            if isSet, curation.newOnly.contains(spec.name) {
                Text("New chats only").font(.caption).foregroundStyle(.tertiary)
            }
            if isSet, risky || ProfileEditorSheet.isRisky(spec.name, setting?.value ?? "") {
                Label("Runs without permission prompts. Passed again on every resume.", systemImage: "exclamationmark.triangle.fill")
                    .font(.caption)
                    .foregroundStyle(.orange)
            }
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 10).fill(Color(nsColor: .controlBackgroundColor)))
        .overlay(
            RoundedRectangle(cornerRadius: 10)
                .stroke(highlighted ? Color.accentColor : (isSet && (risky || ProfileEditorSheet.isRisky(spec.name, setting?.value ?? "")) ? Color.orange.opacity(0.7) : Color(nsColor: .separatorColor)),
                        lineWidth: highlighted ? 2 : 1)
        )
        .animation(.easeOut(duration: 0.2), value: highlighted)
    }

    private var value: Binding<String> {
        Binding(get: { setting?.value ?? "" }, set: { setting = $0.isEmpty && spec.arity == .single ? nil : .init(value: $0, arity: spec.arity) })
    }

    @ViewBuilder
    private var valueControl: some View {
        let options = curation.options(for: spec)
        if curation.folderFlags.contains(spec.name) {
            folderChips
        } else if !options.isEmpty {
            VStack(alignment: .leading, spacing: 8) {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(options, id: \.self) { option in
                        let selected = setting?.value == option
                        let danger = ProfileEditorSheet.isRisky(spec.name, option)
                        Button { setting = .init(value: option, arity: spec.arity) } label: {
                            Text(curation.choiceLabel(option))
                                .padding(.horizontal, 12)
                                .padding(.vertical, 6)
                                .background(RoundedRectangle(cornerRadius: 7).fill(selected ? (danger ? Color.red.opacity(0.3) : Color.accentColor.opacity(0.28)) : Color(nsColor: .windowBackgroundColor)))
                                .overlay(RoundedRectangle(cornerRadius: 7).stroke(selected ? (danger ? Color.red : Color.accentColor) : Color(nsColor: .separatorColor)))
                                .foregroundStyle(selected && danger ? Color.red : Color.primary)
                        }
                        .buttonStyle(.plain)
                    }
                }
                if spec.choices.isEmpty {
                    TextField("", text: value, prompt: Text("or type a value"))
                        .textFieldStyle(.roundedBorder)
                        .font(.system(.body, design: .monospaced))
                        .frame(maxWidth: 320)
                }
            }
        } else {
            TextField("", text: value, prompt: Text(spec.arity == .single ? (spec.valueName ?? "value") : "comma-separated"))
                .textFieldStyle(.roundedBorder)
                .font(.system(.body, design: .monospaced))
        }
    }

    private var folderChips: some View {
        let folders = CLIProfile.split(setting?.value ?? "")
        return FlowLayout(spacing: 6, lineSpacing: 6) {
            ForEach(folders, id: \.self) { f in
                HStack(spacing: 6) {
                    Text(FolderName.short(f)).font(.system(.caption, design: .monospaced))
                    Button {
                        let rest = folders.filter { $0 != f }
                        setting = rest.isEmpty ? nil : .init(value: rest.joined(separator: ","), arity: spec.arity)
                    } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .bold)) }
                        .buttonStyle(.plain)
                        .accessibilityLabel("Remove \(f)")
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 5)
                .background(Capsule().fill(Color(nsColor: .windowBackgroundColor)))
                .overlay(Capsule().stroke(Color(nsColor: .separatorColor)))
            }
            Button("+ Add folder") {
                let panel = NSOpenPanel()
                panel.canChooseDirectories = true
                panel.canChooseFiles = false
                panel.allowsMultipleSelection = true
                if panel.runModal() == .OK {
                    let added = panel.urls.map(\.path)
                    let all = (folders + added).uniqued()
                    setting = .init(value: all.joined(separator: ","), arity: spec.arity == .boolean ? .multiple : spec.arity)
                }
            }
            .buttonStyle(.link)
        }
    }
}
