import Foundation
import SwiftUI
import Testing
#if os(visionOS) && targetEnvironment(simulator)
import AVFoundation
import CoreVideo
#endif
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("YAWF profile-scoped viewing history")
struct YAWFViewingHistoryTests {
    private static let harbor = MediaPreview(id: "series-tmdb-42", type: .series,
        title: "Harbor House", year: 2025, tmdbId: 42)

    @Test func resumeChoicesRejectAnExplicitNeighborButKeepAReleaseCoveringTheEpisode() async throws {
        let server = HistoryServer(mutation: "resumeSourceEpisodeDecoys")
        let (client, database) = try await server.client()
        let history = try await client.viewingHistory()
        let entry = try #require(history.entries.first)
        let plan = try await client.historyResumeSources(entry: entry, authority: history.authority)
        #expect(plan.choices.count == 2)
        #expect(Set(plan.choices.map(\.title)) == Set(["Harbor House S02E03 1080p AVC", "Harbor House S02E02-E03 1080p AVC"]))
        #expect(plan.entry.position == entry.position)
        #expect(!server.paths.contains("resolve-ready"))
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    @Test func anUnacceptedResumeGrantCannotBeRenewed() async throws {
        let server = HistoryServer(mutation: "postGrantLegacyPosition")
        let (client, _) = try await server.client()
        let history = try await client.viewingHistory()
        let row = try #require(history.entries.first)
        let plan = try await client.historyResumeSources(entry: row, authority: history.authority)
        let choice = try #require(plan.choices.first)
        await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
            try await client.resolveHistoryResume(choice, selection: plan)
        }
        let savedContext = try #require(StreamRecoveryContext(infoHash: choice.infoHash, preferredService: .torBox,
            seasonNumber: 2, episodeNumber: 3, mediaID: row.id.media, mediaType: .series,
            resolutionAuthority: .yawfStream, reuseExistingTransferOnly: true))
        let abandoned = try #require(URL(string: "https://history.example.test/private/api/external-stream/fixture/" +
            String(repeating: "g", count: 40)))
        let before = server.requests.count
        var rejected = false
        do { _ = try await client.renewReadyPlaybackLink(from: abandoned, context: savedContext) }
        catch { rejected = (error as? YAWFCatalogError) == .connectionChanged }
        #expect(rejected)
        #expect(server.requests.count == before)
    }

    @Test(arguments: ["renewLegacy", "renewReady", "renewChangedViewer", "renewChangedLength",
                      "renewChangedCut", "renewChangedProvider", "renewSameURL", "renewEvicted"])
    @MainActor func historyLinkRenewalKeepsTheAcceptedEpisodeAndViewer(_ scenario: String) async throws {
        let server = HistoryServer(mutation: scenario)
        let (client, database) = try await server.client()
        let history = try await client.viewingHistory()
        let selection = try await client.historyResumeSources(entry: #require(history.entries.first), authority: history.authority)
        let request = try await client.resolveHistoryResume(#require(selection.choices.first), selection: selection)
        let stale = request.stream
        let episode = "42-s2e3"
        let link = try #require(request.renewableHistoryLink(for: stale, episodeID: episode))
        #expect(request.renewableHistoryLink(for: stale, episodeID: "42-s2e4") == nil)
        #expect(request.renewableHistoryLink(for: stale.withRequestHeaders(["Accept": "video/*"]), episodeID: episode) == nil)
        let archive = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(PlayerSessionRequest.self, from: archive).historyPlaybackLink == nil)
        let plan = try #require(PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0))
        guard case .renewReadyLink(let plannedContext) = plan else { Issue.record("Expected a ready link"); return }
        #expect(PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 1) == nil)

        let before = server.requests.count
        var wrongEpisode = plannedContext
        wrongEpisode.episodeNumber = 4
        let rejectedContext = wrongEpisode
        await #expect(throws: YAWFHistoryResumeError.sourceUnavailable) {
            try await client.renewHistoryPlaybackLink(link, from: stale, context: rejectedContext)
        }
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await client.renewReadyPlaybackLink(from: stale.streamURL, context: plannedContext)
        }
        #expect(server.requests.count == before)
        let outcome = await PlayerStreamLinkRecovery.resolveWithinDeadline(plan, replacing: stale, budget: .seconds(4)) {
            try await client.renewHistoryPlaybackLink(link, from: stale, context: $0)
        }
        let calls = server.requests.dropFirst(before)
        #expect(calls.compactMap { $0.url?.lastPathComponent } == (scenario == "renewEvicted"
            ? ["session", "resolve-ready"] : ["session", "resolve-ready", "session"]))
        let initial = try #require(server.requests.first { $0.httpMethod == "POST" })
        let renewedPOST = try #require(calls.first { $0.httpMethod == "POST" })
        #expect(initial.url == renewedPOST.url)
        let payloads = server.readyGrantBodies
        try #require(payloads.count == 2)
        struct ReadyBody: Decodable, Equatable {
            let infoHash: String
            let preferredService: String
            let mediaId: String
            let mediaType: String
            let season: Int
            let episode: Int
        }
        let firstBody = try JSONDecoder().decode(ReadyBody.self, from: payloads[0])
        let renewedBody = try JSONDecoder().decode(ReadyBody.self, from: payloads[1])
        #expect(firstBody == renewedBody)
        #expect(renewedBody.episode == 3 && renewedBody.season == 2 && renewedBody.mediaId == "series-tmdb-42")
        #expect(renewedPOST.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture")
        #expect(renewedPOST.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
        #expect(renewedPOST.value(forHTTPHeaderField: "Authorization") == nil)

        if scenario == "renewLegacy" || scenario == "renewReady" {
            guard case .refreshed(let stream) = outcome else { Issue.record("Expected ready URL replacement"); return }
            let app = AppState(database: database, secretStore: TestSecretStore())
            app.activePlayerSession = request
            let revision = app.playerSessionContentRevision
            #expect(!app.retainRenewedYAWFHistoryStream(stream, replacing: stale, sessionID: UUID(), episodeID: episode))
            #expect(!app.retainRenewedYAWFHistoryStream(stream, replacing: stale, sessionID: request.id, episodeID: "42-s2e4"))
            #expect(app.retainRenewedYAWFHistoryStream(stream, replacing: stale, sessionID: request.id, episodeID: episode))
            let live = try #require(app.activePlayerSession)
            #expect(live.id == request.id && app.playerSessionContentRevision == revision)
            #expect(live.playbackScope == .serverHistory && !live.playbackScope.allowsOnlineFeatures)
            #expect(live.availableStreams.isEmpty && live.historyPlaybackLink == nil)
            #expect(live.serverResume(for: stream, episodeID: episode) == 1044)
            #expect(live.serverResume(for: stale, episodeID: episode) == nil)
            #expect(live.serverProgressCheckpoint == request.serverProgressCheckpoint)
            app.activePlayerSession = request
            app.beginClosingPlayerSession(request.id)
            #expect(!app.retainRenewedYAWFHistoryStream(stream, replacing: stale, sessionID: request.id, episodeID: episode))
            if scenario == "renewReady" {
                let checkpoint = try #require(live.serverProgressCheckpoint)
                let startingAt = try #require(live.serverResume(for: stream, episodeID: episode))
                let sample = try #require(YAWFHistoryProgressSample(position: 1068.25, duration: 3600, startingAt: startingAt))
                #expect(try await client.saveHistoryProgress(sample, checkpoint: checkpoint) == .saved)
            } else {
                #expect(live.serverProgressCheckpoint == nil)
            }
        } else {
            #expect(outcome == .failed)
        }
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    @Test func restartKeepsBookmarkAuthorityAfterOneReadyLinkRenewal() async throws {
        let server = HistoryServer(mutation: "renewReady")
        let (client, _) = try await server.client()
        let history = try await client.viewingHistory()
        let row = try #require(history.entries.first)
        let selection = try await client.historyResumeSources(entry: row, authority: history.authority)
        let restart = try await client.resolveHistoryResume(#require(selection.choices.first), selection: selection, start: .startOver)
        let stale = restart.stream
        let episode = try #require(restart.episodeId)
        let link = try #require(restart.renewableHistoryLink(for: stale, episodeID: episode))
        let receipt = try #require(restart.serverProgressCheckpoint)
        #expect(restart.serverProgressStart(for: stale, episodeID: episode) == 0)
        guard case .renewReadyLink(let context)? = PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0) else {
            Issue.record("Expected one available same-file renewal"); return
        }
        let stream = try await client.renewHistoryPlaybackLink(link, from: stale, context: context)
        let renewed = try #require(restart.adoptingRenewedHistoryStream(stream, replacing: stale, episodeID: episode))
        #expect(renewed.id == restart.id && renewed.serverProgressCheckpoint == receipt)
        #expect(renewed.serverResume(for: stream, episodeID: episode) == nil)
        #expect(renewed.renewableHistoryLink(for: stream, episodeID: episode) == nil)
        let start = try #require(renewed.serverProgressStart(for: stream, episodeID: episode))
        #expect(start == 0)
        #expect(YAWFHistoryProgressSample(position: 0, duration: 3600, startingAt: start) == nil)
        #expect(YAWFHistoryProgressSample(position: 37, duration: 3600, startingAt: start)?.position == 37)
        #expect(renewed.serverProgressStart(for: stale, episodeID: episode) == nil)
        #expect(renewed.serverProgressStart(for: stream, episodeID: "42-s2e4") == nil)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: JSONEncoder().encode(renewed))
        #expect(restored.serverProgressStart(for: stream, episodeID: episode) == nil)
    }

    @Test(arguments: [false, true])
    @MainActor func scopedRenewalCannotSurviveAGuestModeCycle(duringGrant: Bool) async throws {
        let hold = ExactHistoryHold()
        let server = HistoryServer(mutation: "renewLegacy", onRenewalGrant: {
            if duringGrant { hold.waitForRelease() }
        })
        let (client, database) = try await server.client()
        let access = try await client.catalogAccess()
        let selection = try #require(try await client.exactSearchResume(searchTarget(), catalogAccess: access))
        let ready = try await client.historyResumeSources(scoped: selection)
        let request = try await client.resolveHistoryResume(#require(ready.choices.first), selection: ready)
        let stale = request.stream
        let link = try #require(request.renewableHistoryLink(for: stale, episodeID: request.episodeId))
        guard case .renewReadyLink(let context)? = PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0)
        else { Issue.record("Expected a ready link"); return }
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        func cyclePrivacy() async throws {
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        }
        if !duringGrant { try await cyclePrivacy() }
        let before = server.requests.count
        let renewal = Task { try await client.renewHistoryPlaybackLink(link, from: stale, context: context) }
        defer { hold.release.signal(); renewal.cancel() }
        if duringGrant {
            let deadline = ContinuousClock.now + .seconds(3)
            while !hold.hasStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
            try #require(hold.hasStarted)
            try await cyclePrivacy()
            hold.release.signal()
        }
        await #expect(throws: CancellationError.self) { try await renewal.value }
        #expect(Array(server.paths.dropFirst(before)) == (duringGrant ? ["session", "resolve-ready", "session"] : []))
    }

    #if os(visionOS) && targetEnvironment(simulator)
    @Test(.enabled(if: ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_NATIVE_FIXTURE_BASE"] != nil),
          arguments: [false, true])
    @MainActor func refreshedServerResumeDecodesTheExactAudioFreeNetworkFrame(linkExpired: Bool) async throws {
        let environment = ProcessInfo.processInfo.environment
        let base = try #require(environment["VPSTUDIO_YAWF_NATIVE_FIXTURE_BASE"])
        let outputPath = try #require(environment["VPSTUDIO_YAWF_NATIVE_FIXTURE_OUTPUT"])
        let parts = try #require(URLComponents(string: base))
        try #require(parts.scheme == "http" && parts.host == "127.0.0.1" && parts.port != nil
            && parts.path == "/private" && parts.user == nil && parts.query == nil && parts.fragment == nil)
        let server = HistoryServer(mutation: linkExpired ? "renewNative" : "postGrantLegacyPosition", localVideoBase: base)
        let (client, database) = try await server.client()
        let old = try await client.viewingHistory()
        let oldPlan = try await client.historyResumeSources(entry: #require(old.entries.first), authority: old.authority)
        let request: PlayerSessionRequest
        if linkExpired {
            let initial = try await client.resolveHistoryResume(#require(oldPlan.choices.first), selection: oldPlan)
            let stale = initial.stream
            let expired = try await AVPlayerEngine().prepare(stream: stale)
            let expiredPlayer = try #require(expired.avPlayer)
            defer { expiredPlayer.replaceCurrentItem(with: nil) }
            do {
                try await AVPlayerEngine.waitUntilItemReady(player: expiredPlayer, timeout: 4)
                Issue.record("An expired capability prepared successfully")
                return
            } catch {
                let confirmed = await PlayerStartupFailurePolicy.confirmAmbiguousHistoryLinkRefusal(after: error, stream: stale)
                try #require(PlayerStartupFailurePolicy.mayRenewHistoryPlaybackLink(after: error) || confirmed,
                             "Actual AVPlayer refusal: \(PlayerStartupFailurePolicy.normalizedDescription(for: error))")
            }
            let link = try #require(initial.renewableHistoryLink(for: stale, episodeID: initial.episodeId))
            let plan = try #require(PlayerStreamLinkRecovery.readyLinkPlan(for: stale, priorAttempts: 0))
            let outcome = await PlayerStreamLinkRecovery.resolveWithinDeadline(plan, replacing: stale, budget: .seconds(4)) {
                try await client.renewHistoryPlaybackLink(link, from: stale, context: $0)
            }
            guard case .refreshed(let replacement) = outcome else { Issue.record("The ready link was not renewed"); return }
            let ambiguousError = PlayerEngineError.initializationFailed(.avPlayer, "resource unavailable")
            let replacementRefused = await PlayerStartupFailurePolicy.confirmAmbiguousHistoryLinkRefusal(
                after: ambiguousError, stream: replacement)
            #expect(!replacementRefused)
            request = try #require(initial.adoptingRenewedHistoryStream(replacement, replacing: stale, episodeID: initial.episodeId))
        } else {
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveHistoryResume(#require(oldPlan.choices.first), selection: oldPlan)
            }
            let current = try await client.viewingHistory()
            let newPlan = try await client.historyResumeSources(entry: #require(current.entries.first), authority: current.authority)
            request = try await client.resolveHistoryResume(#require(newPlan.choices.first), selection: newPlan)
        }
        try #require(request.stream.streamURL.path.contains("/updated-position/"))
        try #require(request.playbackScope.admits(request.stream))
        #expect(PlayerEngineSelector().engineOrder(for: request.stream, playbackMode: .apple) == [.avPlayer])
        let clock = try #require(request.serverResume(for: request.stream, episodeID: request.episodeId))
        let expectedClock: TimeInterval = linkExpired ? 1044 : 1048
        try #require(clock == expectedClock && request.episodeId == "42-s2e3")
        let session = try await AVPlayerEngine().prepare(stream: request.stream)
        let player = try #require(session.avPlayer)
        let item = try #require(player.currentItem)
        defer { player.replaceCurrentItem(with: nil) }
        let source = try #require(item.asset as? AVURLAsset)
        #expect(source.url == request.stream.streamURL && session.engineKind == .avPlayer)
        try #require(try await item.asset.loadTracks(withMediaType: .audio).isEmpty)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        defer { item.remove(output) }
        let deadline = ContinuousClock.now + .seconds(8)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 4)
        try AVPlayerEngine.validateInitialPosition(clock, for: item)
        try #require(await AVPlayerSeekRequest(player: player, to: clock).wait(until: deadline) == .completed)
        var shown = CMTime.invalid
        var frame: CVPixelBuffer?
        while frame == nil, ContinuousClock.now < deadline {
            frame = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &shown)
            if frame == nil { try await Task.sleep(for: .milliseconds(20)) }
        }
        let pixels = try #require(frame)
        #expect(abs(player.currentTime().seconds - expectedClock) < 0.001 && abs(shown.seconds - expectedClock) < 0.001)
        #expect(player.rate == 0 && player.currentItem === item)
        try #require(CVPixelBufferGetWidth(pixels) == 96 && CVPixelBufferGetHeight(pixels) == 64)
        CVPixelBufferLockBaseAddress(pixels, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(pixels, .readOnly) }
        let baseAddress = try #require(CVPixelBufferGetBaseAddressOfPlane(pixels, 0))
        var luma = Data()
        let stride = CVPixelBufferGetBytesPerRowOfPlane(pixels, 0)
        for row in 0..<64 { luma.append(Data(bytes: baseAddress.advanced(by: row * stride), count: 96)) }
        let evidence = URL(fileURLWithPath: outputPath)
        let clockSuffix = String(Int(expectedClock))
        try luma.write(to: evidence.appendingPathComponent("server-resume-\(clockSuffix).y"))
        let receipt: [String: Any] = ["position": clock, "videoPTS": shown.seconds, "rate": player.rate,
                                      "episodeId": request.episodeId ?? "", "hasAudio": false]
        let receiptName = linkExpired ? "native-renewed-server-resume.json" : "native-server-resume.json"
        try JSONSerialization.data(withJSONObject: receipt).write(to: evidence.appendingPathComponent(receiptName))
        #expect(try await database.fetchWatchHistory().isEmpty)
    }
    #endif

    @Test(arguments: ["postGrantLegacyPosition", "postGrantRevision", "postGrantConditionalVanished"])
    func aReadyGrantDoesNotLaunchAfterTheOtherDeviceMovesTheCheckpoint(_ change: String) async throws {
        let server = HistoryServer(mutation: change)
        let (client, database) = try await server.client()
        let history = try await client.viewingHistory()
        let row = try #require(history.entries.first)
        let plan = try await client.historyResumeSources(entry: row, authority: history.authority)
        let choice = try #require(plan.choices.first)
        #expect(plan.canSaveProgress == (change != "postGrantLegacyPosition"))
        await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
            try await client.resolveHistoryResume(choice, selection: plan)
        }
        #expect(server.requests.filter { $0.httpMethod != "GET" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
        let grant = try #require(server.paths.firstIndex(of: "resolve-ready"))
        #expect(Array(server.paths.dropFirst(grant + 1)) ==
            (change == "postGrantLegacyPosition" ? ["series-tmdb-42"] : ["conditional-progress"]))
        if change == "postGrantLegacyPosition" {
            // An explicit refresh and selection can use the newer point.
            // The rejected grant was neither played nor replayed.
            let refreshed = try await client.viewingHistory()
            let newer = try #require(refreshed.entries.first)
            #expect(newer.position == 1048)
            let refreshedPlan = try await client.historyResumeSources(entry: newer, authority: refreshed.authority)
            let accepted = try await client.resolveHistoryResume(#require(refreshedPlan.choices.first), selection: refreshedPlan)
            #expect(accepted.serverResume(for: accepted.stream, episodeID: "42-s2e3") == 1048)
            #expect(server.requests.filter { $0.httpMethod != "GET" }.map { $0.url?.lastPathComponent } ==
                ["resolve-ready", "resolve-ready"])
        }
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    @Test @MainActor func changedPositionOffersOnlyTheRefreshActionAtBothTextSizes() throws {
        #if canImport(UIKit)
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] else { return }
        for (name, width, size) in [("standard", 620.0, DynamicTypeSize.large),
                                    ("largest", 430.0, DynamicTypeSize.accessibility5)] {
            for changed in [false, true] {
                let content = VStack(alignment: .leading, spacing: 12) {
                    let error: YAWFHistoryResumeError = changed ? .checkpointChanged : .sourceUnavailable
                    Label(error.localizedDescription, systemImage: "exclamationmark.circle")
                        .font(VPFont.body).fixedSize(horizontal: false, vertical: true)
                    YAWFResumeRecoveryActions(requiresSavedPositionRefresh: changed, isScopedResume: true,
                        onCheckAgain: {}, onRefresh: {})
                }
                .padding(12).frame(width: width, alignment: .leading)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
                let picture = try #require(ImageRenderer(content: content).uiImage)
                #expect(picture.cgImage?.width == Int(width))
                let bytes = try #require(picture.pngData())
                let file = "grant-recovery-\(changed ? "changed" : "evicted")-\(name).png"
                try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
            }
        }
        #endif
    }

    @MainActor @Test func featuredUsesTheCurrentServerEpisodeInsteadOfTheDeviceEpisode() async throws {
        let server = HistoryServer(mutation: "homeProgress")
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let saved = try #require(history.selections.first)
        var device = Self.harbor
        device.episodeId = "42-s9e3"
        device.seasonNumber = 9
        device.episodeNumber = 3
        let local = WatchHistory(id: "only-on-device", mediaId: device.id, episodeId: device.episodeId,
            title: device.title, progress: 600, duration: 3600, watchedAt: .now, isCompleted: false)
        let rows: [DiscoverContinueWatchingRow] = [(local, device)]
        let action = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: rows, server: .ready(history))
        #expect(action.serverAction == .resume(saved))
        #expect(action.progress == 1044.0 / 3600)
        let deviceAction = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: rows, server: nil)
        #expect(deviceAction.context?.contains("S9 · E3") == true)
        #expect(deviceAction.serverAction == nil)
        for state in [DiscoverFeaturedServerHistory.checking, .failed, .hidden] {
            let held = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: rows, server: state)
            #expect(held.context?.contains("S9") != true && held != action)
            #expect(held.continuationIdentity == nil)
        }
        try renderFeatured(action, name: "resume")
        #expect(action.title == "Resume")
        #expect(saved.entry.id.episode == "42-s2e3")
        #expect(action.context?.contains("S2 · E3") == true)
        #expect(action.context?.contains("43m left") == true)
        #expect(action.context?.contains("S9") != true)
        #expect(server.paths == ["bootstrap", "session", "history", "session"])
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @MainActor @Test func featuredRechecksTheRawCheckpointAndViewerEvenWhenTheVisibleTextMatches() async throws {
        let server = HistoryServer(mutation: "homeAliasRefresh")
        let (client, database) = try await server.client()
        let access = try await client.catalogAccess()
        func read(_ audience: YAWFDiscoveryAudience = .full) async throws -> YAWFHomeContinueWatching {
            try #require(try await client.homeContinueWatching(catalogAccess: access, audience: audience))
        }
        let first = try await read()
        let second = try await read()
        let original = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: .ready(first))
        let updated = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: .ready(second))
        #expect(original.context == updated.context)
        #expect(original != updated)
        guard case .resume(let selected) = updated.serverAction else {
            Issue.record("The newer desktop checkpoint was not selected"); return
        }
        #expect(selected.entry.id.media == "tmdb-42" && selected.entry.id.episode == "42-s2e3")
        #expect(selected.entry.position == 1048)
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await client.homeContinueWatching(catalogAccess: access, audience: .full) == nil)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let renewed = try await read()
        let current = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: .ready(renewed))
        #expect(updated != current && updated.context == current.context)
        let restricted = try await read(.moviesOnly)
        #expect(restricted.featuredPosition(for: Self.harbor) == nil)
        let movie = MediaPreview(id: "movie-tmdb-42", type: .movie, title: Self.harbor.title, tmdbId: 42)
        let film = DiscoverFeaturedContinuationPolicy.presentation(for: movie, in: [], server: .ready(restricted))
        #expect(film.context == "1h 15m left")
        guard case .resume(let sameNumber) = film.serverAction else { Issue.record("Missing movie"); return }
        #expect(sameNumber.entry.id.episode == nil && sameNumber.entry.type == .movie)
        var wrongTitle = Self.harbor
        wrongTitle.tmdbId = 43
        #expect(second.featuredPosition(for: wrongTitle) == nil)
        wrongTitle.id = "series-tmdb-43"
        #expect(second.featuredPosition(for: wrongTitle) == nil)
        #expect(second.featuredPosition(for: selected.entry.homePreview) == nil)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @MainActor @Test(arguments: ["homeReset", "homeConflict", "featuredTie", "featuredNeighbor"])
    func featuredNeverReplaysAnOlderEpisodeWhenTheLatestIsNotResumable(_ mode: String) async throws {
        let server = HistoryServer(mutation: mode)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let action = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: .ready(history))
        #expect(action.serverAction == .episodes)
        #expect(action.progress == nil)
        #expect(DiscoverNavigationPolicy.episodeGuideRoute(for: Self.harbor)?.initialAction == .browseEpisodes)
        #expect(server.paths == ["bootstrap", "session", "history", "session"])
    }

    @MainActor @Test func featuredKeepsTheLastPlayedSeasonEvenBeyondTheEightCardShelf() async throws {
        let server = HistoryServer(mutation: "featuredBeyondShelf")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        #expect(history.cards.count == 8 && history.cards.allSatisfy { $0.preview.type == .movie })
        let action = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: .ready(history))
        guard case .resume(let selection) = action.serverAction else { Issue.record("Missing position"); return }
        #expect(selection.entry.id.episode == "42-s3e7")
        #expect(action.context == "S3 · E7  ·  Stopped at 17:24")
        #expect(action.progress == nil)
        let guide = YAWFHomeEpisodeGuide.featured(selection)
        let preview = guide.destination(in: history, next: nil, nextIsOnHold: false, featured: Self.harbor)
        #expect(preview?.episodeId == "42-s3e7")
        #expect(YAWFHomeEpisodeGuide.saved(selection).destination(in: history, next: nil, nextIsOnHold: false) == nil)
        #expect(server.paths == ["bootstrap", "session", "history", "session"])
    }

    @MainActor @Test(arguments: ["nextHomeFuture", "featuredOtherSeries"])
    func featuredEpisodesOpensTheLastWatchedSeasonWithoutLookingUpEveryGuide(_ mode: String) async throws {
        let server = HistoryServer(mutation: mode)
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let candidate = try #require(history.nextCandidate)
        if mode == "nextHomeFuture" {
            let successor = try await client.homeNextEpisode(after: candidate, today: guideToday())
            #expect(successor == nil)
        } else {
            #expect(candidate.target.tmdbID == 43)
        }
        let requests = server.paths
        let action = DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: .ready(history))
        guard case .lastWatched(let selection) = action.serverAction else {
            Issue.record("Lost the finished episode"); return
        }
        #expect(history.featuredPosition(for: Self.harbor) == .finished(selection))
        #expect(action.title == "Episodes" && action.context == "Watched S2 · E3" && action.progress == nil)
        let guide = YAWFHomeEpisodeGuide.featured(selection)
        let preview = try #require(guide.destination(in: history, next: nil, nextIsOnHold: false, featured: Self.harbor))
        let route = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: preview))
        #expect(route.initialAction == .browseEpisodes && route.playbackRequest == nil)
        #expect(route.preview.episodeId == "42-s2e3" && route.preview.seasonNumber == 2 && route.preview.episodeNumber == 3)
        var other = Self.harbor
        other.tmdbId = 43
        #expect(guide.destination(in: history, next: nil, nextIsOnHold: false, featured: other) == nil)
        other.id = "series-tmdb-43"
        #expect(guide.destination(in: history, next: nil, nextIsOnHold: false, featured: other) == nil)
        let pending = guide.destination(in: history, next: nil, nextIsOnHold: true, featured: Self.harbor)
        #expect((pending == nil) == (mode == "nextHomeFuture"))
        #expect(server.paths == requests)
        #expect(try await guide.canOpen(using: access))
        #expect(server.paths == requests + ["session"])
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await guide.canOpen(using: access) == false)
        #expect(try await db.fetchWatchHistory().isEmpty)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        if mode == "nextHomeFuture" { try renderFeatured(action, name: "last-watched") }
    }

    @MainActor @Test(arguments: ["nextHomeBoundary", "nextHomeParallelResume", "nextHomeStaleTap"])
    func homeEpisodeShortcutsSeparateNextFromResumeAndRecheckUnstartedProgress(_ mode: String) async throws {
        let server = HistoryServer(mutation: mode)
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let candidate = try #require(history.nextCandidate)
        let next = try #require(try await client.homeNextEpisode(after: candidate, today: guideToday()))
        let cards = history.presentedCards(with: next)
        let guides = YAWFHomeEpisodeGuide.shortcuts(for: cards, successor: next)
        let guide = try #require(guides[next.preview.continueWatchingRowID])
        #expect(guide == .next(next))
        #expect(guide.destination(in: history, next: next, nextIsOnHold: true) == nil)
        #expect(guide.destination(in: history, next: nil, nextIsOnHold: false) == nil)
        let finished = YAWFHomeEpisodeGuide.featured(candidate.completion)
        #expect(finished.destination(in: history, next: next, nextIsOnHold: false, featured: Self.harbor) == nil)
        let preview = try #require(guide.destination(in: history, next: next, nextIsOnHold: false))
        let route = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: preview))
        #expect(route.initialAction == .browseEpisodes && route.playbackRequest == nil)
        #expect(route.preview.episodeId == (mode == "nextHomeBoundary" ? "42-s3e1" : "42-s2e4"))
        #expect(DiscoverNavigationPolicy.serverNextEpisodeRoute(for: next).initialAction == .chooseSources)
        if mode == "nextHomeParallelResume" {
            #expect(!cards.contains { $0.preview.id == next.preview.id })
            #expect(guides.count == 1)
        } else {
            #expect(cards.isEmpty && guides.count == 1)
        }
        let allowed = try await guide.canOpen(using: access)
        #expect(allowed == (mode != "nextHomeStaleTap"))
        #expect(try await db.fetchWatchHistory().isEmpty)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(!server.paths.contains("resolve-ready"))
        if mode == "nextHomeBoundary" { try renderNextGuide(preview) }
    }

    @MainActor @Test(arguments: ["nextHomeBecameKid", "nextHomeMaturityLimit", "nextHomeUnknownRules"])
    func homeNextGuideRechecksCatalogRulesEvenWhenTheProfileIDStaysTheSame(_ mode: String) async throws {
        let server = HistoryServer(mutation: mode)
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let candidate = try #require(history.nextCandidate)
        let next = try #require(try await client.homeNextEpisode(after: candidate, today: guideToday()))
        let guide = YAWFHomeEpisodeGuide.next(next)
        let before = server.paths.count
        let check = await YAWFHomeNextCheck.run { try await guide.canOpen(using: access) }
        guard case .retired = check else {
            Issue.record("A stale full-catalog grant admitted a series episode"); return
        }
        #expect(server.paths.dropFirst(before).filter { $0 == "session" }.count == 3)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @MainActor private func renderNextGuide(_ item: MediaPreview) throws {
        #if canImport(UIKit)
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_PROFILE_FEATURED_OUTPUT"] else { return }
        var taps = 0
        for (size, variant) in [(DynamicTypeSize.large, "compact"), (.accessibility5, "largest")] {
            let content = ContinueWatchingCardTile(item: item, actions: .init(), onEpisodes: { taps += 1 },
                                                   actionsDisabled: false) { _ in
                MediaCardView(item: item, presentation: .continueWatching, offersNextEpisode: true,
                              nextEpisodeActionLabel: "Next Episode")
            }
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .padding(12).background(VPColor.abyss)
            let image = try #require(ImageRenderer(content: content).uiImage)
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output)
                .appendingPathComponent("next-guide-\(variant).png"))
        }
        #expect(taps == 0)
        #endif
    }

    @MainActor @Test func featuredNextWaitsForTheVerifiedSeasonBoundaryAndCanRecover() async throws {
        let server = HistoryServer(mutation: "nextHomeBoundary")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let candidate = try #require(history.nextCandidate)
        let next = try #require(try await client.homeNextEpisode(after: candidate, today: guideToday()))
        let paths = server.paths
        func action(_ state: DiscoverFeaturedServerHistory) -> DiscoverFeaturedPlaybackPresentation {
            DiscoverFeaturedContinuationPolicy.presentation(for: Self.harbor, in: [], server: state)
        }
        let ready = action(.ready(history, next: next))
        #expect(ready.serverAction == .next(next, retry: false))
        #expect(ready.context == "S3 · E1" && ready.progress == nil)
        #expect(DiscoverNavigationPolicy.serverNextEpisodeRoute(for: next).preview.episodeId == "42-s3e1")
        let checking = action(.ready(history, next: next, checkingNext: true))
        #expect(checking.isChecking && checking.serverAction == .checkingNext)
        let find = action(.ready(history, next: next, recovery: .find))
        let open = action(.ready(history, next: next, recovery: .open))
        #expect(find.serverAction == .retryNext && !find.isChecking)
        #expect(open.serverAction == .next(next, retry: true) && !open.isChecking)
        #expect(action(.failed).serverAction == .retryHistory)
        #expect(action(.checking).isChecking)
        try renderFeatured(ready, name: "next")
        try renderFeatured(checking, name: "checking")
        try renderFeatured(find, name: "retry")
        try renderFeatured(open, name: "retry-open")
        #expect(server.paths == paths)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @MainActor private func renderFeatured(_ action: DiscoverFeaturedPlaybackPresentation, name: String) throws {
        #if canImport(UIKit)
        for (size, width, variant) in [(DynamicTypeSize.large, 840, "compact"), (.accessibility5, 440, "largest")] {
            let stacked = size.isAccessibilitySize
            let content = FeaturedHeroView(item: Self.harbor, height: 278, stacksInformation: stacked,
                primaryAction: action, onPlay: {}, onShowInfo: {})
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .frame(width: CGFloat(width))
                .background(VPColor.abyss)
            let picture = try #require(ImageRenderer(content: content).uiImage)
            #expect(picture.cgImage?.width == width)
            if !stacked { #expect(picture.cgImage?.height == 278) }
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_PROFILE_FEATURED_OUTPUT"] {
                try #require(picture.pngData()).write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("\(name)-\(variant).png"))
            }
        }
        #endif
    }

    @Test func serverHomeShowsExactProgressAndUsesTheReadyOnlyHandoff() async throws {
        let server = HistoryServer(mutation: "homeProgress")
        let (client, db) = try await server.client()
        try await db.saveWatchHistory(.init(id: "device-only", mediaId: Self.harbor.id, episodeId: "42-s9e3",
            title: Self.harbor.title, progress: 50, duration: 3600, watchedAt: .now, isCompleted: false))
        let access = try await client.catalogAccess()
        let shelf = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        #expect(shelf.profileName == "Evening Profile")
        #expect(shelf.selections.count == 1)
        let saved = try #require(shelf.selections.first)
        #expect(saved.entry.id.media == "series-tmdb-42" && saved.entry.id.episode == "42-s2e3")
        #expect(saved.entry.position == 1044 && saved.entry.duration == 3600)
        #expect(saved.entry.homePreview.backdropURL?.absoluteString == "https://image.tmdb.org/t/p/w1280/harbor-wide.jpg")
        #expect(saved.entry.homePreview.posterURL == nil)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(server.paths == ["bootstrap", "session", "history", "session"])
        let ready = try await client.historyResumeSources(entry: saved.entry, authority: saved.authority)
        let request = try await client.resolveHistoryResume(#require(ready.choices.first), selection: ready)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 1044)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e4") == nil)
        #expect(server.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
        #expect(try await db.fetchWatchHistory().map(\.id) == ["device-only"])
    }

    @Test(arguments: ["sameViewer", "changedViewer", "denied", "noIdentity", "guestCycle"])
    func failedServerHomeReadKeepsOnlySameViewerPositions(_ scenario: String) async throws {
        let server = HistoryServer(mutation: "homeShelfRefresh-" + scenario)
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let prior = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let selection = try #require(prior.selections.first)
        #expect(selection.entry.position == 1044 && selection.entry.id.episode == "42-s2e3")
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        if scenario == "guestCycle" {
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        }
        let before = server.paths.count
        let failure = try await client.refreshHomeContinueWatching(catalogAccess: access, audience: .full, previous: selection)
        #expect(failure == (scenario == "sameViewer" ? .keepReadOnly : .unavailable))
        #expect(Array(server.paths.dropFirst(before)) == (["denied", "guestCycle"].contains(scenario)
            ? ["session", "history"] : ["session", "history", "session"]))
        if scenario == "sameViewer" {
            let retry = try await client.refreshHomeContinueWatching(catalogAccess: access, audience: .full, previous: selection)
            guard case .current(let latest) = retry else { Issue.record("Retry did not publish current positions"); return }
            #expect(latest?.selections.first?.entry.position == 1126)
            #expect(latest?.selections.first?.entry.id == selection.entry.id)
            #expect(latest?.selections.first?.authority == selection.authority)
        }
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test @MainActor func serverHomeRestoresItsOwnCardAfterPlaybackWithoutSharingDeviceHistory() async throws {
        let server = HistoryServer(mutation: "homeProgress")
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let initial = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let selected = try #require(initial.selections.first)
        let episode = selected.entry.homePreview.continueWatchingRowID
        let home = DiscoverHomeViewport()
        func serverViewport(_ selection: YAWFExactSearchResume, _ audience: YAWFDiscoveryAudience) -> DiscoverHomeViewport {
            #if VPSTUDIO_PRIOR_SERVER_SHELF
            // The prior server MediaRow owned no retained viewport.
            return DiscoverHomeViewport()
            #else
            return home.serverContinueWatchingViewport(for: selection, audience: audience)
            #endif
        }
        let shelf = DiscoverHomeSection.continueWatching
        let before = serverViewport(selected, .full)
        let deviceLease = home.attachShelf(shelf)
        let firstLease = before.attachShelf(shelf)
        let sameIDs = ["leading", episode, "neighbor"]
        home.rememberShelfItem("neighbor", in: sameIDs, shelf: shelf, owner: deviceLease)
        before.rememberShelfItem(episode, in: sameIDs, shelf: shelf, owner: firstLease)
        before.detachShelf(shelf, owner: firstLease)

        let fresh = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let freshSelection = try #require(fresh.selections.first)
        let returned = serverViewport(freshSelection, .full)
        let secondLease = returned.attachShelf(shelf)
        #expect(returned === before, "The server card should survive the same viewer leaving and returning")
        #expect(returned.shelfRestorationPath(in: ["neighbor", episode, "leading"], shelf: shelf, owner: secondLease)
            == ["neighbor", episode])
        #expect(returned.shelfRestorationPath(in: ["new", "leading", "neighbor"], shelf: shelf, owner: secondLease)
            == ["new", "leading", "neighbor"])
        #expect(home.shelfRestorationPath(in: sameIDs, shelf: shelf, owner: deviceLease) == sameIDs)

        // A changed audience retires the old rail. A later Guest cycle
        // is a different privacy authority even on the same server.
        let restricted = serverViewport(freshSelection, .moviesOnly)
        let movieLease = restricted.attachShelf(shelf)
        #expect(restricted.shelfRestorationPath(in: sameIDs, shelf: shelf, owner: movieLease) == [])
        #expect(returned.shelfRestorationPath(in: sameIDs, shelf: shelf, owner: secondLease) == nil)
        let full = serverViewport(freshSelection, .full)
        let fullLease = full.attachShelf(shelf)
        full.rememberShelfItem(episode, in: sameIDs, shelf: shelf, owner: fullLease)
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await client.homeContinueWatching(catalogAccess: access, audience: .full) == nil)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let renewed = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let afterPrivacy = serverViewport(try #require(renewed.selections.first), .full)
        let privacyLease = afterPrivacy.attachShelf(shelf)
        #expect(full !== afterPrivacy)
        #expect(afterPrivacy.shelfRestorationPath(in: sameIDs, shelf: shelf, owner: privacyLease) == [])
        #expect(full.shelfRestorationPath(in: sameIDs, shelf: shelf, owner: fullLease) == nil)

        let another = HistoryServer(mutation: "homeProgress")
        let (otherClient, _) = try await another.client()
        let otherAccess = try await otherClient.catalogAccess()
        let other = try #require(try await otherClient.homeContinueWatching(catalogAccess: otherAccess, audience: .full))
        let otherViewport = serverViewport(try #require(other.selections.first), .full)
        #expect(otherViewport !== afterPrivacy)
        #expect(afterPrivacy.shelfRestorationPath(in: sameIDs, shelf: shelf, owner: privacyLease) == nil)
    }

    @Test @MainActor func serverShelfKeepsTheEpisodeWhenTheMacAliasBecomesNewest() async throws {
        let server = HistoryServer(mutation: "homeAliasRefresh")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let first = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let saved = try #require(first.selections.first { $0.entry.id.episode == "42-s2e3" })
        #expect(saved.entry.id.media == "series-tmdb-42" && saved.entry.position == 1044)
        let card = saved.entry.homePreview.continueWatchingRowID
        let viewport = DiscoverHomeViewport()
        let lane = viewport.serverContinueWatchingViewport(for: saved, audience: .full)
        let shelf = DiscoverHomeSection.continueWatching
        let before = lane.attachShelf(shelf)
        let cards = first.selections.map(\.entry.homePreview.continueWatchingRowID)
        try #require(cards.first != card)
        lane.rememberShelfItem(card, in: cards, shelf: shelf, owner: before)
        lane.detachShelf(shelf, owner: before)

        let refresh = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let latest = try #require(refresh.selections.first { $0.entry.id.episode == "42-s2e3" })
        #expect(latest.entry.id.media == "tmdb-42" && latest.entry.position == 1048)
        #expect(latest.entry.homePreview.continueWatchingRowID == card,
                "The same episode's presentation ID must survive a newer Mac checkpoint")
        #expect(refresh.selections.count == 2)
        #expect(refresh.selections.filter { $0.entry.type == .series } == [latest],
                "The newer S2E3 checkpoint replaces S2E4 on Home, not in History")
        let ledger = try await client.viewingHistory()
        #expect(ledger.entries.contains { $0.id.episode == "42-s2e4" && $0.position == 800 })
        let movie = try #require(refresh.selections.first { $0.entry.type == .movie })
        #expect(movie.entry.id.media == "tmdb-42")
        #expect(movie.entry.homePreview.continueWatchingRowID != card)
        let returned = viewport.serverContinueWatchingViewport(for: latest, audience: .full)
        let after = returned.attachShelf(shelf)
        #expect(lane === returned)
        let currentCards = refresh.selections.map(\.entry.homePreview.continueWatchingRowID)
        #expect(returned.shelfRestorationPath(in: currentCards, shelf: shelf, owner: after)?.last == card)
        #if VPSTUDIO_PRIOR_CARD_ALIAS
        let displayed = latest.entry.homePreview
        #else
        let displayed = try #require(refresh.cards.first { $0.selection == latest }?.preview)
        #endif
        #expect(latest.entry.homePreview.backdropURL == nil)
        #expect(displayed.backdropURL?.absoluteString == "https://image.tmdb.org/t/p/w1280/harbor-wide.jpg",
                "Use the same episode's approved art when its newer checkpoint has none")

        // The presentation key is never used as server history or playback
        // authority. Resolve the newer raw record with its exact episode.
        let ready = try await client.historyResumeSources(entry: latest.entry, authority: latest.authority)
        let request = try await client.resolveHistoryResume(#require(ready.choices.first), selection: ready)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 1048)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e4") == nil)
        let posts = server.requests.filter { $0.httpMethod == "POST" }
        #expect(posts.count == 1 && posts.first?.url?.lastPathComponent == "resolve-ready")
        let resumeContext = try #require(request.stream.recoveryContext)
        #expect(resumeContext.mediaID == "tmdb-42" && resumeContext.reuseExistingTransferOnly == true)
        #expect(resumeContext.seasonNumber == 2 && resumeContext.episodeNumber == 3)
    }

    @Test(arguments: ["homeCompleted", "homeConflict", "homeReset"])
    func serverHomeDoesNotReplaceAnAuthoritativeCheckpointWithAnOlderAlias(_ mode: String) async throws {
        let server = HistoryServer(mutation: mode)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let shelf = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        #expect(shelf.selections.isEmpty)
        #expect(!server.paths.contains("resolve-ready"))
    }

    @Test(arguments: ["aliasBeforeSources", "aliasBeforeGrant", "aliasAfterGrant", "aliasTie", "aliasCompletion", "aliasOlder"])
    func scopedResumeDoesNotOpenAnUnchangedRawRowAfterItsAliasWins(_ phase: String) async throws {
        let server = HistoryServer(mutation: phase)
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let shelf = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let card = try #require(shelf.selections.first { $0.entry.id.episode == "42-s2e3" })
        #expect(card.entry.id.media == "series-tmdb-42" && card.entry.position == 1044)
        func open(_ candidate: YAWFExactSearchResume) async throws -> YAWFHistoryResumeSources {
            #if VPSTUDIO_PRIOR_ALIAS_ADMISSION
            try await client.historyResumeSources(entry: candidate.entry, authority: candidate.authority)
            #else
            try await client.historyResumeSources(scoped: candidate)
            #endif
        }
        if ["aliasBeforeSources", "aliasTie", "aliasCompletion"].contains(phase) {
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged, "The other exact key now supersedes this position") {
                try await open(card)
            }
            #expect(!server.paths.contains("tt9912345") && !server.paths.contains("resolve-ready"))
        } else {
            let plan = try await open(card)
            let source = try #require(plan.choices.first)
            if phase == "aliasOlder" {
                let request = try await client.resolveHistoryResume(source, selection: plan)
                #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 1044)
            } else {
                await #expect(throws: YAWFHistoryResumeError.checkpointChanged, "The other exact key now supersedes this position") {
                    try await client.resolveHistoryResume(source, selection: plan)
                }
            }
            #expect(server.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.lastPathComponent } ==
                (phase == "aliasBeforeGrant" ? [] : ["resolve-ready"]))
        }
        #if !VPSTUDIO_PRIOR_ALIAS_ADMISSION
        let rechecks = server.requests.filter { $0.url?.path.hasSuffix("/api/history/tmdb-42") == true }
        let rounds = phase == "aliasBeforeGrant" ? 2 : ["aliasAfterGrant", "aliasOlder"].contains(phase) ? 3 : 1
        #expect(rechecks.count == 2 * rounds)
        #expect(rechecks.filter { $0.url?.query == "episodeId=42-s2e3" }.count == rounds)
        #expect(rechecks.filter { $0.url?.query == "episodeId=s2e3" }.count == rounds)
        #endif
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    #if os(visionOS) && !VPSTUDIO_YAWF_HOME_GUIDE_BASELINE
    @MainActor @Test(arguments: ["allowed", "replacement", "kid"])
    func mountedHomeEpisodesShortcutChecksTheSelectedServerCard(_ scenario: String) async throws {
        let server = HistoryServer(mutation: "homeBrowseGuide-" + scenario)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let card = try #require(history.cards.first { $0.selection.entry.id.episode == "42-s2e3" })
        var tapped: YAWFHomeEpisodeGuide?
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            YAWFHomeContinueWatchingShelf(history: history, onBrowseEpisodes: { tapped = $0 },
                onSelect: { _ in Issue.record("Episodes must not start a resume") })
                .environment(\.artworkDemandSuspended, true), width: 1400, height: 660)
        defer { host.close() }
        let label = "Browse episodes for \(card.preview.title)"
        let visible = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix(label) }
        }
        try #require(visible)
        let activated = host.activate(label)
        try #require(activated)
        let guide = try #require(tapped)
        #expect(guide == .saved(card.selection))
        let before = server.requests.count
        let check = await YAWFHomeNextCheck.run { try await guide.canOpen(using: access) }
        #expect(server.requests.dropFirst(before).map { $0.url?.lastPathComponent } == ["session"])
        switch check {
        case .checked(true):
            #expect(scenario == "allowed")
            let preview = try #require(guide.destination(in: history, next: nil, nextIsOnHold: false))
            let route = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: preview))
            #expect(route.preview.id == card.preview.id && route.preview.episodeId == "42-s2e3")
            #expect(route.initialAction == .browseEpisodes && route.playbackRequest == nil)
        case .retired: #expect(scenario == "replacement" || scenario == "kid")
        default: Issue.record("Unexpected episode-guide admission for \(scenario)")
        }
    }
    #endif

    @Test func homeGuideUsesTheExactServerCardAndChecksItsProfileBeforeNavigating() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        #if VPSTUDIO_YAWF_HOME_GUIDE_BASELINE
        let directory = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_HOME_GUIDE_SOURCE"])
        let sources = URL(fileURLWithPath: directory)
        #else
        let sources = root.appendingPathComponent("VPStudio/Views/Windows/Discover")
        #endif
        let source = try String(contentsOf: sources.appendingPathComponent("DiscoverView.swift"), encoding: .utf8)
        let shelf = try String(contentsOf: sources.appendingPathComponent("ContinueWatchingShelfControls.swift"), encoding: .utf8)
        #expect(shelf.contains("onBrowseEpisodes?(guide)"))
        #expect(shelf.contains("browseEpisodeItemIDs: Set(guides.keys)"))
        #expect(shelf.contains("history.episodeGuidePreview(for: selection, next: next)"))
        #expect(shelf.contains("canOpenSavedSearchEpisode(selection, requiresFullCatalog: true)"))
        #expect(shelf.contains("canOpenHomeNextEpisode(successor, catalogAccess: access, audience: .full)"))
        #expect(source.contains("openYAWFEpisodeGuide(.featured(selection), scope: scope)"))
        #expect(source.contains("openSearchEpisodeDetails: readySourceGuide(for: sheet)"))
        #expect(source.contains("openYAWFEpisodeGuide(guide, scope: sheet.scope)"))
        guard let start = source.range(of: "private func openYAWFEpisodeGuide("),
              let end = source.range(of: "private func retryContinueWatching()", range: start.upperBound..<source.endIndex) else {
            Issue.record("Home has no profile-scoped episode guide action.")
            return
        }
        let action = source[start.lowerBound..<end.lowerBound]
        #expect(action.contains("yawfGuideDestination(for: guide, in: current)"))
        #expect(action.contains("guide.canOpen(using: scope.access)"))
        #expect(action.contains("guard yawfEpisodeGuideCheck?.id == id, let destination = currentDestination()"))
        #expect(action.contains("DiscoverNavigationPolicy.episodeGuideRoute(for: destination)"))
        #expect(action.contains("rememberHomeSection(guide.isFeatured ? .featured : .continueWatching)"))
        #expect(!action.contains("resolveHistoryResume") && !action.contains("historyResumeSources"))
    }

    #if !VPSTUDIO_YAWF_HOME_GUIDE_BASELINE
    @Test(arguments: ["allowed", "replacement", "kid"])
    func serverHomeGuideAdmissionUsesCurrentReadOnlyAuthority(_ scenario: String) async throws {
        let server = HistoryServer(mutation: "homeBrowseGuide-" + scenario)
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let shelf = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let card = try #require(shelf.cards.first { $0.selection.entry.id.episode == "42-s2e3" })
        let before = server.requests.count
        let selection = card.selection
        let preview = try #require(shelf.episodeGuidePreview(for: selection, next: nil))
        #expect(preview.id == "series-tmdb-42" && preview.tmdbId == 42)
        #expect(preview.episodeId == "42-s2e3" && preview.seasonNumber == 2 && preview.episodeNumber == 3)
        #expect(server.requests.count == before)

        let result = await YAWFHomeNextCheck.run {
            try await client.canOpenSavedSearchEpisode(selection, requiresFullCatalog: true)
        }
        switch result {
        case .checked(true): #expect(scenario == "allowed")
        case .retired: #expect(scenario == "replacement" || scenario == "kid")
        default: Issue.record("Unexpected episode-guide admission for \(scenario)")
        }
        let route = try #require(DiscoverNavigationPolicy.episodeGuideRoute(for: preview))
        #expect(route.playbackRequest == nil && route.initialAction == .browseEpisodes)
        let reads = server.requests.dropFirst(before)
        #expect(reads.map { $0.url?.lastPathComponent } == ["session"])
        #expect(reads.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await db.fetchWatchHistory().isEmpty)

        var wrongEpisode = card.preview
        wrongEpisode.episodeNumber = 4
        #expect(YAWFHomeContinueWatching.Card(selection: selection, preview: wrongEpisode).episodeGuidePreview == nil)
        var wrongTitle = card.preview
        wrongTitle.id = "series-tmdb-43"
        #expect(YAWFHomeContinueWatching.Card(selection: selection, preview: wrongTitle).episodeGuidePreview == nil)
    }

    #if canImport(UIKit)
    @Test @MainActor func theServerGuideOptionsAndRetryRenderWithoutLocalHistoryActions() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_HOME_GUIDE_RENDER"] else { return }
        var actions = 0
        for (style, width, size) in [("standard", 560.0, DynamicTypeSize.large), ("ax5", 440.0, .accessibility5)] {
            let panel = VStack(alignment: .leading, spacing: VPSpace.normal) {
                ContinueWatchingEpisodeShortcut(title: "Saved series") { actions += 1 }
                YAWFHomeEpisodeGuideNotice(isChecking: false) { actions += 1 }
            }
            .padding(20).frame(width: width, alignment: .leading)
            .background(VPColor.abyss).environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let png = try #require(ImageRenderer(content: panel).uiImage?.pngData())
            try png.write(to: URL(fileURLWithPath: output).appendingPathComponent("server-guide-\(style).png"))
        }
        #expect(actions == 0)
    }
    #endif
    #endif

    @Test func moviesOnlyHomeNeverPublishesAnEpisodeFromServerHistory() async throws {
        let server = HistoryServer(mutation: "homeProgress")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let shelf = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .moviesOnly))
        #expect(shelf.selections.isEmpty)
    }

    @Test(arguments: [false, true])
    @MainActor func aVerifiedNextEpisodeKeepsOtherResumeCardsAndYieldsToItsOwnBookmark(olderCheckpoint: Bool) async throws {
        let scenario = olderCheckpoint ? "nextHomeParallelOlderNext" : "nextHomeParallelResume"
        let server = HistoryServer(mutation: scenario)
        let (client, database) = try await server.client()
        let access = try await client.catalogAccess()
        let initial = try await client.homeContinueWatching(catalogAccess: access, audience: .full)
        let shelf = try #require(initial)
        let candidate = try #require(shelf.nextCandidate)
        let nextEpisode = try await client.homeNextEpisode(after: candidate, today: guideToday())
        let next = try #require(nextEpisode)
        #expect(next.preview.id == "series-tmdb-42" && next.preview.episodeId == "42-s2e4")
        #expect(shelf.cards.count == YAWFHomeContinueWatching.displayLimit)

        let refresh = try await client.homeContinueWatching(catalogAccess: access, audience: .full)
        let refreshed = try #require(refresh)
        #expect(refreshed.nextCandidate == candidate)
        #expect(refreshed.cards.map(\.preview.continueWatchingRowID) == shelf.cards.map(\.preview.continueWatchingRowID))
        #expect(!refreshed.cards.contains { $0.preview.id == next.preview.id })
        let before = server.requests.count
        #expect(refreshed.retainedNextEpisode(next) == next)
        let displayed = refreshed.presentedCards(with: next)
        #expect(displayed == Array(refreshed.cards.prefix(YAWFHomeContinueWatching.displayLimit - 1)))
        #expect(!displayed.contains { $0.preview.id == next.preview.id })
        #expect(server.requests.count == before)
        #if !VPSTUDIO_HOME_TILE_BASELINE
        let started = try await client.homeContinueWatching(catalogAccess: access, audience: .full)
        let after = try #require(started)
        #expect((after.nextCandidate == candidate) == olderCheckpoint)
        #expect(after.retainedNextEpisode(next) == nil)
        #expect(after.presentedCards(with: next) == after.cards)
        if olderCheckpoint {
            #expect(!after.cards.contains { $0.preview.id == next.preview.id })
        } else {
            let episode4 = try #require(after.cards.first { $0.preview.episodeId == next.preview.episodeId })
            #expect(episode4.preview.continueWatchingRowID == next.preview.continueWatchingRowID)
            #expect(episode4.selection.entry.position == 900)
        }
        #endif
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" } && !server.paths.contains("resolve-ready"))
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    @Test func partialNextRefreshKeepsTheDisplayedCardOnHoldUntilItsOwnCheckSucceeds() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let discover = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Discover/DiscoverView.swift"),
                                  encoding: .utf8)
        let shelf = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Discover/ContinueWatchingShelfControls.swift"),
                               encoding: .utf8)
        #expect(discover.contains("next: result?.retainedNextEpisode(previous?.next)"))
        #expect(discover.contains("!allowsPlayback || nextLookupID != nil || nextRecovery == .find"))
        #expect(discover.contains("currentYAWFContinuation?.nextIsOnHold == false"))
        #expect(discover.contains("let isOnHold = isHistoryReadOnly || historyOnHoldItemID == item.continueWatchingRowID"))
        #expect(shelf.contains("historyOnHoldItemID: isNextOnHold ? nextID : nil"))
        #expect(shelf.contains("if !isNextOnHold { onNext?(successor) }"))
        #expect(!shelf.contains("preview.id != successor?.preview.id"))
    }

    #if canImport(UIKit) && !VPSTUDIO_HOME_TILE_BASELINE
    @MainActor @Test(arguments: [false, true])
    func nextAndAnotherSeriesStayReadableTogether(largest: Bool) async throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_HOME_PARALLEL_RENDER"] else { return }
        let server = HistoryServer(mutation: "nextHomeParallelResume")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let result = try await client.homeContinueWatching(catalogAccess: access, audience: .full)
        let history = try #require(result)
        let candidate = try #require(history.nextCandidate)
        let resolved = try await client.homeNextEpisode(after: candidate, today: guideToday())
        let next = try #require(history.retainedNextEpisode(resolved))
        let earlier = try #require(history.presentedCards(with: next).first { $0.preview.id != next.preview.id })
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        for hold in [false, true] {
            let sheet = HStack(alignment: .top, spacing: 16) {
                MediaCardView(item: next.preview, presentation: .continueWatching, offersNextEpisode: true,
                              nextEpisodeActionLabel: "Next Episode", isHistoryReadOnly: hold)
                MediaCardView(item: earlier.preview, progressPercent: earlier.selection.entry.progressFraction,
                              presentation: .continueWatching,
                              remainingSeconds: earlier.selection.entry.duration.map { $0 - earlier.selection.entry.position })
            }
            .padding(16).background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: sheet).uiImage?.pngData())
            let label = "\(largest ? "largest" : "standard")-\(hold ? "on-hold" : "ready")"
            try image.write(to: URL(fileURLWithPath: output).appendingPathComponent("same-series-\(label).png"))
        }
    }
    #endif

    @Test(arguments: ["nextHomeRelease", "nextHomeBoundary", "nextHomePlayed", "nextHomePlayedOnMac", "nextHomeFuture",
                      "nextHomeProgress", "nextHomeStaleTap", "nextHomeGuestAtTap", "nextHomeConflict"])
    @MainActor func serverHomeNextEpisodeUsesTheVerifiedUnstartedSuccessor(_ scenario: String) async throws {
        let server = HistoryServer(mutation: scenario)
        let (client, database) = try await server.client()
        let access = try await client.catalogAccess()
        let home = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        #expect(!server.paths.contains("episodes") && !server.paths.contains("seasons"))
        #if VPSTUDIO_PRIOR_HOME_NEXT
        if ["nextHomeRelease", "nextHomeBoundary"].contains(scenario) {
            Issue.record("There was no verified Next Episode action on Server Home")
        }
        #else
        if ["nextHomeProgress", "nextHomeConflict"].contains(scenario) {
            #expect(home.nextCandidate == nil)
            return
        }
        let candidate = try #require(home.nextCandidate)
        #expect(candidate.completion.entry.id.episode == "42-s2e3")
        let prepared = try await client.homeNextEpisode(after: candidate, today: guideToday())
        if ["nextHomePlayed", "nextHomePlayedOnMac", "nextHomeFuture"].contains(scenario) {
            #expect(prepared == nil)
            return
        }
        let next = try #require(prepared, "There was no verified Next Episode action on Server Home")
        let boundary = scenario == "nextHomeBoundary"
        #expect(next.episode.id == (boundary ? "42-s3e1" : "42-s2e4"))
        let route = DiscoverNavigationPolicy.serverNextEpisodeRoute(for: next)
        #expect(route.preview.id == Self.harbor.id && route.preview.episodeId == next.episode.id)
        #expect(route.preview.seasonNumber == (boundary ? 3 : 2) && route.preview.episodeNumber == (boundary ? 1 : 4))
        #expect(route.initialAction == .chooseSources && route.playbackRequest == nil)
        if scenario == "nextHomeGuestAtTap" {
            let settings = SettingsManager(database: database, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        }
        let opening = try await client.canOpenHomeNextEpisode(next, catalogAccess: access, audience: .full)
        #expect(opening == !["nextHomeStaleTap", "nextHomeGuestAtTap"].contains(scenario))
        #expect(try await client.canOpenHomeNextEpisode(next, catalogAccess: access, audience: .moviesOnly) == false)
        let expectedID = next.episode.id
        let checkedKeys = Set(server.requests.compactMap { request -> String? in
            guard let url = request.url,
                  URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems ==
                    [URLQueryItem(name: "episodeId", value: expectedID)] else { return nil }
            return url.lastPathComponent
        })
        #expect(checkedKeys == ["tmdb-42", "series-tmdb-42"])
        #endif
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    @Test func guestAndRetiredViewersCannotPublishTheServerShelf() async throws {
        let hold = ExactHistoryHold()
        let server = HistoryServer(mutation: "homeProgress", onHomeRead: { hold.waitForRelease() })
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await client.homeContinueWatching(catalogAccess: access, audience: .full) == nil)
        #expect(server.paths.isEmpty)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        let task = Task { try await client.homeContinueWatching(catalogAccess: access, audience: .full) }
        defer { hold.release.signal(); task.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !hold.hasStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(hold.hasStarted)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        hold.release.signal()
        #expect(try await task.value == nil)

        let other = HistoryServer(mutation: "profile")
        let (changed, _) = try await other.client()
        let changedAccess = try await changed.catalogAccess()
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await changed.homeContinueWatching(catalogAccess: changedAccess, audience: .full)
        }
    }

    @MainActor @Test func failedNextCheckAndOpenCanBothRetryWithoutDroppingOtherResumeCards() async throws {
        let server = HistoryServer(mutation: "nextHomeRetry")
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let candidate = try #require(history.nextCandidate)
        let card = try #require(history.cards.first)
        #expect(card.selection.entry.position == 879)
        let today = try guideToday()
        let initial = await YAWFHomeNextCheck.run { try await client.homeNextEpisode(after: candidate, today: today) }
        guard case .unavailable = initial else { Issue.record("Guide 503 was mistaken for an empty season"); return }
        let retry = await YAWFHomeNextCheck.run { try await client.homeNextEpisode(after: candidate, today: today) }
        guard case .checked(let result) = retry else { Issue.record("Retry didn’t check the guide"); return }
        let next = try #require(result)
        #expect(next.episode.id == "42-s2e4")
        #expect(server.paths.filter { $0 == "history" }.count == 1)
        #expect(server.paths.filter { $0 == "episodes" }.count == 2)
        let blocked = await YAWFHomeNextCheck.run {
            try await client.canOpenHomeNextEpisode(next, catalogAccess: access, audience: .full)
        }
        guard case .unavailable = blocked else { Issue.record("Admission 503 was mistaken for changed history"); return }
        let admission = await YAWFHomeNextCheck.run {
            try await client.canOpenHomeNextEpisode(next, catalogAccess: access, audience: .full)
        }
        guard case .checked(true) = admission else { Issue.record("Fresh admission didn’t confirm the episode"); return }
        #expect(DiscoverNavigationPolicy.serverNextEpisodeRoute(for: next).initialAction == .chooseSources)
        #expect(server.paths.filter { $0 == "episodes" }.count == 2)
        #expect(history.cards == [card])
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @MainActor @Test func nextRecoveryDoesNotOfferRetryForAConfirmedEmptyOrRetiredResult() async throws {
        let server = HistoryServer(mutation: "nextHomeFuture")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let history = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let candidate = try #require(history.nextCandidate)
        let today = try guideToday()
        let noNext = await YAWFHomeNextCheck.run { try await client.homeNextEpisode(after: candidate, today: today) }
        guard case .checked(nil) = noNext else { Issue.record("Unreleased episode wasn’t a confirmed no-result"); return }
        await client.clearSession()
        let retired = await YAWFHomeNextCheck.run { try await client.homeNextEpisode(after: candidate, today: today) }
        guard case .retired = retired else { Issue.record("Retired authority still had a retryable shelf"); return }
        let cancelled = await YAWFHomeNextCheck<Bool>.run { throw CancellationError() }
        guard case .retired = cancelled else { Issue.record("Cancelled request was retried"); return }
    }

    @Test func serverHomeNextRetryKeepsItsOwnRequestAndGuardsLateNavigation() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Discover/DiscoverView.swift"),
                                encoding: .utf8)
        #expect(source.contains(".task(id: yawfNextEpisodeLookupID)"))
        #expect(source.contains("yawfContinuationResult?.nextRecovery = .find"))
        #expect(source.contains("yawfContinuationResult?.nextRecovery = .open"))
        #expect(source.contains("currentYAWFContinuation?.next == next, yawfContinuationSheet == nil"))
        #expect(source.contains("yawfContinuationScope == scope, yawfNextEpisodeLookupID == lookupID"))
        #expect(!source.contains("try? await scope.access.client.homeNextEpisode"))
        #expect(!source.contains("try? await scope.access.client.canOpenHomeNextEpisode"))
    }

    #if canImport(UIKit)
    @MainActor @Test(arguments: [false, true], [false, true])
    func serverNextRecoveryRendersItsActionAtBothTextSizes(largest: Bool, opening: Bool) throws {
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        let width: CGFloat = largest ? 422 : 650
        var retryCount = 0
        for isRetrying in [false, true] {
            let content = YAWFHomeNextRecoveryNotice(recovery: opening ? .open : .find, isRetrying: isRetrying) {
                retryCount += 1
            }
            .padding(12).frame(width: width)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark).background(VPColor.abyss)
            let picture = try #require(ImageRenderer(content: content).uiImage)
            #expect(picture.cgImage?.width == Int(width))
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] {
                let name = "next-\(opening ? "open" : "find")-\(largest ? "largest" : "standard")-\(isRetrying ? "checking" : "failed").png"
                try #require(picture.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
            }
        }
        #expect(retryCount == 0)
    }

    @MainActor @Test(arguments: [false, true])
    func serverHomeRefreshCopyAndCardRenderWithoutChangingTheCardHeight(largest: Bool) throws {
        let width: CGFloat = largest ? 422 : 650
        let size: DynamicTypeSize = largest ? .accessibility5 : .large
        let item = Self.harbor
        var requests = 0
        func render(_ content: some View, as label: String) throws -> CGImage {
            let wrapped = content.padding(12).frame(width: width, alignment: .leading)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark).background(VPColor.abyss)
            let picture = try #require(ImageRenderer(content: wrapped).uiImage)
            if let root = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] {
                try #require(picture.pngData()).write(to: URL(fileURLWithPath: root)
                    .appendingPathComponent("home-refresh-\(largest ? "largest" : "standard")-\(label).png"))
            }
            return try #require(picture.cgImage)
        }
        let ready = try render(MediaCardView(item: item, progressPercent: 0.29, presentation: .continueWatching,
            remainingSeconds: 2556), as: "ready")
        let onHold = try render(MediaCardView(item: item, progressPercent: 0.29, presentation: .continueWatching,
            remainingSeconds: 2556, isHistoryReadOnly: true), as: "on-hold")
        #expect(ready.width == Int(width) && ready.height == onHold.height)
        for checking in [true, false] {
            let notice = try render(YAWFHomeHistoryReadNotice(isChecking: checking) { requests += 1 },
                as: checking ? "checking" : "retry")
            #expect(notice.width == Int(width))
        }
        #expect(requests == 0)
    }
    #endif

    @Test @MainActor func serverResumeShelfRendersTheRealEpisodeAndProgressAtBothTextSizes() async throws {
        let server = HistoryServer(mutation: "homeRender")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let shelf = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let entry = try #require(shelf.selections.first?.entry)
        #expect(entry.position == 1044)
        #if canImport(UIKit)
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] else { return }
        let artwork = try #require(entry.homePreview.backdropURL)
        let fixture = UIGraphicsImageRenderer(size: CGSize(width: 320, height: 180)).pngData { context in
            UIColor(red: 0.14, green: 0.49, blue: 0.68, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 0, width: 320, height: 180))
            UIColor(red: 0.85, green: 0.56, blue: 0.20, alpha: 1).setFill()
            context.fill(CGRect(x: 0, y: 106, width: 320, height: 74))
        }
        let image = try #require(SecureArtworkImagePolicy.decodedThumbnail(from: fixture, maximumPixelSize: 768))
        SecureArtworkMemoryCache.shared.store(image, for: artwork, maximumPixelSize: 768)
        for (name, width, size) in [("standard", 660.0, DynamicTypeSize.large),
                                    ("largest", 452.0, DynamicTypeSize.accessibility5)] {
            let content = YAWFHomeContinueWatchingShelf(history: shelf, onSelect: { _ in })
                .padding(.vertical, 12).frame(width: width)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
            let picture = try #require(ImageRenderer(content: content).uiImage)
            #expect(picture.cgImage?.width == Int(width))
            let bytes = try #require(picture.pngData())
            try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("home-server-\(name).png"))
            // ImageRenderer does not materialize the horizontal ScrollView's
            // lazy cells offscreen. Inspect the same card and server values
            // directly instead of treating the rail's blank region as proof.
            let card = MediaCardView(item: entry.homePreview, progressPercent: entry.progressFraction,
                presentation: .continueWatching, remainingSeconds: entry.duration.map { $0 - entry.position })
                .padding(12).frame(width: width, alignment: .leading)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
            let cardPicture = try #require(ImageRenderer(content: card).uiImage)
            #expect(cardPicture.cgImage?.width == Int(width))
            let cardBytes = try #require(cardPicture.pngData())
            try cardBytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("home-server-card-\(name).png"))
        }
        #endif
    }

    private func plainSeriesTarget() throws -> YAWFExactSearchResumeTarget {
        try #require(YAWFExactSearchResumeTarget(spotlight: Self.harbor, query: "Harbor House [2025]"))
    }

    private func guideToday() throws -> ReleaseCalendarDay {
        try #require(ReleaseCalendarDay(rawValue: "2026-11-29"))
    }

    @Test @MainActor
    func exactSearchHistoryCanRetryBothReadsWithoutSearchingForASource() async throws {
        let server = HistoryServer(mutation: "nextSearchRetry")
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        func position() async throws -> YAWFExactSearchResume? {
            try await client.exactSearchResume(target, catalogAccess: access)
        }
        #if VPSTUDIO_SEARCH_SERVER_HISTORY_BASELINE
        // Previous SearchView collapsed the failed read into a successful nil.
        let result = try? await position()
        #expect(result != nil, "The failed exact history read has no recovery state in the prior Search UI.")
        #else
        let history = SearchServerHistoryRead<YAWFExactSearchResumeTarget, YAWFExactSearchResume>()
        await history.load(target, ownsRead: { true }, read: position)
        #expect(history.value(for: target) == nil && history.recovery(for: target) == .unavailable)
        let afterFailure = server.requests.count
        await history.load(target, ownsRead: { true }, read: position)
        #expect(server.requests.count == afterFailure)
        await history.load(target, retry: true, ownsRead: { true }, read: position)
        let watched = try #require(history.value(for: target))
        #expect(watched.entry.completed && watched.entry.id.episode == "42-s2e3")
        #expect(history.recovery(for: target) == nil)

        let successor = SearchServerHistoryRead<YAWFExactSearchResumeTarget, Episode>()
        func next() async throws -> Episode? {
            try await client.nextSearchEpisode(after: watched, target: target, today: guideToday())
        }
        await successor.load(target, ownsRead: { true }, read: next)
        #expect(successor.value(for: target) == nil && successor.recovery(for: target) == .unavailable)
        #expect(history.value(for: target) == watched)
        let beforeGuideRetry = server.requests.count
        await successor.load(target, retry: true, ownsRead: { false }, read: next)
        #expect(server.requests.count == beforeGuideRetry)
        await successor.load(target, retry: true, ownsRead: { true }, read: next)
        #expect(successor.value(for: target)?.id == "42-s2e4" && successor.recovery(for: target) == nil)
        #expect(server.requests.filter { $0.url?.lastPathComponent == "episodes" }.count == 2)
        #expect(server.requests.filter { $0.url?.lastPathComponent == "entries" }.count == 3)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(try await db.fetchWatchHistory().isEmpty)
        #endif
    }

    #if !VPSTUDIO_SEARCH_SERVER_HISTORY_BASELINE
    @Test @MainActor
    func emptyAndRetiredSearchHistoryReadsCannotBecomeFalseRetryOrResume() async throws {
        let server = HistoryServer(mutation: "seriesViewedOnly")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let history = SearchServerHistoryRead<YAWFExactSearchResumeTarget, YAWFExactSearchResume>()
        await history.load(target, ownsRead: { true }) {
            try await client.exactSearchResume(target, catalogAccess: access)
        }
        #expect(history.value(for: target) == nil && history.recovery(for: target) == nil)
        await history.load(target, retry: true, ownsRead: { true }) {
            Issue.record("A successful empty read does not expose Retry.")
            return nil
        }

        let read = SearchServerHistoryRead<Int, String>()
        await read.load(1, ownsRead: { true }) { throw URLError(.timedOut) }
        #expect(read.recovery(for: 1) == .unavailable)
        let release = AsyncStream<Void>.makeStream()
        let start = AsyncStream<Void>.makeStream()
        let retry = Task { @MainActor in
            await read.load(1, retry: true, ownsRead: { true }) {
                start.continuation.yield()
                var iterator = release.stream.makeAsyncIterator()
                _ = await iterator.next()
                return "old"
            }
        }
        var ready = start.stream.makeAsyncIterator()
        _ = await ready.next()
        #expect(read.recovery(for: 1) == .retrying)
        await read.load(1, retry: true, ownsRead: { true }) {
            Issue.record("Duplicate Retry must not start another read.")
            return nil
        }
        read.retire(unless: 2)
        await read.load(2, ownsRead: { true }) { "replacement" }
        release.continuation.finish()
        await retry.value
        #expect(read.value(for: 1) == nil && read.recovery(for: 1) == nil)
        #expect(read.value(for: 2) == "replacement")
        await read.load(3, ownsRead: { true }) { throw CancellationError() }
        #expect(read.value(for: 3) == nil && read.recovery(for: 3) == nil)
    }
    #endif

    @Test(arguments: [false, true]) @MainActor
    func watchedSearchOpensSourcesForTheVerifiedSuccessorWithoutStartingPlayback(crossesSeason: Bool) async throws {
        let server = HistoryServer(mutation: crossesSeason ? "nextBoundary" : "nextSameSeason")
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let watched = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(watched.entry.completed && watched.entry.id.episode == "42-s2e3")
        let episode = try #require(try await client.nextSearchEpisode(after: watched, target: target, today: guideToday()))
        let expectedID = crossesSeason ? "42-s3e1" : "42-s2e4"
        #expect(episode.id == expectedID && episode.title == "The Crossing")
        let guideCalls = server.requests.compactMap(\.url).filter { $0.path.contains("/api/media/") }
        #expect(guideCalls.map(\.lastPathComponent) == (crossesSeason ? ["episodes", "seasons", "episodes"] : ["episodes"]))
        #expect(guideCalls.first?.query?.contains("season=2") == true)
        if crossesSeason { #expect(guideCalls.last?.query?.contains("season=3") == true) }
        let destination = try #require(target.nextEpisodeDestination(spotlight: Self.harbor, episode: episode))
        #expect(destination.id == Self.harbor.id && destination.episodeId == expectedID)
        #expect(destination.seasonNumber == (crossesSeason ? 3 : 2) && destination.episodeNumber == (crossesSeason ? 1 : 4))
        let unrelated = MediaPreview(id: "series-tmdb-43", type: .series, title: Self.harbor.title, tmdbId: 43)
        #expect(target.nextEpisodeDestination(spotlight: unrelated, episode: episode) == nil)
        try #require(try await client.canOpenSavedSearchEpisode(watched))
        let state = AppState(database: db, secretStore: TestSecretStore())
        state.openSearchDetail(destination, initialAction: .chooseSources)
        #expect(state.searchDetailSelection == destination && state.searchDetailInitialAction == .chooseSources)
        #expect(!DetailInitialActionPolicy.isPlayOnOpen(state.searchDetailInitialAction))
        #expect(state.activePlayerSession == nil)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(!server.paths.contains("history") && !server.paths.contains("resolve-ready"))
    }

    @Test(arguments: ["nextGap", "nextFuture", "nextMissingDate", "nextUnknownFinale", "nextMissingSeason", "nextMissingOpener"])
    func watchedSearchNeverPromotesAMissingFutureOrUnprovenSuccessor(_ scenario: String) async throws {
        let server = HistoryServer(mutation: scenario)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let watched = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(try await client.nextSearchEpisode(after: watched, target: target, today: guideToday()) == nil)
        #expect(target.savedEpisodeDestination(spotlight: Self.harbor, entry: watched.entry)?.episodeId == "42-s2e3")
        #expect(server.paths.filter { $0 == "episodes" }.count <= 2)
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: ["nextDuplicate", "nextWrongTitle", "nextViewerChanged"])
    func successorGuideRejectsDuplicateWrongTitleOrReplacementViewer(_ scenario: String) async throws {
        let server = HistoryServer(mutation: scenario)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let watched = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        if scenario == "nextViewerChanged" {
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.nextSearchEpisode(after: watched, target: target, today: guideToday())
            }
        } else {
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.nextSearchEpisode(after: watched, target: target, today: guideToday())
            }
        }
        #expect(!server.paths.contains("resolve-ready"))
    }

    @Test func aHeldSuccessorGuideCannotPublishAcrossAGuestModeCycle() async throws {
        let hold = ExactHistoryHold()
        let server = HistoryServer(mutation: "nextSameSeason", onGuideRead: { hold.waitForRelease() })
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let watched = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        let today = try guideToday()
        let guide = Task { try await client.nextSearchEpisode(after: watched, target: target, today: today) }
        defer { hold.release.signal(); guide.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !hold.hasStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(hold.hasStarted)
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        hold.release.signal()
        #expect(try await guide.value == nil)
        #expect(server.paths.filter { $0 == "episodes" } == ["episodes"])
    }

    @Test func anUnfinishedEpisodeDoesNotFetchANextGuide() async throws {
        let server = HistoryServer(mutation: "seriesPartial")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let partial = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        let requestCount = server.requests.count
        #expect(try await client.nextSearchEpisode(after: partial, target: target, today: guideToday()) == nil)
        #expect(server.requests.count == requestCount)
    }

    @Test @MainActor func nextEpisodeRowShowsTheGuideResultAndKeepsTheLastEpisodeAction() async throws {
        let server = HistoryServer(mutation: "nextBoundary")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let watched = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        let next = try #require(try await client.nextSearchEpisode(after: watched, target: target, today: guideToday()))
        #expect(watched.entry.detail == "S2 · E3" && next.id == "42-s3e1")
        #if canImport(UIKit)
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] else { return }
        for (name, width, size) in [("standard", 660.0, DynamicTypeSize.large),
                                    ("largest", 400.0, DynamicTypeSize.accessibility5)] {
            let row = SearchServerResumeRow(entry: watched.entry, findSources: {}, openEpisodeDetails: {},
                nextEpisode: next, openNextEpisode: {})
                .padding(12).frame(width: width)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
            let picture = try #require(ImageRenderer(content: row).uiImage)
            #expect(picture.cgImage?.width == Int(width))
            let bytes = try #require(picture.pngData())
            try bytes.write(to: URL(fileURLWithPath: output).appendingPathComponent("next-\(name).png"))
        }
        #endif
    }

    @Test func plainSeriesSearchFindsLastPlayedBeyondTheRecentHistoryLimit() async throws {
        let server = HistoryServer(mutation: "seriesPartial")
        let (client, db) = try await server.client()
        try await db.saveWatchHistory(.init(id: "newer-device", mediaId: Self.harbor.id, episodeId: "42-s9e3",
            title: Self.harbor.title, progress: 50, duration: 3600, watchedAt: .now, isCompleted: false))
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let position = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(position.entry.id.media == "tmdb-42" && position.entry.id.episode == "42-s2e3")
        #expect(position.entry.position == 947 && position.entry.canChooseResumeSource)
        let reads = server.requests.compactMap(\.url)
        #expect(reads.map(\.path) == ["/private/api/bootstrap", "/private/api/auth/session",
            "/private/api/history/tmdb-42/entries", "/private/api/history/series-tmdb-42/entries", "/private/api/auth/session"])
        let ledgerReads = reads.filter { $0.lastPathComponent == "entries" }
        #expect(ledgerReads.count == 2 && ledgerReads.allSatisfy { $0.query == nil })

        let ready = try await client.historyResumeSources(entry: position.entry, authority: position.authority)
        let request = try await client.resolveHistoryResume(#require(ready.choices.first), selection: ready)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 947)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e4") == nil)
        #expect(try await db.fetchWatchHistory().map(\.id) == ["newer-device"])
        #expect(!server.paths.contains("history"))
        #expect(server.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
    }

    @Test(arguments: ["seriesFinished", "seriesReset"]) @MainActor
    func newerFinishedOrResetEpisodeStillOpensItsOwnDetailsWithoutAResume(_ mutation: String) async throws {
        let server = HistoryServer(mutation: mutation)
        let (client, database) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let result = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(!result.entry.canChooseResumeSource)
        let episode = try #require(target.savedEpisodeDestination(spotlight: Self.harbor, entry: result.entry))
        #expect(episode.id == Self.harbor.id && episode.episodeId == result.entry.id.episode)
        if mutation == "seriesFinished" {
            #expect(episode.seasonNumber == 3 && episode.episodeNumber == 1 && result.entry.completed)
        } else {
            #expect(episode.seasonNumber == 2 && episode.episodeNumber == 3 && result.entry.position == 0)
        }
        let otherRelease = MediaPreview(id: "series-tmdb-43", type: .series, title: Self.harbor.title, tmdbId: 43)
        #expect(target.savedEpisodeDestination(spotlight: otherRelease, entry: result.entry) == nil)
        try #require(try await client.canOpenSavedSearchEpisode(result))
        let app = AppState(database: database, secretStore: TestSecretStore())
        app.openSearchDetail(episode, initialAction: .none)
        #expect(app.searchDetailSelection == episode && app.searchDetailInitialAction == .none)
        #expect(app.activePlayerSession == nil)
        #expect(server.paths.suffix(2) == ["session", "session"])
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
        #expect(!server.paths.contains("history"))
    }

    @Test func savedEpisodeDetailsCannotNavigateForAReplacementViewer() async throws {
        let server = HistoryServer(mutation: "seriesViewerChangesAfterPublishing")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let result = try #require(try await client.exactSearchResume(try plainSeriesTarget(), catalogAccess: access))
        await #expect(throws: YAWFCatalogError.connectionChanged) {
            try await client.canOpenSavedSearchEpisode(result)
        }
        #expect(server.paths == ["bootstrap", "session", "entries", "entries", "session", "session"])
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func dismissedSourceSheetCannotOpenDetailsEvenWhenTheSearchResultIsRetained() {
        let original = UUID()
        let newResult = UUID()
        let firstPresentation = UUID()
        let reopening = UUID()
        let sheet = SearchServerEpisodeNavigationOrigin.readySources(presentation: firstPresentation)
        #expect(sheet.owns(original, resultID: original, sheetID: firstPresentation))
        #expect(!sheet.owns(original, resultID: original, sheetID: nil))
        #expect(!sheet.owns(original, resultID: original, sheetID: reopening))
        #expect(!sheet.owns(original, resultID: newResult, sheetID: firstPresentation))
        #expect(SearchServerEpisodeNavigationOrigin.readySources(presentation: reopening)
            .owns(original, resultID: original, sheetID: reopening))
        let row = SearchServerEpisodeNavigationOrigin.searchRow
        #expect(row.owns(original, resultID: original, sheetID: nil))
        #expect(!row.owns(original, resultID: original, sheetID: original))
    }

    @Test(arguments: ["seriesEqualEpisodes", "seriesConflictingCopies", "seriesUnknownNewest", "seriesViewedOnly"])
    func seriesLookupNeverGuessesOrDropsBackToAnOlderEpisode(_ mutation: String) async throws {
        let server = HistoryServer(mutation: mutation)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        #expect(try await client.exactSearchResume(try plainSeriesTarget(), catalogAccess: access) == nil)
        #expect(server.paths == ["bootstrap", "session", "entries", "entries", "session"])
    }

    @Test(arguments: ["seriesForeignTitle", "seriesDuplicate", "seriesOversize", "seriesChangedViewer", "seriesOldServer"])
    func seriesLedgerRejectsUnownedOrIncompleteResponses(_ mutation: String) async throws {
        let server = HistoryServer(mutation: mutation)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        if mutation == "seriesChangedViewer" {
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.exactSearchResume(target, catalogAccess: access)
            }
        } else if mutation == "seriesOldServer" {
            await #expect(throws: YAWFStreamError.self) {
                try await client.exactSearchResume(target, catalogAccess: access)
            }
            #expect(server.paths == ["bootstrap", "session", "entries"])
        } else {
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.exactSearchResume(target, catalogAccess: access)
            }
        }
        #expect(!server.paths.contains("history"))
    }

    @Test(arguments: [false, true])
    func heldSeriesLedgerCannotOutlivePrivacyOrCancellation(_ cancelled: Bool) async throws {
        let hold = ExactHistoryHold()
        let server = HistoryServer(mutation: "seriesPartial", onExactRead: { hold.waitForRelease() })
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try plainSeriesTarget()
        let task = Task { try await client.exactSearchResume(target, catalogAccess: access) }
        defer { hold.release.signal(); task.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !hold.hasStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(hold.hasStarted)
        if cancelled {
            task.cancel()
            hold.release.signal()
            await #expect(throws: CancellationError.self) { try await task.value }
        } else {
            let settings = SettingsManager(database: db, secretStore: TestSecretStore())
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
            hold.release.signal()
            #expect(try await task.value == nil)
        }
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test(arguments: ["macEpisode", "macAliasAfterGrant", "macWrongReply"])
    func macBookmarkUsesTheGuideForNavigationButKeepsTheExactHistoryKey(_ mode: String) async throws {
        let server = HistoryServer(mutation: mode)
        let (client, database) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try searchTarget()
        if mode == "macWrongReply" {
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.exactSearchResume(target, catalogAccess: access)
            }
            return
        }
        let found = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(found.entry.id == .init(media: "tmdb-42", episode: "s2e3"))
        #expect(target.savedEpisodeDestination(spotlight: Self.harbor, entry: found.entry)?.episodeId == "42-s2e3")
        #expect(!server.paths.contains("entries") && !server.paths.contains("history"))
        let home = try #require(try await client.homeContinueWatching(catalogAccess: access, audience: .full))
        let cards = home.cards.filter { $0.preview.id == Self.harbor.id }
        #expect(cards.count == 1 && cards.first?.selection.entry.id == found.entry.id)
        #expect(cards.first?.episodeGuidePreview?.episodeId == "42-s2e3")
        #expect(home.featuredPosition(for: Self.harbor) == .resume(found))
        let plan = try await client.historyResumeSources(scoped: found)
        #expect(plan.entry.id == found.entry.id && !plan.canSaveProgress)
        let source = try #require(plan.choices.first)
        if mode == "macAliasAfterGrant" {
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveHistoryResume(source, selection: plan)
            }
        } else {
            let request = try await client.resolveHistoryResume(source, selection: plan)
            #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 947)
            #expect(request.serverResume(for: request.stream, episodeID: "42-s2e4") == nil)
            #expect(request.serverProgressCheckpoint == nil)
        }
        let probe = server.requests.first { $0.url?.lastPathComponent == "conditional-progress" }
        #expect(probe?.url?.query == "episodeId=s2e3")
        #expect(server.requests.filter { $0.httpMethod != "GET" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
        #expect(try await database.fetchWatchHistory().isEmpty)
    }

    private func searchTarget() throws -> YAWFExactSearchResumeTarget {
        try #require(YAWFExactSearchResumeTarget(spotlight: .init(id: "series-tmdb-42", type: .series,
            title: "Harbor House", year: 2025, tmdbId: 42), query: "Harbor House S02E03 [2025]"))
    }

    @Test func searchSelectsTheExactServerEpisodeWithoutReadingTheHistoryListOrDeviceCheckpoint() async throws {
        let server = HistoryServer()
        let (client, db) = try await server.client()
        let target = try searchTarget()
        try await db.saveWatchHistory(.init(id: "device", mediaId: target.key.media, episodeId: target.key.episode,
            title: "Harbor House", progress: 51, duration: 3600, watchedAt: .now, isCompleted: false))
        let access = try await client.catalogAccess()
        let found = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(found.entry.position == 1044 && found.entry.id == target.key)
        #expect(try await db.playbackTrackingAuthority() == found.privacyAuthority)
        #expect(server.paths == ["bootstrap", "session", "tmdb-42", "tmdb-42", "series-tmdb-42", "session"])

        let selection = try await client.historyResumeSources(entry: found.entry, authority: found.authority)
        #expect(selection.choices.count == 1)
        let request = try await client.resolveHistoryResume(#require(selection.choices.first), selection: selection)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 1044)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e4") == nil)
        #expect(request.playbackScope.admits(request.stream) && !request.playbackScope.tracksLocalViewing)
        #expect(try await db.fetchWatchHistory().map(\.progress) == [51])
        #expect(!server.paths.contains("history"))
        let scopedReads = server.requests.filter { $0.url?.lastPathComponent == "series-tmdb-42" }
        #expect(!scopedReads.isEmpty && scopedReads.allSatisfy { $0.url?.query == "episodeId=42-s2e3" })
        #expect(server.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
    }

    @Test func desktopCheckpointUsesItsExactKeyForSourceAdmission() async throws {
        let server = HistoryServer(mutation: "exactDesktopOnly")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try searchTarget()
        let checkpoint = try #require(try await client.exactSearchResume(target, catalogAccess: access))
        #expect(checkpoint.entry.id.media == "tmdb-42" && checkpoint.entry.id.episode == "42-s2e3" && checkpoint.entry.position == 947)
        let ready = try await client.historyResumeSources(entry: checkpoint.entry, authority: checkpoint.authority)
        let request = try await client.resolveHistoryResume(#require(ready.choices.first), selection: ready)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 947)
        let reads = server.requests.filter { $0.url?.lastPathComponent == "tmdb-42" }
        #expect(reads.filter { $0.url?.query == "episodeId=s2e3" }.count == 1)
        #expect(reads.filter { $0.url?.query == "episodeId=42-s2e3" }.count == reads.count - 1)
        #expect(!server.paths.contains("history"))
        #expect(server.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
    }

    @Test(arguments: ["exactDesktopNewer", "exactDesktopOlder", "exactDesktopCompleteNewer", "exactDesktopEqualConflicting"])
    func searchUsesTheNewestRecordEvenWhenItIsNotResumable(_ mutation: String) async throws {
        let server = HistoryServer(mutation: mutation)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try searchTarget()
        let checkpoint = try await client.exactSearchResume(target, catalogAccess: access)
        let expected: Double? = switch mutation {
        case "exactDesktopNewer": 947
        case "exactDesktopOlder": 1044
        default: nil
        }
        #expect(checkpoint?.entry.position == expected)
    }

    @Test(arguments: ["exactWrongEpisode", "exactWrongTitle", "exactProfileChange"])
    func searchRejectsWrongCheckpointOrChangedProfile(_ mutation: String) async throws {
        let server = HistoryServer(mutation: mutation)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try searchTarget()
        if mutation == "exactProfileChange" {
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.exactSearchResume(target, catalogAccess: access)
            }
        } else {
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.exactSearchResume(target, catalogAccess: access)
            }
        }
        #expect(server.paths == ["bootstrap", "session", "tmdb-42", "tmdb-42", "series-tmdb-42", "session"])
    }

    @Test(arguments: ["exactAbsent", "exactComplete"])
    func searchShowsNoResumeForAbsentOrCompletedEntry(_ mutation: String) async throws {
        let server = HistoryServer(mutation: mutation)
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        #expect(try await client.exactSearchResume(try searchTarget(), catalogAccess: access) == nil)
        #expect(!server.paths.contains("history"))
        #expect(server.requests.allSatisfy { $0.httpMethod == "GET" })
    }

    @Test func guestModeDoesNotAskTheServerForSearchHistory() async throws {
        let server = HistoryServer()
        let (client, db) = try await server.client()
        let guestSettings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await guestSettings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let access = try await client.catalogAccess()
        #expect(try await client.exactSearchResume(try searchTarget(), catalogAccess: access) == nil)
        #expect(server.requests.isEmpty)
    }

    @Test func aGuestModeCycleRetiresAnExactCheckpointAlreadyInFlight() async throws {
        let hold = ExactHistoryHold()
        let server = HistoryServer(onExactRead: { hold.waitForRelease() })
        let (client, db) = try await server.client()
        let access = try await client.catalogAccess()
        let target = try searchTarget()
        let reading = Task { try await client.exactSearchResume(target, catalogAccess: access) }
        defer { hold.release.signal(); reading.cancel() }
        let deadline = ContinuousClock.now + .seconds(3)
        while !hold.hasStarted, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        try #require(hold.hasStarted)
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        hold.release.signal()
        #expect(try await reading.value == nil)
        #expect(server.paths == ["bootstrap", "session", "tmdb-42", "tmdb-42", "series-tmdb-42", "session"])
    }

    @Test func searchRechecksTheServerPositionBeforeListingReadySources() async throws {
        let server = HistoryServer(mutation: "exactChangedPosition")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let exact = try #require(try await client.exactSearchResume(try searchTarget(), catalogAccess: access))
        await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
            try await client.historyResumeSources(entry: exact.entry, authority: exact.authority)
        }
        #expect(!server.paths.contains("resolve-ready") && !server.paths.contains("tt9912345"))
    }

    @Test func onlyTheCommittedCatalogReleaseCanRequestAResume() async throws {
        let server = HistoryServer()
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let movie = MediaPreview(id: "movie-tmdb-13", type: .movie, title: "Silver River", year: 2025, tmdbId: 13)
        #expect(YAWFExactSearchResumeTarget(spotlight: movie, query: "Silver River (1980)") == nil)
        #expect(YAWFExactSearchResumeTarget(spotlight: movie, query: "Silver River S02E03") == nil)
        let spoofed = MediaPreview(id: "movie-tmdb-14", type: .movie, title: movie.title, year: movie.year, tmdbId: 13)
        #expect(YAWFExactSearchResumeTarget(spotlight: spoofed, query: movie.title) == nil)
        let series = MediaPreview(id: "series-tmdb-42", type: .series, title: "Harbor House", tmdbId: 42)
        #expect(YAWFExactSearchResumeTarget(spotlight: series, query: series.title)?.selectsLastPlayedEpisode == true)
        #expect(YAWFExactSearchResumeTarget(spotlight: series, query: "Another Show") == nil)
        let movieTarget = try #require(YAWFExactSearchResumeTarget(spotlight: movie, query: "Silver River (2025)"))
        #expect(movieTarget.key.episode == nil)
        let found = try #require(try await client.exactSearchResume(movieTarget, catalogAccess: access))
        #expect(found.entry.id.media == "movie-tmdb-13" && found.entry.position == 879)
        #expect(server.requests.first(where: { $0.url?.lastPathComponent == "movie-tmdb-13" })?.url?.query == nil)
    }

    @Test @MainActor func searchReadySourcesRowUsesTheVerifiedServerPositionAtBothTextSizes() async throws {
        let server = HistoryServer()
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let result = try #require(try await client.exactSearchResume(try searchTarget(), catalogAccess: access))
        #expect(result.entry.detail == "S2 · E3" && result.entry.status == "Stopped at 17:24")
        #if canImport(UIKit)
        guard let destination = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] else { return }
        for (name, width, size) in [("standard", 660.0, DynamicTypeSize.large),
                                    ("largest", 400.0, DynamicTypeSize.accessibility5)] {
            let row = SearchServerResumeRow(entry: result.entry, findSources: {})
                .padding(12).frame(width: width)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
            let renderer = ImageRenderer(content: row)
            let picture = try #require(renderer.uiImage)
            #expect(picture.cgImage?.width == Int(width))
            let bytes = try #require(picture.pngData())
            try bytes.write(to: URL(fileURLWithPath: destination).appendingPathComponent("\(name).png"))
        }
        #endif
    }

    @Test(arguments: [false, true]) @MainActor
    func plainSeriesRowDistinguishesResumeFromEpisodeDetails(complete: Bool) async throws {
        let server = HistoryServer(mutation: complete ? "seriesFinished" : "seriesPartial")
        let (client, _) = try await server.client()
        let access = try await client.catalogAccess()
        let result = try #require(try await client.exactSearchResume(try plainSeriesTarget(), catalogAccess: access))
        #expect(result.entry.detail == (complete ? "S3 · E1" : "S2 · E3"))
        #expect(result.entry.status == (complete ? "Watched" : "Stopped at 15:47"))
        #if canImport(UIKit)
        guard let destination = ProcessInfo.processInfo.environment["VPSTUDIO_YAWF_SEARCH_RESUME_OUTPUT"] else { return }
        for (name, width, size) in [("standard", 660.0, DynamicTypeSize.large),
                                    ("largest", 400.0, DynamicTypeSize.accessibility5)] {
            let row = SearchServerResumeRow(entry: result.entry, findSources: {}, openEpisodeDetails: {})
                .padding(12).frame(width: width)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                .background(VPColor.abyss)
            let renderer = ImageRenderer(content: row)
            let picture = try #require(renderer.uiImage)
            #expect(picture.cgImage?.width == Int(width))
            let bytes = try #require(picture.pngData())
            let state = complete ? "watched" : "resume"
            try bytes.write(to: URL(fileURLWithPath: destination).appendingPathComponent("series-\(state)-\(name).png"))
        }
        #endif
    }

    @Test func recentHistoryUsesTheSameAuthenticatedViewerAndKeepsLocalHistorySeparate() async throws {
        let server = HistoryServer()
        let (client, db) = try await server.client()
        try await db.saveWatchHistory(.init(id: "only-local", mediaId: "local", title: "Local History",
            progress: 42, duration: 120, watchedAt: Date(), isCompleted: false))
        let history = try await client.viewingHistory()
        #expect(history.identity.displayName == "Evening Profile")
        #expect(history.entries.map(\.title) == ["Harbor House", "Silver River", "Unknown Run Time"])
        #expect(history.matching("harbor s2e3", filter: .inProgress).map(\.status) == ["Stopped at 17:24"])
        #expect(history.matching("", filter: .watched).map(\.title) == ["Silver River"])
        #expect(history.entries.last?.progressFraction == nil)
        #expect(history.entries.last?.status == "Stopped at 1:15:44")
        #expect(history.entries[1].progressFraction == nil)
        #expect(try await db.fetchWatchHistory().map(\.id) == ["only-local"])
        #expect(server.paths == ["bootstrap", "session", "history", "session"])
        let calls = server.requests
        #expect(calls.dropFirst().allSatisfy { request in
            request.httpMethod == "GET" && request.httpBody == nil
                && request.url?.host == "history.example.test"
                && request.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture"
                && request.value(forHTTPHeaderField: "Authorization") == nil
        })
        #expect(calls[2].url?.query == "limit=100")
    }

    @Test(arguments: ["profile", "account", "session", "role"])
    func authorityChangeDiscardsTheEntireResponse(_ changed: String) async throws {
        let server = HistoryServer(mutation: changed)
        let (client, _) = try await server.client()
        await #expect(throws: YAWFCatalogError.connectionChanged) { try await client.viewingHistory() }
        #expect(server.paths == ["bootstrap", "session", "history", "session"])
    }

    @Test func anAnonymousIdentityNeverRequestsHistory() async throws {
        let server = HistoryServer(mutation: "missingAuthority")
        let (client, _) = try await server.client()
        await #expect(throws: YAWFStreamError.invalidResponse) { try await client.viewingHistory() }
        #expect(server.paths == ["bootstrap", "session"])
    }

    @Test func deniedHistoryNeverRenewsTheSessionOrLoadsLocalHistory() async throws {
        let server = HistoryServer(mutation: "denied")
        let (client, _) = try await server.client()
        await #expect(throws: YAWFCatalogError.accessDenied) { try await client.viewingHistory() }
        #expect(server.paths == ["bootstrap", "session", "history"])
    }

    @Test func legacyPreviewsDoNotHideValidCheckpointsOrInventMetadata() async throws {
        let server = HistoryServer(mutation: "legacy")
        let (client, _) = try await server.client()
        let history = try await client.viewingHistory()
        #expect(history.entries.count == 3)
        #expect(history.entries.first?.title == "Harbor House")
        #expect(history.entries.first?.coordinate == EpisodePlaybackCoordinate(season: 2, episode: 3))
        #expect(history.entries.dropFirst().map(\.title) == ["Title unavailable", "Title unavailable"])
        #expect(history.entries.dropFirst().allSatisfy { $0.type == nil && $0.detail == nil })
        #expect(history.entries.last?.position == 4544)
    }

    @Test(arguments: ["duplicate", "negative", "invalidTime", "oversized"])
    func malformedRowsAreNotPublished(_ defect: String) async throws {
        let server = HistoryServer(mutation: defect)
        let (client, _) = try await server.client()
        await #expect(throws: YAWFStreamError.invalidResponse) { try await client.viewingHistory() }
    }

    @Test func selectedReadyEpisodeOpensAtTheServerPositionWithoutLocalTracking() async throws {
        let server = HistoryServer()
        let (client, _) = try await server.client()
        let history = try await client.viewingHistory()
        let row = try #require(history.entries.first)
        let plan = try await client.historyResumeSources(entry: row, authority: history.authority)
        #expect(plan.choices.count == 1)
        #expect(!plan.canSaveProgress)
        let choice = try #require(plan.choices.first)
        let request = try await client.resolveHistoryResume(choice, selection: plan)
        #expect(request.serverProgressCheckpoint == nil)
        #expect(request.episodeId == "42-s2e3")
        #expect(request.episodeDisplayTitle?.contains("Crossing") == true)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e3") == 1044)
        #expect(request.serverResume(for: request.stream, episodeID: "42-s2e4") == nil)
        #expect(!request.playbackScope.tracksLocalViewing && !request.playbackScope.allowsOnlineFeatures)
        #expect(request.playbackScope.admits(request.stream))
        #expect(request.stream.requestHeaders == nil)
        #expect(request.stream.recoveryContext?.reuseExistingTransferOnly == true)
        #expect(server.paths.filter { $0 == "series-tmdb-42" }.count == 3)
        #expect(server.paths.filter { $0 == "conditional-progress" }.count == 1)
        let grant = try #require(server.paths.firstIndex(of: "resolve-ready"))
        #expect(Array(server.paths.dropFirst(grant + 1)) == ["series-tmdb-42", "session"])
        let seriesRequests = server.requests.filter { $0.url?.lastPathComponent == "series-tmdb-42" }
        #expect(seriesRequests.allSatisfy { $0.url?.query == "episodeId=42-s2e3" })
        let mutations = server.requests.filter { $0.httpMethod == "POST" }
        #expect(mutations.map { $0.url?.lastPathComponent } == ["resolve-ready"])
        #expect(mutations.first?.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
        let archived = try JSONEncoder().encode(request)
        let restored = try JSONDecoder().decode(PlayerSessionRequest.self, from: archived)
        #expect(restored.serverResume(for: request.stream, episodeID: "42-s2e3") == nil)
    }

    @Test(arguments: ["saved", "conflict", "differentRuntime", "guest", "changedViewer", "expired", "badReceipt"])
    func closeSavesOnlyWithAnExactLiveServerRevision(_ outcome: String) async throws {
        let server = HistoryServer(mutation: outcome)
        let (client, db) = try await server.client()
        let history = try await client.viewingHistory()
        let row = try #require(history.entries.first)
        let plan = try await client.historyResumeSources(entry: row, authority: history.authority)
        #expect(plan.canSaveProgress)
        let request = try await client.resolveHistoryResume(#require(plan.choices.first), selection: plan)
        let checkpoint = try #require(request.serverProgressCheckpoint)
        let archive = try JSONEncoder().encode(request)
        #expect(try JSONDecoder().decode(PlayerSessionRequest.self, from: archive).serverProgressCheckpoint == nil)
        #expect(!String(decoding: archive, as: UTF8.self).contains(HistoryServer.revision))
        let sample = try #require(YAWFHistoryProgressSample(position: 1068.25, duration: 3600, startingAt: 1044))
        if outcome == "guest" {
            let guestSettings = SettingsManager(database: db, secretStore: TestSecretStore())
            try await guestSettings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        }
        let before = server.requests.count
        switch outcome {
        case "changedViewer":
            await #expect(throws: YAWFCatalogError.connectionChanged) {
                try await client.saveHistoryProgress(sample, checkpoint: checkpoint)
            }
        case "expired":
            await #expect(throws: YAWFCatalogError.sessionExpired) {
                try await client.saveHistoryProgress(sample, checkpoint: checkpoint)
            }
        case "badReceipt":
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.saveHistoryProgress(sample, checkpoint: checkpoint)
            }
        default:
            let expected: YAWFHistoryProgressFeedback = switch outcome {
            case "conflict": .conflict
            case "differentRuntime": .runtimeMismatch
            case "guest": .trackingDisabled
            default: .saved
            }
            #expect(try await client.saveHistoryProgress(sample, checkpoint: checkpoint) == expected)
        }
        let calls = server.requests.dropFirst(before)
        let shouldWrite = outcome != "guest" && outcome != "changedViewer"
        #expect(calls.map { $0.url?.lastPathComponent } == (shouldWrite ? ["session", "conditional-progress"]
            : outcome == "guest" ? [] : ["session"]))
        let writes = calls.filter { $0.httpMethod == "PUT" }
        #expect(writes.count == (shouldWrite ? 1 : 0))
        if shouldWrite {
            let wire = try #require(writes.first)
            #expect(wire.url?.absoluteString == "https://history.example.test/private/api/history/series-tmdb-42/conditional-progress?episodeId=42-s2e3")
            #expect(wire.value(forHTTPHeaderField: "Cookie") == "ds_session=fixture")
            #expect(wire.value(forHTTPHeaderField: "x-csrf-token") == "fixture-csrf")
            #expect(wire.value(forHTTPHeaderField: "Authorization") == nil)
        }
        #expect(!server.paths.contains("series-tmdb-42"))
        #expect(try await db.fetchWatchHistory().isEmpty)
    }

    @Test(arguments: ["invalidRevision", "changedRevision"])
    func revisionFailureNeverDowngradesToLegacyOrResolves(_ defect: String) async throws {
        let server = HistoryServer(mutation: defect)
        let (client, _) = try await server.client()
        let history = try await client.viewingHistory()
        let row = try #require(history.entries.first)
        if defect == "invalidRevision" {
            await #expect(throws: YAWFStreamError.invalidResponse) {
                try await client.historyResumeSources(entry: row, authority: history.authority)
            }
        } else {
            let plan = try await client.historyResumeSources(entry: row, authority: history.authority)
            let source = try #require(plan.choices.first)
            await #expect(throws: YAWFHistoryResumeError.checkpointChanged) {
                try await client.resolveHistoryResume(source, selection: plan)
            }
        }
        #expect(!server.paths.contains("series-tmdb-42"))
        #expect(!server.paths.contains("resolve-ready"))
    }

    @Test func unchangedOrIndeterminatePlaybackDoesNotBecomeAWrite() {
        #expect(YAWFHistoryProgressSample(position: 51.5, duration: 120, startingAt: 51) == nil)
        #expect(YAWFHistoryProgressSample(position: .nan, duration: 120, startingAt: 51) == nil)
        #expect(YAWFHistoryProgressSample(position: 10, duration: .infinity, startingAt: 51) == nil)
        #expect(YAWFHistoryProgressSample(position: 126, duration: 120, startingAt: 51)?.position == 120)
        #expect(YAWFHistoryProgressSample(position: 25.75, duration: 120, startingAt: 51)?.position == 25.75)
    }

    @Test func aChangedCheckpointOrMismatchedEpisodeNeverSearchesForASource() async throws {
        for defect in ["newPosition", "wrongEpisode", "resumeExpired"] {
            let server = HistoryServer(mutation: defect)
            let (client, _) = try await server.client()
            let history = try await client.viewingHistory()
            let row = try #require(history.entries.first)
            if defect == "resumeExpired" {
                await #expect(throws: YAWFCatalogError.sessionExpired) {
                    try await client.historyResumeSources(entry: row, authority: history.authority)
                }
            } else {
                await #expect(throws: defect == "newPosition" ? YAWFHistoryResumeError.checkpointChanged
                    : YAWFHistoryResumeError.missingEpisodeIdentity) {
                    try await client.historyResumeSources(entry: row, authority: history.authority)
                }
            }
            #expect(server.paths.filter { $0 == "bootstrap" }.count == 1)
            #expect(!server.paths.contains("tt9912345"))
            #expect(!server.requests.contains { $0.httpMethod == "POST" })
        }
    }

    @Test func anEvictedSourceIsNotRetriedAsATransferAndAChangedProfileCannotOpenTheGrant() async throws {
        for defect in ["evicted", "unsupportedReadyRoute", "changedGrant"] {
            let server = HistoryServer(mutation: defect)
            let (client, _) = try await server.client()
            let history = try await client.viewingHistory()
            let row = try #require(history.entries.first)
            let plan = try await client.historyResumeSources(entry: row, authority: history.authority)
            let source = try #require(plan.choices.first)
            if defect != "changedGrant" {
                await #expect(throws: defect == "evicted" ? YAWFHistoryResumeError.sourceUnavailable
                    : YAWFHistoryResumeError.readyRouteUnavailable) {
                    try await client.resolveHistoryResume(source, selection: plan)
                }
            } else {
                await #expect(throws: YAWFCatalogError.connectionChanged) {
                    try await client.resolveHistoryResume(source, selection: plan)
                }
            }
            #expect(server.requests.filter { $0.httpMethod == "POST" }.map { $0.url?.lastPathComponent } == ["resolve-ready"])
        }
    }
}

