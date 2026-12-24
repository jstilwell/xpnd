import Foundation

/// Reads `~/.ssh/config` into connections for the import preview. Text only: never `ssh -G`, nothing is run.
/// `Include` and `Match` are skipped (the notes say so), as are `Host` entries that are only patterns.
enum SSHConfigImport {
    static let folderName = "SSH config"

    private struct Block {
        /// The literal names on its `Host` line: one connection each.
        let names: [String]
        var values: [String: String] = [:]
        /// Every IdentityFile: ssh tries them all.
        var keys: [String] = []
        /// Keywords xpnd doesn't map, as written, each once.
        var others: [String] = []
    }

    /// One folder of connections, one per name on a `Host` line, and notes for the preview about what was left out. A host
    /// with the same name and address as one in `existing` is skipped, so importing again adds only what's new.
    static func parse(_ text: String, existing: ConnectionLibrary = .empty) -> (library: ConnectionLibrary, notes: [String]) {
        var blocks: [Block] = []
        var current: Int? // the block that lines go to; nil before the first Host and inside Match
        var patterns = 0, sawInclude = false, sawMatch = false
        // Every Host line's names, and the block it starts (nil for patterns only): a later or earlier line that also
        // covers a block's name means ssh reads more than that block.
        var hostLines: [(names: [String], block: Int?)] = []
        var notes: [String] = []
        let wanted: Set<String> = ["hostname", "user", "port", "identityfile", "proxyjump"]
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.trimmingCharacters(in: .whitespaces)
            guard !line.isEmpty, !line.hasPrefix("#") else { continue }
            let (keyword, value) = split(line)
            switch keyword {
            case "host":
                let names = value.split(whereSeparator: \.isWhitespace).map(String.init)
                let literal = names.filter { !$0.contains(where: "*?!".contains) }
                if literal.isEmpty {
                    patterns += 1
                    current = nil
                } else {
                    blocks.append(Block(names: literal))
                    current = blocks.count - 1
                }
                hostLines.append((names, current))
            case "match":
                sawMatch = true
                current = nil
            case "include":
                sawInclude = true
            default:
                guard let index = current else { continue }
                // `ssh -i` can't say `none`, and drops a path with a % token: only the config can.
                let sayable = keyword != "identityfile" || !(value.lowercased() == "none" || value.contains("%"))
                guard wanted.contains(keyword), sayable else {
                    let written = String(line.prefix { !$0.isWhitespace && $0 != "=" })
                    if !blocks[index].others.contains(where: { $0.lowercased() == keyword }) { blocks[index].others.append(written) }
                    continue
                }
                // ssh keeps the first value it reads for an option.
                guard keyword == "identityfile" || blocks[index].values[keyword] == nil else { continue }
                guard !value.unicodeScalars.contains(where: { $0.properties.generalCategory == .control }) else {
                    notes.append("Skipped a \(display(keyword)) for \(blocks[index].names[0]): it has a control character.")
                    blocks[index].values[keyword] = ""
                    continue
                }
                if keyword == "identityfile" { blocks[index].keys.append(value) } else { blocks[index].values[keyword] = value }
            }
        }
        if patterns > 0 {
            let entries = patterns == 1 ? "1 Host entry" : "\(patterns) Host entries"
            notes.insert("Skipped \(entries) that are patterns (*, ? or !).", at: 0)
        }
        if sawInclude { notes.append("Include lines were ignored.") }
        if sawMatch { notes.append("Match blocks were ignored.") }
        let have = Set(existing.allConnections.map { [$0.name, $0.host] })
        func connection(_ name: String, _ block: Block, _ index: Int) -> Connection {
            func value(_ key: String) -> String? { block.values[key].flatMap { $0.isEmpty ? nil : $0 } }
            var port: Int?
            if let text = value("port") {
                if let n = Int(text), (1...65535).contains(n) { port = n } else {
                    notes.append("Skipped Port “\(text)” for \(name): it isn't a port number.")
                }
            }
            let refusesJump = value("proxyjump")?.lowercased() == "none"
            let jump = refusesJump ? nil : value("proxyjump").map { JumpHost.text($0) }
            // ssh applies a Host block to the name typed, so with options xpnd can't carry it connects by the alias,
            // and ssh reads the whole block (HostName included) itself. So too when another Host line covers the alias or
            // the address but not both (`Host prod-*`, `Host 10.*`, or the name again), when one covers it and may set the
            // jump this block turns off, or when the HostName has tokens (`%h`) only ssh expands.
            let hostName = value("hostname")
            let patterned = hostLines.contains {
                guard $0.block != index else { return false }
                let alias = matches($0.names, name), address = matches($0.names, hostName ?? name)
                return alias != address || (refusesJump && alias)
            }
            let tokens = hostName?.contains("%") == true
            if !block.others.isEmpty {
                let list = block.others.count == 1 ? block.others[0]
                    : block.others.dropLast().joined(separator: ", ") + " and " + block.others.last!
                notes.append("\(name) connects as “\(name)”, so ssh also reads its \(list) from ~/.ssh/config.")
            } else if patterned {
                notes.append("\(name) connects as “\(name)”, so ssh applies the same Host entries to it as before.")
            } else if tokens {
                notes.append("\(name) connects as “\(name)”, so ssh expands the % in its HostName.")
            }
            let byAlias = !block.others.isEmpty || patterned || tokens
            return Connection(name: name, host: byAlias ? name : hostName ?? name, port: port, username: value("user"),
                              jumpHost: jump, sshOptions: block.keys.map { "-i " + ShellQuote.quote($0) }.joined(separator: " "))
        }
        // A name on two Host lines is one host to ssh, which reads both blocks: its first block makes the connection.
        var seen = Set<String>()
        let parsed = blocks.enumerated().flatMap { index, block in
            block.names.filter { seen.insert($0).inserted }.map { name in
                (connection(name, block, index), block.values["hostname"] ?? name)
            }
        }
        // By alias or by address: the same host may have been imported either way.
        let connections = parsed.filter { new, hostName in
            ![new.host, new.name, hostName].contains { have.contains([new.name, $0]) }
        }.map(\.0)
        if parsed.count > connections.count {
            let n = parsed.count - connections.count
            notes.append("Skipped \(n == 1 ? "1 host" : "\(n) hosts") already in your connections.")
        }
        return (ConnectionLibrary(folders: [ConnectionFolder(name: folderName, connections: connections)]), notes)
    }

    /// ssh's `Host` matching: some pattern matches `name` and no `!pattern` does, ignoring case.
    private static func matches(_ patterns: [String], _ name: String) -> Bool {
        var hit = false
        for written in patterns {
            let negated = written.hasPrefix("!")
            guard fnmatch((negated ? String(written.dropFirst()) : written).lowercased(), name.lowercased(), 0) == 0 else { continue }
            if negated { return false }
            hit = true
        }
        return hit
    }

    /// `Keyword value`, `Keyword=value` or `Keyword = value`; the keyword lowercased, one pair of quotes taken off, and
    /// a trailing `# comment` dropped, as ssh does (checked with `ssh -G`, OpenSSH 10.5).
    private static func split(_ line: String) -> (String, String) {
        let end = line.firstIndex { $0.isWhitespace || $0 == "=" } ?? line.endIndex
        var rest = withoutComment(line[end...]).drop(while: \.isWhitespace)
        if rest.first == "=" { rest = rest.dropFirst().drop(while: \.isWhitespace) }
        var value = String(rest).trimmingCharacters(in: .whitespaces)
        if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") { value = String(value.dropFirst().dropLast()) }
        return (line[..<end].lowercased(), value)
    }

    /// `text` up to a `#` that starts a word outside double quotes.
    private static func withoutComment(_ text: Substring) -> Substring {
        var quoted = false
        var previous: Character = " "
        for index in text.indices {
            let c = text[index]
            if c == "\"" { quoted.toggle() }
            if c == "#", !quoted, previous.isWhitespace { return text[..<index] }
            previous = c
        }
        return text
    }

    private static func display(_ keyword: String) -> String {
        ["hostname": "HostName", "user": "User", "port": "Port", "identityfile": "IdentityFile", "proxyjump": "ProxyJump"][keyword] ?? keyword
    }
}
