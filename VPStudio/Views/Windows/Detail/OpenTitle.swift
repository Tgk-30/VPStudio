import SwiftUI

/// One title opened from a browser page: all that its own page is built from, fixed at the press.
///
/// Why an object: while SwiftUI is still building its comparison tables, it compares what a destination
/// hands over byte by byte. A page made of values and closures, or a closure that captures one, then
/// counts as changed on every call, and the title page and a page above it set each other off hundreds
/// of times in one layout pass. So a title's destination captures one kept object and returns a page
/// that holds that object and nothing else.
@MainActor
final class OpenTitle {
    /// Per page that opens titles, not per scope: the server's Watchlist shares the Library's.
    enum Place: Hashable {
        case home, collection(DiscoverCatalogKind), search, library, watchlist, calendar

        var scope: RelatedTitleScope {
            switch self {
            case .home: .discover
            case .collection: .collection
            case .search: .search
            case .library, .watchlist: .library
            case .calendar: .calendar
            }
        }
    }

    let place: Place
    /// The browser stack it was opened in. A stack that was taken away keeps its old one, so its late Back is refused.
    let context: RelatedTitleNavigation.Context
    /// Nil until this place has opened its first title.
    let preview: MediaPreview?
    let initialAction: DetailInitialAction
    let playbackRequest: DetailPlaybackLaunchRequest?

    fileprivate init(place: Place, context: RelatedTitleNavigation.Context, preview: MediaPreview? = nil,
                     initialAction: DetailInitialAction = .none, playbackRequest: DetailPlaybackLaunchRequest? = nil) {
        self.place = place
        self.context = context
        self.preview = preview
        self.initialAction = initialAction
        self.playbackRequest = playbackRequest
    }
}

/// The last title each place opened. Nothing observes it, so looking one up while a page is worked out wakes nobody.
@MainActor
final class OpenTitles {
    private var last: [OpenTitle.Place: OpenTitle] = [:]

    /// The same object for as long as nothing it is made from changes. Without a title, the last one:
    /// its page may still be sliding away.
    func title(at place: OpenTitle.Place, _ preview: MediaPreview?, action: DetailInitialAction,
               request: DetailPlaybackLaunchRequest?, in context: RelatedTitleNavigation.Context) -> OpenTitle {
        if let kept = last[place], preview == nil
            || kept.preview == preview && kept.initialAction == action && kept.playbackRequest === request && kept.context == context {
            return kept
        }
        let opened = preview.map {
            OpenTitle(place: place, context: context, preview: $0, initialAction: action, playbackRequest: request)
        } ?? OpenTitle(place: place, context: context)
        last[place] = opened
        return opened
    }

    func forget() { last = [:] }
}

@MainActor
extension AppState {
    /// Call it in the body of the page that opens titles, not in the destination's closure: SwiftUI does not
    /// watch what that closure reads, and a new action for the title that is already open would never arrive.
    func openTitle(_ preview: MediaPreview?, at place: OpenTitle.Place, action: DetailInitialAction = .none,
                   request: DetailPlaybackLaunchRequest? = nil) -> OpenTitle {
        openTitles.title(at: place, preview, action: action, request: request,
                         in: relatedTitleNavigation.context(for: place.scope))
    }

    func openTitle(_ route: DiscoverDetailRoute?, at place: OpenTitle.Place) -> OpenTitle {
        openTitle(route?.preview, at: place, action: route?.initialAction ?? .none, request: route?.playbackRequest)
    }

    /// Whether a title's launch request may still start its film: its tab is pressed and its route still carries it.
    func owns(_ request: DetailPlaybackLaunchRequest, for opened: OpenTitle) -> Bool {
        switch opened.place {
        case .home:
            selectedTab == .discover && discoverDetailRoute?.playbackRequest === request
        case .collection(let kind):
            selectedTab == .discover && discoverCollectionSelection == kind
                && discoverCollectionDetailRoute?.playbackRequest === request
        case .search:
            selectedTab == .search && searchDetailSelection == opened.preview && searchDetailPlaybackRequest === request
        case .library, .watchlist, .calendar:
            false
        }
    }
}

/// What a title's destination returns.
struct OpenTitlePage: View {
    let opened: OpenTitle

    init(opened: OpenTitle) {
        self.opened = opened
        #if DEBUG
        if let id = opened.preview?.id {
            Self.handedOver[id] = (times: (Self.handedOver[id]?.times ?? 0) &+ 1, object: ObjectIdentifier(opened),
                                   action: opened.initialAction)
        }
        #endif
    }

    #if DEBUG
    /// Tests only: how often a destination handed over each title's page and what the last one held, by catalog ID.
    /// SwiftUI may ask again whenever the page behind is worked out, because the binding is made there; what counts is
    /// that it gets the same object.
    @MainActor static var handedOver: [String: (times: Int, object: ObjectIdentifier, action: DetailInitialAction)] = [:]
    #endif

    var body: some View { OpenTitleBrowser(opened: opened) }
}

private struct OpenTitleBrowser: View {
    @Environment(AppState.self) private var appState
    let opened: OpenTitle

    var body: some View {
        if let preview = opened.preview {
            BrowserDetailHost(
                context: opened.context,
                preview: preview,
                initialAction: opened.initialAction,
                initialPlaybackRequest: opened.playbackRequest,
                ownsPlaybackRequest: { [appState, opened] in appState.owns($0, for: opened) },
                isRetainedRoot: opened.place != .watchlist
            )
        }
    }
}

extension View {
    /// Opens a title's page. Every page that opens titles goes through here, so none can hand over more than the object.
    func opensTitle(_ item: Binding<MediaPreview?>, _ opened: OpenTitle) -> some View {
        navigationDestination(item: item) { [opened] _ in OpenTitlePage(opened: opened) }
    }

    func opensTitle(_ item: Binding<DiscoverDetailRoute?>, _ opened: OpenTitle) -> some View {
        navigationDestination(item: item) { [opened] _ in OpenTitlePage(opened: opened) }
    }
}
