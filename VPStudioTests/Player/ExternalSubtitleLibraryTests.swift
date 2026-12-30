import Foundation
import Testing
#if os(visionOS)
import SwiftUI
import UIKit
#endif
@testable import VPStudio

@Suite("Session subtitle library")
@MainActor
struct ExternalSubtitleLibraryTests {
    @Test func removalReviewCannotDeleteTranslationsOrASelectionItDidNotShow() throws {
        let engine = VPPlayerEngine()
        engine.currentTime = 4.5
        let session = UUID()
        let timeline = SubtitleCueTimeline(cues: [.init(id: 1, startTime: 4, endTime: 8, text: "Original cue")])
        func original(_ number: Int32, _ name: String) throws -> Int {
            try engine.addEmbeddedTextCopy(timeline, session: session, track: number, name: name, language: "en")
        }
        func translate(_ id: Int, language: SubtitleTranslationLanguage, text: String) throws -> Int {
            engine.selectSubtitleTrack(id)
            let source = try #require(engine.subtitleTranslationSource)
            return try engine.installSubtitleTranslation(
                [.init(id: 1, startTime: 4, endTime: 8, text: text)], from: source, language: language)
        }

        let first = try original(1, "First")
        let second = try original(2, "Second")
        let french = try translate(first, language: .french, text: "Premier")
        let unrelated = try translate(second, language: .french, text: "Deuxième")
        engine.selectSubtitleTrack(french)
        let preview = try #require(engine.loadedSubtitleRemoval(for: first))
        #expect(preview.dependentTranslations == 1 && preview.turnsOffSubtitles && !preview.isCurrentTrack)
        #expect(engine.subtitleTracks.map(\.id) == [first, second, french, unrelated])
        let german = try translate(first, language: .german, text: "Erster")
        #expect(!engine.confirmLoadedSubtitleRemoval(preview))
        #expect(engine.subtitleTracks.contains { $0.id == german })
        engine.selectSubtitleTrack(german)
        let currentReview = try #require(engine.loadedSubtitleRemoval(for: first))
        #expect(currentReview.dependentTranslations == 2 && currentReview.turnsOffSubtitles)
        engine.selectSubtitleTrack(unrelated)
        #expect(!engine.confirmLoadedSubtitleRemoval(currentReview))
        let revised = try #require(engine.loadedSubtitleRemoval(for: first))
        #expect(!revised.turnsOffSubtitles)
        #expect(engine.confirmLoadedSubtitleRemoval(revised))
        #expect(engine.subtitleTracks.map(\.id) == [second, unrelated])
        #expect(engine.selectedSubtitleTrack == unrelated && engine.currentSubtitleText == "Deuxième")

        let other = try #require(engine.loadedSubtitleRemoval(for: second))
        #expect(other.dependentTranslations == 1 && other.turnsOffSubtitles)
        #expect(engine.confirmLoadedSubtitleRemoval(other))
        #expect(engine.subtitleTracks.isEmpty && !engine.subtitlesEnabled)
        #expect(engine.currentSubtitleText == nil && engine.currentTime == 4.5 && !engine.isPlaying)
    }

    @Test func aRemovalReviewCannotApplyToARetiredVideoWithTheSameTrackID() throws {
        let engine = VPPlayerEngine()
        let timeline = SubtitleCueTimeline(cues: [.init(id: 1, startTime: 4, endTime: 8, text: "Caption")])
        let first = try engine.addEmbeddedTextCopy(timeline, session: UUID(), track: 1, name: "English", language: "en")
        let requested = try #require(engine.loadedSubtitleRemoval(for: first))
        engine.resetSessionState(loadedSubtitleOwner: UUID())
        let replacement = try engine.addEmbeddedTextCopy(timeline, session: UUID(), track: 1, name: "English", language: "en")
        #expect(replacement == first)
        #expect(!engine.confirmLoadedSubtitleRemoval(requested))
        #expect(engine.subtitleTracks.map(\.id) == [replacement])
    }

