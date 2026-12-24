import AppKit
import Testing
@testable import xpnd

private func ref(_ item: String, _ category: CredentialCategory = .login) -> CredentialRef {
    CredentialRef(account: "acct", vault: "vault", item: item, title: item, category: category)
}

/// `publicKey` waits for `release`, like an unanswered Touch ID prompt.
@MainActor private final class HeldKeyProvider: CredentialProvider {
    private var gate: CheckedContinuation<Void, Never>?
    var isHolding: Bool { gate != nil }
    func release() { gate?.resume(); gate = nil }

    func status(account: String?) async -> ProviderStatus { .notInstalled }
    func items(account: String) async throws(CredentialError) -> [CredentialItem] { [] }
    func password(for ref: CredentialRef) async throws(CredentialError) -> String { throw .locked }
    func publicKey(for ref: CredentialRef) async throws(CredentialError) -> String {
        await withCheckedContinuation { gate = $0 }
        return "ssh-ed25519 AAAA test\n"
    }
}

/// Two signed-in accounts.
private struct TwoAccountProvider: CredentialProvider {
    func status(account: String?) async -> ProviderStatus {
        let accounts = [ProviderAccount(id: "A1", email: "a@x", url: "x"), ProviderAccount(id: "A2", email: "b@x", url: "x")]
        return accounts.contains { $0.id == account } ? .ready(accounts) : .chooseAccount(accounts)
    }
    func items(account: String) async throws(CredentialError) -> [CredentialItem] { [] }
    func password(for ref: CredentialRef) async throws(CredentialError) -> String { throw .locked }
    func publicKey(for ref: CredentialRef) async throws(CredentialError) -> String { throw .locked }
}

@MainActor private func editing(_ provider: any CredentialProvider, account: String? = nil) -> (ConnectionEditing, URL) {
    let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
    let editing = ConnectionEditing(
        store: ConnectionStore(fileURL: directory.appending(path: "connections.yaml")),
        snippets: SnippetStore(fileURL: directory.appending(path: "snippets.yaml")),
        provider: { provider }, preferredAccount: { account }, keysDirectory: directory.appending(path: "keys"),
        connect: { _, _ in })
    return (editing, directory)
}

@MainActor private final class StubHost: TerminalHost {
    let view = NSView()
    var onExit: ((Int32?) -> Void)?
    func terminate() {}
    func apply(_ settings: BuiltInTerminalSettings) {}
}

@Suite struct MainWindowLogicTests {
    @MainActor @Test func pastedImagesKeepTheLastThirtyEachItsOwn() {
        let tab = TerminalSession(connection: nil, name: "~", kind: .terminal, color: nil, host: StubHost())
        let shot = URL(filePath: "/tmp/xpnd-test-missing.png")
        for _ in 0...TerminalSession.maxPastedImages { tab.addPastedImage(shot) }
        #expect(tab.pastedImages.count == TerminalSession.maxPastedImages)
        #expect(Set(tab.pastedImages.map(\.id)).count == TerminalSession.maxPastedImages) // one file dropped twice is two
    }

    @MainActor @Test func lastTabOfConnection() {
        let a = Connection(name: "a", host: "a"), b = Connection(name: "b", host: "b")
        func tab(_ connection: Connection?) -> TerminalSession {
            TerminalSession(connection: connection, name: connection?.name ?? "~", kind: .terminal, color: nil, host: StubHost())
        }
        let first = tab(a), second = tab(a), other = tab(b), shell = tab(nil)
        #expect(!TerminalSessions.lastTab(of: a.id, closing: first.id, in: [first, second, other]))
        #expect(TerminalSessions.lastTab(of: a.id, closing: first.id, in: [first, other, shell]))
        #expect(!TerminalSessions.lastTab(of: a.id, closing: other.id, in: [first, other]))
        shell.ranConnections = [a.id]
        #expect(!TerminalSessions.lastTab(of: a.id, closing: first.id, in: [first, shell]))
        #expect(TerminalSessions.lastTab(of: a.id, closing: shell.id, in: [shell, other]))
        shell.ranConnections = [a.id, b.id] // ran a, then b: still holds a's copies
        #expect(!TerminalSessions.lastTab(of: a.id, closing: first.id, in: [first, shell]))
        #expect(TerminalSessions.lastTab(of: b.id, closing: shell.id, in: [first, shell]))
    }

