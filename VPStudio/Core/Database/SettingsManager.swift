import Foundation

struct SetupPlaybackDefaults: Sendable, Equatable {
    let quality: VideoQuality
    let sourcePreset: SourceFilterPreset
    let subtitleLanguages: String?

    struct Edits: Sendable, Equatable {
        var quality: VideoQuality?
        var sourcePreset: SourceFilterPreset?
        var subtitleLanguage: String?

        var isEmpty: Bool { quality == nil && sourcePreset == nil && subtitleLanguage == nil }
    }

    func edits(quality draftQuality: VideoQuality, sourcePreset draftPreset: SourceFilterPreset,
               subtitleLanguage: String?) -> Edits {
        .init(quality: draftQuality == quality ? nil : draftQuality,
              sourcePreset: draftPreset == sourcePreset ? nil : draftPreset,
              subtitleLanguage: subtitleLanguage == subtitleLanguages ? nil : subtitleLanguage)
    }
}

struct TraktTokenPair: Codable, Equatable, Sendable {
    let accessToken: String?
    let refreshToken: String?

    var isConnected: Bool {
        accessToken?.isEmpty == false
    }
}

enum TraktTokenPairStoragePolicy {
    nonisolated static let secretKey = "settings.trakt_token_pair.v1"
}

enum SettingsManagerError: LocalizedError, Equatable {
    case invalidTraktTokenBundle
    case traktRefreshTokenRequiresAccessToken
    case traktTokenPairRequiresAtomicUpdate

    var errorDescription: String? {
        switch self {
        case .invalidTraktTokenBundle:
            return "The stored Trakt session is invalid. Disconnect and sign in again."
        case .traktRefreshTokenRequiresAccessToken:
            return "A Trakt refresh token cannot be stored without an access token."
        case .traktTokenPairRequiresAtomicUpdate:
            return "Trakt access and refresh tokens must be stored together."
        }
    }
}

enum SavedCaptionPreferenceRead {
    struct Snapshot: Sendable {
        let revision: UInt64
        let pendingWrite: Task<Void, Error>?
    }

    static func read<Value: Sendable>(
        requiresSuccessfulWrite: Bool,
        snapshot: () -> Snapshot,
        load: () async throws -> Value,
        isolation: isolated (any Actor)? = #isolation
    ) async throws -> Value {
        while true {
            try Task.checkCancellation()
            let started = snapshot()
            let completion = await started.pendingWrite?.result
            try Task.checkCancellation()
            guard started.revision == snapshot().revision else { continue }
            if requiresSuccessfulWrite, let completion { try completion.get() }

            let stored: Result<Value, Error>
            do { stored = .success(try await load()) }
            catch { stored = .failure(error) }
            try Task.checkCancellation()
            // A save can be admitted while either the previous write or the
            // database snapshot is suspended. Neither stale values nor stale
            // failure notices should win after a newer edit.
            guard started.revision == snapshot().revision else { continue }
            return try stored.get()
        }
    }
}

