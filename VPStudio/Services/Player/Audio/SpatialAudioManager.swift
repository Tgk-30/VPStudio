import Foundation
import AVFoundation
#if os(visionOS)
import UIKit

/// The app's open immersive space, as AVAudioSession's `.scene` anchoring
/// identifies it (`UIScene.session.persistentIdentifier`).
@MainActor
enum RoomAudioScene {
    static let lookupAttempts = 10
    static let lookupInterval: Duration = .milliseconds(100)

    static func connectedIdentifier() -> String? {
        UIApplication.shared.connectedScenes.first {
            $0.session.role == .immersiveSpaceApplication && $0.activationState != .unattached
        }?.session.persistentIdentifier
    }
}
#endif

/// Manages spatial audio configuration for immersive and windowed playback modes.
/// Configures AVAudioSession for optimal spatial rendering on visionOS.
@MainActor
@Observable
final class SpatialAudioManager {
    private(set) var isImmersiveMode = false
    /// The open room's scene, so its sound is anchored there (see `.room`).
    private(set) var roomSceneID: String?
    private var roomSceneLookupExhausted = false
    /// Whether the room's picture stands where a room's sound is: at the front of the space.
    @ObservationIgnored private(set) var pictureIsAtTheFront = true
    private var isNativeExpanded = false
    private(set) var isSpatialAudioAvailable = false
    private let configurePlayback: @MainActor (AudioSessionPlaybackPolicy) -> Void
    /// Each live player's own sound stage (the session's stage alone left the
    /// sound at the window on the headset).
    private let soundStages: PlayerSoundStageRegistry

    init(soundStages: PlayerSoundStageRegistry = .shared,
         configurePlayback: @escaping @MainActor (AudioSessionPlaybackPolicy) -> Void = {
        AudioSessionConfigurator.configurePlaybackAsync(policy: $0)
    }) {
        self.soundStages = soundStages
        self.configurePlayback = configurePlayback
        refreshSpatialCapabilities()
        observeAudioRouteChanges()
    }

    deinit {
        #if !os(macOS)
        NotificationCenter.default.removeObserver(self)
        #endif
    }

    // MARK: - Immersive Mode Transitions

    /// Call when entering immersive space. Configures audio session for spatial rendering.
    func enterImmersiveMode() {
        // Both the opening transaction and the mounted space report entry.
        guard !isImmersiveMode else { return }
        isImmersiveMode = true
        configureForImmersive()
    }

    /// The player may still be expanded after leaving an app-owned room.
    func exitImmersiveMode() {
        guard isImmersiveMode else { return }
        isImmersiveMode = false
        configureForPlayer()
    }

    /// The room's space itself closed: its scene is gone, so the next room
    /// must not anchor sound to it. (Cinema's preview leaves immersive sound
    /// with `exitImmersiveMode` while its space, and scene, stay open.)
    func leaveRoom() {
        roomSceneID = nil
        roomSceneLookupExhausted = false
        pictureIsAtTheFront = true
        exitImmersiveMode()
    }

    /// Where the room's picture stands, in degrees from the front of the space (`RoomFront.angle`).
    /// Called from every room's update; only a change reaches the players.
    func placeRoomPicture(angle: Float) {
        let isAtTheFront = RoomFront.isAtTheFront(angle: angle)
        guard isAtTheFront != pictureIsAtTheFront else { return }
        pictureIsAtTheFront = isAtTheFront
        if isImmersiveMode { soundStages.set(roomStage) }
    }

    private var roomStage: PlayerSoundStage {
        // A DEBUG comparison of anchors keeps the anchor it asked for.
        guard pictureIsAtTheFront || RoomSoundAnchor.current != .front else { return .ahead }
        return roomSceneID.map { .room(sceneID: $0) } ?? .front
    }

    /// A room scene appeared (or went away, with nil). While immersive, the
    /// sound moves to that scene at once; on leaving it returns to the window.
    func setRoomScene(_ sceneID: String?) {
        guard sceneID != roomSceneID else { return }
        roomSceneID = sceneID
        roomSceneLookupExhausted = false
        if isImmersiveMode { configureForImmersive() }
    }

