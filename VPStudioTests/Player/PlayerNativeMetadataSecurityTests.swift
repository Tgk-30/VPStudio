import Foundation
import Testing
@testable import VPStudio

@Suite("Player native metadata security bounds")
struct PlayerNativeMetadataSecurityTests {
    @Test("Adversarial cardinality is capped while a selected tail option remains reachable")
    func capsAdversarialCardinalityAndPreservesSelection() {
        let indices = PlayerViewStatePolicy.boundedNativeMetadataIndices(
            totalCount: 10_000,
            maximumCount: PlayerViewStatePolicy.maximumNativeAudioTrackCount,
            preserving: 9_999
        )

        #expect(indices.count == PlayerViewStatePolicy.maximumNativeAudioTrackCount)
        #expect(indices.first == 0)
        #expect(indices.last == 9_999)
        #expect(Set(indices).count == indices.count)
        #expect(indices.allSatisfy { (0..<10_000).contains($0) })
    }

    @Test("Legitimate native collections retain their exact order and selection")
    func preservesLegitimateCollection() {
        let indices = PlayerViewStatePolicy.boundedNativeMetadataIndices(
            totalCount: 6,
            maximumCount: PlayerViewStatePolicy.maximumNativeSubtitleTrackCount,
            preserving: 4
        )

        #expect(indices == [0, 1, 2, 3, 4, 5])
    }

    @Test("Oversized multibyte labels remain valid UTF-8 within the byte budget")
    func boundsAdversarialMultibyteText() {
        let malicious = String(repeating: "🛰️字幕", count: 2_000)
        let bounded = PlayerViewStatePolicy.boundedNativeMetadataText(malicious)

        #expect(PlayerViewStatePolicy.nativeMetadataTextRequiresBounding(malicious))
        #expect(bounded.utf8.count <= PlayerViewStatePolicy.maximumNativeMetadataFieldUTF8Bytes)
        #expect(!bounded.isEmpty)
        #expect(String(data: Data(bounded.utf8), encoding: .utf8) == bounded)
    }

    @Test("Normal labels are not rewritten")
    func preservesLegitimateText() {
        let title = "English — Director Commentary 5.1"

        #expect(!PlayerViewStatePolicy.nativeMetadataTextRequiresBounding(title))
        #expect(PlayerViewStatePolicy.boundedNativeMetadataText(title) == title)
        #expect(PlayerViewStatePolicy.boundedNativeMetadataText(Optional<String>.none) == nil)
    }

    @Test("Production budgets bound aggregate app-owned metadata")
    func productionBudgetsAreFiniteAndUsable() {
        #expect(PlayerViewStatePolicy.maximumNativeAudioTrackCount >= 32)
        #expect(PlayerViewStatePolicy.maximumNativeSubtitleTrackCount >= 32)
        #expect(PlayerViewStatePolicy.maximumNativeChapterCount >= 100)
        #expect(PlayerViewStatePolicy.maximumNativeAudioTrackCount <= 256)
        #expect(PlayerViewStatePolicy.maximumNativeSubtitleTrackCount <= 256)
        #expect(PlayerViewStatePolicy.maximumNativeChapterCount <= 512)
        #expect(PlayerViewStatePolicy.maximumNativeMetadataFieldUTF8Bytes <= 1_024)
        #expect(PlayerViewStatePolicy.maximumNativeChapterHydrationDuration == .seconds(2))
    }
}

