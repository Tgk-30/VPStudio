import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// A title for a mounted title page: details only, no network.
private struct FrenchTitleStub: DetailMetadataProviding {
    var detailLookupPreference: DetailMetadataLookupPreference { .providerIDOrStableID }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem {
        MediaItem(id: id, type: type, title: "Fixture Française", year: 2026, posterPath: nil, backdropPath: nil,
                  overview: "Un résumé de test.", genres: [], imdbRating: nil, runtime: 100, status: nil,
                  tmdbId: 5_801, lastFetched: nil)
    }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: 1, totalPages: 0, totalResults: 0)
    }
}

/// Acceptance on candidate 56 (French navigation, parity C09): the title
/// page's bar (Back, Share) and Home's Featured banner actions stayed English
/// while the page's own actions were French. Both now follow `vpLanguage`
/// through the same table (PlayerDockText). Mounted, reading the accessible text.
@MainActor
@Suite("French chrome labels", .serialized)
struct FrenchChromeLabelsTests {
    @Test func theTitlePagesBarFollowsTheNavigationLanguage() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in FrenchTitleStub() })
        let preview = MediaPreview(id: "movie-tmdb-5801", type: .movie, title: "Fixture Française", tmdbId: 5_801)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.vpLanguage, .french)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_100, height: 1_000)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(6)) {
            host.accessibleText().contains { $0.hasPrefix("Retour") }
        }, "\(host.accessibleText())")
        // Share joins the bar only once the title has loaded (shouldShowDetailContent);
        // on candidate 58 the check ran while the page still read "Loading title details…".
        let shared = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            host.accessibleText().contains { $0.hasPrefix("Partager le titre") }
        }
        let text = host.accessibleText()
        print("FRENCH_BAR \(text)")
        #expect(shared, "the bar's Share in French: \(text)")
        #expect(!text.contains { $0 == "Back" || $0.hasPrefix("Back:") || $0.hasPrefix("Share title") }, "\(text)")
        #expect(PlayerDockText.text("Back", .arabic) == "رجوع", "labels only; Arabic layout unchanged")
    }

    @Test func homesBannerActionsFollowTheNavigationLanguage() async throws {
        let state = IsolatedAppState.make()
        let item = MediaPreview(id: "movie-tmdb-5802", type: .movie, title: "Banner Fixture", year: 2026, tmdbId: 5_802)
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            FeaturedHeroView(item: item, requestsEnabled: false, showsWatchlist: true, onPlay: {}, onShowInfo: {})
                .environment(state)
                .environment(\.vpLanguage, .french),
            width: 1_200, height: 600)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            host.accessibleText().contains { $0.hasPrefix("Plus d’infos, Banner Fixture") }
        }, "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(text.contains { $0.hasPrefix("Lecture, Banner Fixture") }, "\(text)")
        #expect(text.contains { $0.hasPrefix("Ajouter à Ma liste, Banner Fixture") }, "\(text)")
        #expect(!text.contains { $0.hasPrefix("More Info") || $0.hasPrefix("Play Banner") || $0.hasPrefix("Add Banner") }, "\(text)")
        // English keeps its sentences.
        #expect(PlayerDockText.action("Play", title: "Dune", .english) == "Play Dune")
    }
}

/// The plain page: the title never loads, so the page shows its failure card.
private struct FailingTitleStub: DetailMetadataProviding {
    var detailLookupPreference: DetailMetadataLookupPreference { .providerIDOrStableID }
    func getDetail(id: String, type: MediaType) async throws -> MediaItem { throw URLError(.notConnectedToInternet) }
    func getSeasons(id: String, type: MediaType) async throws -> [Season] { [] }
    func getEpisodes(id: String, type: MediaType, season: Int) async throws -> [Episode] { [] }
    func getRecommendations(tmdbId: Int, type: MediaType, page: Int) async throws -> MetadataSearchResult {
        MetadataSearchResult(items: [], page: 1, totalPages: 0, totalResults: 0)
    }
}

/// Acceptance on candidate 58 read Back and Share twice on the title page bar:
/// a 44×92 element (with detail.back) and a 44×44 one inside it. The page
/// builds one Back and one Share: the system item and the drawn Daybreak
/// glyph are the two branches of one if/else. This counts what VoiceOver can
/// reach, which does not descend into an element, and prints the raw walk
/// (which does) beside it. Candidate 59's log: one reachable element each,
/// the bar item, with the hosted button control nested inside it.
@MainActor
@Suite("Title page bar elements", .serialized)
struct TitlePageBarElementTests {
    private struct Count { let reachable: [NSObject]; let raw: [NSObject] }

