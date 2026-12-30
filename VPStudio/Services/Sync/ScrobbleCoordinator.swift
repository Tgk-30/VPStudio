import Foundation

/// Synchronous admission plus asynchronous draining for authenticated Trakt
/// mutations. Closing admission and acquiring a permit share one lock, so a
/// request is unambiguously either admitted before revocation (and drained) or
/// rejected after it; an actor-hop timing window cannot admit it in between.
final class TraktSessionLifecycleGate: @unchecked Sendable {
    final class Permit: @unchecked Sendable {
        private let lock = NSLock()
        private var releaseAction: (@Sendable () -> Void)?

        fileprivate init(releaseAction: @escaping @Sendable () -> Void) {
            self.releaseAction = releaseAction
        }

        func release() {
            lock.lock()
            let action = releaseAction
            releaseAction = nil
            lock.unlock()
            action?()
        }

        deinit {
            release()
        }
    }

    private let lock = NSLock()
    private var admissionOpen = true
    private var activePermitCount = 0
    private var drainWaiters: [CheckedContinuation<Void, Never>] = []

    func acquirePermit() -> Permit? {
        lock.lock()
        guard admissionOpen else {
            lock.unlock()
            return nil
        }
        activePermitCount += 1
        lock.unlock()

        return Permit { [weak self] in
            self?.releasePermit()
        }
    }

    func closeAdmission() {
        lock.lock()
        admissionOpen = false
        lock.unlock()
    }

    @discardableResult
    func openAdmission() -> Bool {
        lock.lock()
        defer { lock.unlock() }
        guard activePermitCount == 0 else { return false }
        admissionOpen = true
        return true
    }

    var isAdmissionOpen: Bool {
        lock.lock()
        defer { lock.unlock() }
        return admissionOpen
    }

    func waitForDrain() async {
        await withCheckedContinuation { continuation in
            lock.lock()
            if activePermitCount == 0 {
                lock.unlock()
                continuation.resume()
            } else {
                drainWaiters.append(continuation)
                lock.unlock()
            }
        }
    }

    private func releasePermit() {
        let waiters: [CheckedContinuation<Void, Never>]
        lock.lock()
        activePermitCount = max(0, activePermitCount - 1)
        if activePermitCount == 0 {
            waiters = drainWaiters
            drainWaiters.removeAll(keepingCapacity: false)
        } else {
            waiters = []
        }
        lock.unlock()

        for waiter in waiters {
            waiter.resume()
        }
    }
}

