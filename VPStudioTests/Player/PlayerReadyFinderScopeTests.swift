import Foundation
import Testing
@testable import VPStudio

#if os(visionOS)
import SwiftUI
import UIKit

@MainActor
@Suite("Ready Finder scope switch")
struct PlayerReadyFinderScopeTests {
    @Test func candidateFinderOffersAnInPlaceWayBackToReadyVersions() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let url = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerSourceChoiceList.swift")
        let source = try String(contentsOf: url, encoding: .utf8)
        let start = try #require(source.range(of: "private struct PlayerReadySourceFinderPage:"))
        let end = try #require(source.range(of: "struct PlayerReadySourceFinderHeading", range: start.upperBound..<source.endIndex))
        let finder = source[start.lowerBound..<end.lowerBound]
        #expect(finder.contains("PlayerReadySourceFinderScopeAction("))
        #expect(!finder.contains("Go back to find other ready sources without the Expanded filter."))
        let action = try #require(finder.range(of: "private func changeCandidateScope("))
        let next = try #require(finder.range(of: "private func searchAgainButton(", range: action.upperBound..<finder.endIndex))
        let handler = finder[action.lowerBound..<next.lowerBound]
        #expect(handler.contains("access.ownsPage(), current == presented, check.id == nil"))
        #expect(handler.contains("cancelSelection()"))
        #expect(handler.contains("alternate.apply(to: model.torrentSearch)"))
        #expect(!handler.contains("searchRevision") && !handler.contains("searchTorrents("))
    }

    @Test(arguments: [false, true])
    func wideningScopeUsesTheSameReadyResultsAndRetainsReleaseAndEpisodeFilters(preview: Bool) throws {
        let store = TorrentSearchState()
        store.beginPickerPresentation()
        let onlyExpanded = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple,
                                                        onlyExpandedCandidates: true)
        #expect(onlyExpanded.apply(to: store))
        let filters = PlayerSourceChoicePolicy.VersionFilter(name: "Preferred Cut", resolution: .hd1080p,
                                                             hidesCombinedFiles: true)
        PlayerReadySourceSearchRefinements(filters).apply(to: store)
        let refinements = store.pickerFilters
        let matchingStereo = ready(1, name: "Preferred Cut", filename: "Episode.S02E03.SBS.mp4")
        let otherCut = ready(2, name: "Other Cut", filename: "Other.S02E03.mp4")
        let lowRes = ready(3, name: "Preferred Cut", filename: "Episode.S02E03.SD.mp4", quality: .sd480p)
        let combined = ready(4, name: "Preferred Cut", filename: "Episode.S02E03-E04.mp4")
        let all = [matchingStereo, otherCut, lowRes, combined]
        if preview {
            store.showReadySearchPreview(all, limit: 8)
        } else {
            store.setSearchResults(all, initialBatchSize: 8)
        }
        #expect(store.results.isEmpty)
        #expect(store.matchingBlockedReadyCount == 1)
        let before = store.allResultsSnapshot.map(\.id)

        let includesWindow = try #require(onlyExpanded.alternateCandidateScope)
        #expect(includesWindow.mode == .apple && includesWindow.context == onlyExpanded.context)
        #expect(includesWindow.apply(to: store) && includesWindow.owns(store) && !onlyExpanded.owns(store))
        #expect(store.results.map(\.id) == [matchingStereo.id])
        #expect(store.pickerFilters == refinements && store.releaseSearchText == "Preferred Cut")
        #expect(store.allResultsSnapshot.map(\.id) == before)
        #expect(includesWindow.alternateCandidateScope == onlyExpanded)
        #expect(onlyExpanded.apply(to: store) && store.results.isEmpty)
    }

    @Test func directChoiceCanLoosenTheFilterButNoActionCanRetireRealExpansionOrInventAMode() async throws {
        let blocked = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .ksPlayerDirect,
                                                   onlyExpandedCandidates: true)
        let store = TorrentSearchState()
        #expect(blocked.apply(to: store) && !blocked.owns(store))
        let direct = try #require(blocked.alternateCandidateScope)
        #expect(direct.context == blocked.context && !direct.requiresAppleExpanded)
        #expect(direct.apply(to: store) && direct.owns(store))
        #expect(try await direct.confirm(readSavedMode: { .ksPlayerDirect }, ownsChoice: { true }) == .ksPlayerDirect)
        await #expect(throws: PlayerReadySourceFinderRoute.Failure.engineChanged) {
            try await direct.confirm(readSavedMode: { .apple }, ownsChoice: { true })
        }
        #expect(direct.alternateCandidateScope == nil)
        let unknown = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: nil, onlyExpandedCandidates: true)
        #expect(unknown.alternateCandidateScope == nil)
        let expanded = PlayerReadySourceFinderRoute(isExpanded: true, windowedMode: .ksPlayerDirect)
        #expect(expanded.alternateCandidateScope == nil && expanded.mode == .apple)
    }

    @Test(arguments: [false, true])
    func bothScopeActionsRenderAtStandardAndLargestText(largest: Bool) throws {
        var activations = 0
        let width: CGFloat = largest ? 340 : 470
        for expandedCandidates in [false, true] {
            let view = VStack(alignment: .leading, spacing: VPSpace.normal) {
                PlayerReadySourceFinderHeading(preview: MediaPreview(id: "test-series", type: .series,
                    title: "Example Series", seasonNumber: 2, episodeNumber: 3),
                    isExpanded: false, onlyExpandedCandidates: !expandedCandidates)
                PlayerReadySourceFinderScopeAction(expandedCandidates: expandedCandidates) { activations += 1 }
            }
            .padding(24)
            .frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
            let renderer = ImageRenderer(content: view)
            renderer.scale = 2
            let image = try #require(renderer.uiImage)
            #expect(image.size.width == width && image.size.height > 130)
            if let output = ProcessInfo.processInfo.environment["VPSTUDIO_READY_FINDER_SCOPE_RENDER"] {
                let file = "\(largest ? "largest" : "standard")-offer-\(expandedCandidates ? "expanded" : "windowed").png"
                try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(file))
            }
        }
        #expect(activations == 0)
    }

    private func ready(_ id: Int, name: String, filename: String, quality: VideoQuality = .hd1080p) -> TorrentResult {
        var value = Fixtures.torrent(hash: String(format: "%040x", id), title: name, quality: quality)
        value.directStreamURL = "https://8.8.8.8/\(filename)"
        return value
    }
}
#endif
