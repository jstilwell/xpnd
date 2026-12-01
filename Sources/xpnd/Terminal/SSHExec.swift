import Darwin
import Foundation

/// How a built-in tab runs ssh. libghostty runs every command as `/usr/bin/login -flp <user> /bin/bash --noprofile
/// --norc -c "exec -l <command>"`, so the command is a shell string, and login(1) exits 0 whatever its child did.
/// The command is therefore a fixed string, `exec -l "$XPND_EXEC" --ssh-exec`, which runs this app's own binary;
/// the ssh arguments travel in the environment as JSON and never meet a shell. The helper runs `/usr/bin/ssh`
/// as its child, waits, and writes the exit status to a file the tab reads when the process ends.
enum SSHExec {
    static let flag = "--ssh-exec"
    static let executableKey = "XPND_EXEC"
    static let argumentsKey = "XPND_SSH_ARGS"
    static let statusKey = "XPND_SSH_STATUS"
    /// Constant: the only shell xpnd hands Ghostty. Bash expands the quoted variable as one word.
    static let command = "\"$\(executableKey)\" \(flag)"

    /// The variables a tab's surface gets, besides the locale.
    static func environment(arguments: [String], statusFile: URL, executable: String) -> [String: String] {
        let json = (try? JSONEncoder().encode(arguments)).flatMap { String(data: $0, encoding: .utf8) } ?? "[]"
        return [executableKey: executable, argumentsKey: json, statusKey: statusFile.path]
    }

    /// The ssh arguments (without `ssh` itself) from the environment; nil when they're missing or malformed.
    static func arguments(from environment: [String: String]) -> [String]? {
        guard let json = environment[argumentsKey]?.data(using: .utf8),
              let args = try? JSONDecoder().decode([String].self, from: json) else { return nil }
        return args
    }

    /// What the helper writes: the exit code, or "signal".
    static func statusText(_ waitStatus: Int32) -> String {
        let signal = waitStatus & 0x7f
        return signal == 0 ? String((waitStatus >> 8) & 0xff) : "signal"
    }

    /// What the tab reads back: nil for a signal or no file.
    static func status(from text: String?) -> Int32? {
        text.flatMap { Int32($0.trimmingCharacters(in: .whitespacesAndNewlines)) }
    }

    /// Called from main.swift before anything else when the app is started with `flag`. Never returns.
    static func runHelper() -> Never {
        let env = ProcessInfo.processInfo.environment
        let statusPath = env[statusKey]
        for key in [executableKey, argumentsKey, statusKey] { unsetenv(key) }
        guard let args = arguments(from: env) else {
            FileHandle.standardError.write(Data("xpnd: missing ssh arguments\n".utf8))
            exit(255)
        }
        // login(1) printed "Last login: … on ttys004" (and "You have new mail."): this Mac's, not the server's.
        if isatty(STDOUT_FILENO) != 0 { FileHandle.standardOutput.write(Data("\u{1B}[H\u{1B}[2J\u{1B}[3J".utf8)) }
        // The terminal's Ctrl-C and Ctrl-Z reach the whole foreground group: they are ssh's, not the helper's.
        signal(SIGINT, SIG_IGN); signal(SIGQUIT, SIG_IGN); signal(SIGTSTP, SIG_IGN)
        var attributes: posix_spawnattr_t?
        posix_spawnattr_init(&attributes)
        var defaults = sigset_t()
        sigemptyset(&defaults)
        for sig in [SIGINT, SIGQUIT, SIGTSTP, SIGHUP, SIGTERM] { sigaddset(&defaults, sig) }
        posix_spawnattr_setsigdefault(&attributes, &defaults)
        posix_spawnattr_setflags(&attributes, Int16(POSIX_SPAWN_SETSIGDEF))
        let argv = (["ssh"] + args).map { strdup($0) } + [nil]
        var pid: pid_t = 0
        let spawned = posix_spawn(&pid, "/usr/bin/ssh", nil, &attributes, argv, environ)
        guard spawned == 0 else {
            FileHandle.standardError.write(Data("xpnd: couldn't start ssh (\(String(cString: strerror(spawned))))\n".utf8))
            exit(255)
        }
        helperChild = pid
        // A closed tab hangs up the helper; ssh has to go with it.
        signal(SIGHUP) { kill(helperChild, $0) }
        signal(SIGTERM) { kill(helperChild, $0) }
        var waitStatus: Int32 = 0
        while waitpid(pid, &waitStatus, 0) == -1 && errno == EINTR {}
        let text = statusText(waitStatus)
        if let statusPath { try? text.write(toFile: statusPath, atomically: true, encoding: .utf8) }
        exit(Int32(text) ?? 1)
    }
}

/// The helper's ssh, for its signal handlers (which can't capture).
nonisolated(unsafe) private var helperChild: pid_t = 0
