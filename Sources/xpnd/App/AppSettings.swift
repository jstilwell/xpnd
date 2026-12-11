import Foundation
import Observation

/// How the main window's sidebar shows while tabs are open: as a column (toggled), or over the terminal on mouse-over.
enum SidebarMode: String, CaseIterable, Sendable { case always, hover }

/// How a shell tab offers its folder's past agent sessions (Settings → Agents): the panel opens by itself, only the
/// tab bar's button, the panel on mouse-over at the terminal's right edge, or nothing (and nothing read).
enum PastSessionsMode: String, CaseIterable, Sendable { case automatic, button, hover, off }

/// User settings, kept in UserDefaults. Code reads them where they're used, so changes apply at once.
@MainActor @Observable
final class AppSettings {
    static let shared = AppSettings()

    private enum Key {
        static let expansionEnabled = "expansionEnabled"
        static let pickerShortcut = "pickerShortcut"
        static let connectionLauncherShortcut = "connectionLauncherShortcut"
        static let terminalSettings = "terminalSettings"
        static let builtInTerminal = "builtInTerminal"
        static let remoteDesktop = "remoteDesktop"
        static let files = "files"
        static let onePasswordPath = "onePasswordPath"
        static let onePasswordAccount = "onePasswordAccount"
        static let usesKeychain = "usesKeychain"
        static let tabPasswords = "tabPasswords"
        static let typesKeystrokes = "typesKeystrokes"
        static let sshConnectDefaults = "sshConnectDefaults"
        static let recentConnections = "recentConnections"
        static let sidebarMode = "sidebarMode"
        static let defaultMatching = "defaultMatching"
        static let excludedApps = "excludedApps"
        static let expansionSound = "expansionSound"
        static let agentStartedSound = "agentStartedSound"
        static let agentStoppedSound = "agentStoppedSound"
        static let agentNotifications = "agentNotifications"
        static let agentSwitchesTab = "agentSwitchesTab"
        static let tabsInSidebar = "tabsInSidebar"
        static let sidebarSections = "sidebarSections"
        static let pastSessions = "pastSessions"
    }

    @ObservationIgnored private let defaults: UserDefaults

    var expansionEnabled: Bool { didSet { defaults.set(expansionEnabled, forKey: Key.expansionEnabled) } }

    var sidebarMode: SidebarMode { didSet { defaults.set(sidebarMode.rawValue, forKey: Key.sidebarMode) } }

    /// How a snippet without its own matching mode matches.
    var defaultMatching: MatchingMode { didSet { defaults.set(defaultMatching.rawValue, forKey: Key.defaultMatching) } }

    /// Bundle IDs of apps where typed keywords and connection strings do nothing.
    var excludedApps: [String] { didSet { defaults.set(excludedApps, forKey: Key.excludedApps) } }

    /// Played after a snippet expands.
    var expansionSound: ExpansionSound {
        didSet { defaults.set(try? JSONEncoder().encode(expansionSound), forKey: Key.expansionSound) }
    }

    /// Played when an agent in any tab starts working (Settings → Agents).
    var agentStartedSound: ExpansionSound {
        didSet { defaults.set(try? JSONEncoder().encode(agentStartedSound), forKey: Key.agentStartedSound) }
    }

    /// Played when an agent in any tab stops working: it finished, or it's asking something.
    var agentStoppedSound: ExpansionSound {
        didSet { defaults.set(try? JSONEncoder().encode(agentStoppedSound), forKey: Key.agentStoppedSound) }
    }

    /// Control+Option+Command+Space unless changed; nil turns the picker hotkey off.
    static let defaultPickerShortcut = Shortcut(keyCode: 49, modifiers: [.control, .option, .command], key: "Space")

    var pickerShortcut: Shortcut? {
        didSet { defaults.set(try? JSONEncoder().encode(pickerShortcut), forKey: Key.pickerShortcut) }
    }

    /// Control+Option+Command+C unless changed; nil turns the connection launcher hotkey off.
    static let defaultConnectionLauncherShortcut = Shortcut(keyCode: 8, modifiers: [.control, .option, .command], key: "C")

    var connectionLauncherShortcut: Shortcut? {
        didSet { defaults.set(try? JSONEncoder().encode(connectionLauncherShortcut), forKey: Key.connectionLauncherShortcut) }
    }

    var terminal: TerminalSettings {
        didSet { defaults.set(try? JSONEncoder().encode(terminal), forKey: Key.terminalSettings) }
    }

    var builtInTerminal: BuiltInTerminalSettings {
        didSet { defaults.set(try? JSONEncoder().encode(builtInTerminal), forKey: Key.builtInTerminal) }
    }

    var files: FilesSettings {
        didSet { defaults.set(try? JSONEncoder().encode(files), forKey: Key.files) }
    }

    var remoteDesktop: RDPSettings {
        didSet { defaults.set(try? JSONEncoder().encode(remoteDesktop), forKey: Key.remoteDesktop) }
    }

    /// Where `op` is, when it isn't in Homebrew's or /usr/local's bin; nil looks only there.
    var onePasswordPath: String? { didSet { defaults.set(onePasswordPath, forKey: Key.onePasswordPath) } }

    /// The 1Password account id to search; nil uses the first signed-in one.
    var onePasswordAccount: String? { didSet { defaults.set(onePasswordAccount, forKey: Key.onePasswordAccount) } }

    /// New credentials come from the macOS Keychain instead of 1Password. Existing refs keep their own provider.
    var usesKeychain: Bool { didSet { defaults.set(usesKeychain, forKey: Key.usesKeychain) } }