    #if os(visionOS)
    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [true, false])
    func loadedSubtitleRemovalReviewRendersTheExactConsequences(size: DynamicTypeSize, isCurrent: Bool) throws {
        let width: CGFloat = size.isAccessibilitySize ? 410 : 580
        var actions = 0
        let removal = PlayerLoadedSubtitleRemoval(trackID: 10, title: "English — Complete Dialogue and Sound Cues",
            revision: 8, isTranslation: false, isCurrentTrack: false, dependentTranslations: 2, turnsOffSubtitles: true)
        let review = PlayerLoadedSubtitleRemovalReview(removal: removal, isCurrent: isCurrent,
            cancel: { actions += 1 }, remove: { actions += 1 })
            .padding(VPSpace.roomy)
            .frame(width: width)
            .background(VPColor.abyss)
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size)
        let renderer = ImageRenderer(content: review)
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width && image.size.height > width / 3 && actions == 0)
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_LOADED_SUBTITLE_REMOVAL_RENDER"] {
            let name = "review-\(size)-\(isCurrent ? "current" : "stale").png"
            try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
        }
    }
    #endif

    @Test func sourceHandoffRetiresOpenCaptionEditsBeforeTheReplacementDecoderStarts() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = VPPlayerEngine()
        let owner = UUID()
        engine.resetSessionState(loadedSubtitleOwner: owner)
        engine.currentTime = 5
        let original = try await attach(fixture(directory, fileID: 22, text: "Caption before handoff"), to: engine)
        let oldTiming = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(500, for: oldTiming))
        let oldTranslation = try #require(engine.subtitleTranslationSource)

        engine.invalidatePendingSubtitleMutations()
        #expect(engine.selectedSubtitleTrack == original)
        #expect(engine.currentSubtitleText == "Caption before handoff")
        #expect(engine.currentTime == 5)
        #expect(!engine.setExternalSubtitleTiming(1_000, for: oldTiming))
        #expect(throws: SubtitleTranslationError.sourceChanged) { try engine.validateTranslationSource(oldTranslation) }

        engine.resetSessionState(loadedSubtitleOwner: owner)
        let newTiming = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.externalSubtitleTiming(for: newTiming)?.milliseconds == 500)
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == "Caption before handoff")
    }

    @Test func samePlayerRetryKeepsTheSelectedTranslationAndReevaluatesAtTheNewClock() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = VPPlayerEngine()
        let owner = UUID()
        engine.resetSessionState(loadedSubtitleOwner: owner)
        engine.currentTime = 4.5
        engine.isPlaying = true
        engine.isPlaybackRequested = true
        let incoming = try fixture(directory, fileID: 20, text: "Line from the original file")
        let original = try await attach(incoming, to: engine)
        let priorSelection = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(500, for: priorSelection))
        let pendingTranslation = try #require(engine.subtitleTranslationSource)
        let translated = try engine.installSubtitleTranslation(
            [.init(id: 1, startTime: 4, endTime: 8, text: "Zeile aus dem Original")],
            from: pendingTranslation, language: .german)
        engine.selectSubtitleTrack(translated)
        let oldTimingControl = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.currentSubtitleText == "Zeile aus dem Original")
        try FileManager.default.removeItem(at: #require(incoming.downloadURL))

        engine.resetSessionState(loadedSubtitleOwner: owner)

        #expect(engine.hasSelectedLoadedTextSubtitle && engine.selectedSubtitleTrack == translated)
        #expect(engine.subtitleTracks.map(\.id) == [original, translated])
        #expect(engine.loadedSubtitleTrackID(for: .openSubtitles(20)) == original)
        #expect(engine.currentSubtitleText == nil && engine.currentTime == 0)
        #expect(!engine.isPlaying && !engine.isPlaybackRequested)
        #expect(!engine.setExternalSubtitleTiming(0, for: oldTimingControl))
        #expect(throws: SubtitleTranslationError.sourceChanged) { try engine.validateTranslationSource(pendingTranslation) }
        let currentTimingControl = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.externalSubtitleTiming(for: currentTimingControl)?.milliseconds == 500)
        engine.updateSubtitleText(at: 3.25)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 3.5)
        #expect(engine.currentSubtitleText == "Zeile aus dem Original")
        engine.updateSubtitleText(at: 7.5)
        #expect(engine.currentSubtitleText == nil)

        engine.resetSessionState(loadedSubtitleOwner: UUID())
        #expect(engine.subtitleTracks.isEmpty && engine.selectedSubtitleTrack == -1)
        #expect(!engine.hasSelectedLoadedTextSubtitle && !engine.subtitlesEnabled)
        #expect(engine.loadedSubtitleTrackID(for: .openSubtitles(20)) == nil)
    }

    @Test func aRetryKeepsLocalFilesLoadedWithoutMistakingOffForASelection() throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let external = try fixture(directory, fileID: 1, text: "Local captions")
        let path = try #require(external.downloadURL)
        let originalData = try Data(contentsOf: path)
        let loaded = try PreparedExternalSubtitle.loadLocalFile(path)
        let engine = VPPlayerEngine()
        let owner = UUID()
        engine.resetSessionState(loadedSubtitleOwner: owner)
        let trackID = try engine.addPreparedExternalSubtitle(loaded, key: .localFile(loaded.subtitle.id))
        engine.selectSubtitleTrack(trackID)
        engine.selectSubtitleTrack(-1)
        engine.resetSessionState(loadedSubtitleOwner: owner)
        #expect(engine.isLocalFileSubtitleTrack(trackID))
        #expect(!engine.hasSelectedLoadedTextSubtitle && engine.currentSubtitleText == nil)
        #expect(engine.selectedSubtitleTrack == -1 && !engine.subtitlesEnabled)

        engine.currentTime = 5
        engine.selectSubtitleTrack(trackID)
        #expect(engine.currentSubtitleText == "Local captions")
        engine.resetSessionState()
        #expect(engine.subtitleTracks.isEmpty && engine.currentSubtitleText == nil)
        #expect(try Data(contentsOf: path) == originalData)
    }

    @Test func installingAnotherLanguageKeepsOriginalAndTranslationAtThePausedPlayhead() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let english = try fixture(directory, fileID: 1, language: "en", text: "The first caption")
        let french = try fixture(directory, fileID: 2, language: "fr", text: "Le deuxième sous-titre")
        let engine = VPPlayerEngine()
        engine.currentTime = 4.5
        let first = try await attach(english, to: engine)
        let source = try #require(engine.subtitleTranslationSource)
        let translated = try engine.installSubtitleTranslation(
            [.init(id: 1, startTime: 4, endTime: 8, text: "Die erste Zeile")], from: source, language: .german)
        engine.selectSubtitleTrack(translated)
        #expect(engine.currentSubtitleText == "Die erste Zeile")

        let second = try await attach(french, to: engine)
        #expect(engine.subtitleTracks.map(\.id) == [first, translated, second])
        #expect(engine.currentSubtitleText == "Le deuxième sous-titre")
        // Like PlayerView's temporary-file rotation: parsed tracks no
        // longer rely on the first download remaining on disk.
        try FileManager.default.removeItem(at: #require(english.downloadURL))
        engine.selectSubtitleTrack(first)
        #expect(engine.currentSubtitleText == "The first caption")
        engine.selectSubtitleTrack(translated)
        #expect(engine.currentSubtitleText == "Die erste Zeile")
        engine.updateSubtitleText(at: 8)
        #expect(engine.currentSubtitleText == nil)
        engine.updateSubtitleText(at: 4)
        #expect(engine.currentSubtitleText == "Die erste Zeile")
        #expect(engine.currentTime == 4.5 && !engine.isPlaybackRequested && !engine.isPlaying)
    }

    @Test func fullLibraryDoesNotChangeSelectionOrKeepTheRejectedDownload() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = VPPlayerEngine()
        engine.currentTime = 4.5
        let limit = VPPlayerEngine.maximumLoadedSourceSubtitles
        for id in 1...limit {
            _ = try await attach(fixture(directory, fileID: id, text: "Line \(id)"), to: engine)
        }
        let revision = engine.subtitleTranslationRevision
        let selection = engine.selectedSubtitleTrack
        #expect(!engine.hasSpaceForAnotherSourceSubtitle)

        let duplicate = try fixture(directory, fileID: limit, text: "Conflicting duplicate")
        let duplicateID = try await attach(duplicate, to: engine)
        #expect(duplicateID == selection)
        #expect(engine.subtitleTranslationRevision == revision)
        #expect(engine.currentSubtitleText == "Line \(limit)")

        let refused = try fixture(directory, fileID: limit + 1, text: "Not installed")
        let refusedURL = try #require(refused.downloadURL)
        let ownedURL = try #require(duplicate.downloadURL)
        await #expect(throws: ExternalSubtitlePreparationError.trackLibraryFull) {
            try await ExternalSubtitleDownloadTransaction.validateAndCommit(refused, preserving: ownedURL, isCurrent: { true }) { prepared, _ in
                _ = try engine.addPreparedExternalSubtitle(prepared, key: .direct(refused))
            }
        }
        #expect(!FileManager.default.fileExists(atPath: refusedURL.path))
        #expect(FileManager.default.fileExists(atPath: ownedURL.path))
        #expect(engine.subtitleTranslationRevision == revision && engine.selectedSubtitleTrack == selection)
        #expect(engine.subtitleTracks.count == limit && engine.currentSubtitleText == "Line \(limit)")
    }

    @Test func removingAnOriginalOnlyDiscardsItsOwnTranslationsAndDoesNotReuseIDs() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = VPPlayerEngine()
        engine.currentTime = 4.5
        let first = try await attach(fixture(directory, fileID: 1, text: "First"), to: engine)
        let firstSource = try #require(engine.subtitleTranslationSource)
        let firstTranslation = try engine.installSubtitleTranslation(
            [.init(id: 1, startTime: 4, endTime: 8, text: "Premier")], from: firstSource, language: .french)
        let second = try await attach(fixture(directory, fileID: 2, text: "Second"), to: engine)
        let secondSource = try #require(engine.subtitleTranslationSource)
        let secondTranslation = try engine.installSubtitleTranslation(
            [.init(id: 1, startTime: 4, endTime: 8, text: "Deuxième")], from: secondSource, language: .french)
        engine.selectSubtitleTrack(secondTranslation)
        let firstLabel = "French · Translated from en-1.srt"
        let secondLabel = "French · Translated from en-2.srt"
        #expect(engine.subtitleTracks.first { $0.id == firstTranslation }?.name == firstLabel)
        #expect(engine.subtitleTracks.first { $0.id == secondTranslation }?.name == secondLabel)
        let native = try #require(engine.nativeLoadedSubtitleSnapshot)
        #expect(native.preferredID == secondTranslation)
        let nativeFirst = try #require(native.sources.first { $0.id == firstTranslation })
        let nativeSecond = try #require(native.sources.first { $0.id == secondTranslation })
        #expect(NativeLoadedSubtitleHLS.Choice(source: nativeFirst, track: 5).name == "\(firstLabel) · Loaded 6")
        #expect(NativeLoadedSubtitleHLS.Choice(source: nativeSecond, track: 6).name == "\(secondLabel) · Loaded 7")

        #expect(engine.removeLoadedSubtitleTrack(first))
        #expect(engine.subtitleTracks.map(\.id) == [second, secondTranslation])
        #expect(engine.subtitleTracks.last?.name == secondLabel)
        #expect(engine.loadedSubtitleTrackID(for: .openSubtitles(1)) == nil)
        #expect(engine.currentSubtitleText == "Deuxième")
        #expect(!engine.removeLoadedSubtitleTrack(firstTranslation))

        #expect(engine.removeLoadedSubtitleTrack(second))
        #expect(engine.subtitleTracks.isEmpty && !engine.subtitlesEnabled && engine.currentSubtitleText == nil)
        let new = try await attach(fixture(directory, fileID: 3, text: "Third"), to: engine)
        #expect(new > secondTranslation)
        #expect(engine.currentSubtitleText == "Third" && engine.currentTime == 4.5)
        #expect(throws: SubtitleTranslationError.sourceChanged) { try engine.validateTranslationSource(secondSource) }
    }

    @Test func identicalAndLongOriginalNamesGetStableSingleLineTranslationChoices() throws {
        let engine = VPPlayerEngine()
        let owner = UUID()
        engine.resetSessionState(loadedSubtitleOwner: owner)
        engine.currentTime = 5
        let session = UUID()
        let original = "Cut\nA \u{202E}" + String(repeating: "é", count: 130)
        func add(originalTrack: Int32, dialogue: String) throws -> (Int, Int) {
            let cues = [SubtitleParser.SubtitleCue(id: 1, startTime: 4, endTime: 8, text: "Hello")]
            let originalID = try engine.addEmbeddedTextCopy(SubtitleCueTimeline(cues: cues),
                session: session, track: originalTrack, name: original, language: "en")
            engine.selectSubtitleTrack(originalID)
            let source = try #require(engine.subtitleTranslationSource)
            let result = [SubtitleParser.SubtitleCue(id: 1, startTime: 4, endTime: 8, text: dialogue)]
            return (originalID, try engine.installSubtitleTranslation(result, from: source, language: .french))
        }
        let (originalA, translatedA) = try add(originalTrack: 1, dialogue: "Première version")
        let (_, translatedB) = try add(originalTrack: 2, dialogue: "Deuxième version")
        let tracks = engine.subtitleTracks.filter { engine.isTranslatedSubtitleTrack($0.id) }
        #expect(tracks.map(\.id) == [translatedA, translatedB])
        let first = try #require(tracks.first?.name)
        let second = try #require(tracks.last?.name)
        #expect(first.hasPrefix("French · Translated from Cut A é"))
        #expect(second == first.replacingOccurrences(of: "French ·", with: "French (2) ·"))
        #expect(second.unicodeScalars.count <= 96 && !second.contains("\n") && !second.contains("\u{202E}"))
        engine.selectSubtitleTrack(translatedA)
        #expect(engine.currentSubtitleText == "Première version")
        engine.selectSubtitleTrack(translatedB)
        #expect(engine.currentSubtitleText == "Deuxième version")
        #expect(engine.currentTime == 5 && !engine.isPlaying)

        engine.resetSessionState(loadedSubtitleOwner: owner)
        #expect(engine.removeLoadedSubtitleTrack(originalA))
        #expect(engine.selectedSubtitleTrack == translatedB)
        #expect(engine.subtitleTracks.first { $0.id == translatedB }?.name == second)
        engine.updateSubtitleText(at: 5)
        #expect(engine.currentSubtitleText == "Deuxième version")
    }

    @Test func libraryIdentityIsScopedByProviderDestinationAndVideoLifetime() async throws {
        let directory = try fixtureDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let engine = VPPlayerEngine()
        let one = UUID()
        let two = UUID()
        let originalKey: ExternalSubtitleCatalogKey = .yawfStream(destination: one, fileID: "1", imdbID: "tt1234567")
        let prepared = try await PreparedExternalSubtitle.loadAsync(fixture(directory, fileID: 1, text: "Scoped"))
        let id = try engine.addPreparedExternalSubtitle(prepared, key: originalKey)
        #expect(engine.loadedSubtitleTrackID(for: originalKey) == id)
        #expect(engine.loadedSubtitleTrackID(for: .openSubtitles(1)) == nil)
        #expect(engine.loadedSubtitleTrackID(for: .yawfStream(destination: two, fileID: "1", imdbID: "tt1234567")) == nil)
        #expect(engine.loadedSubtitleTrackID(for: .yawfStream(destination: one, fileID: "1", imdbID: "tt1234568")) == nil)
        engine.resetSessionState()
        #expect(engine.loadedSubtitleTrackID(for: originalKey) == nil && engine.subtitleTracks.isEmpty)
        #expect(engine.hasSpaceForAnotherSourceSubtitle && !engine.subtitlesEnabled)
    }

    private func attach(_ subtitle: Subtitle, to engine: VPPlayerEngine) async throws -> Int {
        var installed: Int?
        try await ExternalSubtitleDownloadTransaction.validateAndCommit(subtitle, preserving: nil, isCurrent: { true }) { prepared, _ in
            let id = try engine.addPreparedExternalSubtitle(prepared, key: .direct(subtitle))
            engine.selectSubtitleTrack(id)
            installed = id
        }
        return try #require(installed)
    }

    private func fixtureDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("SubtitleLibrary-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func fixture(_ directory: URL, fileID: Int, language: String = "en", text: String) throws -> Subtitle {
        let name = "\(language)-\(fileID).srt"
        let url = directory.appendingPathComponent("\(UUID())-\(name)")
        try "1\n00:00:04,000 --> 00:00:08,000\n\(text)\n".write(to: url, atomically: true, encoding: .utf8)
        return Subtitle(id: "opensub-\(fileID)", language: language, fileName: name,
            url: url.absoluteString, format: .srt, fileId: fileID)
    }
}
