#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Cinema playback output ownership")
struct ImmersivePlayerOutputOwnershipTests {
    @Test func mutePersistsAndUnmuteRestoresTheVolumeSetInRoomAudio() throws {
        let engine = VPPlayerEngine()
        let source = engine.immersiveTimelineRevision
        let picker = engine.immersiveTrackPicker
        picker.show(.audio, choices: [], ownsInventory: { true })
        let menu = try #require(picker.presentation?.id)
        let level = ImmersivePlayerOutputRequest(source: source, menuID: menu, change: .volume(0.35))
        let set = try #require(level.preference(from: .standard, source: source, picker: picker))
        #expect(set.outputVolume == 0.35)
        #expect(picker.presentation?.id == menu)

        let silence = ImmersivePlayerOutputRequest(source: source, menuID: menu, change: .volume(0))
        let silenced = try #require(silence.preference(from: set, source: source, picker: picker))
        #expect(silenced.outputVolume == 0 && silenced.audibleVolume == 0.35)
        picker.dismiss(menu)
        let deck = ImmersivePlayerOutputRequest(source: source, menuID: nil, change: .toggleMute)
        let restored = try #require(deck.preference(from: .decode(silenced.encoded), source: source, picker: picker))
        #expect(restored.outputVolume == 0.35)
        let muted = try #require(deck.preference(from: restored, source: source, picker: picker))
        #expect(muted.outputVolume == 0 && muted.audibleVolume == 0.35)
        #expect(ImmersiveControlsPolicy.autoDismissResetNotifications.contains(.immersiveControlChangeOutput))
    }

    @Test func replacingTheSourceOrDismissingTheAudioPanelRejectsOldOutputActions() throws {
        let engine = VPPlayerEngine()
        let source = engine.immersiveTimelineRevision
        let picker = engine.immersiveTrackPicker
        var ownsInventory = true
        picker.show(.audio, choices: [], ownsInventory: { ownsInventory })
        let first = try #require(picker.presentation?.id)
        let request = ImmersivePlayerOutputRequest(source: source, menuID: first, change: .volume(0.5))
        let obscuredDeck = ImmersivePlayerOutputRequest(source: source, menuID: nil, change: .toggleMute)
        #expect(obscuredDeck.preference(from: .standard, source: source, picker: picker) == nil)
        #expect(request.preference(from: .standard, source: source, picker: picker)?.outputVolume == 0.5)

        ownsInventory = false
        #expect(request.preference(from: .standard, source: source, picker: picker) == nil)
        ownsInventory = true
        picker.show(.speed, choices: [], ownsInventory: { true })
        let wrongKind = ImmersivePlayerOutputRequest(source: source, menuID: picker.presentation?.id,
                                                     change: .volume(0.5))
        #expect(wrongKind.preference(from: .standard, source: source, picker: picker) == nil)
        picker.show(.audio, choices: [], ownsInventory: { true })
        #expect(request.preference(from: .standard, source: source, picker: picker) == nil)
        let newAudio = ImmersivePlayerOutputRequest(source: source, menuID: picker.presentation?.id,
                                                    change: .volume(0.6))
        engine.invalidateImmersiveTimeline()
        #expect(newAudio.preference(from: .standard, source: engine.immersiveTimelineRevision, picker: picker) == nil)
        picker.dismiss()
        #expect(newAudio.preference(from: .standard, source: source, picker: picker) == nil)
    }

    @Test(arguments: [Float.nan, .infinity, -.infinity])
    func nonfiniteVolumeIsNotAChange(_ invalid: Float) throws {
        let picker = ImmersiveTrackPicker()
        let source = UUID()
        picker.show(.audio, choices: [], ownsInventory: { true })
        let menu = try #require(picker.presentation?.id)
        let request = ImmersivePlayerOutputRequest(source: source, menuID: menu, change: .volume(invalid))
        #expect(request.preference(from: .standard, source: source, picker: picker) == nil)
    }
}
#endif