private final class ExactHistoryHold: @unchecked Sendable {
    private let lock = NSLock()
    private var started = false
    let release = DispatchSemaphore(value: 0)
    var hasStarted: Bool { lock.withLock { started } }

    func waitForRelease() {
        lock.withLock { started = true }
        _ = release.wait(timeout: .now() + 5)
    }
}

private final class HistoryServer: @unchecked Sendable {
    static let revision = String(repeating: "a", count: 64)
    private let lock = NSLock()
    private let mutation: String?
    private let onExactRead: (@Sendable () -> Void)?
    private let onGuideRead: (@Sendable () -> Void)?
    private let onHomeRead: (@Sendable () -> Void)?
    private let onRenewalGrant: (@Sendable () -> Void)?
    private let localVideoBase: String?
    private var calls: [URLRequest] = []
    private var grants: [Data] = []
    var requests: [URLRequest] { lock.withLock { calls } }
    var readyGrantBodies: [Data] { lock.withLock { grants } }
    var paths: [String] { requests.compactMap { $0.url?.lastPathComponent } }

    init(mutation: String? = nil, onExactRead: (@Sendable () -> Void)? = nil,
         onGuideRead: (@Sendable () -> Void)? = nil, onHomeRead: (@Sendable () -> Void)? = nil,
         localVideoBase: String? = nil, onRenewalGrant: (@Sendable () -> Void)? = nil) {
        self.mutation = mutation
        self.onExactRead = onExactRead
        self.onGuideRead = onGuideRead
        self.onHomeRead = onHomeRead
        self.localVideoBase = localVideoBase
        self.onRenewalGrant = onRenewalGrant
    }

