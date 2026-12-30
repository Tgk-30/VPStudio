import Foundation
#if os(visionOS)
import AVFoundation
import AudioToolbox
#endif

/// Where a player's sound sits around the viewer.
///
/// On the headset the movie's sound stayed with the (hidden) player window
/// while the picture was on a room's screen: moving that window moved the
/// sound. Setting the audio session's stage didn't move it, so each player is
/// told directly, with visionOS 26's per-player spatial audio experience,
/// which takes precedence over the session's.
enum PlayerSoundStage: Equatable, Sendable {
    /// The system's choice: with a window, at that window.
    case window
    /// The room is active, but its scene is not yet available.
    case front
    /// A room is showing the movie on its own screen (see `RoomSoundAnchor`).
    case room(sceneID: String)
    /// A room's picture stands away from the front of the space: straight ahead of the head, the only
    /// other place the system offers (see `RoomFront`).
    case ahead
}

/// Something that plays the movie's sound: an AVPlayer, or VPStudio Player's
/// render synchronizer.
@MainActor
protocol PlayerSoundStageTarget: AnyObject {
    func setSoundStage(_ stage: PlayerSoundStage)
}

/// The stage every live player uses. A room entering or leaving changes it
/// once here; a player created later (a new title, a reconnect) picks the
/// current stage up when it registers, so it never starts at the window
/// while a room is showing the movie.
@MainActor
final class PlayerSoundStageRegistry {
    static let shared = PlayerSoundStageRegistry()

    private(set) var stage: PlayerSoundStage = .window
    private var targets: [Weak] = []

    private struct Weak { weak var target: (any PlayerSoundStageTarget)? }

    func register(_ target: any PlayerSoundStageTarget) {
        targets.removeAll { $0.target == nil || $0.target === target }
        targets.append(Weak(target: target))
        target.setSoundStage(stage)
    }

    func set(_ stage: PlayerSoundStage) {
        guard stage != self.stage else { return }
        self.stage = stage
        targets.removeAll { $0.target == nil }
        for entry in targets { entry.target?.setSoundStage(stage) }
        PlaybackTrace.emit("sound stage \(stage == .window ? "window" : stage == .front ? "front" : stage == .ahead ? "ahead" : "room anchor \(RoomSoundAnchor.current.rawValue)") players=\(targets.count)")
    }

    var liveTargetCount: Int { targets.count { $0.target != nil } }
}

/// Where a room's sound is centred.
///
/// The film's front channels belong at the room's screen. Apple documents
/// `.front` as "the front of that space", and a room puts its screen there
/// unless the viewer sits turned away (see `RoomFront`), so that is the rule. Anchoring to the room's
/// own scene instead ("the visual center of a particular UIScene") was heard
/// on the headset from high up and behind-left (owner, 2026-12-20): the
/// middle of the room's volume, not its screen.
///
/// Only the headset can settle this, so a DEBUG build can try the others
/// without a rebuild: launch argument `-vpstudio.debug.roomSound <name>`.
enum RoomSoundAnchor: String, CaseIterable, Sendable {
    /// The front of the immersive space, head-tracked (the rule).
    case front
    /// The room's own scene, as before.
    case scene
    /// The system's choice, which follows the player's window.
    case window
    /// Fixed to the head: always straight ahead, not tracked.
    case fixed

    static let debugKey = "vpstudio.debug.roomSound"

    static var current: RoomSoundAnchor { resolved(debugValue: debugOverride) }

    static func resolved(debugValue: String?) -> RoomSoundAnchor {
        debugValue.flatMap(RoomSoundAnchor.init(rawValue:)) ?? .front
    }

    private static var debugOverride: String? {
        #if DEBUG
        UserDefaults.standard.string(forKey: debugKey)
        #else
        nil
        #endif
    }
}

#if os(visionOS)
extension RoomSoundAnchor {
    func experience(roomSceneID: String) -> any SpatialAudioExperience {
        switch self {
        case .front: .headTracked(.front, soundStageSize: .large)
        case .scene: .headTracked(.scene(identifier: roomSceneID), soundStageSize: .large)
        case .window: .automatic
        case .fixed: .fixed(soundStageSize: .large)
        }
    }
}

extension PlayerSoundStage {
    var experience: any SpatialAudioExperience {
        switch self {
        case .window: .automatic
        case .front: .headTracked(.front, soundStageSize: .large)
        case .room(let sceneID): RoomSoundAnchor.current.experience(roomSceneID: sceneID)
        case .ahead: .fixed(soundStageSize: .large)
        }
    }
}

extension AVPlayer: PlayerSoundStageTarget {
    func setSoundStage(_ stage: PlayerSoundStage) { intendedSpatialAudioExperience = stage.experience }
}
#endif
