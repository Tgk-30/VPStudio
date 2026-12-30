import Foundation
import Testing
@testable import VPStudio

/// Subtitle timing was adjustable only from Settings — outside playback, with no
/// feedback, and as a single global guess. These cover the in-player control.
@Suite("PlayerSubtitleSyncPolicy")
struct PlayerSubtitleSyncPolicyTests {

    @Test("Bounds are shared with the Settings screen so the two cannot diverge")
    func boundsMatchSettings() {
        #expect(PlayerSubtitleSyncPolicy.minimumMilliseconds
            == SubtitleSettingsPolicy.minOffsetMilliseconds)
        #expect(PlayerSubtitleSyncPolicy.maximumMilliseconds
            == SubtitleSettingsPolicy.maxOffsetMilliseconds)
    }

    @Test("A fine nudge is smaller than a coarse one, and both are positive")
    func stepsAreOrdered() {
        #expect(PlayerSubtitleSyncPolicy.fineStepMilliseconds > 0)
        #expect(PlayerSubtitleSyncPolicy.coarseStepMilliseconds
            > PlayerSubtitleSyncPolicy.fineStepMilliseconds)
    }

    @Test("Nudging accumulates in both directions")
    func nudgeAccumulates() {
        var offset = 0
        offset = PlayerSubtitleSyncPolicy.adjusted(offset, by: 500)
        offset = PlayerSubtitleSyncPolicy.adjusted(offset, by: 100)
        #expect(offset == 600)
        offset = PlayerSubtitleSyncPolicy.adjusted(offset, by: -500)
        #expect(offset == 100)
    }

    @Test("Nudging clamps at both bounds")
    func nudgeClamps() {
        #expect(PlayerSubtitleSyncPolicy.adjusted(9_900, by: 500)
            == PlayerSubtitleSyncPolicy.maximumMilliseconds)
        #expect(PlayerSubtitleSyncPolicy.adjusted(-9_900, by: -500)
            == PlayerSubtitleSyncPolicy.minimumMilliseconds)
    }

    @Test("A control at its bound reports that it cannot move further")
    func canAdjustReportsBounds() {
        #expect(PlayerSubtitleSyncPolicy.canAdjust(0, by: 100))
        #expect(PlayerSubtitleSyncPolicy.canAdjust(
            PlayerSubtitleSyncPolicy.maximumMilliseconds, by: 100) == false)
        #expect(PlayerSubtitleSyncPolicy.canAdjust(
            PlayerSubtitleSyncPolicy.minimumMilliseconds, by: -100) == false)
        // Still movable in the opposite direction.
        #expect(PlayerSubtitleSyncPolicy.canAdjust(
            PlayerSubtitleSyncPolicy.maximumMilliseconds, by: -100))
    }

    @Test("Seconds conversion round-trips through the engine's units")
    func secondsRoundTrip() {
        for milliseconds in [-2_500, -100, 0, 100, 3_400] {
            let seconds = PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds: milliseconds)
            #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: seconds) == milliseconds)
        }
    }

    @Test("Non-finite input falls back to no offset rather than trapping")
    func conversionGuards() {
        // The guard is not cosmetic: `Int(Double.infinity)` traps at runtime, so
        // clamping after the conversion would crash. Both non-finite cases
        // resolve to "in sync", which is the safe reading of nonsense input.
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: .nan) == 0)
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: .infinity) == 0)
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: -.infinity) == 0)
    }

    @Test("A huge but finite offset clamps instead of overflowing")
    func hugeFiniteOffsetClamps() {
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: 9_000)
            == PlayerSubtitleSyncPolicy.maximumMilliseconds)
        #expect(PlayerSubtitleSyncPolicy.milliseconds(forOffsetSeconds: -9_000)
            == PlayerSubtitleSyncPolicy.minimumMilliseconds)
    }

    @Test("The readout is signed, compact, and says when nothing is applied")
    func formattedValue() {
        #expect(PlayerSubtitleSyncPolicy.formattedValue(0) == "In sync")
        #expect(PlayerSubtitleSyncPolicy.formattedValue(500) == "+0.5s")
        // U+2212 MINUS SIGN, which aligns with the digits, not a hyphen.
        #expect(PlayerSubtitleSyncPolicy.formattedValue(-1_200) == "\u{2212}1.2s")
    }

    @Test("The effect line states the direction in plain language")
    func describeEffect() {
        #expect(PlayerSubtitleSyncPolicy.describeEffect(0) == "Matching the video")
        // Positive looks further ahead in the cue list, so subtitles arrive sooner.
        #expect(PlayerSubtitleSyncPolicy.describeEffect(500) == "Showing 0.5s earlier")
        #expect(PlayerSubtitleSyncPolicy.describeEffect(-500) == "Showing 0.5s later")
    }

    @Test("Nudge labels describe the effect, never the raw sign")
    func nudgeLabels() {
        #expect(PlayerSubtitleSyncPolicy.nudgeLabel(deltaMilliseconds: 100)
            == "Subtitles 0.1s earlier")
        #expect(PlayerSubtitleSyncPolicy.nudgeLabel(deltaMilliseconds: -500)
            == "Subtitles 0.5s later")
    }

    @Test("Accessibility value carries both the reading and its meaning")
    func accessibilityValue() {
        #expect(PlayerSubtitleSyncPolicy.accessibilityValue(0) == "In sync")
        #expect(PlayerSubtitleSyncPolicy.accessibilityValue(500)
            == "+0.5s. Showing 0.5s earlier")
    }

    @Test("The sync control is hidden for engine-rendered subtitle tracks")
    func syncHiddenForNativeTracks() {
        // Selecting a native/embedded track leaves `selectedSubtitleTrack == -1`
        // while re-raising `subtitlesEnabled`. Only app-rendered cues reach
        // `updateSubtitleText`, the sole consumer of `subtitleOffset`, so with the
        // looser gate the control animated a value that changed nothing — and then
        // persisted that phantom offset against the title.
        #expect(PlayerTrackPresentationPolicy.isAppRenderedSubtitlePresentationActive(
            subtitlesEnabled: true, selectedSubtitleTrack: -1) == false)
        #expect(PlayerTrackPresentationPolicy.isAppRenderedSubtitlePresentationActive(
            subtitlesEnabled: true, selectedSubtitleTrack: 0))
        #expect(PlayerTrackPresentationPolicy.isAppRenderedSubtitlePresentationActive(
            subtitlesEnabled: false, selectedSubtitleTrack: 0) == false)
    }

    @Test("The gate matches the engine guard that decides whether the offset applies")
    func gateMatchesEngineGuard() {
        // VPPlayerEngine.updateSubtitleText returns early on a negative index, so
        // these two conditions must agree or the UI lies about having an effect.
        for track in [-1, 0, 1, 5] {
            let uiOffers = PlayerTrackPresentationPolicy
                .isAppRenderedSubtitlePresentationActive(
                    subtitlesEnabled: true, selectedSubtitleTrack: track
                )
            let engineWouldApply = track >= 0
            #expect(uiOffers == engineWouldApply, "disagreement at track \(track)")
        }
    }

    @Test("The engine's offset is re-applied after a session reset")
    func offsetSurvivesSessionReset() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent()
            .deletingLastPathComponent()
            .deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8
        )
        // `engine.resetSessionState(loadedSubtitleOwner:)` zeroes `subtitleOffset` while the in-player
        // control's own state survives, so without this the popover reads an
        // offset the engine is no longer applying — and the viewer silently loses
        // the adjustment on every episode change.
        let range = try #require(source.range(of: "engine.resetSessionState(loadedSubtitleOwner: clearSession ? nil : loadedSubtitleOwner)"))
        let following = String(source[range.upperBound...].prefix(700))
        #expect(following.contains("engine.subtitleOffset = PlayerSubtitleSyncPolicy.offsetSeconds("))
    }

    // MARK: - Per-title storage

    @Test("A title is keyed by IMDb id when one exists")
    func titleKeyPrefersIMDb() {
        #expect(PlayerSubtitleSyncPolicy.titleKey(imdbId: "tt1160419", mediaTitle: "Dune")
            == "imdb:tt1160419")
        // Retitling must not orphan the correction.
        #expect(PlayerSubtitleSyncPolicy.titleKey(imdbId: "tt1160419", mediaTitle: "Dune: Part Two")
            == PlayerSubtitleSyncPolicy.titleKey(imdbId: "tt1160419", mediaTitle: "Dune"))
    }

    @Test("Falls back to a normalized title, and to nothing when unidentifiable")
    func titleKeyFallback() {
        #expect(PlayerSubtitleSyncPolicy.titleKey(imdbId: nil, mediaTitle: "Dune") == "title:dune")
        #expect(PlayerSubtitleSyncPolicy.titleKey(imdbId: "  ", mediaTitle: "  Dune  ")
            == "title:dune")
        #expect(PlayerSubtitleSyncPolicy.titleKey(imdbId: nil, mediaTitle: nil) == nil)
        #expect(PlayerSubtitleSyncPolicy.titleKey(imdbId: "", mediaTitle: "") == nil)
    }

    @Test("Correcting one title does not mis-time another")
    func offsetsAreIsolatedPerTitle() {
        // The whole point: a global offset silently mis-times every correctly
        // synced film watched after a correction.
        var offsets: [String: Int] = [:]
        offsets = PlayerSubtitleSyncPolicy.storing(500, forTitleKey: "imdb:tt1", in: offsets)

        #expect(PlayerSubtitleSyncPolicy.resolvedOffset(
            forTitleKey: "imdb:tt1", in: offsets, defaultMilliseconds: 0) == 500)
        #expect(PlayerSubtitleSyncPolicy.resolvedOffset(
            forTitleKey: "imdb:tt2", in: offsets, defaultMilliseconds: 0) == 0)
    }

    @Test("An untouched title inherits the Settings default")
    func untouchedTitleUsesDefault() {
        #expect(PlayerSubtitleSyncPolicy.resolvedOffset(
            forTitleKey: "imdb:tt1", in: [:], defaultMilliseconds: 250) == 250)
        // …and its own correction overrides that default.
        let offsets = PlayerSubtitleSyncPolicy.storing(-100, forTitleKey: "imdb:tt1", in: [:])
        #expect(PlayerSubtitleSyncPolicy.resolvedOffset(
            forTitleKey: "imdb:tt1", in: offsets, defaultMilliseconds: 250) == -100)
    }

    @Test("Returning a title to the default drops its entry rather than storing it")
    func matchingDefaultRemovesEntry() {
        var offsets = PlayerSubtitleSyncPolicy.storing(500, forTitleKey: "imdb:tt1", in: [:])
        #expect(offsets.count == 1)
        offsets = PlayerSubtitleSyncPolicy.storing(0, forTitleKey: "imdb:tt1", in: offsets)
        #expect(offsets.isEmpty)
    }

    @Test("An explicit in-sync survives a non-zero global default")
    func explicitInSyncIsStorableAgainstNonZeroDefault() {
        // With a +500ms global default, dropping an explicit zero made "in sync"
        // unrepresentable: Reset appeared to work, then the title reverted to the
        // global default on the next play.
        let globalDefault = 500
        let offsets = PlayerSubtitleSyncPolicy.storing(
            0, forTitleKey: "imdb:tt1", in: [:], defaultMilliseconds: globalDefault
        )
        #expect(offsets["imdb:tt1"] == 0)
        #expect(PlayerSubtitleSyncPolicy.resolvedOffset(
            forTitleKey: "imdb:tt1", in: offsets, defaultMilliseconds: globalDefault) == 0)
    }

    @Test("Matching a non-zero default still drops the redundant entry")
    func matchingNonZeroDefaultDropsEntry() {
        let offsets = PlayerSubtitleSyncPolicy.storing(
            500, forTitleKey: "imdb:tt1", in: ["imdb:tt1": 200], defaultMilliseconds: 500
        )
        #expect(offsets["imdb:tt1"] == nil)
    }

    @Test("An unidentifiable title stores nothing rather than colliding")
    func unidentifiableTitleStoresNothing() {
        #expect(PlayerSubtitleSyncPolicy.storing(500, forTitleKey: nil, in: [:]).isEmpty)
        #expect(PlayerSubtitleSyncPolicy.resolvedOffset(
            forTitleKey: nil, in: ["imdb:tt1": 500], defaultMilliseconds: 0) == 0)
    }

    @Test("The map is bounded, and never evicts an existing correction")
    func mapIsBounded() {
        var offsets: [String: Int] = [:]
        for i in 0..<PlayerSubtitleSyncPolicy.maximumStoredTitles {
            offsets = PlayerSubtitleSyncPolicy.storing(100, forTitleKey: "imdb:tt\(i)", in: offsets)
        }
        #expect(offsets.count == PlayerSubtitleSyncPolicy.maximumStoredTitles)

        // A new title is refused rather than displacing someone's tuned entry…
        let overflowed = PlayerSubtitleSyncPolicy.storing(
            100, forTitleKey: "imdb:overflow", in: offsets)
        #expect(overflowed.count == PlayerSubtitleSyncPolicy.maximumStoredTitles)
        #expect(overflowed["imdb:overflow"] == nil)
        #expect(overflowed["imdb:tt0"] == 100)

        // …while an already-stored title can still be re-adjusted.
        let updated = PlayerSubtitleSyncPolicy.storing(200, forTitleKey: "imdb:tt0", in: offsets)
        #expect(updated["imdb:tt0"] == 200)
    }

    @Test("Stored offsets round-trip through encoding")
    func encodingRoundTrips() {
        let offsets = ["imdb:tt1": 500, "title:dune": -1_200]
        let encoded = try? #require(PlayerSubtitleSyncPolicy.encodeOffsets(offsets))
        #expect(PlayerSubtitleSyncPolicy.decodeOffsets(encoded) == offsets)
    }

    @Test("Corrupt or missing storage starts clean instead of wedging")
    func decodingIsForgiving() {
        #expect(PlayerSubtitleSyncPolicy.decodeOffsets(nil).isEmpty)
        #expect(PlayerSubtitleSyncPolicy.decodeOffsets("not json").isEmpty)
        #expect(PlayerSubtitleSyncPolicy.decodeOffsets("{\"a\":\"b\"}").isEmpty)
    }

    @Test("Out-of-range stored values are clamped on read")
    func decodingClamps() {
        let decoded = PlayerSubtitleSyncPolicy.decodeOffsets("{\"imdb:tt1\":900000}")
        #expect(decoded["imdb:tt1"] == PlayerSubtitleSyncPolicy.maximumMilliseconds)
    }

    /// The direction claim above is load-bearing: it is what the button labels
    /// promise. This pins it against the engine's own cue-lookup arithmetic
    /// (`activeCue(at: time + subtitleOffset)`).
    @Test("A positive offset resolves a cue that is still in the future")
    func positiveOffsetShowsCuesEarlier() {
        let cues = [
            SubtitleParser.SubtitleCue(id: 0, startTime: 10, endTime: 12, text: "Later line")
        ]
        let videoTime: TimeInterval = 9.5

        // Unadjusted, the cue has not started yet.
        #expect(SubtitleParser.activeCue(at: videoTime, in: cues) == nil)

        // A positive offset pulls it forward into view.
        let offset = PlayerSubtitleSyncPolicy.offsetSeconds(forMilliseconds: 1_000)
        #expect(SubtitleParser.activeCue(at: videoTime + offset, in: cues)?.text == "Later line")
    }
}