    func client() async throws -> (YAWFStreamClient, DatabaseManager) {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        try await settings.setString(key: SettingsKeys.yawfStreamBaseURL, value: localVideoBase ?? "https://history.example.test/private")
        if localVideoBase != nil { try await settings.setBool(key: SettingsKeys.yawfStreamAllowInsecureHTTP, value: true) }
        let session = URLProtocolHarness.makeSession(handler: response)
        return (YAWFStreamClient(settingsManager: settings, session: session), db)
    }

    private func response(_ request: URLRequest) throws -> (HTTPURLResponse, Data) {
        try lock.withLock {
            calls.append(request)
            let url = try #require(request.url)
            var headers = ["Content-Type": "application/json"]
            var status = 200
            let body: [String: Any]
            switch url.path {
            case "/private/api/bootstrap":
                headers["Set-Cookie"] = "ds_session=fixture; Path=/private; Secure; HttpOnly"
                body = ["session": [:], "csrfToken": "fixture-csrf", "setupRequired": false]
            case "/private/api/auth/session":
                let after = calls.contains { $0.url?.lastPathComponent == "history" }
                var identity = ["username": "owner", "displayName": "Evening Profile", "role": "owner",
                    "userId": "account-one", "sessionId": "session-one", "profileId": "profile-one"]
                if mutation == "missingAuthority" { identity.removeValue(forKey: "sessionId") }
                if after {
                    switch mutation {
                    case "profile": identity["profileId"] = "profile-two"
                    case "account": identity["userId"] = "account-two"
                    case "session": identity["sessionId"] = "session-two"
                    case "role": identity["role"] = "restricted"
                    default: break
                    }
                }
                if mutation == "changedGrant", calls.contains(where: { $0.url?.lastPathComponent == "resolve-ready" }) {
                    identity["profileId"] = "profile-two"
                }
                if mutation == "exactProfileChange", calls.contains(where: { $0.url?.lastPathComponent == "series-tmdb-42" }) {
                    identity["profileId"] = "profile-two"
                }
                if mutation == "seriesChangedViewer", calls.contains(where: { $0.url?.lastPathComponent == "entries" }) {
                    identity["profileId"] = "profile-two"
                }
                if mutation == "nextViewerChanged", calls.contains(where: { $0.url?.lastPathComponent == "episodes" }) {
                    identity["profileId"] = "profile-two"
                }
                if calls.filter({ $0.url?.lastPathComponent == "history" }).count == 2 {
                    if mutation == "homeShelfRefresh-changedViewer" { identity["profileId"] = "profile-two" }
                    if mutation == "homeShelfRefresh-noIdentity" { identity.removeValue(forKey: "sessionId") }
                }
                if mutation == "seriesViewerChangesAfterPublishing",
                   calls.filter({ $0.url?.lastPathComponent == "session" }).count >= 3 {
                    identity["profileId"] = "profile-two"
                }
                if mutation == "changedViewer", calls.filter({ $0.url?.lastPathComponent == "resolve-ready" }).count == 1,
                   let grantIndex = calls.firstIndex(where: { $0.url?.lastPathComponent == "resolve-ready" }),
                   calls.dropFirst(grantIndex + 1).filter({ $0.url?.lastPathComponent == "session" }).count > 1 {
                    identity["profileId"] = "profile-two"
                }
                if mutation == "renewChangedViewer", calls.filter({ $0.url?.lastPathComponent == "resolve-ready" }).count == 2 {
                    identity["profileId"] = "profile-two"
                }
                if let mutation, mutation.hasPrefix("nextHome") || mutation == "featuredOtherSeries" {
                    let opening = calls.filter { $0.url?.lastPathComponent == "history" }.count > 1
                    var session = identity as [String: Any]
                    if !opening || mutation != "nextHomeUnknownRules" {
                        session["isKid"] = opening && mutation == "nextHomeBecameKid"
                    }
                    if opening && mutation == "nextHomeMaturityLimit" { session["maturityMax"] = "PG" }
                    body = ["session": session]
                } else if let mutation, mutation.hasPrefix("homeBrowseGuide-") {
                    let opening = calls.filter { $0.url?.lastPathComponent == "session" }.count >= 3
                    if opening && mutation == "homeBrowseGuide-replacement" { identity["profileId"] = "profile-two" }
                    var session = identity as [String: Any]
                    session["isKid"] = opening && mutation == "homeBrowseGuide-kid"
                    body = ["session": session]
                } else {
                    body = ["session": identity]
                }
            case "/private/api/history":
                onHomeRead?()
                let refreshCount = calls.filter { $0.url?.lastPathComponent == "history" }.count
                if mutation?.hasPrefix("homeShelfRefresh-") == true, refreshCount == 2 {
                    status = mutation == "homeShelfRefresh-denied" ? 403 : 503
                    body = ["error": "Server history temporarily unavailable"]
                    break
                }
                if mutation == "denied" {
                    status = 403
                    body = ["error": "Profile no longer has access"]
                } else {
                    var rows: [[String: Any]] = [
                        item("series-tmdb-42", "42-s2e3", "Harbor House", 1044, 3600),
                        item("movie-13", nil, "Silver River", 5200, 5200, completed: true),
                        item("movie-12", nil, "Unknown Run Time", 4544, nil),
                    ]
                    switch mutation {
                    case "homeShelfRefresh-sameViewer" where refreshCount > 2:
                        rows[0]["progressSeconds"] = 1126
                    case "duplicate": rows.append(rows[0])
                    case "negative": rows[0]["progressSeconds"] = -1
                    case "invalidTime": rows[0]["lastWatched"] = "yesterday"
                    case "oversized": rows = (0...100).map { item("movie-\($0)", nil, "Fixture", 1, nil) }
                    case "legacy":
                        rows[0]["preview"] = ["title": "Harbor House"]
                        rows[1]["preview"] = NSNull()
                        rows[2]["preview"] = 42
                    case "postGrantLegacyPosition":
                        if calls.contains(where: { $0.url?.lastPathComponent == "resolve-ready" }) {
                            rows[0]["progressSeconds"] = 1048
                        }
                    case "featuredOtherSeries":
                        rows = [seriesRow("tmdb-42", "42-s2e3", position: 3600, order: 42, completed: true),
                                seriesRow("tmdb-43", "43-s7e4", position: 3600, order: 43, completed: true)]
                    case "macEpisode", "macAliasAfterGrant":
                        rows.append(seriesRow("tmdb-42", "s2e3", position: 947, order: 43))
                    case "featuredBeyondShelf":
                        rows = [item("tmdb-42", "42-s3e7", "Harbor House", 1044, nil),
                                seriesRow("series-tmdb-42", "42-s2e7", position: 200, order: 41),
                                seriesRow("tmdb-42", "42-s4e1", position: 0, order: 45)]
                        for id in 1...9 {
                            var movie = item("movie-tmdb-\(id)", nil, "Movie", 300, 900)
                            movie["lastWatched"] = "2026-11-21T10:42:12.150Z"
                            rows.append(movie)
                        }
                    case "featuredTie", "featuredNeighbor":
                        let tied = mutation == "featuredTie"
                        rows.append(seriesRow("tmdb-42", tied ? "42-s3e4" : "43-s3e4", position: 600, order: tied ? 42 : 43))
                    case "homeAliasRefresh":
                        let updated = calls.filter { $0.url?.lastPathComponent == "history" }.count > 1
                        let mac = seriesRow("tmdb-42", "42-s2e3", position: updated ? 1048 : 720, order: updated ? 43 : 40)
                        var device = rows[0]
                        device["preview"] = ["title": "Harbor House", "backdropPath": "/harbor-wide.jpg"]
                        var movie = item("tmdb-42", nil, "Same numeric ID, different movie", 900, 5400)
                        movie["lastWatched"] = "2026-11-20T10:45:12.150Z"
                        rows = [mac, movie, device, seriesRow("series-tmdb-42", "42-s2e4", position: 800, order: 41)]
                    case "homeProgress", "homeRender", "homeCompleted", "homeConflict", "homeReset":
                        var exact = rows[0]
                        exact["preview"] = ["type": "series", "title": "Harbor House",
                            "backdropPath": mutation == "homeRender" ? "/fixture-home-render.jpg" : "/harbor-wide.jpg",
                            "posterPath": "https://invalid.example.test/access"]
                        var alias = item("tmdb-42", "42-s2e3", "Harbor House",
                            mutation == "homeReset" ? 0 : 720, 3600, completed: mutation == "homeCompleted")
                        switch mutation {
                        case "homeCompleted", "homeReset": alias["lastWatched"] = "2026-11-21T10:42:12.150Z"
                        case "homeConflict": alias["lastWatched"] = exact["lastWatched"]
                        default: alias["lastWatched"] = "2026-11-19T10:42:12.150Z"
                        }
                        rows = [alias, rows[1], exact]
                    case let mode? where mode.hasPrefix("nextHome"):
                        let homeReads = calls.filter { $0.url?.lastPathComponent == "history" }.count
                        let second = homeReads > 1
                        rows = [seriesRow("series-tmdb-42", "42-s2e3", position: 3600, order: 42, completed: true)]
                        if mode == "nextHomeProgress" || (mode == "nextHomeStaleTap" && second) {
                            rows.append(seriesRow("tmdb-42", "42-s2e4", position: 800, order: 43))
                        } else if mode == "nextHomeConflict" {
                            rows.append(seriesRow("tmdb-42", "42-s2e3", position: 700, order: 42))
                        } else {
                            // Opening Details without playing cannot defeat a finished episode.
                            rows.append(seriesRow("tmdb-42", "42-s2e4", position: 0, order: 43))
                        }
                        if mode == "nextHomeRetry" { rows.append(item("movie-tmdb-13", nil, "Silver River", 879, 5400)) }
                        if mode.hasPrefix("nextHomeParallel") {
                            rows.append(seriesRow("tmdb-42", "42-s2e2", position: 253, order: 36))
                            rows.append(seriesRow("series-tmdb-42", "42-s2e2", position: second ? 617 : 604, order: 37))
                            for index in 1...9 {
                                var movie = item("movie-tmdb-\(90 + index)", nil, "Other Title \(index)", 237, 5400)
                                movie["lastWatched"] = "2026-11-19T10:42:12.150Z"
                                rows.append(movie)
                            }
                            if homeReads > 2 {
                                rows.removeAll { $0["episodeId"] as? String == "42-s2e4" }
                                rows.append(seriesRow("tmdb-42", "42-s2e4", position: 900,
                                    order: mode == "nextHomeParallelOlderNext" ? 40 : 43))
                            }
                        }
                    default: break
                    }
                    body = ["items": rows]
                }
            case "/private/api/history/tmdb-42/entries":
                if mutation == "nextSearchRetry", calls.filter({ $0.url?.path == url.path }).count == 1 {
                    status = 503
                    body = ["error": "Temporary history failure"]
                    break
                }
                if mutation == "seriesOldServer" { status = 404; body = ["error": "Unsupported route"] }
                else { body = ["items": titleRows(mediaID: "tmdb-42")] }
            case "/private/api/history/series-tmdb-42/entries":
                onExactRead?()
                body = ["items": titleRows(mediaID: "series-tmdb-42")]
            case "/private/api/history/tmdb-42":
                if url.query?.hasPrefix("episodeId=s") == true {
                    if mutation == "nextHomePlayedOnMac", url.query == "episodeId=s2e4" {
                        body = ["item": seriesRow("tmdb-42", "s2e4", position: 741, order: 30)]
                    } else if mutation == "macEpisode" || mutation == "macAliasAfterGrant" || mutation == "macWrongReply" {
                        body = ["item": seriesRow("tmdb-42", mutation == "macWrongReply" ? "42-s2e3" : "s2e3",
                                                position: 947, order: 43)]
                    } else {
                        body = ["item": NSNull()]
                    }
                    break
                }
                if mutation == "macAliasAfterGrant", calls.contains(where: { $0.url?.lastPathComponent == "resolve-ready" }) {
                    body = ["item": seriesRow("tmdb-42", "42-s2e3", position: 1020, order: 44)]
                    break
                }
                if mutation?.hasPrefix("nextHome") == true {
                    let callsForKey = calls.filter { $0.url == url }.count
                    if mutation == "nextHomeRetry", callsForKey == 2 {
                        status = 503
                        body = ["error": "Temporary position check failure"]
                        break
                    }
                    body = ["item": mutation == "nextHomePlayed"
                        ? seriesRow("tmdb-42", "42-s2e4", position: 3600, order: 30, completed: true) as Any : NSNull()]
                    break
                }
                if mutation == "homeAliasRefresh" {
                    body = ["item": seriesRow("tmdb-42", "42-s2e3", position: 1048, order: 43)]
                    break
                }
                if let mutation, mutation.hasPrefix("alias") {
                    let newer = mutation == "aliasBeforeSources" || mutation == "aliasCompletion"
                        || (mutation == "aliasBeforeGrant" && calls.contains { $0.url?.lastPathComponent == "tt9912345" })
                        || (mutation == "aliasAfterGrant" && calls.contains { $0.url?.lastPathComponent == "resolve-ready" })
                    let completed = mutation == "aliasCompletion"
                    body = ["item": seriesRow("tmdb-42", "42-s2e3",
                        position: completed ? 3600 : newer || mutation == "aliasTie" ? 1048 : 720,
                        order: newer ? 43 : mutation == "aliasTie" ? 42 : 41, completed: completed)]
                    break
                }
                if mutation == "seriesPartial" {
                    body = ["item": seriesRow("tmdb-42", "42-s2e3", position: 947, order: 31)]
                    break
                }
                if let mutation, mutation.hasPrefix("exactDesktop") {
                    var row = item("tmdb-42", "42-s2e3", "Harbor House", 947, 3600,
                                   completed: mutation == "exactDesktopCompleteNewer")
                    if mutation != "exactDesktopEqualConflicting" {
                        row["lastWatched"] = mutation == "exactDesktopOlder"
                            ? "2026-11-20T10:41:12.150Z" : "2026-11-20T10:43:12.150Z"
                    }
                    body = ["item": row]
                } else {
                    body = ["item": NSNull()]
                }
            case "/private/api/history/tmdb-13":
                // Real movie and series TMDB numeric IDs can overlap.
                var overlap = item("tmdb-13", nil, "A Different Series", 999, 5400)
                overlap["preview"] = ["title": "A Different Series", "type": "series"]
                body = ["item": overlap]
            case "/private/api/history/series-tmdb-42":
                if mutation?.hasPrefix("nextHome") == true {
                    body = ["item": NSNull()]
                    break
                }
                onExactRead?()
                if mutation == "resumeExpired" { status = 401 }
                let exactReads = calls.filter { $0.url?.lastPathComponent == "series-tmdb-42" }.count
                let expanded = mutation == "newPosition" || (mutation == "exactChangedPosition" && exactReads > 1)
                    || (mutation == "postGrantLegacyPosition" && calls.contains { $0.url?.lastPathComponent == "resolve-ready" })
                let row = item(mutation == "exactWrongTitle" ? "series-tmdb-43" : "series-tmdb-42",
                               mutation == "exactWrongEpisode" ? "42-s2e4" : "42-s2e3", "Harbor House",
                               expanded ? 1048 : 1044, 3600, completed: mutation == "exactComplete")
                body = ["item": mutation == "exactAbsent" || mutation == "exactDesktopOnly" ? NSNull() as Any : row]
            case "/private/api/history/movie-tmdb-13":
                body = ["item": item("movie-tmdb-13", nil, "Silver River", 879, 5400)]
            case "/private/api/history/series-tmdb-42/conditional-progress":
                guard let mutation, ["saved", "conflict", "differentRuntime", "guest", "changedViewer",
                                     "expired", "badReceipt", "invalidRevision", "changedRevision", "postGrantRevision",
                                     "postGrantConditionalVanished", "renewReady"].contains(mutation)
                else {
                    status = 404
                    body = ["error": "Unsupported route"]
                    break
                }
                if request.httpMethod == "PUT" {
                    status = switch mutation {
                    case "conflict": 409
                    case "differentRuntime": 422
                    case "expired": 401
                    default: 200
                    }
                    body = ["saved": true, "progressSeconds": mutation == "badReceipt" ? 51 : 1068.25,
                            "durationSeconds": 3600]
                } else {
                    let reads = calls.filter { $0.url?.lastPathComponent == "conditional-progress" }.count
                    let grantWasSent = calls.contains { $0.url?.lastPathComponent == "resolve-ready" }
                    if mutation == "postGrantConditionalVanished", grantWasSent { status = 404 }
                    let replacedAfterGrant = mutation == "postGrantRevision" && grantWasSent
                    let revision = mutation == "invalidRevision" ? "bad" : (mutation == "changedRevision" && reads > 1) || replacedAfterGrant
                        ? String(repeating: "b", count: 64) : Self.revision
                    body = ["item": item("series-tmdb-42", "42-s2e3", "Harbor House", 1044, 3600), "revision": revision]
                }
            case "/private/api/media/detail":
                body = ["item": ["id": "tt9912345", "type": "series", "title": "Harbor House", "tmdbId": 42]]
            case "/private/api/media/episodes":
                onGuideRead?()
                if mutation == "nextHomeRetry" || mutation == "nextSearchRetry",
                   calls.filter({ $0.url?.path == url.path }).count == 1 {
                    status = 503
                    body = ["error": "Temporary guide failure"]
                    break
                }
                if let mutation, mutation.hasPrefix("next") {
                    let season = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?
                        .first(where: { $0.name == "season" }).flatMap { $0.value }.flatMap(Int.init)
                    body = ["episodes": guideRows(season: season ?? 0, scenario: mutation)]
                } else {
                    body = ["episodes": [["id": "42-s2e3", "mediaId": mutation == "wrongEpisode" ? "tmdb-43" : "tmdb-42",
                         "seasonNumber": 2, "episodeNumber": 3, "title": "Crossing"]]]
                }
            case "/private/api/media/seasons":
                body = ["seasons": [
                    ["id": 42_02, "seasonNumber": 2, "name": "Season 2", "episodeCount": mutation == "nextUnknownFinale" ? 0 : 3],
                    ["id": 42_03, "seasonNumber": mutation == "nextMissingSeason" ? 4 : 3, "name": "Following season", "episodeCount": 5],
                ]]
            case "/private/api/streams/tt9912345":
                var rows: [[String: Any]] = [
                    ["cacheStatus": "cached", "readyOn": "torbox", "result": [
                        "infoHash": String(repeating: "a", count: 40), "title": "Harbor House S02E03 1080p AVC"]],
                    ["cacheStatus": "not_cached", "result": [
                        "infoHash": String(repeating: "b", count: 40), "title": "Harbor House other release"]]]
                if mutation == "resumeSourceEpisodeDecoys" {
                    for (hash, title) in [("c", "Harbor House S02E04 1080p AVC"), ("d", "Harbor House S02E02-E03 1080p AVC")] {
                        rows.append(["cacheStatus": "cached", "readyOn": "torbox",
                            "result": ["infoHash": String(repeating: hash, count: 40), "title": title]])
                    }
                }
                body = ["readyPlaybackProviders": ["torbox"], "rows": rows]
            case "/private/api/streams/resolve-ready":
                if mutation == "evicted" { status = 409 }
                if mutation == "unsupportedReadyRoute" { status = 404 }
                let secondGrant = calls.filter { $0.url?.lastPathComponent == "resolve-ready" }.count == 2
                if secondGrant { onRenewalGrant?() }
                let renewalFixture = mutation?.hasPrefix("renew") == true
                if renewalFixture {
                    if let bytes = request.httpBody {
                        grants.append(bytes)
                    } else if let stream = request.httpBodyStream {
                        stream.open()
                        defer { stream.close() }
                        var buffer = [UInt8](repeating: 0, count: 1_024)
                        let count = stream.read(&buffer, maxLength: buffer.count)
                        try #require(count > 0 && count < buffer.count)
                        grants.append(Data(buffer.prefix(count)))
                    }
                }
                if secondGrant && mutation == "renewEvicted" { status = 409 }
                let id = localVideoBase != nil ? (secondGrant ? "updated-position" : "old-position")
                    : (renewalFixture && secondGrant && mutation != "renewSameURL" ? "renewed" : "fixture")
                var stream: [String: Any] = ["streamURL": "/private/api/stream/\(id)",
                    "fileName": secondGrant && mutation == "renewChangedCut" ? "Other cut S02E03.mp4" : "Harbor House S02E03.mp4",
                    "debridService": secondGrant && mutation == "renewChangedProvider" ? "real_debrid" : "torbox",
                    "playbackAuthorization": "Bearer \(String(repeating: "g", count: 40))"]
                if renewalFixture { stream["sizeBytes"] = secondGrant && mutation == "renewChangedLength" ? 120_365 : 120_364 }
                body = ["stream": stream]
            default:
                status = 404
                body = ["error": "Unexpected path"]
            }
            return (try #require(HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: headers)),
                try JSONSerialization.data(withJSONObject: body))
        }
    }

