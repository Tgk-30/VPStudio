import Foundation
import Testing
#if os(visionOS)
import SwiftUI
#endif
@testable import VPStudio

@MainActor
@Suite("Player resume lookup distinguishes empty, unavailable and superseded")
struct PlayerResumeHistoryAvailabilityTests {
    @Test func aFailedSQLiteReadIsNotAnEmptyCheckpointAndCanBeRetried() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        let mediaID = "movie-omdb-tt7123456"
        let stream = Fixtures.stream()
        func read() async throws -> WatchHistory? {
            try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { true }, read: {
                try await PlaybackResumeCheckpointLookup.history(in: database,
                    mediaID: mediaID, episodeID: nil, catalogEpisode: nil)
            })
        }
        // Only this disposable database lacks the catalog schema.
        await #expect(throws: ContinueWatchingResumeError.historyUnavailable) { try await read() }
        try await database.migrate()
        #expect(try await read() == nil)
        try await database.saveWatchHistory(.init(id: "owned-startup", mediaId: mediaID, title: "Owned",
            progress: 24.5, duration: 200, watchedAt: Date(timeIntervalSince1970: 1234), isCompleted: false))
        #expect(WatchProgressResumePolicy.resumeTime(for: try await read()) == 24.5)
    }

    @Test func aLateReadOrFailureCannotAffectAReplacementSource() async throws {
        let stream = Fixtures.stream()
        let saved = WatchHistory(id: "owned", mediaId: "tt7123456", title: "Owned",
            progress: 24.5, duration: 200, watchedAt: Date(timeIntervalSince1970: 1234), isCompleted: false)
        for returnsSaved in [false, true] {
            var owns = true
            await #expect(throws: CancellationError.self) {
                try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { owns }, read: {
                    owns = false
                    if returnsSaved { return saved }
                    throw CocoaError(.fileReadNoPermission)
                })
            }
        }
    }

    @Test func anUnreadCheckpointIsDistinctFromAnIneligibleSavedCopy() async throws {
        let stream = Fixtures.stream()
        let saved = WatchHistory(id: "owned-file", mediaId: "tt7123456", title: "Owned",
            progress: 24.5, duration: 200, downloadedCopyFingerprint: String(repeating: "a", count: 64),
            watchedAt: Date(timeIntervalSince1970: 1234), isCompleted: false)
        #expect(try await PlaybackResumeCheckpointLookup.currentPlayerHistory(
            for: stream, ownsLookup: { true }, read: { saved }) == nil)
    }

    @Test func storageCancellationIsRecoverableButClosingThePlayerIsNotARetry() async throws {
        let stream = Fixtures.stream()
        await #expect(throws: ContinueWatchingResumeError.historyUnavailable) {
            try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { true },
                read: { throw CancellationError() })
        }
        let (events, started) = AsyncStream<Void>.makeStream()
        let closing = Task {
            try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { true },
                read: {
                    started.finish()
                    try await Task.sleep(for: .seconds(2))
                    return nil
                })
        }
        for await _ in events {}
        closing.cancel()
        await #expect(throws: CancellationError.self) { try await closing.value }
    }

    @Test func onlyAStillWaitingCurrentWindowGetsTheSavedPositionMessage() async throws {
        let stream = Fixtures.stream()
        var notices: [String] = []
        _ = try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { true },
            onWaiting: { notices.append("fast") }, read: { nil })
        var current = true
        let replaced = Task {
            try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { current },
                onWaiting: { notices.append("old") }, read: {
                    current = false
                    try await Task.sleep(for: .milliseconds(600))
                    return nil
                })
        }
        let latest = try await PlaybackResumeCheckpointLookup.currentPlayerHistory(for: stream, ownsLookup: { true },
            onWaiting: { notices.append("latest") }, read: {
                for _ in 0..<100 where notices.isEmpty { try await Task.sleep(for: .milliseconds(15)) }
                return Fixtures.watchHistory(progress: 363)
            })
        await #expect(throws: CancellationError.self) { try await replaced.value }
        #expect(notices == ["latest"])
        #expect(latest?.progress == 363)
    }
}

// MARK: - WatchProgressResumePolicy.shouldReseek Tests
//
// Covers the post-wake / post-doff re-anchor decision: after returning to the
// active scene phase the engine may have been reset to 0, in which case we must
// re-seek to the persisted resume point. Within-tolerance drift is left alone so
// we never fight normal playback.

@Suite("WatchProgressResumePolicy — Reanchor / shouldReseek")
struct WatchProgressReanchorTests {

    // MARK: - Nil persisted resume

