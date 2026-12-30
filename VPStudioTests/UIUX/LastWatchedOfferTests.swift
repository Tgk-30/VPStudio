import Testing
@testable import VPStudio

/// "Go to Last Watched" is offered only when something has been watched or
/// started; a show with nothing watched (or counts not yet known) has none.
@Suite("Last watched offer")
struct LastWatchedOfferTests {
    @Test func offeredOnlyAfterSomethingWasWatched() {
        #expect(!SeriesDetailPresentationPolicy.offersLastWatched(watchedCount: 0, hasProgressInSeason: false))
        #expect(SeriesDetailPresentationPolicy.offersLastWatched(watchedCount: 1, hasProgressInSeason: false))
        #expect(SeriesDetailPresentationPolicy.offersLastWatched(watchedCount: 0, hasProgressInSeason: true))
    }
}

/// "Mark Watched" must not wear a checkmark beside "Not watched".
@Suite("Watch mark action symbol")
struct WatchMarkActionSymbolTests {
    @Test func markingIsNotShownAsAlreadyDone() {
        #expect(!SeriesDetailPresentationPolicy.watchMarkActionSymbol(hasMark: false).contains("checkmark"))
        #expect(SeriesDetailPresentationPolicy.watchMarkActionSymbol(hasMark: true) != SeriesDetailPresentationPolicy.watchMarkActionSymbol(hasMark: false))
    }
}
