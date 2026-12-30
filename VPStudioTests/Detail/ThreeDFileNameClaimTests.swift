import Foundation
import Testing
@testable import VPStudio

/// Where no chosen release title is known (a download, a stream restored after
/// a relaunch, a History row saved before the claim existed), the file's own
/// name can claim 3D, with the media title's own words set aside. No media.
@Suite("3D claim from the file name")
struct ThreeDFileNameClaimTests {
    private func file(_ name: String, url: String = "file:///private/var/mobile/Downloads/video.mp4") -> StreamInfo {
        Fixtures.stream(url: url, codec: .h264, fileName: name, debridService: "local")
    }

    @Test func aYTSStyleDownloadWithItsMediaTitleClaims() {
        let download = file("Avatar.2009.3D.1080p.BluRay.x264-[YTS.MX].mp4")
        #expect(!download.releaseClaims3D)
        #expect(download.claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
    }

    @Test func aTwoDCopyOfAFilmTitledWith3DMakesNoClaim() {
        #expect(!file("Step.Up.3D.2010.1080p.mkv").claiming3DFromFileName(mediaTitle: "Step Up 3D").releaseClaims3D)
        #expect(file("Step.Up.3D.2010.3D.1080p.mkv").claiming3DFromFileName(mediaTitle: "Step Up 3D").releaseClaims3D)
    }

    @Test func layoutNamesPlainNamesAndMissingTitlesAreUnchanged() {
        // A layout in the name decides as before; no claim is added.
        #expect(!file("Avatar.2009.3D.HSBS.1080p.mkv").claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
        #expect(!file("Avatar.2009.1080p.BluRay.x264.mp4").claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
        let yts = file("Avatar.2009.3D.1080p.BluRay.x264-[YTS.MX].mp4")
        #expect(!yts.claiming3DFromFileName(mediaTitle: nil).releaseClaims3D)
        #expect(!yts.claiming3DFromFileName(mediaTitle: "  ").releaseClaims3D)
    }

    @Test func aChosenReleasesOwnAnswerStands() {
        let yts = file("Avatar.2009.3D.1080p.BluRay.x264-[YTS.MX].mp4")
        // The viewer chose a release whose title says no 3D: the file name doesn't overrule it.
        let checked = yts.claiming3D(from: "Avatar (2009) [1080p] [bluray]", catalogueTitle: "Avatar")
        #expect(!checked.claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
        // A renewed link of that stream keeps the same answer.
        let renewed = yts.inheriting3DClaim(from: checked)
        #expect(!renewed.claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
    }

    @Test func aClaimedDownloadGoesToVPStudioPlayer() {
        let selector = PlayerEngineSelector()
        let download = file("Avatar.2009.3D.1080p.BluRay.x264-[YTS.MX].mp4")
        let claimed = download.claiming3DFromFileName(mediaTitle: "Avatar")
        #expect(selector.engineOrder(for: claimed, playbackMode: .apple) == [.ksPlayer])
        #expect(selector.engineOrder(for: download, playbackMode: .apple) != [.ksPlayer])
        // The Apple-player admission (Expand, Restart in AVPlayer) reads the same
        // claimed stream, so it no longer offers AVPlayer's flat picture.
        #expect(!selector.engineOrder(for: claimed, playbackMode: .apple).contains(.avPlayer))
        #expect(selector.engineOrder(for: download, playbackMode: .apple).contains(.avPlayer))
    }

    /// A direct stream has no recovery context: a relaunch restores it without
    /// its runtime claim, and the file name brings it back.
    @Test func aStreamRestoredAfterARelaunchClaimsByItsFileName() throws {
        let chosen = Fixtures.stream(url: "https://8.8.8.8/stream", codec: .h264,
                                     fileName: "Avatar.2009.3D.1080p.BluRay.x264-[YTS.MX].mp4")
            .claiming3D(from: "Avatar (2009) [3D] [bluray]", catalogueTitle: "Avatar")
        #expect(chosen.releaseClaims3D)
        let restored = try JSONDecoder().decode(StreamInfo.self, from: JSONEncoder().encode(chosen))
        #expect(!restored.releaseClaims3D, "a stream without a recovery context keeps the claim for one run only")
        #expect(restored.claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
    }

    /// A History row saved before batch 34b has a recovery context without the
    /// claim; the stream resolved from it claims by its file name.
    @Test func aHistoryRowSavedBeforeTheClaimExistedClaimsByItsFileName() throws {
        let saved = #"{"infoHash":"\#(String(repeating: "a", count: 40))","mediaID":"tt0499549","mediaType":"movie"}"#
        let context = try JSONDecoder().decode(StreamRecoveryContext.self, from: Data(saved.utf8))
        #expect(context.releaseClaims3D == nil)
        let resolved = Fixtures.stream(url: "https://8.8.8.8/stream", codec: .h264,
                                       fileName: "Avatar.2009.3D.1080p.BluRay.x264-[YTS.MX].mp4", recoveryContext: context)
            .keeping3DClaim(of: context)
        #expect(!resolved.releaseClaims3D)
        #expect(resolved.claiming3DFromFileName(mediaTitle: "Avatar").releaseClaims3D)
    }
}
