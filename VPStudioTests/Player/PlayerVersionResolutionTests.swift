#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("In-player resolution shortcuts")
struct PlayerVersionResolutionTests {
    @Test func aLowerResolutionBeyondThePreviewIsReachableWithoutAnotherSearch() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple)
        route.apply(to: search)
        let high = (1...50).map { direct($0, .uhd4k) }
        let lower = direct(51, .hd1080p)
        let download = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Not cached", quality: .hd720p)
        search.showReadySearchPreview(high + [lower, download], limit: 12)
        let picker = PlayerVersionResolutionPicker(ready: search)
        #expect(search.results.count == 12 && search.results.allSatisfy { $0.quality == .uhd4k })
        #expect(picker.choices == [.uhd4k, .hd1080p])
        picker.onChange(.hd1080p)
        #expect(search.results.map(\.id) == [lower.id])
        #expect(search.pickerFilters == .init(instantOnly: true, quality: .hd1080p))
        #expect(route.owns(search))

        search.setSearchResults(high + [lower, download], initialBatchSize: 12)
        let settled = PlayerVersionResolutionPicker(ready: search)
        #expect(settled.selection == .hd1080p && settled.choices == picker.choices)
        #expect(search.results.map(\.id) == [lower.id])
        settled.onChange(nil)
        #expect(search.pickerFilters == .init(instantOnly: true))
        #expect(search.matchingResultCount == 51 && route.owns(search))
    }

    @Test func shortcutsStayInsideTheEngineNameCodecAndEpisodeFileFilters() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .apple, onlyExpandedCandidates: true)
        route.apply(to: search)
        let filter = SourcePickerFilters(instantOnly: true, codec: .h264, hidesCombinedFiles: true)
        search.setPickerFilters(filter)
        search.setReleaseSearchText("Festival")
        let lower = direct(2, .hd1080p)
        var combined = direct(3, .hd720p)
        combined.directStreamURL = "https://8.8.8.8/Show.S02E03-E04.mp4"
        var blocked = direct(4, .sd480p, codec: .h264)
        blocked.directStreamURL = "https://8.8.8.8/Show.S02E03.avi"
        let rows = [direct(1, .uhd4k), lower, combined, blocked,
                    direct(5, .sd, codec: .h265), direct(6, .hd720p, name: "Standard")]
        search.setSearchResults(rows, initialBatchSize: 1)
        let picker = PlayerVersionResolutionPicker(ready: search)
        #expect(picker.choices == [.uhd4k, .hd1080p])
        picker.onChange(.hd1080p)
        #expect(search.results.map(\.id) == [lower.id])
        PlayerVersionResolutionPicker(ready: search).onChange(nil)
        #expect(search.pickerFilters == filter && search.releaseSearchText == "Festival")
        #expect(route.owns(search))
    }

    @Test func staleActionsCannotApplyAMissingFormatAndAStaleSelectionCanBeRemoved() {
        let search = TorrentSearchState()
        search.beginPickerPresentation()
        let route = PlayerReadySourceFinderRoute(isExpanded: false, windowedMode: .ksPlayerDirect)
        route.apply(to: search)
        let high = direct(1, .uhd4k, codec: .h265)
        let lower = direct(2, .hd1080p)
        search.setSearchResults([high, lower], initialBatchSize: 1)
        let stale = PlayerVersionResolutionPicker(ready: search)
        search.setPickerFilters(.init(instantOnly: true, codec: .h265))
        stale.onChange(.hd1080p)
        #expect(search.pickerFilters == .init(instantOnly: true, codec: .h265))
        search.setPickerFilters(.init(instantOnly: true, quality: .hd1080p))
        search.setSearchResults([high], initialBatchSize: 1)
        let updated = PlayerVersionResolutionPicker(ready: search)
        #expect(updated.choices == [.uhd4k, .hd1080p] && updated.selection == .hd1080p)
        #expect(search.results.isEmpty)
        updated.onChange(nil)
        #expect(search.results.map(\.id) == [high.id] && route.owns(search))
    }

    @Test func queueOnlyOffersSelectableAlternativesAndKeepsOtherFilters() {
        let rows = [
            queued(1, .uhd4k), queued(2, .hd1080p), queued(3, .hd1080p),
            queued(4, .hd720p, .refusedCopy(.apple)), queued(5, .sd480p, .requiresKSPlayer),
            queued(6, .sd, name: "Festival S02E03-E04"), queued(7, .hd720p, name: "Other"),
            queued(8, .sd480p, .ksPlayer)
        ]
        let inventory = PlayerSourceChoicePolicy.VersionInventory(rows)
        var filter = PlayerSourceChoicePolicy.VersionFilter(name: "Festival", resolution: .uhd4k,
            onlyExpandedCandidates: true, hidesCombinedFiles: true)
        #expect(inventory.selectableResolutions(for: filter) == [.uhd4k, .hd1080p])
        filter.resolution = .hd1080p
        #expect(inventory.matching(filter).map(\.id) == [rows[1].id, rows[2].id])
        #expect(inventory.selectableResolutions(for: filter) == [.uhd4k, .hd1080p])
        #expect(filter.withoutResolution == .init(name: "Festival", onlyExpandedCandidates: true, hidesCombinedFiles: true))
        filter.onlyExpandedCandidates = false
        #expect(inventory.selectableResolutions(for: filter) == [.uhd4k, .hd1080p, .sd480p])
    }

    @Test func aSingleFormatNeedsNoRowAndMissingMetadataIsNotAResolution() {
        for options: [VideoQuality] in [[], [.unknown], [.uhd4k]] {
            let picker = PlayerVersionResolutionPicker(options: options, selection: nil) { _ in Issue.record("Unexpected selection") }
            #expect(picker.choices.isEmpty)
        }
        let mixed = PlayerVersionResolutionPicker(options: [.hd720p, .unknown], selection: nil) { _ in }
        #expect(mixed.choices == [.hd720p])
        let unknown = PlayerVersionResolutionPicker(options: [], selection: .unknown) { _ in }
        #expect(unknown.choices == [.unknown])
    }

    @Test func compactControlsAndQueueRenderWithoutSelectingAVersion() throws {
        var actions = 0
        let inventory = PlayerSourceChoicePolicy.VersionInventory([queued(1, .uhd4k), queued(2, .hd1080p), queued(3, .hd720p)])
        let queue = PlayerSourceVersionBrowser(inventory: inventory, mode: .apple, isExpanded: false,
            errorMessage: nil, isChecking: false, onSelect: { _ in actions += 1 }, onFindMore: nil,
            onRetry: { actions += 1 }, filter: .init(resolution: .hd1080p))
        let all = PlayerVersionResolutionPicker(options: VideoQuality.allCases, selection: .hd1080p) { _ in actions += 1 }
        for size: DynamicTypeSize in [.large, .accessibility5] {
            try render(all, "resolutions", width: size.isAccessibilitySize ? 320 : 620, size: size)
            try render(queue, "queue", width: size.isAccessibilitySize ? 400 : 620, size: size)
        }
        #expect(actions == 0)
    }

    private func direct(_ id: Int, _ quality: VideoQuality, codec: VideoCodec = .h264, name: String = "Festival") -> TorrentResult {
        var row = Fixtures.torrent(hash: String(format: "%040x", id), title: "\(name) \(id)", quality: quality, codec: codec)
        row.directStreamURL = "https://8.8.8.8/release-\(id).mp4"
        return row
    }

    private func queued(_ id: Int, _ quality: VideoQuality, _ route: PlayerSourceChoicePolicy.Route = .avPlayer,
                        name: String = "Festival") -> PlayerSourceChoicePolicy.Row {
        .init(stream: Fixtures.stream(url: "https://8.8.8.8/\(id)", quality: quality, fileName: "\(name) \(id).mp4"), route: route)
    }

    private func render(_ view: some View, _ name: String, width: CGFloat, size: DynamicTypeSize) throws {
        let content = view.padding(16).frame(width: width).background(Color(red: 0.08, green: 0.12, blue: 0.19))
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size)
        let image = try #require(ImageRenderer(content: content).uiImage)
        #expect(image.size.width == width && image.size.height >= VPSpace.minTapTarget)
        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_PLAYBACK_SETTINGS_OUTPUT"] {
            let file = name + (size.isAccessibilitySize ? "-ax.png" : ".png")
            try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appendingPathComponent(file))
        }
    }
}
#endif