actor SettingsManager {
    private let database: DatabaseManager
    private let secretStore: any SecretStore
    private let mutationGate: DataMutationGate?
    private let mutationGeneration: UInt64?
    private let secretKeys: Set<String> = [
        SettingsKeys.omdbApiKey,
        SettingsKeys.tmdbApiKey,
        SettingsKeys.openSubtitlesApiKey,
        SettingsKeys.openAIApiKey,
        SettingsKeys.anthropicApiKey,
        SettingsKeys.openRouterApiKey,
        SettingsKeys.mistralApiKey,
        SettingsKeys.minimaxApiKey,
        SettingsKeys.traktClientId,
        SettingsKeys.traktClientSecret,
        SettingsKeys.traktAccessToken,
        SettingsKeys.traktRefreshToken,
        SettingsKeys.simklClientId,
        SettingsKeys.simklAccessToken,
        SettingsKeys.simklRefreshToken,
        SettingsKeys.geminiApiKey,
        SettingsKeys.yawfStreamUsername,
        SettingsKeys.yawfStreamPassword,
        SettingsKeys.yawfStreamSavedSession,
    ]

    private var migratingKeys: Set<String> = []
    private var playerTitlePreferenceWrite: Task<Void, Error>?
    private var playerSubtitleSizeWrite: Task<Void, Error>?
    private var playerSubtitleSizeWriteGeneration: UInt64 = 0
    private var subtitleAppearanceWrite: Task<Void, Error>?
    private var subtitleAppearanceWriteGeneration: UInt64 = 0
    private var subtitleAppearancePending: (value: SubtitleTextAppearance, respectsGuestMode: Bool)?
    private var playerSubtitleTimingWrite: Task<Bool, Error>?
    private var sourceFilterWrite: Task<Void, Error>?
    private var sourceFilterWriteOptions: SourceFilterOptions?
    private var sourceFilterWriteGeneration: UInt64 = 0

    init(
        database: DatabaseManager,
        secretStore: any SecretStore,
        mutationGate: DataMutationGate? = nil,
        mutationGeneration: UInt64? = nil
    ) {
        self.database = database
        self.secretStore = secretStore
        self.mutationGate = mutationGate
        self.mutationGeneration = mutationGeneration
    }

    func getValue(forKey key: String) async throws -> String? {
        if key == SettingsKeys.traktAccessToken {
            return try await getTraktTokenPair().accessToken
        }
        if key == SettingsKeys.traktRefreshToken {
            return try await getTraktTokenPair().refreshToken
        }
        return try await getStoredValue(forKey: key)
    }

    func sourceFilterOptions() async throws -> SourceFilterOptions {
        .fromStorage(try await readAfterSourceFilterSave(includingRanking: false))
    }

    func playerSourcePreferences() async throws -> PlayerSourcePreferences {
        let values = try await readAfterSourceFilterSave(includingRanking: true)
        return .init(filters: .fromStorage(values),
            quality: values[SettingsKeys.preferredQuality].flatMap(VideoQuality.init(rawValue:)) ?? .hd1080p,
            preferCached: Self.storedBool(values[SettingsKeys.preferCachedStreams], default: true),
            preferAtmos: Self.storedBool(values[SettingsKeys.preferAtmosAudio], default: true),
            hdr: values[SettingsKeys.preferredHDRFormat].flatMap(HDRPreference.init(rawValue:)) ?? .auto)
    }

    func windowedSourceCommitSettings(includingLimits: Bool) async throws -> PlayerSourceChoicePolicy.WindowedCommitSettings {
        guard includingLimits else {
            // A managed download is not subject to the online limit write.
            return .init(mode: .resolved(try await getString(key: SettingsKeys.playerPlaybackMode)), limits: nil)
        }
        let values = try await readAfterSourceFilterSave(includingRanking: false, includingPlaybackMode: true)
        return .init(mode: .resolved(values[SettingsKeys.playerPlaybackMode]), limits: .fromStorage(values))
    }

    private func readAfterSourceFilterSave(includingRanking: Bool, includingPlaybackMode: Bool = false) async throws -> [String: String] {
        while true {
            try Task.checkCancellation()
            let generation = sourceFilterWriteGeneration
            do {
                try await sourceFilterWrite?.value
                guard generation == sourceFilterWriteGeneration else { continue }
                let values = try await database.sourceFilterSettings(includingRanking: includingRanking,
                    includingPlaybackMode: includingPlaybackMode)
                try Task.checkCancellation()
                guard generation == sourceFilterWriteGeneration else { continue }
                return values
            } catch {
                try Task.checkCancellation()
                guard generation == sourceFilterWriteGeneration else { continue }
                throw error
            }
        }
    }

    func setupPlaybackDefaults() async throws -> SetupPlaybackDefaults {
        try await database.readSetupPlaybackDefaults()
    }

    func saveSetupPlaybackDefaults(_ edits: SetupPlaybackDefaults.Edits) async throws {
        guard !edits.isEmpty else { return }
        try await withMutationPermit {
            try Task.checkCancellation()
            try await self.database.applySetupPlaybackDefaults(edits)
        }
    }

    func allowsAutomaticEpisodeAdvance(scope: PlaybackSessionScope) async throws -> Bool {
        while true {
            try Task.checkCancellation()
            let generation = sourceFilterWriteGeneration
            // A downloads-only session cannot fetch a remote media source.
            // All other sessions must wait for pending source-limit writes.
            if scope != .downloadsOnly {
                do { try await sourceFilterWrite?.value }
                catch {
                    try Task.checkCancellation()
                    guard generation == sourceFilterWriteGeneration else { continue }
                    throw error
                }
            }
            let saved = try await database.automaticEpisodeAdvanceSettings()
            try Task.checkCancellation()
            guard scope == .downloadsOnly || generation == sourceFilterWriteGeneration else { continue }
            return Self.storedBool(saved[SettingsKeys.autoPlayNext], default: true)
                && (scope == .downloadsOnly || !Self.storedBool(saved[SettingsKeys.dataSaverEnabled], default: false))
        }
    }

    private func postAutomaticEpisodeAdvanceRestriction(_ restriction: AutomaticEpisodeAdvanceRestriction) async {
        await MainActor.run {
            NotificationCenter.default.post(name: .automaticEpisodeAdvanceRestricted, object: self,
                userInfo: ["restriction": restriction])
        }
    }

    func environmentPlaybackDefaults() async throws -> EnvironmentPlaybackDefaults {
        try await database.environmentPlaybackDefaults()
    }

    func savePlayerDimForOwner(_ enabled: Bool) async throws -> Bool {
        try await withMutationPermit {
            try Task.checkCancellation()
            return try await self.database.savePlayerDimForOwner(enabled)
        }
    }

    func recentSearchHistorySnapshot() async throws -> RecentSearchHistorySnapshot {
        try await database.recentSearchHistorySnapshot()
    }

    func playbackTrackingAuthority() async throws -> PlaybackTrackingAuthority? {
        try await database.playbackTrackingAuthority()
    }

    func saveRecentSearchHistory(_ json: String, authority: String?) async throws -> Bool {
        try await withMutationPermit {
            try Task.checkCancellation()
            return try await self.database.saveRecentSearchHistory(json, authority: authority)
        }
    }

    func saveEnvironmentPlaybackStart(_ start: EnvironmentPlaybackStart) async throws -> EnvironmentPlaybackDefaults {
        try await withMutationPermit {
            try Task.checkCancellation()
            return try await self.database.saveEnvironmentPlaybackStart(start)
        }
    }

    func saveSourceFilterOptions(_ options: SourceFilterOptions) async throws {
        sourceFilterWriteGeneration &+= 1
        let generation = sourceFilterWriteGeneration
        sourceFilterWriteOptions = options
        let previous = sourceFilterWrite
        let write = Task {
            try? await previous?.value
            try await self.withMutationPermit {
                try await self.database.saveSourceFilterSettings(options)
            }
        }
        sourceFilterWrite = write
        try await write.value
        guard generation == sourceFilterWriteGeneration else { return }
        await MainActor.run {
            NotificationCenter.default.post(name: .sourceFilterOptionsDidChange, object: self)
        }
        if generation == sourceFilterWriteGeneration, options.dataSaverEnabled {
            await postAutomaticEpisodeAdvanceRestriction(.streaming)
        }
    }

    func retryFailedSourceFilterSave(revision: UInt64? = nil) async throws {
        let generation = sourceFilterWriteGeneration
        guard revision == nil || revision == generation,
              let previous = sourceFilterWrite, let options = sourceFilterWriteOptions,
              case .failure = await previous.result,
              generation == sourceFilterWriteGeneration, !Task.isCancelled else { return }
        try await saveSourceFilterOptions(options)
    }

    func hasFailedSourceFilterSave() async -> Bool {
        await failedSourceFilterSaveRevision() != nil
    }

    func failedSourceFilterSaveRevision() async -> UInt64? {
        let generation = sourceFilterWriteGeneration
        guard let write = sourceFilterWrite, case .failure = await write.result,
              generation == sourceFilterWriteGeneration, !Task.isCancelled else { return nil }
        return generation
    }

    @discardableResult
    func discardFailedSourceFilterSave(revision: UInt64) async -> Bool {
        guard revision == sourceFilterWriteGeneration, let write = sourceFilterWrite,
              case .failure = await write.result, revision == sourceFilterWriteGeneration,
              !Task.isCancelled else { return false }
        // Retire only the failed edit. The last committed values already
        // live in SQLite; do not replay the draft or write any defaults.
        sourceFilterWriteGeneration &+= 1
        sourceFilterWrite = nil
        sourceFilterWriteOptions = nil
        await MainActor.run {
            NotificationCenter.default.post(name: .sourceFilterOptionsDidChange, object: self)
        }
        return true
    }

    func playerTitlePreferences(forKey key: String) async throws -> PlayerTitlePreferences {
        guard PlayerTitlePreferences.isStorageKey(key) else { return .empty }
        return try await playerTrackPreferenceSnapshot(titleKey: key).preferences
    }

    func playerTrackPreferenceSnapshot(titleKey: String?) async throws -> PlayerTitlePreferenceLoader.Snapshot {
        let key = titleKey.flatMap { PlayerTitlePreferences.isStorageKey($0) ? $0 : nil }
        if key != nil {
            // Retain the write fence for the preceding player's last tap.
            try? await playerTitlePreferenceWrite?.value
        }
        try Task.checkCancellation()
        let values = try await database.playerTrackPreferenceSettings(titleKey: key)
        try Task.checkCancellation()
        return .init(preferences: PlayerTitlePreferences.decode(key.flatMap { values[$0] }),
            audioLanguage: values[SettingsKeys.audioLanguage], subtitleLanguage: values[SettingsKeys.subtitleLanguage],
            defaults: PlaybackStartDefaults.read(values))
    }

    func playerSubtitleFontSize() async throws -> Double? {
        try await SavedCaptionPreferenceRead.read(requiresSuccessfulWrite: false, snapshot: {
            .init(revision: playerSubtitleSizeWriteGeneration, pendingWrite: playerSubtitleSizeWrite)
        }, load: {
            try await getString(key: SettingsKeys.subtitleFontSize).flatMap {
                Double($0.trimmingCharacters(in: .whitespacesAndNewlines))
            }
        })
    }

    func subtitleTextAppearance() async throws -> SubtitleTextAppearance {
        try await SavedCaptionPreferenceRead.read(requiresSuccessfulWrite: true, snapshot: {
            .init(revision: subtitleAppearanceWriteGeneration, pendingWrite: subtitleAppearanceWrite)
        }, load: {
            try await database.subtitleTextAppearanceSettings()
        })
    }

    func saveSubtitleTextAppearance(_ appearance: SubtitleTextAppearance, respectsGuestMode: Bool = false) async throws {
        subtitleAppearanceWriteGeneration &+= 1
        subtitleAppearancePending = (appearance, respectsGuestMode)
        let previous = subtitleAppearanceWrite
        let write = Task {
            try? await previous?.value
            if respectsGuestMode, try await self.getBool(key: SettingsKeys.guestModeEnabled, default: false) { return }
            try await self.withMutationPermit {
                try await self.database.saveSubtitleTextAppearanceSettings(appearance)
            }
        }
        subtitleAppearanceWrite = write
        try await write.value
    }

    func retryFailedSubtitleTextAppearanceSave() async throws {
        let generation = subtitleAppearanceWriteGeneration
        guard let write = subtitleAppearanceWrite, let pending = subtitleAppearancePending,
              case .failure = await write.result, generation == subtitleAppearanceWriteGeneration else { return }
        try await saveSubtitleTextAppearance(pending.value, respectsGuestMode: pending.respectsGuestMode)
    }

    func savePlayerSubtitleFontSize(_ fontSize: Double, respectsGuestMode: Bool = true) async throws {
        playerSubtitleSizeWriteGeneration &+= 1
        let previous = playerSubtitleSizeWrite
        let size = SubtitleSettingsPolicy.clampedFontSize(fontSize)
        let write = Task {
            try? await previous?.value
            if respectsGuestMode, try await self.getBool(key: SettingsKeys.guestModeEnabled, default: false) { return }
            try await self.setString(key: SettingsKeys.subtitleFontSize, value: String(size))
        }
        playerSubtitleSizeWrite = write
        try await write.value
    }

    func playerSubtitleTimings() async throws -> (offsets: [String: Int], defaultMilliseconds: Int) {
        _ = try? await playerSubtitleTimingWrite?.value
        let offsets = try PlayerSubtitleSyncPolicy.decodeStoredOffsets(try await getString(key: PlayerSubtitleSyncPolicy.perTitleStorageKey))
        let global = SubtitleSettingsPolicy.resolvedOffsetMilliseconds(try await getString(key: SettingsKeys.subtitleOffsetMilliseconds))
        return (offsets, global)
    }

    func savePlayerSubtitleTiming(_ milliseconds: Int, forTitleKey key: String,
                                  expectedAuthority: PlaybackTrackingAuthority? = nil) async throws -> Bool {
        let previous = playerSubtitleTimingWrite
        let write: Task<Bool, Error> = Task {
            _ = try? await previous?.value
            return try await self.withMutationPermit {
                try Task.checkCancellation()
                return try await self.database.savePlayerSubtitleTimingSettings(milliseconds, forTitleKey: key,
                                                                                expectedAuthority: expectedAuthority)
            }
        }
        playerSubtitleTimingWrite = write
        return try await write.value
    }

    func savePlayerTitlePreferences(_ preferences: PlayerTitlePreferences, forKey key: String) async throws {
        guard PlayerTitlePreferences.isStorageKey(key) else { return }
        let previous = playerTitlePreferenceWrite
        let write = Task {
            try? await previous?.value
            try await self.withMutationPermit {
                try await self.database.savePlayerTitleChoices(preferences, key: key)
            }
        }
        playerTitlePreferenceWrite = write
        try await write.value
    }

    private func getStoredValue(forKey key: String) async throws -> String? {
        guard let stored = try await database.getSetting(key: key) else { return nil }
        guard secretKeys.contains(key) else { return stored }

        if let secretKey = SecretReference.decode(stored) {
            return try await secretStore.getSecret(for: secretKey)
        }

        // Guard against actor-reentrant migration race: if another suspended
        // call is already migrating this key, return the plaintext value
        // (still valid until migration completes).
        guard !migratingKeys.contains(key) else { return stored }
        migratingKeys.insert(key)
        defer { migratingKeys.remove(key) }

        try await withMutationPermit {
            // If it fails the row still holds the only certain copy. Use it, and try again on the next read.
            _ = try? await self.saveSecret(stored, forKey: key)
        }
        return stored
    }

    func setValue(_ value: String?, forKey key: String) async throws {
        if key == SettingsKeys.traktAccessToken || key == SettingsKeys.traktRefreshToken {
            try await setLegacyCompatibleTraktTokenComponent(value, forKey: key)
            return
        }
        if key == SettingsKeys.guestModeEnabled {
            let changed = try await withMutationPermit {
                try await self.database.setGuestModeAndUpdateSearchHistoryAuthority(value)
            }
            if changed {
                await MainActor.run {
                    NotificationCenter.default.post(name: .recentSearchPrivacyDidChange, object: self)
                }
            }
            return
        }
        try await withMutationPermit {
            try await self.setValueWithoutMutationGate(value, forKey: key)
        }
        if key == SettingsKeys.autoPlayNext, !Self.storedBool(value, default: true) {
            await postAutomaticEpisodeAdvanceRestriction(.allPlayback)
        } else if key == SettingsKeys.dataSaverEnabled, Self.storedBool(value, default: false) {
            await postAutomaticEpisodeAdvanceRestriction(.streaming)
        }
        if key == SettingsKeys.playerPlaybackMode || key == SettingsKeys.externalPlayerApp {
            await MainActor.run {
                if key == SettingsKeys.playerPlaybackMode {
                    NotificationCenter.default.post(name: .playerPlaybackModeDidChange, object: self)
                }
                NotificationCenter.default.post(name: .sourcePickerRouteDidChange, object: self)
            }
        }
    }

    /// Persists access and refresh authority as one Keychain value. A process
    /// interruption can therefore leave either the previous complete session
    /// or the new complete session, never an access token from one account
    /// paired with a refresh token from another.
    func setTraktTokenPair(accessToken: String?, refreshToken: String?) async throws {
        let pair = try normalizedTraktTokenPair(
            accessToken: accessToken,
            refreshToken: refreshToken
        )
        try await persistTraktTokenPair(pair)
    }

    /// Trakt may omit a replacement refresh token on refresh. Preserve the
    /// existing refresh authority in that documented case while still
    /// committing the resulting pair through the single-value boundary.
    func setRefreshedTraktTokenPair(
        accessToken: String,
        replacementRefreshToken: String?
    ) async throws {
        let current = try await getTraktTokenPair()
        try await setTraktTokenPair(
            accessToken: accessToken,
            refreshToken: normalizedSecretValue(replacementRefreshToken) ?? current.refreshToken
        )
    }

    func getTraktTokenPair() async throws -> TraktTokenPair {
        if let encoded = try await secretStore.getSecret(for: TraktTokenPairStoragePolicy.secretKey) {
            return try decodeTraktTokenPair(encoded)
        }

        // One-time compatibility migration. Once the bundle exists it is the
        // sole authority, so stale legacy key rows can never be recombined.
        let legacyAccess = normalizedSecretValue(
            try await getStoredValue(forKey: SettingsKeys.traktAccessToken)
        )
        let legacyRefresh = normalizedSecretValue(
            try await getStoredValue(forKey: SettingsKeys.traktRefreshToken)
        )

        guard legacyAccess != nil || legacyRefresh != nil else {
            return TraktTokenPair(accessToken: nil, refreshToken: nil)
        }

        if legacyAccess == nil {
            let disconnected = TraktTokenPair(accessToken: nil, refreshToken: nil)
            try await persistTraktTokenPair(disconnected)
            return disconnected
        }

        let migrated = try normalizedTraktTokenPair(
            accessToken: legacyAccess,
            refreshToken: legacyRefresh
        )
        try await persistTraktTokenPair(migrated)
        return migrated
    }

    private func setLegacyCompatibleTraktTokenComponent(
        _ value: String?,
        forKey key: String
    ) async throws {
        let current = try await getTraktTokenPair()
        if key == SettingsKeys.traktAccessToken {
            // Updating or clearing access authority always drops the old
            // refresh token. This keeps older two-call clients fail-closed if
            // they terminate before writing the matching refresh token.
            try await setTraktTokenPair(accessToken: value, refreshToken: nil)
            return
        }

        guard normalizedSecretValue(value) == nil else {
            throw SettingsManagerError.traktTokenPairRequiresAtomicUpdate
        }

        try await setTraktTokenPair(
            accessToken: current.accessToken,
            refreshToken: nil
        )
    }

    private func normalizedTraktTokenPair(
        accessToken: String?,
        refreshToken: String?
    ) throws -> TraktTokenPair {
        let access = normalizedSecretValue(accessToken)
        let refresh = normalizedSecretValue(refreshToken)
        guard access != nil || refresh == nil else {
            throw SettingsManagerError.traktRefreshTokenRequiresAccessToken
        }
        return TraktTokenPair(accessToken: access, refreshToken: refresh)
    }

    private func decodeTraktTokenPair(_ encoded: String) throws -> TraktTokenPair {
        guard let data = encoded.data(using: .utf8),
              let decoded = try? JSONDecoder().decode(TraktTokenPair.self, from: data) else {
            throw SettingsManagerError.invalidTraktTokenBundle
        }
        do {
            return try normalizedTraktTokenPair(
                accessToken: decoded.accessToken,
                refreshToken: decoded.refreshToken
            )
        } catch {
            throw SettingsManagerError.invalidTraktTokenBundle
        }
    }

    private func persistTraktTokenPair(_ pair: TraktTokenPair) async throws {
        let data = try JSONEncoder().encode(pair)
        guard let encoded = String(data: data, encoding: .utf8) else {
            throw SettingsManagerError.invalidTraktTokenBundle
        }

        try await withMutationPermit {
            try await self.secretStore.setSecret(
                encoded,
                for: TraktTokenPairStoragePolicy.secretKey
            )

            // The bundle is authoritative as soon as the single Keychain
            // update succeeds. Legacy cleanup is best-effort and cannot alter
            // the active pair or resurrect a prior session.
            try? await self.database.setSetting(key: SettingsKeys.traktAccessToken, value: nil)
            try? await self.database.setSetting(key: SettingsKeys.traktRefreshToken, value: nil)
            try? await self.secretStore.deleteSecret(
                for: SecretKey.setting(SettingsKeys.traktAccessToken)
            )
            try? await self.secretStore.deleteSecret(
                for: SecretKey.setting(SettingsKeys.traktRefreshToken)
            )
        }
    }

    private func setValueWithoutMutationGate(_ value: String?, forKey key: String) async throws {
        guard secretKeys.contains(key) else {
            try await database.setSetting(key: key, value: value)
            return
        }

        let secretKey = SecretKey.setting(key)
        if let normalizedValue = normalizedSecretValue(value) {
            try await saveSecret(normalizedValue, forKey: key)
        } else {
            let existingStoredValue = try await database.getSetting(key: key)
            try await database.setSetting(key: key, value: nil)
            do {
                try await secretStore.deleteSecret(for: secretKey)
            } catch {
                var rollback = Rollback()
                if let existingStoredValue {
                    await rollback.step { [database] in try await database.setSetting(key: key, value: existingStoredValue) }
                }
                throw rollback.error(after: error)
            }
        }
    }

    /// The secret and the row that points to it, or neither. A replaced value keeps its row, so nothing of the
    /// database can fail then.
    private func saveSecret(_ value: String, forKey key: String) async throws {
        let secretKey = SecretKey.setting(key), reference = SecretReference.encode(key: secretKey)
        let change = SecretChange(database: database, store: secretStore)
        do {
            try await change.setSecret(value, for: secretKey)
            // A row that can't be read is written again.
            let saved = try? await database.getSetting(key: key)
            if saved != reference {
                try await database.setSetting(key: key, value: reference)
            }
            try await change.commit()
        } catch {
            var rollback = Rollback()
            await rollback.step { try await change.undo() }
            throw rollback.error(after: error)
        }
    }

    private func withMutationPermit<T: Sendable>(
        _ operation: @escaping @Sendable () async throws -> T
    ) async throws -> T {
        guard let mutationGate, let mutationGeneration else {
            return try await operation()
        }
        return try await mutationGate.withPermit(
            generation: mutationGeneration,
            operation: operation
        )
    }

    private func normalizedSecretValue(_ value: String?) -> String? {
        guard let value else { return nil }
        let trimmed = value.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }

    // Convenience aliases
    func getString(key: String) async throws -> String? {
        try await getValue(forKey: key)
    }

    func setString(key: String, value: String?) async throws {
        try await setValue(value, forKey: key)
    }

    func getTMDBApiKey() async throws -> String? {
        normalizedSecretValue(try await getValue(forKey: SettingsKeys.tmdbApiKey))
    }

    func getMetadataApiKey() async throws -> String? {
        normalizedSecretValue(try await getValue(forKey: SettingsKeys.omdbApiKey))
    }

    /// The kept YAWF session goes to the keychain first. The settings row only
    /// points to that item, so a database that refuses a change can't keep an
    /// ended session, or the permission to sign in again, alive.
    func setSavedYAWFSession(_ value: String?) async throws {
        let key = SettingsKeys.yawfStreamSavedSession
        let secretKey = SecretKey.setting(key)
        try await withMutationPermit {
            guard let value else {
                try await self.secretStore.deleteSecret(for: secretKey)
                // A row that points to nothing reads as "no record".
                try? await self.database.setSetting(key: key, value: nil)
                return
            }
            try await self.saveSecret(value, forKey: key)
        }
    }

    func saveYAWFConnection(_ draft: YAWFStreamConnectionDraft) async throws {
        let normalizedURL: URL?
        let leavesSavedAddress: Bool
        do {
            normalizedURL = try draft.serverURL.map {
                try YAWFStreamURLPolicy.normalizedServerURL($0.absoluteString, allowsInsecureHTTP: draft.allowsInsecureHTTP)
            }
            leavesSavedAddress = draft.leavesSavedAddress && !draft.isEnabled
        } catch {
            // Turning the connection off works whatever the address is. One
            // that can't be used is not stored; the saved one stays.
            guard !draft.isEnabled else { throw error }
            normalizedURL = nil
            leavesSavedAddress = true
        }
        if draft.isEnabled { _ = try draft.configuration() }
        try await withMutationPermit {
            // Readers see "disabled" while the independent Keychain and
            // database fields are replaced. Reset waits for the entire save.
            try await self.setValueWithoutMutationGate("0", forKey: SettingsKeys.yawfStreamEnabled)
            if !leavesSavedAddress {
                try await self.setValueWithoutMutationGate(normalizedURL?.absoluteString, forKey: SettingsKeys.yawfStreamBaseURL)
            }
            try await self.setValueWithoutMutationGate(draft.username, forKey: SettingsKeys.yawfStreamUsername)
            try await self.setValueWithoutMutationGate(draft.password, forKey: SettingsKeys.yawfStreamPassword)
            try await self.setValueWithoutMutationGate(draft.allowsInsecureHTTP ? "1" : "0",
                forKey: SettingsKeys.yawfStreamAllowInsecureHTTP)
            try await self.setValueWithoutMutationGate(draft.isEnabled ? "1" : "0", forKey: SettingsKeys.yawfStreamEnabled)
        }
    }

    private var isUpdatingCatalogLocale = false

    func localCatalogLocale() async throws -> CatalogLocale {
        try await CatalogLocale.stored(getValue(forKey: SettingsKeys.catalogLocale))
    }

    func changeCatalogLocale(_ change: CatalogLocale.Change, from displayed: CatalogLocale) async throws -> CatalogLocale {
        guard !isUpdatingCatalogLocale else { throw CatalogLocaleError.changed }
        isUpdatingCatalogLocale = true
        defer { isUpdatingCatalogLocale = false }
        guard try await getTMDBApiKey() != nil, try await localCatalogLocale() == displayed else {
            throw CatalogLocaleError.changed
        }
        let updated = displayed.applying(change)
        if updated == displayed { return displayed }
        let raw = String(decoding: try JSONEncoder().encode(updated), as: UTF8.self)
        try await setString(key: SettingsKeys.catalogLocale, value: raw)
        return updated
    }

    func getMetadataProviderConfiguration() async throws -> MetadataProviderConfiguration {
        let omdbApiKey = normalizedSecretValue(try await getValue(forKey: SettingsKeys.omdbApiKey))
        let tmdbApiKey = normalizedSecretValue(try await getValue(forKey: SettingsKeys.tmdbApiKey))
        let omdbPlan = MetadataProviderPlan.fromStoredValue(try await getValue(forKey: SettingsKeys.omdbProviderPlan))
        let tmdbPlan = MetadataProviderPlan.fromStoredValue(try await getValue(forKey: SettingsKeys.tmdbProviderPlan))
        // Preserve unknown future values, but never make a malformed display
        // preference block an otherwise working catalog.
        let locale = tmdbApiKey == nil ? nil : try await getValue(forKey: SettingsKeys.catalogLocale)
        return MetadataProviderConfiguration(
            omdbApiKey: omdbApiKey,
            tmdbApiKey: tmdbApiKey,
            omdbPlan: omdbPlan,
            tmdbPlan: tmdbPlan,
            catalogLocale: (try? CatalogLocale.stored(locale)) ?? .init()
        )
    }

    func hasMetadataProviderConfiguration() async throws -> Bool {
        try await getMetadataProviderConfiguration().isConfigured
    }

    func getPreferredQuality() async throws -> VideoQuality {
        guard let raw = try await getValue(forKey: SettingsKeys.preferredQuality),
              let quality = VideoQuality(rawValue: raw) else { return .hd1080p }
        return quality
    }

    func getFeedbackScaleMode() async throws -> FeedbackScaleMode {
        let raw = try await getValue(forKey: SettingsKeys.feedbackScaleMode)
        return FeedbackScaleMode.fromStoredValue(raw)
    }

    private static func storedBool(_ raw: String?, default defaultValue: Bool) -> Bool {
        guard let raw else { return defaultValue }
        return raw == "1" || raw.lowercased() == "true"
    }

    func getBool(key: String, default defaultValue: Bool = false) async throws -> Bool {
        try Self.storedBool(await getValue(forKey: key), default: defaultValue)
    }

    func setBool(key: String, value: Bool) async throws {
        try await setValue(value ? "1" : "0", forKey: key)
    }
}