@Suite("Player reset and native metadata source-to-sink contracts")
struct PlayerNativeMetadataSourceContractTests {
    @Test("Destructive reset bypasses modal-first Back behavior and tears resources down without persistence")
    func resetUsesDedicatedCompleteTeardown() throws {
        let source = try playerSecuritySource()
        let observer = try playerSecuritySection(
            from: ".onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData))",
            to: ".onChange(of: appState.activePlayerSession?.id)",
            in: source
        )
        let reset = try playerSecurityFunction(named: "closePlayerForDataReset", in: source)
        let normalClose = try playerSecurityFunction(named: "closePlayer", in: source)

        #expect(observer.contains("closePlayerForDataReset()"))
        #expect(!observer.contains("didInitiateClose = true"))
        #expect(!reset.contains("dismissPresentedControlModalForCloseRequest("))
        #expect(reset.contains("resetTransientPlayerUIForClose()"))
        #expect(reset.contains("cleanupPlayback(clearSession: true)"))
        #expect(reset.contains("dismissDedicatedPlayerWindow()"))
        #expect(reset.contains("dismiss()"))
        #expect(!reset.contains("persistCurrentWatchProgress()"))
        #expect(!reset.contains("scrobbleStop("))

        for task in [
            "initialPlayerStateTask",
            "preparePlaybackTask",
            "postStartProgressWatchdogTask",
            "subtitleCatalogTask",
            "subtitleDownloadTask",
            "environmentAssetsTask",
            "audioTrackRefreshTask",
            "subtitleTrackRefreshTask",
            "autoPlayNextCountdownTask",
            "autoPlayNextResolveTask",
            "scrobbleTask",
            "controlsHideTask",
        ] {
            #expect(reset.contains("\(task)?.cancel()"))
            #expect(reset.contains("\(task) = nil"))
        }
        #expect(reset.contains("terminalProgressPersistTask = nil"))
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let app = try String(contentsOf: root.appendingPathComponent("VPStudio/App/AppState.swift"), encoding: .utf8)
        let appReset = try playerSecurityFunction(named: "resetAllData", in: app)
        let cancel = try #require(appReset.range(of: "playbackCheckpointQueue.cancelAll()"))
        let beginReset = try #require(appReset.range(of: "await dataMutationGate.beginReset("))
        #expect(cancel.lowerBound < beginReset.lowerBound)
        #expect(reset.contains("cancelMidPlaybackRebufferWatchdog()"))
        #expect(reset.contains("cancelAVPlayerStatusObservationIfNeeded()"))
        #expect(reset.contains("cancelVisionLifecycleTasksOnClose()"))

        // Legitimate control: ordinary Back still dismisses an open picker first.
        let modalRange = try #require(normalClose.range(
            of: "dismissPresentedControlModalForCloseRequest("
        ))
        #expect(containsIgnoringWhitespace(
            normalClose,
            """
            dismissPresentedControlModalForCloseRequest(
                requiresImmediatePlayerClose: requiresImmediateClose
            )
            """
        ))
        let teardownRange = try #require(normalClose.range(of: "cleanupPlayback(clearSession: true)"))
        #expect(modalRange.lowerBound < teardownRange.lowerBound)
    }

    @Test("All native track paths bound collections, fields, and cancellable AV mapping")
    func trackPathsUseSharedBounds() throws {
        let source = try playerSecuritySource()
        let currentTracks = try playerSecurityFunction(named: "refreshCurrentMediaTrackOptions", in: source)
        let scheduledKSTracks = try playerSecurityFunction(named: "scheduleKSTrackRefresh", in: source)
        let ksAudioCoordinator = try playerSecurityFunction(
            containing: "private func refreshKSAudioTracks(from coordinator:",
            in: source
        )
        let ksSubtitles = try playerSecurityFunction(
            containing: "private func refreshKSSubtitleTracks(from coordinator:",
            in: source
        )
        let selectKSSubtitle = try playerSecurityFunction(named: "selectKSSubtitle", in: source)
        let clearKSSubtitle = try playerSecurityFunction(named: "clearKSSubtitleSelection", in: source)
        let selectKSAudio = try playerSecurityFunction(named: "selectEngineAudio", in: source)
        let avOptions = try playerSecurityFunction(named: "refreshAVMediaOptions", in: source)
        let avMapping = try playerSecurityFunction(named: "boundedAVTrackOptions", in: source)

        #expect(currentTracks.contains("refreshKSAudioTracks(from: coordinator)"))
        #expect(scheduledKSTracks.contains("refreshKSAudioTracks(from: coordinator)"))
        #expect(ksAudioCoordinator.contains("maximumNativeAudioTrackCount"))
        #expect(ksSubtitles.contains("maximumNativeSubtitleTrackCount"))
        #expect(ksSubtitles.contains("subtitleInfos.prefix(PlayerViewStatePolicy.maximumNativeSubtitleTrackCount)"))
        #expect(!ksSubtitles.contains("subtitleInfos.first"))
        #expect(ksSubtitles.contains("boundedNativeMetadataText(info.name)"))
        #expect(avOptions.contains("maximumNativeAudioTrackCount"))
        #expect(avOptions.contains("maximumNativeSubtitleTrackCount"))
        #expect(avMapping.contains("preserving: currentIndex"))
        #expect(avOptions.contains("guard !Task.isCancelled, isCurrentAVPlayer(player) else { return }"))
        #expect(avMapping.contains("guard ownsRead() else { return [] }"))
        #expect(avMapping.contains("await Task.yield()"))
        #expect(source.contains("boundedNativeMetadataText(option.displayName)"))
        #expect(source.contains("mediaTrackSnapshot(from: track)"))
        #expect(selectKSSubtitle.contains(".prefix(PlayerViewStatePolicy.maximumNativeSubtitleTrackCount)"))
        #expect(clearKSSubtitle.contains("tracks.prefix(PlayerViewStatePolicy.maximumNativeSubtitleTrackCount)"))
        #expect(selectKSAudio.contains(".prefix(PlayerViewStatePolicy.maximumNativeAudioTrackCount)"))
    }

    @Test("Chapter work is bounded and ordinary playback does not await optional metadata")
    func chapterPathUsesCompleteAvailabilityBoundary() throws {
        let source = try playerSecuritySource()
        let chapters = try playerSecurityFunction(named: "loadChapters", in: source)
        let preparation = try playerSecurityFunction(named: "preparePlayback", in: source)

        #expect(chapters.contains("maximumNativeChapterCount"))
        #expect(chapters.contains("maximumNativeChapterHydrationDuration"))
        #expect(chapters.contains("try Task.checkCancellation()"))
        #expect(chapters.contains("guard clock.now < deadline"))
        #expect(chapters.contains("boundedNativeMetadataText(value)"))
        #expect(chapters.contains("catch is CancellationError"))
        #expect(!chapters.contains("chapterMetadata.enumerated()"))

        let playbackRange = try #require(preparation.range(of: "startAVPlayerPlayback(player)"))
        let metadataTaskRange = try #require(preparation.range(
            of: "avMediaOptionRefreshTask = Task { @MainActor in"
        ))
        let chapterRange = try #require(preparation.range(of: "await loadChapters(from: player)",
            range: metadataTaskRange.upperBound..<preparation.endIndex))
        #expect(playbackRange.lowerBound < metadataTaskRange.lowerBound)
        #expect(metadataTaskRange.lowerBound < chapterRange.lowerBound)
        let startup = preparation[..<playbackRange.lowerBound]
        let scoped = try #require(startup.range(of: "if episodeBookmark != nil || episodeStart != nil"))
        let read = try #require(startup.range(of: "await loadChapters(from: player)", range: scoped.upperBound..<startup.endIndex))
        #expect(startup[scoped.lowerBound..<read.lowerBound].contains("ContinuousClock.now + .milliseconds(600)"))
        #expect(chapters.contains("chapters.count == chapterMetadata.count && !didBoundText"))
    }
}

