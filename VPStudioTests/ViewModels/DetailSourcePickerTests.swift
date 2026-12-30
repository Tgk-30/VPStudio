import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Source picker and first ready stream", .serialized)
struct DetailSourcePickerTests {
    @Test @MainActor
    func versionHeadingsPreserveEditionAndTechnicalDistinctions() {
        let name = "Bleach.S02E06.Extended.Edition.1080p.WEB-DL.DUAL.DDP5.1.H.264-GROUP"
        #expect(VersionHeading.compact(name)
            == "Bleach S02E06 Extended Edition 1080p WEB-DL DUAL DDP5.1 H.264-GROUP")
        #expect(VersionHeading.compact("劇場版_特別編_2160p_7.1_h.265") == "劇場版 特別編 2160p 7.1 h.265")
        for title in ["Mr. Robot", "U.S.A.", "A Film. Part 1. 1080p", "https://example.invalid/copy.1080p.mp4"] {
            #expect(VersionHeading.compact(title) == title)
        }
    }

    #if os(visionOS)
    @Test @MainActor
    func aFinishedSearchDoesNotMoveTheReadyPlayActionAtLargestText() throws {
        func height(searching: Bool) throws -> CGFloat {
            let heading = DetailSourcePickerHeading(isSearching: searching, hasReadySources: true)
                .frame(width: 460)
                .environment(\.dynamicTypeSize, .accessibility5)
            return try #require(ImageRenderer(content: heading).uiImage).size.height
        }
        #expect(try height(searching: true) == height(searching: false))

        let model = DetailViewModel(appState: IsolatedAppState.make(testHooks: .init()))
        let context = SourcePickerPlaybackContext.expandedEpisode
        model.mediaItem = MediaItem(id: "tt2345612", type: .movie, title: "Harbor Passage")
        model.torrentSearch.beginPickerPresentation()
        model.torrentSearch.setPickerPlaybackRoute(context.retainedReadyRoute, context: context)
        let rows = (1...3).map { source($0, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/\($0).mp4") }
        func playButtonBand() throws -> ClosedRange<Int> {
            let section = DetailTorrentsSection(viewModel: model, mediaType: .movie, streamResultsAnchor: "quiet",
                isPlayerOpening: .constant(false), playerOpeningError: .constant(nil),
                showsSectionHeading: false, playbackContext: context, onPlayTorrent: { _, _ in Issue.record("Unexpected action") })
                .fixedSize(horizontal: false, vertical: true)
                .frame(width: 460, alignment: .topLeading)
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, .accessibility5)
            let rendered = try #require(ImageRenderer(content: section).uiImage)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_READY_PAGE_OUTPUT"] {
                let name = model.isLoading(.torrentSearch) ? "opening" : "settled"
                try #require(rendered.pngData()).write(to: URL(fileURLWithPath: output).appending(path: "detail-\(name).png"))
            }
            // Compare the white Play surface, not antialiasing on the
            // rounded edges of unrelated controls in the same crop.
            let image = try #require(rendered.cgImage)
            let width = 180, height = 500
            let slice = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: width, height: height)))
            let context = try #require(CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
            context.draw(slice, in: CGRect(x: 0, y: 0, width: width, height: height))
            let pixels = try #require(context.data).assumingMemoryBound(to: UInt8.self)
            let rows = (0..<height).filter { y in
                (0..<width).count { x in pixels[y * width + x] > 245 } > 90
            }
            let band = try #require(rows.first)...#require(rows.last)
            #expect(abs(band.count - Int(VPSpace.minTapTarget)) <= 4)
            return band
        }
        model.viewState = .loading(.torrentSearch)
        model.torrentSearch.showReadySearchPreview(rows, limit: 2)
        let opening = try playButtonBand()
        model.viewState = .loaded
        model.torrentSearch.setSearchResults(rows, initialBatchSize: 2)
        #expect(try playButtonBand() == opening)
    }

    /// The real versions list (DetailTorrentsSection) mounted live with five versions, ready to
    /// play from direct links, showing every version rather than only ready ones.
    @MainActor
    private func mountedVersions(_ rows: [TorrentResult]) throws -> (DetailViewModel, SwiftUIViewDiagnosticHost.LiveHost) {
        let model = DetailViewModel(appState: IsolatedAppState.make(testHooks: .init()))
        let context = SourcePickerPlaybackContext.expandedEpisode
        model.mediaItem = MediaItem(id: "tt2345612", type: .movie, title: "Harbor Passage")
        model.torrentSearch.beginPickerPresentation()
        model.torrentSearch.setPickerPlaybackRoute(context.retainedReadyRoute, context: context)
        model.torrentSearch.setPrioritizesInstantPlayback(false)
        model.viewState = .loaded
        model.torrentSearch.setSearchResults(rows, initialBatchSize: rows.count)
        model.torrentSearch.setPickerScope(readyOnly: false)
        let section = DetailTorrentsSection(viewModel: model, mediaType: .movie, streamResultsAnchor: "versions",
            isPlayerOpening: .constant(false), playerOpeningError: .constant(nil),
            showsSectionHeading: false, playbackContext: context, onPlayTorrent: { _, _ in Issue.record("Unexpected play") })
            .frame(width: 900, alignment: .topLeading)
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView { section }, width: 900, height: 3_000)
        return (model, host)
    }

    @MainActor
    private func shownVersions(_ host: SwiftUIViewDiagnosticHost.LiveHost, of names: [String]) -> Set<String> {
        let text = host.accessibleText()
        return Set(names.filter { name in text.contains { $0.contains(name) } })
    }

    /// Acceptance turn V, matrix row P07 (the press driver cannot open these menus): the versions
    /// list's Resolution and Codec filters. Choosing a value narrows the mounted list to that value,
    /// the menu then reads the choice, "Any" brings every version back, and the list's own Clear
    /// Formats button clears both. The menus are driven through the binding the list gives them
    /// (TorrentSearchState.setPickerFilters, the binding's setter); Clear Formats is pressed.
    @Test @MainActor
    func resolutionAndCodecFiltersNarrowTheMountedListAndAnyRestoresIt() async throws {
        var rows: [TorrentResult] = []
        for (number, quality, codec) in [(1, VideoQuality.uhd4k, VideoCodec.h265), (2, .uhd4k, .h265),
                                         (3, .hd1080p, .h264), (4, .hd1080p, .h265), (5, .hd720p, .h264)] {
            var row = source(number, quality: quality, codec: codec, url: "https://8.8.8.8/\(number).mp4")
            // Spaced names: the row shows a dotted release name with spaces (VersionHeading.compact).
            row.title = "Harbor Passage Version \(number)"
            rows.append(row)
        }
        let names = rows.map(\.title)
        let (model, host) = try mountedVersions(rows)
        defer { host.close() }
        func menu(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { $0.accessibilityLabel == label }
        }
        func setFilters(_ change: (inout SourcePickerFilters) -> Void) {
            var filters = model.torrentSearch.pickerFilters
            change(&filters)
            model.torrentSearch.setPickerFilters(filters)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            shownVersions(host, of: names).count == 5 && menu("Resolution") != nil && menu("Video codec") != nil
        }, "the list did not show five versions and both filters: \(host.accessibleText())")
        #expect(menu("Resolution")?.accessibilityValue == "Any" && menu("Video codec")?.accessibilityValue == "Any")

        setFilters { $0.quality = .uhd4k }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: names) == Set(names[0...1]) },
                "4K did not narrow the list: \(shownVersions(host, of: names))")
        #expect(menu("Resolution")?.accessibilityValue == VideoQuality.uhd4k.rawValue)

        setFilters { $0.quality = nil; $0.codec = .h264 }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: names) == [names[2], names[4]] },
                "H.264 did not narrow the list: \(shownVersions(host, of: names))")
        #expect(menu("Video codec")?.accessibilityValue == VideoCodec.h264.rawValue
                && menu("Resolution")?.accessibilityValue == "Any")

        setFilters { $0.codec = nil }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: names).count == 5 },
                "Any did not bring every version back: \(shownVersions(host, of: names))")

        setFilters { $0.quality = .hd1080p; $0.codec = .h265 }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: names) == [names[3]] },
                "1080p H.265 did not narrow to one version: \(shownVersions(host, of: names))")
        try #require(menu("Clear source format filters")?.accessibilityActivate() == true,
                     "no Clear Formats: \(host.accessibleText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: names).count == 5 },
                "Clear Formats did not bring every version back: \(shownVersions(host, of: names))")
        #expect(model.torrentSearch.pickerFilters.quality == nil && model.torrentSearch.pickerFilters.codec == nil)
    }

    /// Acceptance turn V, matrix row P07: Find Version on the mounted list. Pressing it opens the
    /// name field; a release name finds that version; a name nothing matches says so; Clear Name
    /// brings the list back and Close Find closes the field. The typed text goes through the
    /// field's binding (TorrentSearchState.setReleaseSearchText); the buttons are pressed.
    @Test @MainActor
    func findVersionFindsTheNamedVersionOrSaysThereIsNone() async throws {
        // Spaced names, as the row shows them (VersionHeading.compact turns dots into spaces).
        let titles = ["Harbor Passage 2024 1080p WEB-DL DUAL", "Harbor Passage 2024 2160p BluRay REMUX",
                      "Harbor Passage 2024 720p HDTV"]
        let rows = titles.enumerated().map { index, title in
            var row = source(index + 1, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/find\(index).mp4")
            row.title = title
            return row
        }
        let (model, host) = try mountedVersions(rows)
        defer { host.close() }
        func button(_ label: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
            shownVersions(host, of: titles).count == 3 && button("Find Version") != nil
        }, "no list with Find Version: \(host.accessibleText())")
        try #require(button("Find Version")?.accessibilityActivate() == true)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains("Find a Version") }
        }, "Find Version did not open the name field: \(host.accessibleText())")

        model.torrentSearch.setReleaseSearchText("remux")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: titles) == [titles[1]] },
                "the name did not find its version: \(shownVersions(host, of: titles))")

        model.torrentSearch.setReleaseSearchText("Atmos")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            shownVersions(host, of: titles).isEmpty && host.accessibleText().contains { $0.contains("No Matching Releases") }
        }, "a name with no match did not say so: \(host.accessibleText())")

        try #require(button("Clear Name")?.accessibilityActivate() == true, "no Clear Name: \(host.accessibleText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { shownVersions(host, of: titles).count == 3 },
                "Clear Name did not bring the list back: \(shownVersions(host, of: titles))")
        #expect(model.torrentSearch.releaseSearchText.isEmpty)
        try #require(button("Close Find")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { button("Find Version") != nil }, "Close Find left the field open")
    }

    @Test @MainActor
    func wrappingTheReleaseNameDoesNotMoveTheButtonsToANewRow() throws {
        func height(title: String, width: CGFloat) throws -> CGFloat {
            var item = source(1, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/movie.mp4")
            item.title = title
            let row = TorrentResultRow(torrent: item, isPlayerOpening: .constant(false),
                playerOpeningError: .constant(nil), onPlay: { _ in }, onDownload: {})
                .frame(width: width)
                .environment(\.dynamicTypeSize, .large)
            return try #require(ImageRenderer(content: row).uiImage).size.height
        }
        let short = try height(title: "Harbor Passage", width: 640)
        let wrapped = try height(title: "Harbor Passage · Extended Edition", width: 640)
        #expect(wrapped < short + VPSpace.minTapTarget)
        #expect(try height(title: "Harbor Passage", width: 440) >= short + VPSpace.minTapTarget)
    }
    #endif

    @Test @MainActor
    func releaseFindSearchesAllLoadedPagesWithoutChangingPlaybackSelectionOrLimits() {
        let state = TorrentSearchState()
        let first = source(1, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/dual-audio.mp4")
        var matching = source(93, quality: .hd1080p, codec: .h265)
        matching.title = "Example.Duál-Audio.WEB-DL"
        matching.cacheAvailability = .cached
        var blocked = source(94, quality: .uhd4k, codec: .h265)
        blocked.title = matching.title
        blocked.cacheAvailability = .cached
        let others = (5..<46).map { source($0, quality: .hd1080p, codec: .h265) }
        state.setPrioritizesInstantPlayback(false)
        state.setSearchResults([first] + others + [matching, blocked], initialBatchSize: 4)
        var limits = SourceFilterOptions.default
        limits.maximumQuality = .hd1080p
        state.setSourceFilterOptions(limits)
        let original = state.allResultsSnapshot
        let hashes = state.allHashes
        #expect(!state.results.contains(matching))

        state.setReleaseSearchText("  ＤＵＡＬ audio web.dl  ")
        #expect(state.isFindingRelease)
        #expect(state.results == [matching])
        #expect(state.pickerSummary.total == original.count)
        #expect(state.matchingResultCount == 1 && state.matchingInstantCount == 1)

        state.setPickerFilters(.init(instantOnly: true, quality: .hd720p, codec: .h264))
        #expect(state.results.isEmpty)
        #expect(state.isFindingRelease)
        state.setReleaseSearchText("")
        #expect(!state.isFindingRelease)
        #expect(state.results == [first])
        #expect(state.pickerFilters == .init(instantOnly: true, quality: .hd720p, codec: .h264))
        #expect(state.allResultsSnapshot == original && state.allHashes == hashes)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: state.allResultsSnapshot)
            == DetailPlaybackSelectionPolicy.bestCachedResult(from: original))
    }

    @Test @MainActor
    func releaseFindKeepsCurrentScopeAcrossCacheUpdatesButNotAcrossEpisodes() {
        let state = TorrentSearchState()
        var desired = source(9, quality: .hd1080p, codec: .h264)
        desired.title = "Episode.3.French.WEB-DL"
        var unrelated = source(10, quality: .hd1080p, codec: .h264)
        unrelated.title = "Episode.3.Dubbed"
        state.beginPickerPresentation()
        state.setSearchResults([unrelated, desired], initialBatchSize: 1)
        state.setReleaseSearchText("fren web")
        #expect(state.results.isEmpty)
        #expect(state.pickerReadiness(pendingCacheKeys: [unrelated.infoHash], unconfirmedCount: 0) == .none)
        #expect(state.pickerReadiness(pendingCacheKeys: [desired.infoHash], unconfirmedCount: 0) == .checking)
        #expect(state.retryableCacheKeys(in: [unrelated.infoHash, desired.infoHash]) == [desired.infoHash])
        state.updateCacheStatus([desired.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(state.results.map(\.id) == [desired.id])
        #expect(state.releaseSearchText == "fren web")
        state.setPickerScope(readyOnly: false)
        #expect(state.results.map(\.id) == [desired.id])
        state.setSearchResults([unrelated, desired], initialBatchSize: 1)
        #expect(state.results.map(\.id) == [desired.id])
        state.invalidateForEpisodeChange()
        #expect(state.releaseSearchText.isEmpty && !state.isFindingRelease)
        #expect(state.pickerFilters == .init(instantOnly: true))
        #expect(state.results.isEmpty)
    }

    @Test @MainActor
    func releaseFindDoesNotMatchURLPartsAndBoundsText() {
        let state = TorrentSearchState()
        let row = source(3, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/web-dl.mp4")
        state.setSearchResults([row], initialBatchSize: 1)
        state.setReleaseSearchText("web dl")
        #expect(state.results.isEmpty)
        state.setReleaseSearchText(" -- ")
        #expect(!state.isFindingRelease && state.results == [row])
        state.setReleaseSearchText(String(repeating: "a", count: 2_000))
        #expect(state.releaseSearchText.count == SourceReleaseQuery.maximumInputLength)
    }

    @Test @MainActor
    func releaseFinderRendersCompactAndEmptyControls() throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_FIND_OUTPUT"] else { return }
        for (name, size) in [("large", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            for open in [false, true] {
                let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
                    SourcePickerCounts(total: 42, matchingCount: open ? 0 : 42,
                        isFiltered: open, readiness: .none)
                    SourceReleaseFinder(isOpen: open, text: .constant(open ? "Dual Audio" : ""),
                        onOpen: {}, onClose: {})
                    if open {
                        SourcePickerNoMatches(filters: .init(instantOnly: true), readiness: .none,
                            isFindingRelease: true, onShowAll: {})
                    }
                }
                .frame(width: 520, alignment: .leading)
                .padding(20)
                .background(.black)
                .environment(\.colorScheme, .dark)
                .environment(\.dynamicTypeSize, size)
                #if canImport(UIKit)
                let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: folder).appending(path: "find-\(name)-\(open ? "open" : "closed").png"))
                #endif
            }
        }
    }

    @Test
    func cacheRecoveryOnlyAppearsForUnconfirmedResultsOfASettledSearch() {
        #expect(SourceCacheRecoveryPresentation(unconfirmedCount: 0, isSearching: false,
            hasSearchFailure: false, isChecking: false) == nil)
        #expect(SourceCacheRecoveryPresentation(unconfirmedCount: 2, isSearching: true,
            hasSearchFailure: false, isChecking: true) == nil)
        #expect(SourceCacheRecoveryPresentation(unconfirmedCount: 2, isSearching: false,
            hasSearchFailure: true, isChecking: false) == nil)
        #expect(SourceCacheRecoveryPresentation(unconfirmedCount: 1, isSearching: false,
            hasSearchFailure: false, isChecking: false)?.isChecking == false)
        #expect(SourceCacheRecoveryPresentation(unconfirmedCount: 1, isSearching: false,
            hasSearchFailure: false, isChecking: true)?.isChecking == true)
    }

    @Test @MainActor
    func pickerStartsWithReadyLinksAndExplicitAllDoesNotChangeDiscoveryOrAutomaticPlay() {
        let state = TorrentSearchState()
        let ready = source(91, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let checking = source(92, quality: .uhd4k, codec: .h265)
        var transfer = source(93, quality: .hd720p, codec: .h264)
        transfer.cacheAvailability = .notCached
        state.setSearchResults([ready, checking, transfer], initialBatchSize: 3)
        let hashes = state.allHashes
        let all = state.allResultsSnapshot
        state.beginPickerPresentation()
        #expect(state.pickerFilters.instantOnly)
        #expect(state.results == [ready])
        #expect(state.pickerSummary.total == 3)
        #expect(state.pickerSummary.readyQualities == [.hd720p] && state.pickerSummary.readyCodecs == [.h264])
        #expect(state.pickerSummary.qualities == [.uhd4k, .hd720p] && state.pickerSummary.codecs == [.h264, .h265])
        state.setPickerFilters(SourcePickerFilters(instantOnly: true, quality: .hd720p, codec: .h264))
        state.setPickerScope(readyOnly: false)
        #expect(state.pickerFilters == SourcePickerFilters(instantOnly: false, quality: .hd720p, codec: .h264))
        #expect(state.results == [ready, transfer])
        state.setSearchResults([ready, checking, transfer], initialBatchSize: 3)
        state.beginPickerPresentation()
        #expect(!state.pickerFilters.instantOnly)
        #expect(state.allHashes == hashes && state.allResultsSnapshot == all)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: state.allResultsSnapshot) == ready)
        state.invalidateForEpisodeChange()
        #expect(state.pickerFilters == SourcePickerFilters(instantOnly: true))
        #expect(state.results.isEmpty)
    }

    @Test @MainActor
    func readyShelfFillsTheVisibleBatchWithSourcesTheCurrentPlayerCanAttempt() {
        let state = TorrentSearchState()
        let avi = source(94, quality: .uhd4k, codec: .unknown, url: "https://8.8.8.8/legacy.avi")
        let mp4 = source(95, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let unchecked = source(96, quality: .hd1080p, codec: .h265)
        let route = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        state.setSearchResults([avi, mp4, unchecked], initialBatchSize: 1)
        let all = state.allResultsSnapshot
        state.beginPickerPresentation()
        // Cache alone admits the AVI above the compatible file.
        #expect(state.results == [avi])
        state.setPickerPlaybackRoute(route, context: .title)
        #expect(state.results == [mp4])
        #expect(state.pickerSummary.total == 3 && state.pickerSummary.instant == 1)
        #expect(state.pickerSummary.readyQualities == [.hd720p])
        #expect(state.pickerSummary.readyCodecs == [.h264])
        #expect(state.matchingInstantCount == 1 && state.matchingBlockedReadyCount == 1)
        #expect(!state.canLoadMoreResults)

        state.updateCacheStatus([unchecked.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(state.results == [mp4])
        #expect(state.matchingInstantCount == 2 && state.matchingBlockedReadyCount == 1)
        #expect(state.revealMoreResults(batchSize: 1))
        #expect(state.results.last?.id == unchecked.id)
        state.setPickerScope(readyOnly: false)
        #expect(state.results == [avi])
        #expect(state.matchingResultCount == 3 && state.matchingInstantCount == 2)
        #expect(Set(state.allResultsSnapshot.map(\.id)) == Set(all.map(\.id)))
        #expect(state.allHashes == [unchecked.infoHash])
    }

    @Test @MainActor
    func formatChoicesReflectTheOtherFilterAndActualReadyAdmission() {
        let state = TorrentSearchState()
        let h264 = source(201, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/feature.mp4")
        let hevc = source(202, quality: .uhd4k, codec: .h265)
        let blocked = source(203, quality: .hd720p, codec: .unknown, url: "https://8.8.8.8/legacy.wmv")
        state.setSearchResults([h264, blocked, hevc], initialBatchSize: 1)
        state.setPickerPlaybackRoute(.init(mode: .apple, allowsExternalPlayback: false), context: .title)
        let hashes = state.allHashes
        state.setPickerFilters(.init(instantOnly: true, quality: .uhd4k))
        #expect(state.pickerSummary.readyCodecs == [.h264])
        #expect(state.pickerSummary.codecOptions(for: state.pickerFilters).isEmpty)
        #expect(state.results.isEmpty)
        state.setPickerScope(readyOnly: false)
        #expect(state.pickerSummary.codecOptions(for: state.pickerFilters) == [.h265])
        #expect(state.results.map(\.id) == [hevc.id])

        state.setPickerFilters(.init(instantOnly: true, codec: .h265))
        #expect(state.pickerSummary.resolutionOptions(for: state.pickerFilters).isEmpty)
        state.updateCacheStatus([hevc.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(state.pickerSummary.resolutionOptions(for: state.pickerFilters) == [.uhd4k])
        #expect(state.pickerSummary.codecOptions(for: .init(instantOnly: true, quality: .uhd4k)) == [.h265])
        #expect(state.results.map(\.id) == [hevc.id] && state.pickerFilters.codec == .h265)

        state.setPickerFilters(.init(instantOnly: true, codec: .unknown))
        #expect(state.pickerSummary.resolutionOptions(for: state.pickerFilters).isEmpty)
        #expect(state.pickerSummary.resolutionOptions(for: .init(instantOnly: false, codec: .unknown)) == [.hd720p])
        #expect(state.pickerFilters.codec == .unknown)
        #expect(state.allHashes == hashes && state.allResultsSnapshot.count == 3)
        #expect(state.pickerSummary.total == 3 && state.pickerSummary.instant == 2)
    }

    @Test @MainActor
    func releaseFormatChoicesFollowCacheConfirmationAndKeepTheOtherFormatFilter() {
        let state = TorrentSearchState()
        let unrelated = source(210, quality: .uhd4k, codec: .h265, url: "https://8.8.8.8/other.mp4")
        var french = source(211, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/french.mp4")
        french.title = "Example French 1080p"
        var pending = source(212, quality: .hd720p, codec: .h264)
        pending.title = "Example French 720p"
        var blocked = source(213, quality: .uhd4k, codec: .unknown, url: "https://8.8.8.8/french.wmv")
        blocked.title = "Example French legacy"
        state.setSearchResults([unrelated, french, pending, blocked], initialBatchSize: 1)
        state.setPickerPlaybackRoute(.init(mode: .apple, allowsExternalPlayback: false), context: .title)
        state.beginPickerPresentation()
        state.setReleaseSearchText("French")
        #expect(state.results == [french])
        #expect(state.pickerSummary.readyQualities == [.hd1080p])
        #expect(state.pickerSummary.readyCodecs == [.h264])
        #expect(state.pickerSummary.total == 4 && state.pickerSummary.instant == 2)

        state.setPickerScope(readyOnly: false)
        #expect(state.pickerSummary.resolutionOptions(for: state.pickerFilters) == [.uhd4k, .hd1080p, .hd720p])
        #expect(state.pickerSummary.codecOptions(for: state.pickerFilters) == [.h264, .unknown])
        state.setPickerFilters(.init(instantOnly: true, quality: .hd720p, codec: .h264))
        #expect(state.results.isEmpty)
        #expect(state.pickerSummary.resolutionOptions(for: state.pickerFilters) == [.hd1080p])
        #expect(state.pickerSummary.codecOptions(for: state.pickerFilters).isEmpty)
        state.updateCacheStatus([pending.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(state.results.map(\.id) == [pending.id])
        #expect(state.pickerSummary.resolutionOptions(for: state.pickerFilters) == [.hd1080p, .hd720p])
        #expect(state.pickerSummary.codecOptions(for: state.pickerFilters) == [.h264])
        #expect(state.pickerFilters.quality == .hd720p && state.releaseSearchText == "French")
        #expect(state.allResultsSnapshot.count == 4 && state.allHashes == [pending.infoHash])

        state.setReleaseSearchText("")
        #expect(state.pickerSummary.readyQualities == [.uhd4k, .hd1080p, .hd720p])
        #expect(state.pickerSummary.readyCodecs == [.h264, .h265])
        #expect(state.results.map(\.id) == [pending.id])
    }

    @Test @MainActor
    func progressiveFormatChoicesIgnoreUnrelatedAndCombinedRowsBeyondPreviewBudget() {
        let state = TorrentSearchState()
        let unrelated = source(220, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/other.mp4")
        var lead = source(221, quality: .hd1080p, codec: .h265, url: "https://8.8.8.8/Show.S02E04.mp4")
        lead.title = "Example French"
        var combined = source(222, quality: .uhd4k, codec: .av1, url: "https://8.8.8.8/Show.S02E04E05.mp4")
        combined.title = "Example French"
        var late = source(223, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/Show.S02E04.720p.mp4")
        late.title = "Example French"
        #expect(state.isKnownCombinedFile(combined))
        #expect(!state.isKnownCombinedFile(lead))
        state.setPickerFilters(.init(instantOnly: true, hidesCombinedFiles: true))
        state.setReleaseSearchText("French")
        state.showReadySearchPreview([unrelated, lead, combined], limit: 1)
        #expect(state.results == [lead])
        #expect(state.pickerSummary.readyQualities == [.hd1080p])
        #expect(state.pickerSummary.readyCodecs == [.h265])

        let delivered = [unrelated, lead, combined, late]
        state.showReadySearchPreview(delivered, limit: 1)
        // The second useful format has no visible row in this preview.
        #expect(state.results == [lead])
        #expect(state.pickerSummary.readyQualities == [.hd1080p, .hd720p])
        #expect(state.pickerSummary.readyCodecs == [.h264, .h265])
        state.setPickerFilters(.init(instantOnly: true, quality: .hd720p, hidesCombinedFiles: true))
        #expect(state.results == [late])
        state.setSearchResults(delivered, initialBatchSize: 1)
        #expect(state.results == [late])
        #expect(state.pickerSummary.codecOptions(for: state.pickerFilters) == [.h264])
        #expect(state.pickerSummary.total == 4 && state.pickerSummary.instant == 4)

        state.setPickerFilters(.init(instantOnly: true))
        #expect(state.pickerSummary.readyQualities == [.uhd4k, .hd1080p, .hd720p])
        #expect(state.pickerSummary.readyCodecs == [.h264, .h265, .av1])
        state.invalidateForEpisodeChange()
        #expect(state.pickerSummary.readyQualities.isEmpty)
        #expect(state.pickerSummary.readyCodecs.isEmpty)
    }

    @Test @MainActor
    func readyFormatControlsRenderOnlyUsefulChoicesForTheRelease() throws {
        guard let folder = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_FORMAT_OUTPUT"] else { return }
        let state = TorrentSearchState()
        let unrelated = source(230, quality: .uhd4k, codec: .h265, url: "https://8.8.8.8/other.mp4")
        var french = source(231, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/french.mp4")
        french.title = "Example French"
        state.setSearchResults([unrelated, french], initialBatchSize: 1)
        state.beginPickerPresentation()
        for (query, scope) in [("", "unfiltered"), ("French", "french")] {
            state.setReleaseSearchText(query)
            for (name, size) in [("large", DynamicTypeSize.large), ("ax5", .accessibility5)] {
                let view = SourcePickerControls(summary: state.pickerSummary, matchingCount: state.matchingResultCount,
                    readiness: .ready(state.matchingInstantCount, checking: false), isFindingRelease: state.isFindingRelease,
                    filters: .constant(state.pickerFilters))
                    .frame(width: 520, alignment: .leading)
                    .padding(20)
                    .background(.black)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                #if canImport(UIKit)
                let png = try #require(ImageRenderer(content: view).uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: folder).appending(path: "formats-\(scope)-\(name).png"))
                #endif
            }
        }
    }

    @Test @MainActor
    func routeEmptyStateAndReadyFormatsFollowBuiltinExternalAndExpandedContexts() throws {
        let state = TorrentSearchState()
        let avi = source(97, quality: .uhd4k, codec: .unknown, url: "https://8.8.8.8/legacy.avi")
        let mp4 = source(98, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let external = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: true)
        let direct = ReadyPlaybackModePolicy(mode: .ksPlayerDirect, allowsExternalPlayback: false)
        state.beginPickerPresentation()
        state.setSearchResults([avi, mp4], initialBatchSize: 2)
        state.setPickerFilters(.init(instantOnly: true, quality: .uhd4k))
        state.setPickerPlaybackRoute(external, context: .title)
        #expect(state.results == [avi])
        state.setPickerPlaybackRoute(external, context: .recovery)
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)
        #expect(state.pickerReadiness(pendingCacheKeys: [], unconfirmedCount: 0) == .none)
        try exportPlayerRouteIfRequested(state, source: avi, route: external)
        state.setPickerPlaybackRoute(direct, context: .playerEpisode)
        #expect(state.results == [avi] && state.matchingBlockedReadyCount == 0)
        state.setPickerPlaybackRoute(direct, context: .expandedEpisode)
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)
        #expect(state.pickerSummary.readyQualities == [.hd1080p])
        state.setPickerFilters(.init(instantOnly: true, quality: .hd1080p))
        #expect(state.results == [mp4] && state.matchingBlockedReadyCount == 0)
    }

    @Test @MainActor
    func explicitEngineSettingReprojectsTheSameSourcesWithoutResolvingOrRefetching() async throws {
        let legacy = source(191, quality: .uhd4k, codec: .unknown, url: "https://8.8.8.8/legacy.wmv")
        let native = source(192, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let indexer = PickerIndexer([])
        let debrid = PickerDebrid(heldHashes: [])
        let model = try await makeModel(indexer: indexer, debrid: debrid)
        let settings = model.sourcePlaybackSettings
        let state = model.torrentSearch
        let filters = SourcePickerFilters(instantOnly: true, quality: .uhd4k)
        let route = SourcePickerRoutePreference()
        let preference = PlayerPlaybackModePreference()
        state.setSearchResults([native, legacy], initialBatchSize: 1)
        state.setPickerFilters(filters)
        let catalog = state.allResultsSnapshot
        let context = SourcePickerPlaybackContext.recovery

        func applySavedEngine() async {
            await route.refresh(context: context) { try await settings.getString(key: $0) }
            state.setPickerPlaybackRoute(route.route, context: context)
        }

        // KSPlayer Direct is the unsaved default; start from a saved AVPlayer choice.
        try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: PlayerPlaybackMode.apple.rawValue)
        await preference.reload(from: settings)
        await applySavedEngine()
        #expect(preference.mode == .apple)
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)
        #expect(state.playbackRestriction(for: legacy, route: route.route, context: context)?.showsSettings == true)
        #expect(state.playbackRestriction(for: legacy, route: route.route, context: .expandedEpisode)?.showsSettings == false)

        await preference.save(.ksPlayerDirect, in: settings)
        await applySavedEngine()
        #expect(state.pickerFilters == filters)
        #expect(state.results == [legacy] && state.matchingBlockedReadyCount == 0)
        #expect(state.playbackRestriction(for: legacy, route: route.route, context: context) == nil)
        #expect(state.playbackRestriction(for: legacy, route: route.route, context: .expandedEpisode) != nil)
        #expect(try await settings.getString(key: SettingsKeys.playerPlaybackMode) == "ksPlayerDirect")

        await preference.save(.apple, in: settings)
        await applySavedEngine()
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)
        #expect(state.allResultsSnapshot == catalog && state.pickerFilters == filters)
        #expect(await indexer.searches == 0)
        #expect(await debrid.startedBatches == 0)
        #expect(await debrid.resolutions == 0)
    }

    @Test @MainActor
    func resolvedRejectionDoesNotBlockOtherProvidersAuthoritiesOrTheDirectEngine() {
        var row = source(195, quality: .uhd4k, codec: .h264)
        row.isCached = true
        row.cachedOnService = DebridServiceType.realDebrid.rawValue
        let native = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let external = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: true)
        let direct = ReadyPlaybackModePolicy(mode: .ksPlayerDirect, allowsExternalPlayback: false)
        let file = Fixtures.stream(fileName: "resolved.avi")
        let state = TorrentSearchState()
        state.setSearchResults([row], initialBatchSize: 1)
        state.beginPickerPresentation()
        state.setPickerPlaybackRoute(native, context: .title)
        #expect(state.results == [row])
        var differentProvider = row
        differentProvider.cachedOnService = DebridServiceType.torBox.rawValue
        state.recordResolvedReadyRejection(for: differentProvider, resolved: file, mode: .apple)
        #expect(!state.hasObservedNativeRejection(for: differentProvider, route: native, context: .title))

        state.recordResolvedReadyRejection(for: row, resolved: file, mode: .apple)
        #expect(state.results.isEmpty)
        #expect(state.matchingBlockedReadyCount == 1 && state.pickerSummary.instant == 0)
        #expect(state.allResultsSnapshot == [row])
        #expect(state.playbackRestriction(for: row, route: native, context: .recovery)?.showsSettings == true)
        #expect(state.playbackRestriction(for: row, route: direct, context: .expandedEpisode)?.showsSettings == false)
        #expect(state.playbackRestriction(for: row, route: external, context: .title) == nil)
        #expect(state.playbackRestriction(for: differentProvider, route: native, context: .title) == nil)
        var server = row
        server.resolutionAuthority = .yawfStream
        #expect(state.playbackRestriction(for: server, route: native, context: .title) == nil)
        state.setPickerScope(readyOnly: false)
        #expect(state.results == [row] && state.matchingInstantCount == 0)

        state.setPickerPlaybackRoute(direct, context: .title)
        state.setPickerScope(readyOnly: true)
        #expect(state.results == [row] && state.matchingInstantCount == 1)
        state.setPickerPlaybackRoute(native, context: .title)
        #expect(state.results.isEmpty)
        state.invalidateForEpisodeChange()
        #expect(!state.hasObservedNativeRejection(for: row, route: native, context: .recovery))
    }

    @Test @MainActor
    func inPlayerReadyKeepsTheAlternateAndAllRetainsTheRejectedEdition() {
        var first = source(195, quality: .uhd4k, codec: .h264)
        var alternate = source(196, quality: .hd720p, codec: .h264)
        first.isCached = true
        first.cachedOnService = DebridServiceType.realDebrid.rawValue
        alternate.isCached = true
        alternate.cachedOnService = DebridServiceType.realDebrid.rawValue
        let apple = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false)
        let direct = ReadyPlaybackModePolicy(mode: .ksPlayerDirect, allowsExternalPlayback: false)
        let file = Fixtures.stream(fileName: "resolved.avi")
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.setSearchResults([first, alternate], initialBatchSize: 2)
        state.setPickerPlaybackRoute(apple, context: .playerEpisode)
        #expect(state.matchingInstantCount == 2)
        state.recordResolvedReadyRejection(for: first, resolved: file, mode: .apple)
        #expect(state.results == [alternate])
        #expect(state.matchingInstantCount == 1 && state.matchingBlockedReadyCount == 1)
        state.setPickerScope(readyOnly: false)
        #expect(Set(state.results.map(\.id)) == [first.id, alternate.id])
        #expect(state.playbackRestriction(for: first, route: apple, context: .playerEpisode)?.showsSettings == false)
        #expect(state.playbackRestriction(for: alternate, route: apple, context: .playerEpisode) == nil)
        state.setPickerScope(readyOnly: true)
        state.setPickerPlaybackRoute(direct, context: .expandedEpisode)
        #expect(state.results == [alternate])
        state.setPickerPlaybackRoute(direct, context: .playerEpisode)
        #expect(state.matchingInstantCount == 2)
        state.setPickerPlaybackRoute(apple, context: .playerEpisode)
        state.clearResolvedReadyRejections()
        #expect(state.matchingBlockedReadyCount == 0 && state.matchingInstantCount == 2)
    }

    @Test @MainActor
    func readyPreviewAndSettledPickerDoNotHideAPlayableSiblingWithTheSameHash() {
        let incompatible = source(195, quality: .uhd4k, codec: .h264, url: "https://8.8.8.8/episode.avi")
        var compatible = incompatible
        compatible.directStreamURL = "https://8.8.8.8/episode.mp4"
        compatible.quality = .hd1080p
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.showReadySearchPreview([incompatible, compatible], limit: 2)
        #expect(state.results == [incompatible, compatible])
        let route = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false, requiresAppleExpanded: true)
        state.setPickerPlaybackRoute(route, context: .expandedEpisode)
        #expect(state.results == [compatible])
        #expect(state.matchingBlockedReadyCount == 1)

        let settled = IndexerManager.deduplicateAndSort([incompatible, compatible])
        state.setSearchResults(settled, initialBatchSize: 2)
        #expect(state.results == [compatible])
        #expect(state.matchingInstantCount == 1 && state.matchingBlockedReadyCount == 1)
        state.setPickerScope(readyOnly: false)
        #expect(Set(state.results.map(\.id)) == [incompatible.id, compatible.id])
    }

    @Test @MainActor
    func aResolvedExpandedOnlyRefusalDoesNotHideTheSameReleaseInWindowedAVPlayer() throws {
        let row = Fixtures.torrent(hash: String(repeating: "f", count: 40), title: "Fixture.S01E02",
                                   cached: true)
        // A 180° release: windowed AVPlayer plays it, Expanded View can't.
        // (Frame-packed SBS now plays in VPStudio Player instead.)
        let resolved = Fixtures.stream(url: "https://8.8.8.8/opaque", fileName: "Fixture.S01E02.180.VR.mp4")
        try #require(PlayerEngineSelector().engineOrder(for: resolved, playbackMode: .apple).contains(.avPlayer))
        try #require(!PlayerEngineSelector().admitsAppleExpanded(resolved))
        let full = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple, onlyExpandedCandidates: true)
        let wide = try #require(full.alternateCandidateScope)
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        full.apply(to: state)
        state.showReadySearchPreview([row], limit: 1)
        #expect(state.results == [row])
        state.recordResolvedReadyRejection(for: row, resolved: resolved, mode: .apple, requiresAppleExpanded: true)
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)
        wide.apply(to: state)
        #expect(state.results == [row] && state.matchingBlockedReadyCount == 0)
        state.setSearchResults([row], initialBatchSize: 1)
        #expect(state.results == [row])
        full.apply(to: state)
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)

        state.recordResolvedReadyRejection(for: row, resolved: Fixtures.stream(fileName: "Fixture.avi"),
            mode: .apple, requiresAppleExpanded: true)
        wide.apply(to: state)
        #expect(state.results.isEmpty && state.matchingBlockedReadyCount == 1)
        #expect(state.allResultsSnapshot == [row])
    }

    @Test @MainActor
    func providerRejectionDoesNotHideTheSameHashAndLabelFromAnotherAuthority() {
        var local = source(195, quality: .hd1080p, codec: .h264)
        local.isCached = true
        local.cachedOnService = DebridServiceType.realDebrid.rawValue
        var server = local
        server.resolutionAuthority = .yawfStream
        server.yawfReadyService = .realDebrid
        let route = ReadyPlaybackModePolicy(mode: .apple, allowsExternalPlayback: false, requiresAppleExpanded: true)
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.setPickerPlaybackRoute(route, context: .expandedEpisode)
        state.showReadySearchPreview([local, server], limit: 2)
        #expect(state.results == [local, server])

        state.setSearchResults([local, server], initialBatchSize: 2)
        state.recordResolvedReadyRejection(for: local, resolved: Fixtures.stream(fileName: "resolved.avi"), mode: .apple)
        #expect(state.results == [server])
        #expect(state.matchingInstantCount == 1 && state.matchingBlockedReadyCount == 1)
    }

    @MainActor
    private func exportPlayerRouteIfRequested(_ state: TorrentSearchState, source: TorrentResult,
                                              route: ReadyPlaybackModePolicy) throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_QA_SOURCE_PICKER_OUTPUT"] else { return }
        let restriction = state.playbackRestriction(for: source, route: route, context: .recovery)
        for (style, size) in [("large", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 14) {
                SourcePickerNoMatches(filters: state.pickerFilters, readiness: .none,
                    blockedByPlayer: state.matchingBlockedReadyCount > 0, onShowAll: {}, onOpenPlaybackEngine: {})
                Divider()
                TorrentResultRow(torrent: source, isPlayerOpening: .constant(false),
                    playerOpeningError: .constant(nil), playbackRestriction: restriction, onPlay: { _ in },
                    onDownload: nil, onOpenPlaybackEngine: {})
            }
            .frame(width: 520, alignment: .leading)
            .padding(20)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size))
            #if canImport(UIKit)
            let image = try #require(renderer.uiImage?.pngData())
            try image.write(to: URL(fileURLWithPath: path).appending(path: "player-route-\(style).png"))
            #endif
        }
    }

    @Test @MainActor
    func readyRowsDoNotMoveOrDisappearWhenHigherRankedRowsBecomeReady() {
        let early = source(90, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let candidates = (1...4).map { source($0, quality: .hd1080p, codec: .h265) }
        let state = TorrentSearchState()
        state.showReadySearchPreview([early], limit: 2)
        state.setSearchResults(candidates + [early], initialBatchSize: 2)
        state.updateCacheStatus(Dictionary(uniqueKeysWithValues: candidates.map {
            ($0.infoHash, (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox))
        }))

        #expect(state.allResultsSnapshot.first?.id == candidates[0].id)
        #expect(state.results.map(\.id) == [early.id, candidates[0].id])
        #expect(state.remainingResultCount == 3)
        #expect(state.revealMoreResults(batchSize: 2))
        #expect(state.results.map(\.id) == [early.id] + candidates.prefix(3).map(\.id))
        #expect(state.revealMoreResults(batchSize: 2))
        #expect(state.results.map(\.id) == [early.id] + candidates.map(\.id))
        #expect(state.remainingResultCount == 0)
        #expect(!state.revealMoreResults(batchSize: 2))

        // An explicit filter change starts a fresh ranked page.
        state.setPickerFilters(SourcePickerFilters(instantOnly: true))
        #expect(state.results.map(\.id) == candidates.prefix(2).map(\.id))
    }

    @Test @MainActor
    func readinessForAnotherFormatDoesNotDelayTheFilteredEmptyState() {
        let state = TorrentSearchState()
        var ready = source(10, quality: .hd720p, codec: .h264)
        ready.cacheAvailability = .cached
        let checking = source(20, quality: .hd1080p, codec: .h265)
        state.setSearchResults([ready, checking], initialBatchSize: 2)
        let pending: Set<String> = [checking.infoHash]
        #expect(state.pickerReadiness(pendingCacheKeys: pending, unconfirmedCount: 0) == .ready(1, checking: true))
        state.setPickerFilters(SourcePickerFilters(instantOnly: true, codec: .av1))
        #expect(state.pickerReadiness(pendingCacheKeys: pending, unconfirmedCount: 0) == .none)
        state.setPickerFilters(SourcePickerFilters(instantOnly: true, codec: .h265))
        #expect(state.pickerReadiness(pendingCacheKeys: pending, unconfirmedCount: 0) == .checking)
        #expect(state.pickerReadiness(pendingCacheKeys: [], unconfirmedCount: 1) == .unconfirmed)
        #expect(state.pickerReadiness(pendingCacheKeys: [], unconfirmedCount: 0) == .none)
    }

    @Test @MainActor
    func retiringThePreviewDoesNotRetainAStaleOrExcludedSource() {
        let original = source(1, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/old.mp4")
        let replacement = source(1, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/new.mp4")
        let another = source(2, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/another.mp4")
        let state = TorrentSearchState()
        state.showReadySearchPreview([original], limit: 1)
        state.setSearchResults([another, replacement], initialBatchSize: 1)
        #expect(state.results == [another])
        #expect(state.revealMoreResults(batchSize: 1))
        #expect(state.results == [another, replacement])

        state.invalidateForEpisodeChange()
        state.showReadySearchPreview([original], limit: 1)
        state.setSearchResults([another], initialBatchSize: 1)
        #expect(state.results == [another])
    }

    @Test @MainActor
    func quickFiltersSearchBeyondTheVisiblePageWithoutChangingAutomaticSelection() {
        let state = TorrentSearchState()
        let playable = source(90, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let lateMatches = (30..<46).map { source($0, quality: .hd1080p, codec: .av1) }
        state.setSearchResults(
            [playable] + (0..<25).map { source($0, quality: .hd1080p, codec: .h265) } + lateMatches,
            initialBatchSize: 10)
        #expect(state.pickerSummary.total == 42)
        #expect(state.pickerSummary.instant == 1)
        #expect(state.pickerSummary.qualities == [.hd1080p, .hd720p])
        #expect(state.pickerSummary.codecs == [.h264, .h265, .av1])
        let hashes = state.allHashes

        state.setPickerFilters(SourcePickerFilters(quality: .hd1080p, codec: .av1))
        #expect(state.results.map(\.id) == Array(lateMatches.prefix(10)).map(\.id))
        #expect(state.matchingResultCount == 16)
        #expect(state.matchingInstantCount == 0)
        #expect(state.remainingResultCount == 6)
        #expect(state.revealMoreResults(batchSize: 10))
        #expect(state.results.map(\.id) == lateMatches.map(\.id))
        #expect(state.allHashes == hashes)
        #expect(DetailPlaybackSelectionPolicy.bestCachedResult(from: state.allResultsSnapshot)?.id == playable.id)

        state.setPickerFilters(SourcePickerFilters(instantOnly: true, quality: .hd1080p, codec: .av1))
        #expect(state.results.isEmpty)
        #expect(state.pickerSummary.instant == 1)
        let cached = lateMatches[14]
        state.updateCacheStatus([cached.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)])
        #expect(state.pickerSummary.instant == 2)
        #expect(state.pickerSummary.readyQualities == [.hd1080p, .hd720p])
        #expect(state.pickerSummary.readyCodecs == [.h264, .av1])
        #expect(state.matchingInstantCount == 1)
        #expect(state.results.map(\.id) == [cached.id])
        #expect(state.pickerFilters.instantOnly)
        #expect(state.pickerFilters.codec == .av1)
        state.setPickerFilters(SourcePickerFilters())
        #expect(state.results.count == 10)
        #expect(state.matchingResultCount == 42)
    }

    @Test @MainActor
    func readyOnlyExcludesUnconfirmedDownloadAndRejectedURLsAndCannotWidenSavedLimits() {
        let direct = source(1, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/trailer.mp4")
        var excludedCached = source(2, quality: .uhd4k, codec: .h265)
        excludedCached.cacheAvailability = .cached
        let rejected = source(3, quality: .hd720p, codec: .h264, url: "http://127.0.0.1/local.mp4")
        var requiresTransfer = source(4, quality: .hd720p, codec: .h265)
        requiresTransfer.cacheAvailability = .notCached
        let unconfirmed = source(5, quality: .hd720p, codec: .av1)
        let state = TorrentSearchState()
        state.setSearchResults([rejected, excludedCached, requiresTransfer, unconfirmed, direct], initialBatchSize: 10)
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        state.setSourceFilterOptions(limits)
        state.setPickerFilters(SourcePickerFilters(instantOnly: true))
        #expect(state.results.map(\.id) == [direct.id])
        #expect(state.pickerSummary.instant == 1)
        #expect(state.pickerSummary.total == 4)
        #expect(state.filteredResultCount == 1)
        state.setPickerFilters(SourcePickerFilters())
        #expect(Set(state.results.map(\.id)) == Set([direct.id, rejected.id, requiresTransfer.id, unconfirmed.id]))
        #expect(state.pickerSummary.qualities == [.hd720p])
    }

    @Test(arguments: [false, true]) @MainActor
    func returningToTheSameVersionListKeepsTheViewButNotTheOldCatalog(discoverFirst: Bool) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets,
                           settingsManager: SettingsManager(database: db, secretStore: secrets))
        let preview = MediaPreview(id: "tt8091012", type: .movie, title: "Fixture Movie")
        app.selectedTab = .search
        app.openSearchDetail(preview, initialAction: .none)
        let rows = (1...35).map { index in
            Fixtures.torrent(hash: String(format: "%040x", index),
                title: "Harbor.Extended.Version.\(index)", quality: index > 27 ? .hd720p : .hd1080p)
        }
        let debrid = PickerDebrid(heldHashes: [])
        await debrid.releaseAll()
        let indexer = PickerIndexer(rows)
        func open(_ provider: PickerIndexer) async throws -> DetailViewModel {
            let route = try #require(app.searchDetailSelection)
            let model = DetailViewModel(appState: app, indexerManager: provider, debridManager: debrid,
                                        downloadManager: StubDownloadManager())
            model.mediaItem = MediaItem(id: route.id, type: route.type, title: route.title)
            let identity = try #require(model.primaryPlaybackIdentity)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search), entryID: nil)
            model.torrentSearch.beginPickerPresentation()
            if discoverFirst { await model.prepareEpisodeSourceSelection() }
            await model.bindVersionList(.init(identity: identity, returnsToEpisodeGuide: false), origin: origin)
            if !discoverFirst {
                #expect(model.torrentSearch.results.isEmpty && !model.torrentSearch.didSearch)
                await model.prepareEpisodeSourceSelection()
            }
            return model
        }
        let first = try await open(indexer)
        first.torrentSearch.setPickerFilters(.init(instantOnly: false, quality: .hd1080p))
        first.torrentSearch.setReleaseSearchText("Extended")
        first.loadMoreTorrentResults()
        try #require(first.torrentSearch.results.count == 20)
        let anchor = first.torrentSearch.results[15].id
        first.torrentSearch.toggleVersionDetails(for: anchor)
        first.torrentSearch.rememberVersionRow(anchor)
        first.torrentSearch.beginPickerPresentation()
        await first.prepareEpisodeSourceSelection()
        try #require(first.torrentSearch.results.count == 20)
        #expect(await indexer.searches == 1)
        first.cancelInFlightWork()
        app.selectedTab = .downloads
        app.selectedTab = .search
        first.torrentSearch.setReleaseSearchText("Stale callback")

        let replacement = source(94, quality: .hd1080p, codec: .h264)
        let refreshed = PickerIndexer(Array(rows.dropFirst()) + [replacement])
        let second = try await open(refreshed)
        let picker = second.torrentSearch
        #expect(picker.pickerFilters == .init(instantOnly: false, quality: .hd1080p))
        #expect(picker.releaseSearchText == "Extended")
        #expect(picker.results.count == 20 && picker.matchingResultCount == 26)
        #expect(picker.versionScrollTarget(in: picker.detailPickerRows) == anchor)
        #expect(picker.showsVersionDetails(for: anchor))
        #expect(!picker.allResultsSnapshot.contains { $0.id == rows[0].id })
        #expect(picker.allResultsSnapshot.contains { $0.id == replacement.id })
        #expect(await refreshed.searches == 1)
        picker.finishVersionScroll()
        #expect(picker.versionScrollTarget(in: picker.detailPickerRows) == nil)
        await second.searchTorrents()
        #expect(picker.results.count == 10 && picker.releaseSearchText == "Extended")
        #expect(!picker.showsVersionDetails(for: anchor))
        #expect(await refreshed.searches == 2)
        #expect(await debrid.resolutions == 0)
        #expect(app.activePlayerSession == nil)
    }

    @Test(arguments: ["reopen", "episode", "guest", "privacyCycle", "server", "pastedURL", "detached"]) @MainActor
    func aVersionViewCannotFollowAnotherVisitOrViewer(_ change: String) async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let secrets = TestSecretStore()
        let app = AppState(database: db, secretStore: secrets,
                           settingsManager: SettingsManager(database: db, secretStore: secrets))
        app.selectedTab = .search
        let preview = MediaPreview(id: "tt8091012", type: .series, title: "Fixture Series")
        app.openSearchDetail(preview, initialAction: .browseEpisodes)
        func open(_ number: Int) async throws -> DetailViewModel {
            let model = DetailViewModel(appState: app, indexerManager: PickerIndexer([]),
                debridManager: StubDebridManager(), downloadManager: StubDownloadManager())
            model.mediaItem = MediaItem(id: preview.id, type: preview.type, title: preview.title)
            model.selectedSeason = 2
            model.selectedEpisode = Episode(id: "ep-\(number)", mediaId: preview.id, seasonNumber: 2, episodeNumber: number)
            let identity = try #require(model.primaryPlaybackIdentity)
            let origin = DetailBrowserOrigin(context: app.relatedTitleNavigation.context(for: .search),
                                            entryID: change == "detached" ? UUID() : nil)
            await model.bindVersionList(.init(identity: identity, returnsToEpisodeGuide: true), origin: origin)
            return model
        }
        let original = try await open(4)
        original.torrentSearch.setPickerFilters(.init(instantOnly: false, codec: .h265))
        original.torrentSearch.setReleaseSearchText("extended")
        switch change {
        case "reopen": app.openSearchDetail(preview, initialAction: .browseEpisodes)
        case "guest", "privacyCycle":
            try await app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: true)
            if change == "privacyCycle" { try await app.settingsManager.setBool(key: SettingsKeys.guestModeEnabled, value: false) }
        case "server": try await app.settingsManager.setBool(key: SettingsKeys.yawfStreamEnabled, value: true)
        case "pastedURL": original.torrentSearch.setReleaseSearchText("https://example.invalid/m.mkv?q=fixture")
        default: break
        }
        let returned = try await open(change == "episode" ? 5 : 4)
        #expect(returned.torrentSearch.pickerFilters == SourcePickerFilters(instantOnly: true))
        #expect(returned.torrentSearch.releaseSearchText.isEmpty && !returned.torrentSearch.didSearch)
    }

    @Test @MainActor
    func aVersionAnchorRequiresTheCurrentDeliveryAndYieldsToTheViewer() throws {
        let rows = (1...32).map { index in
            Fixtures.torrent(hash: String(format: "%040x", index), title: "Extended \(index)", quality: .uhd4k, cached: true)
        }
        let target = rows[12].id
        let saved = DetailVersionPosition(filters: .init(instantOnly: true), name: "Extended", depth: 20, anchor: target.hashValue)
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.restoreVersionPosition(saved)
        state.showReadySearchPreview(Array(rows.prefix(5)), limit: 10)
        #expect(state.versionScrollTarget(in: state.detailPickerRows) == nil)
        state.showReadySearchPreview(rows, limit: 10)
        #expect(state.results.count == 20 && state.versionScrollTarget(in: state.detailPickerRows) == target)
        state.setSearchResults(rows.filter { $0.id != target }, initialBatchSize: 10)
        #expect(state.results.count == 20 && state.versionScrollTarget(in: state.detailPickerRows) == nil)
        state.takeVersionScrollControl()
        #expect(state.versionScrollTarget(in: rows) == nil)
        state.restoreVersionPosition(saved)
        var limits = SourceFilterOptions.default
        limits.dataSaverEnabled = true
        state.setSourceFilterOptions(limits)
        #expect(state.detailPickerRows.isEmpty && state.versionScrollTarget(in: state.detailPickerRows) == nil)
        state.setReleaseSearchText("")
        #expect(state.versionScrollRequest == nil)
        state.setSourceFilterOptions(.default)
        #expect(state.results.count == 10)
        state.invalidateForEpisodeChange()
        #expect(state.results.isEmpty && state.releaseSearchText.isEmpty)
    }

    @Test(arguments: ["before", "after", "preview", "interrupted", "withdrawn", "loadMore"]) @MainActor
    func aReturningVersionCanMoveBeyondTheOldPage(_ delivery: String) throws {
        let rows = (1...48).map { Fixtures.torrent(hash: String(format: "%040x", $0),
            title: "Edition \($0)", cached: true) }
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let target = rows[15].id
        let saved = DetailVersionPosition(filters: .init(instantOnly: true), name: "Edition",
            depth: 20, anchor: target.hashValue)
        var reordered = Array(rows.suffix(12)) + rows.prefix(36)
        if delivery == "withdrawn" { reordered.removeAll { $0.id == target } }
        if delivery == "after" { state.setSearchResults(reordered, initialBatchSize: 10) }
        state.restoreVersionPosition(saved)
        let preview = ["preview", "interrupted", "loadMore"].contains(delivery)
        if preview {
            state.showReadySearchPreview(reordered, limit: 10)
            #expect(state.results == Array(reordered.prefix(20)))
            #expect(state.versionScrollTarget(in: state.detailPickerRows) == nil)
            if delivery == "interrupted" { state.takeVersionScrollControl() }
            if delivery == "loadMore" {
                #expect(state.revealMoreResults(batchSize: 10))
                #expect(state.versionScrollRequest == nil)
            }
        }
        if delivery != "after" { state.setSearchResults(reordered, initialBatchSize: 10) }
        let shouldReturn = ["before", "after", "preview"].contains(delivery)
        let depth = shouldReturn || delivery == "loadMore" ? 30 : 20
        #expect(state.results == Array(reordered.prefix(depth)))
        #expect(state.versionScrollTarget(in: state.detailPickerRows) == (shouldReturn ? target : nil))
        #expect(state.allResultsSnapshot == reordered)
    }

    @Test @MainActor
    func returningToAnEditionAccountsForTheAlreadyVisibleReadyRows() {
        let rows = (1...40).map { Fixtures.torrent(hash: String(format: "%040x", $0),
            title: "Edition \($0)", cached: true) }
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let target = rows[18].id
        state.restoreVersionPosition(.init(filters: .init(instantOnly: true), name: "",
            depth: 20, anchor: target.hashValue))
        state.showReadySearchPreview(Array(rows.suffix(4)), limit: 10)
        state.setSearchResults(rows, initialBatchSize: 10)
        #expect(state.results == Array(rows.suffix(4)) + rows.prefix(26))
        #expect(state.versionScrollTarget(in: state.detailPickerRows) == target)
        state.finishVersionScroll()
        #expect(state.revealMoreResults(batchSize: 10))
        #expect(state.results == Array(rows.suffix(4)) + rows.prefix(36))
    }

    @Test(arguments: ["follow", "scroll", "details", "more", "removed"]) @MainActor
    func aLateWithdrawalOnlyReanchorsAnUntouchedComparison(_ change: String) throws {
        let items = (1...40).map { Fixtures.torrent(hash: String(format: "%040x", $0),
            title: "Edition \($0)", cached: true) }
        let picker = TorrentSearchState()
        picker.beginPickerPresentation()
        let target = items[20].id
        picker.restoreVersionPosition(.init(filters: .init(instantOnly: true), name: "",
            depth: 30, anchor: target.hashValue))
        picker.setSearchResults(items, initialBatchSize: 10)
        func pending() -> TorrentResult.ID? { picker.versionScrollTarget(in: picker.detailPickerRows) }
        try #require(pending() == target)
        picker.finishVersionScroll()
        #expect(pending() == nil)

        // Losing a later row must not cause another jump.
        picker.withdrawReadyClaim(try #require(PlaybackSourceReadyClaim(items[25])))
        #expect(pending() == nil)
        switch change {
        case "scroll": picker.takeVersionScrollControl()
        case "details": picker.toggleVersionDetails(for: items[19].id)
        case "more": #expect(picker.revealMoreResults(batchSize: 10))
        case "removed": picker.withdrawReadyClaim(try #require(PlaybackSourceReadyClaim(items[20])))
        default: break
        }
        picker.withdrawReadyClaim(try #require(PlaybackSourceReadyClaim(items[19])))
        #expect(pending() == (change == "follow" ? target : nil))
        if change == "follow" {
            picker.finishVersionScroll()
            #expect(pending() == nil)
            picker.takeVersionScrollControl()
            picker.withdrawReadyClaim(try #require(PlaybackSourceReadyClaim(items[0])))
            #expect(pending() == nil)
        }
    }

    @Test @MainActor
    func comparedVersionsUseFreshRowsAndStayWithinOneVisit() throws {
        let items = (1...4).map { Fixtures.torrent(hash: String(format: "%040x", $0),
            title: "Edition \($0)", cached: true) }
        let picker = TorrentSearchState()
        picker.beginPickerPresentation()
        picker.setSearchResults(items, initialBatchSize: 2)
        var saved: DetailVersionPosition?
        picker.onVersionEdit = { saved = $0 }
        picker.toggleVersionDetails(for: items[3].id)
        #expect(saved == nil)
        picker.toggleVersionDetails(for: items[0].id)
        picker.toggleVersionDetails(for: items[1].id)
        let view = try #require(saved)
        #expect(view.anchor == items[1].id.hashValue)
        #expect(view.openDetails.count == 2)
        let returned = TorrentSearchState()
        returned.beginPickerPresentation()
        returned.restoreVersionPosition(view)
        var updated = items[1]
        updated.seeders += 25
        returned.setSearchResults([items[2], updated, items[3]], initialBatchSize: 2)
        #expect(returned.detailPickerRows.filter { returned.showsVersionDetails(for: $0.id) } == [updated])
        returned.toggleVersionDetails(for: updated.id)
        #expect(!returned.showsVersionDetails(for: updated.id))
        #expect(returned.versionScrollRequest == nil)
        returned.toggleVersionDetails(for: items[2].id)
        returned.setReleaseSearchText("Edition 3")
        #expect(!returned.showsVersionDetails(for: items[2].id))
        returned.toggleVersionDetails(for: items[2].id)
        returned.invalidateForEpisodeChange()
        #expect(!returned.showsVersionDetails(for: items[2].id))
    }

    @Test @MainActor
    func freshEpisodeClearsFiltersButSameEpisodeRefreshRetainsThem() {
        let state = TorrentSearchState()
        let row = source(0, quality: .hd1080p, codec: .h264)
        state.setSearchResults([row], initialBatchSize: 10)
        state.markCompletedSearch(episodeId: "first", contextKey: "first")
        state.setPickerFilters(SourcePickerFilters(instantOnly: true, codec: .h265))
        state.setSearchResults([row], initialBatchSize: 10)
        #expect(state.pickerFilters.codec == .h265)
        #expect(state.results.isEmpty)
        state.invalidateForEpisodeChange()
        #expect(state.pickerFilters == SourcePickerFilters())
        #expect(state.pickerSummary.total == 0)
        #expect(state.lastSearchEpisodeId == "first")
        state.setSearchResults([row], initialBatchSize: 10)
        #expect(state.results.map(\.id) == [row.id])
    }

    @Test @MainActor
    func playableSourceReturnsBeforeTheRemainingCacheChecksAndUpdatesThePickerLater() async throws {
        let firstBatch = (0..<20).map { source($0, quality: .hd1080p, codec: .h264) }
        let slower = source(30, quality: .hd720p, codec: .h265)
        let indexer = PickerIndexer(firstBatch + [slower])
        let cached = firstBatch[12]
        let debrid = PickerDebrid(heldHashes: [cached.infoHash, slower.infoHash])
        let model = try await makeModel(indexer: indexer, debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await debrid.releaseAll() } }
        await model.prepareEpisodeSourceSelection()
        #expect(model.isCheckingSourceAvailability)
        model.torrentSearch.setPickerFilters(SourcePickerFilters(instantOnly: true))
        #expect(model.torrentSearch.results.isEmpty)
        #expect(await waitUntil { await debrid.startedBatches == 1 })
        #expect(model.sourcePickerAvailability.readiness == .checking)
        try exportCountsIfRequested(model, name: "checking")

        model.torrentSearch.setReleaseSearchText("a different release")
        #expect(model.sourcePickerAvailability.readiness == .none)
        #expect(model.torrentSearch.results.isEmpty)
        let start = ContinuousClock.now
        let play = Task { await model.findInstantTorrent(timeout: .seconds(6)) }
        // Release the first check while Play is waiting, and leave the other batch held.
        try await Task.sleep(for: .milliseconds(120))
        await debrid.releaseNext()
        let chosen = await play.value
        #expect(chosen?.id == cached.id)
        #expect(start.duration(to: .now) < .seconds(3))
        #expect(await debrid.startedBatches == 2)
        #expect(model.isCheckingSourceAvailability)
        #expect(model.torrentSearch.results.isEmpty)
        model.torrentSearch.setReleaseSearchText("")
        #expect(model.torrentSearch.results.map(\.id) == [cached.id])
        #expect(model.sourcePickerAvailability.readiness == .ready(1, checking: true))
        try exportCountsIfRequested(model, name: "ready-and-checking")
        model.torrentSearch.setPickerFilters(SourcePickerFilters(instantOnly: true, codec: .h264))
        #expect(model.sourcePickerAvailability.readiness == .ready(1, checking: false))
        #expect(model.sourcePickerAvailability.unconfirmedCount == 19)
        model.torrentSearch.setPickerFilters(SourcePickerFilters(instantOnly: true))
        #expect(await indexer.searches == 1)
        #expect(await debrid.resolutions == 0)

        await debrid.releaseAll()
        #expect(await waitUntil { model.torrentSearch.pickerSummary.instant == 2 })
        #expect(model.torrentSearch.results.map(\.id) == [cached.id, slower.id])
        #expect(!model.isCheckingSourceAvailability)
        #expect(model.sourcePickerAvailability.readiness == .ready(2, checking: false))
    }

    @MainActor
    private func exportCountsIfRequested(_ model: DetailViewModel, name: String) throws {
        guard let root = ProcessInfo.processInfo.environment["VPSTUDIO_QA_SOURCE_PICKER_OUTPUT"] else { return }
        let state = model.torrentSearch
        let readiness = model.sourcePickerAvailability.readiness
        for (style, size) in [("large", DynamicTypeSize.large), ("ax5", .accessibility5)] {
            let renderer = ImageRenderer(content: VStack(alignment: .leading, spacing: 12) {
                SourcePickerCounts(total: state.pickerSummary.total, matchingCount: state.matchingResultCount,
                    isFiltered: state.pickerFilters.isActive, readiness: readiness)
                if state.results.isEmpty {
                    SourcePickerNoMatches(filters: state.pickerFilters, readiness: readiness)
                }
            }
            .frame(width: 520, alignment: .leading)
            .padding(20)
            .background(.black)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size))
            #if canImport(UIKit)
            let image = try #require(renderer.uiImage?.pngData())
            try image.write(to: URL(fileURLWithPath: root).appending(path: "\(name)-\(style).png"))
            #endif
        }
    }

    @Test @MainActor
    func episodeChangeRejectsACacheHitFromThePreviousEpisode() async throws {
        let cached = source(8, quality: .hd1080p, codec: .h264)
        let indexer = PickerIndexer([cached])
        let debrid = PickerDebrid(heldHashes: [cached.infoHash])
        let model = try await makeModel(indexer: indexer, debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await debrid.releaseAll() } }
        model.mediaItem = MediaItem(id: "tt8091012", type: .series, title: "Fixture Series")
        model.selectEpisode(Episode(id: "first", mediaId: "tt8091012", seasonNumber: 1, episodeNumber: 1))
        await model.prepareEpisodeSourceSelection()
        model.torrentSearch.setPickerFilters(SourcePickerFilters(instantOnly: true))
        #expect(await waitUntil { await debrid.startedBatches == 1 })
        let play = Task { await model.bestCachedTorrent(timeout: .seconds(6)) }
        try await Task.sleep(for: .milliseconds(120))
        model.selectEpisode(Episode(id: "next", mediaId: "tt8091012", seasonNumber: 1, episodeNumber: 2))
        #expect(await play.value == nil)
        await debrid.releaseAll()
        #expect(await waitUntil { await debrid.finishedBatches == 1 })
        #expect(model.torrentSearch.pickerSummary.instant == 0)
        #expect(model.torrentSearch.results.isEmpty)
        #expect(model.torrentSearch.pickerFilters == SourcePickerFilters())
    }

    @Test(arguments: [false, true]) @MainActor
    func recheckKeepsTheSearchAndFiltersAndCannotFollowToAnotherEpisode(changesEpisode: Bool) async throws {
        let missing = source(85, quality: .hd1080p, codec: .h264)
        let otherFormat = source(86, quality: .uhd4k, codec: .h265)
        let transfer = source(87, quality: .hd1080p, codec: .h264)
        let direct = source(88, quality: .hd720p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        let indexer = PickerIndexer([missing, otherFormat, transfer, direct])
        let debrid = RecheckDebrid(uncertain: missing.infoHash, explicitMiss: transfer.infoHash)
        let model = try await makeModel(indexer: indexer, debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await debrid.release() } }
        model.mediaItem = MediaItem(id: "tt8091012", type: .series, title: "Fixture Series")
        model.selectEpisode(Episode(id: "first", mediaId: "tt8091012", seasonNumber: 1, episodeNumber: 1))
        await model.prepareEpisodeSourceSelection()
        try #require(await waitUntil { !model.isCheckingSourceAvailability && model.unconfirmedSourceAvailabilityCount == 2 })
        #expect(model.torrentSearch.pickerSummary.instant == 1)
        #expect(model.torrentSearch.allResultsSnapshot.first { $0.id == transfer.id }?.cacheAvailability == .notCached)
        let filter = SourcePickerFilters(instantOnly: true, quality: .hd1080p, codec: .h264)
        model.torrentSearch.setPickerFilters(filter)
        #expect(model.unconfirmedSourceAvailabilityCount == 1)
        #expect(model.torrentSearch.results.isEmpty)
        #expect(model.sourcePickerAvailability.readiness == .unconfirmed)

        if !changesEpisode {
            // A same-title detour into Settings must not require a full search.
            model.cancelInFlightWork()
            #expect(model.unconfirmedSourceAvailabilityCount == 1)
        }
        model.retrySourceAvailability()
        model.retrySourceAvailability()
        try #require(await waitUntil { await debrid.batches.count == 2 })
        #expect(model.isCheckingSourceAvailability)
        #expect(model.sourcePickerAvailability.readiness == .checking)
        let batches = await debrid.batches
        #expect(Set(batches[0]) == [missing.infoHash, otherFormat.infoHash, transfer.infoHash])
        #expect(batches[1] == [missing.infoHash])
        if changesEpisode {
            model.selectEpisode(Episode(id: "next", mediaId: "tt8091012", seasonNumber: 1, episodeNumber: 2))
        }
        await debrid.release()
        try #require(await waitUntil { await debrid.deliveredRetry && !model.isCheckingSourceAvailability })
        #expect(await indexer.searches == 1)
        #expect(await debrid.resolutions == 0)
        #expect(model.unconfirmedSourceAvailabilityCount == 0)
        if changesEpisode {
            #expect(model.torrentSearch.results.isEmpty)
            #expect(model.torrentSearch.pickerFilters == SourcePickerFilters())
        } else {
            #expect(model.torrentSearch.results.map(\.id) == [missing.id])
            #expect(model.torrentSearch.pickerFilters == filter)
            #expect(model.torrentSearch.pickerSummary.instant == 2)
            #expect(model.torrentSearch.pickerSummary.total == 4)
        }
    }

    @MainActor
    private func cacheRecovery(for model: DetailViewModel) -> SourceCacheRecoveryPresentation? {
        SourceCacheRecoveryPresentation(unconfirmedCount: model.unconfirmedSourceAvailabilityCount,
            isSearching: model.isLoading(.torrentSearch), hasSearchFailure: model.sourceSearchFailure != nil,
            isChecking: model.isCheckingSourceAvailability)
    }

    @Test @MainActor
    func retryAvailabilityKeepsAnAlreadyReadyMatchingSourceSelectable() async throws {
        var uncertain = source(85, quality: .hd1080p, codec: .h264)
        uncertain.title = "Fixture.Dual.Audio.1080p.Copy.Two.mp4"
        var ready = source(88, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        ready.title = "Fixture.Dual.Audio.1080p.Copy.One.mp4"
        let otherFormat = source(86, quality: .uhd4k, codec: .h265)
        let transfer = source(87, quality: .hd1080p, codec: .h264)
        let indexer = PickerIndexer([uncertain, otherFormat, transfer, ready])
        let debrid = RecheckDebrid(uncertain: uncertain.infoHash, explicitMiss: transfer.infoHash)
        let model = try await makeModel(indexer: indexer, debrid: debrid)
        defer { model.cancelInFlightWork(); Task { await debrid.release() } }
        let search = model.torrentSearch
        search.beginPickerPresentation()
        await model.prepareEpisodeSourceSelection()
        try #require(await waitUntil { !model.isCheckingSourceAvailability && model.unconfirmedSourceAvailabilityCount == 2 })
        let filter = SourcePickerFilters(instantOnly: true, quality: .hd1080p, codec: .h264)
        search.setPickerFilters(filter)
        search.setReleaseSearchText("Dual Audio")
        #expect(search.results.map(\.id) == [ready.id])
        let available = try #require(cacheRecovery(for: model))
        #expect(available.unconfirmedCount == 1 && !available.isChecking)

        model.retrySourceAvailability()
        model.retrySourceAvailability()
        try #require(await waitUntil { await debrid.batches.count == 2 })
        #expect(cacheRecovery(for: model)?.isChecking == true)
        #expect(search.results.map(\.id) == [ready.id])
        #expect(await debrid.batches[1] == [uncertain.infoHash])

        await debrid.release()
        try #require(await waitUntil { await debrid.deliveredRetry && !model.isCheckingSourceAvailability })
        #expect(await indexer.searches == 1)
        #expect(await debrid.resolutions == 0)
        #expect(search.pickerFilters == filter && search.releaseSearchText == "Dual Audio")
        #expect(search.results.map(\.id) == [ready.id, uncertain.id])
        #expect(cacheRecovery(for: model) == nil)
    }

    #if canImport(UIKit)
    @Test @MainActor
    func retryFooterFitsWithTheSameReadyRowWhileTheCheckIsPending() throws {
        let ready = source(88, quality: .hd1080p, codec: .h264, url: "https://8.8.8.8/native.mp4")
        for (name, size, width) in [("standard", DynamicTypeSize.large, CGFloat(640)),
                                    ("largest", .accessibility5, 420)] {
            var heights: [CGFloat] = []
            for checking in [false, true] {
                let presentation = try #require(SourceCacheRecoveryPresentation(unconfirmedCount: 1,
                    isSearching: false, hasSearchFailure: false, isChecking: checking))
                let view = VStack(spacing: VPSpace.normal) {
                    TorrentResultRow(torrent: ready, isPlayerOpening: .constant(false),
                        playerOpeningError: .constant(nil), onPlay: { _ in }, onDownload: nil,
                        readySwitchAction: true)
                    SourceCacheCheckNotice(presentation: presentation, showsDebridSettings: false, onRetry: {})
                }
                .frame(width: width)
                .padding(12)
                .background(VPColor.abyss)
                .environment(\.dynamicTypeSize, size)
                .environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 24)
                heights.append(image.size.height)
                if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CACHE_RECOVERY_RENDERS"] {
                    let png = try #require(image.pngData())
                    try png.write(to: URL(fileURLWithPath: output).appending(path: "\(name)-\(checking ? "checking" : "retry").png"))
                }
            }
            #expect(heights.first == heights.last)
        }
    }
    #endif

    @MainActor
    private func waitUntil(_ condition: () async -> Bool) async -> Bool {
        for _ in 0..<100 {
            if await condition() { return true }
            try? await Task.sleep(for: .milliseconds(10))
        }
        return false
    }

    @MainActor
    private func makeModel(indexer: PickerIndexer, debrid: any DetailDebridManaging) async throws -> DetailViewModel {
        let database = try DatabaseManager(inMemoryNamed: "picker-\(UUID().uuidString)")
        try await database.migrate()
        let secretStore = TestSecretStore()
        let app = AppState(database: database, secretStore: secretStore,
                           settingsManager: SettingsManager(database: database, secretStore: secretStore))
        let model = DetailViewModel(appState: app, indexerManager: indexer, debridManager: debrid,
                                    downloadManager: StubDownloadManager())
        model.mediaItem = MediaItem(id: "tt8091012", type: .movie, title: "Fixture Movie")
        return model
    }

    private func source(_ number: Int, quality: VideoQuality, codec: VideoCodec,
                        url: String? = nil) -> TorrentResult {
        var row = Fixtures.torrent(hash: String(format: "%040x", number + 1),
                                   title: "Source \(number)", quality: quality)
        row.codec = codec
        row.directStreamURL = url
        return row
    }
}

