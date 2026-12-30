import Foundation
import Testing
@testable import VPStudio

@Suite("Native default subtitle startup")
struct PlayerNativeDefaultSubtitleTests {
    private let tracks: [PlayerTitlePreferences.Track] = [
        .init(name: "English Forced", language: "en"),
        .init(name: "French", language: "fr"),
        .init(name: "English", language: "en")
    ]

    @Test func configuredLanguageTargetsFullCaptionsInsteadOfForcedOnly() {
        let index = PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty,
            candidates: tracks, languages: ["en"], usesAutomaticSelection: true)
        #expect(index == 2)
    }

    @Test func languagePriorityAndAccessibilityFallbackRetainTheirMeaning() {
        #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty,
            candidates: tracks, languages: ["fr", "en"], usesAutomaticSelection: true) == 1)
        let sdh = [tracks[0], PlayerTitlePreferences.Track(name: "English SDH", language: "en")]
        #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty,
            candidates: sdh, languages: ["en"], usesAutomaticSelection: true) == 1)
    }

    @Test func nativeAccessibilityPreferenceKeepsLanguagePriorityAndManualChoices() {
        let alternate = PlayerTitlePreferences.Track(name: "Alternate", language: "en", declaredRole: .sdh)
        let options = [alternate] + tracks
        func startup(_ languages: [String], _ saved: PlayerTitlePreferences = .empty) -> Int? {
            PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: saved, candidates: options,
                languages: languages, usesAutomaticSelection: true, prefersSDH: true)
        }
        #expect(startup(["en", "fr"]) == 0)
        #expect(startup(["fr", "en"]) == 2)
        #expect(startup(["en"], .init(subtitlesOff: true)) == nil)
        #expect(startup(["en"], .init(subtitle: tracks[2])) == nil)
        #expect(PlayerNativeSubtitlePolicy.preferredCharacteristics(for: tracks[2], systemWantsSDH: true) == nil)
        #expect(PlayerNativeSubtitlePolicy.preferredCharacteristics(for: alternate, systemWantsSDH: false)
            == PlayerNativeSubtitlePolicy.accessibilityCharacteristics)
    }

    @Test func manualOffAutomaticAndForcedOnlyAreNotReplacedWithInventedFullCaptions() {
        for languages in [[], ["ja"]] {
            #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty,
                candidates: tracks, languages: languages, usesAutomaticSelection: true) == nil)
        }
        #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty,
            candidates: tracks, languages: ["en"], usesAutomaticSelection: false) == nil)
        #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty,
            candidates: [tracks[0]], languages: ["en"], usesAutomaticSelection: true) == nil)
    }

    @Test func perTitleOffAndLanguageChoicesWinOverGlobalDefaults() {
        for choice in [PlayerTitlePreferences(subtitlesOff: true),
                       PlayerTitlePreferences(subtitle: tracks[1]),
                       PlayerTitlePreferences(subtitle: tracks[0])] {
            #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: choice,
                candidates: tracks, languages: ["en"], usesAutomaticSelection: true) == nil)
        }
        #expect(PlayerTitlePreferences.empty.encoded == nil)
    }

    @Test func defaultTargetStaysInTheBoundedTransactionRatherThanSavedPreferences() throws {
        let player = NSObject(), other = NSObject(), now = ContinuousClock.now
        let preferred = tracks[2]
        var transaction = PlayerNativeSubtitleRestoration(playerID: ObjectIdentifier(player),
            preferenceRevision: 3, defaultTrack: preferred, now: now)
        #expect(transaction.defaultTrack == preferred)
        let otherPlayer = transaction.takeAttempt(playerID: ObjectIdentifier(other), preferenceRevision: 3, now: now)
        let newerChoice = transaction.takeAttempt(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now)
        let accepted = transaction.takeAttempt(playerID: ObjectIdentifier(player), preferenceRevision: 3, now: now)
        let refreshed = transaction.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: 3, now: now)
        let expired = transaction.takeAttempt(playerID: ObjectIdentifier(player), preferenceRevision: 3, now: now.advanced(by: .seconds(2)))
        #expect(!otherPlayer && !newerChoice && accepted && refreshed && !expired)
        #expect(transaction.defaultTrack == preferred)
        #expect(PlayerTitlePreferences.empty.encoded == nil)
    }

    @Test func productionUsesTheSameAcknowledgementAndDoesNotPersistTheDefault() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("restoreTitleSubtitlePreference(defaultSubtitleLanguages: preferredSubtitleLanguages)"))
        #expect(source.contains("usesAutomaticSelection: subtitleSelectionMode == .automaticPreferred"))
        #expect(source.contains("defaultTrack: defaultIndex == nil ? nil : candidates[index]"))
        #expect(source.components(separatedBy: "restoration.defaultTrack ?? titlePlaybackPreferences.subtitle").count == 3)
        #expect(!source.contains("titlePlaybackPreferences.subtitle = candidates[index]"))
        let restore = try #require(source.range(of: "private func restoreTitleSubtitlePreference("))
        let reconcile = try #require(source.range(of: "private func reconcileNativeSubtitleRestoration(",
            range: restore.upperBound..<source.endIndex))
        let body = source[restore.lowerBound..<reconcile.lowerBound]
        let suppress = try #require(body.range(of: "isRestoringTitlePreferences = true\n        defer { isRestoringTitlePreferences = false }"))
        let accepts = try #require(body.range(of: "guard selectAVSubtitle(avSubtitleOptions[index]) else { return }"))
        let boundedDefault = try #require(body.range(of: "defaultTrack: defaultIndex == nil ? nil : candidates[index]"))
        #expect(suppress.upperBound < accepts.lowerBound && accepts.upperBound < boundedDefault.lowerBound)
    }

    @Test func matchingAutomaticDefaultsDoNotSpendTheRestorationBudget() {
        let player = NSObject(), retired = NSObject(), now = ContinuousClock.now
        let id = ObjectIdentifier(player)
        var restoration = PlayerNativeSubtitleRestoration(playerID: id, preferenceRevision: 5,
            defaultTrack: tracks[2], now: now)
        for _ in 0..<10 {
            #expect(restoration.keepsConfiguredDefault(playerID: id, preferenceRevision: 5,
                matchesSelectedOption: true, now: now))
        }
        #expect(restoration.remainingAttempts == 8 && !restoration.hasPendingCaptionRefresh)
        // A different option (including a same-language forced track) is
        // not an acknowledgement. Keep the original correction path live.
        #expect(!restoration.keepsConfiguredDefault(playerID: id, preferenceRevision: 5,
            matchesSelectedOption: false, now: now))
        let correction = restoration.takeAttempt(playerID: id, preferenceRevision: 5, now: now)
        #expect(correction)
        #expect(restoration.remainingAttempts == 7 && restoration.hasPendingCaptionRefresh)
        #expect(!restoration.keepsConfiguredDefault(playerID: id, preferenceRevision: 6,
            matchesSelectedOption: true, now: now))
        #expect(!restoration.keepsConfiguredDefault(playerID: ObjectIdentifier(retired), preferenceRevision: 5,
            matchesSelectedOption: true, now: now))
        #expect(!restoration.keepsConfiguredDefault(playerID: id, preferenceRevision: 5,
            matchesSelectedOption: true, now: now.advanced(by: .seconds(2))))
        let explicit = PlayerNativeSubtitleRestoration(playerID: id, preferenceRevision: 5, now: now)
        #expect(!explicit.keepsConfiguredDefault(playerID: id, preferenceRevision: 5,
            matchesSelectedOption: true, now: now))
    }
}
