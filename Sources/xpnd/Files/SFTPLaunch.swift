import Darwin
import Foundation

/// ssh over a tab's connection-sharing socket: never a login of its own, and the remote commands are fixed strings.
enum SFTPLaunch {
    static let ssh = URL(filePath: "/usr/bin/ssh")
    static let sudoPrompt = "xpnd-sudo-prompt:"
    static let readyMarker = "xpnd-sftp-ready\n"

    static let rootCommand = #"sudo -k -S -p 'xpnd-sudo-prompt:' /bin/sh -c 'for p in /usr/lib/openssh/sftp-server /usr/libexec/openssh/sftp-server /usr/libexec/sftp-server /usr/lib/ssh/sftp-server; do if [ -x "$p" ]; then printf "xpnd-sftp-ready\n"; exec "$p"; fi; done; echo "xpnd: no sftp-server" >&2; exit 127'"#

    static let shellFolderCommand = #"/bin/sh -c 'p=$$; while [ "$p" -gt 1 ]; do case "$(cat /proc/$p/comm 2>/dev/null)" in sshd*) break;; esac; p=$(ps -o ppid= -p "$p" | tr -d " "); [ -n "$p" ] || exit 0; done; [ "$p" -gt 1 ] || exit 0; for s in $(ps -o pid=,tty= --ppid "$p" | awk "\$2 != \"?\" {print \$1}"); do best=$(readlink "/proc/$s/cwd" 2>/dev/null); c=$s; while c=$(ps -o pid= --ppid "$c" | head -n 1 | tr -d " "); [ -n "$c" ]; do d=$(readlink "/proc/$c/cwd" 2>/dev/null) && best=$d; done; [ -n "$best" ] && printf "%s\0" "$best"; done'"#

    static func base(socket: String) -> [String] {
        SSHUpload.socketOptions(socket: socket) + ["-T"]
    }

    static func userArguments(socket: String) -> [String] { base(socket: socket) + ["-s", "xpnd", "sftp"] }
    /// `--` before the host, so ssh parses nothing after it.
    static func rootArguments(socket: String) -> [String] { base(socket: socket) + ["--", "xpnd", rootCommand] }
    static func shellFolderArguments(socket: String) -> [String] { base(socket: socket) + ["--", "xpnd", shellFolderCommand] }

    /// The first NUL-ended field, when it is an absolute path with no control characters.
    static func shellFolder(from output: Data) -> String? {
        guard let end = output.firstIndex(of: 0) else { return nil }
        let field = String(decoding: output[output.startIndex ..< end], as: UTF8.self)
        guard field.hasPrefix("/"), !field.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
            return nil
        }
        return field
    }
}

/// Reads `rootCommand`'s start: sudo's prompt on stderr, then the ready marker on stdout.
struct SudoHandshake {
    enum Step: Equatable { case waiting, sendPassword, ready(pending: Data), failed(String) }

    private static let prompt = Data(SFTPLaunch.sudoPrompt.utf8)
    private static let marker = Data(SFTPLaunch.readyMarker.utf8)
    private static let failures: [(String, String)] = [
        ("requiretty", "This server's sudo needs a terminal."),
        ("must have a tty", "This server's sudo needs a terminal."),
        ("xpnd: no sftp-server", "No sftp-server on the server."),
        ("incorrect password attempt", "The sudo password was refused."), // passwd_tries=1: no second prompt
    ]
    private var err = Data()
    private var out = Data()
    private var prompts = 0
    private var asked = false

    mutating func stderr(_ bytes: Data) -> Step {
        err += bytes
        for (needle, message) in Self.failures where err.range(of: Data(needle.utf8)) != nil { return .failed(message) }
        while let found = err.range(of: Self.prompt) {
            prompts += 1
            err = Data(err[found.upperBound...])
        }
        err = Data(err.suffix(64)) // enough to hold a needle split across chunks
        if prompts > 1 { return .failed("The sudo password was refused.") }
        if prompts == 1, !asked { asked = true; return .sendPassword }
        return .waiting
    }

    mutating func stdout(_ bytes: Data) -> Step {
        out += bytes
        guard let found = out.range(of: Self.marker) else {
            out = Data(out.suffix(Self.marker.count - 1))
            return .waiting
        }
        return .ready(pending: Data(out[found.upperBound...]))
    }
}

enum SFTPConnector {
    static func connect(
        executable: URL, arguments: [String], asRoot: Bool, password: @escaping @Sendable () async -> String?,
        readyTimeout: Duration = .seconds(15)
    ) async throws(SFTPError) -> SFTPClient {
        let process = try SFTPProcess(executable: executable, arguments: arguments)
        do {
            let pending = if asRoot { try await handshake(process, password: password, readyTimeout: readyTimeout) } else { Data() }
            return try await SFTPClient(transport: process, pending: pending)
        } catch {
            process.close()
            throw error
        }
    }

