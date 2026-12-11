import AppKit
import Carbon.HIToolbox
import GhosttyKit
import UniformTypeIdentifiers

/// Runs `/usr/bin/ssh` in a libghostty surface, through the `SSHExec` helper. Nothing the session shows or types
/// is logged or stored.
@MainActor final class GhosttyTerminalHost: TerminalHost {
    private let surfaceView: GhosttySurfaceView?
    /// The surface in a `GhosttyScrollView`, or a label when it couldn't start.
    let view: NSView
    var focusView: NSView { surfaceView ?? view }
    /// Where the helper writes ssh's exit status, since login(1) reports 0 whatever happened.
    private let statusFile = FileManager.default.temporaryDirectory.appending(path: "xpnd-ssh-\(UUID().uuidString)")
    /// A local shell: no helper, no status file, no passwords; it ends (and its tab closes) when the shell exits.
    private let isLocal: Bool
    private var exited = false
    var onExit: ((Int32?) -> Void)?
    var onDropFiles: (([URL]) -> Void)?
    var onImage: ((URL) -> Void)?
    /// This tab's connection-sharing socket (`SSHUpload`): an ssh tab's own ssh, or one a shell tab runs for a pick,
    /// is its master. nil when the temporary folder's path is too long for one.
    private var sockets = SocketStage(current: SSHUpload.socketPath())
    private var controlSocket: String? { sockets.current }

    /// The user's login shell in `directory`; xpnd passes libghostty no command.
    init(directory: URL) {
        isLocal = true
        surfaceView = GhosttySurfaceView(runtime: .shared, command: nil, workingDirectory: directory.path, environment: [:])
        view = surfaceView.map { GhosttyScrollView(surfaceView: $0) } ?? Self.failureLabel()
        surfaceView?.onChildExited = { [weak self] in self?.finish(0) }
        if surfaceView == nil { DispatchQueue.main.async { [weak self] in self?.finish(nil) } }
        acceptDrops()
    }

    /// A shell tab's every ssh run gets its own socket, so a file opened in one run can't reach another's server.
    static func nextSocket(isLocal: Bool, current: String?) -> String? {
        isLocal ? SSHUpload.socketPath() : current
    }

    /// A socket in use and the one a pending `sharing` minted.
    @MainActor struct SocketStage {
        private(set) var current: String?
        private(set) var staged: String?
        init(current: String?) { self.current = current; staged = current }
        mutating func stage(isLocal: Bool) { staged = GhosttyTerminalHost.nextSocket(isLocal: isLocal, current: current) }
        mutating func commit() { current = staged }
    }

    func sharing(_ command: SSHCommand) -> SSHCommand {
        // Stages a shell tab's fresh socket; `run` installs it only if the line goes in, so a refused pick leaves the running ssh's socket alone.
        sockets.stage(isLocal: isLocal)
        return sockets.staged.map { SSHUpload.multiplexed(command, socket: $0) } ?? command
    }

    /// The socket while its ssh runs. ssh removes it when it ends; in a shell tab, ssh must also be what's running now.
    var uploadSocket: String? {
        guard let controlSocket, !exited, FileManager.default.fileExists(atPath: controlSocket),
              isLocal ? foregroundName == "ssh" : true else { return nil }
        return controlSocket
    }

    /// A drop uploads while the tab's ssh runs, and in a local shell otherwise pastes the files' paths.
    private func acceptDrops() {
        guard let scrollView = view as? GhosttyScrollView else { return }
        scrollView.acceptsFiles = { [weak self] in self.map { $0.uploadSocket != nil || $0.isLocalShell } ?? false }
        scrollView.onDropFiles = { [weak self] urls in
            guard let self else { return }
            if uploadSocket != nil { onDropFiles?(urls) } else if isLocalShell { paste(urls) }
        }
        surfaceView?.onPasteImage = { [weak self] pasteboard in
            guard let self, isLocalShell, let url = PastedImage.save(from: pasteboard) else { return false }
            paste([url])
            return true
        }
    }

    /// A shell on this Mac, not running ssh: a path from this Mac means something there.
    // shortcut: an ssh typed by hand has no shared socket, so it looks local and gets the Mac's paths; upgrade if asked
    private var isLocalShell: Bool { isLocal && !exited && uploadSocket == nil }

    /// Paths as one paste, quoted for a shell; Claude Code reads an image's path as the image (`[Image #1]`).
    private func paste(_ files: [URL]) {
        let files = Self.pastable(files)
        guard !files.isEmpty else { return }
        surfaceView?.paste(files.map { ShellQuote.quote($0.path) }.joined(separator: " "))
        for file in files where UTType(filenameExtension: file.pathExtension)?.conforms(to: .image) == true { onImage?(file) }
    }

