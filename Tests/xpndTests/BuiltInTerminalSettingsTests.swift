import Foundation
import Testing
@testable import xpnd

struct BuiltInTerminalSettingsTests {
    @Test func standardDefaults() {
        let s = BuiltInTerminalSettings.standard
        #expect(s.fontName == nil && s.fontSize == 13 && s.scheme == .system && s.cursor == .block && s.cursorBlinks && s.scrollback == 10_000)
    }

    @Test func roundTripsThroughJSON() throws {
        var s = BuiltInTerminalSettings.standard
        s.fontName = "Menlo"; s.scheme = .dark; s.cursor = .bar; s.cursorBlinks = false; s.scrollback = 2000
        let data = try JSONEncoder().encode(s)
        #expect(try JSONDecoder().decode(BuiltInTerminalSettings.self, from: data) == s)
    }

    @Test func olderStoredSettingsDecodeWithNewDefaults() throws {
        let old = #"{"fontName":"Menlo","fontSize":15,"scheme":"dark","cursor":"bar","cursorBlinks":false,"scrollback":2000}"#
        let s = try JSONDecoder().decode(BuiltInTerminalSettings.self, from: Data(old.utf8))
        #expect(s.fontName == "Menlo" && s.fontSize == 15 && s.scheme == .dark && s.cursor == .bar && s.scrollback == 2000)
        #expect(s.ligatures && s.lineHeight == 100 && s.optionAsAlt == .automatic && s.pasteProtection && s.darkTheme == nil)
        #expect(s.openAtLaunch && s.startDirectory == nil && s.connectsInNewTab && s.showPastedImages && s.confirmsClose)
    }

    @Test func oldConnectInCurrentTabIsIgnored() throws {
        let old = #"{"fontSize":13,"scheme":"system","cursor":"block","cursorBlinks":true,"scrollback":10000,"connectInCurrentTab":true}"#
        #expect(try JSONDecoder().decode(BuiltInTerminalSettings.self, from: Data(old.utf8)).connectsInNewTab)
        var s = BuiltInTerminalSettings.standard
        s.connectsInNewTab = false
        s.confirmsClose = false
        #expect(try JSONDecoder().decode(BuiltInTerminalSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    /// Every stored value has the old key's false, chosen or not, so it can't be told from the old default.
    @Test func oldCopyOnSelectIsIgnored() throws {
        let old = #"{"fontSize":13,"copyOnSelect":false}"#
        #expect(try JSONDecoder().decode(BuiltInTerminalSettings.self, from: Data(old.utf8)).copiesSelection)
        var s = BuiltInTerminalSettings.standard
        s.copiesSelection = false
        #expect(try JSONDecoder().decode(BuiltInTerminalSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    @Test func startFolderAndLaunchTabRoundTrip() throws {
        var s = BuiltInTerminalSettings.standard
        s.startDirectory = "/tmp"
        s.openAtLaunch = false
        #expect(try JSONDecoder().decode(BuiltInTerminalSettings.self, from: JSONEncoder().encode(s)) == s)
    }

    @MainActor @Test func startFolderLabel() {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        #expect(TerminalSettingsView.folderLabel(nil) == "Home")
        #expect(TerminalSettingsView.folderLabel(home) == "Home")
        #expect(TerminalSettingsView.folderLabel(home + "/code") == "~/code")
        #expect(TerminalSettingsView.folderLabel(home + "x/code") == home + "x/code")
        #expect(TerminalSettingsView.folderLabel("/tmp") == "/tmp")
    }

    @MainActor @Test func sidebarModePersists() {
        let defaults = UserDefaults(suiteName: "sidebar-mode-\(UUID())")!
        #expect(AppSettings(defaults: defaults).sidebarMode == .always)
        AppSettings(defaults: defaults).sidebarMode = .hover
        #expect(AppSettings(defaults: defaults).sidebarMode == .hover)
    }

    @MainActor @Test func appSettingsPersists() {
        let defaults = UserDefaults(suiteName: "BuiltInTerminalSettingsTests-\(UUID())")!
        let settings = AppSettings(defaults: defaults)
        #expect(settings.builtInTerminal == .standard)
        settings.builtInTerminal.fontSize = 15
        #expect(AppSettings(defaults: defaults).builtInTerminal.fontSize == 15)
        #expect(settings.agentStoppedSound == .none && settings.agentStartedSound == .none)
        settings.agentStoppedSound = .system("Glass")
        settings.agentStartedSound = .file("/tmp/start.aiff")
        let reread = AppSettings(defaults: defaults)
        #expect(reread.agentStoppedSound == .system("Glass") && reread.agentStartedSound == .file("/tmp/start.aiff"))
    }
}