    @MainActor @Test func withNoTabsTheSidebarShows() {
        let model = MainWindowModel(defaults: UserDefaults(suiteName: "sidebar-\(UUID())")!)
        model.toggleSidebar(hasTabs: true, mode: .always)
        #expect(!model.sidebarColumnShown(hasTabs: true, mode: .always))
        #expect(model.sidebarColumnShown(hasTabs: false, mode: .always))
        #expect(model.sidebarColumnShown(hasTabs: false, mode: .hover))
    }

    @MainActor @Test func hoverModeHidesTheColumnAndTogglesTheOverlay() {
        let defaults = UserDefaults(suiteName: "sidebar-\(UUID())")!
        let model = MainWindowModel(defaults: defaults)
        #expect(!model.sidebarColumnShown(hasTabs: true, mode: .hover) && !model.overlayShown)
        model.toggleSidebar(hasTabs: true, mode: .hover)
        #expect(model.overlayShown && !model.sidebarColumnShown(hasTabs: true, mode: .hover))
        model.toggleSidebar(hasTabs: true, mode: .hover)
        #expect(!model.overlayShown)
        // The overlay isn't the remembered column choice.
        #expect(MainWindowModel(defaults: defaults).sidebarColumnShown(hasTabs: true, mode: .always))
    }

    @MainActor @Test func theAlwaysShownToggleIsRemembered() {
        let defaults = UserDefaults(suiteName: "sidebar-\(UUID())")!
        let model = MainWindowModel(defaults: defaults)
        #expect(model.sidebarColumnShown(hasTabs: true, mode: .always))
        model.toggleSidebar(hasTabs: true, mode: .always)
        #expect(!MainWindowModel(defaults: defaults).sidebarColumnShown(hasTabs: true, mode: .always))
    }

    @MainActor @Test func sidebarShownIsRemembered() {
        let defaults = UserDefaults(suiteName: "sidebar-\(UUID())")!
        let model = MainWindowModel(defaults: defaults)
        #expect(model.sidebarShown)
        model.sidebarShown = false
        #expect(!MainWindowModel(defaults: defaults).sidebarShown)
    }

    @MainActor @Test func openFoldersAndGroupsAreRemembered() {
        let defaults = UserDefaults(suiteName: "sidebar-\(UUID())")!
        let model = MainWindowModel(defaults: defaults)
        let folder = UUID()
        model.expandedFolders.insert(folder)
        model.expandedGroups.insert("General")
        let reopened = MainWindowModel(defaults: defaults)
        #expect(reopened.expandedFolders == [folder])
        #expect(reopened.expandedGroups == ["General"])
    }

    @MainActor @Test func aRenamedGroupStaysOpen() {
        let model = MainWindowModel(defaults: UserDefaults(suiteName: "sidebar-\(UUID())")!)
        let open = SnippetGroup(name: "General", snippets: []), closed = SnippetGroup(name: "UVA", snippets: [])
        model.expandedGroups = ["General"]
        var renamedOpen = open, renamedClosed = closed
        renamedOpen.name = "Work"
        renamedClosed.name = "School"
        model.followGroupRenames(from: [open, closed], to: [renamedOpen, renamedClosed])
        #expect(model.expandedGroups == ["Work"])
        // A reload gives new ids: no rename, the names stand.
        model.followGroupRenames(from: [renamedOpen], to: [SnippetGroup(name: "Other", snippets: [])])
        #expect(model.expandedGroups == ["Work"])
    }

    @MainActor @Test func aSavedDisplayLandsInTheConnectionsRDPOptions() throws {
        let (editing, _) = editing(TwoAccountProvider())
        let folder = try #require(editing.addFolder(in: nil))
        let id = try #require(editing.addConnection(in: folder))
        let size = RDPOptions.Display.fixed(width: 1920, height: 1080)
        #expect(editing.saveDisplay(id, size))
        #expect(editing.library.connection(id)?.rdp?.display == size)
    }

    @MainActor @Test func savingADisplayForAGoneConnectionDoesNothing() {
        let (editing, _) = editing(TwoAccountProvider())
        let before = editing.library
        #expect(!editing.saveDisplay(UUID(), .fit))
        #expect(editing.library == before)
        #expect(editing.saveProblem == nil)
    }

