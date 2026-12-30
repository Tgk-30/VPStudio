import Foundation
import Observation

/// Shared by the player window and its immersive scene. Only explicit user
/// changes advance the revision; restoration must not write a choice back.
@MainActor @Observable
final class PlayerPicturePresentation {
    #if os(visionOS)
    let screen: RoomScreenPreferences
    var format: PlayerPictureFormat?
    var openSurroundings: UUID?
    @ObservationIgnored weak var formatOwner: VPPlaybackSession?

    func adopt(_ player: VPPlaybackSession, name: String) {
        guard formatOwner !== player || format?.baseView != player.isPlayingBaseView else { return }
        formatOwner = player
        format = PlayerPictureFormat(name: name, container: player.containerProjection,
            stereo: player.containerStereo, baseView: player.isPlayingBaseView)
    }

    func clearFormat() {
        format = nil
        formatOwner = nil
        openSurroundings = nil
    }

    init(defaults: UserDefaults = .standard) { screen = RoomScreenPreferences(defaults: defaults) }
    #endif
    var window = PlayerWindowPicture()
    private(set) var editRevision: UInt = 0
    // The available pan directions can change without a framing edit.
    var roomStage: PlayerPictureFraming.Stage?
    var windowStage: PlayerPictureFraming.Stage?

    var framing: PlayerPictureFraming { window.framing }

    func choose(_ value: PlayerPictureFraming) {
        guard framing != value else { return }
        window.select(value)
        editRevision &+= 1
    }

    func adjust(_ action: PlayerPictureFraming.Action, in stage: PlayerPictureFraming.Stage, editor: UUID) {
        let before = framing
        window.adjust(action, in: stage, editor: editor)
        if framing != before { editRevision &+= 1 }
    }

    func canAdjust(_ action: PlayerPictureFraming.Action) -> Bool {
        guard let stage = roomStage ?? windowStage else { return false }
        if action == .smaller && framing.percent == 100 { return false }
        return framing.applying(action, in: stage) != framing
    }

    func adjust(_ action: PlayerPictureFraming.Action) {
        guard let stage = roomStage ?? windowStage else { return }
        choose(framing.applying(action, in: stage))
    }

    func restore(_ saved: PlayerPictureFraming?) {
        window.select(saved?.validated ?? .fit)
    }
}
