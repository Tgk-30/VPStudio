import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// The lead's first-launch journey on candidate 62 (review/journey/FINDINGS.md):
/// J1/J2/J5 Home opened on a strip with Movies, TV Shows and Customize Home for a
/// catalogue that did not exist, and the wizard was at the bottom of Settings;
/// J3 Movies opened "Trending Now" saying "Connect a discovery provider" with a
/// Filters button and an "Open Settings" that went to the Settings root.
/// Mounted, isolated store, no key and no request leaves the process.
@MainActor
@Suite("First launch setup", .serialized)
struct FirstLaunchSetupTests {
    private func button(_ host: SwiftUIViewDiagnosticHost.LiveHost, _ label: String) -> NSObject? {
        SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
        }
    }

    private func home(debrid: Bool) async throws -> (SwiftUIViewDiagnosticHost.LiveHost, AppState) {
        let state = IsolatedAppState.make()
        if debrid {
            try await state.database.saveDebridConfig(DebridConfig(id: "qa-first-launch", serviceType: .realDebrid,
                apiTokenRef: "", isActive: true, priority: 0, createdAt: Date(), updatedAt: Date()))
        }
        let model = DiscoverViewModel(metadataSession: NoNetworkHarness.session())
        await model.load(configuration: MetadataProviderConfiguration())
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { DiscoverView(viewModel: model) }
                .environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
            width: 1_280, height: 720)
        return (host, state)
    }

    /// J1, J2, J5: nothing configured, Home is one card that names what the app needs.
    @Test func aNewInstallShowsOneSetupCardAndNoCatalogueControls() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let (host, state) = try await home(debrid: false)
        defer { host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            host.accessibleText().contains(FirstRunSetupCard.title)
        }
        let text = host.accessibleText()
        print("FIRST_LAUNCH_HOME \(text)")
        try #require(shown, "\(text)")
        #expect(text.contains(FirstRunSetupCard.message), "\(text)")
        for label in ["Start Setup", "Connect Catalog", "Watch Downloads"] {
            #expect(button(host, label) != nil, "\(label) missing: \(text)")
        }
        for label in ["Movies", "TV Shows", "Customize Home"] {
            #expect(button(host, label) == nil, "\(label) shown with no catalogue: \(text)")
        }
        // The card is centred in the window.
        let origin = host.rootView.accessibilityFrame.origin
        if let title = SwiftUIViewDiagnosticHost.elements(host.rootView).first(where: { $0.accessibilityLabel == FirstRunSetupCard.title }) {
            let frame = title.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
            #expect(abs(frame.midX - host.rootView.bounds.midX) < 40, "title not centred: \(frame)")
        }
        try #require(button(host, "Start Setup")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { state.isShowingSetup }, "Start Setup did not open the wizard")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore)
    }

    /// J5: with a debrid account but no catalogue, Home keeps the catalogue card, still without catalogue controls.
    @Test func aDebridAccountWithoutACatalogueKeepsTheCatalogueCard() async throws {
        let (host, _) = try await home(debrid: true)
        defer { host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            host.accessibleText().contains(MetadataSetupCopy.title)
        }
        let text = host.accessibleText()
        try #require(shown, "\(text)")
        #expect(!text.contains(FirstRunSetupCard.title), "\(text)")
        #expect(button(host, "Movies") == nil && button(host, "Customize Home") == nil, "\(text)")
    }

    /// J3: Movies and TV Shows with no catalogue show Home's card and words, are titled for what was
    /// pressed, have no Filters, and Connect Metadata opens the Movie & TV Metadata sheet.
    @Test(arguments: [(DiscoverCatalogKind.trendingMovies, "Movies"), (.trendingShows, "TV Shows")])
    func aCataloguePageWithNoCatalogueShowsTheSetupCard(kind: DiscoverCatalogKind, title: String) async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let state = IsolatedAppState.make()
        state.selectedTab = .discover
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            NavigationStack { DiscoverCollectionView(kind: kind) }
                .environment(state)
                .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()),
            width: 1_280, height: 720)
        defer { host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            host.accessibleText().contains(MetadataSetupCopy.title)
        }
        // The bar's title is set a moment after the card is drawn (it read "Trending TV Shows"
        // once in the candidate 86 run): judge the title when it has settled.
        let titled = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) {
            host.accessibleText().contains(title)
        }
        let text = host.accessibleText()
        print("FIRST_LAUNCH_COLLECTION \(title) \(text)")
        try #require(shown, "\(text)")
        #expect(text.contains(DiscoverErrorPresentationPolicy.setupInlineMessage), "\(text)")
        #expect(titled, "not titled \(title): \(text)")
        #expect(!text.contains { $0.contains("discovery provider") || $0.contains("metadata provider") || $0 == "Trending Now" },
                "\(text)")
        #expect(button(host, "Filters") == nil && button(host, "Open Settings") == nil, "\(text)")
        try #require(button(host, "Connect Catalog")?.accessibilityActivate() == true)
        let sheet = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            host.presentedText().contains { $0.contains("Movie & TV Metadata") }
        }
        #expect(sheet, "Connect Metadata did not open the metadata sheet: \(host.presentedText())")
        #expect(state.selectedTab == .discover, "left Home for \(state.selectedTab)")
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore)
    }

    /// J4: a catalogue with no collections names the missing thing "movie and TV catalog". Not
    /// mounted: the collection page reads AppState's own model, and the only setting that once
    /// reached this state, an OMDb key alone, now opens OMDb's curated Featured Collection (it
    /// made 12 refused OMDb requests in run 67). A stand-in catalogue with no collections, so no
    /// request is made.
    @Test func aCatalogWithoutCollectionsNamesTheMovieAndTVCatalogWithoutARequest() async {
        let provider = StubMetadataProvider()
        let model = DiscoverCollectionViewModel(providerFactory: { _ in provider })
        await model.load(kind: .popularMovies, configuration: MetadataProviderConfiguration(tmdbApiKey: "fixture-not-a-key"))
        #expect(model.semantics == .unavailable)
        #expect(model.unavailableMessage == DiscoverCollectionCopy.catalogWithoutCollections)
        #expect(DiscoverCollectionCopy.catalogWithoutCollections.contains("movie and TV catalog"),
                "\(DiscoverCollectionCopy.catalogWithoutCollections)")
    }

    /// J12: the Calendar with no catalogue names the missing thing "movie and TV catalog", and its
    /// button opens the Movie & TV Metadata sheet without leaving Calendar. No key: no request.
    @Test func theCalendarWithoutACatalogUsesOneNameAndOpensTheMetadataSheet() async throws {
        let refusedBefore = TestNetworkGuard.refusedHosts.count
        let state = IsolatedAppState.make()
        state.isBootstrapping = false
        state.selectedTab = .calendar
        let calendar = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { ReleaseCalendarView() }
            .environment(state).environment(\.scenePhase, .active), width: 1_200, height: 1_000)
        defer { calendar.close() }
        let calendarNamed = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            // The empty state reads as one element (title, message, button), so match within it.
            calendar.accessibleText().contains { $0.contains(ReleaseCalendarCopy.needsCatalog) }
        }
        let text = calendar.accessibleText()
        try #require(calendarNamed, "\(text)")
        #expect(text.contains { $0.contains(MetadataSetupCopy.title) }
                && !text.contains { $0.contains("release-date provider") }, "\(text)")
        try #require(button(calendar, "Connect Catalog")?.accessibilityActivate() == true)
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            calendar.presentedText().contains { $0.contains("Movie & TV Metadata") }
        }, "calendar: \(calendar.presentedText())")
        #expect(state.selectedTab == .calendar)
        #expect(TestNetworkGuard.refusedHosts.count == refusedBefore)
    }

    /// J5: Settings names the wizard at the top, inside the Service setup card.
    @Test func theServiceSetupCardOffersRunSetup() async throws {
        var opened = 0
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            SettingsServiceSetupCard(review: nil, failed: false, onSetup: { opened += 1 }, onRetry: {}),
            width: 820, height: 300)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { button(host, "Run Setup") != nil }, "\(host.accessibleText())")
        try #require(button(host, "Run Setup")?.accessibilityActivate() == true)
        #expect(opened == 1)
    }
}
#endif

