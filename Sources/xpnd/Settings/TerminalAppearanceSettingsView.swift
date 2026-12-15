import AppKit
import SwiftUI

/// Theme, font, cursor and spacing for the built-in terminal, over a live preview. Saves at once; open tabs follow.
struct TerminalAppearanceSettingsView: View {
    @Bindable var settings: AppSettings
    @Environment(\.colorScheme) private var colorScheme
    /// Which theme slot the browser is choosing for.
    @State private var choosing: ThemeSlot?

    enum ThemeSlot: String, Identifiable {
        case light, dark
        var id: Self { self }
    }

    private var terminal: Binding<BuiltInTerminalSettings> { $settings.builtInTerminal }

    /// What the terminal shows now, after the Appearance choice and the system's.
    private var showsDark: Bool {
        switch settings.builtInTerminal.scheme {
        case .system: colorScheme == .dark
        case .light: false
        case .dark: true
        }
    }

    var body: some View {
        Form {
            Section {
                TerminalPreview(settings: settings.builtInTerminal, dark: showsDark)
                    .listRowInsets(EdgeInsets())
            }
            Section("Theme") {
                Picker("Appearance", selection: terminal.scheme) {
                    Text("Match System").tag(BuiltInTerminalSettings.Scheme.system)
                    Text("Light").tag(BuiltInTerminalSettings.Scheme.light)
                    Text("Dark").tag(BuiltInTerminalSettings.Scheme.dark)
                }
                .pickerStyle(.segmented)
                if settings.builtInTerminal.scheme != .dark { themeRow(.light) }
                if settings.builtInTerminal.scheme != .light { themeRow(.dark) }
            }
            Section("Text") {
                Picker("Font", selection: terminal.fontName) {
                    Text("JetBrains Mono (built in)").tag(String?.none)
                    Divider()
                    ForEach(Self.monospacedFamilies, id: \.self) { Text($0).tag(String?.some($0)) }
                }
                LabeledContent("Size") {
                    Stepper(value: terminal.fontSize, in: 9...32) {
                        Text("\(Int(settings.builtInTerminal.fontSize)) pt").monospacedDigit()
                    }
                }
                LabeledContent("Line height") {
                    HStack {
                        Slider(value: Binding(
                            get: { Double(settings.builtInTerminal.lineHeight) },
                            set: { settings.builtInTerminal.lineHeight = Int($0.rounded()) }), in: 80...160, step: 5)
                        .frame(maxWidth: 220)
                        Text("\(settings.builtInTerminal.lineHeight)%").monospacedDigit().frame(width: 44, alignment: .trailing)
                    }
                }
                Toggle("Ligatures", isOn: terminal.ligatures)
                Toggle("Thicker text", isOn: terminal.fontThicken)
            }
            Section("Cursor") {
                Picker("Style", selection: terminal.cursor) {
                    Text("Block").tag(BuiltInTerminalSettings.Cursor.block)
                    Text("Bar").tag(BuiltInTerminalSettings.Cursor.bar)
                    Text("Underline").tag(BuiltInTerminalSettings.Cursor.underline)
                }
                .pickerStyle(.segmented)
                Toggle("Blink", isOn: terminal.cursorBlinks)
            }
            Section("Window") {
                LabeledContent("Padding") {
                    Stepper(value: terminal.padding, in: 0...24, step: 2) {
                        Text("\(settings.builtInTerminal.padding) pt").monospacedDigit()
                    }
                }
            }
            Section {
                Button("Restore Defaults") {
                    let behavior = settings.builtInTerminal
                    var restored = BuiltInTerminalSettings.standard
                    // Only how it looks: the Terminal pane's choices stay.
                    restored.scrollback = behavior.scrollback
                    restored.optionAsAlt = behavior.optionAsAlt
                    restored.copiesSelection = behavior.copiesSelection
                    restored.hideMouseWhileTyping = behavior.hideMouseWhileTyping
                    restored.pasteProtection = behavior.pasteProtection
                    restored.showPastedImages = behavior.showPastedImages
                    settings.builtInTerminal = restored
                }
                .disabled(Self.looksDefault(settings.builtInTerminal))
            }
        }
        .formStyle(.grouped)
        .sheet(item: $choosing) { slot in
            ThemeBrowser(slot: slot, selection: slot == .light ? terminal.lightTheme : terminal.darkTheme)
        }
    }

