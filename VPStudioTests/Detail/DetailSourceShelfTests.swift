import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Sources ready stream spotlight")
struct DetailSourceShelfTests {
    @Test @MainActor
    func singleRemainingVersionUsesOnlySettledMatchesAndLeavesCursorIntact() {
        let rows = (1...5).map { ready($0) }
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.showReadySearchPreview(rows, limit: 4)
        #expect(state.detailPickerRows == state.results)
        #expect(state.detailPickerRows.count == 4)
        state.setSearchResults(Array(rows.reversed()), initialBatchSize: 4)
        #expect(state.detailPickerRows == state.results + [rows[4]])
        #expect(state.results.count == 4 && state.remainingResultCount == 1)
        state.setPickerFilters(.init(instantOnly: true, quality: .uhd4k))
        #expect(state.detailPickerRows.isEmpty)

        let paged = TorrentSearchState()
        paged.setSearchResults(rows, initialBatchSize: 3)
        #expect(paged.detailPickerRows == paged.results && paged.detailPickerRows.count == 3)
        #expect(paged.revealMoreResults(batchSize: 1))
        #expect(paged.detailPickerRows.count == 5 && paged.results.count == 4)
    }

    @Test func leadUsesTheFirstVisibleReadyRowExactlyOnce() {
        let first = ready(1), second = ready(2)
        let rows = [first, second]
        let lead = DetailSourceShelfPlan(rows: rows, allowsLead: true, isRestricted: { _ in false })
        #expect(lead.lead?.id == first.id)
        #expect(lead.otherRows.map(\.id) == [second.id])
        let all = DetailSourceShelfPlan(rows: rows, allowsLead: false, isRestricted: { _ in false })
        #expect(all.lead == nil && Array(all.otherRows) == rows)
    }

    @Test @MainActor
    func renderIdenticalQualityCutsAndRecoveryWithoutPlaying() throws {
        #if canImport(UIKit)
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_ACTION_CONTEXT"] else { return }
        let root = URL(fileURLWithPath: path, isDirectory: true)
        for (edition, id) in [("Theatrical", 101), ("Extended", 102)] {
            let torrent = Fixtures.torrent(hash: String(format: "%040x", id),
                title: "Harbor Lights S2 E3 — \(edition) Cut", quality: .hd1080p,
                cached: true, indexerName: "Fixture", sizeBytes: 2_147_483_648)
            for (name, width, size) in [("wide", 720.0, DynamicTypeSize.large), ("ax5", 390, .accessibility5)] {
                for (state, error, switching) in [
                    ("play", Optional<String>.none, false),
                    ("retry", "This ready link didn’t open.", false),
                    ("switch", nil, true)
                ] {
                    let view = TorrentResultRow(torrent: torrent, isPlayerOpening: .constant(false),
                        playerOpeningError: .constant(error),
                        onPlay: { _ in Issue.record("Rendering must not play") },
                        onDownload: switching ? nil : { Issue.record("Rendering must not download") },
                        style: .leadingReady, readySwitchAction: switching)
                        .frame(width: width)
                        .padding(16)
                        .background(VPColor.abyss)
                        .environment(\.colorScheme, .dark)
                        .environment(\.dynamicTypeSize, size)
                    let renderer = ImageRenderer(content: view)
                    renderer.scale = 2
                    let image = try #require(renderer.uiImage)
                    #expect(image.size.width == width + 32 && image.size.height > 0)
                    let bytes = try #require(image.pngData())
                    try bytes.write(to: root.appending(path: "\(edition)-\(state)-\(name).png"))
                }
            }
        }
        #endif
    }

