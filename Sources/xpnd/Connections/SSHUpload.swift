import Foundation

/// Uploads over a built-in SSH tab's own login. The tab's ssh is the master of a connection-sharing socket (`-M -S`),
/// and scp rides it: no second login and no password. scp gets no config (`-F /dev/null`) and may not log in by itself
/// (`BatchMode`, `ControlMaster=no`), so with the master gone it fails rather than connecting somewhere on its own;
/// its host name is a placeholder for the same reason. SFTP mode (`-s`): the server's shell never reads the folder.
enum SSHUpload {
    /// ssh refuses a socket path of 104 bytes or more, and adds 17 to it while creating one.
    static let maxSocketLength = 104 - 18

    /// A new socket path for one tab, or nil when the temporary folder's path is too long for one.
    static func socketPath(in directory: URL = FileManager.default.temporaryDirectory) -> String? {
        let path = directory.appending(path: "xpnd-\(UUID().uuidString.prefix(8))").path
        return path.utf8.count <= maxSocketLength ? path : nil
    }

    /// `command` as the master of `socket`: first, since ssh keeps the first value it's given for an option.
    /// `ControlPersist=no` beats a `ControlPersist` in the user's ssh config, which would keep the login alive in the
    /// background after the tab, where a later ssh in the same shell tab would look like it owns the socket.
    static func multiplexed(_ command: SSHCommand, socket: String) -> SSHCommand {
        SSHCommand(arguments: Array(command.arguments.prefix(1)) + ["-M", "-S", socket, "-o", "ControlPersist=no"]
            + command.arguments.dropFirst())
    }

    /// ssh's arguments for another shell on the server a tab is logged in to, over that tab's `socket` (the shell
    /// below, ⌘J). As with scp: no config, no login of its own, a placeholder host, and no command, so nothing of the
    /// user's is in it and the server starts its login shell.
    static func shellArguments(socket: String) -> [String] {
        socketOptions(socket: socket) + ["--", "xpnd"]
    }

    /// What every ssh or scp riding a tab's `socket` starts with: no config, never a master, never a login of its own.
    static func socketOptions(socket: String) -> [String] {
        ["-F", "/dev/null", "-o", "ControlMaster=no", "-o", "ControlPath=" + socket, "-o", "BatchMode=yes"]
    }

    enum Problem: Error, Equatable { case controlCharacter, notFiles }

    static func arguments(_ files: [URL], to directory: String, socket: String) throws(Problem) -> [String] {
        guard !directory.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else { throw .controlCharacter }
        // Absolute paths: after `--`, one with a colon before any slash would be taken for a remote one.
        let paths = files.filter(\.isFileURL).map(\.path)
        guard !paths.isEmpty, paths.count == files.count, paths.allSatisfy({ $0.hasPrefix("/") }) else { throw .notFiles }
        return ["-s", "-r"] + socketOptions(socket: socket) + ["--"] + paths + ["xpnd:" + remote(directory)]
    }

    /// scp's remote path for a folder as typed. "~" is the home folder (scp's empty path) and "~/x" is relative to it,
    /// so neither relies on the server expanding "~". It ends in "/", so a missing folder is an error rather than a
    /// file by that name.
    static func remote(_ directory: String) -> String {
        let folder = directory.trimmingCharacters(in: .whitespaces)
        guard !folder.isEmpty, folder != "~", folder != "~/" else { return "" }
        let path = folder.hasPrefix("~/") ? String(folder.dropFirst(2)) : folder
        return path.hasSuffix("/") ? path : path + "/"
    }
}
