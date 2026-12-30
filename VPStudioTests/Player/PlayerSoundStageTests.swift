import AVFoundation
import AudioToolbox
import Foundation
import Testing
@testable import VPStudio

/// Headset report (three times): in a custom room the movie's sound stayed
/// attached to the leftover player window, so moving that window moved the
/// sound. Each player is now told where its sound sits.
@Suite("Player sound stage")
@MainActor
struct PlayerSoundStageTests {
    private final class Speaker: PlayerSoundStageTarget {
        var stages: [PlayerSoundStage] = []
        func setSoundStage(_ stage: PlayerSoundStage) { stages.append(stage) }
    }

    @Test func enteringARoomMovesEveryPlayersSoundOffTheWindowAndLeavingReturnsIt() {
        let registry = PlayerSoundStageRegistry()
        let manager = SpatialAudioManager(soundStages: registry, configurePlayback: { _ in })
        let playing = Speaker()
        registry.register(playing)
        #expect(playing.stages == [.window])

        manager.setRoomScene("room-1")
        manager.enterImmersiveMode()
        #expect(playing.stages == [.window, .room(sceneID: "room-1")])
        manager.exitImmersiveMode()
        #expect(playing.stages == [.window, .room(sceneID: "room-1"), .window])
    }

    @Test func aPlayerCreatedInsideARoomStartsAtTheRoomNotTheWindow() {
        // A new title, or a reconnect, makes a new player while the room is open.
        let registry = PlayerSoundStageRegistry()
        let manager = SpatialAudioManager(soundStages: registry, configurePlayback: { _ in })
        manager.enterImmersiveMode()
        manager.setRoomScene("room-1")
        let reconnected = Speaker()
        registry.register(reconnected)
        #expect(reconnected.stages == [.room(sceneID: "room-1")])
        manager.leaveRoom()
        #expect(reconnected.stages == [.room(sceneID: "room-1"), .window])
    }

    @Test func aRoomSceneArrivingLateKeepsTheSoundInTheRoom() {
        let registry = PlayerSoundStageRegistry()
        let manager = SpatialAudioManager(soundStages: registry, configurePlayback: { _ in })
        let playing = Speaker()
        registry.register(playing)
        manager.enterImmersiveMode()
        #expect(playing.stages == [.window, .front])
        manager.setRoomScene("scene-1")
        #expect(playing.stages == [.window, .front, .room(sceneID: "scene-1")])
    }

    @Test func playersThatWentAwayAreForgotten() {
        let registry = PlayerSoundStageRegistry()
        var gone: Speaker? = Speaker()
        registry.register(gone!)
        let kept = Speaker()
        registry.register(kept)
        gone = nil
        registry.set(.room(sceneID: "room-1"))
        #expect(registry.liveTargetCount == 1 && kept.stages == [.window, .room(sceneID: "room-1")])
    }

    #if os(visionOS)
    @Test func aMissingRoomSceneNeverLeavesThePlayerAtTheWindow() async throws {
        let registry = PlayerSoundStageRegistry()
        let manager = SpatialAudioManager(soundStages: registry, configurePlayback: { _ in })
        let player = NativeEnginePlayer(muted: true)
        defer { player.close() }
        registry.register(player)
        manager.enterImmersiveMode()
        let id = await manager.attachConnectedRoomScene { nil }
        #expect(id == nil)
        #expect(registry.stage == .front)
        manager.setRoomScene("late")
        manager.releaseRoomScene("late")
        let stage = try #require(player.synchronizer.intendedSpatialAudioExperience as? HeadTrackedSpatialAudio)
        #expect(stage.anchoringStrategy == .front)
        manager.leaveRoom()
        #expect(registry.stage == .window)
    }

    /// The headset comparison switch: an unknown or absent value is the rule
    /// (front), and each named alternative maps to a distinct experience.
    @Test func theRoomAnchorDefaultsToTheFrontAndOnlyKnownNamesChangeIt() throws {
        #expect(RoomSoundAnchor.resolved(debugValue: nil) == .front)
        #expect(RoomSoundAnchor.resolved(debugValue: "sideways") == .front)
        for anchor in RoomSoundAnchor.allCases {
            #expect(RoomSoundAnchor.resolved(debugValue: anchor.rawValue) == anchor)
        }
        let front = try #require(RoomSoundAnchor.front.experience(roomSceneID: "cabin") as? HeadTrackedSpatialAudio)
        #expect(front.anchoringStrategy == .front && front.soundStageSize == .large)
        let scene = try #require(RoomSoundAnchor.scene.experience(roomSceneID: "cabin") as? HeadTrackedSpatialAudio)
        #expect(scene.anchoringStrategy == .scene(identifier: "cabin"))
        #expect(RoomSoundAnchor.window.experience(roomSceneID: "cabin") is AutomaticSpatialAudio)
        let fixed = try #require(RoomSoundAnchor.fixed.experience(roomSceneID: "cabin") as? FixedSpatialAudio)
        #expect(fixed.soundStageSize == .large)
    }

    @Test func bothPlayersFollowTheRoomSceneAndReturnToAutomatic() throws {
        let registry = PlayerSoundStageRegistry()
        var changes: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager(soundStages: registry) { changes.append($0) }
        let avPlayer = AVPlayer()
        let engine = NativeEnginePlayer(muted: true)
        defer { engine.close() }
        registry.register(avPlayer)
        registry.register(engine)
        manager.enterImmersiveMode()
        #expect(changes.isEmpty)
        for experience in [avPlayer.intendedSpatialAudioExperience, engine.synchronizer.intendedSpatialAudioExperience] {
            let front = try #require(experience as? HeadTrackedSpatialAudio)
            #expect(front.anchoringStrategy == .front && front.soundStageSize == .large)
        }

        for scene in ["cinema", "cabin"] {
            manager.setRoomScene(scene)
            manager.setRoomScene(scene)
            let reconnected = AVPlayer()
            registry.register(reconnected)
            for experience in [avPlayer.intendedSpatialAudioExperience, engine.synchronizer.intendedSpatialAudioExperience,
                               reconnected.intendedSpatialAudioExperience] {
                // The room's screen is at the front of the space; the room's
                // own scene put the sound in the middle of the room's volume.
                let headTracked = try #require(experience as? HeadTrackedSpatialAudio)
                #expect(headTracked.anchoringStrategy == .front)
                #expect(headTracked.soundStageSize == .large)
            }
        }

        manager.leaveRoom()
        #expect(changes == [.room(sceneID: "cinema"), .room(sceneID: "cabin"), .standard])
        #expect(avPlayer.intendedSpatialAudioExperience is AutomaticSpatialAudio)
        #expect(engine.synchronizer.intendedSpatialAudioExperience is AutomaticSpatialAudio)
    }
    #endif
}
