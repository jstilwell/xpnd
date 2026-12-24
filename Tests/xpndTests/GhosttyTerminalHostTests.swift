import Foundation
import Testing
@testable import xpnd

@MainActor struct GhosttyTerminalHostTests {
    @Test func posixLocale() {
        // Servers reject a script or a numeric region.
        #expect(GhosttyTerminalHost.posixLocale("zh-Hans_CN") == "zh_CN.UTF-8")
        #expect(GhosttyTerminalHost.posixLocale("de_DE") == "de_DE.UTF-8")
        #expect(GhosttyTerminalHost.posixLocale("es_419") == "en_US.UTF-8")
        #expect(GhosttyTerminalHost.posixLocale("en") == "en_US.UTF-8")
        #expect(GhosttyTerminalHost.posixLocale("en_US@rg=gbzzzz") == "en_US.UTF-8")
    }

    @Test func droppedPathsWithAControlCharacterAreSkipped() {
        let shot = URL(filePath: "/Users/someone/Desktop/Screenshot 2026-12-11 at 7.23.01\u{202F}AM.png")
        let files = [shot, URL(filePath: "/tmp/a\nrm -rf ~.png"), URL(filePath: "/tmp/b\u{1B}[201~.png"), URL(filePath: "/tmp/c\u{9B}.png")]
        #expect(GhosttyTerminalHost.pastable(files) == [shot])
    }

    @Test func startDirectoryFallsBackToHome() throws {
        let home = URL(filePath: "/Users/someone")
        let dir = FileManager.default.temporaryDirectory
        #expect(GhosttyTerminalHost.startDirectory(nil, home: home) == home)
        #expect(GhosttyTerminalHost.startDirectory(dir.path, home: home).standardizedFileURL == dir.standardizedFileURL)
        #expect(GhosttyTerminalHost.startDirectory("/no/such/folder", home: home) == home)
        let file = dir.appending(path: "xpnd-start-\(UUID())")
        try Data().write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(GhosttyTerminalHost.startDirectory(file.path, home: home) == home)
    }

    @Test func aShellTabTakesAPasswordOnlyWhileSSHRunsInIt() {
        #expect(GhosttyTerminalHost.mayReceivePassword(isLocal: false, foreground: nil))
        #expect(GhosttyTerminalHost.mayReceivePassword(isLocal: true, foreground: "ssh"))
        #expect(!GhosttyTerminalHost.mayReceivePassword(isLocal: true, foreground: "sudo"))
        #expect(!GhosttyTerminalHost.mayReceivePassword(isLocal: true, foreground: "zsh"))
        #expect(!GhosttyTerminalHost.mayReceivePassword(isLocal: true, foreground: nil))
    }

    @Test func localSharingMintsFreshSocket() {
        let first = GhosttyTerminalHost.nextSocket(isLocal: true, current: nil)
        let second = GhosttyTerminalHost.nextSocket(isLocal: true, current: first)
        #expect(first != nil && first != second)
        #expect(GhosttyTerminalHost.nextSocket(isLocal: false, current: first) == first)
    }

    @Test func aRefusedRunKeepsTheRunningSocket() {
        var sockets = GhosttyTerminalHost.SocketStage(current: "/tmp/a.sock")
        sockets.stage(isLocal: true) // sharing, then run refuses: no commit
        #expect(sockets.staged != "/tmp/a.sock")
        #expect(sockets.current == "/tmp/a.sock")
        sockets.stage(isLocal: true)
        let next = sockets.staged
        sockets.commit()
        #expect(sockets.current == next)
    }

    @Test func aShellTakesOneLineAtATime() {
        let now = ContinuousClock.now
        #expect(GhosttyTerminalHost.mayRun(lastRun: nil, now: now))
        #expect(!GhosttyTerminalHost.mayRun(lastRun: now - .milliseconds(500), now: now))
        #expect(GhosttyTerminalHost.mayRun(lastRun: now - .seconds(3), now: now))
    }

    @Test func aShellAtItsPromptIsIdle() {
        #expect(GhosttyTerminalHost.isIdleShell(foreground: "zsh", shell: "/bin/zsh"))
        #expect(GhosttyTerminalHost.isIdleShell(foreground: "-zsh", shell: "/bin/zsh"))
        #expect(GhosttyTerminalHost.isIdleShell(foreground: "fish", shell: "/opt/homebrew/bin/fish"))
        #expect(!GhosttyTerminalHost.isIdleShell(foreground: "vim", shell: "/bin/zsh"))
        #expect(!GhosttyTerminalHost.isIdleShell(foreground: "ssh", shell: "/bin/zsh"))
        // Unknown: ask, rather than end a job silently.
        #expect(!GhosttyTerminalHost.isIdleShell(foreground: nil, shell: "/bin/zsh"))
        #expect(!GhosttyTerminalHost.isIdleShell(foreground: "zsh", shell: nil))
    }

