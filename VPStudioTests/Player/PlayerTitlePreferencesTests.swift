import Foundation
import Testing
@testable import VPStudio

@Suite("Per title playback preferences", .serialized)
struct PlayerTitlePreferencesTests {
    @Test func continuingAnEpisodeKeepsViewerChoicesWithoutCopyingFileTiming() {
        let chosen = PlayerTitlePreferences(playbackRate: 1.5,
            audio: .init(name: "English", language: "eng"), subtitlesOff: false,
            subtitle: .init(name: "English", language: "en"), audioDelayMilliseconds: 250)
        let nextSaved = PlayerTitlePreferences(playbackRate: 1,
            subtitlesOff: true, audioDelayMilliseconds: -100)
        let continued = nextSaved.merging(chosen.forEpisodeContinuation)
        #expect(continued.playbackRate == 1.5)
        #expect(continued.audio?.language == "en")
        #expect(continued.subtitlesOff == false)
        #expect(continued.subtitle?.language == "en")
        #expect(chosen.forEpisodeContinuation.audioDelayMilliseconds == nil)
        #expect(continued.audioDelayMilliseconds == -100)
        #expect(PlayerTitlePreferences.empty.forEpisodeContinuation == .empty)
    }

    @Test func continuingWithCaptionsOffCannotResurrectTheNextEpisodesSavedTrack() {
        let nextSaved = PlayerTitlePreferences(subtitlesOff: false,
            subtitle: .init(name: "French", language: "fr"))
        let continued = nextSaved.merging(PlayerTitlePreferences(subtitlesOff: true).forEpisodeContinuation)
        #expect(continued.subtitlesOff == true)
        #expect(continued.subtitle == nil)
    }

