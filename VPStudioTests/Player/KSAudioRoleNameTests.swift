import Foundation
import Testing
@testable import VPStudio

/// HBO Max distinguishes audio description from the main mix. VPStudio
/// Player's track names must carry the container's role flags, which
/// VPStudio's menus and saved preferences classify. The fixture's audio is
/// digital silence and is only demuxed, never played.
@Suite("VPStudio Player audio role names")
struct KSAudioRoleNameTests {
    @MainActor @Test func audioDescriptionAndCommentaryFlagsBecomeRoles() async throws {
        let (pipeline, opened) = try await NativeEngineFixtures.pipeline("KSAudioRoles.mkv")
        pipeline.stop()
        let roles = opened.audioTracks.map {
            PlayerTitlePreferences.Track(name: VPPlaybackSession.AudioTrack($0).name, language: "en", declaredRole: nil).role
        }
        #expect(roles.sorted { "\($0)" < "\($1)" } == [.audioDescription, .commentary, .main], "\(opened.audioTracks)")
    }

    /// U59: the audio menu called an AAC track without a title "LC Stereo".
    @Test(arguments: [("aac", "LC", nil, 2, "AAC Stereo"), ("aac", "Main", "Director", 6, "Director · AAC 5.1"),
                      ("aac", "HE-AAC", nil, 2, "HE-AAC Stereo"), ("aac", nil, nil, 1, "AAC Mono"),
                      ("aac_latm", "LC", nil, 2, "AAC Stereo"), ("aac_latm", nil, nil, 2, "AAC Stereo"),
                      ("dts", "DTS-HD MA", nil, 8, "DTS-HD MA 7.1"), ("ac3", nil, nil, 6, "AC3 5.1")]
          as [(String, String?, String?, Int32, String)])
    func aTrackIsCalledByAFormatAViewerKnows(codec: String, profile: String?, title: String?, channels: Int32, label: String) {
        let track = NativeEnginePipeline.Track(index: 1, codec: codec, profile: profile, language: "en", title: title,
                                               channels: channels, isDefault: true)
        #expect(VPPlaybackSession.AudioTrack.label(for: track) == label)
    }

    /// A choice saved as "LC Stereo" beside another English track finds the same track under its new name.
    @Test func aChoiceSavedUnderTheOldNameStillFindsItsTrack() {
        typealias Track = PlayerTitlePreferences.Track
        let tracks = [Track(name: "AC3 5.1", language: "en", sourceChannelCount: 6),
                      Track(name: "AAC Stereo", language: "en", sourceChannelCount: 2),
                      Track(name: "Director · AAC Stereo", language: "en", sourceChannelCount: 2)]
        #expect(Track(name: "LC Stereo", language: "en").matchingIndex(in: tracks) == 1)
        #expect(Track(name: "Director · LC Stereo", language: "en").matchingIndex(in: tracks) == 2)
        #expect(Track(name: "AAC Stereo", language: "en").matchingIndex(in: tracks) == 1)
        // A track whose own title looks like an old label is found by it, not by the new name.
        let titled = [Track(name: "AAC 5.1", language: "en"), Track(name: "MAIN 5.1", language: "en")]
        #expect(Track(name: "MAIN 5.1", language: "en").matchingIndex(in: titled) == 1)
        // Words of a title are not a profile.
        #expect(Track(name: "Main Stereo Mix", language: "en").matchingIndex(in: tracks) == nil)
    }
}
