import Foundation
import Testing
@testable import xpnd

@Suite struct SFTPLaunchTests {
    @Test func argumentsRideTheSocketOnly() {
        #expect(SFTPLaunch.userArguments(socket: "/tmp/s") == [
            "-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=/tmp/s", "-o", "BatchMode=yes", "-T",
            "-s", "xpnd", "sftp",
        ])
        let base = ["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=/tmp/s", "-o", "BatchMode=yes", "-T"]
        #expect(SFTPLaunch.rootArguments(socket: "/tmp/s") == base + ["--", "xpnd", SFTPLaunch.rootCommand])
        #expect(SFTPLaunch.shellFolderArguments(socket: "/tmp/s") == base + ["--", "xpnd", SFTPLaunch.shellFolderCommand])
    }

    @Test func fixedCommandsHoldNoInput() {
        for socket in ["/tmp/a", "/var/folders/x y/'b"] {
            #expect(SFTPLaunch.rootArguments(socket: socket).last == SFTPLaunch.rootCommand)
            #expect(SFTPLaunch.shellFolderArguments(socket: socket).last == SFTPLaunch.shellFolderCommand)
        }
        #expect(SFTPLaunch.rootCommand.contains(SFTPLaunch.sudoPrompt))
        #expect(SFTPLaunch.shellFolderCommand.contains("/proc/"))
    }

    @Test func shellFolderParsing() {
        #expect(SFTPLaunch.shellFolder(from: Data("/etc/nginx\0/home/me\0".utf8)) == "/etc/nginx")
        #expect(SFTPLaunch.shellFolder(from: Data("relative\0".utf8)) == nil)
        #expect(SFTPLaunch.shellFolder(from: Data()) == nil)
        #expect(SFTPLaunch.shellFolder(from: Data("/a\u{1b}b\0".utf8)) == nil)
    }

    @Test func promptThenMarker() {
        var handshake = SudoHandshake()
        let prompt = handshake.stderr(Data("xpnd-sudo-".utf8))
        #expect(prompt == .waiting)
        let rest = handshake.stderr(Data("prompt:".utf8))
        #expect(rest == .sendPassword)
        let half = handshake.stdout(Data("xpnd-sftp".utf8))
        #expect(half == .waiting)
        let ready = handshake.stdout(Data("-ready\n\u{0}\u{0}\u{0}\u{5}".utf8))
        #expect(ready == .ready(pending: Data([0, 0, 0, 5])))
    }

    @Test func noPromptNeedsNoPassword() {
        var handshake = SudoHandshake()
        let ready = handshake.stdout(Data("xpnd-sftp-ready\n".utf8))
        #expect(ready == .ready(pending: Data()))
    }

    @Test func wrongPasswordFails() {
        var handshake = SudoHandshake()
        let first = handshake.stderr(Data("xpnd-sudo-prompt:".utf8))
        #expect(first == .sendPassword)
        let second = handshake.stderr(Data("Sorry, try again.\nxpnd-sudo-prompt:".utf8))
        #expect(second == .failed("The sudo password was refused."))
    }

    @Test func missingServerFails() {
        var handshake = SudoHandshake()
        let step = handshake.stderr(Data("xpnd: no sftp-server\n".utf8))
        #expect(step == .failed("No sftp-server on the server."))
    }

    @Test func singleTryFails() {
        var handshake = SudoHandshake()
        let first = handshake.stderr(Data("xpnd-sudo-prompt:".utf8))
        #expect(first == .sendPassword)
        let end = handshake.stderr(Data("sudo: 1 incorrect password attempt\n".utf8))
        #expect(end == .failed("The sudo password was refused."))
    }

    @Test func requirettyFails() {
        var handshake = SudoHandshake()
        let step = handshake.stderr(Data("sudo: sorry, you must have a tty to run sudo\n".utf8))
        #expect(step == .failed("This server's sudo needs a terminal."))
        var other = SudoHandshake()
        let named = other.stderr(Data("Defaults requiretty is set\n".utf8))
        #expect(named == .failed("This server's sudo needs a terminal."))
    }

    private static let script = #"printf 'xpnd-sudo-prompt:' >&2; read pw; [ "$pw" = secret ] && printf 'xpnd-sftp-ready\n' && exec /usr/libexec/sftp-server; printf 'xpnd-sudo-prompt:' >&2; sleep 5"#

    private actor Calls {
        var count = 0
        func hit() { count += 1 }
    }

    @Test func connectsWithPassword() async throws {
        let client = try await SFTPConnector.connect(
            executable: URL(filePath: "/bin/sh"), arguments: ["-c", Self.script], asRoot: true, password: { "secret" })
        let folder = try await client.realpath(".")
        #expect(!folder.isEmpty)
        await client.close()
    }

    @Test func connectRefusesWrongPassword() async {
        let calls = Calls()
        await #expect(throws: SFTPError.sudo("The sudo password was refused.")) {
            _ = try await SFTPConnector.connect(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", Self.script], asRoot: true,
                password: { await calls.hit(); return "nope" })
        }
        #expect(await calls.count == 1)
    }

    @Test func connectWithoutPasswordFails() async {
        await #expect(throws: SFTPError.sudo("No sudo password set")) {
            _ = try await SFTPConnector.connect(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", Self.script], asRoot: true, password: { nil })
        }
    }

    @Test func connectRefusesPasswordWithNewline() async {
        await #expect(throws: SFTPError.sudo("The sudo password has a character that can't be sent.")) {
            _ = try await SFTPConnector.connect(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", Self.script], asRoot: true, password: { "secret\nx" })
        }
    }

    @Test func connectReportsSingleTryRefusal() async {
        let script = #"printf 'xpnd-sudo-prompt:' >&2; read pw; echo 'sudo: 1 incorrect password attempt' >&2; exit 1"#
        await #expect(throws: SFTPError.sudo("The sudo password was refused.")) {
            _ = try await SFTPConnector.connect(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], asRoot: true, password: { "nope" })
        }
    }

    /// stdout ends first and sudo's complaint reaches stderr after it: the reason still comes from stderr.
    @Test func connectWaitsForStderrAfterStdoutEnds() async {
        let script = #"printf 'xpnd-sudo-prompt:' >&2; read pw; exec 1>&-; sleep 0.05; echo 'sudo: 1 incorrect password attempt' >&2; exit 1"#
        await #expect(throws: SFTPError.sudo("The sudo password was refused.")) {
            _ = try await SFTPConnector.connect(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", script], asRoot: true, password: { "nope" })
        }
    }

    /// 255 is ssh's own: the tab's login is gone, and sudo never came into it. Any other status is sudo's.
    @Test func onlySSHsOwnFailureIsTheConnections() async {
        for (status, expected) in [(255, SFTPError.closed("why")), (1, SFTPError.sudo("why"))] {
            await #expect(throws: expected) {
                _ = try await SFTPConnector.connect(
                    executable: URL(filePath: "/bin/sh"), arguments: ["-c", "echo why >&2; exit \(status)"], asRoot: true, password: { "secret" })
            }
        }
    }

    @Test func connectTimesOut() async {
        let start = ContinuousClock.now
        await #expect(throws: SFTPError.sudo("sudo didn't finish starting the file server.")) {
            _ = try await SFTPConnector.connect(
                executable: URL(filePath: "/bin/sh"), arguments: ["-c", "exec sleep 60"], asRoot: true,
                password: { "secret" }, readyTimeout: .milliseconds(300))
        }
        #expect(ContinuousClock.now - start < .seconds(30))
    }
}