    @Test func nilPersistedResumeNeverReseeks() {
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: nil,
                engineCurrentTime: 0
            ) == false
        )
        // Even with a large engine time, a nil target means there's nothing to anchor to.
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: nil,
                engineCurrentTime: 5000
            ) == false
        )
    }

    // MARK: - Within tolerance -> false

    @Test func engineMatchingPersistedDoesNotReseek() {
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1200
            ) == false
        )
    }

    @Test func smallDriftWithinToleranceDoesNotReseek() {
        // 1.5s of drift is below the default 2s tolerance.
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1201.5
            ) == false
        )
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1198.5
            ) == false
        )
    }

    // MARK: - Boundary: drift == tolerance -> false

    @Test func driftExactlyAtToleranceDoesNotReseek() {
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1202 // exactly +2s
            ) == false
        )
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1198 // exactly -2s
            ) == false
        )
    }

    @Test func customToleranceBoundaryDoesNotReseek() {
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 100,
                engineCurrentTime: 105,
                tolerance: 5
            ) == false
        )
    }

    // MARK: - Engine reset after wake -> true

    @Test func engineResetToZeroAfterWakeReseeks() {
        // The classic doff/don failure: engine restarts at 0 while the persisted
        // resume point is well into the title.
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 0
            ) == true
        )
    }

    @Test func driftJustBeyondToleranceReseeks() {
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1202.01
            ) == false
        )
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 1200,
                engineCurrentTime: 1197.99
            ) == true
        )
    }

    @Test func customToleranceJustBeyondReseeks() {
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 100,
                engineCurrentTime: 105.5,
                tolerance: 5
            ) == false
        )
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: 100,
                engineCurrentTime: 94.5,
                tolerance: 5
            ) == true
        )
    }

    // MARK: - Integration with resumeTime via Fixtures

    @Test func resumeTargetFromHistoryReseeksWhenEngineReset() {
        let history = Fixtures.watchHistory(progress: 1440, duration: 1800) // 80%, resume = 1440
        let target = WatchProgressResumePolicy.resumeTime(for: history)
        #expect(target == 1440)
        // After wake the engine is back at 0, so we must re-anchor.
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: target,
                engineCurrentTime: 0
            ) == true
        )
        // But if the engine held the position, leave it alone.
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: target,
                engineCurrentTime: 1440
            ) == false
        )
    }

    @Test func completedHistoryHasNoResumeSoNeverReseeks() {
        let history = Fixtures.watchHistory(progress: 1750, duration: 1800) // ~97% -> watched
        let target = WatchProgressResumePolicy.resumeTime(for: history)
        #expect(target == nil)
        #expect(
            WatchProgressResumePolicy.shouldReseek(
                persistedResume: target,
                engineCurrentTime: 0
            ) == false
        )
    }
}

@Suite("Player Resume Prompt Policy")
struct PlayerResumePromptPolicyTests {
    @Test func anAcceptedStartOverChoiceDoesNotDependOnPromptEligibility() {
        for target in [12.0, 97.89] {
            #expect(PlayerResumePromptPolicy.prompt(decisionKey: "series#episode", resumeTarget: target, duration: 120) == nil)
            #expect(PlayerResumePromptPolicy.resolvedTarget(resumeTarget: target, choice: .startOver) == nil)
            #expect(PlayerResumePromptPolicy.resolvedTarget(resumeTarget: target, choice: .resume) == target)
        }
        #expect(PlayerResumePromptPolicy.resolvedTarget(resumeTarget: nil, choice: .resume) == nil)
    }

    @Test func offersResumeAndStartOverForMeaningfulProgress() throws {
        let prompt = try #require(PlayerResumePromptPolicy.prompt(
            decisionKey: "movie#tt123",
            resumeTarget: 1_200,
            duration: 7_200
        ))

        #expect(prompt.remainingTime == 6_000)
        #expect(PlayerResumePromptPolicy.resolvedTarget(prompt: prompt, choice: .resume) == 1_200)
        #expect(PlayerResumePromptPolicy.resolvedTarget(prompt: prompt, choice: .startOver) == nil)
    }

    @Test func skipsPromptNearBeginningOrEnd() {
        #expect(PlayerResumePromptPolicy.prompt(
            decisionKey: "movie#start",
            resumeTarget: 12,
            duration: 7_200
        ) == nil)
        #expect(PlayerResumePromptPolicy.prompt(
            decisionKey: "movie#end",
            resumeTarget: 7_185,
            duration: 7_200
        ) == nil)
    }

    @Test func rejectsInvalidTiming() {
        #expect(PlayerResumePromptPolicy.prompt(
            decisionKey: "movie#nan",
            resumeTarget: .nan,
            duration: 7_200
        ) == nil)
        #expect(PlayerResumePromptPolicy.prompt(
            decisionKey: "movie#duration",
            resumeTarget: 60,
            duration: .infinity
        ) == nil)
    }
}

