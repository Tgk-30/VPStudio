import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

#if os(visionOS)
@MainActor
@Suite("Ready Finder player admission")
struct PlayerReadyFinderAdmissionTests {
    @Test func firstFinderVisitWaitsForSavedModeWithoutRestartingDiscoveryOnChanges() {
        let waiting = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: nil)
        let confirmed = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple)
        let expanded = PlayerReadySourceFinderRoute(isExpanded: true, windowedMode: nil)
        let changed = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .ksPlayerDirect,
                                                    onlyExpandedCandidates: true)
        #expect(PlayerReadyFinderSearchVisit.request(0, route: waiting, hasModel: false) == nil)
        #expect(PlayerReadyFinderSearchVisit.request(0, route: confirmed, hasModel: false) == 0)
        #expect(PlayerReadyFinderSearchVisit.request(0, route: expanded, hasModel: false) == 0)
        #expect(PlayerReadyFinderSearchVisit.request(0, route: waiting, hasModel: true) == 0)
        // A known incompatible saved mode must still let the viewer widen the filter.
        #expect(changed.mode == nil && changed.alternateCandidateScope?.mode == .ksPlayerDirect)
        #expect(PlayerReadyFinderSearchVisit.request(0, route: changed, hasModel: false) == 0)
        #expect(PlayerReadyFinderSearchVisit.request(1, route: confirmed, hasModel: true) == 1)
    }

    @Test func compactFinderNamesThePlayingEpisodeAndKeepsActiveFiltersVisible() throws {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        search.setPickerFilters(.init(instantOnly: true, quality: .hd1080p, codec: .h264, hidesCombinedFiles: true))
        search.setReleaseSearchText("Extended")
        let row = direct(43, extension: "mp4", quality: .hd1080p, codec: .h264)
        search.setSearchResults([row], initialBatchSize: 1)
        func header(_ name: String) -> PlayerReadyFinderWindowHeader {
            PlayerReadyFinderWindowHeader(preview: .init(id: "fixture", type: .series, title: "Northern Lights",
                seasonNumber: 2, episodeNumber: 6, episodeTitle: name), search: search, showsPreviousResults: true,
                knownUnavailable: 1, scopeAction: nil)
        }
        let view = header("S02E06 · Winter Sun")
        #expect(view.episodeLabel == "S2 E6  ·  Winter Sun")
        #expect(header("S02E05 · A previous title").episodeLabel == "S2 E6")
        #expect(view.activeFilters == ["Extended", VideoQuality.hd1080p.rawValue, VideoCodec.h264.rawValue, "Combined files hidden"])
        #expect(view.resultLabel(1, more: false) == "No other ready versions")
        #expect(view.resultLabel(2, more: true) == "2+ results")
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let content = view.padding(16).frame(width: 460).background(Color(red: 0.08, green: 0.12, blue: 0.19))
                .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: content).uiImage)
            #expect(image.size.width == 460 && image.size.height > 120)
            if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_FAILURE_CHOICES"] {
                let file = URL(fileURLWithPath: folder).appendingPathComponent(size.isAccessibilitySize ? "filters-ax.png" : "filters.png")
                try #require(image.pngData()).write(to: file)
            }
        }
        #expect(view.activeFilters.count == 4 && search.isFindingRelease)
    }

    @Test func finderRetainsHideCombinedFilesWithoutHidingAnUnresolvedPack() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        var combined = direct(41, extension: "mp4", quality: .hd1080p, codec: .h264)
        combined.directStreamURL = "https://8.8.8.8/Show.S02E03-E04.mp4"
        var episode = direct(42, extension: "mp4", quality: .hd1080p, codec: .h264)
        episode.directStreamURL = "https://8.8.8.8/Show.S02E03.mp4"
        var pack = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Show.S02E03-E04.1080p")
        pack.cacheAvailability = .cached
        pack.cachedOnService = DebridServiceType.torBox.rawValue
        PlayerReadySourceSearchRefinements(.init(hidesCombinedFiles: true)).apply(to: search)
        search.setSearchResults([combined, episode, pack], initialBatchSize: 6)

        #expect(Set(search.results.map(\.id)) == Set([episode.id, pack.id]))
        #expect(search.matchingResultCount == 2)
        #expect(search.allResultsSnapshot.count == 3)

        let preview = TorrentSearchState()
        preview.beginPickerPresentation()
        PlayerReadySourceSearchRefinements(.init(hidesCombinedFiles: true)).apply(to: preview)
        preview.showReadySearchPreview([combined, episode, pack], limit: 1)
        #expect(preview.results.map(\.id) == [episode.id])
    }

    @Test func recoveryHeaderCountsOtherVersionsOnlyAfterAllPagesAreVisible() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        let rows = (1...3).map { direct($0, extension: "mp4", quality: .hd1080p, codec: .h264) }
        let header = PlayerReadyFinderWindowHeader(preview: .init(id: "fixture", type: .movie, title: "Film"),
            search: search, showsPreviousResults: false, knownUnavailable: 1, scopeAction: nil)
        search.setSearchResults(rows, initialBatchSize: 1)
        #expect(header.resultLabel(3, more: false) == "3 results")
        #expect(search.revealMoreResults(batchSize: 1))
        #expect(header.resultLabel(3, more: false) == "2 other ready versions")
        search.setSearchResults(Array(rows.prefix(2)), initialBatchSize: 1)
        #expect(!header.onlyUnavailableMatches && header.resultLabel(2, more: false) == "1 other ready version")
        search.setSearchResults([rows[0]], initialBatchSize: 1)
        #expect(header.onlyUnavailableMatches && header.resultLabel(1, more: false) == "No other ready versions")
    }

    @Test func resolvedCombinedFileDoesNotSwitchAndOnlyItsProvenProviderIsRemembered() throws {
        let search = TorrentSearchState()
        PlayerReadySourceSearchRefinements(.init(hidesCombinedFiles: true)).apply(to: search)
        let hash = String(repeating: "a", count: 40)
        var pack = Fixtures.torrent(hash: hash, title: "Show.S02E03-E04.1080p")
        pack.cacheAvailability = .cached
        pack.cachedOnService = DebridServiceType.torBox.rawValue
        search.setSearchResults([pack], initialBatchSize: 6)
        func resolved(_ name: String, service: DebridServiceType, hash: String) throws -> StreamInfo {
            let context = try #require(StreamRecoveryContext(infoHash: hash, resolvedDebridService: service.rawValue,
                resolvedFileName: name, reuseExistingTransferOnly: true))
            return Fixtures.stream(fileName: name, debridService: service.rawValue, recoveryContext: context)
        }
        let separate = try resolved("Show.S02E03.mp4", service: .torBox, hash: hash)
        #expect(!search.rejectsCombinedReadyFile(separate, for: pack))
        let otherProvider = try resolved("Show.S02E03-E04.mp4", service: .realDebrid, hash: hash)
        #expect(search.rejectsCombinedReadyFile(otherProvider, for: pack))
        let otherRelease = try resolved("Show.S02E03-E04.mp4", service: .torBox, hash: String(repeating: "b", count: 40))
        #expect(search.rejectsCombinedReadyFile(otherRelease, for: pack))
        #expect(!search.isKnownCombinedFile(pack) && search.results.map(\.id) == [pack.id])

        let combined = try resolved("Show.S02E03-E04.mp4", service: .torBox, hash: hash)
        #expect(search.rejectsCombinedReadyFile(combined, for: pack))
        #expect(search.isKnownCombinedFile(pack) && search.results.isEmpty)
        var differentProvider = pack
        differentProvider.cachedOnService = DebridServiceType.realDebrid.rawValue
        #expect(!search.isKnownCombinedFile(differentProvider))
        search.setPickerFilters(.init(instantOnly: true))
        #expect(!search.rejectsCombinedReadyFile(combined, for: pack))
        #expect(search.results.map(\.id) == [pack.id])
        search.setPickerFilters(.init(instantOnly: true, hidesCombinedFiles: true))
        search.clearResolvedCombinedFiles()
        #expect(search.results.map(\.id) == [pack.id])
    }

    @Test func opaqueDirectLinkDoesNotInferFileContentsFromTheReleaseTitle() throws {
        let search = TorrentSearchState()
        PlayerReadySourceSearchRefinements(.init(hidesCombinedFiles: true)).apply(to: search)
        var direct = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Show.S02E03-E04.1080p")
        direct.directStreamURL = "https://8.8.8.8/"
        let stream = try #require(direct.directStreamInfo)
        #expect(EpisodeTokenMatcher.combinedEpisodeLabel(inFileName: stream.fileName) != nil)
        #expect(!search.isKnownCombinedFile(direct))
        #expect(!search.rejectsCombinedReadyFile(stream, for: direct))
    }

    @Test func collapsedRefinementsAndFinderFilterRenderAtLargestTextWithoutSwitching() throws {
        let search = TorrentSearchState()
        let filter = PlayerSourceChoicePolicy.VersionFilter(name: "Dual Audio", resolution: .hd1080p, hidesCombinedFiles: true)
        PlayerReadySourceSearchRefinements(filter).apply(to: search)
        var clears = 0
        for size: DynamicTypeSize in [.large, .accessibility5] {
            let view = VStack(alignment: .leading, spacing: 24) {
                PlayerSourceActiveFilters(filter: filter, onClear: { clears += 1 })
                PlayerReadySourceFinderRefinements(search: search, includesEpisodeFiles: true)
            }
            .padding(28).frame(width: 700)
            .background(Color(red: 0.08, green: 0.12, blue: 0.19))
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: view).uiImage)
            #expect(image.size.width == 700 && image.size.height > 250)
            if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_FINDER_COMBINED_RENDER"] {
                let file = URL(fileURLWithPath: directory).appendingPathComponent(size.isAccessibilitySize ? "ax5.png" : "standard.png")
                try #require(image.pngData()).write(to: file)
            }
        }
        #expect(clears == 0 && search.pickerFilters.hidesCombinedFiles)
    }

    @Test func searchingForExpansionInTheWindowDoesNotShowCustomStereoAsAnExpandedCandidate() throws {
        let store = TorrentSearchState()
        store.beginPickerPresentation()
        let ordinary = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let expandedCandidates = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false,
            requiresAppleExpanded: true)
        var stereo = direct(70, extension: "mp4", quality: .uhd4k, codec: .h264)
        stereo.directStreamURL = "https://8.8.8.8/Release.70.SBS.mp4"
        let flat = direct(71, extension: "mp4", quality: .hd1080p, codec: .h264)
        let stereoStream = try #require(stereo.directStreamInfo)
        #expect(ordinary.unavailableMode(for: stereoStream) == nil)
        #expect(expandedCandidates.unavailableMode(for: stereoStream) == .apple)

        let finder = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple, onlyExpandedCandidates: true)
        #expect(finder.apply(to: store))
        store.showReadySearchPreview([stereo, flat], limit: 1)
        #expect(store.results.map(\.id) == [flat.id])
        #expect(store.matchingBlockedReadyCount == 1)
        #expect(store.playbackRestriction(for: stereo, route: expandedCandidates, context: .playerEpisode)?.title
            == "Unavailable in Apple Expanded View")

        store.setSearchResults([stereo, flat], initialBatchSize: 2)
        #expect(store.results.map(\.id) == [flat.id])
        store.setPickerPlaybackRoute(ordinary, context: .playerEpisode)
        #expect(Set(store.results.map(\.id)) == Set([stereo.id, flat.id]))
    }

    @Test func windowedExpandedCandidatesStillRequireTheSavedAVPlayerAndDoNotOwnTheater() async throws {
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple, onlyExpandedCandidates: true)
        #expect(route.requiresAppleExpanded && !route.context.retainsAVPlayer)
        await #expect(throws: PlayerReadySourceFinderRoute.Failure.engineChanged) {
            try await route.confirm(readSavedMode: { .ksPlayerDirect }, ownsChoice: { true })
        }
        #expect(try await route.confirm(readSavedMode: { .apple }, ownsChoice: { true }) == .apple)
        let unavailable = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .ksPlayerDirect, onlyExpandedCandidates: true)
        let store = TorrentSearchState()
        _ = unavailable.apply(to: store)
        #expect(!unavailable.owns(store))
        await #expect(throws: CancellationError.self) {
            try await unavailable.confirm(readSavedMode: {
                Issue.record("An unconfirmed filter must not authorize a player.")
                return .apple
            }, ownsChoice: { true })
        }

        var pendingFile = Fixtures.torrent(hash: String(repeating: "6", count: 40), title: "Ready archive")
        pendingFile.cacheAvailability = .cached
        #expect(route.restriction(for: pendingFile, in: store) == nil)
        let resolvedStereo = Fixtures.stream(url: "https://8.8.8.8/stream", codec: .h264, fileName: "Ready.SBS.mp4")
        // PlayerEngineSelector.engineOrder: frame-packed 3D (here SBS) plays in VPStudio Player.
        #expect(PlayerSourceChoicePolicy.route(for: resolvedStereo, mode: .apple) == .ksPlayer)
        #expect(PlayerSourceChoicePolicy.route(for: resolvedStereo, mode: .apple,
            requiresAppleExpanded: route.requiresAppleExpanded) == .requiresCustomStereo)
    }

    @Test func blockedFirstBatchCannotHideALaterCompatibleReadyLinkWhileSearchContinues() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        search.setPickerPlaybackRoute(.init(mode: .apple, allowsExternalPlayback: false), context: .playerEpisode)
        let blocked = (1...12).map { direct($0, extension: "avi", quality: .uhd4k, codec: .unknown) }
        let ready = direct(40, extension: "mp4", quality: .hd1080p, codec: .h264)
        search.showReadySearchPreview(blocked, limit: 12)
        #expect(search.results.isEmpty && search.matchingBlockedReadyCount == 12)
        search.showReadySearchPreview(blocked + [ready], limit: 12)
        #expect(search.results.map(\.id) == [ready.id])
        #expect(search.pickerSummary.instant == 1 && search.pickerSummary.readyQualities == [.hd1080p])
        #expect(search.matchingBlockedReadyCount == 12)

        search.setSearchResults(blocked + [ready], initialBatchSize: 12)
        #expect(search.results.map(\.id) == [ready.id])
        #expect(search.allResultsSnapshot.count == 13)
    }

    @Test func finderWiresRouteBeforeDiscoveryAndRechecksItBeforeResolvingAChoice() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let file = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerSourceChoiceList.swift")
        let source = try String(contentsOf: file, encoding: .utf8)
        let seed = try #require(source.range(of: "startingRefinements.apply(to: model.torrentSearch)"))
        let configure = try #require(source.range(of: "access.configure(model)", range: seed.upperBound..<source.endIndex))
        let search = try #require(source.range(of: "await model.prepareEpisodeSourceSelection()", range: configure.upperBound..<source.endIndex))
        let installsRoute = source[configure.upperBound..<search.lowerBound].contains("applyFinderRoute(to: model)")
        #expect(installsRoute)
        let open = try #require(source.range(of: "private func openSource(_ presented:"))
        let resolve = try #require(source.range(of: "await access.target.resolve", range: open.upperBound..<source.endIndex))
        let ownsRoute = source[open.upperBound..<resolve.lowerBound].contains("confirmedRoute.owns(model.torrentSearch)")
        #expect(ownsRoute)
        let combinedCheck = try #require(source.range(of: "rejectsCombinedReadyFile(stream, for: row)",
            range: resolve.upperBound..<source.endIndex))
        let accept = try #require(source.range(of: "await access.accept", range: resolve.upperBound..<source.endIndex))
        #expect(combinedCheck.lowerBound < accept.lowerBound)
        #expect(source.contains("PlayerSourceActiveFilters(filter: filter"))
        #expect(!source.contains("if !showsFilters { filter = .init() }"))
        let player = try String(contentsOf: file.deletingLastPathComponent().appendingPathComponent("PlayerView.swift"), encoding: .utf8)
        let acceptance = try #require(player.range(of: "private func acceptInSessionReadySource("))
        let mode = try #require(player.range(of: "try await confirmedRoute.confirm(", range: acceptance.upperBound..<player.endIndex))
        let switchSource = try #require(player.range(of: "switchToStream(stream", range: mode.upperBound..<player.endIndex))
        let confirmation = player[mode.upperBound..<switchSource.lowerBound]
        #expect(confirmation.contains("guard !Task.isCancelled, ownsChoice()"))
        #expect(confirmation.contains("requiresAppleExpanded: confirmedRoute.requiresAppleExpanded"))
        #expect(confirmation.contains("SourceFilterOptions.load(settings: appState.settingsManager)"))
        #expect(confirmation.contains("guard isExpanded || engineRevision == playbackModeRevision"))
        let handoffEnd = try #require(player.range(of: "private var windowedSourceContext",
            range: switchSource.upperBound..<player.endIndex))
        let handoff = player[switchSource.upperBound..<handoffEnd.lowerBound]
        #expect(handoff.contains("}, revalidate: { _ in\n                try await confirmSourceLimits()\n            }, commit:"))
        #expect(handoff.contains("} else {\n            try await confirmWindowedSourceCommit(stream, mode: mode, scope: playbackScope, release: choice.release,"))
        #expect(handoff.contains("try accept(nil, ownsCommit: ownsChoice)"))
        #expect(handoff.contains("viewingReadySourceHandoff.stage"))
        #expect(player[switchSource.lowerBound...].hasPrefix("switchToStream(stream, keepsExpandedAVPlayer: isExpanded"))
        #expect(source.contains("onlyExpandedCandidates: finderOnlyExpandedCandidates"))
    }

    @Test(arguments: ["unchanged", "engine", "quality"])
    func viewingFinderCommitsOnlyAfterDismissalAndASecondSettingsRead(_ outcome: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let existing = Fixtures.stream(url: "https://93.184.216.34/current", fileName: "Current.mp4")
        let ready = Fixtures.stream(url: "https://93.184.216.34/other", quality: .uhd4k, codec: .h265,
            fileName: "Feature.2160p.HEVC.mkv")
        let release = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Feature 2160p",
            quality: .uhd4k, seeders: 10, cached: true, sizeBytes: 500)
        var initial = SourceFilterPreset.custom.defaultOptions
        initial.maximumQuality = nil
        try await settings.saveSourceFilterOptions(initial)
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        var reads = 0
        @MainActor func check(owns: @MainActor () -> Bool) async throws {
            try await PlayerSourceChoicePolicy.confirmWindowedCommit(ready, expectedMode: .apple, scope: .standard,
                release: release, ownsChoice: owns) { includingLimits in
                reads += 1
                return try await settings.windowedSourceCommitSettings(includingLimits: includingLimits)
            }
        }
        try await check(owns: { true })
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple, onlyExpandedCandidates: true)
        #expect(PlayerSourceChoicePolicy.route(for: ready, mode: .apple, scope: .standard,
            requiresAppleExpanded: route.requiresAppleExpanded) == .avPlayer)
        var handoff = PlayerViewingReadySourceHandoff()
        var active = existing
        var commits = 0
        let commit = PlayerViewingReadySourceHandoff.Commit(ownsSource: { active == existing },
            recheck: { try await check(owns: $0) }, useSource: { ownsCommit in
                #expect(ownsCommit())
                commits += 1
                active = ready
            })
        let staged = handoff.stage(commit, isViewingPresented: true)
        let duplicate = handoff.stage(commit, isViewingPresented: true)
        let stillOpen = handoff.takeAfterDismissal(isViewingPresented: true)
        #expect(staged && !duplicate && stillOpen == nil && reads == 1 && active == existing)
        if outcome == "engine" {
            try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.ksPlayerDirect.rawValue)
        } else if outcome == "quality" {
            var lower = initial
            lower.maximumQuality = .hd1080p
            try await settings.saveSourceFilterOptions(lower)
        }
        let dismissed = handoff.takeAfterDismissal(isViewingPresented: false)
        let pending = try #require(dismissed)
        let stale = handoff.takeAfterDismissal(isViewingPresented: false)
        #expect(stale == nil && pending.id == commit.id)
        switch outcome {
        case "engine":
            await #expect(throws: PlayerSourceChoicePolicy.WindowedCommitRefusal.engineChanged) {
                try await pending.run(ownsDismissedViewing: { true })
            }
        case "quality":
            await #expect(throws: PlayerSourceChoicePolicy.QueuedSourceLimits.excluded) {
                try await pending.run(ownsDismissedViewing: { true })
            }
        default:
            try await pending.run(ownsDismissedViewing: { true })
        }
        #expect(reads == 2 && commits == (outcome == "unchanged" ? 1 : 0))
        #expect(active == (outcome == "unchanged" ? ready : existing))
    }

    @Test func anotherPresentationRetiresTheStagedFinderAndAnInFlightRecheck() async throws {
        var handoff = PlayerViewingReadySourceHandoff()
        let owner = handoff.presentationRevision
        let replacesPending = PlayerViewingReadySourceHandoff.Commit(
            ownsSource: { handoff.presentationRevision == owner }, recheck: { _ in Issue.record("Retired before dismissal") },
            useSource: { _ in Issue.record("Retired choice used") })
        _ = handoff.stage(replacesPending, isViewingPresented: true)
        handoff.retire()
        let retired = handoff.takeAfterDismissal(isViewingPresented: false)
        #expect(retired == nil)

        let nextOwner = handoff.presentationRevision
        let duringRead = PlayerViewingReadySourceHandoff.Commit(
            ownsSource: { handoff.presentationRevision == nextOwner }, recheck: { ownsCommit in
                #expect(ownsCommit())
                handoff.retire()
                await Task.yield()
            }, useSource: { _ in Issue.record("A successful reply must not commit into a newer Viewing sheet") })
        _ = handoff.stage(duringRead, isViewingPresented: true)
        let dismissed = handoff.takeAfterDismissal(isViewingPresented: false)
        let pending = try #require(dismissed)
        await #expect(throws: CancellationError.self) {
            try await pending.run(ownsDismissedViewing: { true })
        }
    }

    @Test func theProductionViewingFinderWaitsForTheSheetDismissalCallback() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8)
        #expect(player.contains(".sheet(isPresented: $isShowingEnvironmentPicker, onDismiss: finishViewingReadySourceHandoff)"))
        #expect(player.contains("readySourceFinderAccess(isExpanded: false, fromViewing: fromViewing)"))
        let begin = try #require(player.range(of: "guard let ownsViewingSource else"))
        let end = try #require(player.range(of: "private func finishViewingReadySourceHandoff()",
            range: begin.upperBound..<player.endIndex))
        let branch = player[begin.lowerBound..<end.lowerBound]
        #expect(branch.contains("viewingReadySourceHandoff.stage(handoff, isViewingPresented: isShowingEnvironmentPicker)"))
        #expect(!branch.contains("switchToStream(") && !branch.contains("openAppleEnvironment"))
        let closureEnd = try #require(player.range(of: "private var windowedSourceContext", range: end.upperBound..<player.endIndex))
        let commit = player[end.lowerBound..<closureEnd.lowerBound]
        #expect(commit.contains("takeAfterDismissal(isViewingPresented: isShowingEnvironmentPicker)"))
        #expect(commit.contains("environmentMenuActionID == handoff.id"))
        #expect(commit.contains("handoff.run(ownsDismissedViewing: ownsDismissedViewing)"))
    }

    @Test func unconfirmedRouteCannotOwnSelectionsAndExpandedIgnoresTheSavedWindowedMode() async throws {
        let store = TorrentSearchState()
        store.beginPickerPresentation()
        let unconfirmed = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: nil)
        unconfirmed.apply(to: store)
        #expect(!unconfirmed.owns(store))
        await #expect(throws: CancellationError.self) {
            try await unconfirmed.confirm(readSavedMode: {
                Issue.record("Must not start a selection without a displayed mode")
                return .apple
            }, ownsChoice: { true })
        }
        let expanded = PlayerReadySourceFinderRoute(isExpanded: true, windowedMode: .ksPlayerDirect)
        #expect(expanded == PlayerReadySourceFinderRoute(isExpanded: true, windowedMode: nil))
        #expect(expanded.apply(to: store) && expanded.owns(store))
        let mode = try await expanded.confirm(readSavedMode: {
            Issue.record("Expanded ignores the setting for the next windowed video")
            return .ksPlayerDirect
        }, ownsChoice: { true })
        #expect(mode == .apple)
    }

    @Test func aSettingsChangeOrLostPageRefusesTheOldSelectionBeforeHandoff() async throws {
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple)
        await #expect(throws: PlayerReadySourceFinderRoute.Failure.engineChanged) {
            try await route.confirm(readSavedMode: { .ksPlayerDirect }, ownsChoice: { true })
        }
        var ownsPage = true
        await #expect(throws: CancellationError.self) {
            try await route.confirm(readSavedMode: { ownsPage = false; return .apple }, ownsChoice: { ownsPage })
        }
        let mode = try await route.confirm(readSavedMode: { .apple }, ownsChoice: { true })
        #expect(mode == .apple)
    }

    @Test(arguments: ["expanded-quality", "expanded-size", "windowed-seeders", "expanded-allowed", "windowed-allowed"])
    func readyFinderCommitRechecksTheActualFileAndReleaseAfterLimitsAreSaved(_ scenario: String) async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: TestSecretStore())
        let existing = Fixtures.stream(url: "https://93.184.216.34/current", fileName: "Current.mp4")
        let release = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Night Shift S02E04",
            quality: .unknown, seeders: 10, cached: true, sizeBytes: 0)
        let checksSize = scenario == "expanded-size"
        let stream = Fixtures.stream(url: "https://93.184.216.34/ready", quality: checksSize ? .hd720p : .uhd4k,
            fileName: checksSize ? "Night.Shift.S02E04.720p.mkv" : "Night.Shift.S02E04.2160p.mkv",
            sizeBytes: 9 * 1_073_741_824)
        let choice = PlayerReadySourceFinderChoice(release: release, stream: stream)
        func confirm() async throws {
            try await choice.confirmLimits(read: { try await SourceFilterOptions.load(settings: settings) }, ownsChoice: { true })
        }
        try await confirm()
        var updated = SourceFilterPreset.custom.defaultOptions
        switch scenario {
        case "expanded-quality": updated.maximumQuality = .hd1080p
        case "expanded-size": updated.dataSaverEnabled = true
        case "windowed-seeders": updated.minimumSeeders = 20
        default: updated.maximumSizeGB = 10
        }
        let expanded = scenario.hasPrefix("expanded")
        let allowsSwitch = scenario.hasSuffix("-allowed")
        let allowedEvidence = SourceFilterPolicy.shouldKeep(release, options: updated)
        #expect(allowedEvidence == (scenario != "windowed-seeders"))
        #expect(SourceFilterPolicy.shouldKeepResolved(stream, options: updated) == (allowsSwitch || scenario == "windowed-seeders"))

        var staged = [Int]()
        var discarded = [Int]()
        var selected = existing
        func select() async throws {
            if expanded {
                try await NativeExpandedSourcePreparation.replace(ownsSelection: { true }, prepare: {
                    staged.append(1)
                    try await settings.saveSourceFilterOptions(updated)
                    return 1
                }, revalidate: { _ in
                    try await confirm()
                }, commit: { _ in selected = stream }, discard: { discarded.append($0) })
            } else {
                try await settings.saveSourceFilterOptions(updated)
                try await confirm()
                selected = stream
            }
        }
        if allowsSwitch {
            try await select()
        } else {
            await #expect(throws: PlayerReadySourceFinderChoice.Failure.sourceLimitsChanged) { try await select() }
        }
        #expect(try await SourceFilterOptions.load(settings: settings) == updated)
        #expect(selected == (allowsSwitch ? stream : existing))
        #expect(staged == (expanded ? [1] : []))
        #expect(discarded == (expanded && !allowsSwitch ? [1] : []))
    }

    @Test func aFailedOrSupersededLimitsReadCannotAuthorizeTheReadyReplacement() async throws {
        let choice = PlayerReadySourceFinderChoice(release: Fixtures.torrent(hash: String(repeating: "b", count: 40),
            title: "Night Shift", cached: true), stream: Fixtures.stream(fileName: "Night.Shift.mp4"))
        await #expect(throws: PlayerReadySourceFinderChoice.Failure.sourceLimitsUnavailable) {
            try await choice.confirmLimits(read: { throw URLError(.cannotLoadFromNetwork) }, ownsChoice: { true })
        }
        var ownsChoice = true
        await #expect(throws: CancellationError.self) {
            try await choice.confirmLimits(read: {
                ownsChoice = false
                return .default
            }, ownsChoice: { ownsChoice })
        }
        await #expect(throws: CancellationError.self) {
            try await choice.confirmLimits(read: {
                Issue.record("A withdrawn choice must not read the settings.")
                return .default
            }, ownsChoice: { false })
        }
    }

    @Test func previewBudgetBoundsIncompatibleEvidenceWithoutCrowdingOutPlayableRows() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        let route = PlayerReadySourceFinderRoute(isExpanded: true, windowedMode: nil)
        route.apply(to: search)
        let blocked = (1...15).map { direct($0, extension: "avi", quality: .uhd4k, codec: .unknown) }
        let ready = (40...54).map { direct($0, extension: "mp4", quality: .hd1080p, codec: .h264) }
        search.showReadySearchPreview(blocked + ready, limit: 12)
        #expect(search.allResultsSnapshot.count == 24 && search.matchingBlockedReadyCount == 12)
        #expect(search.results.map(\.id) == ready.prefix(12).map(\.id))
        search.setReleaseSearchText("Release 1")
        #expect(search.results.isEmpty && search.matchingBlockedReadyCount > 0)
        search.setReleaseSearchText("Release 40")
        #expect(search.results.map(\.id) == [ready[0].id] && search.matchingBlockedReadyCount == 0)
        let directRoute = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .ksPlayerDirect)
        #expect(directRoute.apply(to: search) && directRoute.owns(search) && !route.owns(search))
        search.setReleaseSearchText("Release 1")
        #expect(!search.results.isEmpty && search.matchingBlockedReadyCount == 0)
    }

    @Test func theAllSourcesPreviewStillUsesTheOrdinaryLimitAndRank() {
        let store = TorrentSearchState()
        store.beginPickerPresentation()
        PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple).apply(to: store)
        store.setPickerScope(readyOnly: false)
        let first = direct(60, extension: "avi", quality: .uhd4k, codec: .unknown)
        let second = direct(61, extension: "mp4", quality: .hd720p, codec: .h264)
        store.showReadySearchPreview([first, second], limit: 1)
        #expect(store.allResultsSnapshot == [first] && store.results == [first])
    }

    @Test func finderExplainsSavedLimitsAndReusesDiscoveryOnReturnFromItsEditor() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        #if VPSTUDIO_READY_LIMIT_NOTICE_BASELINE
        let directory = try #require(ProcessInfo.processInfo.environment["VPSTUDIO_READY_LIMIT_SOURCE"])
        let sourceDirectory = URL(fileURLWithPath: directory)
        let file = sourceDirectory.appendingPathComponent("PlayerSourceChoiceList.swift")
        let settingsFile = sourceDirectory.appendingPathComponent("PlayerSettingsView.swift")
        #else
        let file = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerSourceChoiceList.swift")
        let settingsFile = root.appendingPathComponent("VPStudio/Views/Windows/Settings/Destinations/PlayerSettingsView.swift")
        #endif
        let source = try String(contentsOf: file, encoding: .utf8)
        let settings = try String(contentsOf: settingsFile, encoding: .utf8)
        #expect(source.contains("PlayerReadyFinderSourceLimitsNotice(report: sourceLimits"))
        #expect(source.contains("PlayerSettingsView(sourceLimitsOnly: true)"))
        #expect(source.contains("if newSearch { await model.searchTorrents() }\n                else { await model.prepareEpisodeSourceSelection() }"))
        #expect(source.contains(".publisher(for: .sourceFilterOptionsDidChange)"))
        #expect(settings.contains("if sourceLimitsOnly {\n                let options = try await SourceFilterOptions.load"))
        #expect(source.contains(".task(id: SourceLimitsReadKey(revision: sourceLimitsRevision, editorIsOpen: showsSourceLimits))"))
        #expect(source.contains("(!rows.isEmpty || roomLimitsReplacedEmptyState)"))
    }

    #if !VPSTUDIO_READY_LIMIT_NOTICE_BASELINE
    @Test func changingSavedLimitsAdmitsDeliveredReadyRowsWithoutSearchingAgain() async throws {
        let db = try DatabaseManager(inMemoryNamed: "ready-finder-limits-\(UUID())")
        try await db.migrate()
        let settings = SettingsManager(database: db, secretStore: TestSecretStore())
        let app = AppState(database: db, settingsManager: settings)
        let ready = direct(91, extension: "mp4", quality: .hd1080p, codec: .h264)
        let pending = Fixtures.torrent(hash: String(repeating: "f", count: 40), title: "Another Release", quality: .uhd4k)
        let indexer = ReadyLimitNoticeIndexer(rows: [ready, pending])
        let debrid = StubDebridManager()
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: debrid,
            downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt1122334", type: .movie, title: "Fixture Movie")
        defer { model.cancelInFlightWork() }
        model.torrentSearch.beginPickerPresentation()
        PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple).apply(to: model.torrentSearch)
        model.torrentSearch.setReleaseSearchText("Release")

        var limits = SourceFilterOptions.default
        limits.maximumQuality = .hd720p
        try await settings.saveSourceFilterOptions(limits)
        var visit = PlayerReadyFinderSearchVisit()
        let initialRequestsNewSearch = visit.requestsNewSearch(0)
        #expect(!initialRequestsNewSearch)
        await model.prepareEpisodeSourceSelection()
        #expect(await indexer.requestCount == 1)
        #expect(model.torrentSearch.results.isEmpty)
        let report = try #require(PlayerReadyFinderSourceLimits(search: model.torrentSearch, searchSettled: true))
        #expect(report.excludedReleases == 2 && report.activeLimits.contains("720p max"))
        #expect(PlayerReadyFinderSourceLimits(search: model.torrentSearch, searchSettled: false) == nil)

        model.cancelInFlightWork()
        limits.maximumQuality = .hd1080p
        try await settings.saveSourceFilterOptions(limits)
        let returnRequestsNewSearch = visit.requestsNewSearch(0)
        #expect(!returnRequestsNewSearch)
        await model.prepareEpisodeSourceSelection()
        #expect(await indexer.requestCount == 1)
        #expect(model.torrentSearch.results.map(\.id) == [ready.id])
        #expect(model.torrentSearch.releaseSearchText == "Release" && model.torrentSearch.pickerFilters.instantOnly)
        #expect(PlayerReadyFinderSourceLimits(search: model.torrentSearch, searchSettled: true)?.excludedReleases == 1)
        #expect(await debrid.instantResolutionCount == 0 && app.activePlayerSession == nil)

        let explicitlyRequestsNewSearch = visit.requestsNewSearch(1)
        #expect(explicitlyRequestsNewSearch)
        await model.searchTorrents()
        #expect(await indexer.requestCount == 2)
        let remountRequestsNewSearch = visit.requestsNewSearch(1)
        #expect(!remountRequestsNewSearch)
    }

    @Test func savedLimitNoticeRendersAtLargestTextWithoutOfferingTransferActions() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_READY_LIMIT_RENDER"] else { return }
        let state = TorrentSearchState()
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        state.setSourceFilterOptions(limits)
        state.setSearchResults([direct(91, extension: "mp4", quality: .hd1080p, codec: .h264)], initialBatchSize: 6)
        state.markCompletedSearch(episodeId: nil, contextKey: "fixture")
        let report = try #require(PlayerReadyFinderSourceLimits(search: state, searchSettled: true))
        var actions = 0
        for (name, width, size) in [("standard", 560.0, DynamicTypeSize.large), ("ax5", 440.0, .accessibility5)] {
            for room in [false, true] {
                let pane = PlayerReadyFinderSourceLimitsNotice(report: report, editsInSheet: !room) { actions += 1 }
                    .frame(width: width).padding(20).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let png = try #require(ImageRenderer(content: pane).uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: output)
                    .appendingPathComponent("ready-limits-\(room ? "room" : "sheet")-\(name).png"))
            }
        }
        #expect(actions == 0)
    }
    #endif

    private func direct(_ id: Int, extension ext: String, quality: VideoQuality, codec: VideoCodec) -> TorrentResult {
        var row = Fixtures.torrent(hash: String(format: "%040x", id), title: "Release \(id)", quality: quality, codec: codec)
        row.directStreamURL = "https://8.8.8.8/release-\(id).\(ext)"
        return row
    }
}

#if !VPSTUDIO_READY_LIMIT_NOTICE_BASELINE
private actor ReadyLimitNoticeIndexer: DetailIndexerManaging {
    let rows: [TorrentResult]
    private(set) var requestCount = 0

    init(rows: [TorrentResult]) { self.rows = rows }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        requestCount += 1
        return rows
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] { [] }
}
#endif
#endif