    private func themeRow(_ slot: ThemeSlot) -> some View {
        let name = slot == .light ? settings.builtInTerminal.lightTheme : settings.builtInTerminal.darkTheme
        return LabeledContent(slot == .light ? "Light theme" : "Dark theme") {
            Button { choosing = slot } label: {
                HStack(spacing: 8) {
                    ThemeSwatch(theme: name.flatMap(GhosttyTheme.named) ?? .plain(dark: slot == .dark))
                    Text(name ?? "Plain")
                    Image(systemName: "chevron.up.chevron.down").font(.caption2).foregroundStyle(.secondary)
                }
            }
            .accessibilityLabel("\(slot == .light ? "Light" : "Dark") theme: \(name ?? "Plain"). Choose…")
        }
    }

    private static func looksDefault(_ s: BuiltInTerminalSettings) -> Bool {
        let d = BuiltInTerminalSettings.standard
        return s.fontName == d.fontName && s.fontSize == d.fontSize && s.scheme == d.scheme && s.cursor == d.cursor
            && s.cursorBlinks == d.cursorBlinks && s.lightTheme == d.lightTheme && s.darkTheme == d.darkTheme
            && s.ligatures == d.ligatures && s.fontThicken == d.fontThicken && s.lineHeight == d.lineHeight
            && s.padding == d.padding
    }

    /// Fixed-pitch family names, the values stored in `fontName`.
    static let monospacedFamilies: [String] = Set(
        NSFontManager.shared.availableFontNames(with: .fixedPitchFontMask)?.compactMap { NSFont(name: $0, size: 12)?.familyName } ?? []
    ).sorted()
}

extension Color {
    init(rgb: UInt32) {
        self.init(red: Double((rgb >> 16) & 0xFF) / 255, green: Double((rgb >> 8) & 0xFF) / 255, blue: Double(rgb & 0xFF) / 255)
    }
}

/// A few lines of a shell session in the chosen theme, font and cursor.
private struct TerminalPreview: View {
    let settings: BuiltInTerminalSettings
    let dark: Bool

    private var theme: GhosttyTheme {
        (dark ? settings.darkTheme : settings.lightTheme).flatMap(GhosttyTheme.named) ?? .plain(dark: dark)
    }

    private var font: Font {
        let size = CGFloat(min(settings.fontSize, 16))
        if let name = settings.fontName { return .custom(name, size: size) }
        return .system(size: size, design: .monospaced)
    }

    var body: some View {
        let t = theme
        let line = CGFloat(settings.lineHeight - 100) / 100 * CGFloat(min(settings.fontSize, 16))
        VStack(alignment: .leading, spacing: max(line, 0)) {
            Text("\(Text("jesse@build").foregroundColor(Color(rgb: t.palette[2])))\(Text(":").foregroundColor(Color(rgb: t.foreground)))\(Text("~/xpnd").foregroundColor(Color(rgb: t.palette[4])))\(Text("$ ls -l").foregroundColor(Color(rgb: t.foreground)))")
            Text("\(Text("drwxr-xr-x  ").foregroundColor(Color(rgb: t.foreground)))\(Text("Sources").foregroundColor(Color(rgb: t.palette[4])).bold())")
            Text("\(Text("-rwxr-xr-x  ").foregroundColor(Color(rgb: t.foreground)))\(Text("deploy.sh").foregroundColor(Color(rgb: t.palette[2])).bold())")
            Text("\(Text("warning: ").foregroundColor(Color(rgb: t.palette[3])))\(Text("1 file changed, ").foregroundColor(Color(rgb: t.foreground)))\(Text("error: none").foregroundColor(Color(rgb: t.palette[1])))")
            HStack(spacing: 0) {
                Text("$ ").foregroundColor(Color(rgb: t.foreground))
                cursor(t)
            }
            HStack(spacing: 3) {
                ForEach(0..<16, id: \.self) { i in
                    RoundedRectangle(cornerRadius: 2).fill(Color(rgb: t.palette[i])).frame(width: 14, height: 8)
                }
            }
            .padding(.top, 6)
            .accessibilityHidden(true)
        }
        .font(font)
        .fontWeight(settings.fontThicken ? .medium : .regular)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 16 + CGFloat(settings.padding))
        .padding(.vertical, 12 + CGFloat(settings.padding))
        .background(Color(rgb: t.background))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Preview of the terminal's theme and font")
    }

    @ViewBuilder private func cursor(_ t: GhosttyTheme) -> some View {
        let color = Color(rgb: t.cursor ?? t.foreground)
        switch settings.cursor {
        case .block: Rectangle().fill(color).frame(width: 8, height: 16)
        case .bar: Rectangle().fill(color).frame(width: 2, height: 16)
        case .underline: Rectangle().fill(color).frame(width: 8, height: 2).frame(height: 16, alignment: .bottom)
        }
    }
}

