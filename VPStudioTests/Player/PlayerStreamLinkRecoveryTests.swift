import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
private final class HeldStreamLinkReply {
    private var continuation: CheckedContinuation<Void, Never>?
    private var released = false
    private(set) var requests: [StreamRecoveryContext] = []
    private(set) var wasCancelledAtReply: Bool?
    var outcome: PlayerStreamLinkRecoveryOutcome?

    func resolve(_ context: StreamRecoveryContext, reply: StreamInfo) async -> StreamInfo {
        requests.append(context)
        if !released { await withCheckedContinuation { continuation = $0 } }
        wasCancelledAtReply = Task.isCancelled
        return reply
    }

    func release() {
        released = true
        continuation?.resume()
        continuation = nil
    }
}

@Suite("PlayerStreamLinkRecovery")
struct PlayerStreamLinkRecoveryTests {
    @Test func refreshUsesADeadlineThatDoesNotJoinTheProvider() throws {
        let repo = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: repo.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let entry = try #require(source.range(of: "private func resolvePlaybackRefresh("))
        let end = try #require(source[entry.upperBound...].range(of: "private func adoptRefreshedStream("))
        #expect(source[entry.lowerBound..<end.lowerBound].contains("PlayerStreamLinkRecovery.resolveWithinDeadline("))
        #expect(!source.contains("let refreshed = await refreshTask.value"))
    }

    @Test(arguments: [false, true])
    @MainActor
    func heldReadyLinkDoesNotDelayTimeoutOrExplicitCancellation(cancelRequest: Bool) async throws {
        let (plan, stream, renewed) = try renewableEpisode()
        let context = try #require(renewed.recoveryContext)
        let provider = HeldStreamLinkReply()
        let budget: Duration = cancelRequest ? .seconds(8) : .milliseconds(350)
        let request = Task { @MainActor in
            provider.outcome = await PlayerStreamLinkRecovery.resolveWithinDeadline(
                plan, replacing: stream, budget: budget
            ) { await provider.resolve($0, reply: renewed) }
        }
        defer { request.cancel(); provider.release() }

        try await waitFor { provider.requests == [context] }
        #expect(provider.outcome == nil)
        if cancelRequest { request.cancel() }
        // The provider is still suspended here. Joining it would fail this check.
        try await waitFor { provider.outcome != nil }
        let expected: PlayerStreamLinkRecoveryOutcome = cancelRequest ? .cancelled : .timedOut
        #expect(provider.outcome == expected)
        #expect(provider.wasCancelledAtReply == nil)
        provider.release()
        try await waitFor { provider.wasCancelledAtReply != nil }
        #expect(provider.wasCancelledAtReply == true)
        #expect(provider.outcome == expected && provider.requests == [context])
    }

    @Test @MainActor
    func promptReplyStillRequiresTheExactReadyFileAndIsNotMislabeledTimedOut() async throws {
        let (plan, stream, renewed) = try renewableEpisode()
        let result = await PlayerStreamLinkRecovery.resolveWithinDeadline(
            plan, replacing: stream, budget: .seconds(2)
        ) { context in
            #expect(context == renewed.recoveryContext)
            return renewed
        }
        #expect(result == .refreshed(renewed))

        var differentFile = try #require(renewed.recoveryContext)
        differentFile.resolvedFileSizeBytes = 2_000
        let wrongReply = renewed.withRecoveryContext(differentFile)
        let rejected = await PlayerStreamLinkRecovery.resolveWithinDeadline(
            plan, replacing: stream, budget: .seconds(2)
        ) { _ in wrongReply }
        #expect(rejected == .failed)
        var contradictory = renewed
        contradictory.sizeBytes = 2_000
        let wrongLength = contradictory
        let rejectedLength = await PlayerStreamLinkRecovery.resolveWithinDeadline(
            plan, replacing: stream, budget: .seconds(2)
        ) { _ in wrongLength }
        #expect(rejectedLength == .failed)
        let failed = await PlayerStreamLinkRecovery.resolveWithinDeadline(
            plan, replacing: stream, budget: .seconds(2)
        ) { _ in throw URLError(.notConnectedToInternet) }
        #expect(failed == .failed)
    }

