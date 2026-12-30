import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Refining ready sources before indexing finishes")
struct ReadySourcePreviewRefinementTests {
    @Test func anotherDeliveredMatchEnablesPagingWithoutMovingOrPublishingTheWholeCatalog() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let early = (1...2).map { row($0, name: "Early \($0)") }
        var duplicate = early[0]
        duplicate.indexerName = "Another indexer"
        let pending = row(7, name: "Still checking", ready: false)
        let more = (3...6).map { row($0, name: "Ready \($0)") }
        state.showReadySearchPreview(early + [duplicate, pending], limit: 2)
        #expect(!state.canLoadMoreResults)
        state.showReadySearchPreview(early + [duplicate, pending] + more, limit: 2)
        #expect(state.results == early)
        #expect(state.allResultsSnapshot == early)
        #expect(state.canLoadMoreResults)
        #expect(state.revealMoreResults(batchSize: 2))
        let shown = early + Array(more.prefix(2))
        #expect(state.results == shown)
        #expect(state.currentReadySelection(matching: more[1]) == more[1])

        let lateHit = row(8, name: "New cache hit")
        state.showReadySearchPreview([lateHit] + early + more, limit: 2)
        #expect(state.results == shown)
        #expect(state.revealMoreResults(batchSize: 2))
        #expect(state.results.map(\.id) == (shown + [lateHit, more[2]]).map(\.id))
        #expect(state.revealMoreResults(batchSize: 2))
        #expect(state.results.count == 7 && Set(state.results.map(\.id)).count == 7)
        #expect(!state.canLoadMoreResults && !state.revealMoreResults(batchSize: 2))
        #expect(!state.didSearch)
    }

    @Test func expandedReadyPagesSkipBlockedAliasesAndRespectTheCurrentRefinements() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.setPickerPlaybackRoute(nil, context: .expandedEpisode)
        let blocked = row(1, name: "Dual Audio AVI", extension: "avi")
        let other = row(2, name: "Standard version")
        let matches = (3...5).map { row($0, name: "Dual Audio \($0)") }
        var alias = matches[0]
        alias.indexerName = "Second indexer"
        let wrongFormat = row(6, name: "Dual Audio small", quality: .hd720p)
        let first = [other, blocked, matches[0], alias, wrongFormat]
        state.setPickerFilters(.init(instantOnly: true, quality: .hd1080p))
        state.setReleaseSearchText("dual audio")
        state.showReadySearchPreview(first, limit: 1)
        #expect(state.results == [matches[0]])
        #expect(!state.canLoadMoreResults)
        state.showReadySearchPreview(first + Array(matches.suffix(2)), limit: 1)
        #expect(state.revealMoreResults(batchSize: 1))
        #expect(state.results == Array(matches.prefix(2)))
        #expect(state.canLoadMoreResults)
        state.setReleaseSearchText("standard")
        #expect(state.results == [other])
        #expect(!state.canLoadMoreResults && !state.revealMoreResults(batchSize: 1))
        state.setReleaseSearchText("dual audio")
        #expect(state.results == [matches[0]] && state.canLoadMoreResults)
        state.setPickerFilters(.init(instantOnly: true, quality: .hd720p))
        #expect(state.results == [wrongFormat] && !state.canLoadMoreResults)
        state.setPickerFilters(.init(instantOnly: true))
        #expect(state.canLoadMoreResults)
        state.invalidateForEpisodeChange()
        #expect(!state.canLoadMoreResults && state.results.isEmpty)
    }

    @Test func settlementKeepsPageDepthButNeverRetainsAWithdrawnLink() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let rows = (1...6).map { row($0, name: "Ready \($0)") }
        state.showReadySearchPreview(rows, limit: 2)
        #expect(state.revealMoreResults(batchSize: 2))
        state.setSearchResults([rows[5], rows[4], rows[3], rows[1], rows[0]], initialBatchSize: 2)
        #expect(state.results == [rows[0], rows[1], rows[3], rows[5]])
        #expect(state.currentReadySelection(matching: rows[2]) == nil)
        #expect(state.remainingResultCount == 1)
        #expect(state.revealMoreResults(batchSize: 2))
        #expect(state.results.last == rows[4] && !state.canLoadMoreResults)
        state.setSearchResults(rows, initialBatchSize: 2)
        #expect(state.results == Array(rows.prefix(2)))
    }

    @Test func releaseSearchFindsDeliveredLinksBelowTheInitialPreviewWithoutAnotherBatch() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let initial = (1...10).map { row($0, name: "Standard release \($0)") }
        let matching = row(11, name: "Dual.Audio release")
        let unconfirmed = row(12, name: "Dual.Audio unconfirmed", ready: false)
        let completed = initial + [matching, unconfirmed]
        state.showReadySearchPreview(completed, limit: 10)
        #expect(state.results.map(\.id) == initial.map(\.id))
        #expect(!state.didSearch)

        state.setReleaseSearchText("dual audio")
        #expect(state.results.map(\.id) == [matching.id])
        #expect(state.matchingInstantCount == 1)
        #expect(state.pickerSummary.total <= 20)
        #expect(!state.didSearch)
        state.setReleaseSearchText("")
        #expect(state.results.map(\.id) == initial.map(\.id))
        state.setSearchResults(completed, initialBatchSize: 10)
        state.markCompletedSearch(episodeId: "s2e4", contextKey: "bleach-s2e4")
        state.setReleaseSearchText("dual audio")
        #expect(state.results.map(\.id) == [matching.id])
    }

    @Test func menusOfferOnlyDeliveredPlayableFormatsEvenWhenThePreviewIsFull() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.setPickerPlaybackRoute(.init(mode: .apple, allowsExternalPlayback: false,
            requiresAppleExpanded: true), context: .playerEpisode)
        let initial = (1...10).map { row($0, name: "Standard release \($0)") }
        let compatible = row(11, name: "Compact not yet listed", quality: .hd720p, codec: .h265)
        let blocked = row(12, name: "Blocked format", quality: .uhd4k, codec: .h264, extension: "avi")
        let unconfirmed = row(13, name: "Pending format", quality: .sd480p, ready: false)
        state.showReadySearchPreview(initial, limit: 10)
        #expect(!state.pickerSummary.readyQualities.contains(.hd720p))
        state.showReadySearchPreview(initial + [compatible, blocked, unconfirmed], limit: 10)
        #expect(state.results.map(\.id) == initial.map(\.id))
        #expect(state.allResultsSnapshot.count == 10)
        #expect(state.pickerSummary.readyQualities == [.hd1080p, .hd720p])
        #expect(state.pickerSummary.codecOptions(for: .init(instantOnly: true, quality: .hd720p)) == [.h265])
        #expect(!state.pickerSummary.readyQualities.contains(.uhd4k))
        #expect(!state.pickerSummary.readyQualities.contains(.sd480p))
        state.setPickerFilters(.init(instantOnly: true, quality: .hd720p, codec: .h265))
        #expect(state.results.map(\.id) == [compatible.id])
    }

    @Test func aNewCacheHitDoesNotMoveTheRowAlreadyOfferedButCanBeRefined() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let original = row(1, name: "Visible")
        let late = row(2, name: "Previously unchecked", ready: false)
        state.showReadySearchPreview([late, original], limit: 1)
        #expect(state.results.map(\.id) == [original.id])
        var hit = late
        hit.isCached = true
        hit.cachedOnService = DebridServiceType.torBox.rawValue
        state.showReadySearchPreview([hit, original], limit: 1)
        #expect(state.results.map(\.id) == [original.id])
        state.setReleaseSearchText("Previously unchecked")
        #expect(state.results.map(\.id) == [hit.id])
        state.setReleaseSearchText("")
        #expect(state.results.map(\.id) == [original.id])
    }

    @Test(arguments: [false, true])
    func readyAliasMatchesRefinementWithoutCreatingADuplicate(cached: Bool) {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        var original = row(1, name: "Original display name", ready: !cached)
        if cached {
            original.isCached = true
            original.cachedOnService = DebridServiceType.torBox.rawValue
        }
        var matching = original
        matching.title = "Dual.Audio alternate name"
        matching.indexerName = "Second indexer"
        var repeated = matching
        repeated.indexerName = "Third indexer"
        state.showReadySearchPreview([original], limit: 1)
        state.showReadySearchPreview([original, matching, repeated], limit: 1)
        #expect(state.results.map(\.id) == [original.id])

        state.setReleaseSearchText("dual audio")
        #expect(state.results.map(\.id) == [matching.id])
        #expect(state.matchingInstantCount == 1)
        #expect(state.allResultsSnapshot.map(PlaybackSourceIdentity.init) == [PlaybackSourceIdentity(original)])
        #expect(!state.didSearch)
        if cached {
            #expect(state.results.first?.cachedOnService == DebridServiceType.torBox.rawValue)
        } else {
            #expect(state.results.first?.directStreamURL == original.directStreamURL)
        }

        state.setReleaseSearchText("")
        #expect(state.results.map(\.id) == [original.id])
    }

    @Test func aLateCacheHitCannotDisplaceTheRefinedRowAlreadyOffered() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let general = row(1, name: "Generic release")
        let visible = row(2, name: "Dual Audio listed")
        let late = row(3, name: "Dual Audio late hit")
        state.showReadySearchPreview([general, visible], limit: 1)
        state.setReleaseSearchText("dual audio")
        #expect(state.results.map(\.id) == [visible.id])
        // The cache can confirm a source that was earlier in delivery
        // order, after the viewer has already aimed at another choice.
        state.showReadySearchPreview([late, general, visible], limit: 1)
        #expect(state.results.map(\.id) == [visible.id])
        state.setReleaseSearchText("dual audio late")
        #expect(state.results.map(\.id) == [late.id])
    }

    @Test func finderKeepsVerifiedAlternateNamesAfterIndexerDeduplication() {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let canonical = row(1, name: "Standard release")
        var alternate = canonical
        alternate.title = "Dual.Audio alternate release"
        alternate.indexerName = "Second indexer"
        let otherDelivery = row(2, name: "Commentary release")
        state.showReadySearchPreview([canonical, alternate, otherDelivery], limit: 1)
        state.setReleaseSearchText("dual audio")
        #expect(state.results == [alternate])
        let settled = IndexerManager.deduplicateAndSort([canonical, alternate])
        #expect(settled == [canonical])
        state.setSearchResults(settled, initialBatchSize: 1)
        #expect(state.results == [canonical])
        #expect(state.matchingInstantCount == 1)
        state.setReleaseSearchText("commentary")
        #expect(state.results.isEmpty)
        state.invalidateForEpisodeChange()
        state.setSearchResults([canonical], initialBatchSize: 1)
        state.setReleaseSearchText("dual audio")
        #expect(state.results.isEmpty)
    }

    @Test func withdrawnAndRetiredPreviewRowsCannotComeBackThroughRefinement() throws {
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        let original = row(1, name: "Visible")
        var cached = row(2, name: "Specific cache hit", ready: false)
        cached.isCached = true
        cached.cachedOnService = DebridServiceType.torBox.rawValue
        state.showReadySearchPreview([original, cached], limit: 1)
        state.withdrawReadyClaim(try #require(PlaybackSourceReadyClaim(cached)))
        state.setReleaseSearchText("Specific cache hit")
        #expect(state.results.isEmpty)
        state.discardReadySearchPreview()
        state.setReleaseSearchText("")
        #expect(state.results.isEmpty)

        state.showReadySearchPreview([original, cached], limit: 1)
        state.invalidateForEpisodeChange()
        state.setReleaseSearchText("Specific cache hit")
        #expect(state.results.isEmpty)
        #expect(state.pickerSummary.readyQualities.isEmpty)
    }

    private func row(_ id: Int, name: String, quality: VideoQuality = .hd1080p, codec: VideoCodec = .h264,
                     extension suffix: String = "mp4", ready: Bool = true) -> TorrentResult {
        TorrentResult(infoHash: String(format: "%040x", id), title: name, sizeBytes: 1_000_000,
            seeders: 8, leechers: 0, quality: quality, codec: codec, audio: .aac,
            source: .webDL, hdr: .sdr, indexerName: "Fixture",
            directStreamURL: ready ? "https://8.8.8.8/ready-\(id).\(suffix)" : nil)
    }
}
