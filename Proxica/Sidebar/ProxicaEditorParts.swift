import AppKit
import SwiftUI

// Shared building blocks for the folder options sheet and Proxica Settings.

// MARK: - Flow layout

/// Lays out children left to right, wrapping to new lines (chips, tokens).
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    var lineSpacing: CGFloat = 6

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? .infinity
        var x: CGFloat = 0, y: CGFloat = 0, lineHeight: CGFloat = 0, maxX: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > 0, x + size.width > width {
                x = 0
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            x += size.width + spacing
            maxX = max(maxX, x - spacing)
            lineHeight = max(lineHeight, size.height)
        }
        return CGSize(width: min(maxX, width), height: y + lineHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, lineHeight: CGFloat = 0
        for view in subviews {
            let size = view.sizeThatFits(.unspecified)
            if x > bounds.minX, x + size.width > bounds.maxX {
                x = bounds.minX
                y += lineHeight + lineSpacing
                lineHeight = 0
            }
            view.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(size))
            x += size.width + spacing
            lineHeight = max(lineHeight, size.height)
        }
    }
}

// MARK: - Terminal preview

/// A terminal-looking strip rendered with the effective appearance. Shows a
/// prompt, the command as clickable flag chips, and a cursor.
struct TerminalPreview: View {
    let appearance: TerminalAppearance
    let folder: String?
    /// The program and fixed words, e.g. ["claude", "--resume", "5c14…"].
    var head: [String] = []
    /// Flag chips: name, rendered text, whether risky.
    var chips: [(name: String, text: String, risky: Bool)] = []
    var extra: String = ""
    var onChipTap: ((String) -> Void)? = nil
    var onChipRemove: ((String) -> Void)? = nil
    var trailing: AnyView? = nil

    var body: some View {
        let colors = ThemeCatalog.colors(appearance.theme)
        let size = CGFloat(appearance.fontSize ?? 13)
        let family = appearance.fontFamily ?? "Menlo"
        let weight: Font.Weight = (appearance.fontThicken ?? false) ? .semibold : .regular
        let mono = Font.custom(family, size: size).weight(weight)
        let spacing = size * CGFloat(appearance.lineHeight ?? 0) / 100 + 4

        VStack(alignment: .leading, spacing: spacing) {
            HStack(alignment: .top) {
                Text(folder.map(FolderName.short) ?? "~")
                    .foregroundColor(colors.green ?? colors.foreground)
                Spacer()
                if let trailing { trailing }
            }
            FlowLayout(spacing: 6, lineSpacing: 6) {
                Text("❯").foregroundColor(colors.blue ?? colors.foreground)
                ForEach(Array(head.enumerated()), id: \.offset) { _, word in
                    Text(word).foregroundColor(colors.foreground)
                }
                ForEach(chips, id: \.name) { chip in
                    HStack(spacing: 4) {
                        Text(chip.text)
                        if onChipRemove != nil {
                            Button { onChipRemove?(chip.name) } label: { Image(systemName: "xmark").font(.system(size: size * 0.6, weight: .bold)) }
                                .buttonStyle(.plain)
                                .accessibilityLabel("Remove --\(chip.name)")
                        }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 2)
                    .foregroundColor(chip.risky ? Color(red: 1, green: 0.72, blue: 0.7) : colors.foreground)
                    .background(
                        RoundedRectangle(cornerRadius: 5)
                            .fill(chip.risky ? Color(red: 0.94, green: 0.33, blue: 0.31).opacity(0.28) : colors.foreground.opacity(0.1))
                    )
                    .overlay(RoundedRectangle(cornerRadius: 5).stroke(chip.risky ? Color(red: 0.94, green: 0.33, blue: 0.31) : colors.foreground.opacity(0.18)))
                    .contentShape(Rectangle())
                    .onTapGesture { onChipTap?(chip.name) }
                    .help("Edit --\(chip.name)")
                }
                if !extra.isEmpty {
                    Text(extra).foregroundColor(colors.foreground.opacity(0.75))
                }
                cursor(colors.foreground, size: size)
            }
        }
        .font(mono)
        .padding(.horizontal, CGFloat(appearance.paddingX ?? 8) + 12)
        .padding(.vertical, CGFloat(appearance.paddingY ?? 8) + 10)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(colors.background.opacity(appearance.backgroundOpacity ?? 1))
    }

    @ViewBuilder
    private func cursor(_ color: Color, size: CGFloat) -> some View {
        switch appearance.cursorStyle ?? "block" {
        case "bar": Rectangle().fill(color).frame(width: 2, height: size * 1.2)
        case "underline": Rectangle().fill(color).frame(width: size * 0.6, height: 2).frame(height: size * 1.2, alignment: .bottom)
        case "block_hollow": Rectangle().stroke(color, lineWidth: 1).frame(width: size * 0.6, height: size * 1.2)
        default: Rectangle().fill(color).frame(width: size * 0.6, height: size * 1.2)
        }
    }
}

