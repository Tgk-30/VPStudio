import Testing
@testable import VPStudio

@Suite("Spatial Audio Manager")
@MainActor
struct SpatialAudioManagerTests {
    @Test
    func initialStateIsWindowedAndRefreshable() {
        let manager = SpatialAudioManager()

        #expect(manager.isImmersiveMode == false)
        manager.refreshSpatialCapabilities()

        #if os(macOS)
        #expect(manager.isSpatialAudioAvailable == false)
        #endif
    }

    @Test
    func enteringAndExitingImmersiveModeTogglesState() {
        let manager = SpatialAudioManager { _ in }

        manager.enterImmersiveMode()
        #expect(manager.isImmersiveMode)

        manager.exitImmersiveMode()
        #expect(manager.isImmersiveMode == false)
    }

    @Test
    func immersiveModeTransitionsAreIdempotent() {
        let manager = SpatialAudioManager { _ in }

        manager.enterImmersiveMode()
        manager.enterImmersiveMode()
        #expect(manager.isImmersiveMode)

        manager.exitImmersiveMode()
        manager.exitImmersiveMode()
        #expect(!manager.isImmersiveMode)
    }

    @Test
    func closingAnAlreadyWindowedSessionDoesNotReconfigureAudio() {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }

        manager.exitImmersiveMode()
        manager.exitImmersiveMode()

        #expect(!manager.isImmersiveMode)
        #expect(policies.isEmpty)
    }

    @Test
    func expandedAndRoomOwnershipCanEndInEitherOrder() {
        #if os(visionOS)
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }
        manager.setNativeExpanded(true)
        manager.setNativeExpanded(true)
        manager.setRoomScene("cabin")
        manager.enterImmersiveMode()
        manager.exitImmersiveMode()
        manager.setNativeExpanded(false)
        #expect(policies == [.expanded, .room(sceneID: "cabin"), .expanded, .standard])

        policies.removeAll()
        manager.enterImmersiveMode()
        manager.setNativeExpanded(true)
        manager.setNativeExpanded(false)
        manager.exitImmersiveMode()
        #expect(policies == [.room(sceneID: "cabin"), .standard])
        #endif
    }

    @Test
    func exitingImmersiveModePublishesStandardOnceAndAllowsReentry() {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }
        manager.setRoomScene("cabin")

        manager.enterImmersiveMode()
        manager.exitImmersiveMode()
        manager.exitImmersiveMode()
        manager.enterImmersiveMode()

        #expect(manager.isImmersiveMode)
        #if !os(macOS)
        #expect(policies == [.room(sceneID: "cabin"), .standard, .room(sceneID: "cabin")])
        #else
        #expect(policies.isEmpty)
        #endif
    }
}