    @Test func aProcessesFolderIsRead() {
        let here = URL(filePath: FileManager.default.currentDirectoryPath).resolvingSymlinksInPath().path
        #expect(GhosttyTerminalHost.workingDirectory(of: getpid()).map { URL(filePath: $0).resolvingSymlinksInPath().path } == here)
        #expect(GhosttyTerminalHost.workingDirectory(of: 0) == nil)
        #expect(GhosttyTerminalHost.workingDirectory(of: 1) == nil) // launchd is root's
    }

    @Test func aProgramIsNamedAsPsNamesIt() {
        // Claude Code's executable file is named for its version; it runs as "claude".
        #expect(GhosttyTerminalHost.programName(argv0: "claude", processName: "2.1.337") == "claude")
        #expect(GhosttyTerminalHost.programName(argv0: "/usr/bin/make", processName: "gnumake") == "make")
        #expect(GhosttyTerminalHost.programName(argv0: "-zsh", processName: "zsh") == "zsh")
        // Unreadable (another user's process), or a title a daemon wrote over its arguments.
        #expect(GhosttyTerminalHost.programName(argv0: nil, processName: "vim") == "vim")
        #expect(GhosttyTerminalHost.programName(argv0: "nginx: master process", processName: "nginx") == "nginx")
        #expect(GhosttyTerminalHost.programName(argv0: "a\u{1B}[31m", processName: "a") == "a")
        #expect(GhosttyTerminalHost.programName(argv0: String(repeating: "x", count: 40), processName: "x") == "x")
        // This process's own, read the way a tab's program is.
        let own = GhosttyTerminalHost.argv0(of: getpid())
        #expect(own == CommandLine.arguments.first)
        #expect(GhosttyTerminalHost.argv0(of: 0) == nil)
        #expect(GhosttyTerminalHost.argv0(of: 1) == nil) // launchd is root's
    }

    @Test func aTabIsTitledForAProgramNotItsShell() {
        #expect(GhosttyTerminalHost.program(foreground: "vim", shell: "/bin/zsh") == "vim")
        #expect(GhosttyTerminalHost.program(foreground: "-zsh", shell: "/bin/zsh") == nil)
        #expect(GhosttyTerminalHost.program(foreground: nil, shell: "/bin/zsh") == nil)
    }

    @Test func cursorRowFromIMEPoint() {
        // 4 pt padding, 16 pt cells: row 0's bottom is at 20, row 2's at 52.
        #expect(GhosttyTerminalHost.cursorRow(imeBottom: 20, cellHeight: 16, padding: 4) == 0)
        #expect(GhosttyTerminalHost.cursorRow(imeBottom: 52, cellHeight: 16, padding: 4) == 2)
        #expect(GhosttyTerminalHost.cursorRow(imeBottom: 52.4, cellHeight: 16, padding: 4) == 2)
        #expect(GhosttyTerminalHost.cursorRow(imeBottom: 0, cellHeight: 16, padding: 4) == nil)
        #expect(GhosttyTerminalHost.cursorRow(imeBottom: 52, cellHeight: 0, padding: 4) == nil)
    }

    @Test func sshArgumentsSurviveTheEnvironmentUnchanged() throws {
        // Spaces, quotes and shell syntax stay single arguments: they never meet a shell.
        let args = ["-o", "ProxyCommand=ssh -W %h:%p 'jump host'", "-l", "a b", "host; rm -rf ~", "$(id)"]
        let env = SSHExec.environment(arguments: args, statusFile: URL(filePath: "/tmp/s"), executable: "/A/xpnd")
        #expect(SSHExec.arguments(from: env) == args)
        #expect(env[SSHExec.statusKey] == "/tmp/s" && env[SSHExec.executableKey] == "/A/xpnd")
        #expect(SSHExec.arguments(from: [:]) == nil)
        #expect(SSHExec.arguments(from: [SSHExec.argumentsKey: "not json"]) == nil)
        // The one string Ghostty's shell sees is fixed.
        #expect(SSHExec.command == "\"$XPND_EXEC\" --ssh-exec")
    }

    @Test func exitStatusRoundTrip() {
        #expect(SSHExec.statusText(255 << 8) == "255")
        #expect(SSHExec.statusText(0) == "0")
        #expect(SSHExec.statusText(9) == "signal") // killed by SIGKILL
        #expect(SSHExec.status(from: "255") == 255)
        #expect(SSHExec.status(from: "0\n") == 0)
        #expect(SSHExec.status(from: "signal") == nil)
        #expect(SSHExec.status(from: nil) == nil)
    }