/// A theme's background with its foreground and six ANSI colours on it.
private struct ThemeSwatch: View {
    let theme: GhosttyTheme

    var body: some View {
        HStack(spacing: 2) {
            ForEach([1, 2, 3, 4, 5, 6], id: \.self) { i in
                Circle().fill(Color(rgb: theme.palette[i])).frame(width: 6, height: 6)
            }
        }
        .padding(.horizontal, 5)
        .frame(height: 16)
        .background(Color(rgb: theme.background), in: RoundedRectangle(cornerRadius: 4))
        .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
        .accessibilityHidden(true)
    }
}

/// Every bundled theme, searchable, light or dark first by the slot it's for.
private struct ThemeBrowser: View {
    let slot: TerminalAppearanceSettingsView.ThemeSlot
    @Binding var selection: String?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var filter: Filter
    /// Until the themes are read (off the main thread), only Plain is listed.
    @State private var loaded = false

    enum Filter: Hashable { case all, light, dark }

    init(slot: TerminalAppearanceSettingsView.ThemeSlot, selection: Binding<String?>) {
        self.slot = slot
        _selection = selection
        _filter = State(initialValue: slot == .dark ? .dark : .light)
    }

    private var names: [String] {
        guard loaded else { return [] }
        return GhosttyRuntime.themes.filter { name in
            (query.isEmpty || name.localizedCaseInsensitiveContains(query)) && {
                guard filter != .all, let theme = GhosttyTheme.named(name) else { return true }
                return theme.isDark == (filter == .dark)
            }()
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                TextField("Search \(GhosttyRuntime.themes.count) themes", text: $query).textFieldStyle(.roundedBorder)
                Picker("Show", selection: $filter) {
                    Text("All").tag(Filter.all)
                    Text("Light").tag(Filter.light)
                    Text("Dark").tag(Filter.dark)
                }
                .pickerStyle(.segmented).labelsHidden().fixedSize()
            }
            .padding(12)
            // "" is Plain: a nil selection would mean nothing is chosen.
            List(selection: Binding<String?>(get: { selection ?? "" }, set: { if let new = $0 { selection = new.isEmpty ? nil : new } })) {
                row(nil, theme: .plain(dark: slot == .dark), title: "Plain")
                ForEach(names, id: \.self) { name in
                    if let theme = GhosttyTheme.named(name) { row(name, theme: theme, title: name) }
                }
            }
            .listStyle(.inset)
            HStack {
                Spacer()
                Button("Done") { dismiss() }.keyboardShortcut(.defaultAction)
            }
            .padding(12)
        }
        .frame(width: 460, height: 520)
        .task {
            await GhosttyTheme.loadAll()
            loaded = true
        }
    }

    private func row(_ name: String?, theme: GhosttyTheme, title: String) -> some View {
        HStack(spacing: 10) {
            Text("ls")
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Color(rgb: theme.foreground))
                .frame(width: 34, height: 22)
                .background(Color(rgb: theme.background), in: RoundedRectangle(cornerRadius: 4))
                .overlay(RoundedRectangle(cornerRadius: 4).strokeBorder(.separator))
            Text(title)
            Spacer()
            ThemeSwatch(theme: theme)
        }
        .padding(.vertical, 2)
        .tag(name ?? "")
        .accessibilityLabel(title)
    }
}
