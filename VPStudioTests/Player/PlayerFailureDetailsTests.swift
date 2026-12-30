import Foundation
import Testing
@testable import VPStudio

@Suite("Playback failure details", .timeLimit(.minutes(1)))
struct PlayerFailureDetailsTests {
    @Test func refusedRouteNamesTheSavedEngineWithoutStartingAnEngineOrUsingAURL() throws {
        let stream = Fixtures.stream(url: "https://93.184.216.34/opaque", fileName: "Series.WMV")
        let selector = PlayerEngineSelector()
        #expect(selector.engineOrder(for: stream, playbackMode: .apple).isEmpty)
        #expect(selector.engineOrder(for: stream, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        let issue = NativePlaybackStartupIssue.unsupportedRoute(.apple)
        #expect(issue.message.contains("Apple's player") && issue.message.contains("hasn’t changed"))
        #expect(issue.prefersAlternateSource && issue.refusedRetryMode == .apple)
        let context = PlayerFailureDetailsContext(state: .failed, sourceID: stream.id, title: "Can’t play this copy",
            summary: issue.message, reason: issue.detail, refusedRetryMode: issue.refusedRetryMode)
        let request = try #require(PlayerFailureDetailsPolicy.request(for: context))
        #expect(request.content.reason?.contains("VPStudio Player doesn’t expand") == true)
        #expect(![request.content.summary, request.content.reason].compactMap { $0 }.joined().contains("opaque"))
        #expect(!PlayerFailureDetailsPolicy.permitsRetry(confirmedMode: nil, refusedMode: request.context.refusedRetryMode))
        #expect(!PlayerFailureDetailsPolicy.permitsRetry(confirmedMode: .apple, refusedMode: request.context.refusedRetryMode))
        #expect(PlayerFailureDetailsPolicy.permitsRetry(confirmedMode: .ksPlayerDirect, refusedMode: request.context.refusedRetryMode))
        #expect(PlayerFailureDetailsPolicy.permitsRetry(confirmedMode: nil, refusedMode: nil))
        let transient = NativePlaybackStartupIssue(soleFailureIn: [NativeBridgePreparationIssue.busy])
        #expect(transient?.refusedRetryMode == nil && transient?.prefersAlternateSource == false)
    }

