import AppKit
import SwiftUI

/// Terminal theme picker (design "A · Gallery + drawer" on the Proxica
/// design canvas): a gallery of every theme on the left; on the right, the
/// selected theme, or an editor for a new or custom theme.
struct ThemePickerSheet: View {
    /// The `theme` setting in effect when the sheet opened.
    let current: String?
    /// What the choice applies to, e.g. "Claude Code sessions in ~/work".
    let scope: String
    /// Primary button, e.g. "Use for This Folder".
    let useLabel: String
    let onUse: (String) -> Void
    /// A custom theme was deleted; drop it wherever it was chosen.
    let onDeleted: (String) -> Void

    @Environment(\.dismiss) private var dismiss

    enum Filter: Hashable { case all, dark, light, custom }

    @State private var filter: Filter = .all
    @State private var search = ""
    @State private var selection: String?
    @State private var draft: Draft?
    @State private var entries = ThemeCatalog.entries
    @State private var deleting: ThemeCatalog.Entry?
    @State private var errorText: String?

    init(current: String?, scope: String, useLabel: String,
         onUse: @escaping (String) -> Void, onDeleted: @escaping (String) -> Void) {
        self.current = current
        self.scope = scope
        self.useLabel = useLabel
        self.onUse = onUse
        self.onDeleted = onDeleted
        _selection = State(initialValue: current)
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            HStack(spacing: 0) {
                gallery
                    .frame(width: 470)
                    .disabled(draft != nil)
                    .opacity(draft != nil ? 0.45 : 1)
                Divider()
                Group {
                    if draft != nil {
                        ThemeDraftEditor(draft: Binding(get: { draft! }, set: { draft = $0 }),
                                         takenNames: takenNames,
                                         close: { draft = nil })
                    } else {
                        details
                    }
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
                .background(Color(nsColor: .controlBackgroundColor).opacity(0.5))
            }
            Divider()
            footer
        }
        .frame(width: 960, height: 680)
        .confirmationDialog("Delete “\(deleting?.name ?? "")”?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }),
                            presenting: deleting) { entry in
            Button("Delete Theme", role: .destructive) { delete(entry) }
        } message: { _ in
            Text("Folders and Settings that use it go back to their default theme.")
        }
    }

    // MARK: Header and footer

