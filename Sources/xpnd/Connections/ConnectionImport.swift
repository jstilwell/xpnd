import Foundation

enum ConnectionImport {
    private static func custom(_ s: String?) -> String? { s.flatMap { $0.isEmpty ? nil : $0 } }

    private static func activations(_ library: ConnectionLibrary) -> Set<String> { Set(library.customActivations) }

    /// The derived strings `library`'s folders hold now: an imported connection's string would take one over (it yields
    /// to connections), so it conflicts as a custom string does. A same-named imported folder merges into the folder,
    /// so only connections are checked against these.
    private static func derived(_ library: ConnectionLibrary) -> Set<String> {
        let namespace = KeywordNamespace(snippets: .empty, connections: library)
        return Set(library.allFolders.filter { $0.activation == nil }.compactMap { namespace.effectiveActivation(ofFolder: $0.id).string })
    }

    private static func connectionStrings(_ library: ConnectionLibrary) -> Set<String> {
        Set(library.allConnections.compactMap { custom($0.activation) })
    }

    /// `library` with its custom strings that are in `reserved` (snippet keywords: a string owned in both files
    /// triggers neither) taken off, and those strings, sorted. A connection keeps no string; a folder goes back to
    /// its derived one, which yields to snippets by itself.
    static func removing(_ reserved: Set<String>, from library: ConnectionLibrary) -> (ConnectionLibrary, [String]) {
        var removed: Set<String> = []
        func strip(_ f: ConnectionFolder) -> ConnectionFolder {
            var f = f
            if let a = custom(f.activation), reserved.contains(a) { f.activation = nil; removed.insert(a) }
            for i in f.connections.indices {
                if let a = custom(f.connections[i].activation), reserved.contains(a) {
                    f.connections[i].activation = nil
                    removed.insert(a)
                }
            }
            f.folders = f.folders.map(strip)
            return f
        }
        var library = library
        library.folders = library.folders.map(strip)
        return (library, removed.sorted())
    }

    /// Custom activation strings present in both, sorted.
    static func conflicts(incoming: ConnectionLibrary, existing: ConnectionLibrary) -> [String] {
        activations(incoming).intersection(activations(existing))
            .union(connectionStrings(incoming).intersection(derived(existing))).sorted()
    }

    /// Folders merge by exact name, recursively. `.replace` removes the existing owner of a
    /// conflicting string (a folder owner keeps its contents but loses its string). The file's global and folder
    /// credentials fill levels that have none here and no connection either, since one would inherit it and log in
    /// differently; an incoming connection that would then inherit another credential than the file gave it keeps the
    /// file's as its own.
    static func merge(_ incoming: ConnectionLibrary, into existing: ConnectionLibrary, choice: ConflictChoice) -> ConnectionLibrary {
        merging(incoming, into: existing, choice: choice).result
    }

