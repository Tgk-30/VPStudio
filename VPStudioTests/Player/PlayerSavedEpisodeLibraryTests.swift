import Foundation
import Testing
#if os(visionOS)
import AVFoundation
import CoreVideo
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("In-player saved episodes")
@MainActor
struct PlayerSavedEpisodeLibraryTests {
    private let series = "series-omdb-tt12456789"
    private let legacy = "series-tmdb-71234"
    private let opaque = "episode-omdb-tt9988776"

    @Test func nextEpisodeRecoveryOnlyOffersActionsTheCurrentScopeCanPerform() {
        #expect(PlayerNextEpisodeRecoveryAction(scope: .standard, hasPlayerSession: true, canBrowseEpisodes: true) == .sources)
        #expect(PlayerNextEpisodeRecoveryAction(scope: .standard, hasPlayerSession: false, canBrowseEpisodes: true) == nil)
        #expect(PlayerNextEpisodeRecoveryAction(scope: .downloadsOnly, hasPlayerSession: true, canBrowseEpisodes: true) == .downloads)
        #expect(PlayerNextEpisodeRecoveryAction(scope: .downloadsOnly, hasPlayerSession: true, canBrowseEpisodes: false) == nil)
    }

    @Test func savedShelfUsesVerifiedFilesForThisSeriesWithoutMetadataOrTransfers() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.database.saveMediaItem(MediaItem(id: series, type: .series, title: "Night Shift", tmdbId: 71234))
        try await fixture.database.saveEpisodes([
            Episode(id: opaque, mediaId: series, seasonNumber: 2, episodeNumber: 3, title: "Late Shift"),
            Episode(id: "foreign-opaque", mediaId: "series-tmdb-71235", seasonNumber: 3, episodeNumber: 8)
        ])
        _ = try await fixture.save("s1", mediaID: legacy, episodeID: "s1e3", season: 1, episode: 3)
        let expected = try await fixture.save("s2", mediaID: series, episodeID: opaque, season: nil, episode: nil)
        _ = try await fixture.save("other-release", mediaID: legacy, episodeID: "s2e3", season: 2, episode: 3)
        _ = try await fixture.save("foreign", mediaID: "series-tmdb-71235", episodeID: "s1e3", season: 1, episode: 3)
        _ = try await fixture.save("movie", mediaID: "movie-tmdb-71234", episodeID: "s1e3", season: 1, episode: 3,
            mediaType: "movie")
        _ = try await fixture.save("unplaced", mediaID: series, episodeID: "unknown-opaque", season: 2, episode: 4)
        _ = try await fixture.save("opaque-foreign-cache", mediaID: series, episodeID: "foreign-opaque", season: 3, episode: 8)
        _ = try await fixture.save("conflict", mediaID: series, episodeID: "s2e6", season: 1, episode: 6)
        _ = try await fixture.save("unfinished", mediaID: series, episodeID: "s2e9", season: 2, episode: 9,
            status: .downloading)
        let gone = try await fixture.save("missing", mediaID: series, episodeID: "s2e7", season: 2, episode: 7)
        try FileManager.default.removeItem(at: gone)
        try await fixture.database.saveWatchHistory(WatchHistory(id: "progress", mediaId: legacy,
            episodeId: "s2e3", title: "Night Shift", progress: 87.5, duration: 200, watchedAt: .now, isCompleted: false))
        try await fixture.database.saveWatchHistory(WatchHistory(id: "other-season", mediaId: legacy,
            episodeId: "s1e3", title: "Night Shift", progress: 30, duration: 200, watchedAt: .now, isCompleted: false))

