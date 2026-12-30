import Foundation
import Testing
@testable import VPStudio

@Suite("Player Startup Failure Policy")
struct PlayerStartupFailurePolicyTests {
    @Test func midFilmRebufferDoesNotClaimTheTorBoxOpeningException() throws {
        let stream = try readyNativeStream(authority: .localDebrid, provider: .torBox)
        for kind in PlayerEngineKind.allCases {
            let timeout = PlayerMidPlaybackRecovery.watchdogFailure(for: kind)
            #expect(PlayerStartupFailurePolicy.refreshPlan(after: timeout, stream: stream, priorRefreshAttempts: 0) == nil)
            #expect(PlayerStartupFailurePolicy.refreshPlan(after: PlayerEngineError.startupTimeout(kind),
                                                          stream: stream, priorRefreshAttempts: 0) != nil)
        }
    }

    @Test func savedHistoryRenewalRequiresADeliveryRefusal() {
        #expect(PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: NativeMediaInput.Failure.streamDelivery(.linkUnavailable)))
        #expect(PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: PlayerEngineError.initializationFailed(.avPlayer, "HTTP 410")))
        #expect(!PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: PlayerEngineError.startupTimeout(.avPlayer)))
        #expect(!PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: NativeStreamDeliveryIssue.unusableRanges))
        #expect(!PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: NativeStreamDeliveryIssue.fileChanged))
        #expect(!PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: PlayerEngineError.initializationFailed(.avPlayer, "resource unavailable")))
        #expect(!PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: PlayerEngineError.initializationFailed(.ksPlayer, "Invalid codec")))
    }

    @Test(arguments: [StreamResolutionAuthority.localDebrid, .yawfStream])
    @MainActor
    func deniedNativeLinkRenewsOnlyTheSameReadyFile(authority: StreamResolutionAuthority) async throws {
        let stream = try readyNativeStream(authority: authority)
        let issue = NativeStreamDeliveryIssue.linkUnavailable
        let plan = try #require(PlayerStartupFailurePolicy.refreshPlan(after: issue, stream: stream, priorRefreshAttempts: 0))
        guard case .renewReadyLink(let context) = plan else {
            Issue.record("The refusal must not take a transfer-creating recovery path")
            return
        }
        #expect(context.effectiveResolutionAuthority == authority)
        #expect(context.preferredService == .realDebrid)
        #expect(context.reuseExistingTransferOnly == true && context.magnetURI == nil)
        #expect(context.resolvedFileName == stream.fileName && context.resolvedFileSizeBytes == stream.sizeBytes)
        #expect(context.seasonNumber == 2 && context.episodeNumber == 3)
        #expect(PlayerStartupFailurePolicy.refreshPlan(after: issue, stream: stream, priorRefreshAttempts: 1) == nil)
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [
            PlayerEngineError.startupTimeout(.ksPlayer), issue
        ], stream: stream, priorRefreshAttempts: 0) == plan)
        let next = stream.withStreamURL(URL(string: "https://1.1.1.1/new")!).withRecoveryContext(context)
        var requests = [StreamRecoveryContext]()
        let resolved = try await PlayerStreamLinkRecovery.resolve(plan, replacing: stream) {
            requests.append($0)
            return next
        }
        #expect(resolved == next && requests == [context])
    }

    @Test @MainActor
    func deniedNativeLinkNeverSwapsResolutionAuthorityVersionOrIdenticalURL() async throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let plan = try #require(PlayerStartupFailurePolicy.refreshPlan(
            after: NativeStreamDeliveryIssue.linkUnavailable, stream: stream, priorRefreshAttempts: 0))
        guard case .renewReadyLink(let context) = plan else { Issue.record("missing ready-link plan"); return }
        let next = stream.withStreamURL(URL(string: "https://1.1.1.1/new")!)
        var wrongAuthority = context, wrongTransfer = context, wrongLength = context, wrongProvider = context
        wrongAuthority.resolutionAuthority = .yawfStream
        wrongTransfer.torrentId = "different"
        wrongLength.resolvedFileSizeBytes = 9_999
        wrongProvider.resolvedDebridService = DebridServiceType.torBox.rawValue
        for replacement in [stream.withRecoveryContext(context), next.withRecoveryContext(wrongAuthority),
                            next.withRecoveryContext(wrongTransfer), next.withRecoveryContext(wrongLength),
                            next.withRecoveryContext(wrongProvider), next.withRecoveryContext(stream.recoveryContext)] {
            await #expect(throws: DebridError.self) {
                try await PlayerStreamLinkRecovery.resolve(plan, replacing: stream) { _ in replacement }
            }
        }
    }

    @Test
    func deniedNativeLinkWithIncompleteFileIdentityNeverFallsThroughToTransferRecovery() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        var context = try #require(stream.recoveryContext)
        context.resolvedFileSizeBytes = nil
        let incomplete = stream.withRecoveryContext(context)
        let refusal = NativeMediaInput.Failure.streamDelivery(.linkUnavailable)
        #expect(PlayerStartupFailurePolicy.refreshPlan(after: refusal, stream: incomplete, priorRefreshAttempts: 0) == nil)
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [
            PlayerEngineError.startupTimeout(.avPlayer), refusal
        ], stream: incomplete, priorRefreshAttempts: 0) == nil)
        #expect(PlayerStartupFailurePolicy.refreshPlan(
            after: NativeStreamDeliveryIssue.unusableRanges, stream: stream, priorRefreshAttempts: 0) == nil)
    }

    @Test
    func aConnectionThatFailedBeforeTheStartEarnsOneRenewedLinkOnceEveryEngineIsOut() throws {
        // On the headset a CDN node refused the connection; VPStudio
        // Player recorded "interrupted" and KSMEPlayer met the same dead link.
        let stream = try readyNativeStream(authority: .localDebrid, provider: .torBox)
        let interrupted = NativeStreamDeliveryIssue.interrupted
        #expect(PlayerStartupFailurePolicy.refreshPlan(after: interrupted, stream: stream, priorRefreshAttempts: 0) == nil,
                "Not while another engine can still try")
        let plan = PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [interrupted], stream: stream,
                                                          priorRefreshAttempts: 0)
        #expect(plan != nil)
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [NativeMediaInput.Failure.streamDelivery(.interrupted)],
                                                       stream: stream, priorRefreshAttempts: 0) == plan)
        // No retry storm: the renewal is bounded.
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [interrupted], stream: stream,
                                                       priorRefreshAttempts: 5) == nil)
        // An expired CDN link answering with no usable bytes earns the same single renewal.
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [NativeStreamDeliveryIssue.unusableRanges],
                                                       stream: stream, priorRefreshAttempts: 0) != nil)
        // A different file on the server, or a decoder problem, is never treated as a dead link.
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [NativeStreamDeliveryIssue.fileChanged],
                                                       stream: stream, priorRefreshAttempts: 0) == nil)
    }

    @Test
    func aStreamThatDropsMidFilmReconnectsWhereItStoppedAFewTimesAtMost() {
        // On the headset a 3D film lost its connection minutes in and every
        // retry restarted at 0:00.
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 1_200, duration: 7_800, priorRecoveries: 0) == 1_198)
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 1_200, duration: 7_800, priorRecoveries: 1) == 1_198)
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 1_200, duration: 7_800,
            priorRecoveries: PlayerMidPlaybackRecovery.maximumRecoveries) == nil, "no endless loop")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 2, duration: 7_800, priorRecoveries: 0) == nil,
                "a startup failure keeps the startup recovery")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 7_799, duration: 7_800, priorRecoveries: 0) == nil,
                "the last seconds are a finish")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: .nan, duration: 7_800, priorRecoveries: 0) == nil)
    }

    @Test
    func aRenewalThatCannotRunSaysWhichCheckStoppedIt() throws {
        // On the headset a dropped connection was retried on the dead
        // link and the log couldn't say why the renewal was skipped.
        let stream = try readyNativeStream(authority: .localDebrid, provider: .torBox)
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: stream, priorAttempts: 0) == nil)
        #expect(PlayerStreamLinkRecovery.readyLinkPlan(for: stream, priorAttempts: 0) != nil)
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: stream, priorAttempts: 1) == .alreadyRenewed)

        var renamed = stream
        renamed.fileName = "Fixture.S02E03.Other.mkv"
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: renamed, priorAttempts: 0) == .fileNameDiffers)
        #expect(PlayerStreamLinkRecovery.readyLinkPlan(for: renamed, priorAttempts: 0) == nil)

        var resized = stream
        resized.sizeBytes = 2_000
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: resized, priorAttempts: 0) == .fileSizeDiffers)

        let local = Fixtures.stream(url: "file:///tmp/Fixture.S02E03.mkv", fileName: "Fixture.S02E03.mkv")
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: local, priorAttempts: 0) == .localFile)
        let bare = Fixtures.stream(url: "https://1.1.1.1/x", fileName: "Fixture.S02E03.mkv")
        #expect(PlayerStreamLinkRecovery.readyLinkIneligibility(for: bare, priorAttempts: 0) == .noRecoveryContext)

        // The trace carries only these names: nothing from the link or file.
        for reason in [PlayerStreamLinkRecovery.ReadyLinkIneligibility.alreadyRenewed, .fileNameDiffers, .noReadyTransfer] {
            #expect(!reason.rawValue.contains("Fixture") && !reason.rawValue.contains("1.1.1.1"))
        }
    }

    @Test
    func aSkipTheStreamFailedOnReconnectsAtTheSkipsTargetNotWhereItWasBefore() {
        // On the headset a skip stalled and the reconnect went to the old
        // position, so the viewer had to skip (and stall) again.
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 217, duration: 7_800, priorRecoveries: 0,
                                                         unreachedSeekTarget: 3_817) == 3_817)
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 3_817, duration: 7_800, priorRecoveries: 0,
                                                         unreachedSeekTarget: 30) == 30, "a skip back is a skip too")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 217, duration: 7_800, priorRecoveries: 0,
                                                         unreachedSeekTarget: 7_800) == 7_798, "never past the end")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 217, duration: 7_800, priorRecoveries: 0,
                                                         unreachedSeekTarget: nil) == 215, "no skip pending: where it stopped")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 217, duration: 7_800,
            priorRecoveries: PlayerMidPlaybackRecovery.maximumRecoveries, unreachedSeekTarget: 3_817) == nil, "still bounded")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 2, duration: 7_800, priorRecoveries: 0,
                                                         unreachedSeekTarget: 3_817) == 3_817, "a skip right after the start still reconnects there")
        #expect(PlayerMidPlaybackRecovery.resumePosition(lastPlayed: 2, duration: 7_800, priorRecoveries: 0,
                                                         unreachedSeekTarget: nil) == nil, "a startup failure keeps the startup recovery")
    }

    /// Every place the film can stop, and its one owner. The playback mode and
    /// a fallback from Apple's player are not asked: they change nothing.
    @Test
    func everyStopHasOneOwner() {
        typealias Recovery = PlayerMidPlaybackRecovery
        func owner(_ stop: Recovery.Stop, _ opening: Recovery.Opening, skip: TimeInterval? = nil, played: TimeInterval = 2,
                   prior: Int = 0, removed: Bool = false) -> Recovery.Response {
            Recovery.response(to: stop, opening: opening, skipTarget: skip, lastPlayed: played, duration: 7_800,
                              priorRecoveries: prior, sourceWasRemoved: removed)
        }
        // Not ready yet: the opening takes it, however long the film played,
        // unless the viewer has skipped away from a picture.
        for stop in Recovery.Stop.allCases {
            #expect(owner(stop, .running) == .leaveToOpening)
            #expect(owner(stop, .running, played: 60, prior: Recovery.maximumRecoveries, removed: true) == .leaveToOpening)
        }
        for opening in [Recovery.Opening.running, .ready, .ended] {
            #expect(owner(.failed, opening, skip: 3_817) == .reconnect(3_817), "\(opening)")
            #expect(owner(.failed, opening, skip: 3_817, prior: Recovery.maximumRecoveries) == .showFailure, "\(opening)")
            #expect(owner(.failed, opening, skip: 3_817, removed: true) == .showFailure, "\(opening)")
        }
        // Ready, or long since playing: nothing in the opening handles it.
        for opening in [Recovery.Opening.ready, .ended] {
            #expect(owner(.failed, opening) == .showFailure, "under five seconds is no reconnect: \(opening)")
            #expect(owner(.failed, opening, played: 60) == .reconnect(58), "\(opening)")
            // The five seconds are the film's position, not time watched: a film
            // resumed at half an hour reconnects from its first second on.
            #expect(owner(.failed, opening, played: 1_801) == .reconnect(1_799), "\(opening)")
        }
        // A copy cut short ends at the same place again.
        for opening in Recovery.Opening.allCases {
            #expect(owner(.endedEarly, opening, skip: 3_817, played: 60) == .showFailure, "\(opening)")
            guard opening != .running else { continue }
            #expect(owner(.endedEarly, opening, played: 60) == .showFailure, "\(opening)")
        }
        // A paused film whose skip already failed once waits for the failure.
        #expect(owner(.failed, .resumingPaused, skip: 3_817, played: 60) == .showFailure)
    }

    @Test
    func deliveryFailuresNameNoParticularPlayer() {
        for issue in [NativeStreamDeliveryIssue.unverifiedFile, .unusableRanges, .fileChanged, .interrupted, .linkUnavailable] {
            #expect(!(issue.errorDescription ?? "").contains("AVPlayer"), "\(issue)")
        }
    }

    @Test
    func traceReasonsSurviveTheLogSanitizer() {
        // On the headset "link renewal not eligible: REDACTED" hid the one
        // word the line exists for: the sanitizer hides any 16-character run.
        #expect(PlaybackTrace.words("error-not-renewable") == "error not renewable")
        #expect(PlaybackTrace.words("delivery.unsupportedRange") == "delivery unsupported range")
        #expect(PlaybackTrace.words("session.h264Missing") == "session h264 missing")
        for code in ["error-not-renewable", "file-name-differs", "delivery.unsupportedRange", "torbox transfer-id-differs"] {
            let line = IndexerLogSanitizer.redactedMessage("ready link unavailable: \(PlaybackTrace.words(code))")
            #expect(!line.contains("REDACTED"), "\(line)")
        }
        #expect(IndexerLogSanitizer.redactedMessage("token abcdefghijklmnop1234").contains("REDACTED"), "tokens still hidden")
    }

    @Test
    func aRenewalThatHandsBackTheSameLinkSaysSo() throws {
        // TorBox can answer a renewal with the very link that failed.
        let stale = try readyNativeStream(authority: .localDebrid, provider: .torBox)
        let context = try #require(stale.recoveryContext)
        #expect(PlayerStreamLinkRecovery.readyFileMismatch(at: stale, replacing: stale, context: context) == "link unchanged")
        #expect(!PlayerStreamLinkRecovery.isSameReadyFile(at: stale, replacing: stale, context: context))
    }

    @Test
    func aConnectionTheSystemRefusedIsADeliveryFailureNotTheFiles() {
        // The headset's reopen met "Could not connect to the server" (-1004).
        for code in [NSURLErrorCannotConnectToHost, NSURLErrorNetworkConnectionLost, NSURLErrorTimedOut] {
            let error = NSError(domain: NSURLErrorDomain, code: code,
                                userInfo: [NSLocalizedDescriptionKey: "Could not connect to the server."])
            let reason = NativeEngineFallback.classify(error)
            #expect(reason == .temporary("connection"), "\(code)")
            #expect(!NativeEngineFallback.allowsHandOver(reason), "KSMEPlayer would meet the same server")
        }
        #expect(!NativeEngineFallback.classify(NSError(domain: NSURLErrorDomain, code: NSURLErrorBadURL)).isTemporary)
        #expect(!NativeEngineFallback.classify(NSError(domain: "fixture", code: NSURLErrorCannotConnectToHost)).isTemporary)
    }

    @Test @MainActor
    func theEngineFallbackRecordRemembersADeliveryFailureForTheCurrentStartup() {
        let stream = StreamInfo(streamURL: URL(string: "https://1.1.1.1/x")!, quality: .hd1080p, codec: .h264, audio: .unknown,
            source: .unknown, hdr: .sdr, fileName: "Fixture.mkv", sizeBytes: nil, debridService: "torbox")
        let mark = NativeEngineFallback.recordedCount
        NativeEngineFallback.record(stream: stream, error: NativeEnginePipeline.Failure.noVideo)
        #expect(!NativeEngineFallback.deliveryFailed(since: mark))
        NativeEngineFallback.record(stream: stream, error: NativeMediaInput.Failure.streamDelivery(.interrupted))
        #expect(NativeEngineFallback.deliveryFailed(since: mark))
        #expect(!NativeEngineFallback.deliveryFailed(since: NativeEngineFallback.recordedCount))
    }

    private func readyNativeStream(authority: StreamResolutionAuthority, provider: DebridServiceType = .realDebrid,
                                   displayedService: String? = nil) throws -> StreamInfo {
        let file = "Fixture.S02E03.mkv"
        let transfer = authority == .localDebrid ? (provider == .torBox ? "424" : "ready-transfer") : nil
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            preferredService: displayedService == nil ? .torBox : nil,
            magnetURI: "magnet:?fixture", seasonNumber: 2, episodeNumber: 3,
            mediaID: "fixture-series", mediaType: .series, torrentId: transfer,
            resolvedDebridService: authority == .yawfStream ? "RD" : provider.rawValue,
            resolvedFileName: file, resolvedFileSizeBytes: 1_000, resolutionAuthority: authority))
        return Fixtures.stream(url: "https://1.1.1.1/stale", fileName: file,
                               debridService: displayedService ?? provider.rawValue, recoveryContext: context)
    }

    @Test func skipsRemainingEnginesForRecoverableHTTP403Failures() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let error = PlayerEngineError.initializationFailed(.avPlayer, "HTTP 403: expired token")

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: error,
                stream: stream,
                priorRefreshAttempts: 0
            )
        )
    }

    @Test func skipsRemainingEnginesForKnownDirectLinkNSErrorCodes() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let error = NSError(domain: NSURLErrorDomain, code: -1011)

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: error,
                stream: stream,
                priorRefreshAttempts: 0
            )
        )
    }

    @Test func skipsRemainingEnginesForUnderlyingDirectLinkFailures() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let underlying = NSError(
            domain: NSURLErrorDomain,
            code: -1100,
            userInfo: [NSLocalizedFailureReasonErrorKey: "File does not exist"]
        )
        let error = NSError(
            domain: "Player",
            code: 42,
            userInfo: [NSUnderlyingErrorKey: underlying]
        )

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: error,
                stream: stream,
                priorRefreshAttempts: 0
            )
        )
        #expect(PlayerStartupFailurePolicy.normalizedDescription(for: error).contains("file does not exist"))
    }

    @Test func skipsRemainingEnginesForDirectLinkStatusPhrases() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let messages = [
            "status code 401",
            "status=404",
            "response 410",
            "HTTP 451 while loading stream",
            "error 403",
            "permission denied"
        ]

        for message in messages {
            #expect(
                PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                    after: PlayerEngineError.initializationFailed(.avPlayer, message),
                    stream: stream,
                    priorRefreshAttempts: 0
                ),
                "Expected direct-link refresh for \(message)"
            )
        }
    }

    @Test func skipsRemainingEnginesForAllDirectLinkKeywords() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let messages = [
            "expired signed URL",
            "forbidden stream",
            "unauthorized request",
            "access denied by provider",
            "permission denied",
            "not found",
            "bad server response",
            "file does not exist",
        ]

        for message in messages {
            #expect(
                PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                    after: PlayerEngineError.initializationFailed(.avPlayer, message),
                    stream: stream,
                    priorRefreshAttempts: 0
                ),
                "Expected direct-link refresh for keyword message: \(message)"
            )
        }
    }

    @Test func skipsRemainingEnginesForNSErrorCodePhrasesInMessages() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let messages = [
            "network error -1011 while opening stream",
            "foundation code -1100 while opening stream",
            "url loading failed with code -1011",
        ]

        for message in messages {
            #expect(
                PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                    after: PlayerEngineError.initializationFailed(.avPlayer, message),
                    stream: stream,
                    priorRefreshAttempts: 0
                ),
                "Expected direct-link refresh for NSError phrase: \(message)"
            )
        }
    }

    @Test func doesNotSkipForStartupTimeouts() throws {
        let stream = try readyNativeStream(authority: .localDebrid)

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: PlayerEngineError.startupTimeout(.avPlayer),
                stream: stream,
                priorRefreshAttempts: 0
            ) == false
        )
    }

    @Test func refreshesStartupTimeoutsAfterAllEnginesAreExhaustedWhenRecoveryContextExists() throws {
        let stream = try readyNativeStream(authority: .localDebrid)

        #expect(
            PlayerStartupFailurePolicy.shouldRefreshCurrentStreamAfterEngineExhaustion(
                errors: [
                    PlayerEngineError.startupTimeout(.avPlayer),
                    PlayerEngineError.startupTimeout(.ksPlayer)
                ],
                stream: stream,
                priorRefreshAttempts: 0
            )
        )
        #expect(
            PlayerStartupFailurePolicy.shouldRefreshCurrentStreamAfterEngineExhaustion(
                errors: [PlayerEngineError.startupTimeout(.ksPlayer)],
                stream: stream,
                priorRefreshAttempts: 1
            ) == false
        )
    }

    @Test func engineExhaustionRefreshRequiresRecoverableFailureAndRefreshPlan() throws {
        let recoverableStream = try readyNativeStream(authority: .localDebrid)
        let unrecoverableStream = Fixtures.stream(
            debridService: DebridServiceType.realDebrid.rawValue,
            recoveryContext: nil
        )

        #expect(
            PlayerStartupFailurePolicy.shouldRefreshCurrentStreamAfterEngineExhaustion(
                errors: [PlayerEngineError.initializationFailed(.ksPlayer, "unsupported codec profile")],
                stream: recoverableStream,
                priorRefreshAttempts: 0
            ) == false
        )
        #expect(
            PlayerStartupFailurePolicy.shouldRefreshCurrentStreamAfterEngineExhaustion(
                errors: [PlayerEngineError.startupTimeout(.ksPlayer)],
                stream: unrecoverableStream,
                priorRefreshAttempts: 0
            ) == false
        )
    }

    @Test func refreshesTorBoxStartupTimeoutsOnceWhenRecoveryContextExists() throws {
        let stream = try readyNativeStream(authority: .localDebrid, provider: .torBox)

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: PlayerEngineError.startupTimeout(.ksPlayer),
                stream: stream,
                priorRefreshAttempts: 0
            )
        )
        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: PlayerEngineError.startupTimeout(.ksPlayer),
                stream: stream,
                priorRefreshAttempts: 1
            ) == false
        )
    }

    @Test func refreshesLegacyTorBoxStartupTimeoutWhenRecoveryContextExists() throws {
        let stream = try readyNativeStream(authority: .localDebrid, provider: .torBox, displayedService: "Tor Box")

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: PlayerEngineError.startupTimeout(.ksPlayer),
                stream: stream,
                priorRefreshAttempts: 0
            )
        )
    }

    @Test func torBoxStartupTimeoutWithoutRecoveryContextDoesNotRefresh() {
        let stream = Fixtures.stream(
            debridService: DebridServiceType.torBox.rawValue,
            recoveryContext: nil
        )

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: PlayerEngineError.startupTimeout(.ksPlayer),
                stream: stream,
                priorRefreshAttempts: 0
            ) == false
        )
    }

    @Test func doesNotSkipWhenNoRefreshPlanExists() {
        let stream = Fixtures.stream(recoveryContext: nil)
        let error = PlayerEngineError.initializationFailed(.avPlayer, "HTTP 403: expired token")

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: error,
                stream: stream,
                priorRefreshAttempts: 0
            ) == false
        )
    }

    @Test func genericFailuresNeverAuthorizeAHashOnlyOrContradictoryFile() throws {
        let stream = try readyNativeStream(authority: .localDebrid, provider: .torBox)
        let error = PlayerEngineError.initializationFailed(.avPlayer, "HTTP 403: expired signed link")
        let timeout = PlayerEngineError.startupTimeout(.avPlayer)
        let valid = try #require(stream.recoveryContext)
        var wrongFile = valid
        wrongFile.resolvedFileName = "Fixture.S02E04.mkv"
        var noTransfer = valid
        noTransfer.torrentId = nil
        var unsupportedProvider = valid
        unsupportedProvider.resolvedDebridService = DebridServiceType.premiumize.rawValue
        let hashOnly = try #require(StreamRecoveryContext(infoHash: valid.infoHash, preferredService: .torBox))
        for context in [wrongFile, noTransfer, unsupportedProvider, hashOnly] {
            let unsafe = stream.withRecoveryContext(context)
            #expect(PlayerStartupFailurePolicy.refreshPlan(after: error, stream: unsafe, priorRefreshAttempts: 0) == nil)
            #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [timeout, error], stream: unsafe,
                                                           priorRefreshAttempts: 0) == nil)
        }
        let verified = try #require(PlayerStartupFailurePolicy.refreshPlan(after: error, stream: stream, priorRefreshAttempts: 0))
        #expect(PlayerStartupFailurePolicy.refreshPlan(afterEngineExhaustion: [timeout], stream: stream,
                                                       priorRefreshAttempts: 0) == verified)
    }

    @Test func doesNotSkipForCompatibilityFailures() throws {
        let stream = try readyNativeStream(authority: .localDebrid)
        let error = PlayerEngineError.initializationFailed(.avPlayer, "Unsupported codec profile")

        #expect(
            PlayerStartupFailurePolicy.shouldSkipRemainingEnginesAndRefreshCurrentStream(
                after: error,
                stream: stream,
                priorRefreshAttempts: 0
            ) == false
        )
    }

    @Test func normalizedDescriptionIncludesInvalidStreamURLValue() {
        let description = PlayerStartupFailurePolicy.normalizedDescription(
            for: PlayerEngineError.invalidStreamURL("https://cdn.example.com/expired.mkv")
        )

        #expect(description.contains("invalid stream url"))
        #expect(description.contains("https://cdn.example.com/expired.mkv"))
    }

    @Test func normalizedDescriptionRedactsSensitiveInvalidStreamURLValue() {
        let description = PlayerStartupFailurePolicy.normalizedDescription(
            for: PlayerEngineError.invalidStreamURL("https://cdn.example.com/expired.mkv?token=player-token-secret&quality=1080p")
        )

        #expect(description.contains("expired.mkv"))
        #expect(description.contains("token=redacted"))
        #expect(!description.contains("player-token-secret"))
    }

    @Test func normalizedDescriptionRedactsSensitiveInitializationFailureMessage() {
        let description = PlayerStartupFailurePolicy.normalizedDescription(
            for: PlayerEngineError.initializationFailed(
                .ksPlayer,
                "Decoder failed for https://cdn.example.com/expired.mkv?token=player-token-secret&quality=1080p"
            )
        )

        #expect(description.contains("expired.mkv"))
        #expect(description.contains("token=redacted"))
        #expect(!description.contains("player-token-secret"))
    }

    @Test func normalizedDescriptionHandlesStartupTimeoutWithoutExtraMessage() {
        let description = PlayerStartupFailurePolicy.normalizedDescription(
            for: PlayerEngineError.startupTimeout(.avPlayer)
        )

        #expect(description.contains("timed out before playback started"))
        #expect(description.contains("code=1"))
    }
}