    #if os(visionOS) && targetEnvironment(simulator)
    @Test @MainActor
    func timeoutRecoveryCardAtBothTextSizes() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_STREAM_RECOVERY_OUTPUT"]
        for (sizeName, size) in [("standard", DynamicTypeSize.large), ("largest", .accessibility5)] {
            for hasNextStream in [false, true] {
                var retries = 0, alternates = 0
                let view = PlayerStartupStateOverlayView(playbackState: .failed,
                    title: PlayerViewPolicy.playbackStateTitle(for: .failed),
                    message: PlayerViewStatePolicy.streamLinkRecoveryTimeoutMessage,
                    hasPlayedOnce: true, hasNextStream: hasNextStream, onRetry: { retries += 1 }, onTryNextStream: { alternates += 1 },
                    onClose: {}, onShowDetails: {}, onChooseSources: hasNextStream ? {} : nil)
                    .frame(width: 600).background(.black)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let host = SwiftUIViewDiagnosticHost.LiveHost(view)
                defer { host.close() }
                let text = host.accessibleText()
                #expect(text.contains { $0.contains(PlayerViewStatePolicy.streamLinkRecoveryTimeoutMessage) }, "\(text)")
                #expect(host.activate("Try Again"), "\(text)")
                #expect(retries == 1 && alternates == 0)
                #expect(host.activate("Try another version") == hasNextStream)
                #expect(alternates == (hasNextStream ? 1 : 0))
                guard let output else { continue }
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let pixels = try #require(renderer.uiImage?.pngData())
                let label = hasNextStream ? "next" : "only"
                try pixels.write(to: URL(fileURLWithPath: output).appendingPathComponent("timeout-\(sizeName)-\(label).png"))
            }
        }
    }
    #endif

    private func renewableEpisode() throws -> (PlayerStreamLinkRefreshPlan, StreamInfo, StreamInfo) {
        let file = "Fixture.S02E04.mkv"
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            preferredService: .torBox, seasonNumber: 2, episodeNumber: 4, mediaID: "fixture-series",
            mediaType: .series, torrentId: "424", resolvedDebridService: DebridServiceType.torBox.rawValue,
            resolvedFileName: file, resolvedFileSizeBytes: 1_000))
        let old = Fixtures.stream(url: "https://1.1.1.1/old", fileName: file,
            debridService: DebridServiceType.torBox.rawValue, recoveryContext: context)
        let plan = try #require(PlayerStartupFailurePolicy.refreshPlan(
            after: NativeStreamDeliveryIssue.linkUnavailable, stream: old, priorRefreshAttempts: 0))
        guard case .renewReadyLink(let readyContext) = plan else { throw DebridReadyTransferReference.unavailable }
        let renewed = old.withStreamURL(try #require(URL(string: "https://1.1.1.1/new")))
            .withRecoveryContext(readyContext)
        return (plan, old, renewed)
    }

    @MainActor
    private func waitFor(_ condition: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(2))
        while !condition(), ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    @Test func captionClockIsRetainedForTheVerifiedFileNotJustTheSeriesOrTorrent() throws {
        let context = try #require(StreamRecoveryContext(infoHash: "hash-season-pack", seasonNumber: 2, episodeNumber: 3,
            mediaID: "series-tmdb-42", mediaType: .series, resolvedFileName: "Season 2/Release S02E03.mkv",
            resolvedFileSizeBytes: 1900))
        let old = Fixtures.stream(url: "https://cdn.example.com/old?token=one", recoveryContext: context)
        let renewed = Fixtures.stream(url: "https://new.example.com/renewed?token=two", recoveryContext: context)
        #expect(old.id != renewed.id)
        #expect(PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: renewed))

        var wrongEpisode = renewed
        wrongEpisode.recoveryContext?.episodeNumber = 4
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: wrongEpisode))
        var similarlyNamedFile = renewed
        similarlyNamedFile.recoveryContext?.resolvedFileName = "Other cut/Release S02E03.mkv"
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: similarlyNamedFile))
        var differentBytes = renewed
        differentBytes.recoveryContext?.resolvedFileSizeBytes = 2300
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: differentBytes))
        var differentHash = renewed
        differentHash.recoveryContext?.infoHash = "hash-other-cut"
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: differentHash))
        var unknown = renewed
        unknown.recoveryContext = nil
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: unknown))
        var unresolved = renewed
        unresolved.recoveryContext?.resolvedFileName = nil
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: unresolved))
        unresolved = renewed
        unresolved.recoveryContext?.resolvedFileSizeBytes = nil
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: unresolved))
        var wrongAuthority = renewed
        wrongAuthority.recoveryContext?.resolutionAuthority = .yawfStream
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: old, with: wrongAuthority))
    }

    @Test func unknownDirectRequestChangesDoNotReuseATimelineBasedOnTheStableRowID() throws {
        let direct = Fixtures.stream(url: "https://cdn.example.com/a?token=one")
        let rotated = direct.withStreamURL(try #require(URL(string: "https://cdn.example.com/a?token=two")))
        let otherFile = direct.withStreamURL(try #require(URL(string: "https://cdn.example.com/a?file=2")))
        let unknown = direct.withStreamURL(try #require(URL(string: "https://cdn.example.com/b?token=three")))
        #expect(direct.id == rotated.id && direct.id == otherFile.id)
        #expect(PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: direct, with: direct))
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: direct, with: rotated))
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: direct, with: otherFile))
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: direct, with: unknown))
        #expect(!PlayerStreamLinkRecovery.retainsLoadedSubtitles(replacing: direct,
            with: direct.withRequestHeaders(["accept-language": "fr"])))
    }

    @Test func returnsNilWithoutRecoveryContextOrQAOverride() {
        let stream = Fixtures.stream()

        #expect(
            PlayerStreamLinkRecovery.refreshPlan(
                for: stream,
                priorAttempts: 0,
                qaRefreshURL: nil
            ) == nil
        )
    }

    @Test func hashAndDisplayLabelCannotAuthorizeReadyLinkRenewal() {
        let context = StreamRecoveryContext(infoHash: "ABC123")
        let stream = Fixtures.stream(
            debridService: DebridServiceType.allDebrid.rawValue,
            recoveryContext: context
        )

        let plan = PlayerStreamLinkRecovery.refreshPlan(
            for: stream,
            priorAttempts: 0,
            qaRefreshURL: nil
        )

        #expect(plan == nil)
    }

    @Test func renewalKeepsEpisodeAndAttemptIdentityWhenProviderDiffersFromPreference() throws {
        let (_, original, renewed) = try renewableEpisode()
        var prior = try #require(original.recoveryContext)
        prior.preferredService = .realDebrid
        let stream = original.withRecoveryContext(prior)
        let plan = PlayerStreamLinkRecovery.refreshPlan(for: stream, priorAttempts: 0, qaRefreshURL: nil)
        guard case .renewReadyLink(let refreshedContext)? = plan else {
            Issue.record("Expected renewal for the exact existing TorBox transfer")
            return
        }
        #expect(refreshedContext.seasonNumber == 2)
        #expect(refreshedContext.episodeNumber == 4)
        #expect(refreshedContext.preferredService == .torBox)
        #expect(refreshedContext.reuseExistingTransferOnly == true && refreshedContext.magnetURI == nil)
        #expect(PlayerStreamLinkRecovery.attemptTrackingKey(for: stream) == PlayerStreamLinkRecovery.attemptTrackingKey(for: renewed))
    }

    @Test func logicalAttemptKeyStaysStableAcrossResolvedPathChanges() {
        let context = StreamRecoveryContext(
            infoHash: "hash-episode",
            preferredService: .realDebrid,
            seasonNumber: 2,
            episodeNumber: 7
        )
        let original = Fixtures.stream(
            url: "https://cdn.example.com/direct/original.mkv?token=expired",
            recoveryContext: context
        )
        let refreshed = Fixtures.stream(
            url: "https://cdn.example.com/direct/refreshed.mkv?token=fresh",
            recoveryContext: context
        )

        #expect(
            PlayerStreamLinkRecovery.attemptTrackingKey(for: original) ==
            PlayerStreamLinkRecovery.attemptTrackingKey(for: refreshed)
        )
    }

    @Test func logicalAttemptKeyUsesResolvedDebridServiceWhenContextHasNoPreference() {
        let context = StreamRecoveryContext(
            infoHash: "hash-no-preference",
            seasonNumber: nil,
            episodeNumber: nil
        )
        let stream = Fixtures.stream(
            debridService: DebridServiceType.offcloud.rawValue,
            recoveryContext: context
        )

        #expect(
            PlayerStreamLinkRecovery.attemptTrackingKey(for: stream) ==
            "offcloud|hash-no-preference|s-|e-"
        )
    }

    @Test func logicalAttemptKeyPrefersRecoveryContextServiceOverResolvedStreamService() {
        let context = StreamRecoveryContext(
            infoHash: "hash-with-preference",
            preferredService: .premiumize,
            seasonNumber: nil,
            episodeNumber: nil
        )
        let stream = Fixtures.stream(
            debridService: DebridServiceType.realDebrid.rawValue,
            recoveryContext: context
        )

        #expect(
            PlayerStreamLinkRecovery.attemptTrackingKey(for: stream) ==
            "premiumize|hash-with-preference|s-|e-"
        )
    }

    @Test func attemptTrackingKeyPreservesPartialRecoveryContext() {
        let seasonOnly = Fixtures.stream(
            recoveryContext: StreamRecoveryContext(
                infoHash: "hash-season",
                preferredService: .realDebrid,
                seasonNumber: 3,
                episodeNumber: nil
            )
        )
        let episodeOnly = Fixtures.stream(
            recoveryContext: StreamRecoveryContext(
                infoHash: "hash-episode",
                preferredService: .realDebrid,
                seasonNumber: nil,
                episodeNumber: 9
            )
        )

        #expect(PlayerStreamLinkRecovery.attemptTrackingKey(for: seasonOnly) == "real_debrid|hash-season|s3|e-")
        #expect(PlayerStreamLinkRecovery.attemptTrackingKey(for: episodeOnly) == "real_debrid|hash-episode|s-|e9")
    }

    @Test func logicalAttemptKeyFallsBackToResolvedStreamIdentityWithoutRecoveryContext() {
        let original = Fixtures.stream(url: "https://cdn.example.com/direct/original.mkv?token=expired")
        let refreshed = Fixtures.stream(url: "https://cdn.example.com/direct/refreshed.mkv?token=fresh")

        #expect(
            PlayerStreamLinkRecovery.attemptTrackingKey(for: original) == original.id
        )
        #expect(
            PlayerStreamLinkRecovery.attemptTrackingKey(for: refreshed) == refreshed.id
        )
        #expect(
            PlayerStreamLinkRecovery.attemptTrackingKey(for: original) !=
            PlayerStreamLinkRecovery.attemptTrackingKey(for: refreshed)
        )
    }

    @Test func defaultRefreshPlanWrapperUsesRuntimeQAConfigurationAndReturnsNilWithoutContext() {
        let stream = Fixtures.stream()

        #expect(PlayerStreamLinkRecovery.refreshPlan(for: stream, priorAttempts: 0) == nil)
    }

    @Test func qaSampleOverrideCanSwapInFreshTokenizedURL() {
        let originalURL = URL(string: "https://qa.example.com/stream.mp4?token=expired")!
        let refreshedURL = URL(string: "https://qa.example.com/stream.mp4?token=fresh")!
        let stream = Fixtures.stream(
            url: originalURL.absoluteString,
            debridService: "qa-sample"
        )

        let plan = PlayerStreamLinkRecovery.refreshPlan(
            for: stream,
            priorAttempts: 0,
            qaRefreshURL: refreshedURL
        )

        guard case let .replace(replacement)? = plan else {
            Issue.record("Expected a QA replacement refresh plan")
            return
        }

        #expect(replacement.streamURL == refreshedURL)
        #expect(replacement.id == stream.id)
        #expect(replacement.recoveryContext == stream.recoveryContext)
    }

    @Test func qaSampleOverrideCanRetryUsingSameResolvedURL() {
        let originalURL = URL(string: "https://qa.example.com/stream.mp4?token=stable")!
        let stream = Fixtures.stream(
            url: originalURL.absoluteString,
            debridService: "qa-sample"
        )

        let plan = PlayerStreamLinkRecovery.refreshPlan(
            for: stream,
            priorAttempts: 0,
            qaRefreshURL: originalURL
        )

        guard case let .replace(replacement)? = plan else {
            Issue.record("Expected a QA replacement refresh plan even when the URL stays the same")
            return
        }

        #expect(replacement.streamURL == originalURL)
        #expect(replacement.id == stream.id)
    }

    @Test func qaSampleWithoutRefreshURLCannotStartASearchFromAnUnverifiedHash() {
        let context = StreamRecoveryContext(
            infoHash: "QA-HASH",
            preferredService: .realDebrid,
            seasonNumber: 1,
            episodeNumber: 2
        )
        let stream = Fixtures.stream(
            debridService: "qa-sample",
            recoveryContext: context
        )

        let plan = PlayerStreamLinkRecovery.refreshPlan(
            for: stream,
            priorAttempts: 0,
            qaRefreshURL: nil
        )

        #expect(plan == nil)
    }

    @Test func qaSampleRefreshURLPrefersReplacementOverRecoveryContext() {
        let refreshedURL = URL(string: "https://qa.example.com/stream.mp4?token=fresh")!
        let context = StreamRecoveryContext(
            infoHash: "qa-hash",
            preferredService: .realDebrid
        )
        let stream = Fixtures.stream(
            debridService: "qa-sample",
            recoveryContext: context
        )

        let plan = PlayerStreamLinkRecovery.refreshPlan(
            for: stream,
            priorAttempts: 0,
            qaRefreshURL: refreshedURL
        )

        guard case let .replace(replacement)? = plan else {
            Issue.record("Expected QA refresh URL to replace the stream before re-resolution")
            return
        }

        #expect(replacement.streamURL == refreshedURL)
        #expect(replacement.recoveryContext == context)
    }

    @Test func blocksRepeatedRefreshAttemptsForSameLogicalStream() {
        let context = StreamRecoveryContext(infoHash: "hash-1", preferredService: .realDebrid)
        let stream = Fixtures.stream(recoveryContext: context)

        #expect(
            PlayerStreamLinkRecovery.refreshPlan(
                for: stream,
                priorAttempts: 1,
                qaRefreshURL: nil
            ) == nil
        )
    }

    @Test func repeatedAttemptsBlockQAReplacementBeforeOverrideApplies() {
        let stream = Fixtures.stream(debridService: "qa-sample")
        let refreshedURL = URL(string: "https://qa.example.com/stream.mp4?token=fresh")!

        #expect(
            PlayerStreamLinkRecovery.refreshPlan(
                for: stream,
                priorAttempts: 1,
                qaRefreshURL: refreshedURL
            ) == nil
        )
    }
}