/// Coordinates Trakt scrobbling during playback.
///
/// Call `startPlayback`, `pausePlayback`, `resumePlayback`, and `stopPlayback`
/// from PlayerView at the appropriate lifecycle moments. The coordinator reads
/// the user's sync preferences and only scrobbles when enabled.
actor ScrobbleCoordinator {
    private struct PlaybackIdentity: Equatable, Sendable {
        let mediaId: String
        let mediaType: MediaType
        let episodeId: String?
    }

    private struct TraktRuntimeConfiguration: Equatable, Sendable {
        let clientId: String
        let clientSecret: String
        let accessToken: String
        let refreshToken: String?
    }

    private let settingsManager: SettingsManager
    private let secretStore: any SecretStore
    private let session: URLSession?
    private let authorizationGate: @MainActor @Sendable () -> Bool
    private let lifecycleGate: TraktSessionLifecycleGate

    private var traktService: TraktSyncService?
    private var traktConfiguration: TraktRuntimeConfiguration?
    /// Rejects refresh callbacks from a service that was replaced or explicitly
    /// disconnected while its refresh request was still in flight.
    private var traktSessionGeneration: UInt64 = 0
    private var playbackGeneration: UInt64 = 0
    private var activeMediaId: String?
    private var activeMediaType: MediaType?
    private var activeEpisodeId: String?
    private var remoteScrobble: (identity: PlaybackIdentity, percent: Double)?
    private var activeTokenPersistenceCount = 0
    private var tokenPersistenceDrainWaiters: [CheckedContinuation<Void, Never>] = []
    private(set) var lastErrorMessage: String?

    init(
        settingsManager: SettingsManager,
        secretStore: any SecretStore,
        session: URLSession? = nil,
        authorizationGate: @escaping @MainActor @Sendable () -> Bool = { true },
        lifecycleGate: TraktSessionLifecycleGate = .init()
    ) {
        self.settingsManager = settingsManager
        self.secretStore = secretStore
        self.session = session
        self.authorizationGate = authorizationGate
        self.lifecycleGate = lifecycleGate
    }

    /// Call when playback begins for a media item.
    func startPlayback(
        mediaId: String,
        mediaType: MediaType,
        progress: Double,
        episodeId: String? = nil
    ) async {
        let scrobbleSyncID = Self.normalizedScrobbleSyncID(from: mediaId, mediaType: mediaType)
        playbackGeneration &+= 1
        let generation = playbackGeneration
        let next = scrobbleSyncID.map {
            PlaybackIdentity(mediaId: $0, mediaType: mediaType, episodeId: episodeId)
        }
        lastErrorMessage = nil
        activeMediaId = next?.mediaId
        activeMediaType = next?.mediaType
        activeEpisodeId = next?.episodeId

        // Normally the player already stopped at the outgoing playhead. If it
        // didn't, consume the last sample once, even for an untrackable successor.
        if let prior = remoteScrobble, prior.identity != next {
            remoteScrobble = nil
            if prior.percent > 0 {
                await finishPlayback(prior.identity, percent: prior.percent, shouldStopRemote: true, generation: generation)
                guard playbackGeneration == generation else { return }
            }
        }
        guard let identity = next else { return }

        guard await isTraktScrobbleEnabled() else { return }
        guard isCurrentPlayback(generation: generation, identity: identity) else { return }
        guard let service = await traktServiceIfAvailable() else { return }
        guard isCurrentPlayback(generation: generation, identity: identity) else { return }
        let serviceGeneration = traktSessionGeneration
        let normalizedProgress = normalizedScrobbleProgress(progress)

        guard let permit = lifecycleGate.acquirePermit() else { return }
        do {
            defer { permit.release() }
            try await service.startScrobble(
                imdbId: identity.mediaId,
                type: identity.mediaType,
                progress: normalizedProgress,
                episodeId: identity.episodeId
            )
            let isCurrentSession = await isCurrentTraktSession(generation: serviceGeneration)
            guard isCurrentSession,
                  isCurrentPlayback(generation: generation, identity: identity) else {
                // A superseded start may have reached Trakt after the replacement. Stop the
                // exact stale identity rather than allowing it to become the remote active item.
                if isCurrentSession {
                    try? await service.stopScrobble(
                        imdbId: identity.mediaId,
                        type: identity.mediaType,
                        progress: normalizedProgress,
                        episodeId: identity.episodeId
                    )
                }
                return
            }
            remoteScrobble = (identity, normalizedProgress)
        } catch {
            guard await isCurrentTraktSession(generation: serviceGeneration),
                  isCurrentPlayback(generation: generation, identity: identity) else { return }
            recordError(error, operation: "Trakt start scrobble failed")
        }
    }

    /// Call when playback is paused.
    func pausePlayback(progress: Double) async {
        guard let identity = remoteScrobble?.identity else { return }
        let generation = playbackGeneration
        let normalizedProgress = normalizedScrobbleProgress(progress)
        remoteScrobble?.percent = normalizedProgress
        guard let service = await traktServiceIfAvailable() else { return }
        guard isCurrentPlayback(generation: generation, identity: identity),
              remoteScrobble?.identity == identity else { return }
        let serviceGeneration = traktSessionGeneration

        guard let permit = lifecycleGate.acquirePermit() else { return }
        do {
            defer { permit.release() }
            try await service.pauseScrobble(
                imdbId: identity.mediaId,
                type: identity.mediaType,
                progress: normalizedProgress,
                episodeId: identity.episodeId
            )
        } catch {
            guard await isCurrentTraktSession(generation: serviceGeneration),
                  isCurrentPlayback(generation: generation, identity: identity) else { return }
            recordError(error, operation: "Trakt pause scrobble failed")
        }
    }

    /// Call when playback resumes from pause.
    func resumePlayback(progress: Double) async {
        guard let identity = remoteScrobble?.identity else { return }
        let generation = playbackGeneration
        let normalizedProgress = normalizedScrobbleProgress(progress)
        remoteScrobble?.percent = normalizedProgress
        guard let service = await traktServiceIfAvailable() else { return }
        guard isCurrentPlayback(generation: generation, identity: identity),
              remoteScrobble?.identity == identity else { return }
        let serviceGeneration = traktSessionGeneration

        guard let permit = lifecycleGate.acquirePermit() else { return }
        do {
            defer { permit.release() }
            try await service.startScrobble(
                imdbId: identity.mediaId,
                type: identity.mediaType,
                progress: normalizedProgress,
                episodeId: identity.episodeId
            )
        } catch {
            guard await isCurrentTraktSession(generation: serviceGeneration),
                  isCurrentPlayback(generation: generation, identity: identity) else { return }
            recordError(error, operation: "Trakt resume scrobble failed")
        }
    }

    /// Call when playback ends (user closes player or video finishes).
    func stopPlayback(progress: Double) async {
        guard let mediaId = activeMediaId, let mediaType = activeMediaType else { return }
        let episodeId = activeEpisodeId
        let identity = PlaybackIdentity(mediaId: mediaId, mediaType: mediaType, episodeId: episodeId)
        let shouldStopRemote = remoteScrobble?.identity == identity
        playbackGeneration &+= 1
        let generation = playbackGeneration
        activeMediaId = nil
        activeMediaType = nil
        activeEpisodeId = nil
        if shouldStopRemote { remoteScrobble = nil }
        await finishPlayback(identity, percent: normalizedScrobbleProgress(progress),
                             shouldStopRemote: shouldStopRemote, generation: generation)
    }

    private func finishPlayback(_ identity: PlaybackIdentity, percent normalizedProgress: Double,
                                shouldStopRemote: Bool, generation: UInt64) async {
        let mediaId = identity.mediaId
        let mediaType = identity.mediaType
        let episodeId = identity.episodeId
        let service = await traktServiceIfAvailable()
        let serviceGeneration = traktSessionGeneration

        if shouldStopRemote, let service {
            guard let permit = lifecycleGate.acquirePermit() else { return }
            do {
                defer { permit.release() }
                try await service.stopScrobble(
                    imdbId: mediaId,
                    type: mediaType,
                    progress: normalizedProgress,
                    episodeId: episodeId
                )
            } catch {
                if await isCurrentTraktSession(generation: serviceGeneration),
                   playbackGeneration == generation {
                    recordError(error, operation: "Trakt stop scrobble failed")
                }
            }
        }

        // Also add to history if enabled and progress is meaningful (>80%)
        if normalizedProgress > 80,
           await isCurrentTraktSession(generation: serviceGeneration),
           await isTraktHistoryEnabled(),
           await isCurrentTraktSession(generation: serviceGeneration),
           let service {
            guard let permit = lifecycleGate.acquirePermit() else { return }
            do {
                defer { permit.release() }
                try await service.addToHistory(
                    imdbId: mediaId,
                    type: mediaType,
                    episodeId: episodeId
                )
            } catch {
                if await isCurrentTraktSession(generation: serviceGeneration),
                   playbackGeneration == generation {
                    recordError(error, operation: "Trakt history sync failed")
                }
            }
        }
    }

    func invalidateTraktSession() async {
        lifecycleGate.closeAdmission()
        traktSessionGeneration &+= 1
        playbackGeneration &+= 1
        let invalidatedService = traktService
        traktService = nil
        traktConfiguration = nil
        activeMediaId = nil
        activeMediaType = nil
        activeEpisodeId = nil
        remoteScrobble = nil
        lastErrorMessage = nil

        // Clear bearer authority held by a captured service and prevent an
        // in-flight refresh from restoring it after this boundary.
        await invalidatedService?.invalidateSession()
        await waitForTokenPersistenceToDrain()
        await lifecycleGate.waitForDrain()
    }

    // MARK: - Private

    private func isTraktScrobbleEnabled() async -> Bool {
        (try? await settingsManager.getBool(key: SettingsKeys.traktAutoScrobble, default: false)) ?? false
    }

    private func isCurrentPlayback(generation: UInt64, identity: PlaybackIdentity) -> Bool {
        generation == playbackGeneration
            && activeMediaId == identity.mediaId
            && activeMediaType == identity.mediaType
            && activeEpisodeId == identity.episodeId
    }

    private func isTraktHistoryEnabled() async -> Bool {
        // Never set is on. If it can't be read, the film is not added to the history from here. With Auto-Scrobble
        // on, the stop above has gone out all the same, and Trakt marks a finished film by it. The next sync adds
        // the film if the app counts it as seen, which is from 90 percent.
        (try? await settingsManager.getBool(key: SettingsKeys.traktSyncHistory, default: true)) ?? false
    }

    private func normalizedScrobbleProgress(_ progress: Double) -> Double {
        // PlayerView and Trakt both use percentages, including the first 1%.
        progress.isFinite ? min(max(progress, 0), 100) : 0
    }

    private static func normalizedScrobbleSyncID(from mediaId: String, mediaType: MediaType) -> String? {
        if let imdbID = IMDbIdentifierPolicy.appScopedID(in: mediaId) {
            return imdbID
        }
        if let tmdbID = MetadataProviderIdentifierPolicy.tmdbID(from: mediaId) {
            return "\(mediaType.rawValue)-tmdb-\(tmdbID)"
        }
        return nil
    }

    private func traktServiceIfAvailable() async -> TraktSyncService? {
        guard lifecycleGate.isAdmissionOpen else {
            await invalidateTraktSession()
            return nil
        }
        guard await authorizationGate() else {
            await invalidateTraktSession()
            return nil
        }
        guard let configuration = await currentTraktConfiguration() else {
            await invalidateTraktSession()
            return nil
        }
        guard lifecycleGate.isAdmissionOpen, await authorizationGate() else {
            await invalidateTraktSession()
            return nil
        }

        if let service = traktService,
           traktConfiguration == configuration {
            return service
        }

        traktSessionGeneration &+= 1
        let serviceGeneration = traktSessionGeneration
        let service = TraktSyncService(
            clientId: configuration.clientId,
            clientSecret: configuration.clientSecret,
            session: session,
            onTokensRefreshed: { [weak self] access, refresh in
                guard let self else { return }
                await self.persistRefreshedTraktTokens(
                    access: access,
                    refresh: refresh,
                    expectedGeneration: serviceGeneration
                )
            }
        )

        await service.setTokens(access: configuration.accessToken, refresh: configuration.refreshToken)
        guard lifecycleGate.isAdmissionOpen, await authorizationGate() else {
            await service.invalidateSession()
            return nil
        }
        traktService = service
        traktConfiguration = configuration
        return service
    }

    private func currentTraktConfiguration() async -> TraktRuntimeConfiguration? {
        let userClientId = try? await settingsManager.getString(key: SettingsKeys.traktClientId)
        let userClientSecret = try? await settingsManager.getString(key: SettingsKeys.traktClientSecret)
        guard let credentials = TraktDefaults.resolvedCredentials(
            userClientId: userClientId,
            userClientSecret: userClientSecret
        ) else { return nil }

        guard let tokenPair = try? await settingsManager.getTraktTokenPair(),
              let storedAccessToken = tokenPair.accessToken else {
            return nil
        }
        let accessToken = storedAccessToken.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !accessToken.isEmpty else { return nil }

        let refreshToken = tokenPair.refreshToken?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let resolvedRefreshToken = refreshToken?.isEmpty == false ? refreshToken : nil

        return TraktRuntimeConfiguration(
            clientId: credentials.clientId,
            clientSecret: credentials.clientSecret,
            accessToken: accessToken,
            refreshToken: resolvedRefreshToken
        )
    }

    private func persistRefreshedTraktTokens(
        access: String,
        refresh: String?,
        expectedGeneration: UInt64
    ) async {
        guard lifecycleGate.isAdmissionOpen,
              await authorizationGate(),
              expectedGeneration == traktSessionGeneration,
              traktService != nil,
              traktConfiguration != nil else {
            return
        }
        activeTokenPersistenceCount += 1
        defer { releaseTokenPersistencePermit() }

        do {
            try await settingsManager.setRefreshedTraktTokenPair(
                accessToken: access,
                replacementRefreshToken: refresh
            )
        } catch {
            guard lifecycleGate.isAdmissionOpen,
                  await authorizationGate(),
                  expectedGeneration == traktSessionGeneration,
                  traktService != nil,
                  traktConfiguration != nil else {
                return
            }
            recordError(error, operation: "Trakt token refresh persistence failed")
        }
    }

    private func isCurrentTraktSession(generation: UInt64) async -> Bool {
        guard generation == traktSessionGeneration,
              traktService != nil,
              traktConfiguration != nil,
              lifecycleGate.isAdmissionOpen else {
            return false
        }
        guard await authorizationGate() else { return false }
        return generation == traktSessionGeneration
            && traktService != nil
            && traktConfiguration != nil
            && lifecycleGate.isAdmissionOpen
    }

    private func waitForTokenPersistenceToDrain() async {
        guard activeTokenPersistenceCount > 0 else { return }
        await withCheckedContinuation { continuation in
            tokenPersistenceDrainWaiters.append(continuation)
        }
    }

    private func releaseTokenPersistencePermit() {
        activeTokenPersistenceCount = max(0, activeTokenPersistenceCount - 1)
        guard activeTokenPersistenceCount == 0, !tokenPersistenceDrainWaiters.isEmpty else { return }
        let waiters = tokenPersistenceDrainWaiters
        tokenPersistenceDrainWaiters.removeAll(keepingCapacity: false)
        for waiter in waiters {
            waiter.resume()
        }
    }

    static func sanitizedErrorMessage(operation: String, error: Error) -> String {
        "\(operation): \(IndexerLogSanitizer.displayMessage(for: error))"
    }

    private func recordError(_ error: Error, operation: String) {
        lastErrorMessage = Self.sanitizedErrorMessage(operation: operation, error: error)
    }
}
