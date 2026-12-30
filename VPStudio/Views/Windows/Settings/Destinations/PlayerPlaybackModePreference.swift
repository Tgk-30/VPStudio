import Foundation
import Observation

@MainActor @Observable
final class PlayerPlaybackModePreference {
    private(set) var mode: PlayerPlaybackMode?
    private(set) var isLoading = false
    private(set) var isSaving = false
    private(set) var errorMessage: String?
    var canRetryFailedPlayback: Bool { mode != nil && !isLoading && !isSaving && errorMessage == nil }
    private var revision: UInt64 = 0
    private var pendingRefresh: (@MainActor () async throws -> String?)?
    private let readTimeout: Duration

    init(initialMode: PlayerPlaybackMode? = nil, readTimeout: Duration = PlayerPlaybackSettingsRead.budget) {
        mode = initialMode
        self.readTimeout = readTimeout
    }

    func reload(from settings: SettingsManager) async {
        await refresh { try await settings.getString(key: SettingsKeys.playerPlaybackMode) }
    }

    func save(_ choice: PlayerPlaybackMode, in settings: SettingsManager) async {
        await select(choice) { mode in
            try await settings.setString(key: SettingsKeys.playerPlaybackMode, value: mode.rawValue)
        }
    }

    func load(read: @escaping @MainActor () async throws -> String?) async {
        guard !Task.isCancelled, !isLoading, !isSaving else { return }
        isLoading = true
        await readConfirmedChoice(read: read)
        isLoading = false
        await drainQueuedRefreshes()
    }

    func invalidate() {
        revision &+= 1
        pendingRefresh = nil
        mode = nil
        errorMessage = nil
    }

    func refresh(read: @escaping @MainActor () async throws -> String?) async {
        guard !Task.isCancelled else { return }
        invalidate()
        if isLoading || isSaving {
            pendingRefresh = read
        } else {
            await load(read: read)
        }
    }

    private func drainQueuedRefreshes() async {
        guard !isLoading, !isSaving, pendingRefresh != nil else { return }
        // These requests came from other callers (for example a saved-setting
        // notification). They must not inherit the previous view task's cancellation.
        isLoading = true
        await Task { @MainActor in
            defer { isLoading = false }
            while let read = pendingRefresh {
                pendingRefresh = nil
                await readConfirmedChoice(read: read)
            }
        }.value
    }

    private func readConfirmedChoice(read: @escaping @MainActor () async throws -> String?) async {
        let requestedRevision = revision
        errorMessage = nil
        do {
            let raw = try await PlayerPlaybackSettingsRead.value(timeout: readTimeout, read: read)
            try Task.checkCancellation()
            guard requestedRevision == revision else { return }
            mode = PlayerPlaybackMode.resolved(raw)
        } catch is CancellationError {
            // Keep the last confirmed choice, never substitute a default.
        } catch {
            guard !Task.isCancelled, requestedRevision == revision else { return }
            mode = nil
            errorMessage = "Couldn’t load your playback engine. Retry to check your saved choice."
        }
    }

    func select(_ choice: PlayerPlaybackMode, write: (PlayerPlaybackMode) async throws -> Void) async {
        guard mode != nil, !isLoading, !isSaving else { return }
        isSaving = true
        errorMessage = nil
        let requestedRevision = revision
        do {
            // An explicit tap must save even if it matches the current value.
            // Publish the checkmark only after persistence has succeeded.
            try await write(choice)
            if requestedRevision == revision { mode = choice }
        } catch {
            if !Task.isCancelled, requestedRevision == revision {
                errorMessage = "Couldn’t confirm your playback engine change. Choose an engine to retry."
            }
        }
        isSaving = false
        await drainQueuedRefreshes()
    }
}
