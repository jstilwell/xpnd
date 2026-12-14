import Foundation
import os
import Testing
@testable import xpnd

/// Sessions over the local `sftp-server` instead of a tab's socket: nothing connects anywhere.
@MainActor struct FileSessionsTests {
    /// What the fake connect does: how many starts there were, and whether a root start waits for `release`.
    final class Connector: Sendable {
        private let state = OSAllocatedUnfairLock(initialState: (starts: 0, failNext: false, gate: [CheckedContinuation<Void, Never>]()))
        let holdsRoot: Bool

        init(holdsRoot: Bool = false) { self.holdsRoot = holdsRoot }

        var starts: Int { state.withLock { $0.starts } }
        func failNext() { state.withLock { $0.failNext = true } }
        func release() { for gate in state.withLock({ s in defer { s.gate = [] }; return s.gate }) { gate.resume() } }

        var connect: FileSessions.Connect {
            { [self] _, asRoot, _ throws(SFTPError) in
                let fail = state.withLock { s in
                    s.starts += 1
                    defer { s.failNext = false }
                    return s.failNext
                }
                if fail { throw .closed("refused") }
                if asRoot && holdsRoot { await withCheckedContinuation { gate in state.withLock { $0.gate.append(gate) } } }
                return try await SFTPClient(transport: SFTPProcess(executable: URL(filePath: "/usr/libexec/sftp-server"), arguments: []))
            }
        }
    }

    private let id = Connection.ID()

    private func sessions(_ connector: Connector, idleLimit: Duration = .seconds(60)) -> FileSessions {
        FileSessions(sudoPassword: { _ in nil }, connect: connector.connect, idleLimit: idleLimit, sweepEvery: .milliseconds(20))
    }

    private func client(_ s: FileSessions, _ socket: String = "/tmp/a", asRoot: Bool = false) async throws -> SFTPClient {
        try #require(try await s.client(socket: socket, asRoot: asRoot, connectionID: id) as? SFTPClient)
    }

    @Test func oneSessionPerSocketAndMode() async throws {
        let connector = Connector()
        let s = sessions(connector)
        let first = try await client(s)
        #expect(try await client(s) === first)
        #expect(try await client(s, "/tmp/b") !== first)
        #expect(connector.starts == 2)
        s.prune(liveSockets: [])
    }

    /// A failed start isn't kept: a failed root connect would otherwise fail every later "As root" without asking again.
    @Test func aFailedStartIsTriedAgain() async throws {
        let connector = Connector()
        let s = sessions(connector)
        connector.failNext()
        await #expect(throws: SFTPError.self) { try await client(s) }
        _ = try await client(s)
        #expect(connector.starts == 2)
        s.prune(liveSockets: [])
    }

    @Test func aBrokenSessionIsReplaced() async throws {
        let connector = Connector()
        let s = sessions(connector)
        let first = try await client(s)
        _ = await first.closeIfIdle(after: .zero) // marks it broken, as a failed request does
        #expect(try await client(s) !== first)
        s.prune(liveSockets: [])
    }

    @Test func pruningClosesSessionsOfGoneSockets() async throws {
        let connector = Connector()
        let s = sessions(connector)
        let kept = try await client(s, "/tmp/a")
        _ = try await client(s, "/tmp/b")
        s.prune(liveSockets: ["/tmp/a"])
        #expect(try await client(s, "/tmp/a") === kept)
        _ = try await client(s, "/tmp/b")
        #expect(connector.starts == 3)
        s.prune(liveSockets: [])
    }

    /// A root start waiting on its sudo password must not hold up closing another tab's idle session, which keeps that
    /// tab's ssh master (and so the tab) alive.
    @Test func theSweepDoesntWaitForAPendingStart() async throws {
        let connector = Connector(holdsRoot: true)
        let s = sessions(connector, idleLimit: .milliseconds(50))
        let idle = try await client(s, "/tmp/a")
        let root = Task { try? await s.client(socket: "/tmp/b", asRoot: true, connectionID: id) }
        // A far bound: the parallel suite can hold the main actor for seconds.
        for _ in 0..<3000 where !(await idle.isBroken) { try await Task.sleep(for: .milliseconds(10)) }
        #expect(await idle.isBroken)
        connector.release()
        _ = await root.value
        s.prune(liveSockets: [])
    }
}
