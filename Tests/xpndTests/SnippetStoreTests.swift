import Foundation
import Testing
@testable import xpnd

@MainActor
private func withTempDir(_ body: (URL) async throws -> Void) async throws {
    let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: dir) }
    try await body(dir)
}

private func group(_ keywords: String...) -> SnippetGroup {
    SnippetGroup(name: "G", snippets: keywords.map { Snippet(name: $0, keyword: $0, text: "x") })
}

@MainActor
private func eventually(_ cond: () -> Bool) async -> Bool {
    for _ in 0..<40 {
        if cond() { return true }
        try? await Task.sleep(for: .milliseconds(50))
    }
    return cond()
}

@MainActor
struct SnippetStoreTests {
    @Test func missingFileLoadsEmptyAndWritesNothing() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            store.load()
            #expect(store.library == .empty)
            #expect(store.loadError == nil)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func deletingBrokenFileRecovers() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            try Data("groups: [".utf8).write(to: url, options: .atomic)
            store.load()
            #expect(store.loadError != nil)
            try FileManager.default.removeItem(at: url)
            store.load()
            #expect(store.loadError == nil)
            #expect(store.library == .empty)
            // Saving works again, starting from the empty library.
            try store.update { $0.groups.append(group(";b")) }
            #expect(store.library.groups.flatMap(\.snippets).map(\.keyword) == [";b"])
        }
    }

    @Test func updateSavesAndReloads() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "sub/snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            let other = SnippetStore(fileURL: url)
            other.load()
            #expect(other.library.groups.first?.snippets.first?.keyword == ";a")
        }
    }

    @Test func unchangedUpdateLeavesTheFileAlone() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            // A comment: any rewrite re-encodes and drops it.
            let text = "# mine\nversion: 2\ngroups:\n- name: G\n  snippets:\n  - name: a\n    keyword: ;a\n    text: x\n"
            try text.write(to: url, atomically: true, encoding: .utf8)
            let before = try FileManager.default.attributesOfItem(atPath: url.path)
            let store = SnippetStore(fileURL: url)
            store.load()
            try store.update { _ in }
            try store.update { $0.groups[0].snippets[0].text = "x" }
            let after = try FileManager.default.attributesOfItem(atPath: url.path)
            #expect(try String(contentsOf: url, encoding: .utf8) == text)
            #expect(after[.systemFileNumber] as? Int == before[.systemFileNumber] as? Int)
            #expect(after[.modificationDate] as? Date == before[.modificationDate] as? Date)
            // With the file deleted, an unchanged save still writes it, as it always has.
            try FileManager.default.removeItem(at: url)
            try store.update { _ in }
            #expect(FileManager.default.fileExists(atPath: url.path))
        }
    }

    @Test func saveLeavesNoTempFiles() async throws {
        try await withTempDir { dir in
            let store = SnippetStore(fileURL: dir.appending(path: "snippets.yaml"))
            try store.update { $0.groups.append(group(";a")) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: dir.path) == ["snippets.yaml"])
        }
    }

    @Test func saveKeepsASymlinkedFile() async throws {
        try await withTempDir { dir in
            let real = dir.appending(path: "dotfiles/snippets.yaml")
            try FileManager.default.createDirectory(at: real.deletingLastPathComponent(), withIntermediateDirectories: true)
            try "version: 1\ngroups: []\n".write(to: real, atomically: true, encoding: .utf8)
            let link = dir.appending(path: "snippets.yaml")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let store = SnippetStore(fileURL: link)
            store.load()
            try store.update { $0.groups.append(group(";a")) }
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
            #expect(try String(contentsOf: real, encoding: .utf8).contains(";a"))
        }
    }

    /// Its folder is offline (Dropbox, iCloud): an empty library would show, and a save would replace the link.
    @Test func aSymlinkToAMissingFileIsUnreadableNotEmpty() async throws {
        try await withTempDir { dir in
            let real = dir.appending(path: "offline/snippets.yaml")
            let link = dir.appending(path: "snippets.yaml")
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let store = SnippetStore(fileURL: link)
            store.load()
            #expect(store.loadError?.contains("isn't there") == true)
            #expect(throws: StoreError.fileUnreadable) { try store.update { $0.groups.append(group(";a")) } }
            #expect(try FileManager.default.destinationOfSymbolicLink(atPath: link.path) == real.path)
            #expect(!FileManager.default.fileExists(atPath: real.path))
        }
    }

    @Test func malformedFileIsNeverOverwritten() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let bad = Data("groups: [".utf8)
            try bad.write(to: url)
            let store = SnippetStore(fileURL: url)
            store.load()
            #expect(store.loadError != nil)
            #expect(throws: StoreError.fileUnreadable) { try store.update { $0.groups.append(group(";a")) } }
            #expect(try Data(contentsOf: url) == bad)
        }
    }

    @Test func duplicateKeywordIsRefused() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            let before = try Data(contentsOf: url)
            #expect(throws: StoreError.duplicateKeyword(";a")) {
                try store.update { $0.groups.append(group(";a")) }
            }
            #expect(try Data(contentsOf: url) == before)
            #expect(store.library.groups.count == 1)
        }
    }

    @Test func externalEditReloads() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            store.startWatching()
            defer { store.stopWatching() }
            let yaml = SnippetYAML.encode(SnippetLibrary(groups: [group(";b")]))
            try Data(yaml.utf8).write(to: url, options: .atomic)
            #expect(await eventually { store.library.groups.first?.snippets.first?.keyword == ";b" })
        }
    }

    @Test func externalInvalidEditKeepsLastGoodLibrary() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            let good = store.library
            store.startWatching()
            defer { store.stopWatching() }
            try Data("groups: [".utf8).write(to: url, options: .atomic)
            #expect(await eventually { store.loadError != nil })
            #expect(store.library == good)
            #expect(try String(contentsOf: url, encoding: .utf8) == "groups: [")
        }
    }

    @Test func inPlaceEditReloads() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            store.startWatching()
            defer { store.stopWatching() }
            let yaml = SnippetYAML.encode(SnippetLibrary(groups: [group(";b")]))
            try Data(yaml.utf8).write(to: url) // non-atomic: truncate + write
            #expect(await eventually { store.library.groups.first?.snippets.first?.keyword == ";b" })
        }
    }

    @Test func unreadableFileIsNeverOverwritten() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let original = Data(SnippetYAML.encode(SnippetLibrary(groups: [group(";a")])).utf8)
            try original.write(to: url)
            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: url.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path) }
            let store = SnippetStore(fileURL: url)
            store.load()
            #expect(store.loadError != nil)
            #expect(throws: StoreError.fileUnreadable) { try store.update { $0.groups.append(group(";b")) } }
            try FileManager.default.setAttributes([.posixPermissions: 0o644], ofItemAtPath: url.path)
            #expect(try Data(contentsOf: url) == original)
        }
    }

    /// Saved as UTF-16 by mistake, then as UTF-8 again: the text is what was last read, but the error must still go.
    @Test func theSameTextComingBackRecovers() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let text = SnippetYAML.encode(SnippetLibrary(groups: [group(";a")]))
            try Data(text.utf8).write(to: url)
            let store = SnippetStore(fileURL: url)
            store.load()
            try #require(text.data(using: .utf16)).write(to: url)
            store.load()
            #expect(store.loadError != nil)
            try Data(text.utf8).write(to: url)
            try store.update { $0.groups.append(group(";b")) }
            #expect(store.loadError == nil)
            #expect(store.library.groups.flatMap(\.snippets).map(\.keyword) == [";a", ";b"])
        }
    }

    @Test func aLinksTargetComingBackRecoversAndIsWatched() async throws {
        try await withTempDir { dir in
            let offline = dir.appending(path: "offline"), real = offline.appending(path: "snippets.yaml")
            let home = dir.appending(path: "home"), link = home.appending(path: "snippets.yaml")
            for folder in [offline, home] { try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true) }
            try FileManager.default.createSymbolicLink(at: link, withDestinationURL: real)
            let store = SnippetStore(fileURL: link)
            store.load()
            store.startWatching()
            defer { store.stopWatching() }
            #expect(store.loadError != nil)

            try Data(SnippetYAML.encode(SnippetLibrary(groups: [group(";a")])).utf8).write(to: real)
            store.retryIfBroken()
            #expect(store.loadError == nil)
            #expect(store.library.groups.first?.snippets.first?.keyword == ";a")

            try Data(SnippetYAML.encode(SnippetLibrary(groups: [group(";b")])).utf8).write(to: real)
            #expect(await eventually { store.library.groups.first?.snippets.first?.keyword == ";b" })
        }
    }

    @Test func updateReloadsExternalEditFirst() async throws {
        try await withTempDir { dir in
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            try store.update { $0.groups.append(group(";a")) }
            let external = SnippetYAML.encode(SnippetLibrary(groups: [group(";x")]))
            try Data(external.utf8).write(to: url, options: .atomic)
            try store.update { $0.groups.append(group(";b")) }
            let keywords = store.library.groups.flatMap(\.snippets).map(\.keyword)
            #expect(keywords == [";x", ";b"])
            let other = SnippetStore(fileURL: url)
            other.load()
            #expect(other.library.groups.flatMap(\.snippets).map(\.keyword) == [";x", ";b"])
        }
    }

    // MARK: Putting a snippet or group back (undo)

    @Test func restoreSnippetByGroupName() throws {
        var library = SnippetLibrary(groups: [group(";a", ";b"), group(";c")])
        let place = try #require(library.placement(ofSnippet: library.groups[0].snippets[0].id))
        let removed = library.groups[0].snippets.remove(at: 0)
        library.groups[0].id = UUID() // a reload gives every group a new id
        let ok1 = library.restoreSnippet(removed, at: place)
        #expect(ok1)
        #expect(library.groups[0].snippets.map(\.keyword) == [";a", ";b"])
    }

    @Test func restoreSnippetIntoAGoneGroupMakesOne() throws {
        var first = group(";a"), second = group(";c")
        first.name = "Work"
        second.name = "Home"
        var library = SnippetLibrary(groups: [first, second])
        let place = try #require(library.placement(ofSnippet: library.groups[0].snippets[0].id))
        let removed = library.groups.remove(at: 0).snippets[0]
        let ok2 = library.restoreSnippet(removed, at: place)
        #expect(ok2)
        #expect(library.groups.map { $0.snippets.map(\.keyword) } == [[";c"], [";a"]])
        #expect(library.groups.last?.name == place.groupName)
    }

    @Test func restoreGroupAtItsIndex() {
        var library = SnippetLibrary(groups: [group(";a"), group(";b"), group(";c")])
        let removed = library.groups.remove(at: 1)
        library.restoreGroup(removed, at: 1)
        #expect(library.groups.map { $0.snippets[0].keyword } == [";a", ";b", ";c"])
        let last = library.groups.remove(at: 2)
        library.groups.removeAll()
        library.restoreGroup(last, at: 2)
        #expect(library.groups.count == 1)
    }

    @Test func findsASnippetByIDElseKeyword() {
        let library = SnippetLibrary(groups: [group(";a")])
        let s = library.groups[0].snippets[0]
        #expect(library.snippetID(id: s.id, keyword: ";zzz") == s.id)
        #expect(library.snippetID(id: UUID(), keyword: ";a") == s.id)
        #expect(library.snippetID(id: UUID(), keyword: ";zzz") == nil)
    }

    @Test func snippetsSeedOnceOnFirstLaunch() async throws {
        try await withTempDir { dir in
            let suite = "SnippetSeed.\(UUID())"
            let defaults = try #require(UserDefaults(suiteName: suite))
            defer { defaults.removePersistentDomain(forName: suite) }
            let url = dir.appending(path: "snippets.yaml")
            let store = SnippetStore(fileURL: url)
            store.seedIfFirstLaunch(defaults: defaults)
            store.load()
            #expect(store.library.groups.map(\.name) == ["Starter"])
            #expect(store.library.groups.first?.snippets.map { [$0.name, $0.keyword, $0.text] } == [["Today's date", ";date", "#{date}"]])
            #expect(defaults.bool(forKey: "snippetsSeeded"))
            try FileManager.default.removeItem(at: url)
            store.seedIfFirstLaunch(defaults: defaults)
            #expect(!FileManager.default.fileExists(atPath: url.path))
        }
    }
}
