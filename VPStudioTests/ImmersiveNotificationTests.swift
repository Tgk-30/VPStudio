import Foundation
import Testing
@testable import VPStudio

@Suite("Immersive Notification Names")
struct ImmersiveNotificationTests {

    @Test("All immersive control notifications have unique names")
    func uniqueNames() {
        let names: [Notification.Name] = [
            .immersiveTapCatcherDidFire,
            .immersiveControlTogglePlayPause,
            .immersiveControlSeekBack,
            .immersiveControlSeekForward,
            .immersiveControlSeekToTime,
            .immersiveControlPreviousChapter,
            .immersiveControlNextChapter,
            .immersiveControlCycleRate,
            .immersiveControlToggleSubtitles,
            .immersiveControlToggleAudio,
            .immersiveControlRequestEnvironmentSwitch,
            .immersiveControlDismiss,
            .immersiveControlCycleScreenSize,
        ]
        let rawValues = names.map(\.rawValue)
        #expect(Set(rawValues).count == rawValues.count, "All notification names must be unique")
    }

    @Test("All immersive control notifications use VPStudio prefix")
    func vpStudioPrefix() {
        let names: [Notification.Name] = [
            .immersiveTapCatcherDidFire,
            .immersiveControlTogglePlayPause,
            .immersiveControlSeekBack,
            .immersiveControlSeekForward,
            .immersiveControlSeekToTime,
            .immersiveControlPreviousChapter,
            .immersiveControlNextChapter,
            .immersiveControlCycleRate,
            .immersiveControlToggleSubtitles,
            .immersiveControlToggleAudio,
            .immersiveControlRequestEnvironmentSwitch,
            .immersiveControlDismiss,
            .immersiveControlCycleScreenSize,
        ]
        for name in names {
            #expect(name.rawValue.hasPrefix("VPStudio."), "\(name.rawValue) missing VPStudio prefix")
        }
    }

    @Test("SeekToTime notification carries the committed source and time")
    func seekToTimePayload() {
        let request = ImmersiveTimelineSeek(sourceRevision: UUID(), time: 42.5)
        let notification = Notification(name: .immersiveControlSeekToTime, object: request)
        #expect(notification.object as? ImmersiveTimelineSeek == request)
    }

    @Test("New notification names exist for chapter navigation")
    func chapterNotifications() {
        // These should compile — verifying they exist.
        _ = Notification.Name.immersiveControlPreviousChapter
        _ = Notification.Name.immersiveControlNextChapter
    }

    @Test("New notification names exist for secondary controls")
    func secondaryControlNotifications() {
        _ = Notification.Name.immersiveControlCycleRate
        _ = Notification.Name.immersiveControlToggleSubtitles
        _ = Notification.Name.immersiveControlToggleAudio
        _ = Notification.Name.immersiveControlRequestEnvironmentSwitch
        _ = Notification.Name.immersiveControlDismiss
        _ = Notification.Name.immersiveControlCycleScreenSize
    }
}