    @Test func unconfirmedTransfersAndPlayerRestrictionsNeverBecomeTheLead() {
        let second = ready(2)
        var uncertain = ready(3)
        uncertain.cacheAvailability = .unknown
        var transfer = uncertain
        transfer.cacheAvailability = .notCached
        for first in [uncertain, transfer] {
            let plan = DetailSourceShelfPlan(rows: [first, second], allowsLead: true, isRestricted: { _ in false })
            #expect(plan.lead == nil && Array(plan.otherRows) == [first, second])
        }
        let blocked = ready(1)
        let plan = DetailSourceShelfPlan(rows: [blocked, second], allowsLead: true, isRestricted: { $0.id == blocked.id })
        #expect(plan.lead == nil && Array(plan.otherRows) == [blocked, second])
    }

    @Test @MainActor
    func aLaterConfirmationKeepsTheActionInPlaceUntilTheViewerChangesScope() {
        let early = ready(4, quality: .hd720p)
        var later = ready(5, quality: .uhd4k)
        later.cacheAvailability = .unknown
        let state = TorrentSearchState()
        state.beginPickerPresentation()
        state.showReadySearchPreview([early], limit: 2)
        func presentation() -> DetailSourceShelfPlan {
            DetailSourceShelfPlan(rows: state.results, allowsLead: state.pickerFilters.instantOnly, isRestricted: { _ in false })
        }
        #expect(presentation().lead?.id == early.id && presentation().otherRows.isEmpty)
        state.setSearchResults([later, early], initialBatchSize: 2)
        state.updateCacheStatus([later.infoHash: (.cached(fileId: nil, fileName: nil, fileSize: nil), .realDebrid)])
        #expect(presentation().lead?.id == early.id && presentation().otherRows.map(\.id) == [later.id])
        state.setPickerFilters(.init(instantOnly: true, quality: .uhd4k))
        #expect(presentation().lead?.id == later.id && presentation().otherRows.isEmpty)
        state.setPickerScope(readyOnly: false)
        #expect(presentation().lead == nil && presentation().otherRows.map(\.id) == [later.id])
    }

    @Test @MainActor
    func renderReadyOpeningAndFallbackAtReadingSizesWithoutPlaying() throws {
        #if canImport(UIKit)
        let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SOURCE_SHELF_OUTPUT"].map(URL.init(fileURLWithPath:))
        let ready = ready(6, quality: .uhd4k)
        var transfer = ready
        transfer.cacheAvailability = .notCached
        for (name, width, size) in [("wide", 720.0, DynamicTypeSize.large), ("ax5", 390, .accessibility5)] {
            for (state, torrent, opening, error, style) in [
                ("standard", ready, false, Optional<String>.none, TorrentResultRow.Style.standard),
                ("ready", ready, false, nil, .leadingReady),
                ("opening", ready, true, nil, .leadingReady),
                ("failed", ready, false, "This ready link didn’t open.", .leadingReady),
                ("transfer", transfer, false, nil, .leadingReady)
            ] {
                let content = TorrentResultRow(torrent: torrent, isPlayerOpening: .constant(opening),
                    playerOpeningError: .constant(error), onPlay: { _ in Issue.record("Rendering must not play") },
                    onDownload: { Issue.record("Rendering must not download") }, style: style)
                    .frame(width: width)
                    .padding(16)
                    .background(VPColor.abyss)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size)
                let renderer = ImageRenderer(content: content)
                let image = try #require(renderer.uiImage)
                #expect(image.size.width == width + 32 && image.size.height > 0)
                if let root {
                    let bytes = try #require(image.pngData())
                    try bytes.write(to: root.appending(path: "\(state)-\(name).png"))
                }
            }
        }
        #endif
    }

    private func ready(_ id: Int, quality: VideoQuality = .hd1080p) -> TorrentResult {
        Fixtures.torrent(hash: String(format: "%040x", id),
            title: "Harbor Lights S02E03 Extended Edition 2160p WEB-DL HEVC Atmos HDR Multi Audio • Release\(id)",
            quality: quality, codec: .h265, hdr: .dolbyVision, cached: true, indexerName: "Fixture",
            sizeBytes: 4_402_341_478)
    }
}
