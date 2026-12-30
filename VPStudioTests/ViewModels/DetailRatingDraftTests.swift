import Foundation
import Testing
@testable import VPStudio

@Suite("Draft ratings and acknowledged saves")
@MainActor
struct DetailRatingDraftTests {
    private let mediaID = "movie-omdb-tt1234950"

    @Test func previewAndInvalidInputDoNotCreateAChangeOrRating() {
        let target = DetailRatingDraft.Target(mediaID: mediaID, title: "Night Shift", detailRevision: 0, dataRevision: 0)
        var draft = DetailRatingDraft(target: target, scale: .zeroToHundred, savedEvent: nil)
        #expect(draft.sliderValue == 50 && draft.change == nil)
        draft.choose(.nan)
        #expect(draft.change == nil)
        draft.choose(0)
        #expect(draft.change == .set(0) && draft.event(for: 0).signalStrength == 0)
        draft.choose(100)
        #expect(draft.change == .set(100) && draft.event(for: 100).signalStrength == 1)
        draft.remove()
        #expect(draft.change == nil)
        let brokenRecord = TasteEvent(mediaId: mediaID, eventType: .rated, feedbackScale: .oneToTen)
        var invalidSaved = DetailRatingDraft(target: target, scale: .oneToTen, savedEvent: brokenRecord)
        #expect(invalidSaved.savedEventID != nil && invalidSaved.change == nil)
        invalidSaved.remove()
        #expect(invalidSaved.change == .remove)
        invalidSaved.restoreSavedValue()
        #expect(invalidSaved.change == nil)
    }

    @Test(arguments: FeedbackScaleMode.selectableCases)
    func ratingEditsRoundTripInTheSelectedScale(_ scale: FeedbackScaleMode) async throws {
        let (vm, database) = try await fixture(scale: scale)
        let score: Double = scale == .likeDislike ? 1 : scale == .oneToTen ? 8 : 83
        var draft = try await vm.readRatingDraft()
        #expect(draft.scale == scale)
        draft.choose(score)
        try await vm.commitRatingDraft(draft)
        let stored = try await database.fetchLatestTasteRating(mediaId: mediaID)
        #expect(stored?.feedbackScale == scale && stored?.feedbackValue == score)
        var reopened = try await vm.readRatingDraft()
        #expect(reopened.value == score && reopened.change == nil)
        reopened.remove()
        try await vm.commitRatingDraft(reopened)
        #expect(try await database.fetchLatestTasteRating(mediaId: mediaID) == nil)
    }

    @Test func oldHundredPointRatingIsNotRewrittenAndZeroIsOnlySavedOnCommit() async throws {
        let (vm, database) = try await fixture()
        let legacy = TasteEvent(mediaId: mediaID, eventType: .rated, signalStrength: 49.0 / 99,
            feedbackScale: .oneToHundred, feedbackValue: 50)
        try await database.saveTasteEvent(legacy)
        var draft = try await vm.readRatingDraft()
        #expect(draft.scale == .zeroToHundred && draft.value == 50 && draft.change == nil)
        draft.choose(0)
        let unchanged = try await database.fetchLatestTasteRating(mediaId: mediaID)
        #expect(unchanged?.id == legacy.id && unchanged?.feedbackScale == .oneToHundred && unchanged?.feedbackValue == 50)
        try await vm.commitRatingDraft(draft)
        let saved = try await database.fetchLatestTasteRating(mediaId: mediaID)
        #expect(saved?.feedbackValue == 0 && saved?.feedbackScale == .zeroToHundred)
        #expect(vm.currentFeedbackSummary == "0/100")
        let reopened = try await vm.readRatingDraft()
        #expect(reopened.value == 0 && reopened.change == nil)
    }

    @Test func staleDraftCannotOverwriteOrClearAChangedRating() async throws {
        let (vm, database) = try await fixture()
        let original = TasteEvent(mediaId: "movie-imdb-TT1234950", eventType: .rated, feedbackScale: .oneToHundred,
            feedbackValue: 64)
        try await database.saveTasteEvent(original)
        var draft = try await vm.readRatingDraft()
        let incoming = TasteEvent(mediaId: mediaID, eventType: .rated, feedbackScale: .oneToTen, feedbackValue: 8)
        try await database.replaceTasteRating(incoming)
        draft.choose(82)
        await #expect(throws: TasteRatingWriteError.self) { try await vm.commitRatingDraft(draft) }
        draft.remove()
        await #expect(throws: TasteRatingWriteError.self) { try await vm.commitRatingDraft(draft) }
        #expect(try await database.fetchLatestTasteRating(mediaId: mediaID)?.id == incoming.id)
        #expect(try await database.fetchLatestSyncTombstone(mediaId: mediaID, collection: TasteEventSyncTombstone.rating) == nil)
        var refreshed = try await vm.readRatingDraft()
        refreshed.remove()
        try await vm.commitRatingDraft(refreshed)
        #expect(try await database.fetchLatestTasteRating(mediaId: mediaID) == nil)
        #expect(try await database.fetchLatestSyncTombstone(mediaId: mediaID, collection: TasteEventSyncTombstone.rating) != nil)
    }

    @Test func replacingTheDetailContextInvalidatesItsPendingSave() async throws {
        let (vm, database) = try await fixture()
        var draft = try await vm.readRatingDraft()
        draft.choose(82)
        let other = "movie-omdb-tt1249950"
        vm.setPreviewContext(preview(other))
        await #expect(throws: DetailRatingEditError.self) { try await vm.commitRatingDraft(draft) }
        #expect(try await database.fetchLatestTasteRating(mediaId: mediaID) == nil)
        #expect(try await database.fetchLatestTasteRating(mediaId: other) == nil)
    }

    private func fixture(scale: FeedbackScaleMode = .oneToHundred) async throws -> (DetailViewModel, DatabaseManager) {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let state = AppState(database: database, secretStore: TestSecretStore())
        try await state.settingsManager.setString(key: SettingsKeys.feedbackScaleMode, value: scale.rawValue)
        let vm = DetailViewModel(appState: state)
        vm.setPreviewContext(preview(mediaID))
        return (vm, database)
    }

    private func preview(_ id: String) -> MediaPreview {
        MediaPreview(id: id, type: .movie, title: "Night Shift", year: 2026,
            posterPath: nil, imdbRating: nil, tmdbId: nil)
    }
}