// MARK: - Appearance editor

/// Font, size, theme gallery, cursor, opacity, padding. Every field either
/// inherits (shown with a "Default" label) or is set here (with a reset).
struct AppearanceEditor: View {
    @Binding var appearance: TerminalAppearance
    let inherited: TerminalAppearance
    let inheritedLabel: String
    /// Window-level settings (background opacity) are app-wide only; a
    /// folder's look is limited to its terminal area.
    var includesWindowSettings = true

    /// What a theme chosen here applies to, and the picker's button for it.
    var themeScope = "Default for every session"
    var themeUseLabel = "Use Theme"

    @State private var showThemePicker = false
    @State private var showFontPicker = false

    private var effective: TerminalAppearance { appearance.over(inherited) }

    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            section("Font", set: appearance.fontFamily != nil, reset: { appearance.fontFamily = nil }) {
                FlowLayout(spacing: 6, lineSpacing: 6) {
                    ForEach(FontCatalog.popular, id: \.self) { family in
                        chipButton(family, selected: effective.fontFamily == family, font: .custom(family, size: 13)) {
                            appearance.fontFamily = family
                        }
                    }
                    let other = effective.fontFamily.flatMap { FontCatalog.popular.contains($0) ? nil : $0 }
                    chipButton(other.map { "\($0) ▾" } ?? "All fonts ▾", selected: other != nil, font: .system(size: 13)) {
                        showFontPicker = true
                    }
                    .popover(isPresented: $showFontPicker, arrowEdge: .bottom) {
                        FontPicker(selection: effective.fontFamily) { family in
                            appearance.fontFamily = family
                            showFontPicker = false
                        }
                    }
                }
            }

            HStack(alignment: .top, spacing: 24) {
                section("Size", set: appearance.fontSize != nil, reset: { appearance.fontSize = nil }) {
                    Stepper(value: Binding(get: { effective.fontSize ?? 13 }, set: { appearance.fontSize = $0 }), in: 8...32, step: 0.5) {
                        Text("\(Self.fmt(effective.fontSize ?? 13)) pt").monospacedDigit()
                    }
                }
                section("Line height", set: appearance.lineHeight != nil, reset: { appearance.lineHeight = nil }) {
                    Stepper(value: Binding(get: { effective.lineHeight ?? 0 }, set: { appearance.lineHeight = $0 }), in: -20...100, step: 5) {
                        Text("\(effective.lineHeight ?? 0 >= 0 ? "+" : "")\(effective.lineHeight ?? 0)%").monospacedDigit()
                    }
                }
                section("Thicker text", set: appearance.fontThicken != nil, reset: { appearance.fontThicken = nil }) {
                    Toggle("", isOn: Binding(get: { effective.fontThicken ?? false }, set: { appearance.fontThicken = $0 }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }

            section("Theme", set: appearance.theme != nil, reset: { appearance.theme = nil }) {
                HStack(spacing: 12) {
                    if let value = effective.theme, let entry = themeEntry(value) {
                        ThemeTile(entry: entry, selected: false).frame(width: 170)
                    } else {
                        Text(effective.theme == nil ? "Terminal default" : (effective.theme ?? ""))
                            .foregroundStyle(.secondary)
                    }
                    Button("Choose Theme…") { showThemePicker = true }
                }
                .sheet(isPresented: $showThemePicker) {
                    ThemePickerSheet(current: effective.theme, scope: themeScope, useLabel: themeUseLabel,
                                     onUse: { appearance.theme = $0 },
                                     onDeleted: { if appearance.theme == $0 { appearance.theme = nil } })
                }
            }

            HStack(alignment: .top, spacing: 24) {
                section("Cursor", set: appearance.cursorStyle != nil, reset: { appearance.cursorStyle = nil }) {
                    HStack(spacing: 6) {
                        ForEach(TerminalAppearance.cursorStyles, id: \.self) { style in
                            Button { appearance.cursorStyle = style } label: { CursorGlyph(style: style) }
                                .buttonStyle(.plain)
                                .padding(6)
                                .background(RoundedRectangle(cornerRadius: 6).fill(effective.cursorStyle ?? "block" == style ? Color.accentColor.opacity(0.25) : Color(nsColor: .controlBackgroundColor)))
                                .overlay(RoundedRectangle(cornerRadius: 6).stroke(effective.cursorStyle ?? "block" == style ? Color.accentColor : Color.clear))
                                .accessibilityLabel("Cursor \(style.replacingOccurrences(of: "_", with: " "))")
                        }
                    }
                }
                section("Blink", set: appearance.cursorBlink != nil, reset: { appearance.cursorBlink = nil }) {
                    Toggle("", isOn: Binding(get: { effective.cursorBlink ?? true }, set: { appearance.cursorBlink = $0 }))
                        .toggleStyle(.switch)
                        .labelsHidden()
                }
            }

            if includesWindowSettings {
                section("Window background opacity", set: appearance.backgroundOpacity != nil, reset: { appearance.backgroundOpacity = nil }) {
                    HStack {
                        Slider(value: Binding(get: { effective.backgroundOpacity ?? 1 }, set: { appearance.backgroundOpacity = $0 }), in: 0.3...1, step: 0.05)
                        Text("\(Int((effective.backgroundOpacity ?? 1) * 100))%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
            }

            HStack(alignment: .top, spacing: 24) {
                section("Padding left & right", set: appearance.paddingX != nil, reset: { appearance.paddingX = nil }) {
                    Stepper(value: Binding(get: { effective.paddingX ?? 2 }, set: { appearance.paddingX = $0 }), in: 0...64) {
                        Text("\(effective.paddingX ?? 2) px").monospacedDigit()
                    }
                }
                section("Padding top & bottom", set: appearance.paddingY != nil, reset: { appearance.paddingY = nil }) {
                    Stepper(value: Binding(get: { effective.paddingY ?? 2 }, set: { appearance.paddingY = $0 }), in: 0...64) {
                        Text("\(effective.paddingY ?? 2) px").monospacedDigit()
                    }
                }
            }
        }
    }

    private func themeEntry(_ value: String) -> ThemeCatalog.Entry? {
        guard ThemeCatalog.theme(value) != nil else { return nil }
        return ThemeCatalog.Entry(value: value, name: ThemeCatalog.displayName(value) ?? value, isCustom: ThemeCatalog.isCustom(value))
    }

    /// Title row with "Default" (inherited) or a reset button (set here).
    private func section<Content: View>(_ title: String, set: Bool, reset: @escaping () -> Void, @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Text(title).font(.subheadline.weight(.semibold))
                if set {
                    Button(action: reset) { Label("Reset", systemImage: "arrow.uturn.backward").labelStyle(.iconOnly) }
                        .buttonStyle(.borderless)
                        .help("Use \(inheritedLabel)")
                        .accessibilityLabel("Reset \(title) to \(inheritedLabel)")
                } else {
                    Text(inheritedLabel)
                        .font(.caption2)
                        .padding(.horizontal, 6)
                        .padding(.vertical, 1)
                        .background(Capsule().fill(Color.secondary.opacity(0.15)))
                        .foregroundStyle(.secondary)
                }
            }
            content()
        }
    }

    private func chipButton(_ title: String, selected: Bool, font: Font, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(font)
                .padding(.horizontal, 12)
                .padding(.vertical, 7)
                .background(RoundedRectangle(cornerRadius: 8).fill(selected ? Color.accentColor.opacity(0.25) : Color(nsColor: .controlBackgroundColor)))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(selected ? Color.accentColor : Color(nsColor: .separatorColor)))
        }
        .buttonStyle(.plain)
    }