    /// Files whose paths can go into a terminal: a control character (a newline, an escape that ends a bracketed
    /// paste) in a file or folder name would reach the shell's line editor as a key.
    static func pastable(_ files: [URL]) -> [URL] {
        files.filter { !$0.path.unicodeScalars.contains { $0.properties.generalCategory == .control } }
    }

    /// A local shell asks before it ends only when something runs in it; an ssh tab always asks.
    var needsCloseConfirmation: Bool {
        guard isLocal, !exited else { return !exited }
        return !Self.isIdleShell(foreground: foregroundName, shell: Self.loginShell)
    }

    /// Read once: each local tab asks every second. A `chsh` while xpnd runs is seen after a relaunch.
    private static let loginShell: String? = getpwuid(getuid())?.pointee.pw_shell.map { String(cString: $0) }

    var runningProgram: String? {
        guard isLocal, !exited, let process = Self.program(foreground: foregroundName, shell: Self.loginShell) else { return nil }
        return Self.programName(argv0: Self.argv0(of: foregroundPID), processName: process)
    }

    /// A process's argv[0], which `ps -c` shows the last part of.
    static func argv0(of pid: pid_t) -> String? {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = 0
        guard pid > 0, sysctl(&mib, 3, nil, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return nil }
        var buffer = [UInt8](repeating: 0, count: size)
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0 else { return nil }
        // argc, the executable's path, NULs, then argv[0].
        let bytes = buffer.prefix(size).dropFirst(MemoryLayout<Int32>.size)
        guard let pathEnd = bytes.firstIndex(of: 0) else { return nil }
        let name = String(decoding: bytes[pathEnd...].drop { $0 == 0 }.prefix { $0 != 0 }, as: UTF8.self)
        return name.isEmpty ? nil : name
    }

    /// The name a tab shows for a program: the last part of argv[0], as `ps -c` has it, when that is one plain word;
    /// else the process name. The process name alone is the executable file's, which for Claude Code is its version
    /// ("2.1.337"), for a Node tool `node`, and for make `gnumake`. For display and telling agents apart only: what
    /// a password or a socket depends on stays on the process name (`foregroundName`).
    static func programName(argv0: String?, processName: String) -> String {
        guard let argv0 else { return processName }
        let last = URL(filePath: argv0).lastPathComponent
        let name = last.hasPrefix("-") ? String(last.dropFirst()) : last // a login shell's
        let plain = !name.isEmpty && name.count <= 32
            && !name.unicodeScalars.contains { $0 == " " || $0.properties.generalCategory == .control }
        return plain ? name : processName
    }

    var workingDirectory: String? {
        guard isLocal, !exited else { return nil }
        return Self.workingDirectory(of: foregroundPID)
    }

    /// A process's current folder; nil for one that's gone or another user's (`sudo vim`).
    static func workingDirectory(of pid: pid_t) -> String? {
        var info = proc_vnodepathinfo()
        guard pid > 0, proc_pidinfo(pid, PROC_PIDVNODEPATHINFO, 0, &info, Int32(MemoryLayout<proc_vnodepathinfo>.size)) > 0 else { return nil }
        let path = withUnsafeBytes(of: &info.pvi_cdir.vip_path) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
        return path.isEmpty ? nil : path
    }

    /// What a shell tab's title shows in place of its folder: the foreground program, nil at the prompt or when unknown.
    static func program(foreground: String?, shell: String?) -> String? {
        guard let foreground, !isIdleShell(foreground: foreground, shell: shell) else { return nil }
        return foreground
    }

    /// A connection picked while this local shell sits at its prompt runs here, as if typed: the line is cleared
    /// first (⌃E ⌃U), so a half-typed command never runs with it.
    /// `installsSocket`: the line is a connection's, run after `sharing` staged its socket; anything else typed leaves
    /// the socket alone, so a refused pick's staged one is never installed.
    func run(_ line: String, installsSocket: Bool) -> Bool {
        guard isLocal, !exited, !needsCloseConfirmation, Self.mayRun(lastRun: lastRun, now: .now), let surfaceView else { return false }
        lastRun = .now
        if installsSocket { sockets.commit() }
        surfaceView.sendControl(UInt32(kVK_ANSI_E), "e")
        surfaceView.sendControl(UInt32(kVK_ANSI_U), "u")
        surfaceView.sendCommitted(text: line)
        surfaceView.sendReturn()
        return true
    }

    /// The last `run`: until ssh is in the foreground the shell still looks idle, so a second pick waits this out.
    private var lastRun: ContinuousClock.Instant?

    static func mayRun(lastRun: ContinuousClock.Instant?, now: ContinuousClock.Instant) -> Bool {
        guard let lastRun else { return true }
        return now - lastRun >= .seconds(2)
    }