enum SettingsKeys {
    nonisolated static let omdbApiKey = "omdb_api_key"
    nonisolated static let tmdbApiKey = "tmdb_api_key"
    nonisolated static let omdbProviderPlan = "omdb_provider_plan"
    nonisolated static let catalogLocale = "catalog_locale_v1"
    nonisolated static let tmdbProviderPlan = "tmdb_provider_plan"
    nonisolated static let preferredQuality = "preferred_quality"
    nonisolated static let subtitleLanguage = "subtitle_language"
    nonisolated static let audioLanguage = "audio_language"
    nonisolated static let defaultPlaybackSpeed = "default_playback_speed"
    nonisolated static let startSubtitlesOff = "start_subtitles_off"
    nonisolated static let rememberTitleChoices = "remember_title_choices"
    nonisolated static let subtitleFontSize = "subtitle_font_size"
    nonisolated static let subtitleTextColor = "subtitle_text_color"
    nonisolated static let subtitleBackgroundOpacity = "subtitle_bg_opacity"
    nonisolated static let subtitleOffsetMilliseconds = "subtitle_offset_milliseconds"
    nonisolated static let subtitleAutoSearch = "subtitle_auto_search"
    nonisolated static let openSubtitlesApiKey = "opensubtitles_api_key"
    nonisolated static let autoPlayNext = "auto_play_next"
    nonisolated static let hardwareDecoding = "hardware_decoding"
    nonisolated static let playerEngineStrategy = "player_engine_strategy"
    nonisolated static let playerPlaybackMode = "player_playback_mode"
    nonisolated static let releaseCalendarLastSeenAt = "release_calendar_last_seen_at_v1"
    nonisolated static let externalPlayerApp = "external_player_app"
    nonisolated static let externalPlayerURLTemplate = "external_player_url_template"
    nonisolated static let preferCachedStreams = "prefer_cached_streams"
    nonisolated static let preferAtmosAudio = "prefer_atmos_audio"
    nonisolated static let preferredHDRFormat = "preferred_hdr_format"
    nonisolated static let defaultDebridService = "default_debrid_service"
    nonisolated static let sourceFilterPreset = "source_filter_preset"
    nonisolated static let sourceFilterHideDownloads = "source_filter_hide_downloads"
    nonisolated static let sourceFilterInstantOnly = "source_filter_instant_only"
    nonisolated static let sourceFilterHideCam = "source_filter_hide_cam"
    nonisolated static let sourceFilterMinimumSeeders = "source_filter_minimum_seeders"
    nonisolated static let sourceFilterMaximumSizeGB = "source_filter_maximum_size_gb"
    nonisolated static let sourceFilterMinimumQuality = "source_filter_minimum_quality"
    nonisolated static let sourceFilterMaximumQuality = "source_filter_maximum_quality"
    nonisolated static let dataSaverEnabled = "data_saver_enabled"

