import Testing
@testable import VPStudio

@Suite("Player Tools viewing shortcut")
struct PlayerViewingShortcutTests {
    typealias Policy = PlayerAppleTheaterPolicy

    @Test func nativeReadinessDescribesExpansionWithoutPromisingAnEnvironment() {
        #expect(Policy.viewingShortcutDetail(readiness: .ready, canQueueNative: false) == "Expanded playback available")
        #expect(Policy.viewingShortcutDetail(readiness: .waitingForWindow, canQueueNative: false) == "Expansion available when ready")
    }

    @Test func pendingPreparationNeedsAnAdmittedNativeRoute() {
        #expect(Policy.viewingShortcutDetail(readiness: .waitingForPlayer, canQueueNative: false) == nil)
        #expect(Policy.viewingShortcutDetail(readiness: .waitingForPlayer, canQueueNative: true) == "Expansion available when ready")
    }

    @Test func aWindowOrAnUnavailableSourceDoesNotAdvertiseExpansion() {
        #expect(Policy.viewingShortcutDetail(readiness: .compatibility, canQueueNative: true) == "Window playback")
        #expect(Policy.viewingShortcutDetail(readiness: .customStereo, canQueueNative: true) == "Windowed 3D")
        #expect(Policy.viewingShortcutDetail(readiness: .unavailable, canQueueNative: true) == nil)
    }
}