    /// A shell tab takes a password only while ssh is its foreground job: after ssh ends, a local `sudo` or another
    /// login must not get this connection's password. An ssh tab is ssh itself.
    static func mayReceivePassword(isLocal: Bool, foreground: String?) -> Bool {
        !isLocal || foreground == "ssh"
    }

    private var foregroundPID: pid_t {
        surfaceView?.surface.map { pid_t(truncatingIfNeeded: ghostty_surface_foreground_pid($0)) } ?? 0
    }

    /// The name of the terminal's foreground process, nil when unknown.
    private var foregroundName: String? {
        let pid = foregroundPID
        var name = [CChar](repeating: 0, count: 256)
        let length = pid > 0 ? Int(proc_name(pid, &name, UInt32(name.count))) : 0
        return length > 0 ? String(decoding: name.prefix(length).map { UInt8(bitPattern: $0) }, as: UTF8.self) : nil
    }

    /// The terminal's foreground process is the user's shell itself (a login shell's name starts with "-").
    static func isIdleShell(foreground: String?, shell: String?) -> Bool {
        guard let foreground, let shell else { return false }
        let name = foreground.hasPrefix("-") ? String(foreground.dropFirst()) : foreground
        return name == URL(filePath: shell).lastPathComponent
    }

    /// `path` when it's an existing folder, else `home`.
    static func startDirectory(_ path: String?, home: URL, fileManager: FileManager = .default) -> URL {
        var isDirectory: ObjCBool = false
        guard let path, fileManager.fileExists(atPath: path, isDirectory: &isDirectory), isDirectory.boolValue else { return home }
        return URL(filePath: path, directoryHint: .isDirectory)
    }

    private static func failureLabel() -> NSView {
        let label = NSTextField(labelWithString: "The terminal couldn't start.")
        label.alignment = .center
        return label
    }

    /// `sharesLogin` false: the command rides another tab's socket (the shell below), so it gets none of its own.
    init(command: SSHCommand, sharesLogin: Bool = true) {
        isLocal = false
        if !sharesLogin { sockets = SocketStage(current: nil) }
        let command = sockets.current.map { SSHUpload.multiplexed(command, socket: $0) } ?? command
        var environment = SSHExec.environment(
            arguments: Array(command.arguments.dropFirst()), statusFile: statusFile,
            executable: Bundle.main.executablePath ?? CommandLine.arguments[0])
        // ssh sends LANG on; an app started by launchd usually has none.
        if ProcessInfo.processInfo.environment["LANG"] == nil {
            environment["LANG"] = Self.posixLocale(Locale.current.identifier)
        }
        surfaceView = GhosttySurfaceView(runtime: .shared, command: SSHExec.command, environment: environment)
        view = surfaceView.map { GhosttyScrollView(surfaceView: $0) } ?? Self.failureLabel()
        surfaceView?.onChildExited = { [weak self] in self?.childExited() }
        if surfaceView == nil { DispatchQueue.main.async { [weak self] in self?.finish(nil) } }
        acceptDrops()
    }

    deinit {
        // A tab that ended is removed without `terminate`; its surface still has to go.
        let view = UncheckedView(view: surfaceView)
        let file = statusFile
        DispatchQueue.main.async {
            view.view?.close()
            try? FileManager.default.removeItem(at: file)
        }
    }

    /// `ll_CC.UTF-8` from a Mac locale identifier. ssh sends LANG on, and a server rejects `zh-Hans_CN` or `es_419`
    /// ("setlocale: cannot change locale"), so a script or a region that isn't two letters falls back to en_US.
    static func posixLocale(_ identifier: String) -> String {
        let parts = identifier.split(separator: "@", maxSplits: 1)[0].split(separator: "_")
        let language = parts.first?.split(separator: "-").first ?? ""
        let region = parts.count > 1 ? parts[parts.count - 1] : ""
        let ok = (2...3).contains(language.count) && language.allSatisfy { $0.isASCII && $0.isLowercase }
            && region.count == 2 && region.allSatisfy { $0.isASCII && $0.isUppercase }
        return ok ? "\(language)_\(region).UTF-8" : "en_US.UTF-8"
    }

    func terminate() {
        surfaceView?.close()
        try? FileManager.default.removeItem(at: statusFile)
    }

    func apply(_ settings: BuiltInTerminalSettings) { GhosttyRuntime.shared.apply(settings) }

    private func childExited() {
        let status = SSHExec.status(from: try? String(contentsOf: statusFile, encoding: .utf8))
        try? FileManager.default.removeItem(at: statusFile)
        finish(status)
    }

    private func finish(_ status: Int32?) {
        guard !exited else { return }
        exited = true
        onExit?(status)
    }