    nonisolated static let yawfStreamEnabled = "yawf_stream_enabled"
    nonisolated static let yawfStreamBaseURL = "yawf_stream_base_url"
    nonisolated static let yawfStreamUsername = "yawf_stream_username"
    nonisolated static let yawfStreamPassword = "yawf_stream_password"
    /// The YAWF Stream session the server issued, kept across launches (keychain only).
    nonisolated static let yawfStreamSavedSession = "yawf_stream_saved_session"
    /// Set when an ended session could not be removed from the keychain: it is not used again.
    nonisolated static let yawfStreamSavedSessionEnded = "yawf_stream_saved_session_ended"
    nonisolated static let yawfStreamAllowInsecureHTTP = "yawf_stream_allow_insecure_http"

    nonisolated static let openAIApiKey = "openai_api_key"
    nonisolated static let anthropicApiKey = "anthropic_api_key"
    nonisolated static let openRouterApiKey = "openrouter_api_key"
    nonisolated static let openAIModelPreset = "openai_model_preset"
    nonisolated static let anthropicModelPreset = "anthropic_model_preset"
    nonisolated static let openRouterModelPreset = "openrouter_model_preset"
    nonisolated static let mistralApiKey = "mistral_api_key"
    nonisolated static let mistralModelPreset = "mistral_model_preset"
    nonisolated static let minimaxApiKey = "minimax_api_key"
    nonisolated static let minimaxModelPreset = "minimax_model_preset"
    nonisolated static let geminiApiKey = "gemini_api_key"
    nonisolated static let geminiModelPreset = "gemini_model_preset"
    nonisolated static let ollamaEndpoint = "ollama_endpoint"
    nonisolated static let ollamaModelPreset = "ollama_model_preset"
    nonisolated static let defaultAIProvider = "default_ai_provider"
    nonisolated static let aiCompareMode = "ai_compare_mode"
    nonisolated static let localModelEnabled = "local_model_enabled"
    nonisolated static let localModelPreset = "local_model_preset"