    @Test func configDeniesClipboardReadsLast() {
        var s = BuiltInTerminalSettings.standard
        s.fontName = "Menlo"
        let lines = s.ghosttyConfig(dark: true, themes: [], noTheme: "/none").split(separator: "\n").map(String.init)
        #expect(lines.contains("font-family = Menlo"))
        #expect(lines.contains("clipboard-read = deny") && lines.contains("term = xterm-256color"))
        // A later line wins, so nothing from the settings can come after the fixed lines.
        let fixed = BuiltInTerminalSettings.fixedGhosttyConfig(padding: s.padding)
        #expect(Array(lines.suffix(fixed.count)) == fixed)
    }

    /// The Appearance pane's button: every setting it doesn't show stays as it was.
    @Test func defaultLookKeepsHowTheTerminalBehaves() {
        var s = BuiltInTerminalSettings.standard
        s.scrollback = 5; s.optionAsAlt = .left; s.copiesSelection = false; s.hideMouseWhileTyping = true
        s.pasteProtection = false; s.showPastedImages = false; s.startDirectory = "/tmp"; s.openAtLaunch = false
        s.connectsInNewTab = false; s.confirmsClose = false
        let behavior = s
        #expect(s.withDefaultLook() == s)
        s.fontName = "Menlo"; s.fontSize = 20; s.scheme = .dark; s.cursor = .bar; s.cursorBlinks = false
        s.lightTheme = "Nord"; s.darkTheme = "Nord"; s.ligatures = false; s.fontThicken = true; s.lineHeight = 120; s.padding = 10
        #expect(s.withDefaultLook() == behavior)
    }

    @Test func theSchemeSettingWinsOverTheSystems() {
        var s = BuiltInTerminalSettings.standard
        #expect(s.isDark(system: true) && !s.isDark(system: false))
        s.scheme = .dark
        #expect(s.isDark(system: false))
        s.scheme = .light
        #expect(!s.isDark(system: true))
    }

    @Test func configLeavesOutValuesThatWouldAddLines() {
        var s = BuiltInTerminalSettings.standard
        s.fontName = "Menlo\nclipboard-read = allow"
        s.darkTheme = "Nord\nclipboard-read = allow"
        let text = s.ghosttyConfig(dark: true, themes: ["Nord", s.darkTheme!], noTheme: "/none")
        #expect(!text.contains("clipboard-read = allow"))
        #expect(!text.contains("Menlo"))
        #expect(!text.contains("theme ="))
    }

    @Test func configThemesAndColors() {
        var s = BuiltInTerminalSettings.standard
        s.darkTheme = "Nord"
        s.lightTheme = "Missing"
        #expect(s.ghosttyConfig(dark: true, themes: ["Nord"], noTheme: "/none").contains("theme = light:/none-light,dark:Nord\n"))
        // A theme that isn't bundled falls back to plain colors.
        let light = s.ghosttyConfig(dark: false, themes: ["Nord"], noTheme: "/none")
        #expect(light.contains("theme = light:/none-light,dark:/none-dark\n") && light.contains("background = #ffffff"))
        s.scheme = .dark
        #expect(s.ghosttyConfig(dark: false, themes: ["Nord"], noTheme: "/none").contains("theme = light:/none-light,dark:Nord\n"))
        s.ligatures = false; s.optionAsAlt = .left; s.copiesSelection = false; s.lineHeight = 110
        let text = s.ghosttyConfig(dark: true, themes: [], noTheme: "/none")
        #expect(text.contains("font-feature = -calt\n") && text.contains("macos-option-as-alt = left\n"))
        #expect(text.contains("copy-on-select = false\n") && text.contains("adjust-cell-height = 10%\n"))
        let standard = BuiltInTerminalSettings.standard.ghosttyConfig(dark: true, themes: [], noTheme: "/none")
        #expect(!standard.contains("macos-option-as-alt") && standard.contains("copy-on-select = clipboard\n"))
    }
}

struct GhosttyThemeTests {
    @Test func parsesAThemeFile() throws {
        let text = "palette = 0=#45475a\npalette = 15=#a6adc8\npalette = 16=#ffffff\nbackground = #1e1e2e\nforeground = #cdd6f4\ncursor-color = #f5e0dc\n"
        let theme = try #require(GhosttyTheme(parsing: text))
        #expect(theme.background == 0x1E1E2E && theme.foreground == 0xCDD6F4 && theme.cursor == 0xF5E0DC)
        #expect(theme.palette.count == 16 && theme.palette[0] == 0x45475A && theme.palette[15] == 0xA6ADC8)
        #expect(theme.isDark && !GhosttyTheme.plain(dark: false).isDark)
        #expect(GhosttyTheme(parsing: "palette = 0=#000000\nbackground = nope\nforeground = #ffffff") == nil)
    }
}