    var terminalTitle: String? { exited ? nil : surfaceView?.title }
    var lastInput: ContinuousClock.Instant? { surfaceView?.lastKeyDown }
    var lastClick: ContinuousClock.Instant? { surfaceView?.lastMouseDown }

    /// Only a hash of the text leaves here: nothing the screen shows is kept.
    func screenSnapshot() -> ScreenSnapshot? {
        guard !exited, let surface = surfaceView?.surface else { return nil }
        let size = ghostty_surface_size(surface)
        guard size.rows > 0, let text = Self.screenText(surface, columns: Int(size.columns), throughRow: Int(size.rows) - 1) else { return nil }
        return ScreenSnapshot(columns: Int(size.columns), rows: Int(size.rows), digest: text.hashValue)
    }

    /// The screen above and including the prompt a password last went to, so one prompt never gets two.
    private var lastPasswordScreen: String?

    func sendPassword(_ password: String, onlyFor host: String?) -> Bool {
        guard Self.mayReceivePassword(isLocal: isLocal, foreground: foregroundName),
              let surfaceView, let surface = surfaceView.surface,
              let screen = Self.screenToCursor(surface, padding: Double(GhosttyRuntime.shared.settings.padding)),
              screen != lastPasswordScreen,
              let line = screen.split(separator: "\n", omittingEmptySubsequences: false).last,
              Self.isPasswordPrompt(String(line)),
              host.map({ Self.promptHost(String(line))?.lowercased() == $0.lowercased() }) ?? true else { return false }
        lastPasswordScreen = screen
        surfaceView.sendCommitted(text: password)
        surfaceView.sendReturn()
        return true
    }

    /// The active screen's text from the top to the end of the cursor's row, which ends it.
    private static func screenToCursor(_ surface: ghostty_surface_t, padding: Double) -> String? {
        var x = 0.0, y = 0.0, width = 0.0, height = 0.0
        ghostty_surface_ime_point(surface, &x, &y, &width, &height)
        let size = ghostty_surface_size(surface)
        guard let row = cursorRow(imeBottom: y, cellHeight: height, padding: padding), row < Int(size.rows) else { return nil }
        return screenText(surface, columns: Int(size.columns), throughRow: row)
    }

    /// The active screen's text from the top to the end of `row`.
    private static func screenText(_ surface: ghostty_surface_t, columns: Int, throughRow row: Int) -> String? {
        let selection = ghostty_selection_s(
            top_left: ghostty_point_s(tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_TOP_LEFT, x: 0, y: 0),
            bottom_right: ghostty_point_s(
                tag: GHOSTTY_POINT_ACTIVE, coord: GHOSTTY_POINT_COORD_EXACT,
                x: UInt32(max(columns - 1, 0)), y: UInt32(row)),
            rectangle: false)
        var text = ghostty_text_s()
        guard ghostty_surface_read_text(surface, selection, &text) else { return nil }
        defer { ghostty_surface_free_text(surface, &text) }
        return String(cString: text.text)
    }

    /// libghostty gives the cursor as the IME point: the bottom of its cell, in points, below `padding` (unbalanced).
    static func cursorRow(imeBottom: Double, cellHeight: Double, padding: Double) -> Int? {
        guard cellHeight > 0 else { return nil }
        let row = Int(((imeBottom - padding) / cellHeight).rounded()) - 1
        return row >= 0 ? row : nil
    }

    /// "[sudo] password for jesse:", "jesse@host's password:", "Password:", and the same in the languages sudo and
    /// PAM speak (LANG goes to the server). Anything else (a shell prompt above all) would run the password as a
    /// command and keep it in the shell's history.
    static func isPasswordPrompt(_ line: String) -> Bool {
        let line = line.trimmingCharacters(in: .whitespaces).lowercased()
        return (line.hasSuffix(":") || line.hasSuffix("：")) && passwordWords.contains { line.contains($0) }
    }

    /// The host OpenSSH names in its prompt: `user@host's password:` or `(user@host) Password:`; nil for none.
    static func promptHost(_ line: String) -> String? {
        guard let match = line.firstMatch(of: /@([^\s'()@]+)(?:'s |\) )/) else { return nil }
        return String(match.1)
    }

    private static let passwordWords = [
        "password", "passwort", "mot de passe", "contraseña", "senha", "wachtwoord", "lösenord", "adgangskode",
        "passord", "salasana", "hasło", "heslo", "parola", "jelszó", "пароль", "κωδικός", "パスワード", "密码", "密碼", "암호",
    ]
}

/// The surface view, for the main-queue cleanup in `deinit`.
private struct UncheckedView: @unchecked Sendable { let view: GhosttySurfaceView? }