    private var header: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text("Terminal theme").font(.headline)
            Text(scope).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    private var footer: some View {
        HStack(spacing: 8) {
            if let errorText {
                Label(errorText, systemImage: "exclamationmark.triangle.fill")
                    .foregroundStyle(.red).font(.callout)
            } else if draft != nil {
                Text("Saved to \(FolderName.short(ThemeCatalog.customDirectory.path))")
                    .font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Cancel") { dismiss() }
                .keyboardShortcut(.cancelAction)
            if draft != nil {
                Button("Save Theme") { _ = saveDraft() }
                    .disabled(!(draft?.isValid(takenNames: takenNames) ?? false))
            }
            Button(draft != nil ? "Save and \(useLabel)" : useLabel) { use() }
                .keyboardShortcut(.defaultAction)
                .disabled(draft.map { !$0.isValid(takenNames: takenNames) } ?? (selection == nil))
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 12)
    }

    // MARK: Gallery

    private var visible: [ThemeCatalog.Entry] {
        let q = search.trimmingCharacters(in: .whitespaces)
        return entries.filter { entry in
            if !q.isEmpty, !entry.name.localizedCaseInsensitiveContains(q) { return false }
            switch filter {
            case .all: return true
            case .custom: return entry.isCustom
            case .dark: return ThemeCatalog.theme(entry.value)?.isDark ?? false
            case .light: return !(ThemeCatalog.theme(entry.value)?.isDark ?? true)
            }
        }
    }

    private var takenNames: Set<String> {
        Set(entries.filter { $0.isCustom && $0.value != draft?.existing }.map { $0.name.lowercased() })
    }

    private var gallery: some View {
        let shown = visible
        let customCount = entries.filter(\.isCustom).count
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 4) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("Search \(entries.count) themes", text: $search).textFieldStyle(.plain)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 6).fill(Color(nsColor: .textBackgroundColor)))
            .overlay(RoundedRectangle(cornerRadius: 6).stroke(Color(nsColor: .separatorColor)))
            Picker("Show", selection: $filter) {
                Text("All").tag(Filter.all)
                Text("Dark").tag(Filter.dark)
                Text("Light").tag(Filter.light)
                Text(customCount > 0 ? "Custom · \(customCount)" : "Custom").tag(Filter.custom)
            }
            .pickerStyle(.segmented)
            .labelsHidden()
            Text("\(filterTitle) · \(shown.count)")
                .font(.caption.weight(.semibold))
                .foregroundStyle(.secondary)
            ScrollView {
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 136, maximum: 220), spacing: 10)], spacing: 10) {
                    if search.isEmpty {
                        Button { startDraft(from: selection, editing: false) } label: { NewThemeTile() }
                            .buttonStyle(.plain)
                            .accessibilityLabel("New theme")
                    }
                    ForEach(shown, id: \.value) { entry in
                        Button { selection = entry.value } label: {
                            ThemeTile(entry: entry, selected: selection == entry.value)
                        }
                        .buttonStyle(.plain)
                        .contextMenu {
                            Button("Duplicate and Edit") { startDraft(from: entry.value, editing: false) }
                            if entry.isCustom {
                                Button("Edit") { startDraft(from: entry.value, editing: true) }
                                Button("Delete…") { deleting = entry }
                            }
                        }
                    }
                }
                .padding(2)
                if shown.isEmpty {
                    Text(filter == .custom && search.isEmpty ? "No custom themes yet. Use “New theme” to make one." : "No theme matches.")
                        .font(.callout).foregroundStyle(.secondary)
                        .padding(.top, 20)
                }
            }
        }
        .padding(16)
    }

    private var filterTitle: String {
        switch filter {
        case .all: return "ALL"
        case .dark: return "DARK"
        case .light: return "LIGHT"
        case .custom: return "CUSTOM"
        }
    }

    // MARK: Selected theme

    @ViewBuilder
    private var details: some View {
        if let selection, let theme = ThemeCatalog.theme(selection) {
            let name = ThemeCatalog.displayName(selection) ?? selection
            let custom = ThemeCatalog.isCustom(selection)
            VStack(alignment: .leading, spacing: 14) {
                HStack(spacing: 8) {
                    Text(name).font(.title3.weight(.semibold)).lineLimit(1)
                    Text(custom ? "Custom" : (theme.isDark ? "Dark" : "Light"))
                        .font(.caption2)
                        .padding(.horizontal, 6).padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                        .foregroundStyle(.secondary)
                    if selection == current {
                        Text("In use").font(.caption2).foregroundStyle(Color.accentColor)
                    }
                    Spacer()
                    ContrastBadge(theme: theme)
                }
                ThemeSample(theme: theme, lines: 9)
                PaletteStrip(theme: theme)
                HStack(spacing: 8) {
                    Button("Duplicate and Edit") { startDraft(from: selection, editing: false) }
                    if custom {
                        Button("Edit") { startDraft(from: selection, editing: true) }
                        Button("Delete…") { deleting = entries.first { $0.value == selection } }
                    }
                }
            }
            .padding(18)
        } else {
            VStack(spacing: 8) {
                Image(systemName: "paintpalette").font(.system(size: 28)).foregroundStyle(.secondary)
                Text(selection == nil ? "Pick a theme, or make a new one." : "This theme can’t be previewed.")
                    .foregroundStyle(.secondary)
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    // MARK: Actions

    private func startDraft(from value: String?, editing: Bool) {
        errorText = nil
        let base = value.flatMap(ThemeCatalog.theme) ?? TerminalTheme()
        let baseName = ThemeCatalog.displayName(value)
        var theme = base
        if editing {
            draft = Draft(theme: theme, name: base.name ?? baseName ?? "", existing: value, baseName: nil)
        } else {
            theme.name = nil
            draft = Draft(theme: theme, name: uniqueName("\(baseName ?? "New theme") copy"), existing: nil, baseName: baseName)
        }
    }

    private func uniqueName(_ base: String) -> String {
        let taken = Set(entries.filter(\.isCustom).map { $0.name.lowercased() })
        var name = base, n = 2
        while taken.contains(name.lowercased()) { name = "\(base) \(n)"; n += 1 }
        return name
    }

    /// Saves the draft; returns its `theme` value.
    private func saveDraft() -> String? {
        guard var d = draft, d.isValid(takenNames: takenNames) else { return nil }
        d.theme.name = d.trimmedName
        do {
            let value = try ThemeCatalog.save(d.theme, over: d.existing)
            entries = ThemeCatalog.entries
            selection = value
            draft = nil
            errorText = nil
            // Tabs that already use an edited theme pick up the new colors.
            if d.existing != nil { (NSApp.delegate as? AppDelegate)?.ghostty.reloadConfig() }
            return value
        } catch {
            errorText = "Couldn’t save the theme: \(error.localizedDescription)"
            return nil
        }
    }

    private func use() {
        let value = draft != nil ? saveDraft() : selection
        guard let value else { return }
        onUse(value)
        dismiss()
    }

    private func delete(_ entry: ThemeCatalog.Entry) {
        do {
            try ThemeCatalog.delete(entry.value)
        } catch {
            errorText = "Couldn’t delete the theme: \(error.localizedDescription)"
            return
        }
        ProxicaServices.shared.library.clearTheme(entry.value)
        var defaults = ProxicaConfigFile.defaultAppearance()
        if defaults.theme == entry.value {
            defaults.theme = nil
            ProxicaConfigFile.saveDefaultAppearance(defaults)
        }
        onDeleted(entry.value)
        entries = ThemeCatalog.entries
        if selection == entry.value { selection = nil }
        deleting = nil
    }
}

// MARK: - Draft

struct ThemeDraft {
    var theme: TerminalTheme
    var name: String
    /// The custom theme being edited, or nil for a new one.
    var existing: String?
    /// The theme a new one started from.
    var baseName: String?
    var slot: ThemeSlot = .background

    var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    func isValid(takenNames: Set<String>) -> Bool { problem(takenNames: takenNames) == nil }

    func problem(takenNames: Set<String>) -> String? {
        if trimmedName.isEmpty { return "Give the theme a name." }
        if takenNames.contains(trimmedName.lowercased()) { return "A custom theme with this name exists." }
        return nil
    }
}

private typealias Draft = ThemeDraft

enum ThemeSlot: Hashable {
    case background, foreground, cursor, selection
    case palette(Int)

    var title: String {
        switch self {
        case .background: return "Background"
        case .foreground: return "Text"
        case .cursor: return "Cursor"
        case .selection: return "Selection"
        case .palette(let i):
            return "\(TerminalTheme.paletteNames[i % 8])\(i >= 8 ? " (bright)" : "") · palette \(i)"
        }
    }

    func value(in t: TerminalTheme) -> String? {
        switch self {
        case .background: return t.background
        case .foreground: return t.foreground
        case .cursor: return t.cursor
        case .selection: return t.selection
        case .palette(let i): return t.palette[i]
        }
    }

    /// The color shown when a theme leaves this slot unset.
    func fallback(in t: TerminalTheme) -> String {
        switch self {
        case .cursor: return t.foreground
        case .selection: return t.palette[8]
        default: return value(in: t) ?? t.foreground
        }
    }

    func set(_ hex: String, in t: inout TerminalTheme) {
        switch self {
        case .background: t.background = hex
        case .foreground: t.foreground = hex
        case .cursor: t.cursor = hex
        case .selection: t.selection = hex
        case .palette(let i): t.palette[i] = hex
        }
    }
}

// MARK: - Editor drawer

struct ThemeDraftEditor: View {
    @Binding var draft: ThemeDraft
    let takenNames: Set<String>
    let close: () -> Void

    @State private var hexText = ""

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    Text(draft.existing == nil ? "New theme" : "Edit theme").font(.headline)
                    if let base = draft.baseName {
                        Text("from \(base)").font(.callout).foregroundStyle(.secondary).lineLimit(1)
                    }
                    Spacer()
                    Button(action: close) { Image(systemName: "xmark") }
                        .buttonStyle(.borderless)
                        .accessibilityLabel("Close editor")
                        .help("Close without saving")
                }
                VStack(alignment: .leading, spacing: 4) {
                    TextField("Name", text: $draft.name)
                        .textFieldStyle(.roundedBorder)
                    if let problem = draft.problem(takenNames: takenNames) {
                        Text(problem).font(.caption).foregroundStyle(.red)
                    }
                }
                ThemeSample(theme: draft.theme, lines: 6)
                HStack(alignment: .top) {
                    wellGroup("Base", [.background, .foreground, .cursor, .selection])
                    Spacer()
                    ContrastBadge(theme: draft.theme)
                }
                wellGroup("Normal", (0..<8).map { ThemeSlot.palette($0) })
                wellGroup("Bright", (8..<16).map { ThemeSlot.palette($0) })
                slotDetail
            }
            .padding(18)
        }
        .onAppear { hexText = currentHex }
        .onChange(of: draft.slot) { _ in hexText = currentHex }
    }

    private var currentHex: String { draft.slot.value(in: draft.theme) ?? draft.slot.fallback(in: draft.theme) }

    private func wellGroup(_ title: String, _ slots: [ThemeSlot]) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 7) {
                ForEach(slots, id: \.self) { slot in well(slot) }
            }
        }
    }

    private func well(_ slot: ThemeSlot) -> some View {
        let set = slot.value(in: draft.theme)
        let hex = set ?? slot.fallback(in: draft.theme)
        let selected = draft.slot == slot
        let short: String? = {
            switch slot {
            case .background: return "Back"
            case .foreground: return "Text"
            case .cursor: return "Cursor"
            case .selection: return "Select"
            case .palette: return nil
            }
        }()
        return Button { draft.slot = slot } label: {
            VStack(spacing: 3) {
                RoundedRectangle(cornerRadius: 6)
                    .fill(ThemeCatalog.color(hex) ?? .clear)
                    .frame(width: 28, height: 28)
                    .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.primary.opacity(0.2), style: StrokeStyle(lineWidth: 1, dash: set == nil ? [3, 2] : [])))
                    .padding(2)
                    .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : .clear, lineWidth: 2))
                if let short { Text(short).font(.caption2).foregroundStyle(.secondary) }
            }
        }
        .buttonStyle(.plain)
        .accessibilityLabel("\(slot.title), \(set == nil ? "not set" : hex)")
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private var slotDetail: some View {
        let slot = draft.slot
        return HStack(spacing: 10) {
            ColorPicker("", selection: Binding(
                get: { ThemeCatalog.color(currentHex) ?? .black },
                set: { color in
                    slot.set(ThemeCatalog.hex(color), in: &draft.theme)
                    hexText = currentHex
                }
            ), supportsOpacity: false)
            .labelsHidden()
            .accessibilityLabel("\(slot.title) color")
            Text(slot.title).lineLimit(1)
            if slot.value(in: draft.theme) == nil {
                Text("not set").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            TextField("#rrggbb", text: $hexText)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .frame(width: 96)
                .onSubmit(applyHex)
                .accessibilityLabel("\(slot.title) hex")
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 8).fill(Color(nsColor: .textBackgroundColor)))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color(nsColor: .separatorColor)))
    }

    private func applyHex() {
        let value = TerminalTheme.normalized(hexText.hasPrefix("#") ? hexText : "#" + hexText)
        guard TerminalTheme.rgb(value) != nil else { hexText = currentHex; return }
        draft.slot.set(value, in: &draft.theme)
        hexText = value
    }
}

