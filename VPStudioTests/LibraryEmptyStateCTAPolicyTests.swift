import Testing
@testable import VPStudio

@Suite("Library Empty State CTA Policy")
struct LibraryEmptyStateCTAPolicyTestsLibraryemptystatectapolicytests {
    @Test
    func eachListTypeHasNonEmptyTitle() {
        let types: [LibraryEmptyStateCTAPolicy.ListType] = [.favorites, .watchlist, .history, .folder, .downloads]
        for type in types {
            #expect(!LibraryEmptyStateCTAPolicy.title(for: type).isEmpty, "Title for \(type) should not be empty")
        }
    }

    @Test
    func eachListTypeHasNonEmptyDescription() {
        let types: [LibraryEmptyStateCTAPolicy.ListType] = [.favorites, .watchlist, .history, .folder, .downloads]
        for type in types {
            #expect(!LibraryEmptyStateCTAPolicy.description(for: type).isEmpty, "Description for \(type) should not be empty")
        }
    }

    @Test
    func eachListTypeHasNonEmptyIcon() {
        let types: [LibraryEmptyStateCTAPolicy.ListType] = [.favorites, .watchlist, .history, .folder, .downloads]
        for type in types {
            #expect(!LibraryEmptyStateCTAPolicy.icon(for: type).isEmpty, "Icon for \(type) should not be empty")
        }
    }

    @Test
    func favoritesActionIsSwitchToDiscover() {
        #expect(LibraryEmptyStateCTAPolicy.ctaAction(for: .favorites) == .switchToDiscover)
    }

    @Test
    func watchlistActionIsSwitchToDiscover() {
        #expect(LibraryEmptyStateCTAPolicy.ctaAction(for: .watchlist) == .switchToDiscover)
    }

    @Test
    func downloadsActionIsOpenSettings() {
        #expect(LibraryEmptyStateCTAPolicy.ctaAction(for: .downloads) == .openSettings)
    }

    @Test
    func eachListTypeUsesExpectedCopyIconLabelAndAction() {
        let cases: [(
            LibraryEmptyStateCTAPolicy.ListType,
            title: String,
            description: String,
            ctaLabel: String,
            icon: String,
            action: LibraryEmptyStateCTAPolicy.CTAAction
        )] = [
            (
                .favorites,
                title: "No Favorites Yet",
                description: "Choose Add to Favorites on a movie or show to keep it here.",
                ctaLabel: "Browse Titles",
                icon: "heart",
                action: .switchToDiscover
            ),
            (
                .watchlist,
                title: "Your Watchlist Is Empty",
                description: "Choose Add to Watchlist on a movie or show to save it for later.",
                ctaLabel: "Browse Titles",
                icon: "bookmark",
                action: .switchToDiscover
            ),
            (
                .history,
                title: "No Watch History",
                description: "Movies and episodes you’ve watched appear here.",
                ctaLabel: "Browse Titles",
                icon: "clock",
                action: .switchToDiscover
            ),
            (
                .folder,
                title: "This Folder Is Empty",
                description: "Move a saved title here from All Titles.",
                ctaLabel: "Show All Titles",
                icon: "folder",
                action: .showAllTitles
            ),
            (
                .downloads,
                title: "No Downloads",
                description: "Downloaded content for offline viewing will appear here.",
                ctaLabel: "Go to Settings",
                icon: "arrow.down.circle",
                action: .openSettings
            )
        ]

        for testCase in cases {
            #expect(LibraryEmptyStateCTAPolicy.title(for: testCase.0) == testCase.title)
            #expect(LibraryEmptyStateCTAPolicy.description(for: testCase.0) == testCase.description)
            #expect(LibraryEmptyStateCTAPolicy.ctaLabel(for: testCase.0) == testCase.ctaLabel)
            #expect(LibraryEmptyStateCTAPolicy.icon(for: testCase.0) == testCase.icon)
            #expect(LibraryEmptyStateCTAPolicy.ctaAction(for: testCase.0) == testCase.action)
        }
    }
}