    /// `merge`, and each incoming connection's ID in the result -> its ID in `incoming`.
    private static func merging(
        _ incoming: ConnectionLibrary, into existing: ConnectionLibrary, choice: ConflictChoice
    ) -> (result: ConnectionLibrary, origin: [UUID: UUID]) {
        let existingIDs = Set(existing.allFolders.flatMap { [$0.id] + $0.connections.map(\.id) })
        var renamed: [UUID: UUID] = [:]
        var origin: [UUID: UUID] = [:]
        func fresh(_ id: UUID) -> UUID {
            guard existingIDs.contains(id) else { return id }
            let new = UUID()
            renamed[id] = new
            return new
        }
        func reid(_ f: ConnectionFolder) -> ConnectionFolder {
            var f = f
            f.id = fresh(f.id)
            for i in f.connections.indices {
                let old = f.connections[i].id
                f.connections[i].id = fresh(old)
                origin[f.connections[i].id] = old
            }
            f.folders = f.folders.map(reid)
            return f
        }
        func rejump(_ f: ConnectionFolder) -> ConnectionFolder {
            var f = f
            for i in f.connections.indices {
                if case .connection(let id)? = f.connections[i].jumpHost, let new = renamed[id] {
                    f.connections[i].jumpHost = .connection(new)
                }
            }
            f.folders = f.folders.map(rejump)
            return f
        }
        let incomingFolders = incoming.folders.map(reid).map(rejump)

        let blocked = choice == .skip ? activations(existing).union(derived(existing)) : []
        // Removed connection -> the connection that now holds its string.
        var redirect: [UUID: UUID] = [:]
        let existingOwner = Dictionary(
            existing.allConnections.compactMap { c in custom(c.activation).map { ($0, c.id) } },
            uniquingKeysWith: { a, _ in a })
        var adopted = Set<UUID>()
        func dropBlocked(_ list: [Connection]) -> [Connection] {
            list.filter { c in
                guard let a = custom(c.activation), blocked.contains(a) else { return true }
                if let owner = existingOwner[a] { redirect[c.id] = owner }
                return false
            }
        }
        func adopt(_ f: ConnectionFolder) -> ConnectionFolder {
            var f = f
            if let a = custom(f.activation), blocked.contains(a) { f.activation = nil }
            f.connections = dropBlocked(f.connections)
            f.folders = f.folders.map(adopt)
            return f
        }
        /// A connection this library already has exactly as the file does (an export imported again): not added twice,
        /// and an incoming jump through it goes to the one here.
        func alreadyHere(_ c: Connection) -> Bool {
            guard let old = origin[c.id], old != c.id, let theirs = incoming.connection(old), theirs == existing.connection(old)
            else { return false }
            redirect[c.id] = old
            return true
        }
        func mergeFolders(_ target: inout [ConnectionFolder], _ new: [ConnectionFolder]) {
            for f in new {
                if let i = target.firstIndex(where: { $0.name == f.name }) {
                    target[i].connections += dropBlocked(f.connections.filter { !alreadyHere($0) })
                    if !target[i].allConnections.contains(where: { existingIDs.contains($0.id) }) {
                        if target[i].credential == nil { target[i].credential = f.credential }
                        if target[i].sudoCredential == nil { target[i].sudoCredential = f.sudoCredential }
                    }
                    if let a = custom(f.activation), custom(target[i].activation) != a {
                        let clashes = activations(existing).contains(a)
                        if clashes ? choice == .replace : custom(target[i].activation) == nil {
                            target[i].activation = a
                            adopted.insert(target[i].id)
                        }
                    }
                    mergeFolders(&target[i].folders, f.folders)
                } else {
                    target.append(adopt(f))
                }
            }
        }
        var result = existing
        if existing.allConnections.isEmpty {
            if result.credential == nil { result.credential = incoming.credential }
            if result.sudoCredential == nil { result.sudoCredential = incoming.sudoCredential }
        }
        mergeFolders(&result.folders, incomingFolders)

        if choice == .replace {
            // Anything not carrying an original ID is incoming; its strings evict the original owners.
            var claimedConn: [String: UUID] = [:]
            for f in result.allFolders {
                for c in f.connections where !existingIDs.contains(c.id) {
                    if let a = custom(c.activation) { claimedConn[a] = c.id }
                }
            }
            let claimed = Set(result.allFolders.flatMap { f in
                (existingIDs.contains(f.id) && !adopted.contains(f.id) ? [] : [f.activation])
                    + f.connections.filter { !existingIDs.contains($0.id) }.map(\.activation)
            }.compactMap(custom))
            func evict(_ f: inout ConnectionFolder) {
                if existingIDs.contains(f.id), !adopted.contains(f.id),
                   let a = custom(f.activation), claimed.contains(a) { f.activation = "" }
                f.connections.removeAll { c in
                    guard existingIDs.contains(c.id), let a = custom(c.activation), claimed.contains(a) else { return false }
                    if let survivor = claimedConn[a] { redirect[c.id] = survivor }
                    return true
                }
                for i in f.folders.indices { evict(&f.folders[i]) }
            }
            for i in result.folders.indices { evict(&result.folders[i]) }
        }
        // Repoint jumps that referenced a removed connection.
        func repoint(_ f: inout ConnectionFolder) {
            for i in f.connections.indices {
                if case .connection(let id)? = f.connections[i].jumpHost, let to = redirect[id] {
                    f.connections[i].jumpHost = .connection(to)
                }
            }
            for i in f.folders.indices { repoint(&f.folders[i]) }
        }
        if !redirect.isEmpty { for i in result.folders.indices { repoint(&result.folders[i]) } }

        // Otherwise a connection whose file gave it one password would get this Mac's for its folder, or none.
        let merged = result
        func pin(_ f: inout ConnectionFolder) {
            for i in f.connections.indices {
                let id = f.connections[i].id
                guard let old = origin[id] else { continue }
                if let want = incoming.loginCredential(for: old)?.ref, merged.loginCredential(for: id)?.ref != want {
                    f.connections[i].credential = want
                }
                if let want = incoming.sudoCredential(for: old), want.source != .login,
                   merged.sudoCredential(for: id)?.ref != want.ref {
                    f.connections[i].sudoCredential = want.ref
                }
            }
            for i in f.folders.indices { pin(&f.folders[i]) }
        }
        for i in result.folders.indices { pin(&result.folders[i]) }
        return (result, origin)
    }