        let shelf = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true)
        #expect(shelf.seasons.map(\.id) == [1, 2])
        #expect(shelf.seasons[0].files.map(\.id) == ["s1"])
        #expect(Set(shelf.seasons[1].files.map(\.id)) == ["s2", "other-release"])
        #expect(shelf.unplacedCount == 3)
        #expect(shelf.history?[opaque]?.progress == 87.5)
        #expect(shelf.history?["s1e3"]?.progress == 30)
        let row = try #require(shelf.seasons[1].files.first { $0.id == "s2" })
        #expect(row.episode.displayTitle == "S02E03 - Late Shift")
        let playback = try await fixture.app.openPlayerSavedEpisode(row, mediaID: series)
        let stream = playback.stream
        #expect(playback.resume == nil)
        #expect(stream.streamURL == expected && stream.debridService == "local")
        #expect(PlayerEpisodeWorkspace.initial(for: stream) == .downloads)
        #expect(fixture.app.activePlayerSession == nil)
        let guestShelf = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        #expect(guestShelf.history == [:])
    }

    @Test func findingADownloadAcrossSeasonsKeepsBothCutsButOnlyResumesTheBookmarkedFile() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.database.saveMediaItem(MediaItem(id: series, type: .series, title: "Night Shift"))
        let episode = Episode(id: opaque, mediaId: series, seasonNumber: 3, episodeNumber: 3, title: "Láté Shift")
        try await fixture.database.saveEpisodes([episode])
        for number in 1...24 {
            _ = try await fixture.save("early-\(number)", mediaID: series, episodeID: "s1e\(number)",
                season: 1, episode: number)
        }
        let media = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/")
        let exact = try await fixture.save("Festival Cut", mediaID: series, episodeID: opaque, season: 3, episode: 3,
            mediaBytes: Data(contentsOf: media.appendingPathComponent("ForegroundResumeSilent.mp4")))
        _ = try await fixture.save("Broadcast Cut", mediaID: series, episodeID: "s3e3", season: 3, episode: 3,
            mediaBytes: Data(contentsOf: media.appendingPathComponent("WatchTogetherSilent.mp4")))
        let inventory = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let festival = try #require(inventory.seasons.flatMap(\.files).first { $0.id == "Festival Cut" })
        let checkpoint = WatchHistory(id: "later-season", mediaId: series, episodeId: opaque, title: "Night Shift",
            progress: 14.5, duration: 36, downloadedCopyFingerprint: try #require(festival.downloadedCopyFingerprint),
            watchedAt: .now, isCompleted: false)
        try await fixture.database.saveWatchHistory(checkpoint)
        let library = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true)
        let content = PlayerSavedEpisodesModel.Content(library: library, progress: .confirmed)
        let matches = library.matchingSeasons(.init("S03E03"))
        #expect(matches.map(\.id) == [3])
        #expect(PlayerSavedEpisodeLibrary.matchingEpisodeCount(in: matches) == 1)
        let files = matches.flatMap(\.files)
        #expect(files.map(\.id) == ["Broadcast Cut", "Festival Cut"])
        #expect(library.matchingSeasons(.init("late shift")).flatMap(\.files).contains(festival))
        #expect(library.matchingSeasons(.init("Episode 3")).map(\.id) == [1, 3])
        #expect(library.matchingSeasons(.init("S02E03")).isEmpty)
        #expect(library.matchingSeasons(.init("")).flatMap(\.files).count == 26)
        let chosen = try #require(files.first { $0.id == festival.id })
        let other = try #require(files.first { $0.id != festival.id })
        let saved = try #require(content.resumableHistory(for: chosen, mediaID: series))
        #expect(content.resumableHistory(for: other, mediaID: series) == nil)
        let opened = try await fixture.app.openPlayerSavedEpisode(chosen, mediaID: series, resuming: saved)
        #expect(opened.stream.streamURL == exact)
        let position = try #require(opened.resume?.position(for: opened.stream, episodeID: opaque))
        #expect(position == 14.5)
        #expect(fixture.app.activePlayerSession == nil)
        #expect(try await fixture.database.fetchDownloadTasks().count == 26)

        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_EPISODES_RENDER"] {
            try await captureSavedSearchResume(stream: opened.stream, position: position, output: output)
            try renderSavedFinder(files, content: content, output: output)
        }
        #endif
    }

    @Test func onlyTheExactDownloadedCutIsPlayingAndAnotherCutStartsIndependently() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let media = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/")
        let episode = Episode(id: opaque, mediaId: series, seasonNumber: 3, episodeNumber: 3, title: "Late Shift")
        try await fixture.database.saveEpisodes([episode])
        _ = try await fixture.save("Festival Cut", mediaID: series, episodeID: opaque, season: 3, episode: 3,
            mediaBytes: Data(contentsOf: media.appendingPathComponent("ForegroundResumeSilent.mp4")))
        let alternateURL = try await fixture.save("Broadcast Cut", mediaID: series, episodeID: "s3e3", season: 3, episode: 3,
            mediaBytes: Data(contentsOf: media.appendingPathComponent("WatchTogetherSilent.mp4")))
        let initial = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let current = try #require(initial.seasons.flatMap(\.files).first { $0.id == "Festival Cut" })
        let alternate = try #require(initial.seasons.flatMap(\.files).first { $0.id == "Broadcast Cut" })
        let playing = try await fixture.app.openPlayerSavedEpisode(current, mediaID: series)
        let checkpoint = WatchHistory(id: "bookmarked-cut", mediaId: series, episodeId: opaque, title: "Night Shift",
            progress: 14.5, duration: 36, downloadedCopyFingerprint: try #require(playing.stream.localCheckpointFingerprint),
            watchedAt: .now, isCompleted: false)
        try await fixture.database.saveWatchHistory(checkpoint)
        let library = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true)
        let content = PlayerSavedEpisodesModel.Content(library: library, progress: .confirmed)
        let files = library.matchingSeasons(.init("S03E03")).flatMap(\.files)
        let source = PlayerSavedEpisodeSource(playing.stream)
        func edition(_ file: PlayerSavedEpisode, source: PlayerSavedEpisodeSource) -> PlayerSavedEpisodeEdition {
            .init(isPlayingEpisode: true, fingerprint: file.downloadedCopyFingerprint, source: source)
        }
        #expect(edition(current, source: source) == .playingCut)
        #expect(edition(alternate, source: source) == .alternateCut)
        #expect(files.filter { edition($0, source: source) == .playingCut }.map(\.id) == [current.id])
        #expect(edition(alternate, source: .unverified) == .playingEpisodeUnverified)
        #expect(edition(alternate, source: .streaming) == .alternateCut)
        #expect(content.resumableHistory(for: alternate, mediaID: series) == nil)

        let expanded = PlayerEpisodeContinuationPresentation.appleExpanded(UUID())
        let opened = try await fixture.app.openPlayerSavedEpisode(alternate, mediaID: series, presentation: expanded)
        #expect(expanded.retainsAVPlayer && opened.stream.streamURL == alternateURL && opened.resume == nil)
        #expect(PlayerSavedEpisodeEdition.allowsSwitch(to: opened.stream, from: playing.stream, isPlayingEpisode: true))
        #expect(!PlayerSavedEpisodeEdition.allowsSwitch(to: playing.stream, from: playing.stream, isPlayingEpisode: true))
        var duplicate = playing.stream
        duplicate.downloadedCopyFingerprint = opened.stream.localCheckpointFingerprint
        #expect(!PlayerSavedEpisodeEdition.allowsSwitch(to: duplicate, from: playing.stream, isPlayingEpisode: true))
        var unverified = playing.stream
        unverified.downloadedCopyFingerprint = nil
        #expect(!PlayerSavedEpisodeEdition.allowsSwitch(to: opened.stream, from: unverified, isPlayingEpisode: true))

        var session = PlayerSessionRequest(stream: playing.stream, mediaTitle: "Night Shift", mediaId: series, episodeId: opaque)
        session.playbackScope = .downloadsOnly
        session.initialDownloadedStart = .resume(14.5)
        fixture.app.activePlayerSession = session
        let target = PlayerEpisodeBrowserModel.candidate(alternate.episode)
        #expect(fixture.app.retainContinuedPlayerEpisode(sessionID: session.id, episode: target,
            stream: opened.stream, resume: opened.resume))
        let retained = try #require(fixture.app.activePlayerSession)
        #expect(retained.id == session.id && retained.playbackScope == .downloadsOnly)
        #expect(retained.stream.localCheckpointFingerprint == opened.stream.localCheckpointFingerprint)
        #expect(retained.initialDownloadedStart == nil && retained.initialContinueWatchingResume == nil && !retained.resumeOnOpen)
        #expect(try await fixture.database.fetchWatchHistory(mediaId: series, episodeId: opaque)?.progress == 14.5)

        #if os(visionOS)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_EPISODES_RENDER"] {
            try await captureSavedSearchResume(stream: playing.stream, position: 14.5,
                output: output, name: "edition-playing-at-bookmark")
            try await captureSavedSearchResume(stream: opened.stream, position: 0,
                output: output, name: "edition-alternate-at-start")
            for largest in [false, true] {
                let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(files) { file in
                        PlayerSavedEpisodeRow(file: file, history: content.displayedHistory(for: file, mediaID: series),
                            progress: content.progress, openingID: nil, edition: edition(file, source: source)) { _ in
                                Issue.record("Render unexpectedly opened playback")
                            }
                    }
                }
                .padding(20).frame(width: largest ? 420 : 620, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("edition-switch-\(largest ? "ax5" : "std").png"))
            }
        }
        #endif
    }

    #if os(visionOS)
    private func captureSavedSearchResume(stream: StreamInfo, position: TimeInterval, output: String,
                                          name: String = "saved-finder-resume") async throws {
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: stream)
        let player = try #require(prepared.avPlayer)
        player.isMuted = true
        let item = try #require(player.currentItem)
        let video = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(video)
        defer { item.remove(video); player.replaceCurrentItem(with: nil) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 8)
        try #require(await AVPlayerSeekRequest(player: player, to: position).wait(timeout: .seconds(6)) == .completed)
        var pixels: CVPixelBuffer?, assetTime = CMTime.invalid
        let deadline = ContinuousClock.now + .seconds(3)
        while pixels == nil, ContinuousClock.now < deadline {
            let candidate = video.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: &assetTime)
            if abs(assetTime.seconds - position) < 0.005 { pixels = candidate }
            if pixels == nil { try await Task.sleep(for: .milliseconds(25)) }
        }
        let frame = try #require(pixels)
        #expect(player.rate == 0 && assetTime.seconds == position)
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let width = CVPixelBufferGetWidthOfPlane(frame, 0), height = CVPixelBufferGetHeightOfPlane(frame, 0)
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame, 0)
        let plane = try #require(CVPixelBufferGetBaseAddressOfPlane(frame, 0)).assumingMemoryBound(to: UInt8.self)
        var luma = Data()
        for y in 0..<height { luma.append(plane.advanced(by: y * stride), count: width) }
        try luma.write(to: URL(fileURLWithPath: output).appendingPathComponent(name + ".y"))
        print("QA_SAVED_FINDER_RESUME case=\(name) time=\(assetTime.seconds) size=\(width)x\(height) paused=\(player.rate == 0)")
    }

    private func renderSavedFinder(_ files: [PlayerSavedEpisode], content: PlayerSavedEpisodesModel.Content, output: String) throws {
        for largest in [false, true] {
            for state in ["closed", "matches", "empty"] {
                let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
                    PlayerSavedEpisodeShelfTools(choosingVersion: false, hasEpisodes: true,
                        matchCount: state == "matches" ? 1 : 0, isOpening: false,
                        refresh: { Issue.record("Render unexpectedly refreshed") },
                        goToPlaying: { Issue.record("Render unexpectedly jumped") },
                        showsFinder: .constant(state != "closed"),
                        findText: .constant(state == "empty" ? "S02E03" : state == "matches" ? "S03E03" : ""))
                    if state == "matches" {
                        Text("Season 3").font(.headline)
                        ForEach(files) { file in
                            PlayerSavedEpisodeRow(file: file, history: content.displayedHistory(for: file, mediaID: series),
                                progress: content.progress, openingID: nil, edition: .otherEpisode) { _ in
                                    Issue.record("Render unexpectedly opened playback")
                                }
                        }
                    } else if state == "empty" {
                        PlayerSavedEpisodeNoMatches { Issue.record("Render unexpectedly cleared search") }
                    }
                }
                .padding(20).frame(width: largest ? 420 : 620, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("saved-finder-\(state)-\(largest ? "ax5" : "std").png"))
            }
        }
    }
    #endif

    @Test func savedEpisodesWaitForTheLatestPositionButExplicitStartOverIsIndependent() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let episodeID = "s2e3"
        let file = try await fixture.save("original", mediaID: series, episodeID: episodeID, season: 2, episode: 3)
        let inventory = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let row = try #require(inventory.seasons.first?.files.first)
        let fingerprint = try #require(row.downloadedCopyFingerprint)
        var position = WatchHistory(id: "close", mediaId: series, episodeId: episodeID, title: "Night Shift",
            progress: 26.5, duration: 120, downloadedCopyFingerprint: fingerprint,
            watchedAt: Date(timeIntervalSince1970: 1000), isCompleted: false)
        try await fixture.database.saveWatchHistory(position)
        position.progress = 47.5
        position.watchedAt = position.watchedAt.addingTimeInterval(1)
        let latest = position
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        var writerArrived = false
        let write = fixture.app.playbackCheckpointQueue.enqueue(checkpoint: .init(mediaID: series, episodeID: episodeID)) {
            writerArrived = true
            for await _ in held {}
            do { try await fixture.database.saveWatchHistory(latest) }
            catch { Issue.record(error) }
        }
        for _ in 0..<100 where !writerArrived { try await Task.sleep(for: .milliseconds(5)) }
        try #require(writerArrived)
        var outcome: Result<PlayerSavedEpisodeLibrary, Error>?
        let check = Task {
            do { outcome = .success(try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true)) }
            catch { outcome = .failure(error) }
        }
        let beginning = try await fixture.app.openPlayerSavedEpisode(row, mediaID: series)
        #expect(beginning.resume == nil && beginning.stream.streamURL == file)
        for _ in 0..<24 where outcome == nil { try await Task.sleep(for: .milliseconds(5)) }
        #expect(outcome == nil)
        release.finish()
        await write.value
        await check.value
        let library = try #require(outcome).get()
        let checkedTime = library.history?[episodeID]?.progress
        #expect(checkedTime == 47.5)
        let shown = try #require(library.history?[episodeID])
        let resume = try await fixture.app.openPlayerSavedEpisode(row, mediaID: series, resuming: shown)
        #expect(resume.resume?.position(for: resume.stream, episodeID: episodeID) == 47.5)
    }

    @Test func savedRowsStayVisibleWhileProgressWaitsAndGuestTransitionRedactsThem() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let episodeID = "s2e3"
        _ = try await fixture.save("local-E03", mediaID: series, episodeID: episodeID, season: 2, episode: 3)
        let inventory = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let row = try #require(inventory.seasons.first?.files.first)
        let fingerprint = try #require(row.downloadedCopyFingerprint)
        let model = PlayerSavedEpisodesModel()
        func scope(_ includesProgress: Bool, generation: UInt64 = 0) -> PlayerSavedEpisodesModel.Scope {
            .init(mediaID: series, coordinate: nil, dataGeneration: generation, includesProgress: includesProgress)
        }
        let personal = scope(true)
        let guest = scope(false)
        func load(_ scope: PlayerSavedEpisodesModel.Scope) async -> PlayerSavedEpisodesModel.Content? {
            await model.load(for: scope) { publish in
                try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: scope.includesProgress,
                                                          onFilesReady: publish)
            }
        }
        func capture(_ content: PlayerSavedEpisodesModel.Content, _ state: String) throws {
            #if os(visionOS)
            guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_SAVED_EPISODES_RENDER"] else { return }
            for size in [DynamicTypeSize.large, .accessibility5] {
                let view = VStack(alignment: .leading, spacing: 14) {
                    PlayerSavedEpisodeProgressNotice(progress: content.progress)
                    PlayerSavedEpisodeRow(file: row, history: content.displayedHistory(for: row, mediaID: series),
                        progress: content.progress, openingID: nil, edition: .otherEpisode, play: { _ in })
                }
                .padding(14)
                .frame(width: 440, alignment: .leading)
                .background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let png = try #require(renderer.uiImage?.pngData())
                let name = "\(state)-\(size.isAccessibilitySize ? "largest" : "standard").png"
                try png.write(to: URL(fileURLWithPath: output).appending(path: name))
            }
            #endif
        }
        let (held, release) = AsyncStream<Void>.makeStream()
        defer { release.finish() }
        let pending = WatchHistory(id: "held", mediaId: series, episodeId: episodeID, title: "Night Shift",
            progress: 47.5, duration: 120, downloadedCopyFingerprint: fingerprint, watchedAt: .now, isCompleted: false)
        var writerArrived = false
        let write = fixture.app.playbackCheckpointQueue.enqueue(checkpoint: .init(mediaID: series, episodeID: episodeID)) {
            writerArrived = true
            for await _ in held {}
            do { try await fixture.database.saveWatchHistory(pending) }
            catch { Issue.record(error) }
        }
        for _ in 0..<100 where !writerArrived { try await Task.sleep(for: .milliseconds(5)) }
        try #require(writerArrived)
        let first = Task { await load(personal) }
        for _ in 0..<100 where model.content(for: personal) == nil { try await Task.sleep(for: .milliseconds(5)) }
        let checking = try #require(model.content(for: personal))
        #expect(checking.library.seasons.first?.files == [row])
        #expect(checking.progress == .checking && checking.resumableHistory(for: row, mediaID: series) == nil)
        try capture(checking, "checking")
        release.finish()
        await write.value
        let delivered = await first.value
        let confirmed = try #require(delivered)
        #expect(confirmed.resumableHistory(for: row, mediaID: series)?.progress == 47.5)
        try capture(confirmed, "resume")
        #expect(model.content(for: scope(true, generation: 1)) == nil)

        let immediateGuest = try #require(model.content(for: guest))
        #expect(immediateGuest.library.history == [:] && immediateGuest.progress == .confirmed)
        let (refreshHeld, finishRefresh) = AsyncStream<Void>.makeStream()
        defer { finishRefresh.finish() }
        let old = Task {
            await model.load(for: personal) { publish in
                publish(inventory)
                for await _ in refreshHeld {}
                return confirmed.library // An independently retired callback may still succeed.
            }
        }
        for _ in 0..<100 where model.content(for: personal)?.progress != .checking {
            try await Task.sleep(for: .milliseconds(5))
        }
        let rechecking = try #require(model.content(for: personal))
        #expect(rechecking.progress == .checking)
        #expect(rechecking.displayedHistory(for: row, mediaID: series)?.progress == 47.5)
        #expect(rechecking.resumableHistory(for: row, mediaID: series) == nil)
        try capture(rechecking, "rechecking")
        model.invalidateIfScopeChanged(to: guest)
        let loadedGuest = await load(guest)
        let guestContent = try #require(loadedGuest)
        #expect(guestContent.library.history == [:] && guestContent.library.seasons.first?.files == [row])
        try capture(guestContent, "guest")

        let (newHeld, finishNew) = AsyncStream<Void>.makeStream()
        defer { finishNew.finish() }
        let next = Task {
            await model.load(for: personal) { publish in
                publish(inventory)
                for await _ in newHeld {}
                // With files already confirmed, a progress-only failure can be retried.
                return inventory.replacingHistory(nil)
            }
        }
        for _ in 0..<100 where model.content(for: personal)?.progress != .checking {
            try await Task.sleep(for: .milliseconds(5))
        }
        finishRefresh.finish()
        let rejected = await old.value
        #expect(rejected == nil && model.content(for: personal)?.library.history == [:])
        finishNew.finish()
        let nextResult = await next.value
        let unavailable = try #require(nextResult)
        #expect(unavailable.progress == .unavailable && unavailable.library.seasons.first?.files == [row])
        #expect(unavailable.resumableHistory(for: row, mediaID: series) == nil)
        try capture(unavailable, "unavailable")
        let recovered = await load(personal)
        #expect(recovered?.resumableHistory(for: row, mediaID: series)?.progress == 47.5)
    }

    @Test func selectedVersionIsRevalidatedAndNeverSilentlyReplacedByAnotherCut() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let gone = try await fixture.save("gone", mediaID: series, episodeID: "s1e5", season: 1, episode: 5)
        let substitute = try await fixture.save("different-file", mediaID: series, episodeID: "s1e5", season: 1, episode: 5)
        let shelf = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true)
        let row = try #require(shelf.seasons.first?.files.first { $0.id == "gone" })
        await #expect(throws: PlayerSavedEpisodeError.self) {
            try await fixture.app.openPlayerSavedEpisode(row, mediaID: "series-omdb-tt7771234")
        }
        try Data([1]).write(to: gone)
        await #expect(throws: PlayerSavedEpisodeError.self) {
            try await fixture.app.openPlayerSavedEpisode(row, mediaID: series)
        }
        let refreshed = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true)
        #expect(refreshed.seasons.first?.files.map(\.id) == ["different-file"])
        #expect(FileManager.default.fileExists(atPath: substitute.path))
        #expect(try await fixture.database.fetchDownloadTask(id: "gone")?.status == .completed)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func onlyTheKnownReleaseOffersResumeButBothCutsStaySelectable() throws {
        let original = try #require(PlayerSavedEpisode(download: task("original", name: "original.mp4", bytes: 8)))
        let wrongSize = try #require(PlayerSavedEpisode(download: task("small", name: "original.mp4", bytes: 7)))
        let otherName = try #require(PlayerSavedEpisode(download: task("other", name: "alternate.mp4", bytes: 8)))
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "1", count: 40),
            preferredService: .realDebrid, seasonNumber: 1, episodeNumber: 2, mediaID: series, mediaType: .series,
            resolvedFileName: "original.mp4", resolvedFileSizeBytes: 8))
        let position = WatchHistory(id: "checkpoint", mediaId: series, episodeId: "s1e2", title: "Night Shift",
            progress: 79.25, duration: 210, recoveryContextJSON: String(decoding: try JSONEncoder().encode(context), as: UTF8.self),
            watchedAt: .now, isCompleted: false)
        #expect(original.playbackHistory(position, mediaID: series)?.progress == 79.25)
        #expect(wrongSize.playbackHistory(position, mediaID: series) == nil)
        #expect(otherName.playbackHistory(position, mediaID: series) == nil)
        #expect(PlayerSavedEpisodeLibrary(files: [wrongSize, otherName, original], history: [:]).seasons[0].files.count == 3)
    }

    @Test func downloadedLaunchFindsAndOpensAnExactSuccessorWithoutMetadataConfiguration() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.database.saveMediaItem(MediaItem(id: series, type: .series, title: "Night Shift", tmdbId: 71234))
        try await fixture.database.saveEpisodes([
            Episode(id: opaque, mediaId: series, seasonNumber: 2, episodeNumber: 3, title: "Late Shift"),
            Episode(id: "foreign-opaque", mediaId: "series-tmdb-71235", seasonNumber: 2, episodeNumber: 3)
        ])
        _ = try await fixture.save("current", mediaID: series, episodeID: "s2e2", season: nil, episode: nil)
        let file = try await fixture.save("exact", mediaID: legacy, episodeID: opaque, season: nil, episode: nil)
        _ = try await fixture.save("wrong-series", mediaID: "series-tmdb-71235", episodeID: "s2e3", season: 2, episode: 3)
        _ = try await fixture.save("wrong-season", mediaID: series, episodeID: "s1e3", season: 1, episode: 3)
        _ = try await fixture.save("wrong-owner", mediaID: series, episodeID: "foreign-opaque", season: 2, episode: 3)
        _ = try await fixture.save("conflict", mediaID: series, episodeID: "s2e3", season: 2, episode: 4)
        _ = try await fixture.save("not-ready", mediaID: series, episodeID: "s2e3", season: 2, episode: 3, status: .downloading)
        let task = try #require(try await fixture.database.fetchDownloadTask(id: "current"))
        let request = try #require(try await fixture.app.playerSessionForDownload(task))
        let coordinate = try #require(request.pendingNextEpisodeLookup)
        #expect(coordinate == EpisodePlaybackCoordinate(season: 2, episode: 2))
        let next = try #require(try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: request.mediaId,
            imdbId: request.imdbId, tmdbId: request.tmdbId, title: request.mediaTitle, year: nil, fromDownload: true))
        #expect(next.episodeId == opaque)
        #expect(next.title == "S02E03 - Late Shift" && next.savedFile?.downloadID == "exact")
        let successor = try await fixture.app.continuePlayerEpisode(next: next, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift")
        #expect(successor.streamURL == file && successor.debridService == "local")

        let nextTask = try #require(try await fixture.database.fetchDownloadTask(id: "exact"))
        let nextRequest = try #require(try await fixture.app.playerSessionForDownload(nextTask))
        #expect(nextRequest.pendingNextEpisodeLookup == EpisodePlaybackCoordinate(season: 2, episode: 3))

        _ = try await fixture.save("other-cut", mediaID: series, episodeID: "s2e3", season: 2, episode: 3)
        try Data([1]).write(to: file)
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailable) {
            try await fixture.app.continuePlayerEpisode(next: next, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift")
        }
    }

    @Test func downloadedSuccessorDoesNotSkipGapsOrGuessBetweenMultipleCopies() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        _ = try await fixture.save("gap", mediaID: series, episodeID: "s2e4", season: 2, episode: 4)
        _ = try await fixture.save("next-season", mediaID: series, episodeID: "s3e1", season: 3, episode: 1)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        await #expect(throws: PlayerEpisodeContinuationError.metadataUnavailable) {
            try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series, imdbId: nil,
                tmdbId: nil, title: "Night Shift", year: nil, fromDownload: true)
        }
        _ = try await fixture.save("cut-a", mediaID: series, episodeID: "s2e3", season: 2, episode: 3)
        let selected = try await fixture.save("cut-b", mediaID: series, episodeID: "s2e3", season: 2, episode: 3)
        _ = try await fixture.save("foreign", mediaID: "series-tmdb-71235", episodeID: "s2e3", season: 2, episode: 3)
        let target = try #require(
            try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series, imdbId: nil,
                tmdbId: nil, title: "Night Shift", year: nil, fromDownload: true, scope: .downloadsOnly))
        #expect(target.needsDownloadChoice && target.savedFile == nil)
        #expect(target.nextActionTitle == "Choose Version")
        #expect(PlaybackSessionScope.downloadsOnly.admits(target))
        #expect(!PlaybackSessionScope.serverHistory.admits(target))
        let decoded = try JSONDecoder().decode(PlayerSessionRequest.NextEpisodeCandidate.self,
            from: JSONEncoder().encode(target))
        #expect(decoded == target)
        let route = ExpandedEpisodeBrowserRoute.downloadVersions(target)
        #expect(route.owns(next: target, scope: .downloadsOnly))
        #expect(route.owns(next: target, scope: .standard))
        #expect(!route.owns(next: nil, scope: .standard))
        #expect(!route.owns(next: target, scope: .serverHistory))
        let prompt = PlayerNextEpisodeActionState(sourceID: "fixture", episode: target, countdown: 10,
            isResolving: false, failureMessage: nil, canRetry: true, canChooseSources: false)
        #expect(prompt.status == "Choose which downloaded version to play.")
        await #expect(throws: PlayerEpisodeContinuationError.downloadEditionChoiceRequired) {
            try await fixture.app.continuePlayerEpisode(next: target, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift")
        }
        await #expect(throws: PlayerEpisodeContinuationError.downloadEditionChoiceRequired) {
            try await fixture.app.continueQueuedPlayerEpisode(next: target, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        }
        let shelf = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true,
                                                               coordinate: try #require(target.downloadCoordinate))
        let files = shelf.seasons.flatMap(\.files)
        #expect(files.map(\.id) == ["cut-a", "cut-b"])
        let cut = try #require(files.last)
        let playback = try await fixture.app.openPlayerSavedEpisode(cut, mediaID: series)
        #expect(playback.stream.streamURL == selected && playback.resume == nil)
        try FileManager.default.removeItem(at: selected)
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailable) {
            try await fixture.app.openPlayerSavedEpisode(cut, mediaID: series)
        }
    }

    @Test func nextOfferFindsBookmarkedCutWhenTwoCopiesAreAvailable() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.database.saveMediaItem(MediaItem(id: series, type: .series, title: "Night Shift", tmdbId: 71234))
        try await fixture.database.saveEpisodes([Episode(id: opaque, mediaId: series, seasonNumber: 2, episodeNumber: 3)])
        let exactURL = try await fixture.save("bookmarked", mediaID: series, episodeID: opaque, season: 2, episode: 3)
        _ = try await fixture.save("alternate", mediaID: legacy, episodeID: "s2e3", season: 2, episode: 3)
        let copy = try #require(try await fixture.database.fetchDownloadTask(id: "bookmarked"))
        let fingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: copy))
        var saved = WatchHistory(id: "checkpoint", mediaId: legacy, episodeId: "s2e3", title: "Night Shift",
            progress: 78.5, duration: 240, watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false)
        saved.downloadedCopyFingerprint = fingerprint
        try await fixture.database.saveWatchHistory(saved)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        let next = try #require(try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", year: nil, fromDownload: true, scope: .downloadsOnly))
        #expect(next.savedFile?.downloadID == "bookmarked")
        #expect(next.episodeId == opaque)
        #expect(next.savedFile?.requiresResume == true)
        #expect(next.openingStatus == "Resuming download…")
        let roundTrip = try JSONDecoder().decode(PlayerSessionRequest.NextEpisodeCandidate.self,
            from: JSONEncoder().encode(next))
        #expect(roundTrip == next)
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.continuePlayerEpisode(next: next, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        }
        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        #expect(stream.streamURL == exactURL)
        #expect(resume?.position(for: stream, episodeID: opaque) == 78.5)
        #expect(resume?.position(for: stream, episodeID: "s1e3") == nil)

        try FileManager.default.removeItem(at: exactURL)
        do {
            _ = try await fixture.app.continueQueuedPlayerEpisode(next: next, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
            Issue.record("A missing bookmarked cut must not select the alternate download.")
        } catch PlayerSavedEpisodeError.checkpointCopyUnavailable { }
        #expect(try await fixture.database.fetchWatchHistory(mediaId: legacy, episodeId: "s2e3")?.progress == 78.5)
    }

    @Test func ambiguousDownloadOfferExpiresWhenItsBookmarkChangesOrGuestModeStarts() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let exactURL = try await fixture.save("bookmarked", mediaID: series, episodeID: "s2e3", season: 2, episode: 3)
        let alternateURL = try await fixture.save("alternate", mediaID: series, episodeID: "s2e3", season: 2, episode: 3)
        let exact = try #require(try await fixture.database.fetchDownloadTask(id: "bookmarked"))
        let other = try #require(try await fixture.database.fetchDownloadTask(id: "alternate"))
        let exactFingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: exact))
        let otherFingerprint = try #require(DownloadPlaybackPolicy.fingerprint(for: other))
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        func proposed(scope: PlaybackSessionScope = .downloadsOnly) async throws -> PlayerSessionRequest.NextEpisodeCandidate? {
            try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", year: nil, fromDownload: true, scope: scope)
        }
        var saved = WatchHistory(id: "checkpoint", mediaId: series, episodeId: "s2e3", title: "Night Shift",
            progress: 78.5, duration: 240, watchedAt: Date(timeIntervalSince1970: 1_000), isCompleted: false)
        try await fixture.database.saveWatchHistory(saved)
        let choice = try #require(try await proposed())
        #expect(choice.needsDownloadChoice && choice.savedFile == nil)
        let choices = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: true,
                                                                 coordinate: try #require(choice.downloadCoordinate))
        #expect(choices.history?.isEmpty == true, "A position alone must not appear on either cut.")
        saved.downloadedCopyFingerprint = exactFingerprint
        try await fixture.database.saveWatchHistory(saved)
        let former = try #require(try await proposed())
        #expect(former.savedFile?.downloadID == "bookmarked")
        #expect(try await proposed(scope: .serverHistory) == nil)
        #expect(try await proposed(scope: .cloudTransfer) == nil)

        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await proposed()?.needsDownloadChoice == true)
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.continueQueuedPlayerEpisode(next: former, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        }
        try await fixture.app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        saved.downloadedCopyFingerprint = otherFingerprint
        saved.progress = 99.25
        saved.watchedAt = saved.watchedAt.addingTimeInterval(10)
        try await fixture.database.saveWatchHistory(saved)
        await #expect(throws: ContinueWatchingResumeError.checkpointChanged) {
            try await fixture.app.continueQueuedPlayerEpisode(next: former, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        }
        let latest = try #require(try await proposed())
        #expect(latest.savedFile?.downloadID == "alternate")
        let (stream, resume) = try await fixture.app.continueQueuedPlayerEpisode(next: latest, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        #expect(stream.streamURL == alternateURL && stream.streamURL != exactURL)
        #expect(resume?.position(for: stream, episodeID: latest.episodeId) == 99.25)
    }

    @Test func downloadsOnlyContinuesAnExactLocalNeighborAndStopsIfItDisappears() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let nextFile = try await fixture.save("next", mediaID: series, episodeID: "s2e3", season: 2, episode: 3)
        _ = try await fixture.save("later", mediaID: series, episodeID: "s2e4", season: 2, episode: 4)
        _ = try await fixture.save("season-opener", mediaID: series, episodeID: "s3e1", season: 3, episode: 1)
        let coordinate = try #require(EpisodePlaybackCoordinate(season: 2, episode: 2))
        let local = try #require(try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", year: nil, scope: .downloadsOnly))
        let started = try await fixture.app.continuePlayerEpisode(next: local, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        #expect(started.streamURL == nextFile)
        #expect(local.episodeId == "s2e3")
        try FileManager.default.removeItem(at: nextFile)
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly) {
            try await fixture.app.continuePlayerEpisode(next: local, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        }
        // A bare catalog choice is also blocked after the exact copy goes
        // away, instead of constructing the regular source resolver.
        var catalogOnly = local
        catalogOnly.savedFile = nil
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailableInDownloadsOnly) {
            try await fixture.app.continuePlayerEpisode(next: catalogOnly, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly)
        }
        let missing = try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", year: nil, scope: .downloadsOnly)
        #expect(missing == nil)
        // Matched control: the ordinary session still attempts catalog
        // setup; this fixture has no provider configured, so no HTTP runs.
        await #expect(throws: PlayerEpisodeContinuationError.metadataUnavailable) {
            try await fixture.app.successorForPlayingEpisode(coordinate, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", year: nil, fromDownload: true)
        }
        #expect(try await fixture.database.fetchDownloadTasks().count == 3)
    }

    #if os(visionOS)
    @Test func nextDownloadUsesSavedEngineWithoutRetiringTheFileOrChoosingAnotherCopy() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let path = try await fixture.save("compatibility", mediaID: series, episodeID: "s1e2",
            season: 1, episode: 2, fileExtension: "avi")
        let next = PlayerSessionRequest.NextEpisodeCandidate(episode: Episode(
            id: "s1e2", mediaId: series, seasonNumber: 1, episodeNumber: 2, title: "Late Shift"))
        let advertised = try await fixture.app.preferSavedCopy(for: next, mediaID: series)
        #expect(advertised.savedFile?.downloadID == "compatibility")
        let settings = fixture.app.settingsManager
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        // In a window the saved file plays through the fallback.
        for candidate in [advertised, next] {
            let opened = try await fixture.app.continuePlayerEpisode(next: candidate, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift")
            #expect(opened.streamURL == path)
        }
        let library = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let manual = try #require(library.seasons.first?.files.first)
        #expect(try await fixture.app.openPlayerSavedEpisode(manual, mediaID: series).stream.streamURL == path)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.apple.rawValue)
        #expect(try await fixture.database.fetchDownloadTask(id: "compatibility")?.status == .completed)
        #expect(try Data(contentsOf: path) == Data(repeating: 2, count: 8))
        #expect(fixture.app.activePlayerSession == nil)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let selected = try await fixture.app.continuePlayerEpisode(next: advertised, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift")
        #expect(selected.streamURL == path)
    }

    @Test func expandedEpisodeUsesLiveNativeRouteForBothAutomaticAndManualDownloads() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let direct = try await fixture.save("direct-only", mediaID: series, episodeID: "s1e2",
            season: 1, episode: 2, fileExtension: "avi")
        let native = try await fixture.save("native", mediaID: series, episodeID: "s1e3",
            season: 1, episode: 3)
        let settings = fixture.app.settingsManager
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let browser = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let rows = browser.seasons.flatMap(\.files)
        let unsupported = try #require(rows.first { $0.episode.id == "s1e2" })
        let supported = try #require(rows.first { $0.episode.id == "s1e3" })
        let expanded = PlayerEpisodeContinuationPresentation.appleExpanded(UUID())

        await #expect(throws: PlayerEpisodeContinuationError.downloadedSourceForPlaybackMode(.apple)) {
            try await fixture.app.openPlayerSavedEpisode(unsupported, mediaID: series, presentation: expanded)
        }
        await #expect(throws: PlayerEpisodeContinuationError.downloadedSourceForPlaybackMode(.apple)) {
            try await fixture.app.continuePlayerEpisode(next: .init(episode: unsupported.episode), mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly, presentation: expanded)
        }
        #expect(try await fixture.app.openPlayerSavedEpisode(unsupported, mediaID: series).stream.streamURL == direct)
        #expect(try await fixture.app.openPlayerSavedEpisode(supported, mediaID: series, presentation: expanded).stream.streamURL == native)
        let successor = try await fixture.app.continuePlayerEpisode(next: .init(episode: supported.episode), mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly, presentation: expanded)
        #expect(successor.streamURL == native)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.ksPlayerDirect.rawValue)
        #expect(try await fixture.database.fetchDownloadTasks().count == 2)
        #expect(fixture.app.activePlayerSession == nil)
    }

    @Test func expandedSavedEpisodesCanUseAnActualManagedAVIIndex() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        let copy = try await fixture.save("indexed", mediaID: series, episodeID: "s1e2",
            season: 1, episode: 2, fileExtension: "avi")
        let resource = Bundle(for: FixtureMarker.self).url(forResource: "NativeManagedIndexedAVI", withExtension: "avi")
            ?? TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
                .appendingPathComponent("Fixtures/NativeMedia/NativeManagedIndexedAVI.avi")
        let bytes = try Data(contentsOf: resource)
        try bytes.write(to: copy)
        let row = try #require(try await fixture.database.fetchDownloadTask(id: "indexed"))
        var indexed = row
        indexed.bytesWritten = Int64(bytes.count)
        indexed.totalBytes = Int64(bytes.count)
        try await fixture.database.saveDownloadTask(indexed)

        let settings = fixture.app.settingsManager
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        let library = try await fixture.app.playerSavedEpisodes(mediaID: series, includesProgress: false)
        let saved = try #require(library.seasons.first?.files.first)
        let presentation = PlayerEpisodeContinuationPresentation.appleExpanded(UUID())
        let manual = try await fixture.app.openPlayerSavedEpisode(saved, mediaID: series, presentation: presentation)
        let automatic = try await fixture.app.continuePlayerEpisode(next: .init(episode: saved.episode), mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift", scope: .downloadsOnly, presentation: presentation)
        #expect(NativeMediaVODSession.isUntaggedManagedAVI(manual.stream))
        #expect(manual.stream.streamURL == copy && automatic == manual.stream)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == PlayerPlaybackMode.ksPlayerDirect.rawValue)
        #expect(try Data(contentsOf: copy) == bytes)
        #expect(fixture.app.activePlayerSession == nil)
    }
    #endif

    private final class FixtureMarker {}

    @Test func confirmedSeasonOpenerGetsTheVerifiedSavedCopyAndItsCatalogTitle() async throws {
        let fixture = try await makeFixture()
        defer { try? FileManager.default.removeItem(at: fixture.directory) }
        try await fixture.database.saveMediaItem(MediaItem(id: series, type: .series, title: "Night Shift", tmdbId: 71234))
        let file = try await fixture.save("opener", mediaID: legacy, episodeID: "s3e1", season: 3, episode: 1)
        _ = try await fixture.save("later", mediaID: series, episodeID: "s3e2", season: 3, episode: 2)
        _ = try await fixture.save("wrong-show", mediaID: "series-tmdb-71235", episodeID: "s3e1", season: 3, episode: 1)
        let confirmed = PlayerSessionRequest.NextEpisodeCandidate(episode: Episode(
            id: "s3e1", mediaId: series, seasonNumber: 3, episodeNumber: 1, title: "The New Shift"))
        let candidate = try await fixture.app.preferSavedCopy(for: confirmed, mediaID: series)
        #expect(candidate.savedFile?.downloadID == "opener")
        #expect(candidate.title == confirmed.title && candidate.details == confirmed.details)
        #expect(candidate.openingStatus == "Opening download…")
        let stream = try await fixture.app.continuePlayerEpisode(next: candidate, mediaId: series,
            imdbId: nil, tmdbId: nil, title: "Night Shift")
        #expect(stream.streamURL == file)

        _ = try await fixture.save("second-cut", mediaID: series, episodeID: "s3e1", season: 3, episode: 1)
        let choice = try await fixture.app.preferSavedCopy(for: confirmed, mediaID: series)
        #expect(choice.needsDownloadChoice && choice.savedFile == nil)
        #expect(choice.title == confirmed.title && choice.details == confirmed.details)
        #expect(choice.downloadCoordinate == EpisodePlaybackCoordinate(season: 3, episode: 1))
        try Data([0]).write(to: file)
        await #expect(throws: PlayerSavedEpisodeError.fileUnavailable) {
            try await fixture.app.continuePlayerEpisode(next: candidate, mediaId: series,
                imdbId: nil, tmdbId: nil, title: "Night Shift")
        }
    }

    private func task(_ id: String, name: String, bytes: Int64) -> DownloadTask {
        DownloadTask(id: id, mediaId: series, episodeId: "s1e2", fileName: name, status: .completed,
            bytesWritten: bytes, totalBytes: bytes, mediaTitle: "Night Shift", mediaType: "series",
            seasonNumber: 1, episodeNumber: 2)
    }

    private func makeFixture() async throws -> Fixture {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("saved-episodes-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let downloads = DownloadManager(database: database, downloadsDirectory: directory, resumePersistedDownloadsOnInit: false)
        let app = AppState(database: database, secretStore: TestSecretStore(), downloadManager: downloads)
        return Fixture(database: database, app: app, directory: directory)
    }

    private struct Fixture {
        let database: DatabaseManager
        let app: AppState
        let directory: URL

        func save(_ id: String, mediaID: String, episodeID: String, season: Int?, episode: Int?,
                  mediaType: String = "series", status: DownloadStatus = .completed, fileExtension: String = "mp4",
                  mediaBytes: Data = Data(repeating: 2, count: 8)) async throws -> URL {
            let file = directory.appendingPathComponent("\(id).\(fileExtension)")
            try mediaBytes.write(to: file)
            let length = Int64(mediaBytes.count)
            try await database.saveDownloadTask(DownloadTask(id: id, mediaId: mediaID, episodeId: episodeID,
                fileName: file.lastPathComponent, status: status, bytesWritten: length, totalBytes: length,
                destinationPath: file.path, mediaTitle: "Night Shift", mediaType: mediaType,
                seasonNumber: season, episodeNumber: episode))
            return file
        }
    }
}
