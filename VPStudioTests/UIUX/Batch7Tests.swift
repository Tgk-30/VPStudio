import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// Batch 7 items 4 and 5 (acceptance Turn AB on 72).
@MainActor
@Suite("Batch 7: chosen marks, Find Version, the title page's line", .serialized)
struct Batch7Tests {
    /// Item 4: the Subtitles panel marked its chosen track with a blue tick; one mark everywhere
    /// is the plum fill with a white tick. Renders the chosen track row and looks for blue.
    @Test(arguments: [false, true])
    func theChosenTrackHasNoBlueTick(largest: Bool) throws {
        let row = PlayerSubtitleTrackRow(name: "English", language: "en", isSelected: true, role: nil, status: nil)
            .padding(12).frame(width: 420)
            .background(Color(red: 0.07, green: 0.06, blue: 0.09))
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        let renderer = ImageRenderer(content: row)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
        let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
            bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
        var blue = 0
        for i in stride(from: 0, to: data.count, by: 4) {
            let r = Int(data[i]), g = Int(data[i + 1]), b = Int(data[i + 2])
            if b > 150 && b > r + 60 && b > g + 30 { blue += 1 }
        }
        #expect(blue == 0, "\(blue) blue pixels in the chosen track row")
    }

    /// Item 5: the Find Version field had only its placeholder as a name.
    @Test func theFindVersionFieldHasAName() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            SourceReleaseFinder(isOpen: true, text: .constant(""), onOpen: {}, onClose: {}).padding(),
            width: 700, height: 300)
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains { $0.accessibilityLabel == SourceReleaseFinder.fieldLabel }
        }, "no element named \(SourceReleaseFinder.fieldLabel): \(host.accessibleText())")
    }

    /// Item 5: with a Find Version term that matches nothing, the title page said "No versions
    /// found". Its line reports the search's result, not the sheet's filter.
    @Test func theTitlePageLineIgnoresTheFindVersionTerm() {
        let uncached = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Film 4K", quality: .uhd4k)
        let other = Fixtures.torrent(hash: String(repeating: "b", count: 40), title: "Film HD")
        let picker = TorrentSearchState()
        picker.setSearchResults([uncached, other], initialBatchSize: 2)
        let before = DetailVersionSearchPolicy.line(search: picker, isSearching: false, didSearch: true,
                                                    filteredReadiness: .none)
        picker.setReleaseSearchText("zzz no such release")
        let after = DetailVersionSearchPolicy.line(search: picker, isSearching: false, didSearch: true,
                                                   filteredReadiness: .none)
        #expect(before == "2 versions found, none ready yet", "\(before ?? "nil")")
        #expect(after == before, "the Find Version term changed the title page's line: \(after ?? "nil")")
        #expect(after != DetailVersionSearchPolicy.noneFound)
    }
}
#endif
