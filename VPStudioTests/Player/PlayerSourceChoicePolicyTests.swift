import Foundation
import GRDB
import Synchronization
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Source choices keep the current player until a known route is accepted")
struct PlayerSourceChoicePolicyTests {
    @MainActor
    private final class HeldConfirmation {
        private let start = AsyncStream<UUID>.makeStream()
        private let finish = AsyncStream<Bool>.makeStream()
        var started: AsyncStream<UUID> { start.stream }
        var finished: AsyncStream<Bool> { finish.stream }
        private var continuation: CheckedContinuation<Void, Never>?

        func hold(_ id: UUID) async {
            await withCheckedContinuation {
                continuation = $0
                start.continuation.yield(id)
            }
        }

        func release() {
            continuation?.resume()
            continuation = nil
        }

        func result(_ applied: Bool) {
            finish.continuation.yield(applied)
            finish.continuation.finish()
        }
    }

    @Test func readyFinderDistinguishesACurrentFileFromOtherProvidersCutsAndRequests() throws {
        let hash = String(repeating: "a", count: 40)
        let context = try #require(StreamRecoveryContext(infoHash: hash, seasonNumber: 2, episodeNumber: 4,
            mediaID: "tt1234567", mediaType: .series, resolvedDebridService: "tb",
            resolvedFileName: "Season 2/Episode 4.mkv", resolvedFileSizeBytes: 1_000, resolutionAuthority: .yawfStream))
        let original = Fixtures.stream(url: "https://cdn.example.com/one?token=old", recoveryContext: context)
        let reissued = original.withStreamURL(try #require(URL(string: "https://cdn2.example.com/two?token=new")))
        let current = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: original, hasFailed: false)
        let failed = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: original, hasFailed: true)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(reissued, current: current) == .currentVersion)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(reissued, current: failed) == nil)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(original, current: failed) == .currentVersion)
        var decoy = reissued
        decoy.recoveryContext?.resolvedDebridService = "rd"
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(decoy, current: current) == nil)
        decoy = reissued
        decoy.recoveryContext?.resolvedFileName = "Alternate Cut/Episode 4.mkv"
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(decoy, current: current) == nil)
        decoy = reissued
        decoy.recoveryContext?.resolvedFileSizeBytes = nil
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(decoy, current: current) == nil)
        decoy = reissued
        decoy.recoveryContext?.episodeNumber = 5
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(decoy, current: current) == nil)
        decoy = reissued
        decoy.recoveryContext?.resolutionAuthority = .localDebrid
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(decoy, current: current) == nil)
        decoy = reissued
        decoy.recoveryContext?.infoHash = String(repeating: "b", count: 40)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(decoy, current: current) == nil)

        let querySelected = original.withRecoveryContext(nil).withStreamURL(
            try #require(URL(string: "https://cdn.example.com/one?file=other")))
        #expect(querySelected.id == original.id)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(querySelected, current: current) == nil)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(original.withRequestHeaders(["accept-language": "fr"]),
            current: current) == nil)

        var row = Fixtures.torrent(hash: hash, title: "Episode 4", cached: true)
        let proof = PlayerSourceChoicePolicy.ReadyFinderObservation(row: row, resolved: reissued)
        #expect(PlayerSourceChoicePolicy.isCurrentReadyFinderRow(row, observation: proof, current: current))
        #expect(!PlayerSourceChoicePolicy.isCurrentReadyFinderRow(row, observation: proof, current: failed))
        row.cachedOnService = DebridServiceType.allDebrid.rawValue
        #expect(!PlayerSourceChoicePolicy.isCurrentReadyFinderRow(row, observation: proof, current: current))
        row.directStreamURL = original.streamURL.absoluteString
        #expect(PlayerSourceChoicePolicy.isCurrentReadyFinderRow(row, observation: nil, current: current))
        row.directStreamRequestHeaders = ["accept-language": "fr"]
        #expect(!PlayerSourceChoicePolicy.isCurrentReadyFinderRow(row, observation: nil, current: current))
    }

    @Test func reissuedRefusedCopyCannotReopenFromSourcesOrFinder() async throws {
        let context = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40), seasonNumber: 2, episodeNumber: 4,
            mediaID: "tt1234567", mediaType: .series, resolvedDebridService: "tb", resolvedFileName: "Season 2/Episode 4.mkv",
            resolvedFileSizeBytes: 1_000, resolutionAuthority: .yawfStream))
        let failed = stream("Episode 4.mkv").withRecoveryContext(context)
        let reissued = failed.withStreamURL(try #require(URL(string: "https://fixture.invalid/renewed")))
        var alternate = failed.withStreamURL(try #require(URL(string: "https://fixture.invalid/alternate")))
        alternate.recoveryContext?.resolvedFileName = "Alternate/Episode 4.mkv"
        let queue = [failed, reissued, alternate]
        #if VPSTUDIO_SOURCE_REFUSAL_BASELINE
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: failed.id, in: queue, mode: .apple, scope: .standard)
        let finder = PlayerSourceChoicePolicy.readyFinderRelation(reissued, current: .init(stream: failed, hasFailed: true))
        #expect(rows.first?.route.canSelect == false)
        #expect(finder != nil)
        #else
        let refusals = PlayerSourceChoicePolicy.CopyRefusals(files: [.apple: [failed]])
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: failed.id, in: queue, mode: .apple,
            scope: .standard, refusals: refusals)
        #expect(rows.map(\.route) == [.refusedCopy(.apple), .avPlayer])
        let playback = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: failed, hasFailed: true, refusals: refusals)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(reissued, current: playback, mode: .apple) == .refusedCopy(.apple))
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(alternate, current: playback, mode: .apple) == nil)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(reissued, current: playback, mode: .ksPlayerDirect) == nil)
        let transient = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: failed, hasFailed: true)
        #expect(PlayerSourceChoicePolicy.readyFinderRelation(reissued, current: transient, mode: .apple) == nil)

        var row = Fixtures.torrent(hash: context.infoHash, title: "Episode 4", cached: true)
        let checked = PlayerSourceChoicePolicy.ReadyFinderObservation(row: row, resolved: reissued)
        #expect(PlayerSourceChoicePolicy.readyFinderRowRelation(row, observation: checked,
            current: playback, mode: .apple) == .refusedCopy(.apple))
        row.cachedOnService = DebridServiceType.allDebrid.rawValue
        #expect(PlayerSourceChoicePolicy.readyFinderRowRelation(row, observation: checked, current: playback, mode: .apple) == nil)
        await #expect(throws: PlayerSourceChoicePolicy.ReadyFinderRefusal.refusedCopy(.apple)) {
            try await PlayerSourceChoicePolicy.selection(id: reissued.id, currentID: failed.id,
                isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, refusals: { refusals })
        }
        #expect(try await PlayerSourceChoicePolicy.selection(id: alternate.id, currentID: failed.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, refusals: { refusals }) == .switchTo(alternate))
        #expect(try await PlayerSourceChoicePolicy.selection(id: reissued.id, currentID: failed.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .ksPlayerDirect }, refusals: { refusals }) == .switchTo(reissued))
        let sameBase = failed.withRecoveryContext(nil).withStreamURL(try #require(URL(string: "https://fixture.invalid/opaque?file=second")))
        #expect(sameBase.id == failed.id)
        #expect(!refusals.contains(sameBase, in: .apple))
        #endif
    }

    #if os(visionOS) && !VPSTUDIO_SOURCE_REFUSAL_BASELINE
    @Test(arguments: [false, true])
    func refusedCopyFinderLabelsKeepTheRealAlternativeReachable(largest: Bool) throws {
        let copy = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Episode 4", cached: true)
        let alternate = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Alternate Cut", cached: true)
        let blocked = try #require(PlayerSourceChoicePolicy.ReadyFinderRefusal.refusedCopy(.apple).playbackRestriction)
        var taps = 0
        let width: CGFloat = largest ? 420 : 610
        let view = VStack(spacing: 10) {
            PlayerReadySourceFinderRow(source: copy, isOpening: false, isSelected: false, restriction: blocked) { taps += 1 }
            PlayerReadySourceFinderRow(source: alternate, isOpening: false, isSelected: false, restriction: nil) { taps += 1 }
        }
        .padding(12)
        .frame(width: width)
        .background(VPColor.abyss)
        .environment(\.colorScheme, .dark)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(taps == 0 && image.size.width == width && !blocked.showsSettings)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_REFUSED_COPY_RENDER"] {
            try #require(image.pngData()).write(to: URL(filePath: folder)
                .appendingPathComponent(largest ? "copy-largest.png" : "copy-standard.png"))
        }
    }
    #endif

    @Test func sourceRowsUseTheReleaseNameAndTheSavedEngine() {
        let blocked = stream("Film.avi")
        let direct = stream("Film.mp4")
        let bridge = stream("Film.mkv")
        #expect(PlayerSourceChoicePolicy.route(for: blocked, mode: nil) == .checkingEngine)
        #expect(PlayerSourceChoicePolicy.route(for: blocked, mode: .apple) == .requiresKSPlayer)
        #expect(PlayerSourceChoicePolicy.route(for: blocked, mode: .ksPlayerDirect) == .ksPlayer)
        #expect(PlayerSourceChoicePolicy.route(for: direct, mode: .apple) == .avPlayer)
        #expect(PlayerSourceChoicePolicy.route(for: bridge, mode: .apple) == .avPlayer)
    }

    @Test func menuKeepsExactReleaseIdentityForEqualQualityAndFiltersByScope() {
        let current = stream("Current.mp4")
        let first = stream("North.Wind.1080p.mp4")
        let second = stream("North.Wind.1080p.avi")
        let queue = [current, first, second, first, current]
        #expect(first.qualityBadge == second.qualityBadge)
        let apple = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue,
            mode: .apple, scope: .standard)
        #expect(apple.map(\.stream.fileName) == [first.fileName, second.fileName])
        #expect(apple.map(\.route) == [.avPlayer, .requiresKSPlayer])
        let direct = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue,
            mode: .ksPlayerDirect, scope: .standard)
        #expect(direct.map(\.id) == apple.map(\.id))
        #expect(direct.map(\.route) == [.ksPlayer, .ksPlayer])
        #expect(PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue,
            mode: .apple, scope: .downloadsOnly).isEmpty)
    }

    @Test func expandedCandidatesRefineTheExistingRoutesWithoutChangingTheSourceChoice() async throws {
        let current = stream("Current.mp4")
        let stereo = stream("Half SBS 3D.mp4")
        let mkv = stream("Festival Curated.mkv")
        let mp4 = stream("Festival Archive.mp4")
        let unsupported = stream("Festival Legacy.avi")
        let queue = [current, stereo, mkv, mp4, unsupported]
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .apple, scope: .standard)
        // PlayerEngineSelector.engineOrder: frame-packed 3D (SBS, OU) plays in VPStudio Player,
        // so its row is a VPStudio Player route and not an Expanded View option at all.
        #expect(rows.map(\.expansionOption) == [nil, .candidate, .candidate, nil])
        #expect(rows.map(\.route) == [.ksPlayer, .avPlayer, .avPlayer, .requiresKSPlayer])
        let inventory = PlayerSourceChoicePolicy.VersionInventory(rows)
        let filter = PlayerSourceChoicePolicy.VersionFilter(onlyExpandedCandidates: true)
        #expect(filter.isActive)
        #expect(inventory.matching(filter).map(\.id) == [mkv.id, mp4.id])
        #expect(inventory.matching(.init(name: "Curated", onlyExpandedCandidates: true)).map(\.id) == [mkv.id])
        #expect(inventory.matching(.init(name: "Legacy", onlyExpandedCandidates: true)).isEmpty)
        #expect(inventory.matching(.init()).map(\.id) == rows.map(\.id))

        let direct = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .ksPlayerDirect, scope: .standard)
        #expect(PlayerSourceChoicePolicy.VersionInventory(direct).matching(filter).isEmpty)
        let offered = try #require(inventory.matching(filter).first)
        let selection = try await PlayerSourceChoicePolicy.selection(id: offered.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, expectedRoute: offered.route)
        #expect(selection == .switchTo(mkv))
        let changedMode = try await PlayerSourceChoicePolicy.selection(id: offered.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .ksPlayerDirect }, expectedRoute: offered.route)
        #expect(changedMode == .routeChanged)
    }

    @Test func episodeFileCoverageFilterPreservesOtherFiltersAndDoesNotInferFromURL() throws {
        var standalone = Fixtures.stream(url: "https://8.8.8.8/provider", fileName: "Episode S02E04.mp4")
        standalone.quality = .hd1080p
        var combined = Fixtures.stream(url: "https://8.8.8.8/provider", fileName: "Episode S02E02-E04.mp4")
        combined.quality = .hd1080p
        var opaque = Fixtures.stream(url: "https://8.8.8.8/Show.S02E01E04.mkv", fileName: "Different cut.mp4")
        opaque.quality = .hd720p
        let movieContext = try #require(StreamRecoveryContext(infoHash: String(repeating: "a", count: 40), mediaType: .movie))
        let movie = Fixtures.stream(url: "https://8.8.8.8/movie", fileName: "Movie.S02E01E04.mp4", recoveryContext: movieContext)
        #expect(PlayerSourceChoicePolicy.combinedEpisodeLabel(for: movie) == nil)

        let rows = PlayerSourceChoicePolicy.menuRows(currentID: "absent",
            in: [combined, standalone, opaque, movie], mode: .apple, scope: .standard)
        let inventory = PlayerSourceChoicePolicy.VersionInventory(rows)
        #expect(inventory.hasCombinedFiles)
        #expect(inventory.matching(.init()).map(\.id) == rows.map(\.id))
        let filter = PlayerSourceChoicePolicy.VersionFilter(hidesCombinedFiles: true)
        #expect(filter.isActive)
        #expect(inventory.matching(filter).map(\.id) == [standalone.id, opaque.id, movie.id])
        let exact = PlayerSourceChoicePolicy.VersionFilter(name: "Episode", resolution: .hd1080p,
            onlyExpandedCandidates: true, hidesCombinedFiles: true)
        let result = try #require(inventory.matching(exact).first)
        #expect(result.stream == standalone && result.route == .avPlayer)
        #expect(inventory.matching(exact).count == 1)
    }

    @Test func versionFinderRefinesAllSessionRowsWithoutChangingTheirRoutes() async throws {
        let current = stream("Current.Dual.Audio.mp4")
        var shorter = stream("North.Wind.Extended.Dual.Audio.mp4")
        shorter.quality = .hd1080p
        var ultra = stream("North.Wind.Extended.Dual.Audio.4K.mp4")
        ultra.quality = .uhd4k
        var unavailable = stream("North.Wind.Direct.Dual.Audio.avi")
        unavailable.quality = .hd1080p
        let unrelatedLink = stream("North.Wind.Broadcast.mp4")
            .withStreamURL(URL(string: "https://fixtures.example/dual-audio")!)
        let queue = [current, ultra, unrelatedLink] + (1...48).map { stream("North.Wind.Release.\($0).mp4") }
            + [unavailable, shorter, shorter]
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .apple, scope: .standard)
        let inventory = PlayerSourceChoicePolicy.VersionInventory(rows)
        #expect(inventory.resolutions == [.uhd4k, .hd1080p])
        #expect(inventory.matching(.init(name: "...")).map(\.id) == rows.map(\.id))
        #expect(inventory.matching(.init(name: "Ｄúal - AUDIO")).map(\.id) == [ultra.id, unavailable.id, shorter.id])
        let matches = inventory.matching(.init(name: "Ｄúal - AUDIO", resolution: .hd1080p))
        #expect(matches.map(\.id) == [unavailable.id, shorter.id])
        #expect(matches.map(\.route) == [.requiresKSPlayer, .avPlayer])
        #expect(inventory.matching(.init(name: "Dual Audio", resolution: .sd480p)).isEmpty)
        let choice = try #require(matches.first(where: { $0.route.canSelect }))
        let selected = try await PlayerSourceChoicePolicy.selection(id: choice.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, expectedRoute: choice.route)
        #expect(selected == .switchTo(shorter))
        let offline = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue, mode: .apple, scope: .downloadsOnly)
        #expect(PlayerSourceChoicePolicy.VersionInventory(offline).matching(.init(name: "Dual Audio")).isEmpty)
    }

    @Test func failedSessionCanReviewBlockedSourcesButDoesNotOfferAnEmptyOrOutOfScopePanel() throws {
        let current = stream("Movie.mp4")
        let alternative = stream("Alternate.avi")
        let queue = [current, alternative]
        let context = try #require(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: "ep1", queue: queue, scope: .standard))
        #expect(context.sourceID == current.id && context.episodeID == "ep1")
        #expect(PlayerSourceChoicePolicy.failureContext(state: .preparing, currentID: current.id,
            episodeID: "ep1", queue: queue, scope: .standard) == nil)
        #expect(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: "ep1", queue: [current], scope: .standard) == nil)
        #expect(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: "ep1", queue: queue, scope: .downloadsOnly) == nil)
        #expect(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: "ep1", queue: queue, scope: .serverHistory) == nil)
    }

    @Test func singleFailedVersionGoesStraightToFinderButReviewDoesNotAuthorizeDiscovery() throws {
        let current = stream("Movie.mp4")
        let blocked = stream("Another.avi")
        func context(_ queue: [StreamInfo], scope: PlaybackSessionScope = .standard,
                     saved: Bool = false) -> PlayerSourceChoicePolicy.FailureContext? {
            PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id, episodeID: nil,
                queue: queue, scope: scope, canSearchReady: true, canBrowseSavedMovies: saved)
        }
        let search = try #require(context([current]))
        let review = try #require(context([current, blocked]))
        #expect(search.opensReadyFinder && !review.opensReadyFinder)
        #expect(context([]) == search && context([current, current]) == search)
        let panel = PlayerSourceChoicePolicy.FailurePanel(context: review)
        #expect(!panel.isCurrent(presented: panel, failure: search))
        #expect(context([current], scope: .downloadsOnly, saved: true)?.opensReadyFinder == false)
        for scope: PlaybackSessionScope in [.downloadsOnly, .serverHistory, .cloudTransfer] {
            #expect(context([current], scope: scope) == nil)
        }
    }

    @Test func rejectedCopiesMoveBehindNewChoicesForTheRefusingPlayer() throws {
        func direct(_ number: Int) -> TorrentResult {
            var row = Fixtures.torrent(hash: "direct-\(number)", title: "Same label")
            row.directStreamURL = "https://8.8.8.8/edition-\(number).mp4"
            return row
        }
        let current = direct(1)
        let rejected = direct(2)
        let first = direct(3)
        let second = direct(4)
        let cached = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Same label", cached: true)
        let shown = [current, first, rejected, cached, second]
        let playing = try #require(current.directStreamInfo)
        let other = try #require(rejected.directStreamInfo)
        let failure = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: playing, hasFailed: true,
            refusals: .init(files: [.apple: [other]]))
        let observed = [cached.id: PlayerSourceChoicePolicy.ReadyFinderObservation(row: cached, resolved: playing)]
        let results = PlayerSourceChoicePolicy.RecoveryResults(shown, current: failure, mode: .apple, observations: observed)
        #expect(results.rows == [first, second, current, rejected, cached])
        #expect(results.knownUnavailable == 3)
        let unknown = PlayerSourceChoicePolicy.RecoveryResults(shown, current: failure, mode: .ksPlayerDirect, observations: [:])
        #expect(unknown.rows == [first, rejected, cached, second, current])
        let active = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: playing, hasFailed: false)
        #expect(PlayerSourceChoicePolicy.RecoveryResults(shown, current: active, mode: .apple, observations: observed).rows == shown)

        let fallback = PlayerSourceChoicePolicy.ReadyFinderPlayback(stream: playing, hasFailed: false,
            refusals: .init(files: [.apple: [playing]]))
        let recovered = PlayerSourceChoicePolicy.RecoveryResults(shown, current: fallback, mode: .apple, observations: observed)
        #expect(recovered.rows == [first, rejected, second, current, cached] && recovered.knownUnavailable == 2)
        for mode in [PlayerPlaybackMode.ksPlayerDirect, nil] {
            let otherMode = PlayerSourceChoicePolicy.RecoveryResults(shown, current: fallback, mode: mode, observations: observed)
            #expect(otherMode.rows == shown && otherMode.knownUnavailable == 0)
        }
        var updated = cached
        updated.seeders += 12
        updated.leechers += 7
        let proof = try #require(observed[cached.id])
        #expect(PlayerSourceChoicePolicy.readyFinderRowRelation(updated, observation: proof, current: fallback,
            mode: .apple) == .refusedCopy(.apple))
        #expect(PlayerSourceChoicePolicy.isCurrentReadyFinderRow(updated, observation: proof, current: active))
        updated.cachedOnService = DebridServiceType.allDebrid.rawValue
        #expect(updated.id == cached.id)
        #expect(PlayerSourceChoicePolicy.readyFinderRowRelation(updated, observation: proof, current: fallback,
            mode: .apple) == nil)
    }

    @Test func aChoiceCannotEscapeAClosedOrReopenedFailurePanel() async throws {
        let current = stream("Movie.mp4")
        let alternate = stream("Alternate.mp4")
        let queue = [current, alternate]
        let context = try #require(PlayerSourceChoicePolicy.failureContext(state: .failed, currentID: current.id,
            episodeID: "ep1", queue: queue, scope: .standard))
        let first = PlayerSourceChoicePolicy.FailurePanel(context: context)
        let reopened = PlayerSourceChoicePolicy.FailurePanel(context: context)
        var presented: PlayerSourceChoicePolicy.FailurePanel? = first
        var reads = 0
        let selection = try await PlayerSourceChoicePolicy.selection(id: alternate.id, currentID: current.id,
            isCurrent: { first.isCurrent(presented: presented, failure: context) },
            currentQueue: { reads += 1; return queue },
            readMode: { presented = reopened; return .apple }, expectedRoute: .avPlayer)
        #expect(selection == .obsolete && reads == 0)
        #expect(!first.isCurrent(presented: nil, failure: context))
        #expect(!first.isCurrent(presented: first, failure: nil))
        #expect(!first.isCurrent(presented: first, failure: .init(sourceID: current.id, episodeID: "ep2")))
        #expect(reopened.isCurrent(presented: presented, failure: context))
    }

    @Test func backingOutWhileAWindowedSourceIsCheckingCannotSwitchTheMovie() async throws {
        let current = stream("Current.mp4")
        let first = stream("First.mp4")
        let second = stream("Second.mp4")
        let context = PlayerSourceChoicePolicy.WindowedContext(sourceID: current.id, sourceRevision: UUID(),
            episodeID: "s2e4", scope: .standard)
        let chooser = PlayerSourceChoicePolicy.WindowedSelection()
        chooser.begin(.init(stream: first, route: .avPlayer), context: context)
        let pending = try #require(chooser.request)
        let (started, markStarted) = AsyncStream<Void>.makeStream()
        let (released, release) = AsyncStream<Void>.makeStream()
        var accepted: [StreamInfo] = []
        let task = Task {
            await chooser.resolve(pending, confirm: { request, ownsRequest in
                #expect(request.context == context && request.row.stream == first && ownsRequest())
                markStarted.yield(())
                for await _ in released { break }
                #expect(!ownsRequest())
                // Even a lower-level check that ignores cancellation can't
                // adopt its result after returning to a new source page.
                return .accepted(first, mode: .apple)
            }, accept: { _, stream, _, _ in accepted.append(stream); return nil })
        }
        var start = started.makeAsyncIterator()
        _ = await start.next()
        chooser.begin(.init(stream: second, route: .avPlayer), context: context)
        #expect(chooser.request?.id == pending.id)

        chooser.retire()
        chooser.begin(.init(stream: second, route: .avPlayer), context: context)
        let reopened = try #require(chooser.request)
        release.yield(())
        release.finish()
        await task.value
        #expect(accepted.isEmpty && chooser.request?.id == reopened.id && chooser.error == nil)

        await chooser.resolve(reopened, confirm: { request, _ in .accepted(request.row.stream, mode: .ksPlayerDirect) },
                              accept: { request, stream, mode, duration in
            #expect(request.context == context && mode == .ksPlayerDirect)
            #expect(duration == nil)
            accepted.append(stream)
            return nil
        })
        #expect(accepted == [second] && chooser.request == nil)
    }

    @Test func aRefusedDownloadStaysInTheWindowedChooserAndAnotherSourceCanBeSelected() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "source-chooser-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = stream("Current.mp4")
        let broken = try makeBrokenAVI(in: directory)
        let next = stream("Alternate.mp4")
        let context = PlayerSourceChoicePolicy.WindowedContext(sourceID: current.id, sourceRevision: UUID(),
            episodeID: "s2e4", scope: .standard)
        let chooser = PlayerSourceChoicePolicy.WindowedSelection()
        var accepted: [StreamInfo] = []
        chooser.begin(.init(stream: broken, route: .avPlayer), context: context)
        let request = try #require(chooser.request)
        await chooser.resolve(request, confirm: { request, ownsRequest in
            let outcome = try? await PlayerSourceChoicePolicy.selection(id: request.row.id,
                currentID: request.context.sourceID, isCurrent: ownsRequest, currentQueue: { [current, broken, next] },
                readMode: { .apple }, expectedRoute: request.row.route)
            #expect(outcome == .unavailable)
            return .refused("Your video hasn’t changed.")
        }, accept: { _, stream, _, _ in accepted.append(stream); return nil })
        #expect(accepted.isEmpty && chooser.request == nil && chooser.error == "Your video hasn’t changed.")
        chooser.dismissError("Old failure")
        #expect(chooser.error == "Your video hasn’t changed.")
        chooser.dismissError("Your video hasn’t changed.")
        #expect(accepted.isEmpty && chooser.request == nil && chooser.error == nil)
        chooser.begin(.init(stream: next, route: .avPlayer), context: context)
        chooser.dismissError("Your video hasn’t changed.")
        #expect(chooser.request?.row.stream == next && chooser.error == nil)
    }

    @Test(arguments: [false, true], ["steady", "transitioned", "cycled"])
    func finishingOrReplayingDuringAWindowedCheckDoesNotChangeItsIntent(wasFinished: Bool, transition: String) async throws {
        typealias Policy = PlayerSourceChoicePolicy
        let current = stream("Current.mp4"), alternate = stream("Alternate.mp4")
        let context = Policy.WindowedContext(sourceID: current.id, sourceRevision: UUID(),
            episodeID: "s2e4", scope: .standard)
        let chooser = Policy.WindowedSelection()
        let engine = VPPlayerEngine()
        engine.hasPlaybackEnded = wasFinished
        func snapshot() -> Policy.CompletionBoundary {
            .init(wasFinished: engine.hasPlaybackEnded, revision: engine.playbackCompletionRevision)
        }
        let boundary = snapshot()
        chooser.begin(.init(stream: alternate, route: .avPlayer), context: context, completion: boundary)
        let request = try #require(chooser.request)
        let confirmation = HeldConfirmation()
        var playhead = 110.0
        var applied: [TimeInterval] = []
        let task = Task {
            await chooser.resolve(request, confirm: { request, _ in
                await confirmation.hold(request.id)
                return .accepted(alternate, mode: .apple)
            }, accept: { request, _, _, _ in
                if let change = request.completion.change(comparedTo: snapshot()) { return change.localizedDescription }
                applied.append(request.completion.wasFinished ? 0 : playhead)
                return nil
            })
        }
        var began = confirmation.started.makeAsyncIterator()
        let started = await began.next()
        #expect(started == request.id && applied.isEmpty)
        if transition == "steady" {
            engine.hasPlaybackEnded = wasFinished  // duplicate observer notification
            #expect(snapshot() == boundary)
        } else {
            engine.hasPlaybackEnded.toggle()
            if transition == "cycled" { engine.hasPlaybackEnded.toggle() }
            #expect(snapshot().revision > boundary.revision)
        }
        playhead = 124
        confirmation.release()
        await task.value
        if transition == "steady" {
            #expect(chooser.error == nil && applied == [wasFinished ? 0 : 124])
        } else {
            let refusal: Policy.CompletionBoundary.Change = engine.hasPlaybackEnded ? .finished : .restarted
            #expect(chooser.error == refusal.localizedDescription && applied.isEmpty)
        }
        #expect(chooser.request == nil)
    }

    @Test(arguments: [false, true])
    func aPreparedExpandedVersionIsDiscardedIfTheMovieFinishesOrReplays(wasFinished: Bool) async throws {
        typealias Boundary = PlayerSourceChoicePolicy.CompletionBoundary
        var current = "working", discarded: [String] = []
        var finished = wasFinished
        let boundary = Boundary(wasFinished: wasFinished)
        let hold = HeldConfirmation()
        let task = Task { () -> Boundary.Change? in
            do {
                try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                    await hold.hold(UUID())
                    return "detached candidate"
                }, commit: { candidate in
                    if let change = boundary.change(comparedTo: .init(wasFinished: finished, revision: 1)) { throw change }
                    current = candidate
                }, discard: { discarded.append($0) })
                return nil
            } catch { return error as? Boundary.Change }
        }
        var started = hold.started.makeAsyncIterator()
        _ = await started.next()
        #expect(current == "working" && discarded.isEmpty)
        finished.toggle()
        hold.release()
        #expect(await task.value == (wasFinished ? .restarted : .finished))
        #expect(current == "working" && discarded == ["detached candidate"])
    }

    @Test func cancelCheckKeepsTheWindowedChooserAndObsoletesOnlyThatRequest() async throws {
        let current = stream("Current.mp4"), first = stream("First.mp4"), second = stream("Second.mp4")
        let chooser = PlayerSourceChoicePolicy.WindowedSelection()
        let context = PlayerSourceChoicePolicy.WindowedContext(sourceID: current.id, sourceRevision: UUID(),
            episodeID: "s2e4", scope: .standard)
        chooser.begin(.init(stream: first, route: .avPlayer), context: context)
        let pending = try #require(chooser.request)
        let held = HeldConfirmation()
        var commits: [String] = []
        let task = Task {
            await chooser.resolve(pending, confirm: { request, _ in
                await held.hold(request.id)
                return .accepted(first, mode: .apple)
            }, accept: { _, stream, _, _ in commits.append(stream.id); return nil })
        }
        var started = held.started.makeAsyncIterator()
        let startedID = await started.next()
        #expect(startedID == pending.id)
        chooser.cancel(pending.id)
        #expect(chooser.request == nil && chooser.error == nil)
        chooser.begin(.init(stream: second, route: .avPlayer), context: context)
        let replacement = try #require(chooser.request)
        chooser.cancel(pending.id) // obsolete button callback
        held.release()
        await task.value
        #expect(commits.isEmpty && chooser.request?.id == replacement.id)
        await chooser.resolve(replacement, confirm: { _, _ in .accepted(second, mode: .apple) },
            accept: { _, stream, _, _ in commits.append(stream.id); return nil })
        #expect(commits == [second.id])
    }

    @Test func labelShowsKnownOriginAndSizeWithoutExposingDeliveryURL() {
        var candidate = stream("  North.Wind.mp4  ").withStreamURL(URL(string: "https://fixture.invalid/signed?token=mock")!)
        candidate.debridService = "torbox"
        candidate.sizeBytes = 1_073_741_824
        #expect(PlayerSourceChoicePolicy.displayName(for: candidate) == "North.Wind.mp4")
        let metadata = PlayerSourceChoicePolicy.metadata(for: candidate)
        #expect(metadata == "TorBox · \(candidate.qualityBadge) · 1.0 GB")
        #expect(PlayerSourceChoicePolicy.metadata(for: candidate, currentEngine: .ksPlayer)
            == "Current player: VPStudio Player · \(metadata)")
        #expect(!metadata.contains("fixture.invalid") && !metadata.contains("token"))
        #expect(PlayerSourceChoicePolicy.metadata(for: candidate.markingTrustedConfiguredServerURL()).hasPrefix("YAWF Stream · "))
    }

    @Test func tappingAnAVPlayerRowDoesNotStartDirectWhenTheSettingChanges() async throws {
        let current = stream("Current.mp4")
        let alternate = stream("Alternate.mp4")
        let queue = [current, alternate]
        let offered = try #require(PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue,
            mode: .apple, scope: .standard).first)
        #expect(try await PlayerSourceChoicePolicy.selection(id: offered.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .ksPlayerDirect },
            expectedRoute: offered.route) == .routeChanged)
        #expect(try await PlayerSourceChoicePolicy.selection(id: offered.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple },
            expectedRoute: offered.route) == .switchTo(alternate))
    }

    @Test func missingLocalFileIsNotASelectableNativeOrCompatibilitySource() throws {
        let missing = URL(fileURLWithPath: NSTemporaryDirectory()).appendingPathComponent("absent-\(UUID()).mp4")
        let stale = stream("Film.mp4").withStreamURL(missing)
        #expect(PlayerSourceChoicePolicy.route(for: stale, mode: .apple) == .unavailable)
        #expect(PlayerSourceChoicePolicy.route(for: stale, mode: .ksPlayerDirect) == .unavailable)
    }

    @Test func recoverySkipsUnsupportedAlternativesAndChecksEarlierSourcesOnce() {
        let first = stream("First.mp4")
        let failed = stream("Current.mov")
        let directOnly = stream("Alternative.avi")
        let queue = [first, failed, directOnly]
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id, in: queue,
            mode: .apple, scope: .standard, excluding: []) == first)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id, in: queue,
            mode: .apple, scope: .standard, excluding: [first.id]) == nil)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: first.id, in: queue,
            mode: .apple, scope: .standard, excluding: [failed.id]) == nil)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id, in: queue,
            mode: .ksPlayerDirect, scope: .standard, excluding: []) == directOnly)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: "retired", in: queue,
            mode: .apple, scope: .standard, excluding: []) == nil)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id, in: [first, failed],
            mode: .apple, scope: .standard, excluding: []) == first)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id, in: [failed],
            mode: .apple, scope: .standard, excluding: []) == nil)
    }

    @Test(arguments: [(NativePlaybackStartupIssue.bridge(.unusableIndex), true), (.bridge(.unsupportedTracks), true),
                      (.bridge(.unableToPrepare), false), (.bridge(.busy), false),
                      (.delivery(.linkUnavailable), false), (.delivery(.unusableRanges), false),
                      (.unsupportedRoute(.apple), true)])
    func nextSourceOnlySkipsReissuedLinksWhenTheFileItselfFailed(fixture: (NativePlaybackStartupIssue, Bool)) async throws {
        let (issue, skipsReissue) = fixture
        let resolved = StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            seasonNumber: 2, episodeNumber: 4, mediaID: "tt1234567", mediaType: .series,
            resolvedDebridService: "tb", resolvedFileName: "Season 2/Episode 4.mkv",
            resolvedFileSizeBytes: 10_000, resolutionAuthority: .yawfStream)
        let failed = stream("Episode 4.mkv").withRecoveryContext(resolved)
        let reissued = failed.withStreamURL(URL(string: "https://cdn.example.org/reissued")!)
        var differentCut = failed.withStreamURL(URL(string: "https://cdn.example.org/alternate")!)
        differentCut.recoveryContext?.resolvedFileName = "Extended/Season 2/Episode 4.mkv"
        let queue = [failed, reissued, differentCut]
        try #require(Set(queue.map(\.id)).count == 3)
        let attempts = PlayerSourceChoicePolicy.RecoveryAttempts()
        let rejected = attempts.rejectingCopies(including: failed.id, issue: issue)
        let preferred = skipsReissue ? differentCut : reissued

        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id, in: queue,
            mode: .apple, scope: .standard, excluding: attempts.sourceIDs, rejectingCopiesOf: rejected) == preferred)
        let recovery = try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id,
            excluding: { _ in attempts.sourceIDs }, rejectingCopiesOf: { $0 == .apple ? rejected : [] },
            scope: .standard, isCurrent: { true }, currentQueue: { queue }, readMode: { .apple })
        #expect(recovery.selection == .switchTo(preferred))
        let direct = try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id,
            excluding: { _ in [] }, rejectingCopiesOf: { $0 == .apple ? rejected : [] },
            scope: .standard, isCurrent: { true }, currentQueue: { queue }, readMode: { .ksPlayerDirect })
        #expect(direct.selection == .switchTo(reissued))
        #expect(try await PlayerSourceChoicePolicy.selection(id: reissued.id, currentID: failed.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }) == .switchTo(reissued))
    }

    @Test func nextSourceForAnExplicitAVPlayerRefusalWillNotSwitchToDirect() async throws {
        let failed = stream("Failed.wmv")
        let unavailable = stream("Next.flv")
        let native = stream("Alternate.mp4")
        let queue = [failed, unavailable, native]
        let required = NativePlaybackStartupIssue.unsupportedRoute(.apple).refusedRetryMode
        let first = try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id,
            excluding: { _ in [] }, scope: .standard, isCurrent: { true }, currentQueue: { queue },
            readMode: { .apple }, requiredSavedMode: required)
        #expect(first.selection == .switchTo(native))

        var queueReads = 0
        let changed = try await PlayerSourceChoicePolicy.recoverySelection(after: failed.id,
            excluding: { _ in [] }, scope: .standard, isCurrent: { true },
            currentQueue: { queueReads += 1; return queue },
            readMode: { .ksPlayerDirect }, requiredSavedMode: required)
        #expect(changed.selection == .routeChanged && queueReads == 0)
    }

    @Test func laterRecoverySkipsAliasesOfAlreadyRejectedCopiesWithoutGuessingIdentity() async throws {
        let proof = StreamRecoveryContext(infoHash: String(repeating: "a", count: 40),
            mediaID: "tt1234567", mediaType: .movie, resolvedDebridService: "tb",
            resolvedFileName: "Film.mkv", resolvedFileSizeBytes: 10_000, resolutionAuthority: .yawfStream)
        let failed = stream("Film.mkv").withRecoveryContext(proof)
        let reissued = failed.withStreamURL(URL(string: "https://cdn.example.org/reissued")!)
        var current = failed.withStreamURL(URL(string: "https://cdn.example.org/current")!)
        current.recoveryContext?.infoHash = String(repeating: "b", count: 40)
        var unknown = failed.withStreamURL(URL(string: "https://cdn.example.org/unknown")!)
        unknown.recoveryContext?.resolvedFileSizeBytes = nil
        var otherProvider = failed.withStreamURL(URL(string: "https://cdn.example.org/other-provider")!)
        otherProvider.recoveryContext?.resolvedDebridService = "rd"
        let delivery: NativePlaybackStartupIssue = .delivery(.linkUnavailable)
        var attempts = PlayerSourceChoicePolicy.RecoveryAttempts()
        attempts.record(failed.id, issue: .bridge(.unusableIndex))
        let rejected = attempts.rejectingCopies(including: current.id, issue: delivery)
        #expect(rejected == [failed.id])
        let queue = [failed, current, reissued, unknown, otherProvider]
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id, in: queue,
            mode: .apple, scope: .standard, excluding: attempts.sourceIDs, rejectingCopiesOf: rejected) == unknown)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id, in: queue,
            mode: .apple, scope: .standard, excluding: attempts.sourceIDs.union([unknown.id]),
            rejectingCopiesOf: rejected) == otherProvider)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id,
            in: [failed, current, reissued], mode: .apple, scope: .standard,
            excluding: attempts.sourceIDs, rejectingCopiesOf: rejected) == nil)
    }

    @Test func localRecoverySkipsTheSameManagedCopyNotTheSameFilename() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        func download(in subfolder: String) throws -> StreamInfo {
            let folder = root.appendingPathComponent(subfolder)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let file = folder.appendingPathComponent("Film.mkv")
            let bytes = Data("ready local candidate".utf8)
            try bytes.write(to: file)
            let task = DownloadTask(mediaId: "tt1234567", fileName: file.lastPathComponent,
                status: .completed, bytesWritten: Int64(bytes.count), totalBytes: Int64(bytes.count),
                destinationPath: file.path)
            return try #require(DownloadPlaybackPolicy.sessionRequest(for: task)?.stream)
        }
        let failed = try download(in: "first")
        var alias = failed
        alias.fileName = "Different catalog name.mkv"
        let different = try download(in: "second")
        #expect(alias.id != failed.id && alias.localCheckpointFingerprint == failed.localCheckpointFingerprint)
        #expect(different.fileName == failed.fileName && different.localCheckpointFingerprint != failed.localCheckpointFingerprint)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: failed.id,
            in: [failed, alias, different], mode: .apple, scope: .downloadsOnly,
            excluding: [], rejectingCopiesOf: [failed.id]) == different)
    }

    @Test func serverHistoryRejectsAlternativesThatLoseReadyOnlyAuthority() async throws {
        let current = stream("Current.mp4")
        let untrusted = stream("Ready.mp4").withRecoveryContext(.init(infoHash: "fixture",
            resolutionAuthority: .yawfStream, reuseExistingTransferOnly: true))
        let ready = untrusted.markingTrustedConfiguredServerURL()
        let canCreateTransfer = ready.withRecoveryContext(.init(infoHash: "fixture",
            resolutionAuthority: .yawfStream, reuseExistingTransferOnly: false))
        let wrongAuthority = ready.withRecoveryContext(.init(infoHash: "fixture",
            resolutionAuthority: .localDebrid, reuseExistingTransferOnly: true))
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id,
            in: [current, untrusted, canCreateTransfer, wrongAuthority, ready],
            mode: .apple, scope: .serverHistory, excluding: []) == ready)
        var queue = [current, ready]
        #expect(try await PlayerSourceChoicePolicy.selection(id: ready.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: {
                queue = [current, canCreateTransfer]
                return .apple
            }, scope: .serverHistory) == .unavailable)
    }

    @Test func downloadsOnlyNeverChoosesOrOffersAnOnlineAlternative() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("source-scope-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = stream("Current.mp4")
        let online = stream("Online.mp4")
        var download = stream("Saved.mp4").withStreamURL(directory.appendingPathComponent("Saved.mp4"))
        download.debridService = "local"
        try Data("source admission fixture".utf8).write(to: download.streamURL)
        let queue = [current, online, download]
        #expect(PlayerSourceChoicePolicy.route(for: online, mode: .apple, scope: .downloadsOnly) == .unavailable)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id, in: queue,
            mode: .apple, scope: .downloadsOnly, excluding: []) == download)
        #expect(try await PlayerSourceChoicePolicy.selection(id: online.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue },
            readMode: { .apple }, scope: .downloadsOnly) == .unavailable)
        try FileManager.default.removeItem(at: download.streamURL)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id, in: queue,
            mode: .apple, scope: .downloadsOnly, excluding: []) == nil)
    }

    @Test func selectingADownloadChecksItsActualAVIIndexBeforeReplacingTheMovie() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "source-avi-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let movie = root.appending(path: "Fixtures/NativeMedia/NativeManagedIndexedAVI.avi")
        let current = stream("Current.mp4")
        var usable = stream("Real Cut.avi").withStreamURL(directory.appending(path: "Real Cut.avi"))
        usable.codec = .unknown
        usable.debridService = "local"
        usable.downloadedCopyFingerprint = "test-valid-copy"
        try FileManager.default.copyItem(at: movie, to: usable.streamURL)
        var broken = usable.withStreamURL(directory.appending(path: "Incomplete.avi"))
        broken.fileName = "Incomplete.avi"
        broken.downloadedCopyFingerprint = "test-incomplete-copy"
        try Data("not an indexed AVI".utf8).write(to: broken.streamURL)
        let queue = [current, broken, usable]
        #expect(NativeMediaVODSession.isUntaggedManagedAVI(broken))
        #expect(PlayerSourceChoicePolicy.route(for: broken, mode: .apple) == .avPlayer,
                "Metadata alone cannot know if the index is usable")
        #expect(try await PlayerSourceChoicePolicy.selection(id: broken.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, scope: .downloadsOnly,
            expectedRoute: .avPlayer) == .unavailable)
        #expect(try await PlayerSourceChoicePolicy.selection(id: usable.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, scope: .downloadsOnly,
            expectedRoute: .avPlayer) == .switchTo(usable))
        #expect(try await PlayerSourceChoicePolicy.selection(id: usable.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .ksPlayerDirect }, scope: .downloadsOnly,
            expectedRoute: .ksPlayer) == .switchTo(usable))
    }

    @Test func appleExpandedAndFailureRecoveryShareTheDownloadedIndexCheck() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "source-expanded-avi-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = stream("Current.mp4")
        let broken = try makeBrokenAVI(in: directory)
        var next = stream("Alternate.mp4").withStreamURL(directory.appending(path: "Alternate.mp4"))
        next.debridService = "local"
        try Data().write(to: next.streamURL)
        let queue = [current, broken, next]

        #expect(try await PlayerSourceChoicePolicy.selection(id: broken.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, scope: .downloadsOnly,
            expectedRoute: .avPlayer, requiresAppleExpanded: true) == .unavailable)
        #expect(try await PlayerSourceChoicePolicy.recoverySelection(after: current.id,
            excluding: { _ in [] }, scope: .downloadsOnly, isCurrent: { true }, currentQueue: { queue },
            readMode: { .apple }).selection == .switchTo(next))
        #expect(try await PlayerSourceChoicePolicy.recoverySelection(after: current.id,
            excluding: { _ in [next.id] }, scope: .downloadsOnly, isCurrent: { true }, currentQueue: { queue },
            readMode: { .apple }).selection == .unavailable)
    }

    @Test func aCheckedAVIIndexCannotApproveReplacementEvidenceAtTheSameURL() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "source-proof-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = stream("Current.mp4")
        let candidate = try makeBrokenAVI(in: directory)
        var changed = candidate
        changed.sizeBytes = (candidate.sizeBytes ?? 100) + 1
        #expect(changed.id == candidate.id && changed.streamURL == candidate.streamURL)
        #expect(changed.localCheckpointFingerprint == candidate.localCheckpointFingerprint)
        var queue = [current, candidate]
        let outcome = try await PlayerSourceChoicePolicy.selection(id: candidate.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue }, readMode: { .apple }, scope: .downloadsOnly,
            expectedRoute: .avPlayer, requiresAppleExpanded: true, verifyManagedAVI: { checked, _ in
                #expect(checked == candidate)
                queue[1] = changed
                return true
            })
        #expect(outcome == .obsolete)
    }

    @Test(arguments: ["steady", "headers", "authority", "ready-capability"])
    func stagedExpandedApprovalBindsTheRequestAndTheRuntimeProof(change: String) async throws {
        let playing = stream("Playing.mp4")
        var checked = stream("Alternate.mp4")
        checked.sizeBytes = 256
        switch change {
        case "headers": checked = checked.withRequestHeaders(["User-Agent": "First approved delivery"])
        case "ready-capability": checked = checked.markingTrustedConfiguredServerURL(issuedReadyFile: true)
        default: break
        }
        let final: StreamInfo
        switch change {
        case "headers": final = checked.withRequestHeaders(["User-Agent": "New delivery"])
        case "authority": final = checked.markingTrustedDebridDirectURL()
        case "ready-capability":
            var plain = stream("Alternate.mp4")
            plain.sizeBytes = checked.sizeBytes
            final = plain.markingTrustedConfiguredServerURL()
            #expect(checked.issuedReadyFileLength == 256 && final.issuedReadyFileLength == nil)
        default: final = checked
        }
        #expect(checked == final && checked.id == final.id && checked.streamURL == final.streamURL)
        #expect(PlayerSourceChoicePolicy.route(for: final, mode: .apple, requiresAppleExpanded: true) == .avPlayer)
        var live = checked
        var current = playing
        var discarded: [UUID] = []
        let original = UUID()
        do {
            try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                await Task.yield()
                live = final
                return original
            }, commit: { _ in
                guard PlayerSourceChoicePolicy.matchesCheckedDestination(checked, current: live) else {
                    throw PlayerSourceChoicePolicy.CheckedDestinationChanged()
                }
                current = live
            }, discard: { discarded.append($0) })
            #expect(change == "steady")
        } catch is PlayerSourceChoicePolicy.CheckedDestinationChanged {
            #expect(change != "steady")
        }
        #expect(current.id == (change == "steady" ? checked.id : playing.id))
        #expect(discarded == (change == "steady" ? [] : [original]))
    }

    @Test func checkedDestinationStillBindsTheExactDownloadAndProviderState() throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "source-approval-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        var checked = try makeBrokenAVI(in: directory)
        checked.managedDownloadID = "copy-on-device"
        var replacement = checked
        replacement.managedDownloadID = "different-download-record"
        #expect(replacement == checked && replacement.id == checked.id)
        #expect(!PlayerSourceChoicePolicy.matchesCheckedDestination(checked, current: replacement))
        replacement = checked
        replacement.downloadedCopyFingerprint = "different-copy"
        #expect(!PlayerSourceChoicePolicy.matchesCheckedDestination(checked, current: replacement))
        replacement = checked
        replacement.permitsUntaggedReadyAVIInspection.toggle()
        #expect(!PlayerSourceChoicePolicy.matchesCheckedDestination(checked, current: replacement))
        #expect(PlayerSourceChoicePolicy.matchesCheckedDestination(checked, current: checked))
    }

    #if os(visionOS)
    @Test func checkedSourceChangedNoticeRendersWithoutStartingASelection() throws {
        var dismissed = 0
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = PlayerSourceFailureBar(failure: .init(message: PlayerSourceChoicePolicy.CheckedDestinationChanged.message,
                retry: nil, dismiss: { dismissed += 1 }))
                .frame(width: 520)
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(Int(image.size.width.rounded()) == 520 && image.size.height >= 60)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_AV_SOURCE_APPROVAL_RENDER"] {
                let url = URL(fileURLWithPath: folder).appending(path: size.isAccessibilitySize ? "ax5.png" : "standard.png")
                try #require(image.pngData()).write(to: url)
            }
        }
        #expect(dismissed == 0)
    }
    #endif

    @Test func nextSourceSkipsAConfirmedShortCopyAndKeepsTheSavedTime() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "recovery-duration-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeDurationFixture("Failed.mp4", in: directory)
        let short = try makeDurationFixture("Broadcast Cut.mp4", in: directory)
        let long = try makeDurationFixture("Full Cut.mp4", in: directory)
        let queue = [current, stream("Out of scope.mp4"), short, long]
        let checkpoint = 95.5
        let saved = PlayerSourcePositionRecovery(owner: .init(streamID: current.id, episodeID: "s2e4", preparationID: UUID()),
            mismatch: .init(requested: checkpoint, duration: 60), requestsPlayback: true)
        var probes: [String] = []
        let result = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .downloadsOnly, isCurrent: { true }, currentQueue: { queue }, readMode: { .apple },
            position: { saved.handoff(to: $0.id)?.position }, loadDuration: { candidate in
                probes.append(candidate.id)
                let length = candidate.id == short.id ? checkpoint : 104.25
                return await .read(for: candidate, loadDuration: { _ in length })
            })
        #expect(result.selection == .switchTo(long))
        #expect(probes == [short.id, long.id])
        #expect(result.positionMismatch == nil)
        #expect(result.checkedDuration?.mismatch(position: 104.25, destination: long)
            == .init(requested: 104.25, duration: 104.25))
        let handoff = try #require(saved.handoff(to: long.id))
        #expect(handoff.matches(streamID: long.id, episodeID: "s2e4"))
        #expect(handoff.position == checkpoint && handoff.requestsPlayback)
    }

    @Test func nextSourceReportsShortCopyAndKeepsOneRecoveryActionBounded() async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "recovery-budget-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeDurationFixture("Failed.mp4", in: directory)
        let alternatives = try (1...5).map { try makeDurationFixture("Cut \($0).mp4", in: directory) }
        var probes: [String] = []
        let result = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .downloadsOnly, isCurrent: { true }, currentQueue: { [current] + alternatives }, readMode: { .apple },
            position: { _ in 95.5 }, loadDuration: { candidate in
                probes.append(candidate.id)
                let length = candidate.id == alternatives.last?.id ? 104.25 : 72.25
                return await .read(for: candidate, loadDuration: { _ in length })
            })
        #expect(result.selection == .unavailable && result.checkedDuration == nil)
        #expect(result.positionMismatch == .init(requested: 95.5, duration: 72.25))
        #expect(probes == alternatives.prefix(4).map(\.id))
    }

    @Test(arguments: ["engine", "owner", "copy", "position", "removed"])
    func obsoleteDurationCheckCannotTryOrSwitchAnotherCopy(change: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "recovery-owner-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = try makeDurationFixture("Failed.mp4", in: directory)
        let short = try makeDurationFixture("Short.mp4", in: directory)
        let long = try makeDurationFixture("Full.mp4", in: directory)
        var queue = [current, short, long]
        var position = 95.5
        var ownsRequest = true
        var modeUnchanged = true
        var probes: [String] = []
        let result = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .downloadsOnly, isCurrent: { ownsRequest }, currentQueue: { queue }, readMode: { .apple },
            isModeCurrent: { modeUnchanged }, position: { _ in position }, loadDuration: { candidate in
                probes.append(candidate.id)
                let proof = await PlayerSourcePositionMismatch.CheckedLocalDuration.read(for: candidate, loadDuration: { _ in 72.25 })
                switch change {
                case "engine": modeUnchanged = false
                case "owner": ownsRequest = false
                case "copy": queue[1].downloadedCopyFingerprint = "new-copy"
                case "removed": queue.removeFirst()
                default: position = 70
                }
                return proof
            })
        #expect(result.selection == (change == "engine" ? .routeChanged : .obsolete))
        #expect(probes == [short.id])
        #expect(result.positionMismatch == nil && result.checkedDuration == nil)
    }

    @Test(arguments: [PlayerPlaybackMode.apple, .ksPlayerDirect])
    func remoteRecoveryDoesNotCheckDurationBeforeStartup(mode: PlayerPlaybackMode) async throws {
        let current = stream("Current.mp4")
        let next = stream("Alternate.mp4")
        let result = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .standard, isCurrent: { true }, currentQueue: { [current, next] }, readMode: { mode },
            position: { _ in 95.5 }, loadDuration: { _ in
                Issue.record("A queued remote source must not add a duration request.")
                return nil
            })
        #expect(result.selection == .switchTo(next) && result.checkedDuration == nil)
    }

    private func makeDurationFixture(_ name: String, in directory: URL) throws -> StreamInfo {
        var download = stream(name).withStreamURL(directory.appending(path: name))
        download.debridService = "local"
        download.downloadedCopyFingerprint = name
        try Data("duration metadata stub".utf8).write(to: download.streamURL)
        return download
    }

    @Test(arguments: ["engine", "panel", "copy"])
    func oldIndexProofCannotSwitchAChangedEnginePanelOrCopy(change: String) async throws {
        let directory = FileManager.default.temporaryDirectory.appending(path: "source-owned-avi-\(UUID())")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let current = stream("Current.mp4")
        let broken = try makeBrokenAVI(in: directory)
        var live = broken
        var mode: PlayerPlaybackMode = .apple
        var panelOwnsRequest = true
        var reads = 0
        let result = try await PlayerSourceChoicePolicy.selection(id: broken.id, currentID: current.id,
            isCurrent: { panelOwnsRequest }, currentQueue: { [current, live] }, readMode: {
                reads += 1
                return mode
            }, scope: .downloadsOnly, expectedRoute: .avPlayer, verifyManagedAVI: { copy, _ in
                #expect(copy.localCheckpointFingerprint == broken.localCheckpointFingerprint)
                switch change {
                case "engine": mode = .ksPlayerDirect
                case "panel": panelOwnsRequest = false
                default: live.downloadedCopyFingerprint = "different-copy"
                }
                return true
            })
        #expect(result == (change == "engine" ? .routeChanged : .obsolete))
        #expect(reads == (change == "panel" ? 1 : 2))
    }

    private func makeBrokenAVI(in directory: URL) throws -> StreamInfo {
        var broken = stream("Incomplete.avi").withStreamURL(directory.appending(path: "Incomplete.avi"))
        broken.codec = .unknown
        broken.debridService = "local"
        broken.downloadedCopyFingerprint = "test-incomplete-copy"
        try Data("not an indexed AVI".utf8).write(to: broken.streamURL)
        return broken
    }

    @Test func selectingAnIncompatibleRowNeverSubstitutesAnotherButTryNextCanSkipIt() async throws {
        let current = stream("Current.mp4")
        let incompatible = stream("Alternative.avi")
        let native = stream("Alternative.mkv")
        let queue = [current, incompatible, native]
        #expect(try await PlayerSourceChoicePolicy.selection(id: incompatible.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue },
            readMode: { .apple }) == .unavailable)
        #expect(PlayerSourceChoicePolicy.nextRecoveryCandidate(after: current.id, in: queue,
            mode: .apple, scope: .standard, excluding: []) == native)
        #expect(try await PlayerSourceChoicePolicy.selection(id: incompatible.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue },
            readMode: { .ksPlayerDirect }) == .switchTo(incompatible))
    }

    @Test func selectionReopensTheLiveRowWithItsRenewedDelivery() async throws {
        let current = stream("Current.mp4")
        let offered = stream("Candidate.mp4")
        let refreshed = offered.withStreamURL(URL(string: "https://fixture.invalid/opaque?revision=2")!)
        #expect(refreshed.id == offered.id)
        var queue = [current, offered]
        let selection = try await PlayerSourceChoicePolicy.selection(id: offered.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { queue },
            readMode: { queue = [current, refreshed]; return .apple })
        #expect(selection == .switchTo(refreshed))
    }

    @Test func lateSelectionCannotSwitchAfterAnotherInteractionOrWhenTheRowDisappears() async throws {
        let current = stream("Current.mp4")
        let chosen = stream("Candidate.mp4")
        var ownsRequest = true
        var queueReads = 0
        #expect(try await PlayerSourceChoicePolicy.selection(id: chosen.id, currentID: current.id,
            isCurrent: { ownsRequest },
            currentQueue: { queueReads += 1; return [current, chosen] },
            readMode: { ownsRequest = false; return .apple }) == .obsolete)
        #expect(queueReads == 0)
        #expect(try await PlayerSourceChoicePolicy.selection(id: chosen.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { [current, stream("Unselected.mp4")] },
            readMode: { .apple }) == .obsolete)
    }

    @Test func currentSourceNeverStartsASecondPreparationOrReadsSettings() async throws {
        let current = stream("Current.mp4")
        var reads = 0
        #expect(try await PlayerSourceChoicePolicy.selection(id: current.id, currentID: current.id,
            isCurrent: { true }, currentQueue: { [current] },
            readMode: { reads += 1; return .apple }) == .obsolete)
        #expect(reads == 0)
    }

    @Test func nextSourceSkipsAllOutOfLimitVersionsBeforeCountingAdmissionAttempts() async throws {
        let current = queuedVersion("Current.mp4", quality: .hd1080p, bytes: 2_000_000_000)
        let ready = queuedVersion("Ready.mp4", quality: .hd720p, bytes: 5 * 1_073_741_824)
        let outsized = (0..<6).map {
            queuedVersion("Large-\($0).mp4", quality: .hd720p, bytes: 5 * 1_073_741_824 + 1)
        }
        let highQuality = queuedVersion("4K.mp4", quality: .uhd4k, bytes: 2_000_000_000)
        let queue = [ready, current, highQuality] + outsized
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        #if VPSTUDIO_QUEUED_LIMITS_BASELINE
        let selected = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .standard, isCurrent: { true }, currentQueue: { queue }, readMode: { .apple })
        #else
        let selected = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .standard, isCurrent: { true }, currentQueue: { queue }, readMode: { .apple },
            readSourceLimits: { limits })
        #endif
        #expect(selected.selection == .switchTo(ready))
    }

    #if !VPSTUDIO_QUEUED_LIMITS_BASELINE
    @Test func finalSourceCommitUsesOneSavedSnapshotEvenWithoutAnEngineNotification() async throws {
        typealias Policy = PlayerSourceChoicePolicy
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        var limits = SourceFilterOptions.default
        limits.preset = .custom
        limits.maximumQuality = .hd1080p
        try await settings.saveSourceFilterOptions(limits)
        let ready = queuedVersion("Ready.mp4", quality: .hd1080p, bytes: 1_000_000)
        let initial = try await settings.windowedSourceCommitSettings(includingLimits: true)
        #expect(initial.mode == .ksPlayerDirect && initial.limits?.maximumQuality == .hd1080p)
        // Write through the database to model a save whose UI notification
        // has not arrived. The final decision must still see the new mode.
        try await db.setSetting(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        let selects = Mutex([String]())
        try await db.readSnapshot { connection in
            connection.trace { event in
                let sql = event.expandedDescription
                if sql.uppercased().contains("SELECT"), sql.uppercased().contains("FROM APP_SETTINGS") {
                    selects.withLock { $0.append(sql) }
                }
            }
        }
        await #expect(throws: Policy.WindowedCommitRefusal.engineChanged) {
            try await Policy.confirmWindowedCommit(ready, expectedMode: initial.mode, scope: .standard,
                ownsChoice: { true }) { try await settings.windowedSourceCommitSettings(includingLimits: $0) }
        }
        try await db.readSnapshot { $0.trace() }
        let reads = selects.withLock { $0 }
        #expect(reads.count == 1 && reads.first?.contains(SettingsKeys.playerPlaybackMode) == true
            && reads.first?.contains(SettingsKeys.sourceFilterMaximumQuality) == true)
        try await Policy.confirmWindowedCommit(ready, expectedMode: .apple, scope: .standard, ownsChoice: { true }) {
            try await settings.windowedSourceCommitSettings(includingLimits: $0)
        }
    }

    @Test func finalSourceCommitChecksTheReleaseAndFileButDoesNotApplyNetworkLimitsToADownload() async throws {
        typealias Policy = PlayerSourceChoicePolicy
        var limits = SourceFilterOptions.default
        limits.preset = .custom
        limits.minimumSeeders = 80
        limits.maximumQuality = .hd720p
        let file = queuedVersion("Ready.mp4", quality: .hd720p, bytes: 500_000)
        let release = Fixtures.torrent(hash: String(repeating: "a", count: 40),
            title: "Named release", quality: .hd720p, seeders: 5)
        await #expect(throws: Policy.QueuedSourceLimits.excluded) {
            try await Policy.confirmWindowedCommit(file, expectedMode: .apple, scope: .standard,
                release: release, ownsChoice: { true }) { _ in .init(mode: .apple, limits: limits) }
        }
        let excluded = queuedVersion("Too large.mp4", quality: .uhd4k, bytes: 500_000)
        await #expect(throws: Policy.QueuedSourceLimits.excluded) {
            try await Policy.confirmWindowedCommit(excluded, expectedMode: .apple, scope: .standard, ownsChoice: { true }) {
                _ in .init(mode: .apple, limits: limits)
            }
        }
        let local = excluded.withStreamURL(URL(fileURLWithPath: "/tmp/local.mp4"))
        try await Policy.confirmWindowedCommit(local, expectedMode: .apple, scope: .downloadsOnly, ownsChoice: { true }) {
            #expect(!$0)
            return .init(mode: .apple, limits: nil)
        }
        var stillOpen = true
        await #expect(throws: CancellationError.self) {
            try await Policy.confirmWindowedCommit(file, expectedMode: .apple, scope: .standard, ownsChoice: { stillOpen }) {
                _ in
                stillOpen = false
                return .init(mode: .apple, limits: limits)
            }
        }
    }

    @Test func queuedSourceLimitsUseKnownFileFactsWithoutRequiringSeedersOrBlockingDownloads() async throws {
        typealias Limit = PlayerSourceChoicePolicy.QueuedSourceLimits
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        limits.minimumSeeders = 500
        let ready = queuedVersion("Ready.mp4", quality: .hd720p, bytes: 5 * 1_073_741_824)
        try await Limit.confirm(ready, scope: .standard, ownsChoice: { true }, read: { limits })
        var cam = ready
        cam.source = .cam
        for blocked in [cam, queuedVersion("Too Big.mp4", quality: .hd720p, bytes: 5 * 1_073_741_824 + 1),
                        queuedVersion("Too High.mp4", quality: .hd1080p, bytes: 4_000_000_000)] {
            await #expect(throws: Limit.excluded) {
                try await Limit.confirm(blocked, scope: .standard, ownsChoice: { true }, read: { limits })
            }
        }
        var nonOnlineReads = 0
        let download = cam.withStreamURL(URL(fileURLWithPath: "/tmp/already-saved.mp4"))
        let unaffected: [(StreamInfo, PlaybackSessionScope)] = [
            (download, .standard), (download, .downloadsOnly), (cam, .serverHistory), (cam, .cloudTransfer),
        ]
        for (candidate, scope) in unaffected {
            try await Limit.confirm(candidate, scope: scope, ownsChoice: { true }, read: {
                nonOnlineReads += 1
                return limits
            })
        }
        #expect(nonOnlineReads == 0)
    }

    @Test func recoveryDistinguishesSourceExclusionsFromAnUnreadableSettingAndKeepsLocalFallback() async throws {
        typealias Limit = PlayerSourceChoicePolicy.QueuedSourceLimits
        let current = queuedVersion("Failed.mp4", quality: .hd1080p, bytes: 8_000_000_000)
        let offered = queuedVersion("Alternate.mp4", quality: .hd1080p, bytes: 8_000_000_000)
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        let excluded = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .standard, isCurrent: { true }, currentQueue: { [current, offered] }, readMode: { .apple },
            readSourceLimits: { limits })
        #expect(excluded.selection == .unavailable && excluded.excludedBySourceLimits)
        await #expect(throws: Limit.unavailable) {
            try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
                scope: .standard, isCurrent: { true }, currentQueue: { [current, offered] }, readMode: { .apple },
                readSourceLimits: { throw URLError(.cannotLoadFromNetwork) })
        }
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("no-media-open-\(UUID()).mp4")
        try Data("file-existence fixture; not media".utf8).write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        var saved = offered.withStreamURL(file)
        saved.debridService = "local"
        let local = try await PlayerSourceChoicePolicy.recoverySelection(after: current.id, excluding: { _ in [] },
            scope: .standard, isCurrent: { true }, currentQueue: { [current, offered, saved] }, readMode: { .apple },
            readSourceLimits: { throw URLError(.cannotLoadFromNetwork) })
        #expect(local.selection == .switchTo(saved))
    }

    @Test func queuedSourceLimitsCheckCannotWaitForAnObsoleteOrStuckRead() async throws {
        typealias Limit = PlayerSourceChoicePolicy.QueuedSourceLimits
        let read = HeldConfirmation()
        var start = read.started.makeAsyncIterator()
        let id = UUID()
        var owns = true
        let check = Task { @MainActor in
            try await Limit.load(ownsChoice: { owns }, timeout: .seconds(1)) {
                await read.hold(id)
                return .default
            }
        }
        #expect(await start.next() == id)
        owns = false
        await #expect(throws: CancellationError.self) { try await check.value }
        read.release()

        let second = HeldConfirmation()
        var secondStart = second.started.makeAsyncIterator()
        let waiting = Task { @MainActor in
            try await Limit.load(ownsChoice: { true }, timeout: .seconds(1)) {
                await second.hold(id)
                return .default
            }
        }
        #expect(await secondStart.next() == id)
        await #expect(throws: Limit.unavailable) { try await waiting.value }
        second.release()
    }

    @Test func aLateLimitChangeDiscardsTheExpandedCandidateInsteadOfReplacingTheItem() async throws {
        typealias Limit = PlayerSourceChoicePolicy.QueuedSourceLimits
        let offered = queuedVersion("Alternate.mp4", quality: .uhd4k, bytes: 8_000_000_000)
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        var limits = SourceFilterOptions.default
        var visibleVersion = "Current"
        var released: [Int] = []
        func confirm() async throws {
            try await Limit.confirm(offered, scope: .standard, ownsChoice: { true }) {
                try await SourceFilterOptions.load(settings: settings)
            }
        }
        try await confirm()
        await #expect(throws: Limit.excluded) {
            try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                limits.dataSaverEnabled = true
                try await settings.saveSourceFilterOptions(limits)
                return 27
            }, revalidate: { _ in
                try await confirm()
            }, commit: { _ in visibleVersion = "Alternate" }, discard: { released.append($0) })
        }
        #expect(visibleVersion == "Current" && released == [27])
    }
    #endif

    @Test func queuedSourceLimitChecksPrecedeEachProductionSourceReplacement() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        #if VPSTUDIO_QUEUED_LIMITS_BASELINE
        let input = ProcessInfo.processInfo.environment["VPSTUDIO_QUEUED_LIMITS_PREIMAGE"].map(URL.init(fileURLWithPath:)) ?? path
        #else
        let input = path
        #endif
        let player = try String(contentsOf: input, encoding: .utf8)
        func body(_ name: String, before end: String) throws -> Substring {
            let start = try #require(player.range(of: "private func \(name)("))
            let finish = try #require(player.range(of: "private func \(end)(", range: start.upperBound..<player.endIndex))
            return player[start.lowerBound..<finish.lowerBound]
        }
        let windowed = try body("confirmWindowedSource", before: "readConfirmedSourceMode")
        let expanded = try body("selectExpandedSource", before: "prepareExpandedCandidate")
        let roomAndRecovery = try body("requestPlayerSourceSelection", before: "finishStartupNextSourceCheck")
        #expect(windowed.components(separatedBy: "try await confirmWindowedSourceCommit(stream, mode: confirmedMode, scope: request.context.scope,").count == 3
            && expanded.components(separatedBy: "try await confirmQueuedSourceLimits(live,").count == 3
            && expanded.contains("}, revalidate: { _ in")
            && roomAndRecovery.contains("readSourceLimits: { try await SourceFilterOptions.load(settings: settings) }")
            && roomAndRecovery.contains("try await confirmWindowedSourceCommit(destination, mode: confirmedMode, scope: playbackScope,"))
    }

    #if os(visionOS) && !VPSTUDIO_QUEUED_LIMITS_BASELINE
    @Test func queuedSourceLimitNoticeFitsInTheExistingSourceChooserAtBothTextSizes() throws {
        let message = try #require(PlayerSourceChoicePolicy.QueuedSourceLimits.excluded.errorDescription)
        var dismissed = false
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = PlayerSourceFailureBar(failure: .init(message: message, dismiss: { dismissed = true }))
                .frame(width: 520).environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(Int(image.size.width.rounded()) == 520 && image.size.height >= 40)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_QUEUED_LIMITS_RENDER"] {
                let url = URL(fileURLWithPath: folder).appending(path: size.isAccessibilitySize ? "largest.png" : "regular.png")
                try #require(image.pngData()).write(to: url)
            }
        }
        #expect(!dismissed)
    }
    #endif

    private func queuedVersion(_ name: String, quality: VideoQuality, bytes: Int64) -> StreamInfo {
        let url = URL(string: "https://fixture.invalid/")!.appending(path: name)
        var candidate = stream(name).withStreamURL(url)
        candidate.quality = quality
        candidate.sizeBytes = bytes
        return candidate
    }

    @Test func appChecksAdmissionBeforeResettingTheVideoAndUsesExactTitleRecovery() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func requestPlayerSourceSelection("))
        let end = try #require(player.range(of: "private func switchToStream(", range: start.upperBound..<player.endIndex))
        let handler = player[start.lowerBound..<end.lowerBound]
        #expect(handler.contains("playerSourceSelectionID == requestID"))
        #expect(handler.contains("completionPersistenceSessionID == ownerCheckpointSessionID"))
        #expect(handler.contains("let mode = try await readConfirmedSourceMode()"))
        #expect(handler.contains("confirmedRevision == playbackModeRevision"))
        #expect(player.contains("retained: nil, preferenceRevision: { playbackModeRevision }, read: loadPlayerPlaybackMode"))
        #expect(handler.contains("guard isCurrent(), playbackState == .failed else { return }"))
        #expect(handler.contains("failedSourceAttempts[failedMode, default: .init()].record(ownerStreamID, issue: nativeStartupIssue)"))
        #expect(handler.contains("expectedRoute: selected.route"))
        #expect(handler.contains("try await PlayerSourceChoicePolicy.recoverySelection("))
        #expect(handler.contains("position: { completion.wasFinished ? nil : sourceSwitchHandoff(to: $0.id)?.position }"))
        #expect(handler.contains("duration = recovery.checkedDuration"))
        let candidate = try #require(player.range(of: "private var nextWindowedRecoverySource: StreamInfo?"))
        let mode = try #require(player.range(of: "private var currentSourceRecoveryMode:",
            range: candidate.upperBound..<player.endIndex))
        let next = player[candidate.upperBound..<mode.lowerBound]
        #expect(next.contains("guard playbackState == .failed, let mode = currentSourceRecoveryMode else { return nil }"))
        #expect(next.contains("return nextRecoverySource(in: mode)"))
        #expect(player.contains("hasNextStream: alternative != nil"))
        #expect(player.contains("alternative.id == nextWindowedRecoverySource?.id else { return }"))
        #expect(handler.contains("rejectingCopiesOf: { rejectedRecoveryCopies(in: $0) }"))
        #expect(player.contains("rejectingCopiesOf: rejectedRecoveryCopies(in: mode)"))
        let check = try #require(handler.range(of: "try await PlayerSourceChoicePolicy.selection("))
        let apply = try #require(handler.range(of: "switchToStream(live, confirmedPlaybackMode: confirmedMode, checkedDuration: duration,"))
        #expect(check.lowerBound < apply.lowerBound)
        #expect(handler[check.upperBound..<apply.lowerBound].contains("case .switchTo(let destination):"))
        #expect(player.contains("onFindMore: nil, readySearch: search"))
        #expect(player.contains("appState.requestCurrentSourceRecovery(sessionID: sessionID, episodeID: episodeID)"))
        #expect(player.contains("appState.attachCurrentSourceClosingCheckpoint(sessionID: sessionID, task: terminalProgressPersistTask)"))
    }

    @Test func nativeAndWindowedPlaybackShareSourceUIButKeepTheirOwnAdmissionRules() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let folder = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let player = try String(contentsOf: folder.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let panel = try String(contentsOf: folder.appendingPathComponent("PlayerSourceChoiceList.swift"), encoding: .utf8)
        let expanded = try #require(player.range(of: "private var nativePlayerTools:"))
        let end = try #require(player.range(of: "private var nativeOverlayRefreshKey:", range: expanded.upperBound..<player.endIndex))
        let tools = player[expanded.upperBound..<end.lowerBound]
        #expect(tools.contains("PlayerExpandedSourceButton(sourceName:"))
        #expect(tools.contains("PlayerSourceChoiceList(current: currentStream, streams: streamQueue, scope: playbackScope,\n                isExpanded: true"))
        #expect(tools.contains("isExpanded: true, activeEngine: activeEngine"))
        #expect(tools.contains("requiresAppleExpanded: true"))
        #expect(tools.contains("onCancelCheck: panel.check.id.map"))
        #expect(tools.contains("expandedSourcePanel?.check.id == requestID"))
        let stage = try #require(tools.range(of: "try await prepareExpandedCandidate(live, at: start.pausedPosition)"))
        let commit = try #require(tools.range(of: "switchToStream(destination, keepsExpandedAVPlayer: true, checkedDuration: duration,"))
        #expect(stage.lowerBound < commit.lowerBound)
        #expect(tools[stage.upperBound..<commit.lowerBound].contains("validateExpandedCandidateCommit(destination, prepared: prepared, start: start, position: position)"))
        #expect(tools.contains("stagedExpandedCandidate: prepared"))
        #expect(player.contains("if let candidate = unusedCandidate"))
        #expect(!tools.contains("Section(\"Stream Quality\")"))
        #expect(player.contains("playerSourceChoiceList(fromViewing: fromViewing,"))
        #expect(player.contains("PlayerSourceChoiceList(current: currentStream, streams: streamQueue, scope: playbackScope,"))
        #expect(panel.contains(".task { if !isExpanded { await refreshMode() } }"))
        #expect(panel.contains(".playerPlaybackModeDidChange"))
        #expect(panel.contains("mode: preference.mode, errorMessage: preference.errorMessage"))
        #expect(panel.contains(".modifier(PlayerSourceReadingSurface())"))
        #expect(panel.contains(".modifier(PlayerSourceCheckInset(cancel: cancel, failure: failure))"))
        #expect(panel.contains(".safeAreaInset(edge: .bottom"))
        #expect(panel.contains(".task(id: request?.id)"))
        #expect(panel.contains(".onDisappear {\n            sourceLimits.invalidate()\n            windowedSelection.retire()"))
        #expect(panel.contains("windowedSelection.dismissError(message)"))
        #expect(player.contains("action: .confirm(context: windowedSourceContext"))
        #expect(player.contains("switchToStream(live, confirmedPlaybackMode: confirmedMode, checkedDuration: checkedDuration,"))
        #expect(panel.contains("isExpanded ? .apple : self.mode"))
        #expect(panel.contains("Apple's player · Apple Expanded View"))
    }

    @Test func bothSourcePagesKeepCheckResultsOutsideTheRowsAndRetryOnlyAnEligibleChoice() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerSourceChoiceList.swift"), encoding: .utf8)
        let inset = try #require(source.range(of: "struct PlayerSourceCheckInset: ViewModifier"))
        let footer = source[inset.lowerBound...]
        #expect(footer.contains("content.safeAreaInset(edge: .bottom, spacing: 0)"))
        #expect(footer.contains("else if let failure { PlayerSourceFailureBar(failure: failure) }"))
        #expect(source.contains(".modifier(PlayerSourceCheckInset(cancel: cancel, failure: failure))"))
        #expect(source.contains("failure: selectionFailure(in: rows)"))
        #expect(!source.contains("if let error, !rows.contains(where:"))
        #expect(!source.contains("playerOpeningError: $error"))
        #expect(source.contains("if let openingRow, let model, rows.contains(where: { $0.id == openingRow.id }),"))
        #expect(source.contains("currentVersion(for: row) == nil, restriction(for: row) == nil"))
        #expect(source.contains("retry = { openSource(openingRow) }"))
        #expect(source.contains("let row = access.target.currentReadySelection(presented, in: model)"))
    }

    @Test func windowedExpansionChoiceRequiresSavedAVPlayerAndANonCustomSource() async throws {
        let current = stream("Current.mp4")
        let flat = stream("Alternate.mp4")
        let stereo = stream("Alternate Half SBS 3D.mp4")
        func select(_ stream: StreamInfo, mode: PlayerPlaybackMode, windowedExpansion: Bool,
                    offered: PlayerSourceChoicePolicy.Route = .avPlayer) async throws -> PlayerSourceChoicePolicy.Selection {
            try await PlayerSourceChoicePolicy.selection(id: stream.id, currentID: current.id, isCurrent: { true },
                currentQueue: { [current, flat, stereo] }, readMode: { mode }, scope: .standard,
                expectedRoute: offered, requiresAppleExpanded: windowedExpansion,
                requiredSavedMode: windowedExpansion ? .apple : nil)
        }
        #expect(try await select(flat, mode: .apple, windowedExpansion: true) == .switchTo(flat))
        #expect(try await select(flat, mode: .ksPlayerDirect, windowedExpansion: true) == .routeChanged)
        #expect(try await select(stereo, mode: .apple, windowedExpansion: true) == .unavailable)
        // In the window a frame-packed source is offered on VPStudio Player's
        // route (side-by-side and over-under play in 3D there), so that is the
        // offer the menu makes; with the old AVPlayer offer the answer is .routeChanged.
        #expect(try await select(stereo, mode: .apple, windowedExpansion: false, offered: .ksPlayer) == .switchTo(stereo))
    }

    @Test func expandedAlternativesKeepTheirIntentThroughTheDeferredWindowedCommit() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let views = root.appendingPathComponent("VPStudio/Views/Windows/Player")
        let player = try String(contentsOf: views.appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let list = try String(contentsOf: views.appendingPathComponent("PlayerSourceChoiceList.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private func confirmWindowedSource("))
        let end = try #require(player.range(of: "private func readConfirmedSourceMode(", range: start.upperBound..<player.endIndex))
        let handoff = player[start.lowerBound..<end.lowerBound]
        #expect(handoff.contains("requiredSavedMode: onlyExpandedCandidates ? .apple : nil"))
        #expect(handoff.contains("guard revision == playbackModeRevision, !onlyExpandedCandidates || confirmedMode == .apple"))
        #expect(handoff.contains("requiresAppleExpanded: onlyExpandedCandidates)\n                    == request.row.route"))
        #expect(handoff.contains("switchToStream(live, confirmedPlaybackMode: confirmedMode, checkedDuration: checkedDuration,"))
        #expect(handoff.components(separatedBy: "matchesCheckedDestination(stream, current: live)").count == 3)
        #expect(!handoff.contains("keepsExpandedAVPlayer: true") && !handoff.contains("openAppleEnvironment"))
        #expect(list.contains("let findMore: FindSources? = onlyExpandedCandidates ? nil"))
        #expect(list.contains("beginFindingSources(onlyExpandedCandidates: true, refinements: $0)"))
        #expect(list.contains("rows.filter { $0.expansionOption == .candidate }"))
    }

    @Test func expandedChoiceRequiresLivePanelAndSameNativePresentation() {
        let current = stream("Current.mp4"), alternate = stream("Alternate.mkv"), legacy = stream("Legacy.avi")
        let queue = [current, alternate, legacy]
        let presentID = UUID(), revision = UUID()
        let context = PlayerSourceChoicePolicy.ExpandedContext(presentationID: presentID, sourceID: current.id,
            sourceRevision: revision, episodeID: "s2e4", scope: .standard)
        let panel = PlayerSourceChoicePolicy.ExpandedPanel(context: context)
        let native = PlayerSourceChoicePolicy.Row(stream: alternate, route: .avPlayer)
        let direct = PlayerSourceChoicePolicy.Row(stream: legacy, route: .ksPlayer)
        func destination(_ row: PlayerSourceChoicePolicy.Row, in live: PlayerSourceChoicePolicy.ExpandedContext?) -> StreamInfo? {
            PlayerSourceChoicePolicy.expandedDestination(for: row, panel: panel, panelID: panel.id, current: live, in: queue)
        }
        #expect(destination(native, in: context) == alternate)
        #expect(destination(direct, in: context) == nil)
        #expect(destination(.init(stream: legacy, route: .avPlayer), in: context) == nil)
        #expect(destination(native, in: nil) == nil)
        #expect(destination(native, in: .init(presentationID: UUID(), sourceID: current.id,
            sourceRevision: revision, episodeID: "s2e4", scope: .standard)) == nil)
        #expect(destination(native, in: .init(presentationID: presentID, sourceID: current.id,
            sourceRevision: UUID(), episodeID: "s2e4", scope: .standard)) == nil)
        #expect(destination(native, in: .init(presentationID: presentID, sourceID: current.id,
            sourceRevision: revision, episodeID: "s2e5", scope: .standard)) == nil)
        #expect(PlayerSourceChoicePolicy.expandedDestination(for: native, panel: panel, panelID: panel.id,
            current: context, in: [current]) == nil)
        #expect(PlayerSourceChoicePolicy.expandedDestination(for: native, panel: .init(context: context),
            panelID: panel.id, current: context, in: queue) == nil)
    }

    @Test(arguments: ["Alternate.SBS.mp4", "Alternate.OU.mov", "Alternate.180.VR.mp4"])
    func expandedCannotCommitAWindowOnlyStereoReplacement(fileName: String) throws {
        let current = stream("Current.mp4")
        let windowOnly = stream(fileName)
        let context = PlayerSourceChoicePolicy.ExpandedContext(presentationID: UUID(), sourceID: current.id,
            sourceRevision: UUID(), episodeID: "s2e4", scope: .standard)
        let panel = PlayerSourceChoicePolicy.ExpandedPanel(context: context)
        let previousOffer = PlayerSourceChoicePolicy.Row(stream: windowOnly, route: .avPlayer)
        // PlayerEngineSelector.engineOrder: frame-packed 3D plays in VPStudio Player; 180° stays on AVPlayer.
        #expect(PlayerSourceChoicePolicy.route(for: windowOnly, mode: .apple)
            == (fileName.contains("180") ? .avPlayer : .ksPlayer))
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: [current, windowOnly],
            mode: .apple, scope: .standard, requiresAppleExpanded: true)
        #expect(rows.map(\.route) == [.requiresCustomStereo])
        #expect(rows.first?.route.unavailableLabel.contains("3D player") == true)
        #expect(rows.first?.route.canSelect == false)
        #expect(PlayerSourceChoicePolicy.expandedDestination(for: previousOffer, panel: panel, panelID: panel.id,
            current: context, in: [current, windowOnly]) == nil)
        let expanded = PlayerEpisodeContinuationPresentation.appleExpanded(context.presentationID)
        #expect(throws: PlayerEpisodeContinuationError.sourceUnavailableInExpandedView) {
            try expanded.validateSource(windowOnly)
        }
        try PlayerEpisodeContinuationPresentation.windowed.validateSource(windowOnly)
    }

    @Test func expandedStillOffersMonoBridgeAndAppleSpatialSources() throws {
        let current = stream("Current.mp4")
        let bridge = stream("Alternate.mkv")
        var spatial = stream("Alternate.MV-HEVC.mov")
        spatial.codec = .h265
        let queue = [current, bridge, spatial]
        let rows = PlayerSourceChoicePolicy.menuRows(currentID: current.id, in: queue,
            mode: .ksPlayerDirect, scope: .standard, requiresAppleExpanded: true)
        #expect(rows.map(\.id) == [bridge.id, spatial.id])
        #expect(rows.map(\.route) == [.avPlayer, .avPlayer])
        let context = PlayerSourceChoicePolicy.ExpandedContext(presentationID: UUID(), sourceID: current.id,
            sourceRevision: UUID(), episodeID: nil, scope: .standard)
        let panel = PlayerSourceChoicePolicy.ExpandedPanel(context: context)
        for row in rows {
            #expect(PlayerSourceChoicePolicy.expandedDestination(for: row, panel: panel, panelID: panel.id,
                current: context, in: queue) == row.stream)
            try PlayerEpisodeContinuationPresentation.appleExpanded(context.presentationID).validateSource(row.stream)
        }
    }

    @Test func expandedEpisodeDirectRowsExplainWindowOnlyStereoBeforeResolving() throws {
        let source = TorrentResult.fromSearch(infoHash: "direct", title: "Episode",
            sizeBytes: 0, seeders: 1, leechers: 0, indexerName: "Fixture",
            directStreamURL: "https://8.8.8.8/Episode.SBS.mp4")
        #expect(try #require(source.directStreamInfo).fileName == "Episode.SBS.mp4")
        let route = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let expanded = SourceRowPolicy.playbackRestriction(for: source, context: .expandedEpisode,
            route: nil, filters: .default)
        #expect(expanded?.title == "Unavailable in Apple Expanded View")
        #expect(expanded?.showsSettings == false)
        #expect(SourceRowPolicy.playbackRestriction(for: source, context: .playerEpisode,
            route: route, filters: .default) == nil)
    }

    @Test func failureRecoveryUsesTheSharedPanelAndBoundsTheRequestToItsOwner() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        // A source search must not bypass an unreadable saved checkpoint.
        #expect(source.contains("onChooseSources: startupResumeCheckpointUnavailable ? nil : playbackFailureSourcePanelAction"))
        #expect(source.contains(".sheet(item: $failureSourcePanel)"))
        #expect(source.contains("playerSourceChoiceList(fromViewing: false, failureOwner: owner,"))
        #expect(source.contains("if let owner = failureSourcePanelCandidate, owner.opensReadyFinder"))
        #expect(source.contains("opensReadyFinder: failureOwner?.context.opensReadyFinder == true"))
        #expect(source.contains("currentSourceFailed: playbackState == .failed"))
        #expect(source.contains("if failureSourcePanel?.context != candidate { failureSourcePanel = nil }"))
        #expect(source.contains("failureOwner?.isCurrent(presented: failureSourcePanel, failure: failureSourcePanelCandidate)"))
        let open = try #require(source.range(of: "private func presentFailureSourcePanel("))
        let next = try #require(source.range(of: "private func playerSourceChoiceList(", range: open.upperBound..<source.endIndex))
        let body = source[open.upperBound..<next.lowerBound]
        #expect(body.contains("prepareForControlSheetPresentation()"))
        #expect(!body.contains("startPlaybackPreparation") && !body.contains("closePlayer") && !body.contains("switchToStream"))
    }

    #if os(visionOS)
    @Test func cancelledAndReplacedRoomChecksCannotCommitOrOverwriteTheLiveChoice() async throws {
        let current = stream("Current.mp4"), alternate = stream("Alternate.mkv"), refused = stream("Other.avi")
        let picker = ImmersiveTrackPicker()
        let access = ImmersiveTrackPicker.SourceAccess(current: current, streams: [current, alternate, refused],
            scope: .standard, currentSourceFailed: false)
        picker.showSources(access) { true }
        let menuID = try #require(picker.presentation?.id)
        let row = PlayerSourceChoicePolicy.Row(stream: alternate, route: .avPlayer)
        #expect(!picker.beginSourceSelection(.init(stream: refused, route: .requiresKSPlayer), in: menuID) { _ in })
        let first = HeldConfirmation()
        try #require(picker.beginSourceSelection(row, in: menuID) { request in
            let result = try? await PlayerSourceChoicePolicy.selection(id: row.id, currentID: current.id,
                isCurrent: { picker.ownsSourceSelection(request, in: menuID) },
                currentQueue: { access.streams }, readMode: { await first.hold(request); return .apple },
                scope: access.scope, expectedRoute: row.route)
            #expect(Task.isCancelled && result == .obsolete)
            picker.failSourceSelection("Old check failed", requestID: request, in: menuID)
            first.result(picker.acceptSourceSelection(request, in: menuID))
        })
        var firstStarted = first.started.makeAsyncIterator()
        let firstID = try #require(await firstStarted.next())
        #expect(!picker.beginSourceSelection(row, in: menuID) { _ in })
        #expect(picker.presentation?.sourceSelection == .checking(firstID))
        picker.cancelSourceSelection(firstID, in: menuID)
        #expect(picker.presentation?.id == menuID && picker.presentation?.sourceSelection == .idle)

        let retry = HeldConfirmation()
        try #require(picker.beginSourceSelection(row, in: menuID) { request in
            await retry.hold(request)
            #expect(Task.isCancelled)
            retry.result(picker.acceptSourceSelection(request, in: menuID))
        })
        var retryStarted = retry.started.makeAsyncIterator()
        let retryID = try #require(await retryStarted.next())
        picker.cancelSourceSelection(firstID, in: menuID) // stale callback
        first.release()
        var oldResult = first.finished.makeAsyncIterator()
        let oldApplied = await oldResult.next()
        #expect(oldApplied == false)
        #expect(picker.presentation?.sourceSelection == .checking(retryID))

        picker.showSources(access) { true }
        let liveID = try #require(picker.presentation?.id)
        #expect(liveID != menuID)
        retry.release()
        var retryResult = retry.finished.makeAsyncIterator()
        let retryApplied = await retryResult.next()
        #expect(retryApplied == false)
        #expect(picker.presentation?.id == liveID && picker.presentation?.sourceSelection == .idle)

        let failed = HeldConfirmation()
        try #require(picker.beginSourceSelection(row, in: liveID) { request in
            let changed = try? await PlayerSourceChoicePolicy.selection(id: row.id, currentID: current.id,
                isCurrent: { picker.ownsSourceSelection(request, in: liveID) }, currentQueue: { access.streams },
                readMode: { .ksPlayerDirect }, scope: access.scope, expectedRoute: row.route)
            #expect(changed == .routeChanged)
            picker.failSourceSelection("No change made", requestID: request, in: liveID)
            failed.result(true)
        })
        var failedResult = failed.finished.makeAsyncIterator()
        _ = await failedResult.next()
        #expect(picker.presentation?.sourceSelection == .failed("No change made"))
        picker.dismissSourceSelectionError("No change made", in: menuID)
        picker.dismissSourceSelectionError("Old check failed", in: liveID)
        #expect(picker.presentation?.sourceSelection == .failed("No change made"))
        picker.dismissSourceSelectionError("No change made", in: liveID)
        #expect(picker.presentation?.sourceSelection == .idle && picker.presentation?.id == liveID)
        let final = HeldConfirmation()
        try #require(picker.beginSourceSelection(row, in: liveID) { request in
            let result = try? await PlayerSourceChoicePolicy.selection(id: row.id, currentID: current.id,
                isCurrent: { picker.ownsSourceSelection(request, in: liveID) }, currentQueue: { access.streams },
                readMode: { .apple }, scope: access.scope, expectedRoute: row.route)
            final.result(result == .switchTo(alternate) && picker.acceptSourceSelection(request, in: liveID))
        })
        var finalResult = final.finished.makeAsyncIterator()
        let finalApplied = await finalResult.next()
        #expect(finalApplied == true)
        #expect(picker.presentation == nil)
    }

    @Test func expandedCheckCancellationCannotFinishAReplacementCheckInTheSamePanel() async throws {
        let context = PlayerSourceChoicePolicy.ExpandedContext(presentationID: UUID(), sourceID: "current",
            sourceRevision: UUID(), episodeID: "s2e4", scope: .standard)
        let panel = PlayerSourceChoicePolicy.ExpandedPanel(context: context)
        let held = HeldConfirmation()
        let old = try #require(panel.check.start { id in
            await held.hold(id)
            #expect(Task.isCancelled)
            held.result(panel.check.id == id)
        })
        var started = held.started.makeAsyncIterator()
        let startedID = await started.next()
        #expect(startedID == old)
        panel.check.cancel(old)
        #expect(panel.check.id == nil && panel.owns(panelID: panel.id, current: context))
        let next = HeldConfirmation()
        let replacement = try #require(panel.check.start { id in
            await next.hold(id)
            next.result(!Task.isCancelled && panel.check.id == id)
        })
        var nextStarted = next.started.makeAsyncIterator()
        let nextID = await nextStarted.next()
        #expect(nextID == replacement)
        panel.check.cancel(old)
        held.release()
        var retired = held.finished.makeAsyncIterator()
        let retiredApplied = await retired.next()
        #expect(retiredApplied == false && panel.check.id == replacement)
        next.release()
        var accepted = next.finished.makeAsyncIterator()
        let applied = await accepted.next()
        #expect(applied == true)
    }

    @Test func roomSelectionReusesScopedSourceHandoffAndChecksTheMenuBeforeCommit() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let begin = try #require(source.range(of: "private func requestPlayerSourceSelection("))
        let end = try #require(source.range(of: "private func switchToStream(", range: begin.upperBound..<source.endIndex))
        let handler = String(source[begin.lowerBound..<end.lowerBound])
        #expect(handler.contains("engine.immersiveTrackPicker.beginSourceSelection(selected, in: roomMenuID,"))
        #expect(handler.contains("engine.immersiveTrackPicker.ownsSourceSelection($0.id, in: $0.menuID)"))
        #expect(handler.contains("engine.immersiveTrackPicker.failSourceSelection(message, requestID: roomCheck.id, in: roomCheck.menuID)"))
        let current = try #require(handler.range(of: "guard isCurrent() else { return }"))
        let close = try #require(handler.range(of: "engine.immersiveTrackPicker.acceptSourceSelection(roomCheck.id, in: roomCheck.menuID)"))
        let exact = try #require(handler.range(of: "matchesCheckedDestination(destination, current: live)"))
        let apply = try #require(handler.range(of: "switchToStream(live, confirmedPlaybackMode: confirmedMode, checkedDuration: duration,"))
        #expect(current.lowerBound < close.lowerBound && close.lowerBound < apply.lowerBound)
        #expect(exact.lowerBound < close.lowerBound)
        #expect(source.contains("playbackScope == scope && appState.activeEnvironment == room"))
    }

    @Test func roomCanFindReadySourcesEvenWhenOnlyTheCurrentSourceIsQueued() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let room = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Immersive/ImmersivePlayerControlsView.swift"), encoding: .utf8)
        let begin = try #require(player.range(of: "private var canChooseRoomSources: Bool"))
        let end = try #require(player.range(of: "private func selectRoomSource(", range: begin.upperBound..<player.endIndex))
        let presenter = String(player[begin.lowerBound..<end.lowerBound])
        #expect(presenter.contains("inSessionSourceTarget != nil || streamQueue.contains"))
        #expect(presenter.contains("readySourceFinderAccess(isExpanded: false)"))
        #expect(presenter.contains("ownsReadySourceFinder(pageID, in: menuID)"))
        #expect(!presenter.contains("dismissImmersiveSpace"))
        #expect(room.contains("openReadySourceFinder(in: menu.id, refinements: refinements)"))
        #expect(room.contains("returnFromReadySourceFinder(pageID, in: presentation.id)"))
    }

    @Test func roomReadyFinderAndKnownSourceCheckAreExclusiveAndOfflineScopesCannotSearch() async throws {
        let current = stream("Current.mp4"), alternate = stream("Alternate.mp4")
        let session = PlayerSessionRequest(stream: current, mediaTitle: "Movie", mediaId: "omdb:movie:tt1234567",
            imdbId: "tt1234567", tmdbId: nil, posterPath: nil, backdropPath: nil)
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: nil))
        let picker = ImmersiveTrackPicker()
        var ownsRoom = true
        var searches = 0
        func show(_ scope: PlaybackSessionScope) throws -> UUID {
            picker.showSources(.init(current: current, streams: [current, alternate], scope: scope,
                currentSourceFailed: false, makeReadySearch: { [weak picker] menuID, pageID in
                    searches += 1
                    return .init(target: target, ownsPage: { picker?.ownsReadySourceFinder(pageID, in: menuID) == true },
                        accept: { _, _, _, _, _ in Issue.record("No link was requested") })
                })) { ownsRoom }
            return try #require(picker.presentation?.id)
        }
        for scope in [PlaybackSessionScope.downloadsOnly, .serverHistory] {
            let menu = try show(scope)
            #expect(!picker.openReadySourceFinder(in: menu))
        }
        #expect(searches == 0)
        let menu = try show(.standard)
        let row = PlayerSourceChoicePolicy.Row(stream: alternate, route: .avPlayer)
        let known = HeldConfirmation()
        defer { known.release() }
        try #require(picker.beginSourceSelection(row, in: menu) { request in
            await known.hold(request)
            known.result(!Task.isCancelled)
        })
        var started = known.started.makeAsyncIterator()
        let request = try #require(await started.next())
        #expect(!picker.openReadySourceFinder(in: menu) && searches == 0)
        picker.cancelSourceSelection(request, in: menu)
        let refinements = PlayerReadySourceSearchRefinements(.init(name: "Extended", resolution: .hd1080p))
        try #require(picker.openReadySourceFinder(in: menu, refinements: refinements))
        let page = try #require(picker.presentation?.readySourceFinderID)
        let access = try #require(picker.readySourceFinder(page, in: menu))
        #expect(access.startingRefinements == refinements)
        #expect(!picker.beginSourceSelection(row, in: menu) { _ in Issue.record("Competing known-source check") })
        #expect(!picker.openReadySourceFinder(in: menu) && searches == 1)
        ownsRoom = false
        #expect(!access.ownsPage() && picker.readySourceFinder(page, in: menu) == nil)
        ownsRoom = true
        let replacement = try show(.standard)
        picker.finishReadySourceFinder(page, in: menu)
        #expect(!access.ownsPage() && picker.presentation?.id == replacement)
    }

    @Test func finderKeepsTheRefinementsBeforeTheFirstReadyDelivery() async throws {
        let session = PlayerSessionRequest(stream: stream("Theatrical.mp4"), mediaTitle: "Movie",
            mediaId: "omdb:movie:tt1234567", imdbId: "tt1234567", tmdbId: nil, posterPath: nil, backdropPath: nil)
        let target = try #require(PlayerInSessionSourceTarget(session: session, episodeID: nil))
        let original = PlayerReadySourceFinderAccess(target: target, ownsPage: { true }, accept: { _, _, _, _, _ in
            Issue.record("Refining the candidate list must not request a link")
        })
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let model = DetailViewModel(appState: AppState(database: database, secretStore: TestSecretStore()))
        let launch = original.withRefinements(.init(.init(name: "Extended Cut", resolution: .hd1080p)))
        launch.configure(model)
        let search = model.torrentSearch
        #expect(search.pickerFilters == .init(instantOnly: true, quality: .hd1080p))
        #expect(search.releaseSearchText == "Extended Cut")
        let wrongCut = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Theatrical Cut 1080p",
            quality: .hd1080p, codec: .h264, cached: true)
        let wrongResolution = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Extended Cut 4K",
            quality: .uhd4k, codec: .h264, cached: true)
        let intended = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Extended Cut 1080p",
            quality: .hd1080p, codec: .h264, cached: true)
        let uncached = Fixtures.torrent(hash: String(repeating: "d", count: 40), title: "Extended Cut 1080p unready",
            quality: .hd1080p, codec: .h264)
        search.showReadySearchPreview([wrongCut, wrongResolution, intended, uncached], limit: 1)
        #expect(target.readyRows(in: model).map(\.id) == [intended.id])
        search.setSearchResults([wrongCut, wrongResolution, intended, uncached], initialBatchSize: 4)
        #expect(target.readyRows(in: model).map(\.id) == [intended.id])
        search.setPickerFilters(.init(instantOnly: true))
        search.setReleaseSearchText("")
        #expect(Set(target.readyRows(in: model).map(\.id)) == [wrongCut.id, wrongResolution.id, intended.id])
    }
    #endif

    private func stream(_ fileName: String) -> StreamInfo {
        StreamInfo(streamURL: URL(string: "https://fixture.invalid/opaque")!,
            quality: .hd1080p, codec: .h264, audio: .aac, source: .webDL, hdr: .sdr,
            fileName: fileName, sizeBytes: nil, debridService: "fixture")
    }
}