// MARK: - Pieces

/// A few lines of an agent session drawn in a theme's colors.
struct ThemeSample: View {
    let theme: TerminalTheme
    var lines = 9
    var fontSize: CGFloat = 12

    var body: some View {
        let p = theme.palette.map { ThemeCatalog.color($0) ?? .gray }
        let fg = ThemeCatalog.color(theme.foreground) ?? .white
        let dim = p[8]
        let rows: [Text] = [
            Text("~/work/proxica").foregroundColor(p[2]) + Text(" on ").foregroundColor(fg) + Text("main").foregroundColor(p[5]) + Text(" · claude").foregroundColor(dim),
            Text("❯ ").foregroundColor(p[4]) + Text("fix the status dot for tmux sessions").foregroundColor(fg),
            Text("● ").foregroundColor(p[6]) + Text("Read ").foregroundColor(fg) + Text("Sidebar/ProxicaSidebarView.swift").foregroundColor(dim),
            Text("● ").foregroundColor(p[6]) + Text("Update ").foregroundColor(fg) + Text("StatusDot.swift").foregroundColor(dim),
            Text("-   Circle().fill(color)").foregroundColor(p[1]),
            Text("+   Circle().strokeBorder(color)").foregroundColor(p[2]),
            Text("⚠ ").foregroundColor(p[3]) + Text("2 tests skipped").foregroundColor(fg) + Text("  (network)").foregroundColor(dim),
            Text("✓ ").foregroundColor(p[2]) + Text("Build succeeded ").foregroundColor(fg) + Text("in 41s").foregroundColor(dim),
        ]
        VStack(alignment: .leading, spacing: 3) {
            ForEach(Array(rows.prefix(max(lines - 1, 0)).enumerated()), id: \.offset) { _, row in row.lineLimit(1) }
            if lines > 0 {
                HStack(spacing: 0) {
                    Text("❯ ").foregroundColor(p[4])
                    Text("run the").foregroundColor(ThemeCatalog.color(theme.extra("selection-foreground")) ?? fg)
                        .background(ThemeCatalog.color(theme.selection ?? theme.palette[8]))
                    Text(" tests").foregroundColor(fg)
                    Rectangle().fill(ThemeCatalog.color(theme.cursor ?? theme.foreground) ?? fg)
                        .frame(width: fontSize * 0.6, height: fontSize * 1.2)
                        .padding(.leading, 1)
                }
            }
        }
        .font(.system(size: fontSize, design: .monospaced))
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(ThemeCatalog.color(theme.background) ?? .black)
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.primary.opacity(0.12)))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview")
    }
}