    private func count(_ root: UIView, _ label: String) -> Count {
        var reachable: [NSObject] = []
        var seen = Set<ObjectIdentifier>()
        func visit(_ object: NSObject, _ depth: Int) {
            guard depth < 250, seen.insert(ObjectIdentifier(object)).inserted else { return }
            if let view = object as? UIView, view.isHidden || view.alpha < 0.01 { return }
            if object.accessibilityElementsHidden { return }
            if object.isAccessibilityElement {
                if object.accessibilityLabel == label { reachable.append(object) }
                return
            }
            if let children = object.accessibilityElements, !children.isEmpty {
                children.compactMap { $0 as? NSObject }.forEach { visit($0, depth + 1) }
            } else if !(object is UIView) {
                let count = object.accessibilityElementCount()
                if count > 0, count != NSNotFound {
                    for index in 0..<count { (object.accessibilityElement(at: index) as? NSObject).map { visit($0, depth + 1) } }
                }
            }
            (object as? UIView)?.subviews.forEach { visit($0, depth + 1) }
        }
        visit(root, 0)
        let raw = SwiftUIViewDiagnosticHost.elements(root).filter { $0.accessibilityLabel == label }
        return Count(reachable: reachable, raw: raw)
    }

    private func describe(_ elements: [NSObject]) -> String {
        elements.map { element in
            let id = (element as? UIAccessibilityIdentification)?.accessibilityIdentifier ?? ""
            let frame = element.accessibilityFrame
            return "\(type(of: element)) id=\(id) \(Int(frame.width))x\(Int(frame.height))@\(Int(frame.minX)),\(Int(frame.minY))"
        }.joined(separator: " | ")
    }

