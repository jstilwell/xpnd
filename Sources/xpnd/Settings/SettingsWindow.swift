import AppKit
import SwiftUI

/// The Settings window's sections, in sidebar order.
enum SettingsSection: String, CaseIterable, Identifiable, Sendable {
    case general, textExpansion, terminal, agents, files, appearance, remoteDesktop, passwordManager, importExport

    var id: Self { self }

    var title: String {
        switch self {
        case .general: "General"
        case .textExpansion: "Text Expansion"
        case .terminal: "Terminal"
        case .agents: "Agents"
        case .files: "Files"
        case .appearance: "Appearance"
        case .remoteDesktop: "Remote Desktop"
        case .passwordManager: "Passwords"
        case .importExport: "Import & Export"
        }
    }

    /// The line under the pane's title.
    var summary: String {
        switch self {
        case .general: "The window, shortcuts and how xpnd starts."
        case .textExpansion: "How typed keywords match and expand, and where they don't."
        case .terminal: "Where connections open, and how the built-in terminal behaves."
        case .agents: "What xpnd does as an agent in a tab works and stops."
        case .files: "The Files drawer on SSH tabs, and which apps open which files."
        case .appearance: "How the built-in terminal looks: theme, font and cursor."
        case .remoteDesktop: "The defaults every Windows connection starts from."
        case .passwordManager: "Where passwords come from, and the credentials every connection inherits."
        case .importExport: "Move snippets and connections in and out as YAML."
        }
    }

    var symbol: String {
        switch self {
        case .general: "gearshape.fill"
        case .textExpansion: "text.cursor"
        case .terminal: "terminal.fill"
        case .agents: "sparkles"
        case .files: "folder.fill"
        case .appearance: "paintpalette.fill"
        case .remoteDesktop: "pc"
        case .passwordManager: "key.fill"
        case .importExport: "arrow.up.arrow.down"
        }
    }

    var tint: Color {
        switch self {
        case .general: .gray
        case .textExpansion: .indigo
        case .terminal: Color(red: 0.16, green: 0.17, blue: 0.2)
        case .agents: .pink
        case .files: .teal
        case .appearance: .purple
        case .remoteDesktop: .blue
        case .passwordManager: .orange
        case .importExport: .green
        }
    }
}

/// The selected section, shared by the window controller and the sidebar.
@MainActor @Observable final class SettingsNavigation {
    var section = SettingsSection.general
}

/// A sidebar of sections, each pane a grouped form under its own header, as in System Settings.
struct SettingsRootView: View {
    @Bindable var navigation: SettingsNavigation
    let settings: AppSettings
    let store: SnippetStore
    let connections: ConnectionEditing

    var body: some View {
        NavigationSplitView {
            List(SettingsSection.allCases, selection: Binding(
                get: { navigation.section }, set: { if let section = $0 { navigation.section = section } })) { section in
                Label { Text(section.title) } icon: { SettingsIcon(section: section, size: 20) }
                    .padding(.vertical, 2)
            }
            // The column width alone isn't applied in a hosting controller's split view; the frame is.
            .frame(minWidth: 210)
            .navigationSplitViewColumnWidth(210)
            .toolbar(removing: .sidebarToggle)
        } detail: {
            VStack(spacing: 0) {
                SettingsHeader(section: navigation.section)
                pane
            }
        }
    }

    @ViewBuilder private var pane: some View {
        switch navigation.section {
        case .general: GeneralSettingsView(settings: settings)
        case .textExpansion: TextExpansionSettingsView(settings: settings)
        case .terminal: TerminalSettingsView(settings: settings)
        case .agents: AgentsSettingsView(settings: settings)
        case .files: FilesSettingsView(settings: settings)
        case .appearance: TerminalAppearanceSettingsView(settings: settings)
        case .remoteDesktop: RemoteDesktopSettingsView(settings: settings)
        case .passwordManager: PasswordManagerSettingsView(settings: settings, editing: connections)
        case .importExport: ImportExportView(store: store, connections: connections.store)
        }
    }
}

/// A section's symbol on a rounded square of its colour.
struct SettingsIcon: View {
    let section: SettingsSection
    let size: CGFloat

    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.26, style: .continuous)
            .fill(section.tint.gradient)
            // A faint edge, so a dark icon still reads on a dark sidebar.
            .overlay(RoundedRectangle(cornerRadius: size * 0.26, style: .continuous).strokeBorder(.white.opacity(0.14), lineWidth: 0.5))
            .overlay {
                Image(systemName: section.symbol)
                    .font(.system(size: size * 0.55, weight: .semibold))
                    .foregroundStyle(.white)
            }
            .frame(width: size, height: size)
            .accessibilityHidden(true)
    }
}

private struct SettingsHeader: View {
    let section: SettingsSection

    var body: some View {
        HStack(spacing: 14) {
            SettingsIcon(section: section, size: 40)
            VStack(alignment: .leading, spacing: 2) {
                Text(section.title).font(.title2.weight(.semibold))
                Text(section.summary).font(.callout).foregroundStyle(.secondary)
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 28)
        .padding(.top, 18)
        .padding(.bottom, 2)
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }
}

/// The Settings window, hosting `SettingsRootView`.
@MainActor
final class SettingsWindowController: NSWindowController {
    private let navigation = SettingsNavigation()

    init(settings: AppSettings, store: SnippetStore, connections: ConnectionEditing) {
        let host = NSHostingController(rootView: SettingsRootView(
            navigation: navigation, settings: settings, store: store, connections: connections))
        let window = NSWindow(contentViewController: host)
        window.styleMask = [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView]
        window.title = "xpnd Settings"
        // Each pane has its own header; a toolbar title would repeat it.
        window.titleVisibility = .hidden
        window.toolbarStyle = .unified
        window.setContentSize(NSSize(width: 820, height: 620))
        window.contentMinSize = NSSize(width: 700, height: 460)
        window.setFrameAutosaveName("Settings")
        window.isReleasedWhenClosed = false
        super.init(window: window)
    }

    @available(*, unavailable)
    required init?(coder: NSCoder) { fatalError("not used") }

    /// `section`: the pane to show; nil keeps the last one.
    func show(_ section: SettingsSection? = nil) {
        if let section { navigation.section = section }
        window?.showFromMenuBar()
    }
}
