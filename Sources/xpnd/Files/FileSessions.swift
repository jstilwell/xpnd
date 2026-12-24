import Foundation

/// The SFTP sessions behind the Files drawers and saves: one per tab socket and mode, started on first use. Each rides
/// the socket it was asked for, so it can only reach that login's server.
@MainActor final class FileSessions {
    private struct Key: Hashable {
        let socket: String
        let asRoot: Bool
    }

    /// Starts a session over `socket`; `password` is asked only by the root handshake, when sudo prompts.
    typealias Connect = @Sendable (_ socket: String, _ asRoot: Bool, _ password: @escaping @Sendable () async -> String?)
        async throws(SFTPError) -> SFTPClient

    static let liveConnect: Connect = { socket, asRoot, password throws(SFTPError) in
        try await SFTPConnector.connect(
            executable: SFTPLaunch.ssh,
            arguments: asRoot ? SFTPLaunch.rootArguments(socket: socket) : SFTPLaunch.userArguments(socket: socket),
            asRoot: asRoot, password: password)
    }

    private var clients: [Key: Task<Result<SFTPClient, SFTPError>, Never>] = [:]
    /// Starts still running, such as a root session waiting for its sudo password: the sweep never waits on one.
    private var connecting: [Key: Task<Result<SFTPClient, SFTPError>, Never>] = [:]
    private var sweeper: Task<Void, Never>?
    /// How long a session may sit unused before it's closed (`SFTPClient.closeIfIdle`), and how often that's checked.
    private let idleLimit: Duration
    private let sweepEvery: Duration
    private let sudoPassword: @MainActor (Connection.ID) async -> String?
    private let connect: Connect

    init(sudoPassword: @escaping @MainActor (Connection.ID) async -> String?, connect: @escaping Connect = liveConnect,
         idleLimit: Duration = .seconds(10), sweepEvery: Duration = .seconds(2)) {
        self.sudoPassword = sudoPassword
        self.connect = connect
        self.idleLimit = idleLimit
        self.sweepEvery = sweepEvery
    }

    func client(socket: String, asRoot: Bool, connectionID: Connection.ID) async throws(SFTPError) -> any RemoteFiles {
        let key = Key(socket: socket, asRoot: asRoot)
        if let cached = clients[key], case .success(let client) = await cached.value {
            if await client.touch() { return client }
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
        let sudoPassword = sudoPassword, connect = connect
        let task = Task { () async -> Result<SFTPClient, SFTPError> in
            do throws(SFTPError) {
                return .success(try await connect(key.socket, key.asRoot) { await sudoPassword(connectionID) })
            } catch {
                return .failure(error)
            }
        }
        clients[key] = task
        connecting[key] = task
        Task { [weak self] in
            _ = await task.value
            if self?.connecting[key] == task { self?.connecting[key] = nil }
        }
        sweepWhileOpen()
        return task
    }

    /// Closes idle sessions every `sweepEvery` while any is open.
    private func sweepWhileOpen() {
        guard sweeper == nil else { return }
        sweeper = Task { [weak self, sweepEvery] in
            while true {
                try? await Task.sleep(for: sweepEvery)
                guard let self, await self.closeIdle() else { return }
            }
        }
    }

    /// Closes the sessions idle past `idleLimit`; false, with the sweep ended, once none is left. A start still running
    /// is skipped: a root one can wait as long as the password does, and other tabs' sessions would stay open meanwhile.
    private func closeIdle() async -> Bool {
        for (key, task) in clients where connecting[key] != task {
            guard case .success(let client) = await task.value else { continue }
            if await client.closeIfIdle(after: idleLimit), clients[key] == task { clients[key] = nil }
        }
        guard clients.isEmpty else { return true }
        sweeper = nil
        return false
    }
}
