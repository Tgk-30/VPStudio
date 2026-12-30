import Foundation
import Observation

enum PlayerSubtitleTimingStorageError: Error { case invalidStoredOffsets }

enum IndexedSubtitleTimingLoadState: Equatable {
    case idle
    case loading
    case failed(UUID)
}

/// An explicit promotion is not saved until storage accepts it. Keep the
/// current track override (and its cue clock) intact through the attempt.
@MainActor @Observable
final class PlayerSubtitleTitleDefaultSave {
    enum Phase: Equatable { case idle, saving, failed }

    private var target: VPPlayerEngine.ExternalSubtitleTimingSelection?
    private var phase: Phase = .idle
    @ObservationIgnored private var worker: Task<Void, Never>?

    func phase(for selection: VPPlayerEngine.ExternalSubtitleTimingSelection) -> Phase {
        if phase == .saving { return .saving }
        return target == selection ? phase : .idle
    }

    @discardableResult
    func start(for selection: VPPlayerEngine.ExternalSubtitleTimingSelection,
               ownsTrack: @escaping @MainActor () -> Bool,
               persist: @escaping @MainActor () async throws -> Bool,
               applyConfirmed: @escaping @MainActor () -> Void) -> Bool {
        guard worker == nil, ownsTrack() else { return false }
        target = selection
        phase = .saving
        worker = Task { @MainActor [weak self] in
            defer { self?.worker = nil }
            guard !Task.isCancelled, ownsTrack() else { self?.phase = .idle; return }
            let accepted = (try? await persist()) == true
            guard !Task.isCancelled, ownsTrack(), let self else { self?.phase = .idle; return }
            guard accepted else { phase = .failed; return }
            applyConfirmed()
            phase = .idle
        }
        return true
    }

    #if DEBUG
    func waitForCurrent() async { await worker?.value }
    #endif
}

/// Pure-value policy for adjusting subtitle timing *from inside the player*.
///
/// Debrid and torrent subtitle files are routinely a second or three out of step
/// with the release they are paired against, and the mismatch is only visible
/// while watching. The offset was previously reachable only from Settings — you
/// had to leave playback, guess a value blind, return, and check — and it is a
/// single global number, so the guess had to be repeated per release.
///
/// Direction, stated once so the view layer never has to reason about it:
/// `VPPlayerEngine.updateSubtitleText(at:)` resolves cues at
/// `time + subtitleOffset`, so a **positive** offset looks further ahead in the
/// cue list and therefore makes subtitles appear **earlier**. Buttons are
/// labelled by that effect rather than by the sign.
enum PlayerSubtitleSyncPolicy {

    /// Fine nudge, in milliseconds. Matches the granularity at which a viewer can
    /// actually perceive a subtitle landing early or late.
    static let fineStepMilliseconds = 100

    /// Coarse nudge, for the common "these subs are a beat behind" case.
    static let coarseStepMilliseconds = 500

    /// Bounds are shared with the Settings screen so the two cannot disagree.
    static var minimumMilliseconds: Int { SubtitleSettingsPolicy.minOffsetMilliseconds }
    static var maximumMilliseconds: Int { SubtitleSettingsPolicy.maxOffsetMilliseconds }

    /// AVPlayer draws a local embedded text track itself and can't shift it.
    /// With a saved delay for the title, the window copies that track once
    /// after the first picture and selects the copy, so the delay is shown and
    /// applied as on VPStudio Player. Never with captions off, over a chosen
    /// loaded track, or while Apple's expanded player owns the captions.
    static func restoresSavedTimingWithTextCopy(hasPlayedOnce: Bool, captionsOn: Bool, loadedTrackSelected: Bool,
                                                canTimeDirectly: Bool, canCopy: Bool, savedMilliseconds: Int,
                                                isExpanded: Bool) -> Bool {
        hasPlayedOnce && captionsOn && !loadedTrackSelected && !canTimeDirectly && canCopy
            && savedMilliseconds != 0 && !isExpanded
    }

    static func supportsTiming(subtitlesEnabled: Bool, externalTrackIndex: Int, compatibilityTextTrack: Bool,
                               indexedNativeTextTrack: Bool = false, compatibilityBitmapTrack: Bool = false) -> Bool {
        subtitlesEnabled && (externalTrackIndex >= 0 || compatibilityTextTrack || indexedNativeTextTrack || compatibilityBitmapTrack)
    }

    static func indexedCaptionTime(sourceTime: TimeInterval, milliseconds: Int) -> TimeInterval? {
        guard sourceTime.isFinite, sourceTime >= 0 else { return nil }
        let shifted = sourceTime + offsetSeconds(forMilliseconds: milliseconds)
        return shifted.isFinite && shifted >= 0 ? shifted : nil
    }

