import Foundation
import Observation

/// Device-wide starting choices are not edits to the current title. Keep them
/// out of the saved record and out of the next episode's inherited choices.
struct PlaybackStartDefaults: Equatable, Sendable {
    var speed: Float = 1
    var subtitlesOff = false
    var rememberChoices = true

    static func read(_ values: [String: String]) -> Self {
        let rate = values[SettingsKeys.defaultPlaybackSpeed].flatMap(Float.init)
        return .init(
            speed: rate.flatMap { PlayerControlPreferences.playbackSpeeds.contains($0) ? $0 : nil } ?? 1,
            subtitlesOff: enabled(values[SettingsKeys.startSubtitlesOff], fallback: false),
            rememberChoices: enabled(values[SettingsKeys.rememberTitleChoices], fallback: true)
        )
    }

    private static func enabled(_ value: String?, fallback: Bool) -> Bool {
        guard let value else { return fallback }
        return value == "1" || value.lowercased() == "true"
    }

    func applying(to choices: PlayerTitlePreferences) -> PlayerTitlePreferences {
        var result = choices
        if result.playbackRate == nil { result.playbackRate = speed }
        if subtitlesOff, result.subtitlesOff == nil, result.subtitle == nil, result.rememberedDownloadSubtitle == nil {
            result.subtitlesOff = true
        }
        return result
    }

    static func speedLabel(_ rate: Float) -> String {
        rate.formatted(.number.precision(.fractionLength(0...2))) + "×"
    }
}

/// A failed read is not an empty saved choice. Keep persistence closed until a
/// complete, current snapshot arrives; retry never owns movie transport.
@MainActor @Observable
final class PlayerTitlePreferenceLoader {
    enum Phase: Equatable { case idle, loading, retrying, ready, failed }

    enum Context {
        case preparation(UUID)
        case player(ObjectIdentifier)

        var readBudget: Duration {
            switch self {
            case .preparation: .seconds(1)
            case .player: .seconds(4)
            }
        }

        func matches(preparationID: UUID?, playerID: ObjectIdentifier?) -> Bool {
            switch self {
            case .preparation(let id): return preparationID == id
            case .player(let id): return preparationID == nil && playerID == id
            }
        }
    }

    struct Snapshot: Sendable, Equatable {
        let preferences: PlayerTitlePreferences
        let audioLanguage: String?
        let subtitleLanguage: String?
        var defaults = PlaybackStartDefaults()

        func choices(inheriting inherited: PlayerTitlePreferences, live: PlayerTitlePreferences = .empty,
                     preservesLive: Bool = false) -> PlayerTitlePreferences {
            guard defaults.rememberChoices else { return preservesLive ? live : .empty }
            return PlayerTitlePreferenceLoader.resolved(saved: preferences, inherited: inherited,
                                                         live: live, preservesLive: preservesLive)
        }

        static func read(key: String?, settings: SettingsManager) async throws -> Self {
            try await settings.playerTrackPreferenceSnapshot(titleKey: key)
        }
    }

    private(set) var phase = Phase.idle
    @ObservationIgnored private var requestID: UUID?
    @ObservationIgnored private var abandonRead: (() -> Void)?

    func load(timeout: Duration = .seconds(4), read: @escaping @MainActor () async throws -> Snapshot) async -> Snapshot? {
        guard !Task.isCancelled else { return nil }
        abandonRead?()
        let request = UUID()
        requestID = request
        phase = phase == .failed ? .retrying : .loading
        let clock = ContinuousClock()
        let deadline = clock.now + max(.zero, timeout)
        let (events, reply) = AsyncStream<Result<Snapshot, Error>>.makeStream(bufferingPolicy: .bufferingOldest(1))
        let reader = Task { @MainActor in
            defer { reply.finish() }
            guard !Task.isCancelled, clock.now < deadline else { return }
            let result: Result<Snapshot, Error>
            do { result = .success(try await read()) }
            catch { result = .failure(error) }
            guard !Task.isCancelled, clock.now < deadline else { return }
            reply.yield(result)
        }
        let timer = Task {
            do { try await clock.sleep(until: deadline) }
            catch { return }
            reply.finish()
        }
        // Don't join a database read that is still waiting on an older
        // write. Closing this stream retires its late reply, not the write.
        let abandon = {
            reply.finish()
            reader.cancel()
            timer.cancel()
        }
        abandonRead = abandon
        defer {
            abandon()
            if requestID == request {
                requestID = nil
                abandonRead = nil
            }
        }
        var iterator = events.makeAsyncIterator()
        let result = await iterator.next()
        guard requestID == request else { return nil }
        guard !Task.isCancelled else { phase = .idle; return nil }
        switch result {
        case .some(.success(let snapshot)):
            phase = .ready
            return snapshot
        case .some(.failure(let error)):
            phase = error is CancellationError ? .idle : .failed
            return nil
        case nil:
            phase = .failed
            return nil
        }
    }

    func invalidate() {
        requestID = nil
        abandonRead?()
        abandonRead = nil
        phase = .idle
    }

    nonisolated static func resolved(saved: PlayerTitlePreferences, inherited: PlayerTitlePreferences,
                         live: PlayerTitlePreferences, preservesLive: Bool) -> PlayerTitlePreferences {
        var continuation = inherited
        if saved.rememberedDownloadSubtitle != nil
            || (saved.subtitle?.catalogFingerprint != nil && inherited.subtitlesOff != true) {
            // A previous episode's generic track cannot overwrite the
            // file the viewer chose for this exact episode.
            continuation.subtitlesOff = nil
            continuation.subtitle = nil
            continuation.rememberedDownloadSubtitle = nil
        }
        let continued = saved.merging(continuation)
        return preservesLive ? continued.merging(live) : continued
    }
}