    /// The account the credential picker searches: the Keychain's, or the chosen 1Password one.
    var credentialAccount: String? { usesKeychain ? KeychainProvider.id : onePasswordAccount }

    /// How a built-in tab gets its login and sudo passwords.
    var tabPasswords: TabPasswordMode { didSet { defaults.set(tabPasswords.rawValue, forKey: Key.tabPasswords) } }

    /// Type every snippet as keystrokes instead of pasting; off, only remote-desktop apps get typed.
    var typesKeystrokes: Bool { didSet { defaults.set(typesKeystrokes, forKey: Key.typesKeystrokes) } }

    /// Adds `SSHCommandBuilder.connectDefaults` to every ssh command.
    var sshConnectDefaults: Bool { didSet { defaults.set(sshConnectDefaults, forKey: Key.sshConnectDefaults) } }

    /// A notification when an agent in a tab the user isn't looking at begins to need them.
    var agentNotifications: Bool { didSet { defaults.set(agentNotifications, forKey: Key.agentNotifications) } }

    /// Also go to that tab, once nothing was typed in xpnd for `TerminalSessions.typingPause`.
    var agentSwitchesTab: Bool { didSet { defaults.set(agentSwitchesTab, forKey: Key.agentSwitchesTab) } }

    /// How a shell tab offers the past agent sessions of the folder it's in.
    var pastSessions: PastSessionsMode { didSet { defaults.set(pastSessions.rawValue, forKey: Key.pastSessions) } }

    /// The open tabs as a Terminals list in the sidebar, in place of the chips across the tab bar.
    var tabsInSidebar: Bool { didSet { defaults.set(tabsInSidebar, forKey: Key.tabsInSidebar) } }

    /// The sidebar's sections in the order the user dragged them into.
    var sidebarSections: [SidebarSection] { didSet { defaults.set(sidebarSections.map(\.rawValue), forKey: Key.sidebarSections) } }

    /// Connection ids, newest first (`ConnectionFilter.recording`). Ids only: this Mac's, so not in the connections file.
    var recentConnections: [Connection.ID] {
        didSet { defaults.set(recentConnections.map(\.uuidString), forKey: Key.recentConnections) }
    }

    init(defaults: UserDefaults = .standard) {
        self.defaults = defaults
        defaults.register(defaults: [Key.expansionEnabled: true, Key.sshConnectDefaults: true, Key.agentNotifications: true])
        expansionEnabled = defaults.bool(forKey: Key.expansionEnabled)
        if let data = defaults.data(forKey: Key.pickerShortcut) {
            pickerShortcut = try? JSONDecoder().decode(Shortcut.self, from: data)
        } else {
            pickerShortcut = Self.defaultPickerShortcut
        }
        if let data = defaults.data(forKey: Key.connectionLauncherShortcut) {
            connectionLauncherShortcut = try? JSONDecoder().decode(Shortcut.self, from: data)
        } else {
            connectionLauncherShortcut = Self.defaultConnectionLauncherShortcut
        }
        terminal = defaults.data(forKey: Key.terminalSettings).flatMap { try? JSONDecoder().decode(TerminalSettings.self, from: $0) } ?? .standard
        builtInTerminal = defaults.data(forKey: Key.builtInTerminal).flatMap { try? JSONDecoder().decode(BuiltInTerminalSettings.self, from: $0) } ?? .standard
        files = defaults.data(forKey: Key.files).flatMap { try? JSONDecoder().decode(FilesSettings.self, from: $0) } ?? FilesSettings()
        remoteDesktop = defaults.data(forKey: Key.remoteDesktop).flatMap { try? JSONDecoder().decode(RDPSettings.self, from: $0) } ?? .standard
        onePasswordPath = defaults.string(forKey: Key.onePasswordPath)
        onePasswordAccount = defaults.string(forKey: Key.onePasswordAccount)
        typesKeystrokes = defaults.bool(forKey: Key.typesKeystrokes)
        sshConnectDefaults = defaults.bool(forKey: Key.sshConnectDefaults)
        agentNotifications = defaults.bool(forKey: Key.agentNotifications)
        agentSwitchesTab = defaults.bool(forKey: Key.agentSwitchesTab)
        tabsInSidebar = defaults.bool(forKey: Key.tabsInSidebar)
        sidebarSections = SidebarSection.order(stored: defaults.stringArray(forKey: Key.sidebarSections) ?? [])
        recentConnections = (defaults.stringArray(forKey: Key.recentConnections) ?? []).compactMap(UUID.init(uuidString:))
        usesKeychain = defaults.bool(forKey: Key.usesKeychain)
        tabPasswords = defaults.string(forKey: Key.tabPasswords).flatMap(TabPasswordMode.init) ?? .clipboard
        sidebarMode = defaults.string(forKey: Key.sidebarMode).flatMap(SidebarMode.init) ?? .always
        pastSessions = defaults.string(forKey: Key.pastSessions).flatMap(PastSessionsMode.init) ?? .automatic
        defaultMatching = defaults.string(forKey: Key.defaultMatching).flatMap(MatchingMode.init) ?? .loose
        excludedApps = defaults.stringArray(forKey: Key.excludedApps) ?? []
        expansionSound = defaults.data(forKey: Key.expansionSound).flatMap { try? JSONDecoder().decode(ExpansionSound.self, from: $0) } ?? .none
        agentStartedSound = defaults.data(forKey: Key.agentStartedSound).flatMap { try? JSONDecoder().decode(ExpansionSound.self, from: $0) } ?? .none
        agentStoppedSound = defaults.data(forKey: Key.agentStoppedSound).flatMap { try? JSONDecoder().decode(ExpansionSound.self, from: $0) } ?? .none
    }
}
