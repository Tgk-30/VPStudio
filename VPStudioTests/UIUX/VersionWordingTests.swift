import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Journey J37: the button said "Sources", the sheet "Playback Sources", its rows
/// "File tags: …", and the title page never said what its own search found.
@MainActor
@Suite("Version wording and the title page search line", .serialized)
struct VersionWordingTests {
    @Test func theSheetIsCalledSourcesAndRowsHaveNoPrefix() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailSourcesPanel(title: "Fixture Film", isSearching: false, isPlayerOpening: false,
                               onRefresh: {}, onClose: {}) { Text("Rows") }
        }, width: 900, height: 700)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Rows") }, "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains("Sources") && !text.contains("Playback Sources"), "\(text)")
        #expect(PlayerSourceFormat.label(quality: .hd1080p, hdr: .sdr, audio: .dts, codec: .unknown) == "1080p · DTS")
    }

    @Test func theLineSaysWhatTheSearchFound() {
        typealias P = DetailVersionSearchPolicy
        #expect(P.line(isSearching: true, didSearch: false, readiness: .none, versionCount: 0, bestReadyQuality: nil) == "Looking for versions…")
        #expect(P.line(isSearching: false, didSearch: true, readiness: .checking, versionCount: 3, bestReadyQuality: nil) == "Looking for versions…")
        #expect(P.line(isSearching: false, didSearch: false, readiness: .none, versionCount: 0, bestReadyQuality: nil) == nil)
        #expect(P.line(isSearching: false, didSearch: true, readiness: .ready(2, checking: false), versionCount: 6,
                       bestReadyQuality: "1080p") == "Ready to play · 1080p")
        #expect(P.line(isSearching: false, didSearch: true, readiness: .unconfirmed, versionCount: 6,
                       bestReadyQuality: nil) == "6 versions found, none ready yet")
        #expect(P.line(isSearching: false, didSearch: true, readiness: .none, versionCount: 1,
                       bestReadyQuality: nil) == "1 version found, none ready yet")
        #expect(P.line(isSearching: false, didSearch: true, readiness: .none, versionCount: 0, bestReadyQuality: nil) == "No versions found")
    }

    /// No layout jump: the line keeps one height whether it is empty, searching or done, at both sizes.
    @Test func theLineReservesItsHeight() throws {
        for size in [DynamicTypeSize.large, .accessibility5] {
            var heights: [CGFloat] = []
            for line in [nil, "Looking for versions…", "Ready to play · 1080p", "No versions found"] {
                let renderer = ImageRenderer(content: DetailVersionSearchLine(line: line)
                    .frame(width: 700).environment(\.dynamicTypeSize, size))
                heights.append(try #require(renderer.uiImage).size.height)
            }
            #expect(Set(heights).count == 1, "\(size): \(heights)")
            #expect(heights[0] > 8, "\(size): no height reserved")
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(DetailVersionSearchLine(line: "Ready to play · 1080p"), width: 700, height: 80)
        defer { host.close() }
        #expect(host.accessibleText().contains("Ready to play · 1080p"), "\(host.accessibleText())")
        #expect(!host.accessibleText().contains("Looking for versions…"), "the reserving text is read aloud")
    }
}
#endif