    static func embeddedDelay(offsetSeconds: TimeInterval, isTextTrack: Bool, isSeekablePGS: Bool = false) -> TimeInterval {
        guard isTextTrack || isSeekablePGS else { return 0 }
        return -self.offsetSeconds(forMilliseconds: milliseconds(forOffsetSeconds: offsetSeconds))
    }

    /// Applies a nudge, clamped to the shared bounds.
    static func adjusted(_ current: Int, by deltaMilliseconds: Int) -> Int {
        let (value, overflow) = clamped(current).addingReportingOverflow(deltaMilliseconds)
        return overflow ? (deltaMilliseconds > 0 ? maximumMilliseconds : minimumMilliseconds) : clamped(value)
    }

    static func clamped(_ milliseconds: Int) -> Int {
        max(minimumMilliseconds, min(maximumMilliseconds, milliseconds))
    }

    /// Whether a nudge would actually change anything — used to disable a control
    /// that has hit its bound, so it never looks broken.
    static func canAdjust(_ current: Int, by deltaMilliseconds: Int) -> Bool {
        adjusted(current, by: deltaMilliseconds) != clamped(current)
    }

    static func isInSync(_ milliseconds: Int) -> Bool { milliseconds == 0 }

    /// Seconds form for the engine's `subtitleOffset`.
    static func offsetSeconds(forMilliseconds milliseconds: Int) -> TimeInterval {
        TimeInterval(clamped(milliseconds)) / 1_000
    }

    static func milliseconds(forOffsetSeconds seconds: TimeInterval) -> Int {
        guard seconds.isFinite else { return 0 }
        let bounded = max(Double(minimumMilliseconds) / 1_000, min(Double(maximumMilliseconds) / 1_000, seconds))
        return clamped(Int((bounded * 1_000).rounded()))
    }

    /// Keep the usual tenths for nudges, but don't round a matched line's
    /// actual correction to "0.0s earlier" or lose its precision on save.
    static func secondsMagnitude(_ milliseconds: Int) -> String {
        let digits = milliseconds.isMultiple(of: 100) ? 1 : (milliseconds.isMultiple(of: 10) ? 2 : 3)
        return String(format: "%.*f", digits, abs(Double(milliseconds)) / 1_000)
    }

    /// Signed, compact readout for the value shown between the nudge controls,
    /// e.g. "+0.5s", "−1.2s", "In sync".
    static func formattedValue(_ milliseconds: Int) -> String {
        guard !isInSync(milliseconds) else { return "In sync" }
        // U+2212 MINUS SIGN, not a hyphen — it aligns with the digits.
        let sign = milliseconds > 0 ? "+" : "\u{2212}"
        return sign + secondsMagnitude(milliseconds) + "s"
    }

    /// The single source of truth for which way a signed offset moves subtitles.
    ///
    /// `VPPlayerEngine.updateSubtitleText(at:)` resolves cues at
    /// `time + subtitleOffset`, so a positive value looks further ahead in the
    /// cue list and therefore shows subtitles EARLIER. Both the player and the
    /// Settings screen read this, because they previously described the same
    /// stored number in opposite directions.
    static func directionWord(forMilliseconds milliseconds: Int) -> String {
        milliseconds > 0 ? "earlier" : "later"
    }

    static func shortEffect(_ milliseconds: Int) -> String {
        guard milliseconds != 0 else { return "No offset" }
        return "\(secondsMagnitude(milliseconds))s \(directionWord(forMilliseconds: milliseconds))"
    }

    /// Plain-language statement of what the current offset is doing, so the
    /// numeric readout never has to be interpreted.
    static func describeEffect(_ milliseconds: Int) -> String {
        if isInSync(milliseconds) { return "Matching the video" }
        return "Showing \(shortEffect(milliseconds))"
    }

    /// Accessibility value combining the reading and its meaning.
    static func accessibilityValue(_ milliseconds: Int) -> String {
        isInSync(milliseconds)
            ? "In sync"
            : "\(formattedValue(milliseconds)). \(describeEffect(milliseconds))"
    }

    /// Label for a nudge control, described by its effect on the subtitles.
    static func nudgeLabel(deltaMilliseconds: Int) -> String {
        let seconds = String(format: "%.1f", Double(abs(deltaMilliseconds)) / 1_000)
        return deltaMilliseconds > 0
            ? "Subtitles \(seconds)s earlier"
            : "Subtitles \(seconds)s later"
    }

    // MARK: - Per-Title Storage
    //
    // Drift is a property of one subtitle file paired with one video file, not of
    // the device. A single global offset means correcting one release silently
    // mis-times every correctly-synced title watched afterwards — the user would
    // have to remember to zero it. Offsets are therefore stored per title, with
    // the Settings value kept as the default for titles that have no correction
    // of their own (which is the right home for a systematic device delay).

    /// Settings key holding the per-title offset map, encoded as JSON.
    static let perTitleStorageKey = "subtitle_offset_by_title"