    /// Only the room that registered the scene may clear it: a replaced room
    /// can disappear after its successor appeared.
    func releaseRoomScene(_ sceneID: String) {
        guard roomSceneID == sceneID else { return }
        setRoomScene(nil)
    }

    #if os(visionOS)
    /// Called by a room view as it appears. The immersive scene is usually
    /// connected by then; a few short retries cover a late connection.
    /// Returns the scene registered, for `releaseRoomScene`.
    func attachConnectedRoomScene(lookup: @escaping @MainActor () -> String? = RoomAudioScene.connectedIdentifier)
        async -> String? {
        for attempt in 0..<RoomAudioScene.lookupAttempts {
            // A room that already disappeared cancelled this lookup: its
            // scene must not outlive it.
            guard !Task.isCancelled else { return nil }
            if let id = lookup() {
                setRoomScene(id)
                return id
            }
            if attempt + 1 < RoomAudioScene.lookupAttempts {
                try? await Task.sleep(for: RoomAudioScene.lookupInterval)
            }
            guard !Task.isCancelled else { return nil }
        }
        if roomSceneID == nil, !roomSceneLookupExhausted {
            roomSceneLookupExhausted = true
            if isImmersiveMode { configureForImmersive() }
        }
        return nil
    }
    #endif

    var immersivePolicy: AudioSessionPlaybackPolicy {
        roomSceneID.map { .room(sceneID: $0) } ?? .immersive
    }

    /// Room placement takes precedence while both presentations overlap.
    func setNativeExpanded(_ expanded: Bool) {
        guard expanded != isNativeExpanded else { return }
        isNativeExpanded = expanded
        if !isImmersiveMode { configureForPlayer() }
    }

    // MARK: - Configuration

    private func configureForImmersive() {
        // A nonautomatic player stage overrides the session. Use the same
        // scene for both, and don't reconfigure twice as the room connects.
        soundStages.set(roomStage)
        #if os(visionOS)
        guard roomSceneID != nil || roomSceneLookupExhausted else { return }
        #endif
        #if !os(macOS)
        configurePlayback(immersivePolicy)
        #endif

        refreshSpatialCapabilities()
    }

    private func configureForPlayer() {
        soundStages.set(.window)
        #if !os(macOS)
        configurePlayback(isNativeExpanded ? .expanded : .standard)
        #endif
    }

    // MARK: - Spatial Capability Detection

    func refreshSpatialCapabilities() {
        #if !os(macOS)
        if #available(iOS 15.0, tvOS 15.0, visionOS 1.0, *) {
            let outputs = AVAudioSession.sharedInstance().currentRoute.outputs
            isSpatialAudioAvailable = outputs.contains { $0.isSpatialAudioEnabled }
        } else {
            isSpatialAudioAvailable = false
        }
        #else
        isSpatialAudioAvailable = false
        #endif
    }

    // MARK: - Observers

    private func observeAudioRouteChanges() {
        #if !os(macOS)
        NotificationCenter.default.removeObserver(self)

        NotificationCenter.default.addObserver(
            self,
            selector: #selector(handleAudioRouteChange(_:)),
            name: AVAudioSession.routeChangeNotification,
            object: nil
        )

        if #available(iOS 15.0, tvOS 15.0, visionOS 1.0, *) {
            NotificationCenter.default.addObserver(
                self,
                selector: #selector(handleSpatialPlaybackCapabilitiesChange(_:)),
                name: AVAudioSession.spatialPlaybackCapabilitiesChangedNotification,
                object: nil
            )
        }
        #endif
    }

    @objc private func handleAudioRouteChange(_ notification: Notification) {
        // CoreAudio posts route-change notifications on an arbitrary thread; this @MainActor
        // @Observable's state must be mutated on the main actor (mirrors NetworkMonitor).
        Task { @MainActor in self.refreshSpatialCapabilities() }
    }

    @available(iOS 15.0, tvOS 15.0, visionOS 1.0, *)
    @objc private func handleSpatialPlaybackCapabilitiesChange(_ notification: Notification) {
        Task { @MainActor in self.refreshSpatialCapabilities() }
    }
}