#if os(visionOS)
/// J7, J15: on Movie & TV Metadata (the Settings page and Home's sheet) Save changes and
/// Test API Key were below the fold, far from the key field. They now sit in a bar fixed at
/// the bottom; the content scrolls above it.
@MainActor
@Suite("Metadata actions bar", .serialized)
struct MetadataActionsBarTests {
    @Test(arguments: [(DynamicTypeSize.large, false), (.accessibility5, false), (.large, true)])
    func saveAndTestStayInViewAtTheBottom(size: DynamicTypeSize, sheet: Bool) async throws {
        let state = IsolatedAppState.make()
        let page = MetadataSettingsView(initialTMDbApiKey: "fixture-not-a-key", initialBaselineTMDbApiKey: "",
                                        disablesAutomaticTasks: true)
        let content: AnyView = sheet
            ? AnyView(MetadataSettingsSheet(doneAccessibilityID: "qa.done", onDone: {}))
            : AnyView(NavigationStack { page })
        let host = SwiftUIViewDiagnosticHost.LiveHost(content.environment(state).environment(\.dynamicTypeSize, size),
                                                      width: 900, height: 700)
        defer { host.close() }
        let root = host.rootView
        func frame(_ prefix: String) -> CGRect? {
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).first { ($0.accessibilityLabel ?? "").hasPrefix(prefix) }?
                .accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y)
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { frame("Save changes") != nil },
                     "\(host.accessibleText())")
        let save = try #require(frame("Save changes")), test = try #require(frame("Test API Key"))
        print("QA_METADATA_BAR \(size) sheet=\(sheet) save=\(save) test=\(test) window=\(root.bounds)")
        for (name, button) in [("Save changes", save), ("Test API Key", test)] {
            #expect(root.bounds.contains(button), "\(name) is off screen at \(button) in \(root.bounds)")
            #expect(button.maxY >= root.bounds.maxY - 220, "\(name) is not at the bottom: \(button)")
        }
        // The bar does not move with the content.
        func scrolls(_ view: UIView) -> [UIScrollView] {
            ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(scrolls)
        }
        for scroll in scrolls(root) where scroll.contentSize.height > scroll.bounds.height {
            scroll.setContentOffset(CGPoint(x: 0, y: scroll.contentSize.height - scroll.bounds.height), animated: false)
        }
        root.layoutIfNeeded()
        try await Task.sleep(for: .milliseconds(300))
        let moved = try #require(frame("Save changes"))
        #expect(abs(moved.minY - save.minY) < 1, "Save changes moved with the content: \(save) → \(moved)")
    }
}
#endif