    private func titleRows(mediaID: String) -> [[String: Any]] {
        if mutation?.hasPrefix("next") == true {
            return mediaID == "tmdb-42" ? [seriesRow(mediaID, "42-s2e3", position: 3600, order: 31, completed: true)] : []
        }
        if mutation == "seriesOversize", mediaID == "tmdb-42" {
            return (1...5_001).map { seriesRow(mediaID, "42-s1e\($0)", position: 1, order: 11) }
        }
        if mutation == "seriesForeignTitle", mediaID == "tmdb-42" {
            return [seriesRow("tmdb-43", "43-s2e3", position: 900, order: 55)]
        }
        if mutation == "seriesViewedOnly" { return [seriesRow(mediaID, "42-s2e4", position: 0, order: 51)] }
        if mediaID == "tmdb-42" {
            // No assumption about sort order or the Library's 100-row window.
            let older = (1...105).map {
                seriesRow(mediaID, "42-s1e\($0)", position: 45, order: 11)
            }
            let last = seriesRow(mediaID, "42-s2e3", position: 947, order: 31)
            return older + (mutation == "seriesDuplicate" ? [last, last] : [last])
        }
        let viewed = seriesRow(mediaID, "42-s2e4", position: 0, order: 51)
        let oldCopy = seriesRow(mediaID, "42-s2e3", position: 760, order: 21)
        let newest: [String: Any]? = switch mutation {
        case "seriesFinished": seriesRow(mediaID, "42-s3e1", position: 3600, order: 45, completed: true)
        case "seriesReset": seriesRow(mediaID, "42-s2e3", position: 0, order: 45)
        case "seriesEqualEpisodes": seriesRow(mediaID, "42-s3e1", position: 65, order: 31)
        case "seriesConflictingCopies": seriesRow(mediaID, "42-s2e3", position: 650, order: 31)
        case "seriesUnknownNewest": seriesRow(mediaID, "not-a-catalog-episode", position: 650, order: 45)
        default: nil
        }
        return [viewed, newest ?? oldCopy]
    }

