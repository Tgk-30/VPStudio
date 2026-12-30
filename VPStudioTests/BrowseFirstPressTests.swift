import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Browse first press", .serialized)
@MainActor
struct BrowseFirstPressTests {
    private let title = Fixtures.mediaPreview(id: "amber", title: "Amber")
    private let lineup = ["amber", "blue"]

    @Test func browseBodyStackFootprints() {
        func measure<V: View>(_ type: V.Type) {
            let stride = MemoryLayout<V.Body>.stride
            print("Browse body stride \(type): \(stride)")
            #expect(stride <= 8_192, "\(type) body exceeds the stack review threshold")
        }
        measure(DiscoverView.self)
        measure(DiscoverHomeColumn<AnyView>.self)
        measure(DiscoverFeaturedStage.self)
        measure(FeaturedHeroView.self)
        measure(DiscoverFeaturedTitleControls.self)
        measure(DiscoverFeaturedWatchlistButton.self)
        measure(MediaRow.self)
        measure(MediaCardView.self)
        measure(ServiceShelf.self)
        measure(ServiceBrowserView.self)
        measure(YAWFHomeContinueWatchingShelf.self)
        measure(SeriesDetailLayout.self)
        measure(DetailHeroHeader.self)
        measure(SeriesEpisodeRailArtwork.self)
        measure(DetailPrimaryPlayLabel.self)
        measure(TitleCastRail.self)
        measure(TitleCastBrowser.self)
        measure(SearchView.self)
        measure(SearchQueryBar.self)
    }

    @Test func overlappingHoverAndPressInvalidateEvenAnAwakeRotation() throws {
        let stage = DiscoverFeaturedWorkspace()
        let owner = stage.attach(lineup: lineup)
        let timer = try #require(stage.rotationRequest(in: lineup, owner: owner))
        stage.setInteraction("hover", active: true, owner: owner)
        stage.setInteraction("press", active: true, owner: owner)
        stage.setInteraction("hover", active: false, owner: owner)
        #expect(stage.rotationRequest(in: lineup, owner: owner) == nil)
        stage.setInteraction("press", active: false, owner: owner)
        #expect(!stage.advance(timer, in: lineup))
        #expect(stage.rotationRequest(in: lineup, owner: owner)?.titleID == title.id)
    }

    @Test func checkingPressWaitsThroughNextLookupThenOpensExactlyOnce() {
        let stage = DiscoverFeaturedWorkspace()
        let owner = stage.attach(lineup: lineup)
        stage.rememberPlay(title, owner: owner)
        #expect(stage.pendingPlay == title)
        #expect(stage.rotationRequest(in: lineup, owner: owner) == nil)
        #expect(!stage.takeReadyPlay(for: title, action: .init(server: .checking), owner: owner))
        #expect(!stage.takeReadyPlay(for: title, action: .init(server: .checkingNext), owner: owner))
        #expect(stage.takeReadyPlay(for: title, action: .init(server: .play), owner: owner))
        #expect(!stage.takeReadyPlay(for: title, action: .init(server: .play), owner: owner))
    }

    @Test func failedOrReplacedLookupRequiresAnotherPress() {
        let stage = DiscoverFeaturedWorkspace()
        let owner = stage.attach(lineup: lineup)
        for result in [DiscoverFeaturedPlaybackPresentation.play, .init(server: .retryNext), .init(server: .retryHistory)] {
            stage.rememberPlay(title, owner: owner)
            #expect(!stage.takeReadyPlay(for: title, action: result, owner: owner))
            #expect(stage.pendingPlay == nil)
            #expect(!stage.takeReadyPlay(for: title, action: .init(server: .play), owner: owner))
        }
    }