private actor RecheckDebrid: DetailDebridManaging {
    let uncertain: String
    let explicitMiss: String
    private(set) var batches: [[String]] = []
    private(set) var resolutions = 0
    private(set) var deliveredRetry = false
    private var gate: CheckedContinuation<Void, Never>?
    private var isReleased = false

    init(uncertain: String, explicitMiss: String) {
        self.uncertain = uncertain
        self.explicitMiss = explicitMiss
    }

    func checkCacheAcrossServices(hashes: [String]) async throws -> PlaybackSourceCacheResults {
        batches.append(hashes)
        if batches.count == 1 {
            return [uncertain: (.unknown, .realDebrid), explicitMiss: (.notCached, .torBox)]
        }
        if !isReleased { await withCheckedContinuation { gate = $0 } }
        deliveredRetry = true
        return [uncertain: (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox)]
    }

    func release() {
        isReleased = true
        gate?.resume()
        gate = nil
    }

    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolutions += 1
        throw URLError(.unsupportedURL)
    }
}

private actor PickerIndexer: DetailIndexerManaging {
    let results: [TorrentResult]
    private(set) var searches = 0

    init(_ results: [TorrentResult]) { self.results = results }
    func initialize() async throws {}
    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        searches += 1
        return results
    }
    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        searches += 1
        return results
    }
}

private actor PickerDebrid: DetailDebridManaging {
    let heldHashes: Set<String>
    private var gate: CheckedContinuation<Void, Never>?
    private var permanentlyReleased = false
    private(set) var startedBatches = 0
    private(set) var finishedBatches = 0
    private(set) var resolutions = 0

    init(heldHashes: Set<String>) { self.heldHashes = heldHashes }

    func checkCacheAcrossServices(hashes: [String]) async throws -> [String: (CacheStatus, DebridServiceType)] {
        startedBatches += 1
        if !permanentlyReleased {
            await withCheckedContinuation { gate = $0 }
        }
        finishedBatches += 1
        return Dictionary(uniqueKeysWithValues: hashes.filter(heldHashes.contains).map {
            ($0, (.cached(fileId: nil, fileName: nil, fileSize: nil), .torBox))
        })
    }

    func releaseNext() {
        gate?.resume()
        gate = nil
    }

    func releaseAll() {
        permanentlyReleased = true
        releaseNext()
    }

    func resolveStream(hash: String, preferredService: DebridServiceType?, magnetURI: String?,
                       seasonNumber: Int?, episodeNumber: Int?) async throws -> StreamInfo {
        resolutions += 1
        throw URLError(.unsupportedURL)
    }
}
