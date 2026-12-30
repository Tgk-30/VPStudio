#if os(visionOS) && !VPSTUDIO_CHOOSER_BASELINE
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Playback Sources opening actions")
@MainActor
struct DetailSourceOpeningBarTests {
    @Test(arguments: [false, true], [false, true])
    func theSourceCancelActionFitsAtBothTextSizes(waitsForTransfer: Bool, largest: Bool) throws {
        let bar = DetailSourceOpeningBar(action: waitsForTransfer ? .waitAndPlay : .playIfReady) {
            Issue.record("Rendering should not run cancellation")
        }
        .frame(width: 430)
        .environment(\.dynamicTypeSize, largest ? .accessibility5 : .large)
        .environment(\.colorScheme, .dark)
        let image = try #require(ImageRenderer(content: bar.background(Color(white: 0.09))).uiImage)
        #expect(image.size.width == 430 && (46...324).contains(image.size.height))
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_SOURCE_OPENING_RENDER"] {
            let name = "\(waitsForTransfer ? "waiting" : "checking")-\(largest ? "largest" : "standard").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name))
        }
    }
}
#endif