/// `storing` returns the map unchanged when it cannot persist, which the caller
/// could not distinguish from success — so a nudge applied to the live engine,
/// worked all session, and vanished with nothing having said so.
@Suite("PlayerSubtitleSyncPolicy Unsavable Adjustments")
struct PlayerSubtitleSyncPolicyUnsavableTests {

    private func fullMap() -> [String: Int] {
        var map: [String: Int] = [:]
        for index in 0..<PlayerSubtitleSyncPolicy.maximumStoredTitles {
            map["imdb:tt\(index)"] = 250
        }
        return map
    }

    @Test("A title with no stable key cannot persist, and says so")
    func noTitleKeyIsUnsavable() {
        #expect(PlayerSubtitleSyncPolicy.canStore(500, forTitleKey: nil, in: [:]) == false)
        let reason = PlayerSubtitleSyncPolicy.unsavableReason(500, forTitleKey: nil, in: [:])
        #expect(reason != nil)
        #expect(reason?.contains("no id") == true)
    }

    @Test("A full map cannot take a new title, and says so")
    func fullMapIsUnsavable() {
        let map = fullMap()
        #expect(map.count == PlayerSubtitleSyncPolicy.maximumStoredTitles)
        #expect(PlayerSubtitleSyncPolicy.canStore(500, forTitleKey: "imdb:new", in: map) == false)
        #expect(PlayerSubtitleSyncPolicy.unsavableReason(500, forTitleKey: "imdb:new", in: map) != nil)
        // storing() really does drop it — this is the behaviour being reported.
        #expect(PlayerSubtitleSyncPolicy.storing(500, forTitleKey: "imdb:new", in: map)["imdb:new"] == nil)
    }

