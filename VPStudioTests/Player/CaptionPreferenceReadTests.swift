import Foundation
import GRDB
import Testing
@testable import VPStudio

@Suite("Committed caption preference reads")
struct CaptionPreferenceReadTests {
    @Test(arguments: [false, true])
    func aSaveDuringTheDatabaseReadDiscardsTheOldValueOrError(failsFirstRead: Bool) async throws {
        let store = try Store()
        let captured = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let reader = Task {
            try await store.read(requiresSuccessfulWrite: false, firstLoad: { [finish = finish.stream] in
                captured.continuation.yield(())
                await Self.wait(finish)
                if failsFirstRead { throw IssueFixture.readFailed }
            })
        }
        await Self.wait(captured.stream)
        let write = await store.save("48")
        try await write.value
        finish.continuation.finish()

        #expect(try await reader.value == "48")
        #expect(await store.loadCount == 2)
    }

    @Test func anOlderFailedWriteCannotHideANewerSuccessfulAppearance() async throws {
        let store = try Store()
        let finishOldWrite = AsyncStream<Void>.makeStream()
        let old = await store.save("old", waitingFor: finishOldWrite.stream, fail: true)
        let captured = AsyncStream<Void>.makeStream()
        let reader = Task {
            try await store.read(requiresSuccessfulWrite: true, snapshotTaken: {
                captured.continuation.yield(())
            })
        }
        await Self.wait(captured.stream)
        let latest = await store.save("new")
        finishOldWrite.continuation.finish()
        await #expect(throws: IssueFixture.writeFailed) { try await old.value }
        try await latest.value

        #expect(try await reader.value == "new")
        #expect(await store.loadCount == 1)
    }

    @Test func theLatestWriteFailureStillReportsAppearanceFailureButAllowsSavedSize() async throws {
        let store = try Store()
        let failed = await store.save("unsaved", fail: true)
        await #expect(throws: IssueFixture.writeFailed) { try await failed.value }
        await #expect(throws: IssueFixture.writeFailed) { _ = try await store.read(requiresSuccessfulWrite: true) }
        #expect(await store.loadCount == 0)
        #expect(try await store.read(requiresSuccessfulWrite: false) == "24")
        #expect(await store.loadCount == 1)
    }

    @Test func aCancelledSurfaceDoesNotReceiveTheReadResult() async throws {
        let store = try Store()
        let captured = AsyncStream<Void>.makeStream()
        let finish = AsyncStream<Void>.makeStream()
        let reader = Task {
            try await store.read(requiresSuccessfulWrite: false, firstLoad: { [finish = finish.stream] in
                captured.continuation.yield(())
                await Self.wait(finish)
            })
        }
        await Self.wait(captured.stream)
        reader.cancel()
        finish.continuation.finish()
        await #expect(throws: CancellationError.self) { _ = try await reader.value }
    }

    private enum IssueFixture: Error, Equatable { case readFailed, writeFailed }

    private actor Store {
        private let db: DatabaseQueue
        private var revision: UInt64 = 0
        private var pending: Task<Void, Error>?
        private(set) var loadCount = 0

        init() throws {
            let db = try DatabaseQueue()
            try db.write {
                try $0.execute(sql: "CREATE TABLE settings (value TEXT NOT NULL); INSERT INTO settings VALUES ('24')")
            }
            self.db = db
        }

        func save(_ value: String, waitingFor gate: AsyncStream<Void>? = nil, fail: Bool = false) -> Task<Void, Error> {
            revision &+= 1
            let previous = pending
            let task = Task {
                _ = await previous?.result
                if let gate {
                    var arrival = gate.makeAsyncIterator()
                    _ = await arrival.next()
                }
                if fail { throw IssueFixture.writeFailed }
                try await db.write { try $0.execute(sql: "UPDATE settings SET value = ?", arguments: [value]) }
            }
            pending = task
            return task
        }

        func read(requiresSuccessfulWrite: Bool, snapshotTaken: (@Sendable () -> Void)? = nil,
                  firstLoad: (@Sendable () async throws -> Void)? = nil) async throws -> String {
            try await SavedCaptionPreferenceRead.read(requiresSuccessfulWrite: requiresSuccessfulWrite, snapshot: {
                snapshotTaken?()
                return .init(revision: revision, pendingWrite: pending)
            }, load: {
                loadCount += 1
                let first = loadCount == 1
                let saved = try await db.read { try String.fetchOne($0, sql: "SELECT value FROM settings") ?? "" }
                if first { try await firstLoad?() }
                return saved
            })
        }
    }

    private static func wait(_ stream: AsyncStream<Void>) async {
        var arrival = stream.makeAsyncIterator()
        _ = await arrival.next()
    }
}