    /// Safety valve on the stored map. In practice it stays far below this,
    /// because an in-sync title stores no entry at all.
    static let maximumStoredTitles = 500

    /// Stable identity for a title's offset.
    ///
    /// Prefers the IMDb id: it survives retitling and distinguishes films from
    /// one another. Episodes of a series deliberately share their series id —
    /// episodes from one release group carry the same drift, so a correction made
    /// on episode 1 should still be right on episode 2.
    static func titleKey(imdbId: String?, mediaTitle: String?) -> String? {
        if let imdbId = imdbId?.trimmingCharacters(in: .whitespacesAndNewlines),
           !imdbId.isEmpty {
            return "imdb:\(imdbId)"
        }
        if let mediaTitle = mediaTitle?.trimmingCharacters(in: .whitespacesAndNewlines),
           !mediaTitle.isEmpty {
            return "title:\(mediaTitle.lowercased())"
        }
        return nil
    }

    static func decodeOffsets(_ raw: String?) -> [String: Int] {
        guard let raw, let data = raw.data(using: .utf8) else { return [:] }
        guard let decoded = try? JSONDecoder().decode([String: Int].self, from: data) else {
            // Corrupt or legacy content must not wedge the feature — start clean.
            return [:]
        }
        return decoded.mapValues(clamped)
    }

    static func decodeStoredOffsets(_ raw: String?) throws -> [String: Int] {
        guard let raw, !raw.isEmpty else { return [:] }
        guard raw.utf8.count <= 1_048_576, let data = raw.data(using: .utf8),
              let decoded = try? JSONDecoder().decode([String: Int].self, from: data),
              decoded.count <= maximumStoredTitles else { throw PlayerSubtitleTimingStorageError.invalidStoredOffsets }
        return decoded.mapValues(clamped)
    }

    static func encodeOffsets(_ offsets: [String: Int]) -> String? {
        guard let data = try? JSONEncoder().encode(offsets) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// Resolves the offset to apply, falling back to the global default when this
    /// title has no correction of its own.
    static func resolvedOffset(
        forTitleKey key: String?,
        in offsets: [String: Int],
        defaultMilliseconds: Int
    ) -> Int {
        guard let key, let stored = offsets[key] else { return clamped(defaultMilliseconds) }
        return clamped(stored)
    }

    /// Whether `storing` would actually persist this value.
    ///
    /// `storing` returns the map unchanged in two cases — no stable title key,
    /// and the map already at `maximumStoredTitles` — and the caller cannot tell
    /// those apart from a successful write. The adjustment still applies to the
    /// live engine, so without this the user nudges, sees it work for the rest of
    /// the session, and finds it gone next time with nothing having said so.
    static func canStore(
        _ milliseconds: Int,
        forTitleKey key: String?,
        in offsets: [String: Int],
        defaultMilliseconds: Int = 0
    ) -> Bool {
        guard let key else { return false }
        // Dropping back to the resolved default always succeeds — it removes an
        // entry rather than needing room for one.
        if clamped(milliseconds) == clamped(defaultMilliseconds) { return true }
        return offsets[key] != nil || offsets.count < maximumStoredTitles
    }

    /// User-facing reason a subtitle-timing adjustment could not be saved, or
    /// `nil` when it can.
    static func unsavableReason(
        _ milliseconds: Int,
        forTitleKey key: String?,
        in offsets: [String: Int],
        defaultMilliseconds: Int = 0
    ) -> String? {
        if canStore(
            milliseconds,
            forTitleKey: key,
            in: offsets,
            defaultMilliseconds: defaultMilliseconds
        ) {
            return nil
        }
        guard key != nil else {
            return "Subtitle timing applies for now, but this title has no id to save it against."
        }
        return "Subtitle timing applies for now — too many titles have saved timings to add another."
    }

    /// Returns the map with this title's offset recorded.
    ///
    /// An entry is dropped only when it matches the value this title would
    /// resolve to anyway — then the entry carries no information and would be
    /// pure growth. Note this is NOT the same as "the value is zero": with a
    /// non-zero global default, dropping an explicit zero made "in sync" an
    /// unrepresentable choice, so Reset appeared to work and then silently
    /// reverted to the global default on the next play.
    static func storing(
        _ milliseconds: Int,
        forTitleKey key: String?,
        in offsets: [String: Int],
        defaultMilliseconds: Int = 0
    ) -> [String: Int] {
        guard let key else { return offsets }
        var next = offsets
        let value = clamped(milliseconds)
        if value == clamped(defaultMilliseconds) {
            next.removeValue(forKey: key)
            return next
        }
        // Never evict an existing correction to make room for a new one; a user
        // who has tuned 500 titles is better served by keeping what they have.
        guard next[key] != nil || next.count < maximumStoredTitles else { return offsets }
        next[key] = value
        return next
    }
}