    /// One stdout loop that stops at the marker, so `SFTPClient` gets every byte after it; stderr is watched alongside.
    private static func handshake(
        _ process: SFTPProcess, password: @escaping @Sendable () async -> String?, readyTimeout: Duration
    ) async throws(SFTPError) -> Data {
        let state = HandshakeState(process: process, timeout: readyTimeout)
        state.arm() // from launch until a prompt comes
        let watcher = Task {
            while true {
                let bytes = await process.readStderr()
                guard !bytes.isEmpty else { return }
                switch state.stderr(bytes) {
                case .sendPassword:
                    state.disarm() // Touch ID or 1Password may take a while; that isn't sudo's time
                    guard let secret = await password() else { return state.fail("No sudo password set") }
                    guard !Task.isCancelled else { return }
                    // sudo -S reads one line; anything after a newline would reach sftp-server as protocol bytes.
                    guard !secret.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                        return state.fail("The sudo password has a character that can't be sent.")
                    }
                    // shortcut: the String and the Data passed to write aren't ours to zero, if Swift gains a wipeable string type
                    var line = Array(secret.utf8) + [0x0A]
                    try? await process.write(Data(line)) // a dead process shows up as stdout's EOF
                    line.withUnsafeMutableBytes { _ = memset_s($0.baseAddress, $0.count, 0, $0.count) }
                    state.arm()
                case .failed(let message): return state.fail(message)
                case .waiting, .ready: continue
                }
            }
        }
        defer {
            watcher.cancel()
            state.finish()
            process.stopReadingStderr() // ends the watcher's pending read; stderrTail still fills
        }
        return try await withTaskCancellationHandler { () async throws(SFTPError) -> Data in
            while true {
                let bytes = try await process.read()
                if bytes.isEmpty {
                    if let failure = state.failure { throw .sudo(failure) }
                    await process.stderrEnd(within: .milliseconds(500))
                    if let failure = state.failure { throw .sudo(failure) }
                    // 255 is ssh's own status: the login went, and sudo may be fine.
                    let reason = endReason(process), status = await process.exitStatus(within: .milliseconds(500))
                    throw status == 255 || reason.isEmpty ? .closed(reason) : .sudo(reason)
                }
                switch state.stdout(bytes) {
                case .ready(let pending): return pending
                case .failed(let message): throw .sudo(message)
                case .waiting, .sendPassword: continue
                }
            }
        } onCancel: { state.fail("Cancelled.") }
    }

    /// stdout can end before the watcher reads stderr's last chunk, so the reason comes from the whole tail.
    private static func endReason(_ process: SFTPProcess) -> String {
        var probe = SudoHandshake()
        if case .failed(let message) = probe.stderr(Data(process.stderrTail.utf8)) { return message }
        return process.stderrLastLine.replacingOccurrences(of: SFTPLaunch.sudoPrompt, with: "")
    }
}

/// What the stdout and stderr loops and the timer share. The first outcome wins.
private final class HandshakeState: @unchecked Sendable {
    private let lock = NSLock()
    private let process: SFTPProcess
    private let timeout: Duration
    private var steps = SudoHandshake()
    private var done = false
    private var failed: String?
    private var timer: Task<Void, Never>?

    init(process: SFTPProcess, timeout: Duration) {
        self.process = process
        self.timeout = timeout
    }

    var failure: String? { lock.withLock { failed } }

    func arm() {
        lock.withLock {
            timer?.cancel()
            guard !done else { return }
            timer = Task { [self, timeout] in
                do { try await Task.sleep(for: timeout) } catch { return }
                fail("sudo didn't finish starting the file server.")
            }
        }
    }

    func disarm() { lock.withLock { timer?.cancel() } }

    func finish() {
        lock.withLock {
            done = true
            timer?.cancel()
        }
    }

    func stderr(_ bytes: Data) -> SudoHandshake.Step { lock.withLock { done ? .waiting : steps.stderr(bytes) } }

    func stdout(_ bytes: Data) -> SudoHandshake.Step {
        lock.withLock {
            if let failed { return .failed(failed) }
            let step = steps.stdout(bytes)
            if case .ready = step { done = true; timer?.cancel() }
            return step
        }
    }

    /// Closes the process and wakes the stdout loop, which reports `message`.
    func fail(_ message: String) {
        let first = lock.withLock { () -> Bool in
            guard !done else { return false }
            done = true
            failed = message
            timer?.cancel()
            return true
        }
        guard first else { return }
        process.close() // stops stdout for good, so a read that hasn't started yet ends too
    }
}
