import Foundation

#if !os(macOS)
import AVFoundation
import os
#endif

enum AudioSessionPlaybackPolicy: Sendable, Equatable {
    case standard
    case longFormVideo
    case expanded
    case immersive
    /// A room's own screen shows the movie: the sound is anchored to the
    /// room's immersive scene (`UIScene.session.persistentIdentifier`), so it
    /// stays with the room instead of following the hidden player window.
    case room(sceneID: String)
}

/// AVKit expansion and the app room can report different stages in the
/// same main-actor turn. Retire the old request *before* the hop to the
/// FIFO, otherwise the older stage can arrive last. Engine startup is
/// awaited separately and must never be cancelled by a change of view.
@MainActor
struct SpatialStageRequests {
    private var pending: Task<Void, Never>?

    @discardableResult
    mutating func submit(_ policy: AudioSessionPlaybackPolicy,
                         apply: @escaping @MainActor (AudioSessionPlaybackPolicy) async -> Void) -> Task<Void, Never> {
        pending?.cancel()
        let request = Task(priority: .userInitiated) {
            guard !Task.isCancelled else { return }
            await apply(policy)
        }
        pending = request
        return request
    }
}

/// FIFO executor that remains serialized even when an individual transition
/// suspends. A plain actor method is reentrant at `await` points; chaining each
/// operation behind the previous task prevents standard/immersive/startup audio
/// session changes from interleaving or applying out of order.
actor AudioSessionTransitionQueue {
    private var tail: Task<Void, Never>?
    private var generation: UInt64 = 0

    func perform(_ operation: @escaping @Sendable () async -> Void) async {
        guard !Task.isCancelled else { return }
        generation &+= 1
        let operationGeneration = generation
        let previous = tail
        let current = Task {
            await previous?.value
            // A superseded player may cancel before its audio request reaches
            // the OS. Keep the FIFO link until the previous operation drains.
            guard !Task.isCancelled else { return }
            await operation()
        }
        tail = current
        await withTaskCancellationHandler {
            await current.value
        } onCancel: {
            current.cancel()
        }
        if generation == operationGeneration {
            tail = nil
        }
    }
}

/// Category changes and the legacy activation API can block even when their
/// values are unchanged. Never run that work on the player's main actor.
final class AudioSessionWorkQueue: @unchecked Sendable {
    typealias Completion = @Sendable (Result<Void, Error>) -> Void
    private let queue = DispatchQueue(label: "com.vpstudio.audio-session", qos: .userInitiated)

    func perform(_ operation: @escaping @Sendable (@escaping Completion) -> Void) async throws {
        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            queue.async {
                operation { continuation.resume(with: $0) }
            }
        }
    }
}

enum AudioSessionActivationError: LocalizedError {
    case notActivated

    var errorDescription: String? { "The audio session did not activate." }
}

enum AudioSessionConfigurator {
    #if !os(macOS)
    private static let logger = Logger(subsystem: "com.vpstudio", category: "audio-session")
    private static let transitionQueue = AudioSessionTransitionQueue()
    private static let workQueue = AudioSessionWorkQueue()
    @MainActor private static var stages = SpatialStageRequests()

    @MainActor
    static func configurePlaybackAsync(policy: AudioSessionPlaybackPolicy) {
        stages.submit(policy) { stage in
            await applyPlaybackPolicy(stage, failureContext: "Audio-session transition")
        }
    }

    /// Awaited activation used right before engine startup. KSPlayer's
    /// `AudioRendererPlayer` (and any AV audio unit) needs the session already
    /// active when the engine's audio renderer is created; the fire-and-forget
    /// variant races that startup and can leave the render clock without an
    /// active route on device, freezing playback at 0:00. Best-effort: the
    /// caller proceeds even if activation throws, because the synchronizer
    /// timebase still advances — but awaiting removes the race in the common case.
    static func activatePlaybackForStartup(policy: AudioSessionPlaybackPolicy) async {
        await applyPlaybackPolicy(policy, failureContext: "Startup audio-session activation")
    }