/// The 16 ANSI colors, normal above bright.
struct PaletteStrip: View {
    let theme: TerminalTheme

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            ForEach([0, 8], id: \.self) { start in
                HStack(spacing: 5) {
                    ForEach(start..<(start + 8), id: \.self) { i in
                        RoundedRectangle(cornerRadius: 5)
                            .fill(ThemeCatalog.color(theme.palette[i]) ?? .clear)
                            .frame(width: 26, height: 26)
                            .overlay(RoundedRectangle(cornerRadius: 5).stroke(Color.primary.opacity(0.15)))
                            .help("\(ThemeSlot.palette(i).title): \(theme.palette[i])")
                    }
                }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Palette")
    }
}

/// Text-on-background contrast with its WCAG level.
struct ContrastBadge: View {
    let theme: TerminalTheme

    var body: some View {
        if let ratio = theme.textContrast {
            let (level, color): (String, Color) = ratio >= 7 ? ("AAA", .green) : ratio >= 4.5 ? ("AA", .green) : ratio >= 3 ? ("Low", .orange) : ("Poor", .red)
            VStack(alignment: .trailing, spacing: 1) {
                Text("Text contrast").font(.caption2).foregroundStyle(.secondary)
                Text(String(format: "%.1f : 1 · %@", ratio, level))
                    .font(.callout.weight(.semibold).monospacedDigit())
                    .foregroundStyle(color)
            }
            .accessibilityElement(children: .combine)
        }
    }
}

