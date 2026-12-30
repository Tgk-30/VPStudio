#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Playback engine settings from a failed video", .serialized)
@MainActor
struct PlayerFailureEngineSettingsTests {
    @Test func confirmedSettingsSaveKeepsTheSameTitleAndIsUsedByExplicitRetry() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("retry-settings.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let stream = Fixtures.stream(url: "https://93.184.216.34/media", codec: .xvid, fileName: "Episode.XviD.avi")
        let selector = PlayerEngineSelector()
        let preference = PlayerPlaybackModePreference()
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        await preference.reload(from: settings)
        #expect(preference.mode == .apple)
        #expect(preference.canRetryFailedPlayback)
        #expect(PlayerPlaybackEngineRetryBar(preference: preference, onRetry: {}).title == "Retry with Apple's player")
        #expect(!PlayerPlaybackEngineRetryBar(preference: preference, refusedMode: .apple, onRetry: {}).canRetry)
        // This retry starts from a file without an admitted bridge. Indexed
        // AVI can now qualify for AVPlayer; the route suite tests that preflight.
        #expect(selector.engineOrder(for: stream, playbackMode: .apple, nativeBridgeSupported: false).isEmpty)
        let checkpoint = PlayerSourceSwitchHandoff(destinationStreamID: stream.id,
            episodeID: "series-s2e4", position: 146.25, requestsPlayback: true)

        await preference.save(.ksPlayerDirect, in: settings)
        #expect(preference.mode == .ksPlayerDirect && preference.errorMessage == nil)
        #expect(preference.canRetryFailedPlayback)
        #expect(PlayerPlaybackEngineRetryBar(preference: preference, onRetry: {}).title == "Retry with VPStudio Player")
        #expect(PlayerPlaybackEngineRetryBar(preference: preference, refusedMode: .apple, onRetry: {}).canRetry)
        let reopened = SettingsManager(database: try DatabaseManager(path: path), secretStore: NoSecrets())
        let chosen = try await PlayerPlaybackEngineRoute.resolvePlaybackMode(retained: nil) {
            let saved = try await reopened.getString(key: SettingsKeys.playerPlaybackMode)
            return PlayerPlaybackMode.resolved(saved)
        }
        #expect(chosen == .ksPlayerDirect)
        #expect(selector.engineOrder(for: stream, playbackMode: chosen) == [.ksPlayer])
        #expect(checkpoint.matches(streamID: stream.id, episodeID: "series-s2e4"))
        #expect(PlayerSourceSwitchHandoff.continuationPosition(streamID: stream.id,
            episodeID: checkpoint.episodeID, ownedPosition: nil, preparedStartPosition: nil,
            pending: checkpoint, hasEnded: false) == 146.25)
        #expect(PlayerSourceSwitchHandoff.continuationPosition(streamID: stream.id,
            episodeID: "series-s2e5", ownedPosition: nil, preparedStartPosition: nil,
            pending: checkpoint, hasEnded: false) == nil)
    }

    @Test func aRejectedSaveKeepsTheConfirmedChoiceAndDisplaysAnError() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets(), mutationGate: gate, mutationGeneration: 0)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let preference = PlayerPlaybackModePreference()
        await preference.reload(from: settings)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()
        await preference.save(.ksPlayerDirect, in: settings)
        #expect(preference.mode == .apple && preference.errorMessage != nil && !preference.isSaving)
        #expect(!preference.canRetryFailedPlayback)
        let unknown = PlayerPlaybackModePreference()
        #expect(!unknown.canRetryFailedPlayback)
        #expect(PlayerPlaybackEngineRetryBar(preference: unknown, onRetry: {}).title == "Retry Video")
        let reader = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reader.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.apple.rawValue)
    }

    @Test func settingsStayInTheFailureSheetAndCannotAutoRestartTheVideo() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/" + path), encoding: .utf8)
        }
        let player = try source("Player/PlayerView.swift")
        let details = try source("Player/PlayerFailureDetailsView.swift")
        let settings = try source("Settings/Destinations/PlayerPlaybackEngineSettingsContent.swift")
        let general = try source("Settings/Destinations/PlayerSettingsView.swift")
        #expect(details.contains("PlayerPlaybackEngineInlineSettings(settings: playbackSettings, refusedRetryMode: refusedRetryMode,"))
        #expect(details.contains("player.failureDetails.engineSettings"))
        #expect(general.contains("PlayerPlaybackEngineSettingsContent(preference: playbackModePreference,"))
        #expect(settings.contains("PlayerPlaybackEngineSettingsContent(preference: preference, context: context,"))
        #expect(settings.contains("if context == .failedVideo, onRetryPlayback != nil"))
        #expect(!settings.contains("retryPlayback()") && !settings.contains("startPlaybackPreparation"))
        #expect(settings.contains(".disabled(!canRetry)"))
        #expect(settings.contains("permitsRetry(confirmedMode: preference.mode, refusedMode: refusedRetryMode)"))
        #expect(player.contains(".sheet(item: $playbackFailureDetails, onDismiss: finishFailureEngineRetry)"))
        let queue = try #require(player.range(of: "private func queueFailureEngineRetry("))
        let finish = try #require(player.range(of: "private func finishFailureEngineRetry()", range: queue.upperBound..<player.endIndex))
        #expect(!player[queue.lowerBound..<finish.lowerBound].contains("retryPlayback()"))
        let boundary = try #require(player.range(of: "private var resumeChoiceOverlay", range: finish.upperBound..<player.endIndex))
        let finishBody = player[finish.upperBound..<boundary.lowerBound]
        #expect(finishBody.contains("let confirmed = try? await readConfirmedSourceMode()\n                guard ownsRetry()"))
        #expect(finishBody.contains("pendingFailureEngineRetry?.details.id == retry.details.id"))
        #expect(finishBody.contains("retryPlayback(confirmedReplacementMode: confirmed)"))
        let direct = try #require(player.range(of: "private func retryPlayback(confirmedReplacementMode:"))
        let end = try #require(player.range(of: "private func toggleControlsVisibility()", range: direct.upperBound..<player.endIndex))
        #expect(player[direct.upperBound..<end.lowerBound].contains("permitsRetry(confirmedMode: confirmedReplacementMode,"))
        let rejected = try #require(player.range(of: "if orderedEngines.isEmpty {"))
        let routeEnd = try #require(player.range(of: "#else", range: rejected.upperBound..<player.endIndex))
        #expect(player[rejected.upperBound..<routeEnd.lowerBound].contains("NativePlaybackStartupIssue.unsupportedRoute(playbackMode)"))
        let reconcile = try #require(player.range(of: "private func reconcileSavedPlaybackMode() async"))
        let next = try #require(player.range(of: "private var currentSourceAdmitsAVPlayer", range: reconcile.upperBound..<player.endIndex))
        let body = String(player[reconcile.lowerBound..<next.lowerBound])
        let read = try #require(body.range(of: "let mode = try? await"))
        #expect(body[..<read.lowerBound].contains("guard playbackState != .failed else { return false }"))
        #expect(body[read.upperBound...].contains("!Task.isCancelled, playbackState != .failed"))
    }

    @Test func queuedRetryRequiresTheOriginalFailureEpisodePreparationAndData() throws {
        let context = PlayerFailureDetailsContext(state: .failed, sourceID: "same-file", title: "Can’t play",
            summary: "AVPlayer couldn’t open this source.", reason: nil)
        let session = UUID()
        let request = PlayerFailureEngineRetryRequest(details: try #require(PlayerFailureDetailsPolicy.request(for: context)),
            preparationSessionID: session, episodeID: "episode-4", mutationGeneration: 5)
        #expect(request.isCurrent(context: context, preparationSessionID: session, episodeID: "episode-4", mutationGeneration: 5))
        #expect(!request.isCurrent(context: context, preparationSessionID: UUID(), episodeID: "episode-4", mutationGeneration: 5))
        #expect(!request.isCurrent(context: context, preparationSessionID: session, episodeID: "episode-5", mutationGeneration: 5))
        #expect(!request.isCurrent(context: context, preparationSessionID: session, episodeID: "episode-4", mutationGeneration: 6))
        let healthy = PlayerFailureDetailsContext(state: .playing, sourceID: context.sourceID, title: context.title,
            summary: context.summary, reason: nil)
        #expect(!request.isCurrent(context: healthy, preparationSessionID: session, episodeID: "episode-4", mutationGeneration: 5))
    }

    @Test func capturesTheRealRecoveryControlsAtStandardAndAccessibilityTextSizes() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_FAILURE_ENGINE_CAPTURE_ROOT"] else { return }
        let folder = URL(fileURLWithPath: path, isDirectory: true)
        for (name, size, width) in [("Standard", DynamicTypeSize.large, 520.0), ("Largest", .accessibility5, 380.0)] {
            let preference = PlayerPlaybackModePreference(initialMode: .ksPlayerDirect)
            try capture(PlayerPlaybackEngineSettingsContent(preference: preference, context: .failedVideo,
                onReload: {}, onSelect: { _ in }), at: size, width: width, to: folder.appendingPathComponent("Engine-\(name).png"))
            try capture(PlayerPlaybackEngineRetryBar(preference: preference, onRetry: {}), at: size, width: width,
                to: folder.appendingPathComponent("Engine-Retry-\(name).png"))
            try capture(PlayerPlaybackEngineRetryBar(preference: PlayerPlaybackModePreference(initialMode: .apple),
                refusedMode: .apple, onRetry: { Issue.record("Rendering cannot retry") }), at: size, width: width,
                to: folder.appendingPathComponent("Engine-Refused-\(name).png"))
            try capture(PlayerPlaybackEngineSettingsContent(preference: PlayerPlaybackModePreference(initialMode: .apple),
                context: .viewing, activeEngine: .ksPlayer, onReload: {}, onSelect: { _ in }), at: size, width: width,
                to: folder.appendingPathComponent("Engine-Viewing-\(name).png"))
            try capture(PlayerPlaybackEngineSettingsContent(preference: PlayerPlaybackModePreference(initialMode: .apple),
                context: .sources, onReload: {}, onSelect: { _ in }), at: size, width: width,
                to: folder.appendingPathComponent("SourcesEngine-\(name).png"))
            try capture(PlayerPlaybackEngineSettingsContent(preference: PlayerPlaybackModePreference(initialMode: .ksPlayerDirect),
                context: .sources, onReload: {}, onSelect: { _ in }), at: size, width: width, scheme: .light,
                to: folder.appendingPathComponent("SourcesEngine-Light-\(name).png"))
            try capture(PlayerStartupStateOverlayView(playbackState: .failed,
                title: "Can’t play this source", message: "AVPlayer couldn’t open this file.", hasPlayedOnce: false,
                hasNextStream: false, onRetry: {}, onTryNextStream: {}, onClose: {}, onShowDetails: {},
                detailsIncludePlaybackSettings: true), at: size, width: width,
                to: folder.appendingPathComponent("Failure-\(name).png"))
        }
    }

    private func capture<V: View>(_ view: V, at size: DynamicTypeSize, width: Double,
                                  scheme: ColorScheme = .dark, to output: URL) throws {
        let renderer = ImageRenderer(content: view
            .padding(20)
            .frame(width: width)
            .background(scheme == .dark ? Color(red: 0.06, green: 0.07, blue: 0.09) : Color.white)
            .environment(\.colorScheme, scheme)
            .environment(\.dynamicTypeSize, size))
        try #require(renderer.uiImage?.pngData()).write(to: output)
    }

    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Engine choice must not write secrets") }
        func deleteSecret(for key: String) async throws { Issue.record("Engine choice must not delete secrets") }
        func deleteAllSecrets() async throws { Issue.record("Engine choice must not delete secrets") }
    }
}
#endif
