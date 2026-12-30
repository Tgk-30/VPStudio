import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Playback recovery honors the selected engine")
@MainActor
struct PlayerPlaybackEngineRouteTests {
    private enum Failure: Error { case unreadable }

    @Test func aManagedAVIWithoutAnIndexCannotRetireTheMountedDirectPlayer() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "restart-avi-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fixture = try aviWithoutIndex(in: directory)
        #expect(PlayerEngineSelector().engineOrder(for: fixture, playbackMode: .apple) == [.avPlayer])
        let admission = await EmbeddedPlaybackAdmission.confirm(stream: fixture, ownsLaunch: { true }, fallback: .disabled, readMode: { .apple })
        #expect(admission == .unsupported(.apple))
        let body = try playerSource()
        let start = try #require(body.range(of: "private func applySavedAVPlayerMode("))
        let end = try #require(body.range(of: "private func restartInSavedAVPlayerAfterMenuDismissal(",
            range: start.upperBound..<body.endIndex))
        let action = body[start.lowerBound..<end.lowerBound]
        let gate = try #require(action.range(of: "await PlayerNativeBridgeRestartAdmission.confirm("))
        let preparation = try #require(action.range(of: "startPlaybackPreparation(for: currentStream"))
        #expect(gate.lowerBound < preparation.lowerBound)
        let admissionBranch = action[gate.lowerBound..<preparation.lowerBound]
        #expect(admissionBranch.contains("ownsRestart: ownsRestart"))
        #expect(admissionBranch.contains("guard ownsRestart() else { return false }"))
        #expect(admissionBranch.contains("unsupportedNativeRestart)\n                return false"))
    }

    @Test(arguments: ["NativeMediaProducer.mkv", "NativeMediaWebMVP8Clock.webm"])
    func existingDirectPlaybackIsNotDisplacedByAnInvalidAuthoredIndex(fileName: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "restart-matroska-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        var data = try Data(contentsOf: root.appending(path: "Fixtures/NativeMedia/\(fileName)"))
        let pass = directory.appending(path: fileName)
        try data.write(to: pass)
        let cueID = Data([0x1c, 0x53, 0xbb, 0x6b])
        // Leave the explicit SeekHead target intact, but replace its destination.
        // A damaged advertised table must not be treated as a deliberately
        // absent index and guessed at before displacing a playing engine.
        let cueElement = try #require(data.range(of: cueID, options: .backwards))
        let earlierCueID = try #require(data.range(of: cueID))
        try #require(cueElement != earlierCueID)
        data[cueElement.upperBound - 1] = 0x6a
        let missingIndex = directory.appending(path: "Invalid index \(fileName)")
        try data.write(to: missingIndex)

        func download(_ url: URL) -> StreamInfo {
            var stream = Fixtures.stream(url: url.absoluteString, codec: .unknown, fileName: url.lastPathComponent)
            stream.debridService = "local"
            stream.downloadedCopyFingerprint = "restart-matroska-fixture"
            return stream
        }
        let broken = download(missingIndex)
        #expect(PlayerEngineSelector().engineOrder(for: broken, playbackMode: .apple) == [.avPlayer])
        #expect(await EmbeddedPlaybackAdmission.confirm(stream: broken, ownsLaunch: { true }, readMode: { .apple }) == .allowed)
        #expect(PlayerNativeBridgeRestartAdmission.needsLocalIndexCheck(broken))
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(stream: broken, ownsRestart: { true }, readMode: { .apple }) == .unsupported)
        let valid = download(pass)
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(stream: valid, ownsRestart: { true }, readMode: { .apple }) == .allowed)
        try FileManager.default.removeItem(at: missingIndex)
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(stream: broken, ownsRestart: { true }, readMode: { .apple }) == .sourceUnavailable)
    }

    @Test func mountedNativeBridgeCheckDoesNotOpenRemoteSourcesOrCommitAfterAModeChange() async throws {
        let remote = Fixtures.stream(url: "https://93.184.216.34/movie", codec: .unknown, fileName: "Movie.mkv")
        #expect(!PlayerNativeBridgeRestartAdmission.needsLocalIndexCheck(remote))
        let unused = await PlayerNativeBridgeRestartAdmission.confirm(stream: remote, ownsRestart: { true }) {
            Issue.record("A remote read and mode check are not part of the local replacement gate")
            return .apple
        }
        #expect(unused == .superseded)

        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appending(path: "Fixtures/NativeMedia/NativeManagedIndexedAVI.avi")
        var tagged = Fixtures.stream(url: url.absoluteString, codec: .xvid, fileName: url.lastPathComponent)
        tagged.debridService = "local"
        tagged.downloadedCopyFingerprint = "restart-tagged-fixture"
        #expect(PlayerNativeBridgeRestartAdmission.needsLocalIndexCheck(tagged))
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(stream: tagged, ownsRestart: { true }, readMode: { .apple }) == .allowed)
        var checks = 0
        let discarded = await PlayerNativeBridgeRestartAdmission.confirm(stream: tagged, ownsRestart: { true }) {
            checks += 1
            return checks == 1 ? .apple : .ksPlayerDirect
        }
        #expect(checks == 2)
        #expect(discarded == .superseded)
    }

    @Test(arguments: ["NativeManagedIndexedAVI.avi", "PGSRec709.mkv"],
          ["unchanged", "atomic-replacement", "in-place-edit", "obsolete-refusal"])
    func restartRevalidatesTheInspectedDownloadAfterReadingSettings(fileName: String, change: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "restart-file-pin-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/\(fileName)")
        let bytes = try Data(contentsOf: original)
        let url = directory.appending(path: fileName)
        try (change == "obsolete-refusal" ? Data(repeating: 0, count: bytes.count) : bytes).write(to: url)
        var stream = Fixtures.stream(url: url.absoluteString, codec: .unknown, fileName: fileName, debridService: "local")
        stream.downloadedCopyFingerprint = "same-path-and-download-record"
        var reads = 0
        let result = await PlayerNativeBridgeRestartAdmission.confirm(
            stream: stream, allowsIndexedPGS: true, ownsRestart: { true }) {
                reads += 1
                if reads == 2 {
                    switch change {
                    case "atomic-replacement", "obsolete-refusal":
                        // Even equal bytes and size cannot transfer an issued
                        // decision to a different file at the same path.
                        try bytes.write(to: url, options: .atomic)
                    case "in-place-edit":
                        let handle = try FileHandle(forUpdating: url)
                        defer { try? handle.close() }
                        try handle.seek(toOffset: UInt64(bytes.count - 1))
                        try handle.write(contentsOf: Data([bytes[bytes.count - 1] ^ 1]))
                    default:
                        break
                    }
                }
                return .apple
            }
        #expect(reads == 2 && PlayerStreamURLPolicy.isLaunchable(stream))
        #expect(result == (change == "unchanged" ? .allowed : .sourceUnavailable))
        if change == "atomic-replacement" || change == "obsolete-refusal" {
            #expect(await PlayerNativeBridgeRestartAdmission.confirm(
                stream: stream, allowsIndexedPGS: true, ownsRestart: { true }, readMode: { .apple }) == .allowed)
        }
    }

    @Test func mountedRestartAdmitsVerifiedLocalImageCaptions() async throws {
        let url = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/PGSRec709.mkv")
        var stream = Fixtures.stream(url: url.absoluteString, codec: .unknown, fileName: url.lastPathComponent,
                                     debridService: "local")
        stream.downloadedCopyFingerprint = "restart-bitmap-fixture"
        #expect(PlayerNativeBridgeRestartAdmission.needsLocalIndexCheck(stream))
        #expect(PlayerEngineSelector().engineOrder(for: stream, playbackMode: .apple) == [.avPlayer])
        let admission = await PlayerNativeBridgeRestartAdmission.confirm(
            stream: stream, allowsIndexedPGS: true, ownsRestart: { true }, readMode: { .apple })
        #expect(admission == .allowed, "The native video window supports this file’s indexed image captions")
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(
            stream: stream, allowsIndexedPGS: false, ownsRestart: { true }, readMode: { .apple }) == .unsupported)
    }

    @Test func mountedRestartRefusesInvalidImageTimingEvenWithAValidSeekIndex() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "restart-pgs-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let original = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appending(path: "Fixtures/NativeMedia/PGSTrackSwitch.mkv")
        var data = try Data(contentsOf: original)
        // Leave the authored seek index intact, but lace the first PGS block.
        // NativeIndexedPGSDisplaySetTests independently identify this packet.
        try #require(data.count >= 2864)
        try #require(Array(data[2859..<2864]) == [0x82, 0x0f, 0xa0, 0x80, 0x16])
        data[2862] = 0x82
        let url = directory.appending(path: "Laced image subtitles.mkv")
        try data.write(to: url)
        let trackCount = try await Task.detached {
            let reader = try NativeMediaFileReader(url: url)
            return try NativeMatroskaCueCatalog.read(from: reader, allowsIndexedPGS: true).tracks.filter(\.isPGS).count
        }.value
        #expect(trackCount == 2)
        var stream = Fixtures.stream(url: url.absoluteString, codec: .unknown, fileName: url.lastPathComponent,
                                     debridService: "local")
        stream.downloadedCopyFingerprint = "restart-bitmap-fixture"
        #expect(await PlayerNativeBridgeRestartAdmission.confirm(
            stream: stream, allowsIndexedPGS: true, ownsRestart: { true }, readMode: { .apple }) == .unsupported)
    }

    @Test func nativeRestartRefusalDoesNotFollowTheSameCutIntoADifferentPresentation() {
        let revision = UUID()
        let refusal = PlayerNativeRestartRefusal(streamID: "cut", sourceRevision: revision, allowsIndexedPGS: false)
        let route = PlayerPlaybackEngineRoute(streamID: "cut", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        for allowsIndexedPGS in [false, true] {
            #expect(refusal.matches(streamID: "cut", sourceRevision: revision, allowsIndexedPGS: allowsIndexedPGS) == !allowsIndexedPGS)
            #expect(route.canResumeOpenedDirectVideo(streamID: "cut", sourceRevision: revision, action: .play,
                refusal: refusal, hasPlayableMountedDecoder: true, allowsIndexedPGS: allowsIndexedPGS) == !allowsIndexedPGS)
        }
        #expect(!refusal.matches(streamID: "other", sourceRevision: revision, allowsIndexedPGS: false))
        #expect(!refusal.matches(streamID: "cut", sourceRevision: UUID(), allowsIndexedPGS: false))
    }

    @Test func nativeRestartAndStartupAgreeOnTheLiveBitmapSurface() throws {
        let source = try playerSource()
        #expect(source.contains("consumesBitmapSubtitles: canConsumeNativeBitmapSubtitles(for: stream, mode: playbackMode)"))
        let start = try #require(source.range(of: "private func canConsumeNativeBitmapSubtitles("))
        let end = try #require(source.range(of: "private func restartInSavedAVPlayerAfterMenuDismissal(",
            range: start.upperBound..<source.endIndex))
        let action = source[start.lowerBound..<end.lowerBound]
        #expect(action.contains("mode == .apple && stream.streamURL.isFileURL"))
        #expect(action.contains("!playerEngineSelector.requiresCustomStereoSurface(for: stream)"))
        #expect(action.contains("!nativeApplePlayer.isPresented && !nativeApplePlayer.isTransitioning"))
        #expect(action.contains("!appState.isImmersiveSpaceOpen"))
        #expect(action.contains("let allowsIndexedPGS = canConsumeNativeBitmapSubtitles(for: stream, mode: .apple)"))
        #expect(action.contains("&& canConsumeNativeBitmapSubtitles(for: stream, mode: .apple) == allowsIndexedPGS"))
        #expect(action.contains("stream: stream, allowsIndexedPGS: allowsIndexedPGS, ownsRestart: ownsRestart"))
    }

    @Test(arguments: ["ready", "mode-changed", "source-changed", "unreadable"])
    func mountedRestartRequiresTheIndexAndTheSameCurrentNativeChoice(scenario: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "restart-indexed-avi-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let source = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().appending(path: "Fixtures/NativeMedia/NativeManagedIndexedAVI.avi")
        let valid = directory.appending(path: "Indexed Cut.avi")
        try FileManager.default.copyItem(at: source, to: valid)
        var stream = Fixtures.stream(url: valid.absoluteString, codec: .unknown, fileName: valid.lastPathComponent)
        stream.debridService = "local"
        stream.downloadedCopyFingerprint = "restart-indexed-fixture"
        var owned = true
        var reads = 0
        let admission = await EmbeddedPlaybackAdmission.confirm(stream: stream, ownsLaunch: { owned },
                                                                requiredMode: .apple) {
            reads += 1
            if reads == 1 { return .apple }
            switch scenario {
            case "mode-changed": return .ksPlayerDirect
            case "source-changed": owned = false
            case "unreadable": throw Failure.unreadable
            default: break
            }
            return .apple
        }
        #expect(reads == 2)
        let expected: EmbeddedPlaybackAdmission = scenario == "ready" ? .allowed
            : scenario == "unreadable" ? .settingsUnavailable : .superseded
        #expect(admission == expected)
    }

    private func aviWithoutIndex(in directory: URL) throws -> StreamInfo {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let original = try Data(contentsOf: root.appending(path: "Fixtures/NativeMedia/NativeManagedIndexedAVI.avi"))
        func length(at offset: Int) -> Int {
            (0..<4).reduce(0) { $0 | Int(original[offset + $1]) << ($1 * 8) }
        }
        var offset = 12
        while offset + 8 <= original.count && original[offset..<offset + 4] != Data("idx1".utf8) {
            let count = length(at: offset + 4)
            offset += 8 + count + (count % 2)
        }
        try #require(offset + 8 <= original.count)
        var movie = Data(original.prefix(offset))
        let riffSize = UInt32(movie.count - 8).littleEndian
        withUnsafeBytes(of: riffSize) { movie.replaceSubrange(4..<8, with: $0) }
        let url = directory.appending(path: "Unsized Cut.avi")
        try movie.write(to: url)
        var stream = Fixtures.stream(url: url.absoluteString, codec: .unknown, fileName: url.lastPathComponent)
        stream.debridService = "local"
        stream.downloadedCopyFingerprint = "restart-fixture-copy"
        return stream
    }

    @Test(arguments: PlayerEngineKind.allCases)
    func singleEngineRouteNeverInventsAnAlternate(engine: PlayerEngineKind) {
        let route = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: nil, orderedEngines: [engine])
        #expect(!PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(
            priorAttempts: 0, failedEngine: engine, engineOrder: route.engineOrder(for: "movie")))
    }

    @Test func automaticDesktopRouteRetainsItsActualAlternatesAndAttemptLimit() {
        let route = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: nil, orderedEngines: [.avPlayer, .ksPlayer])
        #expect(route.engineOrder(for: "movie") == [.avPlayer, .ksPlayer])
        #expect(PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(
            priorAttempts: 0, failedEngine: .avPlayer, engineOrder: route.engineOrder(for: "movie")))
        #expect(!PlayerWatchdogEngineFailoverPolicy.shouldAttemptAlternateEngine(
            priorAttempts: 1, failedEngine: .avPlayer, engineOrder: route.engineOrder(for: "movie")))
    }

    @Test func filteredRecoveryRouteDoesNotReinsertTheExcludedEngine() {
        let route = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: nil, orderedEngines: [.ksPlayer])
        #expect(route.engineOrder(for: "movie") == [.ksPlayer])
        #expect(!route.engineOrder(for: "movie").contains(.avPlayer))
    }

    @Test func anotherMovieCannotBorrowTheOldRoute() {
        let route = PlayerPlaybackEngineRoute(streamID: "old", playbackMode: .apple, orderedEngines: [.avPlayer])
        #expect(route.engineOrder(for: "new").isEmpty)
        #expect(route.retainedMode(for: "new", recoveryStreamID: "new") == nil)
        #expect(route.retainedMode(for: "old", recoveryStreamID: "new") == nil)
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func onlySameSourceRecoveryRetainsTheActiveMode(mode: PlayerPlaybackMode) {
        let route = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: mode, orderedEngines: [])
        #expect(route.retainedMode(for: "movie", recoveryStreamID: "movie") == mode)
        #expect(route.retainedMode(for: "movie", recoveryStreamID: nil) == nil)
        #expect(route.retainedMode(for: "another", recoveryStreamID: "movie") == nil)
    }

    @Test func aNativeRecoveryDoesNotApplyDirectToTheCurrentVideo() async throws {
        var reads = 0
        let result = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: .apple) {
            reads += 1
            return .ksPlayerDirect
        }
        #expect(result == .apple && reads == 0)
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func directRecoveryRequiresTheCurrentSavedChoice(mode: PlayerPlaybackMode) async throws {
        var reads = 0
        let result = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: .ksPlayerDirect) {
            reads += 1
            return mode
        }
        #expect(result == mode && reads == 1)
    }

    @Test func directRecoveryDoesNotStartKSPlayerAfterAReadFailure() async {
        await #expect(throws: Failure.unreadable) {
            try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: .ksPlayerDirect) { throw Failure.unreadable }
        }
    }

    @Test func aSaveDuringStartupInvalidatesTheEarlierDirectRead() async throws {
        var reads = 0
        var revision: UInt64 = 0
        let result = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(
            retained: .ksPlayerDirect, preferenceRevision: { revision }) {
            reads += 1
            if reads == 1 {
                revision += 1
                return .ksPlayerDirect
            }
            return .apple
        }
        #expect(result == .apple && reads == 2)
    }

    @Test func savedAVPlayerOnlyReplacesTheCurrentKSRoute() {
        let direct = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        let native = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .apple, orderedEngines: [.avPlayer])
        #expect(direct.needsSavedNativeMode(.apple, for: "movie"))
        #expect(!direct.needsSavedNativeMode(.ksPlayerDirect, for: "movie"))
        #expect(!direct.needsSavedNativeMode(.apple, for: "other-movie"))
        #expect(!native.needsSavedNativeMode(.apple, for: "movie"))
    }

    @Test func aRetainedModeDoesNotDependOnAHealthySettingsRead() async throws {
        let mode = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: .apple) { throw Failure.unreadable }
        #expect(mode == .apple)
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func deliveryURLRefreshCanCarryTheModeOnlyThroughAMatchingRecoveryContext(mode: PlayerPlaybackMode) {
        let old = PlayerPlaybackEngineRoute(streamID: "old-url", playbackMode: mode, orderedEngines: [.avPlayer])
        #expect(PlayerPlaybackEngineRoute.recoveryMode(for: "new-url", recoveryStreamID: "new-url",
            explicit: mode, route: old) == mode)
        #expect(PlayerPlaybackEngineRoute.recoveryMode(for: "new-url", recoveryStreamID: "other-movie",
            explicit: mode, route: old) == nil)
        #expect(PlayerPlaybackEngineRoute.recoveryMode(for: "new-url", recoveryStreamID: nil,
            explicit: mode, route: old) == nil)
        #expect(PlayerPlaybackEngineRoute.recoveryMode(for: "new-url", recoveryStreamID: "new-url",
            explicit: nil, route: old) == nil)
    }

    @Test func ordinarySameSourceRecoveryUsesItsSnapshotWithoutAnExplicitOverride() {
        let route = PlayerPlaybackEngineRoute(streamID: "movie", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        #expect(PlayerPlaybackEngineRoute.recoveryMode(for: "movie", recoveryStreamID: "movie",
            explicit: nil, route: route) == .ksPlayerDirect)
    }

    @Test(arguments: PlayerPlaybackMode.allCases)
    func aNewVideoReadsTheCurrentSavedChoice(mode: PlayerPlaybackMode) async throws {
        var reads = 0
        let result = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil) { reads += 1; return mode }
        #expect(result == mode && reads == 1)
    }

    @Test func aNewVideoDoesNotConvertAReadFailureToAnEngineChoice() async {
        await #expect(throws: Failure.unreadable) {
            try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil) { throw Failure.unreadable }
        }
    }

    @Test func cancelledRecoveryDoesNotReadOrChooseAnEngine() async {
        var reads = 0
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: .apple) {
                reads += 1
                return .ksPlayerDirect
            }
        }
        switch await task.result {
        case .failure(let error): #expect(error is CancellationError)
        case .success: Issue.record("Cancelled preparation selected an engine")
        }
        #expect(reads == 0)
    }

    @Test(arguments: PlayerEngineKind.allCases)
    func failureMessageNamesTheActualEngineNotAnUnattemptedFallback(engine: PlayerEngineKind) {
        let message = PlayerPlaybackEngineRoute.decodedVideoFailureMessage(for: engine)
        #expect(message.contains(engine.displayName))
        #expect(!message.contains("Both"))
        #expect(message.contains("Retry"))
    }

    @Test func watchdogsUseTheCapturedRouteNotLegacyAutomaticRouting() throws {
        let source = try playerSource()
        #expect(source.components(separatedBy: "let engineOrder = failoverEngines(for: staleStream)").count == 3)
        #expect(!source.contains("engineOrder(for: staleStream, strategy: .adaptive)"))
    }

    @Test func directMountRequiresASecondConfirmedReadEvenWithoutASettingsNotification() throws {
        let source = try playerSource()
        let start = try #require(source.range(of: "let prepared = try await ksPlayerEngine.prepare("))
        let mounted = try #require(source.range(of: "activeEngine = .ksPlayer", range: start.upperBound..<source.endIndex))
        let admission = source[start.upperBound..<mounted.lowerBound]
        #expect(admission.contains("guard await admitPendingDirectStartup(stream: stream, preparationID: preparationID"))
        let helper = try #require(source.range(of: "private func admitPendingDirectStartup("))
        let helperEnd = try #require(source.range(of: "private func preparePausedSeekRecovery(",
            range: helper.upperBound..<source.endIndex))
        let check = source[helper.lowerBound..<helperEnd.lowerBound]
        #expect(check.contains("preferenceRevision: { playbackModeRevision }, readMode: loadPlayerPlaybackMode"))
        #expect(check.contains("case .settingsUnavailable:\n            failToReadPlaybackMode()"))
        #expect(check.contains("confirmedPlaybackMode: .apple"))
    }

    @Test func attachedDirectStartupStillRequiresConsentBeforeEitherTransportStart() throws {
        // The optional input is a hash-pinned copy of the prior source for the
        // before-control. It does not mount a renderer or exercise transport.
        let source: String
        if let prior = ProcessInfo.processInfo.environment["VPSTUDIO_PRIOR_DIRECT_STARTUP_SOURCE"] {
            source = try String(contentsOfFile: prior, encoding: .utf8)
        } else {
            source = try playerSource()
        }
        let mount = try #require(source.range(of: "coordinator.prepare(request)"))
        let firstSeek = try #require(source.range(of: "try await preparePausedSeekRecovery(",
            range: mount.upperBound..<source.endIndex))
        let play = try #require(source.range(of: "startKSPlayerPlayback(coordinator)", range: mount.upperBound..<source.endIndex))
        for transport in [firstSeek, play] {
            let before = source[mount.upperBound..<transport.lowerBound]
            #expect(before.contains("guard await admitPendingDirectStartup("))
            #expect(before.contains("recoveryContext: recoveryContext, attached: coordinator) else { return }"))
        }
    }

    @Test func aPendingDirectStartupReopensTheExactCheckpointInNativeWithoutProbingALiveRestart() throws {
        let source = try playerSource()
        let helper = try #require(source.range(of: "private func admitPendingDirectStartup("))
        let end = try #require(source.range(of: "private func preparePausedSeekRecovery(",
            range: helper.upperBound..<source.endIndex))
        let startup = source[helper.lowerBound..<end.lowerBound]
        #expect(startup.contains("coordinator.map(isCurrentPlaybackSession)"))
        #expect(startup.contains("resumeTarget: resumeTarget ?? 0"))
        #expect(startup.contains("startsPaused: !isPlaybackRequestedByUser"))
        #expect(startup.contains("checksEpisodeBookmark: recoveryContext?.checksEpisodeBookmark ?? true"))
        #expect(startup.contains("startsFromBeginning: resumeTarget == nil"))
        #expect(startup.contains("sourceHandoff: pendingSourceSwitchHandoff, confirmedPlaybackMode: .apple"))
        #expect(!startup.contains("engine.currentTime"))
        #expect(!startup.contains("PlayerNativeBridgeRestartAdmission"))
    }

    @Test func playAndReplayOfAnExistingDirectSessionRecheckTheSavedChoiceBeforeResuming() throws {
        let source = try playerSource()
        let transport = try #require(source.range(of: "private func togglePlayPause()"))
        let start = try #require(source.range(of: "private func requestKSPlaybackCheckingSavedMode("))
        let end = try #require(source.range(of: "private func pausePlaybackFromUser()", range: start.upperBound..<source.endIndex))
        let dispatcher = source[transport.lowerBound..<start.lowerBound]
        #expect(dispatcher.contains("requestKSPlaybackCheckingSavedMode(.play)"))
        #expect(dispatcher.contains("requestKSPlaybackCheckingSavedMode(.replay)"))
        let handler = source[start.lowerBound..<end.lowerBound]
        #expect(handler.contains("activePreparePlaybackID == preparationID && isCurrentPlaybackSession(coordinator)"))
        #expect(handler.contains("trackSourceRevision == sourceRevision && foregroundPositionRevision == positionRevision"))
        #expect(handler.contains("!isScrubbing && canMutateSharedPlayerState && !appState.isResettingAllData"))
        #expect(handler.contains("retained: nil, preferenceRevision: { playbackModeRevision },"))
        #expect(handler.contains("ownsRequest: isCurrentRequest, read: loadPlayerPlaybackMode"))
        #expect(handler.contains("guard isCurrentRequest() else { return }\n            if mode == .apple"))
        #expect(handler.contains("await applySavedAVPlayerMode(resumeTarget: action == .replay ? replayStart : nil,"))
        #expect(handler.contains("requestsPlayback: true, ownsRequest: isCurrentRequest)"))
        #expect(handler.contains("} else if action == .replay {\n                replayLoadedVideo()\n            } else {\n                playLoadedVideo()"))
        #expect(!handler.contains("expandAppleEnvironmentFromControls()"))
        #expect(source.contains("onScrubBegin: {\n                foregroundPositionRevision = UUID()"))
    }

    @Test func avPlayerRefusalDoesNotConsumePlayForTheAlreadyOpenedDirectCut() throws {
        let source = try playerSource()
        let start = try #require(source.range(of: "private func requestKSPlaybackCheckingSavedMode("))
        let end = try #require(source.range(of: "private func pausePlaybackFromUser()", range: start.upperBound..<source.endIndex))
        let handler = source[start.lowerBound..<end.lowerBound]
        let savedAVPlayer = try #require(handler.range(of: "if mode == .apple, playbackEngineRoute?.isCompatibilityRecovery(for: streamID) != true {"))
        let otherMode = try #require(handler.range(of: "} else if action == .replay", range: savedAVPlayer.upperBound..<handler.endIndex))
        let nativeChoice = handler[savedAVPlayer.upperBound..<otherMode.lowerBound]
        #expect(nativeChoice.contains("canResumeOpenedDirectVideo"))
        #expect(nativeChoice.contains("playLoadedVideo()"))
        #expect(nativeChoice.contains("guard !switched, canResumeOpenedDirectVideo()"))
        #expect(nativeChoice.contains("coordinator.isReadyToPlay && hasPlayedOnce"))
        #expect(nativeChoice.contains("pendingPausedSeekRecovery == nil"))
        #expect(nativeChoice.contains("pausedSeekFrameState == .idle"))
        #expect(!nativeChoice.contains("replayLoadedVideo()"))
        #expect(!nativeChoice.contains("startPlaybackPreparation("))
        #expect(source.contains("sourceAdmitsAVPlayer: currentSourceAdmitsAVPlayer,"))
        #expect(source.contains("!hasCurrentNativeRestartRefusal"))
        #expect(source.contains("nativeRestartRefusal?.matches(streamID: currentStream.id, sourceRevision: trackSourceRevision,\n            allowsIndexedPGS: canConsumeNativeBitmapSubtitles(for: currentStream, mode: .apple)) == true"))
        let prepare = try #require(source.range(of: "private func startPlaybackPreparation("))
        let next = try #require(source.range(of: "private func resetWatchdogEngineFailoverAttempts(", range: prepare.upperBound..<source.endIndex))
        let preparation = source[prepare.upperBound..<next.lowerBound]
        let newRevision = try #require(preparation.range(of: "trackSourceRevision = UUID()"))
        let clearRefusal = try #require(preparation.range(of: "nativeRestartRefusal = nil"))
        let prepareTask = try #require(preparation.range(of: "preparePlaybackTask = Task {"))
        #expect(newRevision.lowerBound < clearRefusal.lowerBound && clearRefusal.lowerBound < prepareTask.lowerBound)
    }

    @Test func onlyPlayCanResumeTheExactPreviouslyAuthorizedDirectDecoder() {
        let revision = UUID()
        let refusal = PlayerNativeRestartRefusal(streamID: "cut", sourceRevision: revision)
        for action: PlayerPlayPauseControlAction in [.play, .pause, .replay, .retry] {
            for mode: PlayerPlaybackMode? in [.ksPlayerDirect, .apple, nil] {
                for prepared in [false, true] {
                    let route = PlayerPlaybackEngineRoute(streamID: "cut", playbackMode: mode, orderedEngines: [.ksPlayer])
                    #expect(route.canResumeOpenedDirectVideo(streamID: "cut", sourceRevision: revision, action: action,
                        refusal: refusal, hasPlayableMountedDecoder: prepared)
                        == (action == .play && mode == .ksPlayerDirect && prepared))
                }
            }
        }
        let route = PlayerPlaybackEngineRoute(streamID: "cut", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        #expect(!route.canResumeOpenedDirectVideo(streamID: "cut", sourceRevision: UUID(), action: .play,
            refusal: refusal, hasPlayableMountedDecoder: true))
        #expect(!route.canResumeOpenedDirectVideo(streamID: "new-cut", sourceRevision: revision, action: .play,
            refusal: refusal, hasPlayableMountedDecoder: true))
        #expect(!route.canResumeOpenedDirectVideo(streamID: "cut", sourceRevision: revision, action: .play,
            refusal: nil, hasPlayableMountedDecoder: true))
    }

    #if os(visionOS)
    @Test func refusedSourceViewingKeepsTheAlternativeAndTheExactEngineExplanation() throws {
        let offer = PlayerAppleTheaterPolicy.viewingOffer(readiness: .compatibility,
            activeEngine: .ksPlayer, savedMode: .apple, isPreparing: false, sourceAdmitsAVPlayer: false)
        #expect(offer.action == .sourcesForExpansion && !offer.accepts(.restartInAVPlayer) && !offer.accepts(.expand))
        #expect(offer.explanation.contains("Apple's player is already selected"))
        #expect(offer.explanation.contains("Keep watching here"))
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_RESUME_GEOMETRY_OUTPUT"] else { return }
        for (label, size) in [("regular", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let content = PlayerViewingContent(offer: offer, canOpenCinema: true, isCinemaSelected: false,
                isMovieWindowSelected: true, onPrimary: { _ in }, onSources: {}, onCinema: {}, onWindow: {}) {
                Label("Playback Settings", systemImage: "slider.horizontal.3")
            } importedEnvironmentAction: {
                EmptyView()
            }
            .padding(16).frame(width: 472)
            .background(Color.black)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let renderer = ImageRenderer(content: content)
            renderer.scale = 2
            let image = try #require(renderer.uiImage?.pngData())
            try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("\(label)-refused-viewing.png"))
        }
    }
    #endif

    @Test func sourcePublishesTheFilteredRouteBeforeOpeningAnEngine() throws {
        let source = try playerSource()
        let removed = try #require(source.range(of: "orderedEngines.removeAll { $0 == engineToExclude }"))
        let snapshot = try #require(source.range(of: "playbackEngineRoute = PlayerPlaybackEngineRoute("))
        let open = try #require(source.range(of: "for kind in orderedEngines {"))
        #expect(removed.lowerBound < snapshot.lowerBound && snapshot.lowerBound < open.lowerBound)
        let between = source[removed.upperBound..<snapshot.lowerBound]
        #expect(between.contains("guard !orderedEngines.isEmpty else"))
        #expect(between.contains("Your playback setting has not changed."))
        #expect(source.contains("let engineToExclude = switchesFromDirect ? nil : excludedRecoveryEngine"))
    }

    @Test func startingAReplacementCapturesRecoveryModeThenRevokesOldWatchdogs() throws {
        let source = try playerSource()
        let start = try #require(source.range(of: "private func startPlaybackPreparation("))
        let end = try #require(source.range(of: "private func resetWatchdogEngineFailoverAttempts", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        let retained = try #require(body.range(of: "let retainedPlaybackMode = keepsExpandedAVPlayer ? .apple : confirmedPlaybackMode ?? PlayerPlaybackEngineRoute.recoveryMode("))
        let cleared = try #require(body.range(of: "playbackEngineRoute = nil"))
        #expect(retained.lowerBound < cleared.lowerBound)
        #expect(body.contains("postStartProgressWatchdogTask?.cancel()"))
        #expect(body.contains("cancelMidPlaybackRebufferWatchdog()"))
        #expect(body.contains("retainedPlaybackMode: retainedPlaybackMode"))
    }

    @Test func sourceRefreshPathsPreserveModePositionAndPauseIntent() throws {
        let source = try playerSource()
        #expect(source.components(separatedBy: "adoptRefreshedStream(refreshedStream, replacing:").count == 5)
        #expect(source.components(separatedBy: "retainedMode: retainedPlaybackMode, prefersNativeMatroska:").count == 3)
        let start = try #require(source.range(of: "private func adoptRefreshedStream("))
        let end = try #require(source.range(of: "private func ", range: start.upperBound..<source.endIndex))
        let adoption = source[start.lowerBound..<end.lowerBound]
        #expect(adoption.contains("currentStream.id == staleStream.id"))
        #expect(adoption.contains("PlayerStreamRefreshPolicy.queueWithRefreshedPrimary("))
        #expect(adoption.contains("currentStream = refreshedStream"))
        #expect(adoption.contains("startPlaybackPreparation(for: refreshedStream, recoveryContext: PlayerPlaybackRecoveryContext("))
        #expect(adoption.contains("let renewedOpening = currentSourceOpeningHandoff?.retargeted(to: refreshedStream.id)"))
        #expect(adoption.contains("streamID: refreshedStream.id, resumeTarget: renewedOpening?.position ?? resumeTarget"))
        #expect(adoption.contains("sourceHandoff: renewedOpening"))
        #expect(adoption.contains("startsPaused: !isPlaybackRequestedByUser"))
        #expect(adoption.contains("playbackMode: retainedMode"))
        let startupAdoptions = source.components(separatedBy: "adoptRefreshedStream(refreshedStream, replacing: stream,")
        #expect(startupAdoptions.count == 3)
        for adoption in startupAdoptions.dropFirst() {
            let call = adoption.split(separator: "\n").prefix(3).joined(separator: "\n")
            #expect(call.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("resumeTarget: resumeTarget ?? 0,"))
            #expect(call.contains("retainedMode: playbackEngineRoute?.playbackMode,"))
            #expect(call.contains("checksEpisodeBookmark: episodeBookmark != nil"))
            #expect(call.contains("startsFromBeginning: episodeStart != nil)"))
        }
    }

    @Test func newPlaybackHasOneStarterAndRenewalsCannotRetriggerTheInitialStart() throws {
        let source = try playerSource()
        #expect(!source.contains(".task(id: currentStream.id)"))
        #expect(source.components(separatedBy: "await preparePlayback(").count == 2)
        #expect(source.contains("guard !disablesAutomaticTasks, !hasStartedPlaybackPreparation else { return }"))
        #expect(source.contains("hasStartedPlaybackPreparation = true"))
        let switchStart = try #require(source.range(of: "private func switchToStream("))
        let switchEnd = try #require(source.range(of: "private func handlePlaybackProgressForAutoplay(", range: switchStart.upperBound..<source.endIndex))
        let sourceSwitch = source[switchStart.lowerBound..<switchEnd.lowerBound]
        #expect(sourceSwitch.components(separatedBy: "startPlaybackPreparation(").count == 2)
        #expect(sourceSwitch.contains("if !disablesAutomaticTasks {"))
        #expect(sourceSwitch.contains("startPlaybackPreparation(for: plan.stream, recoveryContext: restart, sourceHandoff: handoff,"))
        #expect(sourceSwitch.contains("keepsExpandedAVPlayer: keepsExpandedAVPlayer,"))
        #expect(sourceSwitch.contains("confirmedPlaybackMode: confirmedPlaybackMode, stagedExpandedCandidate: stagedExpandedCandidate"))
        #expect(source.contains("let retainedPlaybackMode = keepsExpandedAVPlayer ? .apple : confirmedPlaybackMode ?? PlayerPlaybackEngineRoute.recoveryMode("))
        let episodeStart = try #require(source.range(of: "startPlaybackPreparation(for: stream, keepsExpandedAVPlayer: presentation.retainsAVPlayer,"))
        let episodeArguments = source[episodeStart.upperBound...].prefix(while: { $0 != ")" })
        #expect(episodeArguments.contains("confirmedPlaybackMode: confirmedPlaybackMode"))
        #expect(episodeArguments.contains("stagedExpandedCandidate: stagedExpandedCandidate"))
    }

    @Test func decodedRecoveryGatesAlternatesAndPausesTheRealTransportOnFailure() throws {
        let source = try playerSource()
        let start = try #require(source.range(of: "case .failover:"))
        let end = try #require(source.range(of: "private func restartPlaybackAfterDecodedVideoStall(", range: start.upperBound..<source.endIndex))
        let body = source[start.lowerBound..<end.lowerBound]
        #expect(body.contains("engineOrder: failoverEngines(for: currentStream)"))
        #expect(body.contains("failDecodedVideoRecovery(for: kind)"))
        #expect(body.contains("case .avPlayer: avPlayer?.pause()"))
        #expect(body.contains("case .ksPlayer: playbackSession?.pause()"))
        #expect(!body.contains("Both playback engines"))
    }

    @Test func anAdmittedFileCanChangeDecoderOnlyOnceDuringTheSameOpening() throws {
        let stream = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/opaque")),
            quality: .hd1080p, codec: .h265, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Film.HEVC.mp4", sizeBytes: nil, debridService: "fixture")
        let route = PlayerPlaybackEngineRoute(streamID: stream.id, playbackMode: .apple, orderedEngines: [.avPlayer])
        let rejection = NativeItemFormatIssue.missingDecoder
        func recover(_ current: StreamInfo, failures: [Error] = [NativeItemFormatIssue.missingDecoder],
                     native: Bool = false, started: Bool = false, play: Bool = true) -> PlayerPlaybackEngineRoute? {
            route.compatibilityRecovery(after: failures, for: stream, current: current, scope: .standard,
                requiresNative: native, hasStarted: started, requestsPlayback: play)
        }
        let fallback = try #require(recover(stream))
        #expect(fallback.playbackMode == .apple && fallback.engineOrder(for: stream.id) == [.ksPlayer])
        #expect(!fallback.needsSavedNativeMode(.apple, for: stream.id))
        #expect(fallback.compatibilityRecovery(after: [rejection], for: stream, current: stream,
            scope: .standard, requiresNative: false, hasStarted: false, requestsPlayback: true) == nil)
        #expect(recover(stream, native: true) == nil)
        #expect(recover(stream, started: true) == nil)
        #expect(recover(stream, play: false) == nil)
        #expect(recover(stream, failures: [rejection, NativeStreamDeliveryIssue.interrupted]) == nil)
        #expect(recover(stream, failures: [PlayerEngineError.startupTimeout(.avPlayer)]) == nil)
        var changed = stream
        changed.requestHeaders = ["User-Agent": "Another request"]
        #expect(recover(changed) == nil)
        changed = stream
        changed.isTrustedDebridDirectURL = true
        #expect(recover(changed) == nil)
        let refused = fallback.expansionRefusals(for: stream)
        #expect(refused.contains(stream, in: .apple) && !refused.contains(stream, in: .ksPlayerDirect))
        let another = stream.withStreamURL(try #require(URL(string: "https://1.1.1.1/another")))
        #expect(!refused.contains(another, in: .apple))
        #expect(!fallback.isCompatibilityRecovery(for: another.id))
        let uncertain = try #require(recover(stream, failures: [NativeBridgePreparationIssue.unableToPrepare]))
        #expect(!uncertain.expansionRefusals(for: stream).contains(stream, in: .apple))
    }

    @Test func aRefusedInputIsNotAConversionFailure() throws {
        let stream = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/opaque")),
            quality: .hd1080p, codec: .h265, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Episode.mkv", sizeBytes: nil, debridService: "fixture")
        let errors: [Error] = [NativeMediaHTTPRangeReader.Failure.blockedDestination,
            NativeMediaHTTPRangeReader.Failure.redirected, NativeMediaFileReader.Failure.changedRepresentation,
            NativeMediaRemuxProducer.Failure.input(.input), NativeMediaInput.Failure.cancelled,
            NativeMediaVODSession.Failure.stopped, CancellationError()]
        for error in errors {
            let issue = NativeBridgePreparationIssue(error)
            #expect(issue == .sourceReadFailed)
            #expect(!PlayerEngineSelector().canTryCompatibility(.bridge(issue), stream: stream,
                scope: .standard, requiresNative: false))
        }
    }

    @Test func nativeFormatRecoveryRespectsFileScopeAndSpatialVideo() throws {
        var stream = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/opaque")),
            quality: .hd1080p, codec: .h265, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: "Series.S01E02.mkv", sizeBytes: nil, debridService: "fixture")
        let issue = NativePlaybackStartupIssue.itemFormat(.unsupportedFormat)
        let selector = PlayerEngineSelector()
        #expect(selector.canTryCompatibility(issue, stream: stream, scope: .standard, requiresNative: false))
        for scope in [PlaybackSessionScope.downloadsOnly, .serverHistory, .cloudTransfer] {
            #expect(!selector.canTryCompatibility(issue, stream: stream, scope: scope, requiresNative: false))
        }
        for name in ["Film.m3u8", "Film.mpd", "Film.MV-HEVC.mov", "Film.3D.SBS.mkv", "Film", "Film.mp4.html",
                     "Film.url", "Film.ts", "Film.m2ts", "Film.wmv", "Film.flv"] {
            stream.fileName = name
            #expect(!selector.canTryCompatibility(issue, stream: stream, scope: .standard, requiresNative: false))
        }
    }

    @Test func unrecognizedVideoUsesTheReleaseNameAndOnlyOneWindowedRetry() throws {
        let selector = PlayerEngineSelector()
        for suffix in ["3g2", "3GP", "mpeg", "MPG", "mts", "ogv", "mp4", "mov", "m4v", "mkv", "webm", "avi", "divx"] {
            var stream = StreamInfo(streamURL: try #require(URL(string: "https://1.1.1.1/opaque")),
                quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
                fileName: "Series.S02E06." + suffix, sizeBytes: nil, debridService: "fixture")
            if suffix == "avi" || suffix == "divx" {
                // The AVI bridge accepts XviD, not a release tagged H.264.
                #expect(selector.engineOrder(for: stream, playbackMode: .apple).isEmpty)
                stream.codec = .xvid
            }
            let order = selector.engineOrder(for: stream, playbackMode: .apple)
            try #require(order == [.avPlayer], "Unexpected native order for \(suffix)")
            let route = PlayerPlaybackEngineRoute(streamID: stream.id, playbackMode: .apple, orderedEngines: order)
            func recover(_ route: PlayerPlaybackEngineRoute, expanded: Bool) -> PlayerPlaybackEngineRoute? {
                route.compatibilityRecovery(after: [NativeItemFormatIssue.unrecognizedFormat], for: stream, current: stream,
                    scope: .standard, requiresNative: expanded, hasStarted: false, requestsPlayback: true)
            }
            #expect(recover(route, expanded: true) == nil)
            let retry = try #require(recover(route, expanded: false))
            #expect(retry.playbackMode == .apple && retry.engineOrder(for: stream.id) == [.ksPlayer])
            #expect(retry.expansionRefusals(for: stream).contains(stream, in: .apple))
            #expect(recover(retry, expanded: false) == nil)
        }
    }

    @Test func readerDrainAndViewingUseTheSameRecoveryRoute() throws {
        let source = try playerSource()
        let loop = try #require(source.range(of: "for kind in orderedEngines {"))
        let drain = try #require(source.range(of: "await nativeMediaTeardownTask?.value", range: loop.upperBound..<source.endIndex))
        let check = try #require(source.range(of: "playbackEngineRoute?.compatibilityRecovery(after: engineErrors"))
        let mount = try #require(source.range(of: "let prepared = try await ksPlayerEngine.prepare(", range: loop.upperBound..<source.endIndex))
        #expect(drain.lowerBound < check.lowerBound && check.lowerBound < mount.lowerBound)
        let opening = source[check.lowerBound..<mount.lowerBound]
        #expect(opening.contains("hasStarted: hasPlayedOnce, requestsPlayback: isPlaybackRequestedByUser"))
        #expect(opening.contains("playbackEngineRoute = recovered"))
        #expect(opening.contains("engine.currentTime = exactChapterTarget ?? resumeTarget ?? 0"))
        let start = try #require(source.range(of: "private var hasCurrentNativeRestartRefusal: Bool"))
        let end = try #require(source.range(of: "private func canConsumeNativeBitmapSubtitles", range: start.upperBound..<source.endIndex))
        #expect(source[start.upperBound..<end.lowerBound].contains("playbackEngineRoute?.isCompatibilityRecovery(for: currentStream.id)"))
        #expect(source.contains("playbackEngineRoute?.expansionRefusals(for: currentStream)"))
    }

    @Test func aMountedRefusalAlreadyConsumedTheNativeAttempt() {
        let route = PlayerPlaybackEngineRoute(streamID: "current", playbackMode: .apple, orderedEngines: [.avPlayer])
        #expect(route.openingAttempts(allowingCompatibility: true, mountedRefusal: nil) == [.avPlayer])
        #expect(route.openingAttempts(allowingCompatibility: true, mountedRefusal: nil, fallback: .allowKSPlayer) == [.avPlayer, .ksPlayer])
        #expect(route.openingAttempts(allowingCompatibility: false, mountedRefusal: nil) == [.avPlayer])
        #expect(route.engineOrder(for: "current") == [.avPlayer])
        let direct = PlayerPlaybackEngineRoute(streamID: "current", playbackMode: .ksPlayerDirect, orderedEngines: [.ksPlayer])
        #expect(direct.openingAttempts(allowingCompatibility: true, mountedRefusal: nil) == [.ksPlayer])
        for refusal in [NativeItemFormatIssue.missingDecoder, .unsupportedFormat, .unrecognizedFormat] {
            #expect(route.openingAttempts(allowingCompatibility: true, mountedRefusal: refusal).isEmpty)
            #expect(route.openingAttempts(allowingCompatibility: true, mountedRefusal: refusal, fallback: .allowKSPlayer) == [.ksPlayer])
            #expect(route.openingAttempts(allowingCompatibility: false, mountedRefusal: refusal, fallback: .allowKSPlayer).isEmpty)
            #expect(route.openingAttempts(allowingCompatibility: false, mountedRefusal: refusal).isEmpty)
            #expect(direct.openingAttempts(allowingCompatibility: true, mountedRefusal: refusal).isEmpty)
        }
    }

    @Test func lateDecoderRejectionBelongsOnlyToTheOpeningItemAndBookmark() throws {
        let source = try playerSource()
        let observer = try #require(source.range(of: "private func startAVPlayerStatusObservation("))
        let end = try #require(source.range(of: "private func refreshAVPlayerPlaybackObservation(", range: observer.upperBound..<source.endIndex))
        let body = source[observer.upperBound..<end.lowerBound]
        #expect(body.contains("!hasPlayedOnce, activePreparePlaybackID == nil"))
        #expect(body.contains("player.currentItem === openingItem, openingItem.status == .failed"))
        #expect(body.contains("currentPreparedCheckpointIdentity?.streamID == source.id"))
        #expect(body.contains("!hasUnsettledSeekForAutomaticNext"))
        #expect(body.contains("!PlayerViewStatePolicy.hasAdvancedPostStartProgress(currentTime: player.currentTime().seconds"))
        #expect(body.contains("AVPlayerEngine.startupFailure(for: item) as? NativeItemFormatIssue"))
        #expect(body.contains("compatibilityRecovery(after: [refusal], for: source, current: currentStream"))
        #expect(body.contains("let start = resolvedPreparationStartPosition"))
        #expect(body.contains("streamID: source.id, resumeTarget: start"))
        #expect(body.contains("checksEpisodeBookmark: preparedStartWasEpisodeBookmark"))
        #expect(body.contains("startsFromBeginning: preparedStartFromSelectedEpisode, mountedRefusal: refusal"))
        #expect(body.contains("sourceHandoff: pendingSourceSwitchHandoff"))
        #expect(source.contains("engineErrors.append(mountedRefusal)"))
        #expect(source.contains("orderedEngines = playbackEngineRoute?.openingAttempts("))
    }

    @Test func terminalSessionCleanupDropsItsRoute() throws {
        let source = try playerSource()
        #expect(source.contains("if clearSession {\n            activeEngine = nil\n            playbackEngineRoute = nil"))
    }

    private func playerSource() throws -> String {
        let root = TestSourceTree.url(#filePath).resolvingSymlinksInPath()
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        return try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
    }
}