/// A gallery card: a tiny session in the theme's colors, name below.
struct ThemeTile: View {
    let entry: ThemeCatalog.Entry
    let selected: Bool

    var body: some View {
        let t = ThemeCatalog.theme(entry.value) ?? TerminalTheme()
        let p = t.palette.map { ThemeCatalog.color($0) ?? .gray }
        let fg = ThemeCatalog.color(t.foreground) ?? .white
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 2) {
                (Text("❯ ").foregroundColor(p[4]) + Text("claude --resume").foregroundColor(fg)).lineLimit(1)
                Text("+ added status dot").foregroundColor(p[2]).lineLimit(1)
                Text("- removed fill").foregroundColor(p[1]).lineLimit(1)
                HStack(spacing: 3) {
                    ForEach(1..<7, id: \.self) { i in Circle().fill(p[i]).frame(width: 7, height: 7) }
                }
                .padding(.top, 3)
            }
            .font(.system(size: 9, design: .monospaced))
            .padding(8)
            .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
            .background(ThemeCatalog.color(t.background) ?? .black)
            HStack(spacing: 4) {
                Text(entry.name).font(.caption).lineLimit(1)
                Spacer(minLength: 0)
                if entry.isCustom { Text("custom").font(.caption2).foregroundStyle(.secondary) }
            }
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(Color(nsColor: .textBackgroundColor))
        }
        .clipShape(RoundedRectangle(cornerRadius: 8))
        .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color(nsColor: .separatorColor), lineWidth: selected ? 2 : 1))
        .overlay(alignment: .topTrailing) {
            if selected {
                Image(systemName: "checkmark.circle.fill")
                    .foregroundStyle(.white, Color.accentColor)
                    .padding(5)
            }
        }
        .contentShape(Rectangle())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Theme \(entry.name)\(entry.isCustom ? ", custom" : "")")
        .accessibilityAddTraits(selected ? [.isButton, .isSelected] : .isButton)
    }
}

struct NewThemeTile: View {
    var body: some View {
        VStack(spacing: 4) {
            Image(systemName: "plus").font(.system(size: 18, weight: .medium))
            Text("New theme").font(.callout)
        }
        .foregroundStyle(Color.accentColor)
        .frame(maxWidth: .infinity, minHeight: 90)
        .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.secondary.opacity(0.5), style: StrokeStyle(lineWidth: 1.5, dash: [5, 4])))
        .contentShape(Rectangle())
    }
}