    @Test func nativeBridgeAdviceDistinguishesValidatedFailureFromAnUnknownError() {
        let examples: [(Error, NativeBridgePreparationIssue, Bool)] = [
            (NativeAVICueCatalog.Failure.invalidIndex, .unusableIndex, true),
            (NativeMatroskaCueCatalog.Failure.malformed, .unreadableContainer, true),
            (NativeMediaVODPlan.Failure.unsupportedCodec, .unsupportedTracks, true),
            (NativeMediaVODSession.Failure.unsupportedAudioClock, .incompatibleTiming, true),
            (NativeMediaVODSession.Failure.busy, .busy, false),
            (NativeMediaInput.Failure.ffmpeg(-1), .unableToPrepare, false),
            (NativeMatroskaCueCatalog.Failure.limitExceeded, .unableToPrepare, false)
        ]
        for (error, expected, prefersAlternate) in examples {
            let bridge = NativeBridgePreparationIssue(error)
            #expect(bridge == expected)
            let issue = NativePlaybackStartupIssue(soleFailureIn: [bridge])
            #expect(issue == .bridge(expected))
            #expect(issue?.prefersAlternateSource == prefersAlternate)
            #expect(issue?.detail?.hasSuffix("No playback settings were changed.") == true)
            #expect(issue?.message.contains("VPStudio Player") == false)
        }
        #expect(NativePlaybackStartupIssue(soleFailureIn: []) == nil)
        #expect(NativePlaybackStartupIssue(soleFailureIn: [NativeBridgePreparationIssue.unusableIndex,
            PlayerEngineError.startupTimeout(.ksPlayer)]) == nil)
        let delivery = NativePlaybackStartupIssue(soleFailureIn: [NativeStreamDeliveryIssue.linkUnavailable])
        #expect(delivery == .delivery(.linkUnavailable))
        #expect(delivery?.prefersAlternateSource == false)
    }

    @Test @MainActor func realAVIIndexFailureEscapesNativePreparationWithSpecificRecovery() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let source = root.appending(path: "Fixtures/NativeMedia/NativeManagedIndexedAVI.avi")
        var data = try Data(contentsOf: source)
        let idx = try #require(data.range(of: Data("idx1".utf8), options: .backwards))
        let firstOffset = (idx.lowerBound + 16)..<(idx.lowerBound + 20)
        try #require(firstOffset.upperBound <= data.count)
        data.replaceSubrange(firstOffset, with: [UInt8](repeating: .max, count: 4))
        let directory = FileManager.default.temporaryDirectory.appending(path: "native-index-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let invalid = directory.appending(path: "Invalid index.avi")
        try data.write(to: invalid)
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let stream = Fixtures.stream(url: invalid.absoluteString, codec: .xvid, fileName: invalid.lastPathComponent)
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        await #expect(throws: NativeBridgePreparationIssue.unusableIndex) {
            _ = try await engine.prepare(stream: stream, remuxMatroska: true)
        }
    }

    @Test func verifiedDeliveryFailuresPointToSourceRecoveryNotChangingEngines() throws {
        let cases: [(NativeMediaHTTPRangeReader.Failure, NativeStreamDeliveryIssue)] = [
            (.missingValidator, .unverifiedFile),
            (.unsupportedRange, .unusableRanges), (.invalidRange, .unusableRanges),
            (.changedRepresentation, .fileChanged),
            (.linkUnavailable, .linkUnavailable),
            (.truncatedResponse, .interrupted), (.timedOut, .interrupted)
        ]
        for (failure, wanted) in cases {
            let issue = try #require(NativeStreamDeliveryIssue.from(failure))
            #expect(issue == wanted)
            #expect(NativeStreamDeliveryIssue.from(NativeMediaInput.Failure.streamDelivery(issue)) == wanted)
            #expect(NativeStreamDeliveryIssue.from(
                NativeMediaRemuxProducer.Failure.input(.streamDelivery(issue))) == wanted)
            #expect(NativeStreamDeliveryIssue.soleFailure(in: [issue]) == wanted)
            #expect(NativeStreamDeliveryIssue.soleFailure(in: [issue, PlayerEngineError.startupTimeout(.ksPlayer)]) == nil)
            #expect(issue.message.lowercased().contains("try another source"))
            let content = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(
                summary: issue.message, reason: issue.errorDescription))).content
            #expect(content.reason?.hasSuffix("No playback settings were changed.") == true)
            #expect(![content.summary, content.reason].compactMap { $0 }.joined().contains("VPStudio Player"))
        }
        #expect(NativeStreamDeliveryIssue.from(NativeMediaHTTPRangeReader.Failure.blockedDestination) == nil)
        #expect(NativeStreamDeliveryIssue.from(NativeMediaHTTPRangeReader.Failure.cancelled) == nil)
        #expect(NativeStreamDeliveryIssue.from(NativeMediaInput.Failure.ffmpeg(-1)) == nil)
        #expect(NativeStreamDeliveryIssue.from(NativeMediaRemuxProducer.Failure.input(.ffmpeg(-1))) == nil)
        #expect(NativeStreamDeliveryIssue.from(NativeMediaRemuxProducer.Failure.cancelled) == nil)
        #expect(NativeStreamDeliveryIssue.soleFailure(in: []) == nil)
    }

    @Test func preservesTheCompleteUsefulReasonRatherThanJustTheStageSummary() throws {
        let context = makeContext()
        let request = try #require(PlayerFailureDetailsPolicy.request(for: context))
        #expect(request.content.title == "Playback failed")
        #expect(request.content.summary == context.summary)
        #expect(request.content.reason == context.reason)
        #expect(PlayerFailureDetailsPolicy.isCurrent(request, context: context))
    }

    @Test(arguments: [PlayerPlaybackState.preparing, .buffering, .playing])
    func neverOffersFailureDetailsForALoadingOrPlayingMovie(state: PlayerPlaybackState) {
        let context = makeContext(state: state)
        #expect(!context.hasContent)
        #expect(PlayerFailureDetailsPolicy.request(for: context) == nil)
    }

    @Test func emptyFailureDoesNotOfferAnInertDetailsButton() {
        for value in [nil, "", " \n\t "] as [String?] {
            let context = makeContext(summary: value, reason: value)
            #expect(!context.hasContent)
            #expect(PlayerFailureDetailsPolicy.request(for: context) == nil)
        }
    }

    @Test func reasonOnlyFailureStillHasReadableDetails() throws {
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(summary: nil)))
        #expect(request.content.summary == nil)
        #expect(request.content.reason != nil)
    }

    @Test func removesDuplicateAndWhitespaceOnlySections() throws {
        let duplicate = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(summary: " Same message ", reason: "Same message")))
        #expect(duplicate.content.summary == "Same message" && duplicate.content.reason == nil)
        let empty = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(title: " \n", summary: "Short summary", reason: "\n\t")))
        #expect(empty.content.title == "Playback failed" && empty.content.reason == nil)
    }

    @Test func keepsLongReadableMessagesIncludingTheirFinalRecoveryInstruction() throws {
        let text = String(repeating: "The source did not respond at the saved position.\n", count: 120)
            + "Your AVPlayer choice has not changed. Choose another source."
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(reason: text)))
        #expect(request.content.reason == text)
        #expect(request.content.reason?.hasSuffix("Choose another source.") == true)
    }

    @Test func redactsURLsUserInfoFilesAndCredentialsAtTheDisplayBoundary() throws {
        let text = "Failed https://viewer:QA_PASSWORD@example.com/QA_LONG_PATH_SECRET_0123456789?token=QA_TOKEN_VALUE_0123456789 "
            + "file:///Users/fixture/private/movie.mkv Bearer QA_BEARER_VALUE_0123456789 api_key=QA_KEY_0123456789"
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(summary: text, reason: text)))
        let displayed = request.content.summary ?? ""
        for secret in ["QA_PASSWORD", "QA_LONG_PATH_SECRET", "QA_TOKEN_VALUE", "/Users/fixture", "QA_BEARER_VALUE", "QA_KEY_"] {
            #expect(!displayed.contains(secret))
        }
        #expect(request.content.reason == nil)
        #expect(!displayed.isEmpty)
    }

    @Test func capsOversizedMessagesAtACompleteWordAndReportsTheLimit() throws {
        let limit = PlayerFailureDetailsPolicy.maximumInputUTF8Bytes
        let text = String(repeating: "word ", count: limit / 5 - 1) + "PRIVATE_FAKE_TOKEN_0123456789" + String(repeating: "tail", count: limit)
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(reason: text)))
        let displayed = try #require(request.content.reason)
        #expect(displayed.contains(PlayerFailureDetailsPolicy.shortenedNotice))
        #expect(!displayed.contains("PRIVATE"))
        #expect(displayed.utf8.count <= limit + PlayerFailureDetailsPolicy.shortenedNotice.utf8.count + 2)
    }

    @Test func anOversizedSingleTokenDoesNotLeakItsPrefix() throws {
        let text = String(repeating: "Q", count: PlayerFailureDetailsPolicy.maximumInputUTF8Bytes + 100)
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(reason: text)))
        #expect(request.content.reason == PlayerFailureDetailsPolicy.shortenedNotice)
    }

    @Test func anOversizedUnicodeMessageStaysValidAndBounded() throws {
        let text = String(repeating: "日本語の説明 🌄 ", count: 4_000)
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext(reason: text)))
        let displayed = try #require(request.content.reason)
        #expect(!displayed.contains("�"))
        #expect(displayed.hasSuffix(PlayerFailureDetailsPolicy.shortenedNotice))
    }

    @Test func eachExplicitOpenHasItsOwnSheetIdentity() throws {
        let first = try #require(PlayerFailureDetailsPolicy.request(for: makeContext()))
        let next = try #require(PlayerFailureDetailsPolicy.request(for: makeContext()))
        #expect(first.id != next.id && first.content == next.content)
    }

    @Test func sourceStatusAndChangedErrorInvalidateAnOpenSnapshot() throws {
        let request = try #require(PlayerFailureDetailsPolicy.request(for: makeContext()))
        for changed in [makeContext(sourceID: "another-source"), makeContext(state: .preparing),
                        makeContext(state: .playing), makeContext(title: "A new failure"),
                        makeContext(summary: "A new summary"), makeContext(reason: "A new reason")] {
            #expect(!PlayerFailureDetailsPolicy.isCurrent(request, context: changed))
        }
    }

    @Test func playerWiresRealReasonAndModalGuardsWithoutARecoverySideEffect() throws {
        let source = try source("VPStudio/Views/Windows/Player/PlayerView.swift")
        #expect(source.contains("summary: playbackMessage, reason: playbackError"))
        #expect(source.contains(".sheet(item: $playbackFailureDetails, onDismiss: finishFailureEngineRetry)"))
        #expect(source.contains("PlayerFailureDetailsView(content: request.content, playbackSettings: playbackFailureEngineSettings,"))
        #expect(source.contains("onRetryPlayback: { queueFailureEngineRetry(request) }"))
        #expect(source.contains(".onChange(of: playbackFailureDetailsContext)"))
        #expect(source.contains("!PlayerFailureDetailsPolicy.isCurrent(request, context: context)"))
        #expect(source.components(separatedBy: "|| playbackFailureDetails != nil").count == 4)
        let start = try #require(source.range(of: "private func presentPlaybackFailureDetails()"))
        let end = try #require(source.range(of: "private func queueFailureEngineRetry(", range: start.upperBound..<source.endIndex))
        let present = source[start.lowerBound..<end.lowerBound]
        #expect(present.contains("acceptsPlayerLifecycleCallbacks, !isControlSheetPresented"))
        #expect(present.contains("prepareForControlSheetPresentation()"))
        #expect(!present.contains("retryPlayback()") && !present.contains("startPlaybackPreparation"))
        #expect(source.contains("if playbackFailureDetails != nil, !requiresImmediatePlayerClose"))
        #expect(source.contains("if playbackFailureDetails != nil { playbackFailureDetails = nil; return }"))
        let reset = try #require(source.range(of: "private func resetTransientPlayerUIForClose("))
        let resetEnd = try #require(source.range(of: "private func closeOpenControlMenu()", range: reset.upperBound..<source.endIndex))
        #expect(source[reset.upperBound..<resetEnd.lowerBound].contains("\n        playbackFailureDetails = nil\n"))
    }

    @Test func detailTextIsUntruncatedScrollableSelectableAndHasItsOwnDone() throws {
        let source = try source("VPStudio/Views/Windows/Player/PlayerFailureDetailsView.swift")
        #expect(source.contains("ScrollView {"))
        #expect(source.contains(".lineLimit(nil)"))
        #expect(source.contains(".fixedSize(horizontal: false, vertical: true)"))
        #expect(source.contains(".textSelection(.enabled)"))
        #expect(source.contains("VPDismissButton(\"Done\")"))
        #expect(source.contains(".keyboardShortcut(.cancelAction)"))
        #expect(!source.contains("context.") && !source.contains("sourceID"))
        #expect(!source.contains("retryPlayback()") && !source.contains("onClose"))
    }

    private func makeContext(state: PlayerPlaybackState = .failed, sourceID: String = "source-one",
                             title: String = "Playback failed", summary: String? = "AVPlayer couldn’t open this source.",
                             reason: String? = "Your AVPlayer setting has not changed. Try another source.") -> PlayerFailureDetailsContext {
        PlayerFailureDetailsContext(state: state, sourceID: sourceID, title: title, summary: summary, reason: reason)
    }

    private func source(_ path: String) throws -> String {
        let root = TestSourceTree.url(#filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent(path), encoding: .utf8)
    }
}