    @Test func continuationPreferencesAreScopedToTheAcceptedEpisodeAndPersisted() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("continuedTitlePreferences = (key, titlePlaybackChoices.forEpisodeContinuation)"))
        #expect(source.contains("if playbackStartDefaults.rememberChoices, titlePlaybackChoices.forEpisodeContinuation != .empty,"))
        #expect(!source.contains("if hasLoadedTitlePreferences, let key = PlayerTitlePreferences.storageKey"))
        #expect(source.contains("let inherited = continuedTitlePreferences?.key == key"))
        #expect(source.contains("titlePlaybackChoices = snapshot.choices(inheriting: inherited, live: titlePlaybackChoices,"))
        #expect(source.contains("if changedDuringLoad || hasPendingLiveChoices || inherited != .empty { persistTitlePlaybackPreferences() }"))
    }

    @Test func defaultTrackSelectionNormalizesLanguagesAndAvoidsForcedOrCommentary() {
        let tracks: [PlayerTitlePreferences.Track] = [
            .init(name: "English", language: "eng"),
            .init(name: "French Commentary", language: "fra"),
            .init(name: "French Forced", language: "fr"),
            .init(name: "French SDH", language: "fr"),
            .init(name: "French", language: "fra")
        ]
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: tracks, languages: ["fr-CA", "en"]) == 4)
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: Array(tracks.prefix(4)), languages: ["fra"]) == 3)
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: Array(tracks.prefix(3)), languages: ["fr"]) == nil)
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: tracks, languages: ["und"]) == nil)
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: tracks, languages: []) == nil)
    }

    @Test func aLanguageDefaultDoesNotPickDescriptionAndSavedDescriptionDoesNotBecomeTheMainMix() {
        let description = PlayerTitlePreferences.Track(name: "English Audio Description", language: "eng")
        let main = PlayerTitlePreferences.Track(name: "English", language: "en")
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: [description, main], languages: ["en-US"]) == 1)
        #expect(PlayerTitlePreferences.Track.preferredIndex(in: [description], languages: ["en"]) == nil)
        #expect(description.matchingIndex(in: [main]) == nil)
        #expect(main.matchingIndex(in: [description]) == nil)
        #expect(description.matchingIndex(in: [main, .init(name: "Described Video", language: "en")]) == 1)
    }

    @Test func compatibilityDefaultsStayBelowExplicitTitleChoicesAndOff() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("savedTrackLanguageDefaults = trackLanguageDefaults(audio: snapshot.audioLanguage, subtitles: snapshot.subtitleLanguage)"))
        #expect(source.contains("preferredLanguages: playbackTrackLanguageDefaults.subtitles"))
        #expect(source.contains("titlePlaybackPreferences.audio == nil && activeEngine == .ksPlayer"))
        #expect(source.contains("titlePlaybackPreferences.subtitle == nil && activeEngine == .ksPlayer"))
        let start = try #require(source.range(of: "private func restoreTitleSubtitlePreference("))
        let off = try #require(source.range(of: "if titlePlaybackPreferences.subtitlesOff == true", range: start.upperBound..<source.endIndex))
        let fallback = try #require(source.range(of: "languages: playbackTrackLanguageDefaults.subtitles", range: start.upperBound..<source.endIndex))
        #expect(off.lowerBound < fallback.lowerBound)
    }
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Playback preferences must not use Keychain") }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    @Test func movieAndEpisodeKeysAreStableAndUnambiguous() throws {
        let movie = try #require(PlayerTitlePreferences.storageKey(mediaID: "tt123", episodeID: nil))
        #expect(movie == PlayerTitlePreferences.storageKey(mediaID: "tt123", episodeID: nil))
        #expect(movie != PlayerTitlePreferences.storageKey(mediaID: "tt124", episodeID: nil))
        #expect(movie != PlayerTitlePreferences.storageKey(mediaID: "tt123", episodeID: "s1e1"))
        #expect(PlayerTitlePreferences.storageKey(mediaID: "a#b", episodeID: "c") != PlayerTitlePreferences.storageKey(mediaID: "a", episodeID: "b#c"))
        #expect(!movie.contains("tt123"))
        for mediaID in [nil, "", "https://example.com/movie?token=do-not-store", String(repeating: "a", count: 513)] {
            #expect(PlayerTitlePreferences.storageKey(mediaID: mediaID, episodeID: nil) == nil)
        }
    }

    @Test func supportsEveryExistingMacSpeedWithoutInventingAnotherRange() {
        #expect(PlayerControlPreferences.playbackSpeeds == [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3])
    }

    @Test(arguments: PlayerControlPreferences.playbackSpeeds)
    func speedAndSemanticTracksRoundTrip(_ rate: Float) {
        let value = PlayerTitlePreferences(playbackRate: rate,
            audio: .init(name: "Commentary", language: "eng"), subtitlesOff: false,
            subtitle: .init(name: "English SDH", language: "en-US"))
        #expect(PlayerTitlePreferences.decode(value.encoded) == value)
    }

    @Test func offIsNotTheSameAsAutomaticAndCannotRetainAnOldTrack() {
        let off = PlayerTitlePreferences(subtitlesOff: true, subtitle: .init(name: "French", language: "fr"))
        #expect(PlayerTitlePreferences.decode(off.encoded).subtitlesOff == true)
        #expect(PlayerTitlePreferences.decode(off.encoded).subtitle == nil)
        #expect(PlayerTitlePreferences.decode(nil).subtitlesOff == nil)
        #expect(PlayerTitlePreferences.empty.encoded == nil)
    }

    @Test func nativeStartupReconciliationIsBoundedAndDoesNotConsumeAnotherSessionOrChoice() {
        let first = NSObject(), second = NSObject()
        let now = ContinuousClock.now
        var restoration = PlayerNativeSubtitleRestoration(playerID: ObjectIdentifier(first), preferenceRevision: 7, now: now)
        let otherPlayer = restoration.takeAttempt(playerID: ObjectIdentifier(second), preferenceRevision: 7, now: now)
        let newerChoice = restoration.takeAttempt(playerID: ObjectIdentifier(first), preferenceRevision: 8, now: now)
        #expect(!otherPlayer)
        #expect(!newerChoice)
        #expect(restoration.remainingAttempts == 8)
        for _ in 0..<8 {
            let accepted = restoration.takeAttempt(playerID: ObjectIdentifier(first), preferenceRevision: 7, now: now)
            #expect(accepted)
        }
        let exhausted = restoration.takeAttempt(playerID: ObjectIdentifier(first), preferenceRevision: 7, now: now)
        #expect(!exhausted)
    }

    @Test func nativeStartupReconciliationExpiresEvenWhenTheMovieStaysPaused() {
        let player = NSObject(), now = ContinuousClock.now
        var restoration = PlayerNativeSubtitleRestoration(playerID: ObjectIdentifier(player), preferenceRevision: 0, now: now)
        let beforeDeadline = restoration.takeAttempt(playerID: ObjectIdentifier(player), preferenceRevision: 0,
                                                     now: now.advanced(by: .milliseconds(1_999)))
        let atDeadline = restoration.takeAttempt(playerID: ObjectIdentifier(player), preferenceRevision: 0,
                                                 now: now.advanced(by: .seconds(2)))
        #expect(beforeDeadline)
        #expect(!atDeadline)
    }

    @Test func nativeCaptionRefreshAcknowledgesOnlyItsPendingCurrentSelection() {
        let player = NSObject(), other = NSObject(), now = ContinuousClock.now
        var restoration = PlayerNativeSubtitleRestoration(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now)
        let unrequested = restoration.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now)
        #expect(!unrequested)
        let attempt = restoration.takeAttempt(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now)
        #expect(attempt && restoration.hasPendingCaptionRefresh)
        let wrongPlayer = restoration.takeCaptionRefresh(playerID: ObjectIdentifier(other), preferenceRevision: 4, now: now)
        let newerChoice = restoration.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: 5, now: now)
        let expired = restoration.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now.advanced(by: .seconds(2)))
        #expect(!wrongPlayer && !newerChoice && !expired && restoration.hasPendingCaptionRefresh)
        let accepted = restoration.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now)
        #expect(accepted && !restoration.hasPendingCaptionRefresh)
        let duplicate = restoration.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: 4, now: now)
        #expect(!duplicate)
    }

    @Test func nativeRestorationObservesTheActualItemAndLeavesLaterNativeSelectionsAlone() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("publisher(for: AVPlayerItem.mediaSelectionDidChangeNotification)"))
        #expect(source.contains("player.currentItem === item"))
        let start = try #require(source.range(of: "private func reconcileNativeSubtitleRestoration(for player: AVPlayer)"))
        let end = try #require(source.range(of: "private func loadPrivacyPreferences()", range: start.upperBound..<source.endIndex))
        let body = String(source[start.lowerBound..<end.lowerBound])
        #expect(body.contains("acceptsPlayerLifecycleCallbacks, isCurrentAVPlayer(player)"))
        #expect(body.contains("!nativeApplePlayer.isPresented, !nativeApplePlayer.isTransitioning"))
        #expect(body.contains("mediaSelectionCriteriaCanBeAppliedAutomatically(to: group)"))
        let identity = try #require(body.range(of: "let playerID = ObjectIdentifier(player)"))
        #expect(body[identity.upperBound...].contains(
            "restoration.takeAttempt(playerID: playerID, preferenceRevision: titlePreferenceRevision)"))
        #expect(body.contains("selectSubtitlesOff()"))
        #expect(body.contains(#"PlayerNativeSubtitlePolicy.matchingIndex(for: saved, in: avSubtitleOptions.map(\.subtitlePreference))"#))
        #expect(body.contains("selectAVSubtitle(avSubtitleOptions[index])"))
        #expect(body.contains("guard matchesSavedChoice,"))
        #expect(body.contains("restoration.takeCaptionRefresh(playerID: ObjectIdentifier(player), preferenceRevision: titlePreferenceRevision)"))
        #expect(body.contains("nativeApplePlayer.refreshEmbeddedCaptions(for: item)"))
        #expect(!source.contains("appliesMediaSelectionCriteriaAutomatically = false"))
        let restoreStart = try #require(source.range(of: "private func restoreTitleSubtitlePreference("))
        let restore = String(source[restoreStart.lowerBound..<start.lowerBound])
        #expect(restore.contains("guard restoredTitleSubtitlePlayerID != playerID else { return }"))
        let hydration = try #require(restore.range(of: "guard avSubtitleGroup != nil || !bitmapCandidates.isEmpty else { return }"))
        let consumed = try #require(restore.range(of: "restoredTitleSubtitlePlayerID = playerID"))
        #expect(hydration.lowerBound < consumed.lowerBound)
        #expect(restore.contains("else if engine.subtitlesEnabled || selectedKSSubtitleID != nil"))
        for signature in ["private func rememberTitleAudio", "private func rememberTitleSubtitle(_ track:",
                          "private func prepareForControlSheetPresentation"] {
            let begin = try #require(source.range(of: signature))
            let finish = try #require(source.range(of: "\n    }", range: begin.upperBound..<source.endIndex))
            #expect(source[begin.lowerBound..<finish.lowerBound].contains("nativeSubtitleRestoration = nil"))
        }
    }

    @Test func invalidStoredDataAndUnboundedValuesDoNotControlThePlayer() {
        for value in ["not json", "[]", String(repeating: "x", count: 8_193)] {
            #expect(PlayerTitlePreferences.decode(value) == .empty)
        }
        for rate: Float in [-1, 0, 1.1, 100, .infinity, .nan] {
            #expect(PlayerTitlePreferences(playbackRate: rate).normalized.playbackRate == nil)
        }
        let track = PlayerTitlePreferences.Track(name: String(repeating: "x", count: 900), language: "und")
        #expect(track.name.count == 256)
        #expect(track.language == nil)
        #expect(PlayerTitlePreferences.Track(name: "https://example.com/sub?token=secret", language: "https://bad").name.isEmpty)
        #expect(PlayerTitlePreferences.Track(name: "track", language: "https://bad").language == nil)
    }

    @Test func languageAliasesSurviveEngineAndSourceChanges() {
        let en = PlayerTitlePreferences.Track(name: "eng", language: "eng")
        let candidates = [PlayerTitlePreferences.Track(name: "French", language: "fra"), .init(name: "English", language: "en_US")]
        #expect(en.language == "en")
        #expect(en.matchingIndex(in: candidates) == 1)
        #expect(PlayerTitlePreferences.Track(name: "fra", language: "fra").matchingIndex(in: candidates) == 0)
    }

    @Test func matchingDoesNotGuessACommentaryForcedOrAmbiguousTrack() {
        let main = PlayerTitlePreferences.Track(name: "English", language: "en")
        let commentary = PlayerTitlePreferences.Track(name: "Director Commentary", language: "en")
        let forced = PlayerTitlePreferences.Track(name: "English Forced", language: "en")
        #expect(main.matchingIndex(in: [commentary, forced]) == nil)
        #expect(commentary.matchingIndex(in: [forced, commentary, main]) == 1)
        #expect(main.matchingIndex(in: [.init(name: "English 5.1", language: "en"), .init(name: "English Stereo", language: "en")]) == nil)
        #expect(main.matchingIndex(in: [.init(name: "English", language: "fr")]) == nil)
    }

    @Test func choicesMadeDuringLoadingMergeWithoutDroppingOtherFields() {
        let saved = PlayerTitlePreferences(playbackRate: 1.25, audio: .init(name: "French", language: "fr"), subtitlesOff: true)
        let merged = saved.merging(.init(playbackRate: 1.75))
        #expect(merged.playbackRate == 1.75)
        #expect(merged.audio == saved.audio)
        #expect(merged.subtitlesOff == true)
        let selected = saved.merging(.init(subtitlesOff: false, subtitle: .init(name: "English", language: "en")))
        #expect(selected.subtitlesOff == false)
        #expect(selected.subtitle?.language == "en")
    }

    @Test func captionPositionFollowsThisEpisodeWithoutChangingOtherChoices() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "series", episodeID: "s2e6"))
        let next = try #require(PlayerTitlePreferences.storageKey(mediaID: "series", episodeID: "s2e7"))
        let value = PlayerTitlePreferences(playbackRate: 1.25, subtitlesOff: false, subtitlePosition: 37)
        try await settings.savePlayerTitlePreferences(value, forKey: key)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        let read = try await reopened.playerTitlePreferences(forKey: key)
        #expect(read == value && read.forEpisodeContinuation.subtitlePosition == nil)
        #expect(try await reopened.playerTitlePreferences(forKey: next) == .empty)
        #expect(read.merging(.init(playbackRate: 1.5)).subtitlePosition == 37)
        #expect(read.merging(.init(subtitlePosition: 95)).subtitlePosition == 95)
        try await settings.setValue("false", forKey: SettingsKeys.rememberTitleChoices)
        try await settings.savePlayerTitlePreferences(.init(subtitlePosition: 20), forKey: key)
        #expect(try await settings.playerTitlePreferences(forKey: key) == .empty)
        try await settings.setValue("true", forKey: SettingsKeys.rememberTitleChoices)
        #expect(try await settings.playerTitlePreferences(forKey: key) == value)
        var reset = read
        reset.subtitlePosition = nil
        try await settings.savePlayerTitlePreferences(reset, forKey: key)
        #expect(try await settings.playerTitlePreferences(forKey: key) == reset)
        #expect(PlayerTitlePreferences.decode(#"{"playbackRate":1.25,"subtitlesOff":false}"#) == reset)
        #expect(PlayerTitlePreferences.decode(#"{"playbackRate":1.25,"subtitlesOff":false,"subtitlePosition":99}"#) == reset)
    }

    @Test func storePersistsAcrossManagersAndIsolatesTitlesAndEpisodes() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let movie = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: nil))
        let episode = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: "episode"))
        let value = PlayerTitlePreferences(playbackRate: 1.75, audio: .init(name: "French", language: "fr"), subtitlesOff: true)
        try await settings.setValue("preserve", forKey: "unrelated.preference")
        try await settings.savePlayerTitlePreferences(value, forKey: movie)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reopened.playerTitlePreferences(forKey: movie) == value)
        #expect(try await reopened.playerTitlePreferences(forKey: episode) == .empty)
        try await reopened.savePlayerTitlePreferences(.empty, forKey: movie)
        #expect(try await reopened.playerTitlePreferences(forKey: movie) == .empty)
        #expect(try await reopened.getValue(forKey: "unrelated.preference") == "preserve")
    }

    @Test func guestModeNeitherLoadsNorOverwritesPersonalChoices() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: nil))
        try await settings.savePlayerTitlePreferences(.init(playbackRate: 1.25), forKey: key)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        #expect(try await settings.playerTitlePreferences(forKey: key) == .empty)
        try await settings.savePlayerTitlePreferences(.init(playbackRate: 3), forKey: key)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: false)
        #expect(try await settings.playerTitlePreferences(forKey: key).playbackRate == 1.25)
        try await settings.savePlayerTitlePreferences(.empty, forKey: "unrelated.preference")
        #expect(try await settings.getValue(forKey: "unrelated.preference") == nil)
    }

    @Test func staleResetGenerationCannotResurrectPlaybackChoices() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets(), mutationGate: gate, mutationGeneration: 0)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()
        let key = try #require(PlayerTitlePreferences.storageKey(mediaID: "movie", episodeID: nil))
        await #expect(throws: DataMutationGateError.staleGeneration) {
            try await settings.savePlayerTitlePreferences(.init(playbackRate: 1.75), forKey: key)
        }
        #expect(try await database.getSetting(key: key) == nil)
    }

    @Test func productionSelectorsAndStartupUseTheDurableStore() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(source.contains("await loadTitlePlaybackPreferences(preparationID: preparationID)"))
        #expect(source.contains("restoreTitleAudioPreference()"))
        #expect(source.contains("restoreTitleSubtitlePreference()"))
        let native = try #require(source.range(of: "private func selectAVAudio("))
        let compatibility = try #require(source.range(of: "private func selectEngineAudio("))
        #expect(source[native.lowerBound..<compatibility.lowerBound].contains("rememberTitleAudio(track.audioPreference)"))
        #expect(source[compatibility.lowerBound...].contains("rememberTitleAudio(track.audioPreference)"))
        let loadedStart = try #require(source.range(of: "private func selectExternalSubtitle(index:"))
        let loadedEnd = try #require(source.range(of: "private func selectSubtitlesOff", range: loadedStart.upperBound..<source.endIndex))
        #expect(source[loadedStart.lowerBound..<loadedEnd.lowerBound].contains("rememberTitleSubtitle(track.subtitlePreference)"))
        let installStart = try #require(source.range(of: "try installDownloadedSubtitle(prepared, file: file, key: catalogKey)\n                subtitleSelectionMode = .manual"))
        let installEnd = try #require(source.range(of: "closeSubtitlePicker()", range: installStart.upperBound..<source.endIndex))
        let manualInstall = source[installStart.lowerBound..<installEnd.lowerBound]
        #expect(manualInstall.contains("$0.id == engine.selectedSubtitleTrack"))
        #expect(manualInstall.contains("rememberTitleSubtitle(track.subtitlePreference)"))
        let off = try #require(source.range(of: "private func selectSubtitlesOff"))
        let offEnd = try #require(source.range(of: "\n    private ", range: off.upperBound..<source.endIndex))
        #expect(source[off.lowerBound..<offEnd.lowerBound].contains("rememberTitleSubtitle(nil)"))
        #expect(source.contains(".onChange(of: engine.playbackRate)"))
        #expect(source.contains("Forget Saved Playback Choices"))
        let menuStart = try #require(source.range(of: "private var playbackSpeedMenu: some View"))
        let menuEnd = try #require(source.range(of: "private func deckToolLabel", range: menuStart.upperBound..<source.endIndex))
        let menu = source[menuStart.lowerBound..<menuEnd.lowerBound]
        let choices = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerDockSpeed.swift"), encoding: .utf8)
        #expect(menu.contains("PlayerDockSpeedChoices(engine: engine"))
        #expect(choices.contains("LazyVGrid"))
        #expect(menu.contains("dynamicTypeSize.isAccessibilitySize ? 520"))
        #expect(menu.contains("dynamicTypeSize.isAccessibilitySize ? 560"))
        #expect(choices.contains("count: 3"))
        #expect(choices.contains("minHeight: VPSpace.minTapTarget"))
    }

    @Test func compatibilityRestorationWaitsForHydrationAndChecksDecoderIdentityBeforeSelection() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let restoreStart = try #require(source.range(of: "private func restoreTitleSubtitlePreference("))
        let restoreEnd = try #require(source.range(of: "private func loadPrivacyPreferences()", range: restoreStart.upperBound..<source.endIndex))
        let restore = String(source[restoreStart.lowerBound..<restoreEnd.lowerBound])
        let hydration = try #require(restore.range(of: "guard selectKSSubtitle(ksSubtitleOptions[index]) else { return }"))
        let consume = try #require(restore.range(of: "restoredTitleSubtitlePlayerID = playerID", range: hydration.upperBound..<restore.endIndex))
        #expect(hydration.lowerBound < consume.lowerBound)
        let selectStart = try #require(source.range(of: "private func selectKSSubtitle(_ track: KSSubtitleOption)"))
        let selectEnd = try #require(source.range(of: "private func selectExternalSubtitle", range: selectStart.upperBound..<source.endIndex))
        let select = String(source[selectStart.lowerBound..<selectEnd.lowerBound])
        let owner = try #require(select.range(of: "choice.owns($0, in: scope)"))
        let decoder = try #require(select.range(of: "let subtitleInfo = PlayerCompatibilityTrackChoice.captionRenderer(for: mediaTrack,"))
        #expect(owner.lowerBound < decoder.lowerBound)
        let model = try #require(select.range(of: "model.select(subtitleInfo)"))
        #expect(decoder.lowerBound < model.lowerBound)
        #expect(!select.contains("mediaTrack.isEnabled = true"))
    }
}
