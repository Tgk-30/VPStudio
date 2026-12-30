import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Small faults of alignment and cut rows in the frames of candidate 91.
@MainActor
@Suite("Aligned rows", .serialized)
struct AlignedRowsTests {
    /// "Zoom" and "Controls On Picture" act where they are and had no chevron, so their values
    /// ended 20 pt further out than the rest of the column.
    @Test func aToolsRowsValueStandsInTheSamePlaceWithAndWithoutAChevron() throws {
        func picture(opensPage: Bool) throws -> CGImage {
            let row = PlayerToolsMenuRow(icon: "crop", title: "Zoom", value: "Fit", opensPage: opensPage)
                .frame(width: 320).background(.black).environment(\.colorScheme, .dark)
            return try #require(ImageRenderer(content: row).cgImage)
        }
        let opens = try picture(opensPage: true), acts = try picture(opensPage: false)
        #expect(opens.width == acts.width && opens.height == acts.height)
        // All but the last 24 pt, where the chevron is.
        func start(_ image: CGImage) throws -> Data {
            let part = try #require(image.cropping(to: CGRect(x: 0, y: 0, width: image.width - 24, height: image.height)))
            return try #require(UIImage(cgImage: part).pngData())
        }
        #expect(try start(opens) == start(acts))
        #expect(try #require(UIImage(cgImage: opens).pngData()) != #require(UIImage(cgImage: acts).pngData()), "no chevron drawn")
    }

    @Test(.timeLimit(.minutes(1))) func playbackDetailsStartsOnThePagesEdgeAndOpens() async throws {
        let info = PlayerMediaInformation(title: "The Last Train", episodeID: nil, episodeTitle: nil, details: nil, episode: nil,
            posterURL: nil, quality: "4K / HDR10", player: "VPStudio Player", warnings: [], notice: nil, playback: nil)
        let host = SwiftUIViewDiagnosticHost.LiveHost(PlayerMediaInformationView(information: info, isRoom: true)
            .padding(24).environment(\.colorScheme, .dark), width: 480, height: 500)
        defer { host.close() }
        func row() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { ($0.accessibilityLabel ?? "").hasPrefix("Playback Details") }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { row() != nil }, "\(host.accessibleText())")
        let button = try #require(row())
        let left = button.accessibilityFrame.minX - host.rootView.accessibilityFrame.minX
        #expect(abs(left - 24) <= 1 && button.accessibilityFrame.height >= 59.5, "\(button.accessibilityFrame)")
        #expect(!host.accessibleText().contains { $0.contains("4K / HDR10") })
        try #require(button.accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains { $0.contains("4K / HDR10") } },
                "\(host.accessibleText())")
    }

    @Test(.timeLimit(.minutes(1))) func theServiceRowRunsToTheWindowsEdge() async throws {
        let browser = ServiceBrowser(region: .canada, tmdb: nil, guides: FranchiseDirectory(session: NoNetworkHarness.session()))
        let margin = MediaRowScrollCuePolicy.horizontalEffectMargin
        let host = SwiftUIViewDiagnosticHost.LiveHost(ServiceShelf(browser: browser, configure: {}, edgeMargin: margin, open: { _ in })
            .padding(.horizontal, margin).environment(\.colorScheme, .dark), width: 900, height: 500)
        defer { host.close() }
        func rows(_ view: UIView) -> [UIScrollView] { (view as? UIScrollView).map { [$0] } ?? view.subviews.flatMap(rows) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { rows(host.rootView).contains { $0.contentSize.width > 900 } },
                     "\(host.accessibleText())")
        let row = try #require(rows(host.rootView).first { $0.contentSize.width > 900 })
        let frame = row.convert(row.bounds, to: host.rootView)
        #expect(abs(frame.minX) <= 1 && abs(frame.maxX - 900) <= 1, "\(frame)")
        let first = try #require(FranchiseBrand.all.first?.id)
        let tile = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first { ($0.accessibilityLabel ?? "").hasPrefix(first) })
        #expect(abs(tile.accessibilityFrame.minX - host.rootView.accessibilityFrame.minX - margin) <= 1, "\(tile.accessibilityFrame)")
    }
}
#endif