    private static func applyPlaybackPolicy(
        _ policy: AudioSessionPlaybackPolicy,
        failureContext: String
    ) async {
        await transitionQueue.perform {
            do {
                try await configurePlayback(policy: policy)
                logger.debug("Audio-session transition completed")
            } catch {
                let reason = IndexerLogSanitizer.redactedErrorMessage(error)
                logger.error("\(failureContext, privacy: .public) failed: \(reason, privacy: .private)")
            }
        }
    }

    static func activationResult(activated: Bool, error: Error?) -> Result<Void, Error> {
        if let error { return .failure(error) }
        return activated ? .success(()) : .failure(AudioSessionActivationError.notActivated)
    }

    private static func configurePlayback(policy: AudioSessionPlaybackPolicy) async throws {
        try await workQueue.perform { complete in
            do {
                let session = AVAudioSession.sharedInstance()

                switch policy {
                case .standard:
                    try session.setCategory(.playback, mode: .moviePlayback)
                case .longFormVideo, .expanded, .immersive, .room:
                    try session.setCategory(
                        .playback,
                        mode: .moviePlayback,
                        policy: .longFormVideo,
                        options: []
                    )
                }

                if #available(iOS 15.0, tvOS 15.0, visionOS 1.0, *) {
                    do {
                        try session.setSupportsMultichannelContent(true)
                    } catch {
                        logger.debug("Route declined multichannel content; continuing activation")
                    }
                }

                #if os(visionOS)
                // Automatic players inherit this stage. In a room both engines
                // explicitly target this same scene (see PlayerSoundStage).
                do {
                    switch policy {
                    case .room(let sceneID):
                        // The session's stage alone left the sound with the
                        // app's window on the headset, so each player is also
                        // told directly (PlayerSoundStage). Keep the two in
                        // step: the front of the space unless a DEBUG build
                        // is trying the room's own scene (RoomSoundAnchor).
                        if RoomSoundAnchor.current == .scene {
                            do {
                                try session.setIntendedSpatialExperience(
                                    .headTracked(soundStageSize: .large, anchoringStrategy: .scene(identifier: sceneID))
                                )
                                break
                            } catch {
                                logger.debug("Room scene anchoring declined; anchoring to the front of the space")
                            }
                        }
                        try session.setIntendedSpatialExperience(
                            .headTracked(soundStageSize: .large, anchoringStrategy: .front)
                        )
                    case .immersive:
                        try session.setIntendedSpatialExperience(
                            .headTracked(soundStageSize: .large, anchoringStrategy: .front)
                        )
                    case .expanded:
                        // AVKit, not our room, owns the screen's location.
                        try session.setIntendedSpatialExperience(
                            .headTracked(soundStageSize: .large, anchoringStrategy: .automatic)
                        )
                    case .standard:
                        try session.setIntendedSpatialExperience(
                            .headTracked(soundStageSize: .automatic, anchoringStrategy: .automatic)
                        )
                    case .longFormVideo:
                        // A new episode can start inside the existing space.
                        break
                    }
                } catch {
                    logger.debug("Route declined the requested spatial stage; continuing activation")
                }
                #else
                if policy == .immersive {
                    let maxChannels = session.maximumOutputNumberOfChannels
                    if maxChannels > 2 {
                        try? session.setPreferredOutputNumberOfChannels(maxChannels)
                    }
                }
                #endif

                if #available(iOS 27.0, tvOS 27.0, visionOS 27.0, *) {
                    logger.debug("Audio-session activation uses asynchronous API")
                    session.activate(options: []) { activated, error in
                        complete(activationResult(activated: activated, error: error))
                    }
                } else {
                    logger.debug("Audio-session activation uses background synchronous API")
                    try session.setActive(true)
                    complete(.success(()))
                }
            } catch {
                complete(.failure(error))
            }
        }
    }
    #else
    static func configurePlaybackAsync(policy: AudioSessionPlaybackPolicy) {}
    static func activatePlaybackForStartup(policy: AudioSessionPlaybackPolicy) async {}
    #endif
}
