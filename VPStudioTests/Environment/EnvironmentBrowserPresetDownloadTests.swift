#if os(visionOS) && targetEnvironment(simulator)
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Environment browser preset downloads")
struct EnvironmentBrowserPresetDownloadTests {
    @Test func anotherAddOrWrongCancelCannotRetireAnActiveDownload() async throws {
        let downloads = EnvironmentBrowserPresetDownloads()
        let gate = InstallGate()
        var refreshes = 0
        let install = try #require(downloads.start(presetID: "one", canInstall: { true },
            install: { try await gate.hold() }, errorMessage: { _ in "Download failed." },
            onInstalled: { refreshes += 1 }))
        await gate.waitUntilHeld()
        #expect(downloads.state(for: "one") == .downloading)
        #expect(downloads.state(for: "two") == .waiting)
        #expect(downloads.start(presetID: "two", canInstall: { true }, install: { Issue.record("Started a second install") },
            errorMessage: { _ in "" }, onInstalled: {}) == nil)
        downloads.cancel(presetID: "two")
        #expect(!install.isCancelled)
        gate.finish(.success(()))
        await install.value
        #expect(refreshes == 1)
        #expect(downloads.state(for: "two") == .available)
    }

    @Test func cancellationAndSameRoomRetryRejectTheLateOriginalResult() async throws {
        let downloads = EnvironmentBrowserPresetDownloads()
        let original = InstallGate()
        let replacement = InstallGate()
        var refreshes = 0
        func start(_ gate: InstallGate) throws -> Task<Void, Never> {
            try #require(downloads.start(presetID: "one", canInstall: { true },
                install: { try await gate.hold() }, errorMessage: { _ in "Download failed." },
                onInstalled: { refreshes += 1 }))
        }
        let first = try start(original)
        await original.waitUntilHeld()
        downloads.cancel(presetID: "one")
        #expect(first.isCancelled)
        #expect(downloads.state(for: "one") == .available)
        let second = try start(replacement)
        await replacement.waitUntilHeld()
        // Match a reply/commit that had already won the race with Cancel.
        original.finish(.success(()))
        await first.value
        #expect(refreshes == 0)
        #expect(downloads.state(for: "one") == .downloading)
        replacement.finish(.success(()))
        await second.value
        #expect(refreshes == 1)
        #expect(downloads.state(for: "one") == .available)
    }

    @Test func failureIsLocalAndExplicitRetryClearsIt() async throws {
        let downloads = EnvironmentBrowserPresetDownloads()
        let first = try #require(downloads.start(presetID: "one", canInstall: { true },
            install: { throw FixtureError.offline }, errorMessage: { _ in "Room server unavailable." },
            onInstalled: { Issue.record("Refreshed after failure") }))
        await first.value
        #expect(downloads.state(for: "one") == .failed("Room server unavailable."))
        #expect(downloads.state(for: "two") == .available)
        var refreshed = false
        let retry = try #require(downloads.start(presetID: "one", canInstall: { true },
            install: {}, errorMessage: { _ in "" }, onInstalled: { refreshed = true }))
        #expect(downloads.state(for: "one") == .downloading)
        await retry.value
        #expect(refreshed)
        #expect(downloads.state(for: "one") == .available)
    }

    @Test func aCommittedDownloadDoesNotReofferAddDuringCatalogRefresh() async throws {
        let downloads = EnvironmentBrowserPresetDownloads()
        let catalogRead = InstallGate()
        let install = try #require(downloads.start(presetID: "one", canInstall: { true },
            install: {}, errorMessage: { _ in "Download failed." },
            onInstalled: { try? await catalogRead.hold() }))
        await catalogRead.waitUntilHeld()
        #expect(downloads.state(for: "one") == .downloading)
        #expect(downloads.state(for: "two") == .waiting)
        catalogRead.finish(.success(()))
        await install.value
        #expect(downloads.state(for: "one") == .available)
    }

    @Test func resetAndReplacedCatalogCannotPublishCompletion() async throws {
        for reset in [true, false] {
            let downloads = EnvironmentBrowserPresetDownloads()
            let gate = InstallGate()
            var ownsCatalog = true
            let install = try #require(downloads.start(presetID: "one", canInstall: { ownsCatalog },
                install: { try await gate.hold() }, errorMessage: { _ in "Download failed." },
                onInstalled: { Issue.record("Obsolete catalog was refreshed") }))
            await gate.waitUntilHeld()
            ownsCatalog = false
            if reset { downloads.reset() }
            gate.finish(reset ? .failure(FixtureError.offline) : .success(()))
            await install.value
            #expect(downloads.state(for: "one") == .available)
            #expect(install.isCancelled == reset)
        }
    }

    private enum FixtureError: Error { case offline }

    @MainActor
    private final class InstallGate {
        private var reply: CheckedContinuation<Void, any Error>?
        private var ready: CheckedContinuation<Void, Never>?

        func hold() async throws {
            try await withCheckedThrowingContinuation { continuation in
                reply = continuation
                ready?.resume()
                ready = nil
            }
        }

        func waitUntilHeld() async {
            if reply != nil { return }
            await withCheckedContinuation { ready = $0 }
        }

        func finish(_ result: Result<Void, any Error>) {
            reply?.resume(with: result)
            reply = nil
        }
    }
}
#endif