    private func check(loads: Bool, size: DynamicTypeSize) async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in
            loads ? FrenchTitleStub() as any DetailMetadataProviding : FailingTitleStub()
        })
        let preview = MediaPreview(id: "movie-tmdb-5803", type: .movie, title: "Bar Fixture", tmdbId: 5_803)
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.dynamicTypeSize, size)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_280, height: 1_000)
        defer { host.close(); viewModel.cancelInFlightWork() }
        let page = loads ? "ordinary" : "plain"
        // Share joins the bar once the page has its content (or its failure card).
        let settled = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            !self.count(host.rootView, "Share title").raw.isEmpty
        }
        let back = count(host.rootView, "Back")
        let share = count(host.rootView, "Share title")
        print("TITLE_BAR \(page) \(size) back reachable=[\(describe(back.reachable))] raw=[\(describe(back.raw))]")
        print("TITLE_BAR \(page) \(size) share reachable=[\(describe(share.reachable))] raw=[\(describe(share.raw))]")
        try #require(settled, "\(page) \(size): no Share in the bar: \(host.accessibleText())")
        #expect(back.reachable.count == 1, "\(page) \(size) Back: \(describe(back.reachable))")
        #expect(share.reachable.count == 1, "\(page) \(size) Share title: \(describe(share.reachable))")
        // U31: 60 pt each way (candidate 91: 44).
        for (name, elements) in [("Back", back.raw), ("Share", share.raw)] {
            #expect(elements.contains { $0.accessibilityFrame.width >= VPSpace.minTapTarget - 0.5
                && $0.accessibilityFrame.height >= VPSpace.minTapTarget - 0.5 }, "\(page) \(size) \(name): \(describe(elements))")
        }
        // No identifier check here: on candidate 59 this host reported both bar
        // elements' identifiers as empty (RealityNavigationButtonBarButton 44×92 and
        // the RealityNavigationBarButtonControl 44×44 inside it), while the running
        // app shows detail.back on the 44×92 bar item (acceptance, run-58 turn T,
        // c9-title2.tree). The running app is the evidence for the identifier.
        #expect(back.raw.count <= 2 && share.raw.count <= 2, "more than the bar item and its control: \(describe(back.raw))")
    }

    @Test func theOrdinaryPageExposesOneBackAndOneShare() async throws {
        try await check(loads: true, size: .large)
        try await check(loads: true, size: .accessibility5)
    }

    /// One press on the bar's Back, as VoiceOver makes it, leaves the page once.
    @Test(.timeLimit(.minutes(1))) func backLeavesThePageOnce() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in FrenchTitleStub() })
        let preview = MediaPreview(id: "movie-tmdb-5804", type: .movie, title: "Back Fixture", tmdbId: 5_804)
        var left = 0
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, onBack: { left += 1 }, initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_280, height: 1_000)
        defer { host.close(); viewModel.cancelInFlightWork() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) {
            !self.count(host.rootView, "Back").reachable.isEmpty
        }, "\(host.accessibleText())")
        let back = count(host.rootView, "Back")
        try #require((back.reachable + back.raw).contains { $0.accessibilityActivate() }, "\(describe(back.raw))")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { left > 0 })
        try await Task.sleep(for: .milliseconds(200))
        #expect(left == 1)
    }

    /// VoiceOver's escape: asks the element it stands on, then everything that holds it, until one
    /// says it went back.
    private func escape(from start: NSObject) -> Bool {
        var next: NSObject? = start
        for _ in 0..<250 {
            guard let object = next else { return false }
            if object.accessibilityPerformEscape() { return true }
            next = (object as? UIView)?.superview ?? (object as? UIAccessibilityElement)?.accessibilityContainer as? NSObject
                ?? (object.responds(to: NSSelectorFromString("accessibilityContainer"))
                    ? object.value(forKey: "accessibilityContainer") as? NSObject : nil)
                ?? (object as? UIResponder)?.next
        }
        return false
    }

    enum Page: String, CaseIterable { case systemBack, ownBackAlone, ownBackWithGesture, systemBackWithGesture }

    private struct Stack: View {
        let page: Page
        @Binding var path: [Int]

        var body: some View {
            NavigationStack(path: $path) {
                Text("Start").navigationDestination(for: Int.self) { number in
                    let own = page == .ownBackAlone || page == .ownBackWithGesture
                    Text("Page \(number)")
                        .navigationTitle("Title \(number)")
                        .navigationBarBackButtonHidden(own)
                        .toolbar {
                            if own {
                                ToolbarItem(placement: .topBarLeading) {
                                    if page == .ownBackWithGesture {
                                        Button("Our Back") { path.removeLast() }.modifier(VPBackShortcut { $0() })
                                    } else {
                                        Button("Our Back") { path.removeLast() }
                                    }
                                }
                            }
                        }
                        .modifier(VPBackGesture(isActive: page == .ownBackWithGesture || page == .systemBackWithGesture) { $0() })
                }
            }
        }
    }

    @MainActor @Observable final class Path { var pages = [1, 2] }
    private struct Holder: View {
        let page: Page
        @Bindable var path: Path
        var body: some View { Stack(page: page, path: $path.pages) }
    }

    /// What one escape does on visionOS, with and without our action, asked from the page's text and
    /// from its Back button. Without our action nobody answers from the text, and only the system's
    /// own Back answers for itself (probe, 23 December); no page may ever go back twice.
    @Test(.timeLimit(.minutes(2)), arguments: Page.allCases, [false, true])
    func oneEscapeGoesBackOnePage(page: Page, fromBack: Bool) async throws {
        let path = Path()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Holder(page: page, path: path), width: 900, height: 700)
        defer { host.close() }
        let ownBack = page == .ownBackAlone || page == .ownBackWithGesture
        let name = !fromBack ? "Page 2" : ownBack ? "Our Back" : "Title 1"
        func text() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == name && $0.accessibilityTraits.contains(.button) == fromBack
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { text() != nil }, "\(host.accessibleText())")
        try await Task.sleep(for: .milliseconds(600))
        let answered = escape(from: try #require(text()))
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { path.pages.count < 2 }
        try await Task.sleep(for: .milliseconds(800))
        print("BACK_GESTURE \(page.rawValue) from \(name) answered=\(answered) pages left=\(path.pages.count) of 2")
        #expect(path.pages.count >= 1, "one escape went back twice")
        if page == .ownBackWithGesture || page == .systemBackWithGesture {
            #expect(answered && path.pages == [1], "\(path.pages)")
        }
    }

    struct Visit: Identifiable { let id = UUID() }
    @MainActor @Observable final class Leaving {
        var visit: Visit? = Visit()
        var request: VPLeaveRequest?
        var asked = 0
        var after: [Bool] = []
    }
    private struct Opener: View {
        @Bindable var leaving: Leaving
        var body: some View {
            Text("Opener").sheet(item: $leaving.visit) { _ in
                NavigationStack {
                    Text("Ready copies").background { VPLeavesPage(request: leaving.request) }
                }
            }
        }
    }

    /// As Home, Watchlist and Search open the viewing history for a resume: the sheet's item says who
    /// owns the visit, and closing the sheet clears it. The check must see it before that.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false])
    func aPageThatLeavesFromCodeAsksFirstThenClosesThenStarts(stillWanted: Bool) async throws {
        let leaving = Leaving()
        let visit = try #require(leaving.visit?.id)
        let host = SwiftUIViewDiagnosticHost.LiveHost(Opener(leaving: leaving), width: 900, height: 700)
        defer { host.close() }
        func sheet() -> UIViewController? { host.rootView.window?.rootViewController?.presentedViewController }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { sheet()?.isBeingPresented == false })
        leaving.request = VPLeaveRequest(allowed: {
            leaving.asked += 1
            return stillWanted && leaving.visit?.id == visit
        }, after: { leaving.after.append(leaving.visit == nil) })
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { leaving.asked > 0 })
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { sheet() == nil }
        print("LEAVE_FROM_CODE wanted=\(stillWanted) sheet cleared when the film started=\(leaving.after)")
        #expect(leaving.asked == 1)
        #expect(leaving.after.count == (stillWanted ? 1 : 0))
        #expect((leaving.visit == nil) == stillWanted)
        #expect((sheet() == nil) == stillWanted)
    }

    /// A reset or a profile switch in the same turn takes the request back: nothing is asked, closed or started.
    @Test(.timeLimit(.minutes(1))) func aLeaveRequestTakenBackInTheSameTurnDoesNothing() async throws {
        let leaving = Leaving()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Opener(leaving: leaving), width: 900, height: 700)
        defer { host.close() }
        func sheet() -> UIViewController? { host.rootView.window?.rootViewController?.presentedViewController }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { sheet()?.isBeingPresented == false })
        func request() -> VPLeaveRequest {
            VPLeaveRequest(allowed: { leaving.asked += 1; return true }, after: { leaving.after.append(leaving.visit == nil) })
        }
        leaving.request = request()
        leaving.request = nil
        #expect(await !SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(1)) { leaving.asked > 0 || leaving.visit == nil })
        #expect(leaving.asked == 0 && leaving.after.isEmpty && leaving.visit != nil && sheet() != nil)
        // The same page still answers the next one, so the silence above was not a dead page.
        leaving.request = request()
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(3)) { !leaving.after.isEmpty })
        #expect(leaving.asked == 1 && leaving.after.count == 1)
    }

    /// The real title page: one escape on its text, one Back.
    @Test(.timeLimit(.minutes(1))) func theEscapeGestureLeavesTheTitlePageOnce() async throws {
        let state = IsolatedAppState.make()
        try await state.settingsManager.setString(key: SettingsKeys.tmdbApiKey, value: "fixture-not-a-key")
        let viewModel = DetailViewModel(appState: state, metadataConfigurationProviderFactory: { _ in FrenchTitleStub() })
        let preview = MediaPreview(id: "movie-tmdb-5805", type: .movie, title: "Escape Fixture", tmdbId: 5_805)
        var left = 0
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DetailView(preview: preview, initialAction: .none, onBack: { left += 1 }, initialViewModel: viewModel)
        }
        .environment(state)
        .environment(\.metadataSession, NoNetworkHarness.session())
        .environment(\.secureArtworkRequestPool, NoNetworkHarness.artworkPool()), width: 1_280, height: 1_000)
        defer { host.close(); viewModel.cancelInFlightWork() }
        func heading() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityTraits.contains(.header) && !($0 is UINavigationBar) && $0.accessibilityFrame.height > 0.5
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(8)) { heading() != nil }, "\(host.accessibleText())")
        #expect(escape(from: try #require(heading())), "nothing answered the gesture")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { left > 0 })
        try await Task.sleep(for: .milliseconds(300))
        #expect(left == 1)
    }

    /// The plain (failure) page outside Daybreak. Daybreak's drawn glyphs are
    /// not mounted here: the theme comes from the shared appearance, and the
    /// task-local override does not reach SwiftUI's later renders.
    @Test func thePlainPageExposesOneBackAndOneShare() async throws {
        try await check(loads: false, size: .large)
        try await check(loads: false, size: .accessibility5)
    }
}
