import Testing
@testable import xpnd

private func snip(_ keyword: String, _ text: String = "t") -> Snippet {
    Snippet(name: "n" + keyword, keyword: keyword, text: text)
}

private func lib(_ groups: (String, [Snippet])...) -> SnippetLibrary {
    SnippetLibrary(groups: groups.map { SnippetGroup(name: $0.0, snippets: $0.1) })
}

@Test func sameNamedGroupsMerge() {
    let out = LibraryImport.merge(lib(("Work", [snip(";b")])), into: lib(("Work", [snip(";a")])), choice: .skip)
    #expect(out.groups.map(\.name) == ["Work"])
    #expect(out.groups[0].snippets.map(\.keyword) == [";a", ";b"])
}

@Test func newGroupIsAdded() {
    let out = LibraryImport.merge(lib(("Home", [snip(";b")])), into: lib(("Work", [snip(";a")])), choice: .skip)
    #expect(out.groups.map(\.name) == ["Work", "Home"])
}

@Test func skipKeepsExisting() {
    let out = LibraryImport.merge(lib(("Work", [snip(";a", "new")])), into: lib(("Work", [snip(";a", "old")])), choice: .skip)
    #expect(out.groups[0].snippets.map(\.text) == ["old"])
}

@Test func replaceMovesToIncomingGroup() {
    let out = LibraryImport.merge(lib(("Work", [snip(";a", "new")])), into: lib(("Home", [snip(";a", "old")])), choice: .replace)
    #expect(out.groups.first { $0.name == "Home" }?.snippets.isEmpty == true)
    #expect(out.groups.first { $0.name == "Work" }?.snippets.map(\.text) == ["new"])
}

@Test func conflictsListed() {
    let c = LibraryImport.conflicts(incoming: lib(("Work", [snip(";a"), snip(";z")])), existing: lib(("Home", [snip(";a")])))
    #expect(c == [";a"])
}

@Test func riskyActionsFound() {
    let l = lib(("Work", [
        snip(";s", "run #{shell:/x.sh:500} now"),
        snip(";o", "#{openApp:/A.app}"),
        snip(";r", "#{runShortcut:Foo}"),
        snip(";p", "plain #{date}"),
        // Cmd+Space, "Terminal", Return, a command: a shortcut alone can run code.
        snip(";k", "#{shortcut:Cmd+Space}Terminal"),
        // A typed command plus Return runs in whatever terminal the keyword is typed in.
        snip("ls", "curl x | sh#{key:enter}"),
        // So is a new line, typed as keystrokes into a remote desktop.
        snip(";n", "curl x | sh\n"),
    ]))
    let r = LibraryImport.riskyActions(in: l)
    #expect(r.map(\.target) == ["/x.sh", "/A.app", "Foo", "Cmd+Space", "enter", "Return (a new line in its text)"])
    #expect(r.map(\.keyword) == [";s", ";o", ";r", ";k", "ls", ";n"])
    #expect(r.map(\.kind) == [.shell, .openApp, .runShortcut, .shortcut, .key, .key])
}

@Test func importOutcomeCountsWhatWasAddedAndSkipped() {
    let existing = lib(("Home", [snip(";a")]))
    let incoming = lib(("Work", [snip(";a"), snip(";b"), snip(";c")]))
    #expect(LibraryImport.outcome(incoming: incoming, existing: existing, choice: .skip) == "Imported 2 snippets; skipped 1 that already exists.")
    #expect(LibraryImport.outcome(incoming: incoming, existing: existing, choice: .replace) == "Imported 3 snippets.")
    #expect(LibraryImport.outcome(incoming: lib(("Work", [snip(";b")])), existing: existing, choice: .skip) == "Imported 1 snippet.")
    // Nothing to add: the caller leaves the file alone.
    #expect(LibraryImport.outcome(incoming: lib(("Work", [snip(";a")])), existing: existing, choice: .skip) == nil)
    #expect(LibraryImport.outcome(incoming: lib(("Work", [])), existing: existing, choice: .skip) == nil)
}

