#if os(visionOS)
import CoreGraphics
import Testing
import UIKit
@testable import VPStudio

/// One eye's display shape decides the window and the 3D picture. Square-pixel
/// half-packed files (ordinary releases) keep today's result; a file whose
/// pixel-aspect flag already restores each eye is not stretched a second time.
@MainActor
@Suite("Half-packed 3D eye shape", .serialized)
struct HalfPackedEyeShapeTests {
    private func eye(_ arrangement: StereoFramePacking.Arrangement, named: Bool?, _ width: Int, _ height: Int,
                     pixelAspect: Double = 1) -> CGSize {
        StereoFramePacking(arrangement, isHalf: named).eyeDisplaySize(width: width, height: height, pixelAspect: pixelAspect)
    }

    @Test func squarePixelFilesKeepTodaysShape() {
        for named: Bool? in [true, nil] {
            // 1920×1080 half side by side / over-under: each eye shown 16:9 at the frame's size.
            #expect(eye(.sideBySide, named: named, 1920, 1080) == CGSize(width: 1920, height: 1080))
            #expect(eye(.overUnder, named: named, 1920, 1080) == CGSize(width: 1920, height: 1080))
        }
        for named: Bool? in [false, nil] {
            #expect(eye(.sideBySide, named: named, 3840, 1080) == CGSize(width: 1920, height: 1080))
            #expect(eye(.overUnder, named: named, 1920, 2160) == CGSize(width: 1920, height: 1080))
        }
        // Explicit square pixels are today's call.
        #expect(eye(.sideBySide, named: true, 1920, 1080, pixelAspect: 1) == eye(.sideBySide, named: true, 1920, 1080))
    }

    @Test func aFlagThatRestoresTheEyesIsNotAppliedTwice() {
        for named: Bool? in [true, nil] {
            // 640×360 half side by side, pixel aspect 2:1: displayed 1280×360.
            #expect(eye(.sideBySide, named: named, 1280, 360, pixelAspect: 2) == CGSize(width: 640, height: 360))
            // 640×360 half over-under, pixel aspect 1:2: displayed 320×360.
            #expect(eye(.overUnder, named: named, 320, 360, pixelAspect: 0.5) == CGSize(width: 320, height: 180))
        }
        // A flag on the other axis doesn't restore the packed one.
        #expect(eye(.sideBySide, named: true, 960, 1080, pixelAspect: 0.5) == CGSize(width: 960, height: 1080))
        #expect(PlayerView.stereoShaped(CGSize(width: 1280, height: 360), packing: .init(.sideBySide, isHalf: true),
                                        pixelAspect: 2) == CGSize(width: 640, height: 360))
    }

    /// The repo's square-pixel half fixtures beside the same pictures flagged
    /// (160×90, pixel aspect 2:1 or 1:2), through the session's display size.
    @Test(arguments: [("NativePackedHalfSBS.mkv", StereoFramePacking.Arrangement.sideBySide),
                      ("NativePackedHalfSBSFlagged.mkv", .sideBySide),
                      ("NativePackedHalfOU.mkv", .overUnder),
                      ("NativePackedHalfOUFlagged.mkv", .overUnder)])
    func eachEyeIsSixteenByNineWithOrWithoutTheFlag(_ example: (String, StereoFramePacking.Arrangement)) async throws {
        let (name, arrangement) = example
        let session = VPPlaybackSession(muted: true)
        let window = try await VPSessionFixture.displayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        session.prepare(.init(stream: .nativeLocal(try NativeEngineFixtures.url(name)), start: 0, autoplay: false))
        let opened = await NativeEngineFixtures.wait(10) { session.displaySize != nil }
        try #require(opened)
        let display = try #require(session.displaySize)
        let flagged = name.contains("Flagged")
        #expect(session.displayPixelAspect == (flagged ? (arrangement == .sideBySide ? 2 : 0.5) : 1), "\(name)")
        for named: Bool? in [true, nil] {
            let eye = try #require(PlayerView.stereoShaped(display, packing: .init(arrangement, isHalf: named),
                                                           pixelAspect: session.displayPixelAspect))
            #expect(abs(eye.width / eye.height - 16.0 / 9.0) < 0.02, "\(name) named \(String(describing: named)): \(display) → \(eye)")
        }
    }
}
#endif