    private func guideRows(season: Int, scenario: String) -> [[String: Any]] {
        func row(_ episode: Int, date: String? = "2026-11-20", titleID: Int = 42) -> [String: Any] {
            var value: [String: Any] = ["id": "\(titleID)-s\(season)e\(episode)", "mediaId": "tmdb-\(titleID)",
                 "seasonNumber": season, "episodeNumber": episode, "title": "The Crossing"]
            if let date { value["airDate"] = date }
            return value
        }
        if season == 3 { return [row(scenario == "nextMissingOpener" ? 2 : 1)] }
        guard season == 2 else { return [] }
        let current = [row(1), row(2), row(3)]
        switch scenario {
        case "nextBoundary", "nextMissingSeason", "nextMissingOpener", "nextUnknownFinale", "nextHomeBoundary": return current
        case "nextGap": return current + [row(5)]
        case "nextFuture", "nextHomeFuture": return current + [row(4, date: "2026-12-20")]
        case "nextMissingDate": return current + [row(4, date: nil)]
        case "nextDuplicate": return current + [row(4), row(4)]
        case "nextWrongTitle": return current + [row(4, titleID: 43)]
        default: return current + [row(4)]
        }
    }

    private func seriesRow(_ id: String, _ episode: String, position: Double, order: Int,
                           completed: Bool = false) -> [String: Any] {
        var row = item(id, episode, "Harbor House", position, 3600, completed: completed)
        row["lastWatched"] = "2026-11-20T10:\(String(format: "%02d", order)):12.150Z"
        return row
    }

    private func item(_ id: String, _ episode: String?, _ title: String, _ progress: Double, _ duration: Double?,
                      completed: Bool = false) -> [String: Any] {
        ["mediaId": id, "episodeId": episode as Any? ?? NSNull(), "progressSeconds": progress,
         "durationSeconds": duration as Any? ?? NSNull(), "completed": completed, "lastWatched": "2026-11-20T10:42:12.150Z",
         "preview": ["id": id, "title": title, "type": episode == nil ? "movie" : "series", "year": 2025]]
    }
}