private func playerSecuritySource() throws -> String {
    let testsDirectory = TestSourceTree.url(#filePath)
        .deletingLastPathComponent()
        .deletingLastPathComponent()
    let repositoryRoot = testsDirectory.deletingLastPathComponent()
    let sourceURL = repositoryRoot
        .appendingPathComponent("VPStudio")
        .appendingPathComponent("Views/Windows/Player/PlayerView.swift")
    return try String(contentsOf: sourceURL, encoding: .utf8)
}

private func playerSecuritySection(
    from startToken: String,
    to endToken: String,
    in source: String
) throws -> String {
    let start = try #require(source.range(of: startToken))
    let end = try #require(source.range(of: endToken, range: start.upperBound..<source.endIndex))
    return String(source[start.lowerBound..<end.lowerBound])
}

private func playerSecurityFunction(named name: String, in source: String) throws -> String {
    try playerSecurityFunction(containing: "func \(name)(", in: source)
}

private func playerSecurityFunction(containing signature: String, in source: String) throws -> String {
    let signatureRange = try #require(source.range(of: signature))
    let openBrace = try #require(source[signatureRange.upperBound...].firstIndex(of: "{"))
    var depth = 0
    var index = openBrace
    while index < source.endIndex {
        switch source[index] {
        case "{":
            depth += 1
        case "}":
            depth -= 1
            if depth == 0 {
                return String(source[signatureRange.lowerBound...index])
            }
        default:
            break
        }
        index = source.index(after: index)
    }
    throw PlayerSecuritySourceError.unterminatedFunction(signature)
}

private func containsIgnoringWhitespace(_ source: String, _ snippet: String) -> Bool {
    let normalizedSource = source.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    let normalizedSnippet = snippet.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
    return normalizedSource.contains(normalizedSnippet)
}

private enum PlayerSecuritySourceError: Error {
    case unterminatedFunction(String)
}
