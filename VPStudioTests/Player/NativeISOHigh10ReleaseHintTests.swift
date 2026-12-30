import Testing
@testable import VPStudio

@Suite("Native ISO AVC High 10 release hints")
struct NativeISOHigh10ReleaseHintTests {
    @Test(arguments: [
        "Bleach.S02E04.[AVC.10-bit].mp4",
        "Episode 4 [H.264 10-bit].mp4",
        "Episode 4 [10bit x264].m4v",
        "Episode 4 [High.10 AVC1].MOV",
        "Episode.4.x264.High.10.mp4",
        "Episode 4 [10-bit H 264].mp4",
        "Episode.4.Hi10P.mp4",
        "Episode.4.HIGH10.MOV",
    ])
    func acceptsExplicitProfileLabels(_ name: String) {
        #expect(NativeISOHigh10ReleaseHint.matches(fileName: name))
    }

    @Test(arguments: [
        "Episode.AVC.mp4",
        "Episode.10-bit.mp4",
        "Episode.HEVC.10-bit.mp4",
        "Episode.AVC.10-bit.H.265.mp4",
        "Episode.av01.10bit.AVC.mp4",
        "Episode.vp09.AVC.10bit.mp4",
        "Episode.x264.DIVX.10bit.mp4",
        "Episode.x264.AAC.10-bit.mp4",
        "Episode.[Hi10Place].mp4",
        "Title.High.10.mp4",
        "Title.h.alpha.10bit.mp4",
        "Episode.PseudoAVC.10bit.mp4",
        "Episode.AVC.110-bit.mp4",
    ])
    func rejectsUnprovenAndContradictoryLabels(_ name: String) {
        #expect(!NativeISOHigh10ReleaseHint.matches(fileName: name))
    }
}
