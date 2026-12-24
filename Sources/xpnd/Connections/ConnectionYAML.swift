import Foundation
import Yams

enum ConnectionYAMLError: Error, Equatable {
    case malformed(String)
    case unsupportedVersion(Int)
    case duplicateIDs([String])
}

/// Shown as is: in the load-error banner and after a failed import.
extension ConnectionYAMLError: CustomStringConvertible {
    var description: String {
        switch self {
        case .malformed(let detail): "This isn't a connections file xpnd can read: \(detail)"
        case .unsupportedVersion(let version): "This file is version \(version), which this xpnd can't read."
        case .duplicateIDs(let ids): "These ids are used more than once: \(ids.joined(separator: ", "))"
        }
    }
}

enum ConnectionYAML {
    /// Raised whenever a field is added. An older xpnd keeps only the fields it knows, so on a file shared between Macs
    /// it would save over a newer one's fields; a version it doesn't know, it refuses to load or save. 2: notes and
    /// favorites (added without a raise in 0.5.0), and every field since 1.
    static let currentVersion = 2

    private struct File: Codable {
        var version: Int?
        var credential: CredentialRef?
        var sudoCredential: CredentialRef?
        var sudoUsesLogin: Bool?
        var folders: [Folder]?
    }

    private struct Folder: Codable {
        var id: UUID?
        var name: String
        var activation: String?
        var credential: CredentialRef?
        var sudoCredential: CredentialRef?
        var color: ItemColor?
        /// A raw string so a value from a newer version loads as no icon instead of failing the file.
        var icon: String?
        var connections: [Item]?
        var folders: [Folder]?
    }

    private struct Item: Codable {
        var id: UUID?
        var name: String
        var type: ConnectionType?
        var host: String
        var port: Int?
        var username: String?
        var domain: String?
        var activation: String?
        var credential: CredentialRef?
        var sudoCredential: CredentialRef?
        var color: ItemColor?
        var rdp: RDPOptions?
        var favorite: Bool?
        var notes: String?
        var advanced: Advanced?
    }

    private struct Advanced: Codable {
        var jumpHost: Jump?
        var sshOptions: String?
        var autoSudo: Bool?
    }

    private struct Jump: Codable {
        var connection: UUID?
        var text: String?
    }

    static func decode(_ yaml: String) throws(ConnectionYAMLError) -> ConnectionLibrary {
        let file: File
        do {
            // An empty document decodes to nil; treat it as an empty library.
            file = try YAMLDecoder().decode(File?.self, from: yaml) ?? File()
        } catch {
            throw .malformed(YAMLErrorText.describe(error))
        }
        let version = file.version ?? currentVersion
        guard (1...currentVersion).contains(version) else { throw .unsupportedVersion(version) }
        let library = ConnectionLibrary(credential: file.credential, sudoCredential: file.sudoCredential,
                                        folders: (file.folders ?? []).map(model),
                                        sudoUsesLogin: file.sudoUsesLogin ?? true)
        var seen = Set<UUID>()
        var dupes: [String] = []
        func visit(_ f: ConnectionFolder) {
            for id in [f.id] + f.connections.map(\.id) where !seen.insert(id).inserted {
                dupes.append(id.uuidString)
            }
            f.folders.forEach(visit)
        }
        library.folders.forEach(visit)
        guard dupes.isEmpty else { throw .duplicateIDs(dupes) }
        return library
    }

    private static func model(_ f: Folder) -> ConnectionFolder {
        ConnectionFolder(
            id: f.id ?? UUID(), name: f.name, activation: f.activation,
            credential: f.credential, sudoCredential: f.sudoCredential,
            connections: (f.connections ?? []).map { c in
                let jump: JumpHost? = c.advanced?.jumpHost.flatMap {
                    $0.connection.map(JumpHost.connection) ?? $0.text.map(JumpHost.text)
                }
                return Connection(
                    id: c.id ?? UUID(), name: c.name, type: c.type ?? .ssh, host: c.host, port: c.port,
                    username: c.username, domain: c.domain, activation: c.activation, credential: c.credential,
                    sudoCredential: c.sudoCredential, jumpHost: jump,
                    sshOptions: c.advanced?.sshOptions ?? "", autoSudo: c.advanced?.autoSudo ?? false,
                    rdp: c.rdp, color: c.color, notes: c.notes, favorite: c.favorite ?? false)
            },
            folders: (f.folders ?? []).map(model), color: f.color,
            icon: f.icon.flatMap(FolderIcon.init(rawValue:)))
    }

    private static func dto(_ f: ConnectionFolder) -> Folder {
        Folder(
            id: f.id, name: f.name, activation: f.activation,
            credential: f.credential, sudoCredential: f.sudoCredential, color: f.color, icon: f.icon?.rawValue,
            connections: f.connections.isEmpty ? nil : f.connections.map { c in
                let jump: Jump? = switch c.jumpHost {
                case .connection(let id): Jump(connection: id)
                case .text(let t): Jump(text: t)
                case nil: nil
                }
                let advanced = Advanced(jumpHost: jump,
                                        sshOptions: c.sshOptions.isEmpty ? nil : c.sshOptions,
                                        autoSudo: c.autoSudo ? true : nil)
                let hasAdvanced = jump != nil || advanced.sshOptions != nil || c.autoSudo
                return Item(id: c.id, name: c.name, type: c.type, host: c.host, port: c.port,
                            username: c.username, domain: c.domain, activation: c.activation, credential: c.credential,
                            sudoCredential: c.sudoCredential, color: c.color, rdp: c.rdp,
                            favorite: c.favorite ? true : nil, notes: c.notes.flatMap { $0.isEmpty ? nil : $0 },
                            advanced: hasAdvanced ? advanced : nil)
            },
            folders: f.folders.isEmpty ? nil : f.folders.map(dto))
    }

    static func encode(_ library: ConnectionLibrary) -> String {
        let file = File(version: currentVersion, credential: library.credential,
                        sudoCredential: library.sudoCredential,
                        sudoUsesLogin: library.sudoUsesLogin ? nil : false,
                        folders: library.folders.isEmpty ? nil : library.folders.map(dto))
        let encoder = YAMLEncoder()
        encoder.options.newLineScalarStyle = .literal
        encoder.options.allowUnicode = true // the file is for reading too: é, not \xE9
        // Plain strings/bools/enums can't fail to encode, so the fallback is unreachable.
        return (try? encoder.encode(file)) ?? ""
    }
}
