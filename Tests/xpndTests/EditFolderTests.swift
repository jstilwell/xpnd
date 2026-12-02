import Darwin
import Foundation
import Testing
@testable import xpnd

struct EditFolderTests {
    private func inTemp(_ body: (URL) async throws -> Void) async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xpnd-edit-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        try await body(dir)
    }

    /// A copy may be anything the server holds; Gatekeeper must still check it if the user opens it in something that runs it.
    @Test func quarantineMarksTheCopy() throws {
        let url = FileManager.default.temporaryDirectory.appending(path: "xpnd-quarantine-\(UUID().uuidString).command")
        try Data("echo hi\n".utf8).write(to: url)
        defer { try? FileManager.default.removeItem(at: url) }
        EditFolder.quarantine(url)
        #expect(getxattr(url.path, "com.apple.quarantine", nil, 0, 0, 0) > 0)
    }

    @Test func copyFolderIsPrivate() async throws {
        try await inTemp { root in
            let url = try EditFolder.newCopyURL(connectionID: UUID(), remoteName: "notes.txt", root: root)
            let folder = url.deletingLastPathComponent()
            let mode = try FileManager.default.attributesOfItem(atPath: folder.path)[.posixPermissions] as? Int
            #expect(mode == 0o700)
            #expect(url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"))
            #expect(!FileManager.default.fileExists(atPath: url.path))
            #expect(url.lastPathComponent == "notes.txt")
        }
    }

    @Test func unsafeNamesAreSanitised() async throws {
        try await inTemp { root in
            for name in ["../x", "a/b", "\u{7}bell", ""] {
                let url = try EditFolder.newCopyURL(connectionID: UUID(), remoteName: name, root: root)
                let last = url.lastPathComponent
                #expect(!last.isEmpty && !last.contains("/"))
                #expect(last.unicodeScalars.allSatisfy { $0.properties.generalCategory != .control })
                #expect(url.standardizedFileURL.path.hasPrefix(root.standardizedFileURL.path + "/"))
            }
        }
    }

    @Test func cleanUpKeepsRecent() async throws {
        try await inTemp { root in
            let now = Date()
            let old = UUID(), recent = UUID()
            for (id, days) in [(old, 8.0), (recent, 1.0)] {
                let url = try EditFolder.newCopyURL(connectionID: id, remoteName: "f.txt", root: root)
                try Data("x".utf8).write(to: url)
                let date = now.addingTimeInterval(-days * 86400)
                let connectionFolder = root.appending(path: id.uuidString)
                let all = [connectionFolder, url.deletingLastPathComponent(), url]
                for item in all { try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: item.path) }
            }
            EditFolder.cleanUp(root: root, now: now)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: old.uuidString).path))
            #expect(FileManager.default.fileExists(atPath: root.appending(path: recent.uuidString).path))
        }
    }

    @Test func clearRemovesOnlyThatCopy() async throws {
        try await inTemp { root in
            let a = UUID()
            let earlier = try EditFolder.newCopyURL(connectionID: a, remoteName: "f", root: root)
            try Data("unsent".utf8).write(to: earlier)
            let copy = try EditFolder.newCopyURL(connectionID: a, remoteName: "f", root: root)
            try Data("sent".utf8).write(to: copy)
            EditFolder.clear(copy: copy)
            #expect(!FileManager.default.fileExists(atPath: copy.deletingLastPathComponent().path))
            #expect(FileManager.default.fileExists(atPath: earlier.path))

            EditFolder.clear(copy: earlier)
            #expect(!FileManager.default.fileExists(atPath: root.appending(path: a.uuidString).path))
        }
    }

    @MainActor final class Counter { var n = 0 }

    @Test @MainActor func watcherSurvivesAtomicReplace() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xpnd-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.txt")
        try Data("one".utf8).write(to: file)
        let counter = Counter()
        let watcher = SaveWatcher(file: file) { counter.n += 1 }
        defer { watcher.cancel() }
        for round in 1...2 {
            try await Task.sleep(for: .seconds(1))
            let temp = dir.appending(path: "tmp-\(round)")
            try Data("v\(round)".utf8).write(to: temp)
            _ = try FileManager.default.replaceItemAt(file, withItemAt: temp)
        }
        let deadline = Date().addingTimeInterval(30)
        while counter.n < 2 && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        #expect(counter.n >= 2)
    }

    @Test @MainActor func watcherSeesInPlaceWrite() async throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: "xpnd-watch-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appending(path: "a.txt")
        try Data("one".utf8).write(to: file)
        let counter = Counter()
        let watcher = SaveWatcher(file: file) { counter.n += 1 }
        defer { watcher.cancel() }
        for _ in 1...2 {
            try await Task.sleep(for: .seconds(1))
            let handle = try FileHandle(forWritingTo: file)
            try handle.seekToEnd()
            try handle.write(contentsOf: Data("more".utf8))
            try handle.close()
        }
        let deadline = Date().addingTimeInterval(30)
        while counter.n < 2 && Date() < deadline { try await Task.sleep(for: .milliseconds(100)) }
        #expect(counter.n >= 2)
    }
}
