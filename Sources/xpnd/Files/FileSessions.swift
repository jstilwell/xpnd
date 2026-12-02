import Foundation

/// The SFTP sessions behind the Files drawers and saves: one per tab socket and mode, started on first use. Each rides
/// the socket it was asked for, so it can only reach that login's server.
@MainActor final class FileSessions {
    private struct Key: Hashable {
        let socket: String
        let asRoot: Bool
    }

    private var clients: [Key: Task<Result<SFTPClient, SFTPError>, Never>] = [:]
    private var sweeper: Task<Void, Never>?
    /// How long a session may sit unused before it's closed (`SFTPClient.closeIfIdle`).
    static let idleLimit: Duration = .seconds(10)
    /// Asked only by the root handshake, when sudo prompts.
    private let sudoPassword: @MainActor (Connection.ID) async -> String?

    init(sudoPassword: @escaping @MainActor (Connection.ID) async -> String?) {
        self.sudoPassword = sudoPassword
    }

    func client(socket: String, asRoot: Bool, connectionID: Connection.ID) async throws(SFTPError) -> any RemoteFiles {
        let key = Key(socket: socket, asRoot: asRoot)
        if let cached = clients[key], case .success(let client) = await cached.value, await client.isBroken {
            if clients[key] == cached { clients[key] = nil }
            await client.close()
        }
        let task = clients[key] ?? start(key, connectionID: connectionID)
        switch await task.value {
        case .success(let client):
            await client.touch()
            return client
        case .failure(let error):
            if clients[key] == task { clients[key] = nil } // the next call tries again
            throw error
        }
    }

    /// Closes the sessions of sockets that aren't in `liveSockets`: their tab closed or its ssh ended.
    func prune(liveSockets: Set<String>) {
        for (key, task) in clients where !liveSockets.contains(key.socket) {
            clients[key] = nil
            Task { if case .success(let client) = await task.value { await client.close() } }
        }
    }

    /// The folder the tab's shell is in, or nil when the server can't say (`SFTPLaunch.shellFolderCommand`).
    func shellFolder(socket: String) async -> String? {
        guard let output = try? await ProcessRunner.run(SFTPLaunch.ssh, arguments: SFTPLaunch.shellFolderArguments(socket: socket),
                                                        timeoutMs: 10_000),
              output.status == 0 else { return nil }
        return SFTPLaunch.shellFolder(from: Data(output.stdout.utf8))
    }

    /// The tab's drawer for the login it runs now: made on first use, and made again when a shell tab's ssh run (and
    /// so its socket) changes. nil while the tab has no login up.
    func drawer(for session: TerminalSession) -> FilesDrawerModel? {
        guard let connectionID = session.filesConnectionID, let socket = session.host.uploadSocket else { return nil }
        if let model = session.files, session.filesSocket == socket { return model }
        let model = FilesDrawerModel(
            client: { [weak self, weak session] asRoot throws(SFTPError) in
                // Only the login this drawer was made for: the tab's next ssh run may reach another server.
                guard let self, session?.host.uploadSocket == socket else { throw .closed("not connected") }
                return try await self.client(socket: socket, asRoot: asRoot, connectionID: connectionID)
            },
            shellFolder: { [weak self] in await self?.shellFolder(socket: socket) },
            lastFolder: session.lastFilesFolder)
        session.files = model
        session.filesSocket = socket
        Task { await model.start() }
        return model
    }

    private func start(_ key: Key, connectionID: Connection.ID) -> Task<Result<SFTPClient, SFTPError>, Never> {
        let arguments = key.asRoot ? SFTPLaunch.rootArguments(socket: key.socket) : SFTPLaunch.userArguments(socket: key.socket)
        let sudoPassword = sudoPassword
        let task = Task { () async -> Result<SFTPClient, SFTPError> in
            do throws(SFTPError) {
                return .success(try await SFTPConnector.connect(
                    executable: SFTPLaunch.ssh, arguments: arguments, asRoot: key.asRoot,
                    password: { await sudoPassword(connectionID) }))
            } catch {
                return .failure(error)
            }
        }
        clients[key] = task
        sweepWhileOpen()
        return task
    }

    /// Closes idle sessions every 2 s while any is open.
    private func sweepWhileOpen() {
        guard sweeper == nil else { return }
        sweeper = Task { [weak self] in
            while true {
                try? await Task.sleep(for: .seconds(2))
                guard let self, await self.closeIdle() else { return }
            }
        }
    }

    /// Closes the sessions idle past `idleLimit`; false, with the sweep ended, once none is left.
    private func closeIdle() async -> Bool {
        for (key, task) in clients {
            guard case .success(let client) = await task.value else { continue }
            if await client.closeIfIdle(after: Self.idleLimit), clients[key] == task { clients[key] = nil }
        }
        guard clients.isEmpty else { return true }
        sweeper = nil
        return false
    }
}
