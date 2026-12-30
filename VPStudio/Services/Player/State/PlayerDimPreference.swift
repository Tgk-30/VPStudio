import Foundation
import Observation

/// All player surfaces share a single pending write and a last confirmed value.
/// A held startup read cannot put the pre-tap value back after a newer save.
@Observable @MainActor
final class PlayerDimPreference {
    enum Phase: Equatable { case idle, saving, readFailed, saveFailed }
    enum Outcome: Equatable { case saved, guest, failed, retired }

    private(set) var storedValue: String?
    private(set) var phase: Phase = .idle
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private var readID: UInt64 = 0
    @ObservationIgnored private var job: Task<Outcome, Never>?

    var isSaving: Bool { phase == .saving }

    func feedback(isGuest: Bool) -> String? {
        if isGuest { return "Applies to this playback only in Guest Mode." }
        switch phase {
        case .idle: return nil
        case .saving: return "Saving surroundings…"
        case .readFailed: return "Couldn’t read the saved dim setting. Your current view hasn’t changed."
        case .saveFailed: return "Couldn’t save the dim setting. Try again; your current view hasn’t changed."
        }
    }

    func refresh(read: () async throws -> String?) async {
        guard !isSaving else { return }
        readID &+= 1
        let request = readID, expectedRevision = revision
        do {
            let value = try await read()
            guard !Task.isCancelled, request == readID, expectedRevision == revision else { return }
            storedValue = value
            if phase == .readFailed { phase = .idle }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled, request == readID, expectedRevision == revision else { return }
            phase = .readFailed
        }
    }

    func choose(_ enabled: Bool, save: @escaping (Bool) async throws -> Bool) -> Task<Outcome, Never>? {
        guard !isSaving else { return nil }
        revision &+= 1
        let request = revision
        phase = .saving
        let task = Task { @MainActor [weak self] in
            do {
                try Task.checkCancellation()
                let saved = try await save(enabled)
                // A returned write has already committed. Cancellation after
                // that point cannot leave the confirmed UI behind storage.
                guard let self, request == revision else { return Outcome.retired }
                if saved { storedValue = enabled ? "1" : "0" }
                phase = .idle
                job = nil
                return saved ? .saved : .guest
            } catch {
                guard let self, request == revision else { return .retired }
                phase = Task.isCancelled ? .idle : .saveFailed
                job = nil
                return Task.isCancelled ? .retired : .failed
            }
        }
        job = task
        return task
    }

    func invalidate() {
        revision &+= 1
        readID &+= 1
        job?.cancel()
        job = nil
        phase = .idle
        storedValue = nil
    }
}
