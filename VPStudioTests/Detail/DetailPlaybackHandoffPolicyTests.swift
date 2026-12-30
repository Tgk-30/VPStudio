import Foundation
import Testing
@testable import VPStudio

@Suite("DetailPlayerHandoffPolicy")
struct DetailPlayerHandoffPolicyTests {
    @Test
    func detailChecksNewOnlineChoicesAtBothFinalHandoffs() throws {
        let worktree = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let file = ProcessInfo.processInfo.environment["VPSTUDIO_DETAIL_HANDOFF_BASELINE_SOURCE"]
            .map { URL(fileURLWithPath: $0) }
            ?? worktree.appendingPathComponent("VPStudio/Views/Windows/Detail/DetailView.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let start = try #require(source.range(of: "func openPlayer("))
        let end = try #require(source.range(of: "func showActiveSessionToast(", range: start.upperBound..<source.endIndex))
        let handoff = source[start.upperBound..<end.lowerBound]
        #expect(handoff.contains("guard let selectedRelease else { return true }"))
        let marker = "guard await confirmSourceLimitsForLaunch() else {"
        let externalCheck = try #require(handoff.range(of: marker))
        let nativeCheck = try #require(handoff.range(of: marker, range: externalCheck.upperBound..<handoff.endIndex))
        let external = try #require(handoff.range(of: "openURL(url)"))
        let native = try #require(handoff.range(of: "appState.beginEmbeddedPlayerSession(request)"))
        let engine = try #require(handoff.range(of: "await appState.confirmEmbeddedPlayback"))
        #expect(externalCheck.upperBound < external.lowerBound)
        #expect(engine.upperBound < nativeCheck.lowerBound && nativeCheck.upperBound < native.lowerBound)
        #expect(handoff.contains("guard !rejectedPlayNext, !rejectedExternalSourceLimits"))
        #expect(handoff.contains("discoverFence.readForCommit"))
        #expect(handoff[externalCheck.upperBound..<external.lowerBound].contains("hasCurrentDiscoverSuccessor()"))
        #expect(handoff[nativeCheck.upperBound..<native.lowerBound].contains("hasCurrentDiscoverSuccessor()"))
    }

    @Test
    func activeSessionAlwaysShowsToast() {
        #expect(
            DetailPlayerHandoffPolicy.route(
                hasActivePlayerSession: true,
                didLaunchPreferredExternalPlayer: false
            ) == .showActiveSessionToast
        )

        #expect(
            DetailPlayerHandoffPolicy.route(
                hasActivePlayerSession: true,
                didLaunchPreferredExternalPlayer: true
            ) == .showActiveSessionToast
        )
    }

    @Test
    func externalLaunchWinsWhenNoActiveSession() {
        #expect(
            DetailPlayerHandoffPolicy.route(
                hasActivePlayerSession: false,
                didLaunchPreferredExternalPlayer: true
            ) == .launchedExternally
        )
    }

    @Test
    func fallsBackToInternalPlayerWhenNoSessionAndNoExternalLaunch() {
        #expect(
            DetailPlayerHandoffPolicy.route(
                hasActivePlayerSession: false,
                didLaunchPreferredExternalPlayer: false
            ) == .openInternalPlayerWindow
        )
    }
}

@Suite("Embedded playback admission stays in the browser on rejection")
@MainActor
struct EmbeddedPlaybackAdmissionTests {
    private let url = "https://93.184.216.34/delivery"
    private enum TestFailure: Error { case settings }

    @Test func opaqueDeliveryUsesTheResolvedContainerAndSavedMode() async {
        let avi = Fixtures.stream(url: url, fileName: "Movie.H264.avi")
        let mp4 = Fixtures.stream(url: url, fileName: "Movie.H264.mp4")
        let mkv = Fixtures.stream(url: url, codec: .h265, fileName: "Movie.HEVC.mkv")
        #expect(await EmbeddedPlaybackAdmission.confirm(stream: avi, ownsLaunch: { true }) { .apple } == .allowed, "VPStudio Player can open it")
        #expect(await EmbeddedPlaybackAdmission.confirm(stream: avi, ownsLaunch: { true }) { .ksPlayerDirect } == .allowed)
        #expect(await EmbeddedPlaybackAdmission.confirm(stream: mp4, ownsLaunch: { true }) { .apple } == .allowed)
        #expect(await EmbeddedPlaybackAdmission.confirm(stream: mkv, ownsLaunch: { true }) { .apple } == .allowed)
    }

    @Test func aFailedReadDoesNotGuessAnEngineOrDescribeAFileFailure() async {
        let mp4 = Fixtures.stream(url: url, fileName: "Movie.H264.mp4")
        let result = await EmbeddedPlaybackAdmission.confirm(stream: mp4, ownsLaunch: { true }) { throw TestFailure.settings }
        #expect(result == .settingsUnavailable)
        #expect(result.message?.contains("Playback settings") == true)
        #expect(result.message?.contains("VPStudio Player") == false)
    }

    @Test func aSupersededRequestCannotOpenAWindowOrReplaceItsError() async {
        let avi = Fixtures.stream(url: url, fileName: "Movie.H264.avi")
        var isCurrent = true
        let obsoleteRoute = await EmbeddedPlaybackAdmission.confirm(stream: avi, ownsLaunch: { isCurrent }) {
            isCurrent = false
            return .ksPlayerDirect
        }
        #expect(obsoleteRoute == .superseded)
        isCurrent = true
        let obsoleteFailure = await EmbeddedPlaybackAdmission.confirm(stream: avi, ownsLaunch: { isCurrent }) {
            isCurrent = false
            throw TestFailure.settings
        }
        #expect(obsoleteFailure == .superseded)
        #expect(obsoleteFailure.message == nil)
    }

    #if os(visionOS)
    @Test func applicationAdmissionUsesTheLastSavedChoiceWithoutChangingIt() async throws {
        let db = try DatabaseManager(inMemoryNamed: "embedded-playback-(UUID().uuidString)")
        try await db.migrate()
        let secrets = TestSecretStore()
        let settings = SettingsManager(database: db, secretStore: secrets)
        let app = AppState(database: db, secretStore: secrets, settingsManager: settings)
        let saved = Fixtures.stream(url: "file:///tmp/missing-\(UUID()).avi", fileName: "Fixture.avi")
        // With no saved choice, KSPlayer Direct is the default and plays AVI.
        #expect(await app.confirmEmbeddedPlayback(saved) == .allowed)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == nil)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        #expect(await app.confirmEmbeddedPlayback(saved) == .unsupported(.apple))
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.apple.rawValue)
        #expect(app.activePlayerSession == nil)
    }
    #endif
}