    @Test func leavingOrChangingTitlesNeverReplaysAnEarlierPress() {
        let stage = DiscoverFeaturedWorkspace()
        let owner = stage.attach(lineup: lineup)
        stage.rememberPlay(title, owner: owner)
        stage.select("blue", in: lineup, owner: owner)
        #expect(!stage.takeReadyPlay(for: Fixtures.mediaPreview(id: "blue", title: "Blue"),
                                     action: .init(server: .play), owner: owner))
        stage.select(title.id, in: lineup, owner: owner)
        #expect(!stage.takeReadyPlay(for: title, action: .init(server: .play), owner: owner))
        stage.rememberPlay(title, owner: owner)
        stage.detach(owner)
        let next = stage.attach(lineup: lineup)
        #expect(!stage.takeReadyPlay(for: title, action: .init(server: .episodes), owner: next))
        stage.rememberPlay(title, owner: next)
        stage.updateLineup(["blue"], owner: next)
        #expect(stage.pendingPlay == nil)
    }

    #if os(visionOS)
    @Observable final class Lookup {
        var action = DiscoverFeaturedPlaybackPresentation(server: .checking)
    }

    @Test func stackedFeaturedControlsStayPutWhenTheNextTitleWraps() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let app = AppState(database: database, secretStore: TestSecretStore())
        let second = Fixtures.mediaPreview(id: "blue", title: "Blue: A Very Long Journey Across the Ocean and Back Home Again")
        let workspace = DiscoverFeaturedWorkspace()
        var selections: [String] = []
        let stage = DiscoverFeaturedStage(items: [title, second], workspace: workspace,
            height: 340, stacksInformation: true, isSurfaceActive: true,
            primaryAction: { _ in .init(server: .play) }, isOpening: false,
            onPlay: { _, _ in Issue.record("Unexpected play") },
            onDetails: { _ in Issue.record("Unexpected details") },
            onManuallySelect: { selections.append($0) })
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView { stage }
            .environment(app).environment(\.scenePhase, .active)
            .environment(\.dynamicTypeSize, .accessibility5)
            .environment(\.artworkDemandSuspended, true),
            width: 1_100, height: 1_200)
        defer { host.close() }
        func nextFrame() -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Next featured title"
            }?.accessibilityFrame
        }
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil { (nextFrame()?.height ?? 0) >= 60 }
        try #require(appeared)
        let original = try #require(nextFrame())
        for (index, item) in [second, title].enumerated() {
            try #require(host.activate("Next featured title"))
            let settled = await SwiftUIViewDiagnosticHost.waitUntil {
                selections.count == index + 1 && host.accessibleText().contains(item.title)
            }
            try #require(settled, "\(host.accessibleText())")
            let current = try #require(nextFrame())
            #expect(abs(original.midX - current.midX) <= 1 && abs(original.midY - current.midY) <= 1)
        }
        #expect(selections == ["blue", "amber"])
    }

    @Test func mountedFeaturedCheckShowsOpeningAndDeliversTheResolvedAction() async throws {
        let db = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await db.migrate()
        let app = AppState(database: db, secretStore: TestSecretStore())
        let lookup = Lookup()
        let stage = DiscoverFeaturedWorkspace()
        var delivered: [String] = []
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView {
            DiscoverFeaturedStage(items: [title, Fixtures.mediaPreview(id: "blue", title: "Blue")],
                workspace: stage, height: 340, stacksInformation: false, isSurfaceActive: true,
                primaryAction: { _ in lookup.action }, isOpening: false,
                onPlay: { item, action in delivered.append(item.id + ":" + action.title) },
                onDetails: { _ in Issue.record("Unexpected details action") })
        }.environment(app).environment(\.scenePhase, .active).environment(\.artworkDemandSuspended, true),
            width: 1100, height: 600)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Checking… Amber") }
        }
        try #require(ready, "Missing action: \(host.accessibleText())")
        let activated = host.activate("Checking… Amber")
        try #require(activated)
        let opening = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix("Opening Amber") }
        }
        #expect(opening && delivered.isEmpty)
        lookup.action = .init(server: .play)
        await SwiftUIViewDiagnosticHost.waitUntil { !delivered.isEmpty }
        #expect(delivered == ["amber:Play"])
        #expect(stage.pendingPlay == nil)
    }
    #endif

    @Test func onlyTheOpeningResumeCardIsBlocked() {
        #expect(!MediaRow.resumeBlocksCard("show#2", resumingItemID: "show#1"))
        #expect(MediaRow.resumeBlocksCard("show#1", resumingItemID: "show#1"))
        #expect(!MediaRow.resumeBlocksCard("show#1", resumingItemID: nil))
    }

    @Test func featuredPlusIsAnIdempotentAddEvenBeforeMembershipArrives() {
        var state = FeaturedWatchlistState()
        #expect(state.begin(title) == true)
        #expect(state.isSaved(title))
        #expect(state.begin(title) == nil)
        state.finish(success: false)
        #expect(!state.isSaved(title))
        state.membership = .init(titleID: title.id, saved: true)
        #expect(state.begin(title) == false)
        #expect(!state.isSaved(title))
        #expect(state.begin(title) == nil)
        state.finish(success: false)
        #expect(state.isSaved(title))
    }

    @Test func libraryButtonsChangeBeforeTheTaskAndRollBackOnWriteFailure() async {
        let vm = DetailViewModel(appState: AppState(database: .unavailable(message: "Offline fixture")))
        vm.setPreviewContext(title)
        for list in [UserLibraryEntry.ListType.watchlist, .favorites] {
            let task = vm.startLibraryMembership(vm.libraryMembershipIntent(for: list, included: true))
            #expect(vm.pendingLibraryMembership.contains(list))
            #expect(list == .watchlist ? vm.isInWatchlist : vm.isInFavorites)
            let repeatPress = vm.startLibraryMembership(vm.libraryMembershipIntent(for: list, included: false))
            #expect(repeatPress == nil)
            await task?.value
            await repeatPress?.value
            #expect(!vm.isInWatchlist && !vm.isInFavorites)
            #expect(vm.pendingLibraryMembership.isEmpty)
        }
    }

    @Test(arguments: [true, false])
    func watchMarkRejectsRepeatAndRollsBackOnFailure(series: Bool) async {
        let vm = DetailViewModel(appState: AppState(database: .unavailable(message: "Offline fixture")))
        vm.mediaItem = MediaItem(id: title.id, type: series ? .series : .movie, title: title.title)
        let row = Episode(id: "amber-1", mediaId: title.id, seasonNumber: 1, episodeNumber: 1)
        if series { vm.episodes = [row]; vm.selectedEpisode = row }
        let task = vm.startWatchMark(episode: series ? row : nil)
        #expect(vm.isUpdatingWatchProgress && vm.currentWatchMarkIsSet)
        if series {
            #expect(vm.pendingWatchMark(for: row) == true)
            #expect(!vm.isEpisodeWatched(row)) // No synthetic completion for Play Next.
        }
        let repeatPress = vm.startWatchMark()
        #expect(repeatPress == nil)
        await task?.value
        await repeatPress?.value
        #expect(!vm.currentWatchMarkIsSet && !vm.isUpdatingWatchProgress)
    }
}