    nonisolated static let traktClientId = "trakt_client_id"
    nonisolated static let traktClientSecret = "trakt_client_secret"
    nonisolated static let traktAccessToken = "trakt_access_token"
    nonisolated static let traktRefreshToken = "trakt_refresh_token"
    nonisolated static let traktAutoScrobble = "trakt_auto_scrobble"
    nonisolated static let traktSyncWatchlist = "trakt_sync_watchlist"
    nonisolated static let traktSyncHistory = "trakt_sync_history"
    nonisolated static let traktSyncRatings = "trakt_sync_ratings"
    nonisolated static let traktLastSyncDate = "trakt_last_sync_date"
    nonisolated static let traktSyncFolders = "trakt_sync_folders"
    nonisolated static let simklClientId = "simkl_client_id"
    nonisolated static let simklAccessToken = "simkl_access_token"
    nonisolated static let simklRefreshToken = "simkl_refresh_token"

    nonisolated static let lastSelectedTab = "last_selected_tab"
    nonisolated static let personalizationEnabled = "personalization_enabled"
    nonisolated static let preferredEnvironment = "preferred_environment"
    nonisolated static let activeEnvironmentSelectionCleared = "active_environment_selection_cleared"
    nonisolated static let autoOpenEnvironment = "auto_open_environment"
    nonisolated static let autoOpenCinema = "auto_open_cinema"
    nonisolated static let autoSuggestEnvironmentByGenre = "auto_suggest_environment_by_genre"
    nonisolated static let feedbackScaleMode = "feedback_scale_mode"
    nonisolated static let runtimeDiagnosticsEnabled = "runtime_diagnostics_enabled"
    nonisolated static let guestModeEnabled = "guest_mode_enabled"
    nonisolated static let networkMode = "network_mode"
    nonisolated static let recentSearches = "recent_searches"
    nonisolated static let navigationLayout = "navigation_layout"
    nonisolated static let discoverAIRecommendationsEnabled = "discover_ai_recommendations_enabled"
    nonisolated static let aiAutoGenerate = "ai_auto_generate"
    nonisolated static let aiCachedRecommendations = "ai_cached_recommendations"

    nonisolated static let playerDimPassthrough = "player_dim_passthrough"
    nonisolated static let cinemaAutoDimOnPlay = "cinema_auto_dim_on_play"
}