@Suite("Owned initial Resume prompt")
@MainActor
struct PlayerResumePromptCoordinatorTests {
    private func pending(
        _ coordinator: PlayerResumePromptCoordinator, preparationID: UUID
    ) async throws -> PlayerResumePromptCoordinator.Request {
        for _ in 0..<100 {
            if let request = coordinator.pending, request.preparationID == preparationID { return request }
            try await Task.sleep(for: .milliseconds(10))
        }
        return try #require(coordinator.pending.flatMap { $0.preparationID == preparationID ? $0 : nil },
            "Preparation never presented its prompt")
    }

    @Test func oldButtonsAndCleanupCannotAffectASameEpisodeRetry() async throws {
        let coordinator = PlayerResumePromptCoordinator()
        let firstID = UUID(), retryID = UUID()
        let first = PlayerResumePrompt(decisionKey: "series#episode", resumeTarget: 62, duration: 362)
        let retry = PlayerResumePrompt(decisionKey: first.decisionKey, resumeTarget: 137, duration: first.duration)
        let firstAnswer = Task { await coordinator.ask(first, preparationID: firstID) }
        defer { firstAnswer.cancel() }
        let old = try await pending(coordinator, preparationID: firstID)
        let retryAnswer = Task {
            await coordinator.ask(retry, preparationID: retryID, title: "S2 E4 · After the Storm",
                                  compactTitle: "S02E04 · Harbor Lights")
        }
        defer { retryAnswer.cancel() }
        let live = try await pending(coordinator, preparationID: retryID)

        #expect(await firstAnswer.value == nil)
        #expect(coordinator.pending?.id == live.id)
        #expect(live.title == "S2 E4 · After the Storm")
        #expect(live.compactTitle == "S02E04 · Harbor Lights")
        #expect(!coordinator.choose(.startOver, requestID: old.id, preparationID: retryID))
        #expect(!coordinator.choose(.startOver, requestID: live.id, preparationID: firstID))
        #expect(coordinator.choose(.resume, requestID: live.id, preparationID: retryID))
        #expect(!coordinator.choose(.startOver, requestID: live.id, preparationID: retryID))
        let choice = try #require(await retryAnswer.value)
        #expect(PlayerResumePromptPolicy.resolvedTarget(prompt: live.prompt, choice: choice) == 137)
        #expect(coordinator.pending == nil)
    }

    @Test func cancellationAndRetirementDoNotDeliverAnAnswer() async throws {
        let coordinator = PlayerResumePromptCoordinator()
        let prompt = PlayerResumePrompt(decisionKey: "movie", resumeTarget: 310, duration: 1_210)
        let cancelledID = UUID(), closedID = UUID()
        let cancelled = Task { await coordinator.ask(prompt, preparationID: cancelledID) }
        defer { cancelled.cancel() }
        _ = try await pending(coordinator, preparationID: cancelledID)
        cancelled.cancel()
        #expect(await cancelled.value == nil)
        #expect(coordinator.pending == nil)

        let closed = Task { await coordinator.ask(prompt, preparationID: closedID) }
        defer { closed.cancel() }
        let request = try await pending(coordinator, preparationID: closedID)
        #expect(coordinator.choose(.resume, requestID: request.id, preparationID: closedID))
        coordinator.retire()
        #expect(await closed.value == nil)
        #expect(coordinator.pending == nil)
        #expect(!coordinator.choose(.startOver, requestID: request.id, preparationID: closedID))
    }
}

#if os(visionOS)
@MainActor
@Suite("Resume choices fit a short player surface")
struct PlayerResumeChoiceLayoutTests {
    @Test(arguments: [480, 520, 640])
    func maximumTextLeavesRoomAboveTheCloseControlAndBelowStartOver(width: Int) throws {
        let height = width == 520 ? 400 : 360
        let view = PlayerResumeChoiceView(
            prompt: .init(decisionKey: "owned-episode", resumeTarget: 1275.75, duration: 3330),
            title: "The Harbor at the Edge of the World — Season 3 Episode 7: The Piano Behind the Lighthouse",
            compactTitle: "S03E07 · The Harbor at the Edge of the World",
            onClose: { Issue.record("A render must not close the player") },
            onChoose: { _ in Issue.record("A render must not start playback") }
        )
        .frame(width: CGFloat(width), height: CGFloat(height))
        .clipped()
        .background(Color.black)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, .accessibility5)
        let renderer = ImageRenderer(content: view)
        let image = try #require(renderer.cgImage)
        #expect(image.width == width && image.height == height)
        let strip = try #require(image.cropping(to: CGRect(x: width / 2, y: 0, width: 1, height: height)))
        var pixels = [UInt8](repeating: 0, count: height * 4)
        let drewStrip = pixels.withUnsafeMutableBytes { buffer in
            guard let context = CGContext(data: buffer.baseAddress, width: 1, height: height, bitsPerComponent: 8,
                bytesPerRow: 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue) else {
                return false
            }
            context.draw(strip, in: CGRect(x: 0, y: 0, width: 1, height: height))
            return true
        }
        try #require(drewStrip)
        func brightestComponent(at row: Int) -> UInt8 {
            pixels[(row * 4)..<(row * 4 + 3)].max() ?? 0
        }
        // A card centered with both edges clipped paints the viewport's top and
        // bottom. Keep a visible dark margin at both ends as well as a lit card.
        #expect((0..<5).allSatisfy { brightestComponent(at: $0) <= 12 })
        #expect((height - 5..<height).allSatisfy { brightestComponent(at: $0) <= 12 })
        #expect((5..<height - 5).contains { brightestComponent(at: $0) >= 24 })
    }
}
#endif