    private static func fmt(_ d: Double) -> String {
        d == d.rounded() ? String(Int(d)) : String(format: "%.1f", d)
    }
}

struct CursorGlyph: View {
    let style: String

    var body: some View {
        ZStack(alignment: .bottom) {
            switch style {
            case "bar": Rectangle().frame(width: 2, height: 16)
            case "underline": Rectangle().frame(width: 10, height: 2)
            case "block_hollow": Rectangle().stroke(lineWidth: 1).frame(width: 10, height: 16)
            default: Rectangle().frame(width: 10, height: 16)
            }
        }
        .frame(width: 18, height: 18)
    }
}

/// Searchable list of the fonts the terminal can use, each drawn in its own
/// face. Clearing the choice is the Font section's reset button.
struct FontPicker: View {
    var selection: String?
    var choose: (String) -> Void

    @State private var search = ""

    private var families: [String] {
        let all = FontCatalog.monospacedFamilies
        return search.isEmpty ? all : all.filter { $0.localizedCaseInsensitiveContains(search) }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Search fonts", text: $search)
                .textFieldStyle(.roundedBorder)
            List {
                ForEach(families, id: \.self) { family in
                    row(family)
                }
            }
            .listStyle(.plain)
            .frame(height: 280)
            if families.isEmpty {
                Text("No monospaced font matches “\(search)”.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Text("\(FontCatalog.monospacedFamilies.count) monospaced fonts on this Mac. With none set, the terminal uses its built-in \(FontCatalog.builtInFamily).")
                .fixedSize(horizontal: false, vertical: true)
                .font(.caption).foregroundStyle(.secondary)
        }
        .padding(12)
        .frame(width: 300)
    }

    private func row(_ family: String) -> some View {
        Button { choose(family) } label: {
            HStack {
                Text(family).font(.custom(family, size: 13)).lineLimit(1)
                Spacer()
                if selection == family { Image(systemName: "checkmark").foregroundStyle(Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(family)
        .accessibilityAddTraits(selection == family ? .isSelected : [])
    }
}
