import SwiftUI

extension EnvironmentValues {
    /// A test's URL protocol session for title pages built here (and their
    /// related titles). Nil in the app: the providers use their own sessions.
    @Entry var metadataSession: URLSession? = nil
}

@MainActor
extension AppState {
    func browserWritebackRevision(in context: RelatedTitleNavigation.Context) -> UInt64? {
        acceptsBrowserWriteback(in: context) && isPressed(context.scope) ? browserNavigationRevision : nil
    }

    private func acceptsBrowserWriteback(in context: RelatedTitleNavigation.Context) -> Bool {
        activePlayerSession == nil && !isPlayerSessionClosing(nil) && !isMainWindowSuppressedForPlayer
            && !isResettingAllData && relatedTitleNavigation.context(for: context.scope) == context
    }

    private func isPressed(_ scope: RelatedTitleScope) -> Bool {
        switch scope {
        case .discover, .collection: selectedTab == .discover
        case .search: selectedTab == .search
        case .library: selectedTab == .library || selectedTab == .settings
        case .calendar: selectedTab == .calendar
        }
    }

    /// What a destination binding remembers from the moment it is made. Bindings are made while
    /// a page's body is worked out, so whatever is read here works that page out again when it
    /// changes. Home may be mounted behind another tab, and a press between two others is none
    /// of its business: its bindings leave the tab out here and ask for it when they pop.
    private func destinationRevision(in context: RelatedTitleNavigation.Context) -> UInt64? {
        guard context.scope == .discover else { return browserWritebackRevision(in: context) }
        return acceptsBrowserWriteback(in: context) ? homeNavigationRevision : nil
    }

    func retainedBrowserDestination<Item: Equatable>(
        _ scope: RelatedTitleScope, _ selection: ReferenceWritableKeyPath<AppState, Item?>,
        canDismiss: @escaping () -> Bool = { true }
    ) -> Binding<Item?> {
        let context = relatedTitleNavigation.context(for: scope)
        let observedValue = self[keyPath: selection]
        let revision = destinationRevision(in: context)
        return Binding(get: { self[keyPath: selection] }, set: { value in
            // Model actions own pushes. Framework callbacks may only pop the
            // destination this binding observed, in the same visible browser.
            guard value == nil, let observedValue, let revision,
                  self.destinationRevision(in: context) == revision, self.isPressed(scope),
                  self[keyPath: selection] == observedValue, canDismiss(),
                  self.relatedTitleNavigation.isLeaf(in: context, nil) else { return }
            self[keyPath: selection] = nil
        })
    }

    func popRetainedBrowserDetail(in context: RelatedTitleNavigation.Context) {
        guard browserWritebackRevision(in: context) != nil,
              relatedTitleNavigation.isLeaf(in: context, nil) else { return }
        switch context.scope {
        case .discover: discoverDetailRoute = nil
        case .collection: discoverCollectionDetailRoute = nil
        case .search: searchDetailSelection = nil
        case .library: libraryDetailSelection = nil
        case .calendar: calendarDetailSelection = nil
        }
    }
}

/// Adds a real related-title destination to the current Detail page. It does
/// not replace the browser's item destination or the title behind it.
struct BrowserDetailHost: View {
    @Environment(AppState.self) private var appState
    let context: RelatedTitleNavigation.Context
    let preview: MediaPreview
    var initialAction: DetailInitialAction = .none
    var initialPlaybackRequest: DetailPlaybackLaunchRequest?
    var ownsPlaybackRequest: @MainActor (DetailPlaybackLaunchRequest) -> Bool = { _ in false }
    var isRetainedRoot = false
    var entryID: UUID?
    var depth = 0

    private var backAction: (() -> Void)? {
        if let childID = entryID {
            return {
                guard appState.browserWritebackRevision(in: context) != nil else { return }
                _ = appState.relatedTitleNavigation.popLeaf(childID, in: context)
            }
        }
        // The visible Back button is an explicit action, not a framework
        // writeback. It still needs to own this exact root after restoration.
        return isRetainedRoot ? { appState.popRetainedBrowserDetail(in: context) } : nil
    }

    private var childDestination: Binding<RelatedTitleNavigation.Entry?> {
        let observedID = appState.relatedTitleNavigation.child(in: context, of: entryID)?.id
        let revision = appState.browserWritebackRevision(in: context)
        return Binding(
            get: { appState.relatedTitleNavigation.child(in: context, of: entryID) },
            set: { destination in
                // Dismissal of the entire browser for playback isn't Back.
                guard destination == nil, let observedID, let revision,
                      appState.browserWritebackRevision(in: context) == revision else { return }
                appState.relatedTitleNavigation.removeChild(observedID, in: context, of: entryID)
            }
        )
    }

    var body: some View {
        #if DEBUG
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        DetailView(
            preview: preview,
            initialAction: initialAction,
            initialPlaybackRequest: initialPlaybackRequest,
            ownsPlaybackRequest: {
                appState.relatedTitleNavigation.isLeaf(in: context, entryID) && ownsPlaybackRequest($0)
            },
            onSelectRelatedTitle: { related in
                appState.relatedTitleNavigation.push(related, in: context, after: entryID)
            },
            showsRelatedTitles: depth < RelatedTitleNavigation.maximumDepth,
            prefersReleaseScheduleCatalog: context.scope == .calendar,
            browserOrigin: .init(context: context, entryID: entryID),
            onBack: backAction
        )
        .navigationDestination(item: childDestination) { RelatedTitlePage(entry: $0) }
    }
}

/// What the related title's destination returns: the kept entry and nothing else (`OpenTitle` has the why).
struct RelatedTitlePage: View {
    let entry: RelatedTitleNavigation.Entry

    var body: some View {
        BrowserDetailHost(context: entry.context, preview: entry.preview, entryID: entry.id, depth: entry.depth)
    }
}