    @MainActor @Test func accountIsTheSettingOrAsksForOne() async throws {
        #expect(try await editing(TwoAccountProvider(), account: "A2").0.account() == "A2")
        // With two accounts, no choice (or a stale one) never silently picks the first.
        for account in [nil, "gone"] {
            await #expect(throws: CredentialError.failed("Choose your 1Password account in Settings → Password Manager.")) {
                try await editing(TwoAccountProvider(), account: account).0.account()
            }
        }
    }

    @MainActor @Test func cancelledPickIsNeverStored() async throws {
        let provider = HeldKeyProvider()
        let (editing, directory) = editing(provider)
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = CredentialItem(id: "key1", vaultID: "v1", vaultName: "Private", title: "deploy", category: .sshKey, username: nil)

        let cancelled = Task { try await editing.pick(item, account: "acct") }
        while !provider.isHolding { await Task.yield() }
        cancelled.cancel()
        provider.release()
        #expect(try await cancelled.value == nil)

        let kept = Task { try await editing.pick(item, account: "acct") }
        while !provider.isHolding { await Task.yield() }
        provider.release()
        #expect(try await kept.value == item.ref(account: "acct"))
        let key = try String(contentsOf: directory.appending(path: "keys/key1.pub"), encoding: .utf8)
        #expect(key == "ssh-ed25519 AAAA test\n")
        let mode = try FileManager.default.attributesOfItem(atPath: directory.appending(path: "keys/key1.pub").path)[.posixPermissions] as? Int
        #expect(mode == 0o644)
    }

    @MainActor @Test func unsafePickIsRefused() async {
        let (editing, directory) = editing(HeldKeyProvider())
        defer { try? FileManager.default.removeItem(at: directory) }
        let item = CredentialItem(id: "../evil", vaultID: "v1", vaultName: "Private", title: "x", category: .sshKey, username: nil)
        await #expect(throws: CredentialError.invalidRef) { try await editing.pick(item, account: "acct") }
    }

    /// The default ";new" mustn't take a string a connection already owns.
    @MainActor @Test func newSnippetKeywordSkipsConnectionStrings() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editing = SnippetEditing(store: SnippetStore(fileURL: directory.appending(path: "snippets.yaml")))
        let groupID = try #require(editing.addGroup())
        let group = try #require(editing.group(groupID))
        let connections = ConnectionLibrary(folders: [ConnectionFolder(name: "f", connections: [Connection(name: "c", host: "h", activation: ";new")])])
        let id = try #require(editing.addSnippet(to: group, connections: connections))
        #expect(editing.snippet(id)?.keyword == ";new2")
    }

    @Test func addTargetFollowsTheSelection() {
        let web = Connection(name: "web", host: "h")
        let inner = ConnectionFolder(name: "inner", connections: [web])
        let dev = ConnectionFolder(name: "dev", folders: [inner])
        let library = ConnectionLibrary(folders: [dev])
        #expect(EditorRules.addTarget(for: nil, in: library) == nil)
        #expect(EditorRules.addTarget(for: .folder(inner.id), in: library) == inner.id)
        // A selected connection adds beside it, in its own folder.
        #expect(EditorRules.addTarget(for: .connection(web.id), in: library) == inner.id)
        #expect(EditorRules.addTarget(for: .snippet(UUID()), in: library) == nil)
        #expect(EditorRules.addTarget(for: .folder(UUID()), in: library) == nil)
    }

    @Test func aboveTheLineIsTheRowAbove() {
        let a = UUID(), b = UUID(), c = UUID(), container = UUID()
        // A drop between rows reports the index of the row below the line.
        #expect(EditorRules.aboveTheLine(index: 1, siblings: [a, b, c], container: nil) == a)
        #expect(EditorRules.aboveTheLine(index: 3, siblings: [a, b, c], container: nil) == c)
        // Above the first row: the enclosing folder, or at the top level the first folder.
        #expect(EditorRules.aboveTheLine(index: 0, siblings: [a, b, c], container: container) == container)
        #expect(EditorRules.aboveTheLine(index: 0, siblings: [a, b, c], container: nil) == a)
        #expect(EditorRules.aboveTheLine(index: 0, siblings: [], container: nil) == nil)
    }

    @Test func plurals() {
        #expect(EditorRules.count(1, "connection") == "1 connection")
        #expect(EditorRules.count(0, "folder") == "0 folders")
        #expect(EditorRules.count(2, "folder") == "2 folders")
    }

    @Test func uniqueNames() {
        #expect(EditorRules.uniqueName("New Connection", taken: []) == "New Connection")
        #expect(EditorRules.uniqueName("New Connection", taken: ["New Connection"]) == "New Connection 2")
        #expect(EditorRules.uniqueName("New Connection", taken: ["New Connection", "New Connection 2"]) == "New Connection 3")
        #expect(EditorRules.uniqueName("web", taken: ["web", "web 3"]) == "web 2")
    }

    @Test func portParsing() {
        #expect(EditorRules.parsePort("", type: .ssh) == (nil, nil))
        #expect(EditorRules.parsePort(" 22 ", type: .ssh) == (22, nil)) // ~/.ssh/config may set another for the host
        #expect(EditorRules.parsePort("22", type: .vnc) == (22, nil))
        #expect(EditorRules.parsePort("5900", type: .vnc) == (nil, nil))
        #expect(EditorRules.parsePort("2222", type: .ssh) == (2222, nil))
        #expect(EditorRules.parsePort("abc", type: .ssh).problem == "The port must be a number.")
        #expect(EditorRules.parsePort("0", type: .ssh).problem == "The port must be between 1 and 65535.")
        #expect(EditorRules.parsePort("65536", type: .ssh).problem == "The port must be between 1 and 65535.")
    }

    @Test func moveTargetsExcludeOwnSubtreeAndParent() {
        let web = Connection(name: "web", host: "web")
        let inner = ConnectionFolder(name: "inner")
        let aws = ConnectionFolder(name: "aws", connections: [web], folders: [inner])
        let prod = ConnectionFolder(name: "prod", folders: [aws])
        let dev = ConnectionFolder(name: "dev")
        var library = ConnectionLibrary(folders: [prod, dev])

        #expect(library.moveTargets(for: .folder(aws.id)).map(\.name) == ["dev"])
        #expect(library.moveTargets(for: .folder(prod.id)).map(\.name) == ["dev"])
        #expect(library.moveTargets(for: .connection(web.id)).map(\.name) == ["prod", "inner", "dev"])

        // Into its own subtree: refused, nothing changes.
        let before = library
        let intoOwnSubtree = library.move(.folder(prod.id), to: inner.id)
        #expect(!intoOwnSubtree)
        #expect(library == before)

        let toDev = library.move(.folder(aws.id), to: dev.id)
        #expect(toDev)
        #expect(library.folderPath(of: inner.id).map(\.name) == ["dev", "aws", "inner"])
        let toTop = library.move(.folder(aws.id), to: nil)
        #expect(toTop)
        #expect(library.folders.map(\.name) == ["prod", "dev", "aws"])
        let alreadyTop = library.move(.folder(aws.id), to: nil)
        #expect(!alreadyTop)

        let connectionToDev = library.move(.connection(web.id), to: dev.id)
        #expect(connectionToDev)
        #expect(library.path(of: web.id).map(\.name) == ["dev"])
        let removedConnection = library.remove(.connection(web.id))
        #expect(removedConnection != nil)
        #expect(library.connection(web.id) == nil)
        let removedFolder = library.remove(.folder(inner.id))
        #expect(removedFolder != nil)
        #expect(library.folder(inner.id) == nil)
    }

    @Test func movesToAPosition() {
        let a = Connection(name: "a", host: "a"), b = Connection(name: "b", host: "b"), c = Connection(name: "c", host: "c")
        let x = ConnectionFolder(name: "x"), y = ConnectionFolder(name: "y"), z = ConnectionFolder(name: "z")
        let dev = ConnectionFolder(name: "dev", connections: [a, b, c], folders: [x, y, z])
        let prod = ConnectionFolder(name: "prod")
        var library = ConnectionLibrary(folders: [dev, prod])
        var moved = false
        func names(_ id: ConnectionFolder.ID) -> [String] { library.folder(id)!.connections.map(\.name) }

        // `at` is the index among the current siblings, as a drop between rows reports it: moving
        // `a` to before `c` (index 2) lands it after `b`.
        moved = library.move(.connection(a.id), to: dev.id, at: 2)
        #expect(moved)
        #expect(names(dev.id) == ["b", "a", "c"])
        moved = library.move(.connection(c.id), to: dev.id, at: 0)
        #expect(moved)
        #expect(names(dev.id) == ["c", "b", "a"])
        // Same place: nothing changes, and it isn't an error.
        moved = library.move(.connection(c.id), to: dev.id, at: 0)
        #expect(moved)
        #expect(names(dev.id) == ["c", "b", "a"])
        // Into another folder at a position; past the end appends.
        moved = library.move(.connection(b.id), to: prod.id, at: 0)
        #expect(moved)
        moved = library.move(.connection(a.id), to: prod.id, at: 99)
        #expect(moved)
        #expect(names(prod.id) == ["b", "a"] && names(dev.id) == ["c"])

        // Folders reorder among their siblings and at the top level the same way.
        moved = library.move(.folder(z.id), to: dev.id, at: 0)
        #expect(moved)
        #expect(library.folder(dev.id)!.folders.map(\.name) == ["z", "x", "y"])
        moved = library.move(.folder(prod.id), to: nil, at: 0)
        #expect(moved)
        #expect(library.folders.map(\.name) == ["prod", "dev"])
        moved = library.move(.folder(x.id), to: nil, at: 1)
        #expect(moved)
        #expect(library.folders.map(\.name) == ["prod", "x", "dev"])
        // Still never into its own subtree.
        moved = library.move(.folder(dev.id), to: y.id, at: 0)
        #expect(!moved)
    }

    @Test func snippetsMoveBetweenAndWithinGroups() {
        let s1 = Snippet(name: "1", keyword: ";1", text: ""), s2 = Snippet(name: "2", keyword: ";2", text: "")
        let s3 = Snippet(name: "3", keyword: ";3", text: "")
        let work = SnippetGroup(name: "work", snippets: [s1, s2, s3]), home = SnippetGroup(name: "home", snippets: [])
        var library = SnippetLibrary(groups: [work, home])
        var moved = false
        func names(_ id: SnippetGroup.ID) -> [String] { library.groups.first { $0.id == id }!.snippets.map(\.name) }

        moved = library.moveSnippet(s1.id, to: work.id, at: 3)
        #expect(moved)
        #expect(names(work.id) == ["2", "3", "1"])
        moved = library.moveSnippet(s3.id, to: home.id, at: nil)
        #expect(moved)
        moved = library.moveSnippet(s2.id, to: home.id, at: 0)
        #expect(moved)
        #expect(names(home.id) == ["2", "3"] && names(work.id) == ["1"])
        moved = library.moveSnippet(UUID(), to: home.id, at: 0)
        #expect(!moved)
        moved = library.moveSnippet(s1.id, to: UUID(), at: 0)
        #expect(!moved)

        moved = library.moveGroup(home.id, to: 0)
        #expect(moved)
        #expect(library.groups.map(\.name) == ["home", "work"])
        moved = library.moveGroup(home.id, to: 2)
        #expect(moved)
        #expect(library.groups.map(\.name) == ["work", "home"])
        moved = library.moveGroup(UUID(), to: 0)
        #expect(!moved)
    }

    @Test func sidebarItemsRoundTripAsDragText() {
        let id = UUID()
        for item in [SidebarItem.folder(id), .connection(id), .snippetGroup(id), .snippet(id)] {
            #expect(SidebarItem(dragText: item.dragText) == item)
        }
        #expect(SidebarItem(dragText: "hello") == nil)
        #expect(SidebarItem(dragText: "xpnd-sidebar:folder:not-a-uuid") == nil)
    }

    @Test func namePathsFindItemsAgain() {
        let web = Connection(name: "web", host: "web")
        let aws = ConnectionFolder(name: "aws", connections: [web])
        let library = ConnectionLibrary(folders: [ConnectionFolder(name: "prod", folders: [aws])])
        #expect(library.namePath(of: .connection(web.id)) == ["prod", "aws", "web"])
        #expect(library.namePath(of: .folder(aws.id)) == ["prod", "aws"])
        #expect(library.connection(atNamePath: ["prod", "aws", "web"])?.id == web.id)
        #expect(library.folder(atNamePath: ["prod", "aws"])?.id == aws.id)
        #expect(library.folder(atNamePath: ["aws"]) == nil)
        #expect(library.namePath(of: .folder(UUID())) == nil)
    }

    @Test func folderSudoFallbackFollowsSetting() {
        let inner = ConnectionFolder(name: "inner")
        let team = ConnectionFolder(name: "team", sudoCredential: ref("T"), folders: [ConnectionFolder(name: "sub")])
        var library = ConnectionLibrary(credential: ref("pw"), folders: [inner, team])

        #expect(library.folderSudoCredential(for: inner.id) == ResolvedCredential(ref: ref("pw"), source: .login))
        library.sudoUsesLogin = false
        #expect(library.folderSudoCredential(for: inner.id) == nil)
        #expect(library.folderSudoCredential(for: team.id) == ResolvedCredential(ref: ref("T"), source: .connection))
        #expect(library.folderSudoCredential(for: team.folders[0].id) == ResolvedCredential(ref: ref("T"), source: .folder(name: "team")))
        library.sudoCredential = ref("S")
        #expect(library.folderSudoCredential(for: inner.id) == ResolvedCredential(ref: ref("S"), source: .global))
    }

    @Test func folderCredentialsCascade() {
        let inner = ConnectionFolder(name: "inner")
        let prod = ConnectionFolder(name: "prod", credential: ref("P", .sshKey), folders: [inner])
        var library = ConnectionLibrary(credential: ref("G"), folders: [prod])

        #expect(library.folderLoginCredential(for: prod.id) == ResolvedCredential(ref: ref("P", .sshKey), source: .connection))
        #expect(library.folderLoginCredential(for: inner.id) == ResolvedCredential(ref: ref("P", .sshKey), source: .folder(name: "prod")))
        // An SSH key has no password, so sudo has nothing to fall back to.
        #expect(library.folderSudoCredential(for: inner.id) == nil)
        library.sudoCredential = ref("S")
        #expect(library.folderSudoCredential(for: inner.id) == ResolvedCredential(ref: ref("S"), source: .global))

        #expect(EditorRules.summary(library.folderLoginCredential(for: inner.id)) == "From folder prod: P (1Password)")
        #expect(EditorRules.summary(ResolvedCredential(ref: ref("G"), source: .global)) == "Global: G (1Password)")
        #expect(EditorRules.summary(ResolvedCredential(ref: ref("L"), source: .login)) == "From login credential: L (1Password)")
        #expect(EditorRules.summary(nil) == "Not set")
    }

    @Test func refreshUpdatesEveryCopy() {
        var fresh = ref("K", .sshKey)
        fresh.title = "renamed"
        fresh.username = "ubuntu"
        let web = Connection(name: "web", host: "web", credential: ref("K", .sshKey), sudoCredential: ref("other"))
        var library = ConnectionLibrary(
            credential: ref("K", .sshKey),
            folders: [ConnectionFolder(name: "prod", credential: ref("K", .sshKey), connections: [web])])
        library.refreshRefs(fresh)
        #expect(library.credential == fresh)
        #expect(library.folders[0].credential == fresh)
        #expect(library.connection(web.id)?.credential == fresh)
        #expect(library.connection(web.id)?.sudoCredential == ref("other"))
    }

    @Test func jumpHostChoices() {
        let bastion = Connection(name: "bastion", host: "b", credential: ref("K", .sshKey))
        let passwordJump = Connection(name: "pw", host: "p", credential: ref("L"))
        var web = Connection(name: "web", host: "w")
        web.credential = ref("K", .sshKey)
        var library = ConnectionLibrary(folders: [ConnectionFolder(name: "prod", connections: [bastion, passwordJump, web])])

        #expect(EditorRules.jumpHostProblem(bastion.id, for: web.id, in: library) == nil)
        #expect(EditorRules.jumpHostProblem(passwordJump.id, for: web.id, in: library) == "Jump hosts must use an SSH key")
        #expect(EditorRules.jumpHostProblem(UUID(), for: web.id, in: library) == SSHCommandError.jumpHostMissing.message)

        // bastion already jumps through web, so web → bastion would loop.
        library.editConnection(bastion.id) { $0.jumpHost = .connection(web.id) }
        #expect(EditorRules.jumpHostProblem(bastion.id, for: web.id, in: library) == SSHCommandError.jumpHostCycle.message)

        // A sixth hop is refused like a loop.
        var hops = [Connection(name: "h0", host: "h0", credential: ref("K", .sshKey))]
        for i in 1..<6 {
            hops.append(Connection(name: "h\(i)", host: "h\(i)", credential: ref("K", .sshKey), jumpHost: .connection(hops[i - 1].id)))
        }
        let chain = ConnectionLibrary(folders: [ConnectionFolder(name: "f", connections: hops + [web])])
        #expect(EditorRules.jumpHostProblem(hops[4].id, for: web.id, in: chain) == nil)
        #expect(EditorRules.jumpHostProblem(hops[5].id, for: web.id, in: chain) == SSHCommandError.jumpHostChainTooLong.message)
    }

    // MARK: Undo

    @MainActor private func undoManager() -> UndoManager {
        let manager = UndoManager()
        manager.groupsByEvent = false
        return manager
    }

    /// One user action, as a run-loop event would group it.
    @MainActor private func act(_ manager: UndoManager, _ body: () -> Bool) -> Bool {
        manager.beginUndoGrouping()
        defer { manager.endUndoGrouping() }
        return body()
    }

    @MainActor private func snippetEditing() -> (SnippetEditing, URL) {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        return (SnippetEditing(store: SnippetStore(fileURL: directory.appending(path: "snippets.yaml"))), directory)
    }

    @MainActor @Test func undoDeleteConnectionPutsItBackWithoutTouchingLaterEdits() throws {
        let (editing, directory) = editing(TwoAccountProvider())
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = try #require(editing.addFolder(in: nil))
        let a = try #require(editing.addConnection(in: folder)), b = try #require(editing.addConnection(in: folder))
        let undo = undoManager()
        #expect(act(undo) { editing.delete(.connection(a), undo: undo) })
        #expect(undo.undoActionName == "Delete “New Connection”")
        editing.edit(connection: b) { $0.host = "later" }
        undo.undo()
        #expect(editing.library.folder(folder)?.connections.map(\.id) == [a, b])
        #expect(editing.library.connection(b)?.host == "later")
    }

    @MainActor @Test func undoMoveConnection() throws {
        let (editing, directory) = editing(TwoAccountProvider())
        defer { try? FileManager.default.removeItem(at: directory) }
        let one = try #require(editing.addFolder(in: nil)), two = try #require(editing.addFolder(in: nil))
        let a = try #require(editing.addConnection(in: one))
        let undo = undoManager()
        #expect(act(undo) { editing.move(.connection(a), to: two, undo: undo) })
        #expect(undo.undoActionName == "Move “New Connection”")
        undo.undo()
        #expect(editing.library.folder(one)?.connections.map(\.id) == [a])
        #expect(editing.library.folder(two)?.connections.isEmpty == true)
    }

    @MainActor @Test func undoDeleteSnippetAfterAReload() throws {
        let (editing, directory) = snippetEditing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let groupID = try #require(editing.addGroup())
        let group = try #require(editing.group(groupID))
        let first = try #require(editing.addSnippet(to: group, connections: .empty))
        let g_groupID_x = try #require(editing.group(groupID))
        _ = try #require(editing.addSnippet(to: g_groupID_x, connections: .empty))
        let undo = undoManager()
        let snippet = try #require(editing.snippet(first))
        #expect(act(undo) { editing.deleteSnippet(snippet, undo: undo) })
        #expect(undo.undoActionName == "Delete “New Snippet”")
        try editing.store.update { library in for i in library.groups.indices { library.groups[i].id = UUID() } } // a reload's new ids
        undo.undo()
        #expect(editing.store.library.groups.count == 1)
        #expect(editing.store.library.groups[0].snippets.map(\.keyword) == [";new", ";new2"])
    }

    @MainActor @Test func undoDeleteGroup() throws {
        let (editing, directory) = snippetEditing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try #require(editing.addGroup()), b = try #require(editing.addGroup())
        let g_a_x = try #require(editing.group(a))
        _ = try #require(editing.addSnippet(to: g_a_x, connections: .empty))
        let undo = undoManager()
        let group = try #require(editing.group(a))
        #expect(act(undo) { editing.deleteGroup(group, undo: undo) })
        undo.undo()
        #expect(editing.store.library.groups.map(\.id) == [a, b])
        #expect(editing.store.library.groups[0].snippets.count == 1)
    }

    @MainActor @Test func undoMoveSnippet() throws {
        let (editing, directory) = snippetEditing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try #require(editing.addGroup()), b = try #require(editing.addGroup())
        let g_a_s = try #require(editing.group(a))
        let s = try #require(editing.addSnippet(to: g_a_s, connections: .empty))
        let undo = undoManager()
        #expect(act(undo) { editing.moveSnippet(s, to: b, at: nil, undo: undo) })
        undo.undo()
        #expect(editing.group(a)?.snippets.map(\.id) == [s])
        #expect(editing.group(b)?.snippets.isEmpty == true)
    }

    @MainActor @Test func undoMoveGroup() throws {
        let (editing, directory) = snippetEditing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let a = try #require(editing.addGroup()), b = try #require(editing.addGroup()), c = try #require(editing.addGroup())
        let undo = undoManager()
        #expect(act(undo) { editing.moveGroup(a, to: 3, undo: undo) })
        #expect(editing.store.library.groups.map(\.id) == [b, c, a])
        undo.undo()
        #expect(editing.store.library.groups.map(\.id) == [a, b, c])
    }

    @MainActor @Test func duplicateSnippetGetsAFreeKeywordAfterTheOriginal() throws {
        let (editing, directory) = snippetEditing()
        defer { try? FileManager.default.removeItem(at: directory) }
        let g = try #require(editing.addGroup())
        let group = try #require(editing.group(g))
        let a = try #require(editing.addSnippet(to: group, connections: .empty))
        let again = try #require(editing.group(g))
        _ = try #require(editing.addSnippet(to: again, connections: .empty)) // takes ;new2
        let original = try #require(editing.snippet(a))
        let copy = try #require(editing.duplicateSnippet(original, connections: .empty))
        #expect(editing.group(g)?.snippets.map(\.keyword) == [";new", ";new3", ";new2"])
        #expect(editing.snippet(copy)?.name == "New Snippet 2")
        #expect(editing.snippet(copy)?.text == original.text)
    }

    // MARK: Review fixes

    /// I3: a keyword the format rules refuse with any suffix (a space in it, from a hand-edited file) used to loop forever.
    @MainActor @Test func duplicateGivesUpWhenNoKeywordIsFree() throws {
        let (editing, directory) = snippetEditing()
        defer { try? FileManager.default.removeItem(at: directory) }
        try editing.store.update { $0.groups = [SnippetGroup(name: "G", snippets: [Snippet(name: "s", keyword: "a b", text: "x")])] }
        let original = try #require(editing.store.library.groups.first?.snippets.first)
        #expect(editing.duplicateSnippet(original, connections: .empty) == nil)
        #expect(editing.saveProblem != nil)
    }

    /// I2: a snippet keyword taken by a connection meanwhile: the undo says so and adds no clash.
    @MainActor @Test func undoDeleteSnippetRefusesAKeywordAConnectionTookMeanwhile() throws {
        let (connections, directory) = editing(TwoAccountProvider())
        defer { try? FileManager.default.removeItem(at: directory) }
        let snippets = SnippetEditing(store: connections.snippets, connections: connections.store)
        let g = try #require(snippets.addGroup())
        let group = try #require(snippets.group(g))
        let s = try #require(snippets.addSnippet(to: group, connections: .empty))
        let undo = undoManager()
        let snippet = try #require(snippets.snippet(s))
        #expect(act(undo) { snippets.deleteSnippet(snippet, undo: undo) })
        let folder = try #require(connections.addFolder(in: nil))
        let c = try #require(connections.addConnection(in: folder))
        connections.edit(connection: c) { $0.activation = ";new" }
        undo.undo()
        #expect(snippets.snippet(s) == nil)
        #expect(snippets.saveProblem?.contains(";new") == true)
    }

    /// I2: a connection's string taken by a snippet meanwhile: it comes back without it, and says so.
    @MainActor @Test func undoDeleteConnectionComesBackWithoutAStringASnippetTook() throws {
        let (connections, directory) = editing(TwoAccountProvider())
        defer { try? FileManager.default.removeItem(at: directory) }
        let folder = try #require(connections.addFolder(in: nil))
        let c = try #require(connections.addConnection(in: folder))
        connections.edit(connection: c) { $0.activation = ";web" }
        let undo = undoManager()
        #expect(act(undo) { connections.delete(.connection(c), undo: undo) })
        try connections.snippets.update { $0.groups = [SnippetGroup(name: "G", snippets: [Snippet(name: "w", keyword: ";web", text: "x")])] }
        undo.undo()
        #expect(connections.library.connection(c) != nil)
        #expect(connections.library.connection(c)?.activation == nil)
        #expect(connections.saveProblem?.contains(";web") == true)
    }

    /// I1: ⌘N, ⌘F, ⌘M and ⌘H go to Windows in a desktop tab, as before the File menu.
    @MainActor @Test func menuKeysStepAsideForADesktop() {
        #expect(!MainWindowController.menuTakesKeys(focusedSessionKind: .remoteDesktop))
        #expect(MainWindowController.menuTakesKeys(focusedSessionKind: .terminal))
        #expect(MainWindowController.menuTakesKeys(focusedSessionKind: nil))
    }

    @MainActor @Test func addSnippetWithText() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let editing = SnippetEditing(store: SnippetStore(fileURL: directory.appending(path: "snippets.yaml")))
        let groupID = try #require(editing.addGroup())
        let group = try #require(editing.group(groupID))
        let id = try #require(editing.addSnippet(to: group, connections: .empty, text: "from the clipboard"))
        #expect(editing.snippet(id)?.text == "from the clipboard")
    }
}
