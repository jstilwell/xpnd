import Foundation
import Testing
@testable import xpnd

struct SSHUploadTests {
    @Test func aShellOverATabsSocketLogsInNowhereItself() {
        // No config, no master, no prompt, a placeholder host after `--`, and no command.
        #expect(SSHUpload.shellArguments(socket: "/tmp/s")
            == ["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=/tmp/s", "-o", "BatchMode=yes", "--", "xpnd"])
    }

    @Test func masterOptionsComeFirst() {
        let command = SSHCommand(arguments: ["ssh", "-p", "2222", "-o", "ControlMaster=no", "me@host"])
        #expect(SSHUpload.multiplexed(command, socket: "/tmp/s").arguments
            == ["ssh", "-M", "-S", "/tmp/s", "-o", "ControlPersist=no", "-p", "2222", "-o", "ControlMaster=no", "me@host"])
    }

    @Test func socketPathFitsOrIsNil() {
        let path = SSHUpload.socketPath(in: URL(filePath: "/tmp"))
        #expect(path?.hasPrefix("/tmp/xpnd-") == true)
        #expect(path != SSHUpload.socketPath(in: URL(filePath: "/tmp")))
        #expect(SSHUpload.socketPath(in: URL(filePath: "/" + String(repeating: "a", count: 90))) == nil)
    }

    @Test func remotePaths() {
        #expect(SSHUpload.remote("~") == "")
        #expect(SSHUpload.remote(" ") == "")
        #expect(SSHUpload.remote("~/") == "")
        #expect(SSHUpload.remote("~/logs") == "logs/")
        #expect(SSHUpload.remote("/var/www/") == "/var/www/")
        #expect(SSHUpload.remote("my dir") == "my dir/")
    }

    @Test func argumentsRideTheSocketOnly() throws {
        let files = [URL(filePath: "/Users/me/a:b.txt"), URL(filePath: "/Users/me/-rf")]
        let arguments = try SSHUpload.arguments(files, to: "~/in", socket: "/tmp/s")
        #expect(arguments == ["-s", "-r", "-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=/tmp/s",
                              "-o", "BatchMode=yes", "--", "/Users/me/a:b.txt", "/Users/me/-rf", "xpnd:in/"])
    }

    @Test func refusesControlCharactersAndNonFiles() {
        let file = [URL(filePath: "/Users/me/a")]
        #expect(throws: SSHUpload.Problem.controlCharacter) { try SSHUpload.arguments(file, to: "x\ny", socket: "/tmp/s") }
        #expect(throws: SSHUpload.Problem.notFiles) { try SSHUpload.arguments([URL(string: "https://example.com/a")!], to: "~", socket: "/tmp/s") }
        #expect(throws: SSHUpload.Problem.notFiles) { try SSHUpload.arguments([], to: "~", socket: "/tmp/s") }
    }
}

@MainActor struct UploadReasonTests {
    @Test func lastLineOfStderr() {
        #expect(TerminalSessions.reason("scp: dest open \"x/\": No such file or directory\nscp: failed to upload\n") == "Upload failed: scp: failed to upload")
        #expect(TerminalSessions.reason(" \n") == "The upload failed.")
    }
}