    @Test("A title already in a full map can still be re-tuned")
    func existingEntryInFullMapStaysEditable() {
        let map = fullMap()
        #expect(PlayerSubtitleSyncPolicy.canStore(900, forTitleKey: "imdb:tt0", in: map))
        #expect(PlayerSubtitleSyncPolicy.unsavableReason(900, forTitleKey: "imdb:tt0", in: map) == nil)
    }

    @Test("Returning to the default is savable even when the map is full")
    func removalIsAlwaysSavable() {
        let map = fullMap()
        // Removing an entry needs no room, so this must not be reported unsavable.
        #expect(PlayerSubtitleSyncPolicy.canStore(
            0, forTitleKey: "imdb:new", in: map, defaultMilliseconds: 0))
        #expect(PlayerSubtitleSyncPolicy.canStore(
            500, forTitleKey: "imdb:new", in: map, defaultMilliseconds: 500))
    }

    @Test("An ordinary adjustment reports no problem")
    func normalAdjustmentIsSavable() {
        #expect(PlayerSubtitleSyncPolicy.canStore(500, forTitleKey: "imdb:tt1", in: [:]))
        #expect(PlayerSubtitleSyncPolicy.unsavableReason(500, forTitleKey: "imdb:tt1", in: [:]) == nil)
    }
}

@Suite("Subtitle Sync QA Reachability")
struct SubtitleSyncQAReachabilityTests {

    @Test("The QA subtitle seed satisfies the app-rendered gate it must pass")
    func qaSeedSatisfiesTheGate() throws {
        let root = TestSourceTree.url(#filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(
            contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
            encoding: .utf8
        )
        // The gate is `subtitlesEnabled && selectedSubtitleTrack >= 0`; seeding
        // only the text left it false, so the flag could not reach the Subtitle
        // Sync controls it exists to expose.
        #expect(source.contains("engine.selectedSubtitleTrack = 0"))
        #expect(PlayerTrackPresentationPolicy.isAppRenderedSubtitlePresentationActive(
            subtitlesEnabled: true, selectedSubtitleTrack: 0))
        #expect(PlayerTrackPresentationPolicy.isAppRenderedSubtitlePresentationActive(
            subtitlesEnabled: true, selectedSubtitleTrack: -1) == false)
    }
}