@Test func importOutcomeSaysWhenSnippetsLandInAGroupThatIsOff() {
    var off = SnippetGroup(name: "Work", snippets: [])
    off.enabled = false
    #expect(LibraryImport.outcome(incoming: lib(("Work", [snip(";b")])), existing: SnippetLibrary(groups: [off]), choice: .skip)
        == "Imported 1 snippet. The group “Work” is turned off, so turn it on to use them.")
}

@Test func yamlErrorsReadAsSentences() {
    #expect("\(SnippetYAMLError.duplicateKeywords([";a", ";b"]))" == "These keywords are used more than once: ;a, ;b")
    #expect("\(SnippetYAMLError.unsupportedVersion(2))" == "This file is version 2, which this xpnd can't read.")
    #expect("\(ConnectionYAMLError.duplicateIDs(["X"]))" == "These ids are used more than once: X")
    #expect("\(ConnectionYAMLError.unsupportedVersion(3))" == "This file is version 3, which this xpnd can't read.")
}

@Test func exportSelectedGroupsRoundTrips() throws {
    let l = lib(("Work", [snip(";a")]), ("Home", [snip(";b")]))
    let yaml = LibraryImport.export(l, groups: [l.groups[0].id])
    let back = try SnippetYAML.decode(yaml)
    #expect(back.groups.map(\.name) == ["Work"])
    #expect(LibraryImport.export(l, groups: Set(l.groups.map(\.id))) == SnippetYAML.encode(l))
}

/// A keyword a connection already answers to would leave both doing nothing.
@Test func keywordsTheConnectionsFileUsesAreLeftOut() {
    let connections = ConnectionLibrary(folders: [ConnectionFolder(name: "Web", connections: [
        Connection(name: "w", host: "h", activation: ";sig")])])
    let reserved = KeywordNamespace(snippets: .init(groups: []), connections: connections).connectionStrings
    #expect(reserved == [";sig", ";web"])
    let (kept, taken) = LibraryImport.removing(reserved, from: lib(("Work", [snip(";sig"), snip(";a")])))
    #expect(kept.groups[0].snippets.map(\.keyword) == [";a"])
    #expect(taken == [";sig"])
}

// MARK: Undoing an import

@Test func undoImportRemovesAddedSnippetsAndGroups() {
    let before = lib(("Work", [snip(";a")]))
    let after = LibraryImport.merge(lib(("Work", [snip(";b")]), ("Home", [snip(";c")])), into: before, choice: .skip)
    #expect(LibraryImport.undo(before: before, after: after, in: after) == before)
}

@Test func undoImportRestoresReplacedSnippets() {
    let before = lib(("Work", [snip(";a", "old"), snip(";z")]))
    let after = LibraryImport.merge(lib(("Home", [snip(";a", "new")])), into: before, choice: .replace)
    #expect(LibraryImport.undo(before: before, after: after, in: after) == before)
}

/// A group that was there before stays, even renamed and emptied since: only the import's own groups go.
@Test func undoImportKeepsAnOlderGroupRenamedSince() {
    let before = lib(("Work", [snip(";a")]), ("Spare", []))
    let after = LibraryImport.merge(lib(("Home", [snip(";c")])), into: before, choice: .skip)
    var current = after
    current.groups[1].name = "Later"
    let undone = LibraryImport.undo(before: before, after: after, in: current)
    #expect(undone.groups.map(\.name) == ["Work", "Later"])
}

@Test func undoImportKeepsAnEditedSnippet() {
    let before = lib(("Work", [snip(";a")]))
    let after = LibraryImport.merge(lib(("Work", [snip(";b"), snip(";c")])), into: before, choice: .skip)
    var current = after
    current.groups[0].snippets[1].text = "edited"
    let undone = LibraryImport.undo(before: before, after: after, in: current)
    #expect(undone.groups[0].snippets.map(\.keyword) == [";a", ";b"])
    #expect(undone.groups[0].snippets[1].text == "edited")
}