    /// What the import confirmation shows: what's added, and what happens to existing connections.
    struct Preview: Equatable {
        let added: [PreviewRow]
        /// Names of existing connections the merge removes (Replace evicts a string's old owner).
        let removed: [String]
        /// Existing connections whose saved jump host moves to an incoming connection.
        let rejumped: [Rejump]
    }

    struct Rejump: Equatable {
        let name: String
        /// The new jump host's name.
        let jumpHost: String
    }

    /// One connection the merge would add, as the import confirmation shows it.
    struct PreviewRow: Identifiable, Equatable {
        let id: Connection.ID
        let name: String
        /// `user@host:port`, without `user@` when no user resolves.
        let address: String
        /// The text, or the saved connection's name; nil for none.
        let jumpHost: String?
        /// The RDP gateway host; nil otherwise.
        let gateway: String?
        /// Verbatim, since they run on connect.
        let sshOptions: String
        /// Every saved password or key its servers could get.
        let logins: [Login]
    }

    struct Login: Hashable {
        /// What it's for: "Signs in with".
        let label: String
        /// The item's title, and whether the file picks it or it's inherited here. An item the file picks is still
        /// looked up in this user's password manager and its title is the file's, so what's looked up is said too.
        let text: String
    }

    /// `text` with every control and format character shown, so a newline, escape or bidi override
    /// can't hide part of an option in the import preview.
    static func visible(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\n": out += "⏎"
            case "\t": out += "⇥"
            // C0 and DEL have Control Pictures: ␛, ␍, ␀…
            case "\u{0}"..."\u{1F}": out.unicodeScalars.append(Unicode.Scalar(0x2400 + scalar.value)!)
            case "\u{7F}": out += "␡"
            default:
                switch scalar.properties.generalCategory {
                case .control, .format: out += "<U+\(String(scalar.value, radix: 16, uppercase: true))>"
                default: out.unicodeScalars.append(scalar)
                }
            }
        }
        return out
    }

    /// What the merge with `choice` would do, each list in tree order.
    static func preview(incoming: ConnectionLibrary, existing: ConnectionLibrary, choice: ConflictChoice) -> Preview {
        let have = Set(existing.allConnections.map(\.id))
        // Colliding incoming IDs are re-keyed, so every added connection is outside `have`.
        let (merged, origin) = merging(incoming, into: existing, choice: choice)
        let removed = existing.allConnections.filter { merged.connection($0.id) == nil }.map(\.name)
        let rejumped = existing.allConnections.compactMap { old -> Rejump? in
            // Also catches an old dangling jump whose id an incoming connection brings.
            guard case .connection(let to)? = merged.connection(old.id)?.jumpHost, !have.contains(to),
                  let target = merged.connection(to) else { return nil }
            return Rejump(name: old.name, jumpHost: target.name)
        }
        let added = merged.allConnections.filter { !have.contains($0.id) }.map { c in
            let jump: String? = switch c.jumpHost {
            case nil: nil
            case .text(let text): text
            case .connection(let id): merged.connection(id)?.name ?? "A missing connection"
            }
            let login = merged.loginUser(for: c).map { u in
                guard c.type == .rdp else { return u }
                let (user, domain) = RDPLogin.split(username: u, domain: c.domain)
                return domain.map { "\($0)\\" + user } ?? user
            }
            let user = login.map { "\($0)@" } ?? ""
            let host = c.host.contains(":") && !c.host.hasPrefix("[") ? "[\(c.host)]" : c.host
            let old = origin[c.id] ?? c.id
            var logins: [Login] = []
            func add(_ label: String, _ ref: CredentialRef, named: CredentialRef?) {
                let whose = ref == named ? "the file picks item \(ref.item) in vault \(ref.vault)" : "yours"
                logins.append(Login(label: label, text: "“\(ref.title)” (\(whose))"))
            }
            let own = merged.loginCredential(for: c.id)?.ref, named = incoming.loginCredential(for: old)?.ref
            if let own { add("Signs in with", own, named: named) }
            let gateway = c.type == .rdp ? c.rdp?.gateway.flatMap { $0.host.isEmpty ? nil : $0 } : nil
            if let gateway, let ref = gateway.credential ?? own { add("Gateway signs in with", ref, named: gateway.credential ?? named) }
            // Files asks for it too, for root, so one that runs no sudo by itself lists it unless it's the login again.
            if c.type == .ssh, let sudo = merged.sudoCredential(for: c.id), sudo.ref.hasPassword, c.autoSudo || sudo.source != .login {
                add(c.autoSudo ? "Runs sudo -i with" : "Sudo password, when you ask for root", sudo.ref, named: incoming.sudoCredential(for: old)?.ref)
            }
            return PreviewRow(id: c.id, name: c.name, address: "\(user)\(host):\(c.effectivePort)",
                              jumpHost: jump, gateway: gateway?.host, sshOptions: c.sshOptions, logins: logins)
        }
        return Preview(added: added, removed: removed, rejumped: rejumped)
    }

    /// Undoes the import that turned `before` into `after`, in `current` (the library as it is now): each connection
    /// it added goes, each existing one it changed or removed comes back as it was, a folder's own settings it changed
    /// (a string it took) go back, and a folder it added goes once empty. Anything edited since is left alone.
    static func undo(before: ConnectionLibrary, after: ConnectionLibrary, in current: ConnectionLibrary) -> ConnectionLibrary {
        var result = current
        /// `c` without a custom string something else in `result` holds now (an edited import that took it): the store
        /// refuses a duplicate, and that would drop the whole undo.
        func free(_ c: Connection) -> Connection {
            var others = result
            others.remove(.connection(c.id))
            guard let string = custom(c.activation), activations(others).contains(string) else { return c }
            var c = c
            c.activation = nil
            return c
        }
        let oldConnections = Set(before.allConnections.map(\.id)), oldFolders = Set(before.allFolders.map(\.id))
        for added in after.allConnections where !oldConnections.contains(added.id) && result.connection(added.id) == added {
            result.remove(.connection(added.id))
        }
        for old in before.allConnections {
            let imported = after.connection(old.id)
            guard imported != old else { continue }
            if let imported {
                if result.connection(old.id) == imported {
                    let back = free(old)
                    result.editConnection(old.id) { $0 = back }
                }
            } else if result.connection(old.id) == nil, let place = before.placement(of: .connection(old.id)) {
                result.restore(.connection(free(old)), at: place)
            }
        }
        /// A folder without its contents: what the import may have changed in it.
        func own(_ f: ConnectionFolder) -> ConnectionFolder {
            var f = f
            f.connections = []
            f.folders = []
            return f
        }
        for old in before.allFolders {
            guard let imported = after.folder(old.id), own(imported) != own(old),
                  let now = result.folder(old.id), own(now) == own(imported) else { continue }
            var back = own(old)
            if let string = custom(back.activation), activations(result).contains(string) { back.activation = nil }
            result.editFolder(old.id) { f in
                let kept = (f.connections, f.folders)
                f = back
                (f.connections, f.folders) = kept
            }
        }
        // Innermost first, so a nested added folder empties its parent.
        for added in after.allFolders.reversed() where !oldFolders.contains(added.id) {
            if let now = result.folder(added.id), now.connections.isEmpty, now.folders.isEmpty { result.remove(.folder(added.id)) }
        }
        if result.credential == after.credential { result.credential = before.credential }
        if result.sudoCredential == after.sudoCredential { result.sudoCredential = before.sudoCredential }
        if result.sudoUsesLogin == after.sudoUsesLogin { result.sudoUsesLogin = before.sudoUsesLogin }
        return result
    }

    /// `folders == nil` exports everything; selected folders keep their whole subtree.
    static func export(_ library: ConnectionLibrary, folders: Set<ConnectionFolder.ID>?) -> String {
        guard let folders else { return ConnectionYAML.encode(library) }
        func pick(_ list: [ConnectionFolder]) -> [ConnectionFolder] {
            list.flatMap { folders.contains($0.id) ? [$0] : pick($0.folders) }
        }
        return ConnectionYAML.encode(ConnectionLibrary(folders: pick(library.folders)))
    }
}
