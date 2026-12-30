import SwiftUI

/// A scroll binding belongs to a particular collection layout, not just to
/// the retained catalog. Keep its phase and visibility off SwiftUI's hot path.
@MainActor
final class DiscoverCollectionScrollSession {
    struct Layout: Equatable {
        let kind: DiscoverCatalogKind
        let revision: UUID
        let width: CGFloat
        let posterWidth: CGFloat
        let spacing: CGFloat
        let textSize: DynamicTypeSize
        var ratingsInCaption = false
    }

    typealias Ownership = BrowserScrollCallbackOwner<Layout>

    struct Demand {
        let lease: Ownership.Lease
        let event: UUID
        let ids: Set<String>
    }

    private let ownership = Ownership()
    private weak var model: DiscoverCollectionViewModel?
    private var stamp: DiscoverCollectionViewModel.ViewportStamp?
    private var visibilityEvent = UUID()
    private var lastVisible = Set<String>()
    private var moving = false
    private var hasMovedInLayout = false
    private var endedAtLeadingEdge = false

    func isCurrent(_ lease: Ownership.Lease?) -> Bool { ownership.current == lease }

    func attach(_ input: Ownership.Input, model: DiscoverCollectionViewModel,
                replacing previous: Ownership.Lease?) -> Ownership.Lease? {
        guard input.viewport == ObjectIdentifier(model), input.layout.kind == model.kind,
              input.layout.revision == model.contentRevision,
              let lease = ownership.renew(input, replacing: previous, live: previous.map(accepts) == true) else { return nil }
        let continuesDrag = moving && self.model === model && previous?.input.layout.kind == input.layout.kind
            && stamp?.revision == input.layout.revision && stamp.map(model.ownsViewport) == true
        detachModel()
        let next = DiscoverCollectionViewModel.ViewportStamp(owner: model.attachViewport(), revision: input.layout.revision)
        self.model = model
        stamp = next
        moving = continuesDrag
        hasMovedInLayout = continuesDrag
        if continuesDrag { model.beginViewportMovement(from: next) }
        return lease
    }

    func detach(_ lease: Ownership.Lease) -> Bool {
        guard ownership.retire(lease) else { return false }
        detachModel()
        return true
    }

    private func detachModel() {
        if let owner = stamp?.owner { model?.detachViewport(owner) }
        model = nil
        stamp = nil
        lastVisible = []
        visibilityEvent = UUID()
        moving = false
        hasMovedInLayout = false
        endedAtLeadingEdge = false
    }

    func accepts(_ lease: Ownership.Lease) -> Bool {
        ownership.represents(lease) && stamp.map { model?.ownsViewport($0) == true } == true
    }

    func remember(_ id: String?, from lease: Ownership.Lease) {
        guard accepts(lease), hasMovedInLayout, !endedAtLeadingEdge, let id, let stamp else { return }
        model?.rememberVisibleItem(id, from: stamp)
    }

    func visibleChanged(_ ids: [String], from lease: Ownership.Lease) -> Demand? {
        guard accepts(lease) else { return nil }
        lastVisible = Set(ids)
        visibilityEvent = UUID()
        return pageDemand(from: lease)
    }

    func phaseChanged(_ phase: ScrollPhase, atTop: Bool, atBottom: Bool = false, from lease: Ownership.Lease) -> Demand? {
        guard accepts(lease), let model, let stamp else { return nil }
        switch phase {
        case .interacting, .decelerating:
            moving = true
            hasMovedInLayout = true
            endedAtLeadingEdge = false
            // The restored target might never become visible before the
            // viewer starts dragging. Reconsider even a pre-restore sample.
            if model.beginViewportMovement(from: stamp), let demand = pageDemand(from: lease) { return demand }
            if atBottom { return bottomDemand(from: lease) }
        case .idle:
            let finishedDrag = moving
            if finishedDrag && atTop {
                // The viewport has settled at the top. A queued tile binding
                // must not turn this into a deeper restore on the next mount.
                endedAtLeadingEdge = true
                model.rememberLeadingEdge(from: stamp)
            }
            moving = false
            if finishedDrag && atBottom { return bottomDemand(from: lease) }
        case .animating:
            moving = false
        case .tracking:
            break
        @unknown default:
            break
        }
        return nil
    }

    private func pageDemand(from lease: Ownership.Lease) -> Demand? {
        guard let model, let stamp, model.acceptVisibleRows(lastVisible, from: stamp),
              model.shouldLoadNextPageIfVisible(lastVisible, revision: stamp.revision) else { return nil }
        return .init(lease: lease, event: visibilityEvent, ids: lastVisible)
    }

    private func bottomDemand(from lease: Ownership.Lease) -> Demand? {
        // SwiftUI can reuse a visible-ID set when attaching a new layout.
        // An actual drag to the bottom is demand even without a new sample.
        guard let model, let stamp, let last = model.items.last?.id,
              model.shouldLoadNextPageIfVisible([last], revision: stamp.revision) else { return nil }
        return .init(lease: lease, event: visibilityEvent, ids: [last])
    }

    func load(_ demand: Demand, whileVisible: @escaping @MainActor () -> Bool = { true }) async {
        guard !Task.isCancelled, accepts(demand.lease), visibilityEvent == demand.event,
              let model, let stamp else { return }
        await model.loadNextPageIfVisible(demand.ids, revision: stamp.revision) {
            guard whileVisible(), self.accepts(demand.lease) else { return false }
            // A bottom drag may have no fresh visible-ID sample yet. Once
            // a new sample arrives, it must still show an unserved tail.
            return self.visibilityEvent == demand.event || model.hasVisibleUnservedTail(self.lastVisible)
        }
    }
}

struct DiscoverCollectionView: View {
    @Environment(AppState.self) private var appState
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    @Environment(\.browserCoveredByHostedPlayback) private var coveredByHostedPlayback
    @Environment(\.browserPageIsShown) private var pageIsShown
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true
    let kind: DiscoverCatalogKind
    @State private var configurationError: String?
    @State private var reloadID = UUID()
    @State private var showsFilters = false
    @State private var showsMetadataSettings = false
    @State private var showsFilterDetails = false
    @State private var viewport = DiscoverCollectionScrollSession()
    @State private var viewportIsMounted = false
    @State private var installedViewport: DiscoverCollectionScrollSession.Ownership.Lease?
    @State private var viewportWidth: CGFloat = 0

    #if DEBUG && targetEnvironment(simulator)
    private struct ScrollProbe: Equatable {
        let page: Int
        let lease: UUID?
    }
    #endif

    private var model: DiscoverCollectionViewModel { appState.discoverCollectionViewModel }
    private var detailRoute: Binding<DiscoverDetailRoute?> {
        appState.retainedBrowserDestination(.collection, \.discoverCollectionDetailRoute)
    }
    private var gridPosterWidth: CGFloat {
        VPAppearanceStore.shared.preferences.posterSize.width(accessibilitySize: dynamicTypeSize.isAccessibilitySize)
    }
    private var gridSpacing: CGFloat { VPAppearanceStore.shared.preferences.density.spacing }

    private var viewportRequest: DiscoverCollectionScrollSession.Ownership.Input? {
        guard ownsCollectionViewport else { return nil }
        return .init(viewport: ObjectIdentifier(model), layout: .init(kind: kind, revision: model.contentRevision,
            width: viewportWidth, posterWidth: gridPosterWidth, spacing: gridSpacing, textSize: dynamicTypeSize,
            ratingsInCaption: VPAppearanceStore.shared.preferences.posterRatings.resolved(for: dynamicTypeSize) == .caption))
    }

    private func scrollPosition(revision: UUID, lease: DiscoverCollectionScrollSession.Ownership.Lease?) -> Binding<String?> {
        Binding(get: {
            model.scrollTarget(for: kind, revision: revision)
        }, set: { id in
            // SwiftUI can report nil while the collection is covered or
            // reparented. Only an actual return to the top clears the bookmark.
            guard let lease, viewportRequest == lease.input else { return }
            viewport.remember(id, from: lease)
        })
    }
    private var hasCurrentCollection: Bool { model.kind == kind }
    /// Opened from Home with no movie and TV catalog (journey J3).
    private var lacksCatalog: Bool { hasCurrentCollection && model.lacksCatalog }
    private var collectionTitle: String {
        CatalogSetupPolicy.pageTitle(for: kind, lacksCatalog: lacksCatalog,
                                     loadedTitle: hasCurrentCollection ? model.title : kind.title)
    }
    private var presentationContext: DiscoverCollectionMasthead.Context {
        guard hasCurrentCollection else { return .collection }
        if model.appliedFilters != nil { return .filtered }
        return model.semantics == .curatedSnapshot ? .snapshot : .collection
    }
    private var ownsCollectionViewport: Bool {
        viewportIsMounted && !coveredByHostedPlayback && appState.isShown(.discover, page: pageIsShown) && appState.discoverCollectionSelection == kind
            && model.kind == kind && appState.discoverCollectionDetailRoute == nil && appState.activePlayerSession == nil
            && !showsFilters && !appState.isResettingAllData && configurationError == nil
    }

    var body: some View {
        let request = viewportRequest
        let previous = installedViewport
        let rendered = request != nil && previous?.input == request ? previous : nil
        ScrollView {
            VStack(alignment: .leading, spacing: 24) {
                let usesYAWF = hasCurrentCollection && model.isUsingYAWFCatalog
                // The bar already names the collection; the card appears only
                // when it says something more about where the titles come from.
                if !lacksCatalog, DiscoverCollectionMasthead.addsInformation(context: presentationContext, usesYAWF: usesYAWF) {
                    DiscoverCollectionMasthead(title: collectionTitle, symbol: kind.symbol, context: presentationContext,
                        usesYAWF: usesYAWF)
                }
                if hasCurrentCollection, let filters = model.appliedFilters {
                    DiscoverCollectionActiveFilters(chips: filters.chips(for: kind, genres: model.filterGenres),
                        showsDetails: $showsFilterDetails,
                        onRemove: { applyFilters(filters.removing($0, kind: kind)) },
                        onClear: { Task { await model.clearFilters() } })
                }
                if hasCurrentCollection, configurationError == nil, let error = model.refreshErrorMessage {
                    DiscoverCollectionRefreshNotice(message: error, isRefreshing: model.isRefreshing,
                        onRetry: { Task { await reload(force: true) } })
                }
                if lacksCatalog, configurationError == nil {
                    CatalogSetupCard(onConnectMetadata: { showsMetadataSettings = true }, onWatchDownloads: {
                        appState.downloadsBrowseWorkspace.selectedTab = .watch
                        appState.selectedTab = .downloads
                    })
                    .disabled(appState.isResettingAllData)
                } else if let error = configurationError ?? (hasCurrentCollection && model.items.isEmpty ? model.errorMessage : nil) {
                    VPStateCard(systemImage: "wifi.exclamationmark", title: "Couldn't load the collection", message: error,
                                actionTitle: "Retry", action: { Task { await reload(retryingPage: true) } })
                        .frame(maxWidth: .infinity)
                } else if !hasCurrentCollection || (model.items.isEmpty && model.isLoading) {
                    ProgressView("Opening collection…")
                        .frame(maxWidth: .infinity, minHeight: 72)
                } else if let unavailable = model.unavailableMessage, model.errorMessage == nil {
                    if model.yawfAudience?.allows(kind) == false {
                        VPStateCard(systemImage: "person.crop.circle", title: "Not available on this profile", message: unavailable)
                            .frame(maxWidth: .infinity)
                    } else {
                        VPStateCard(systemImage: "rectangle.stack", title: MetadataSetupCopy.title,
                                    message: unavailable,
                                    actionTitle: "Connect Catalog", action: { showsMetadataSettings = true })
                            .frame(maxWidth: .infinity)
                    }
                } else if model.items.isEmpty && !model.requiresManualContinuation && !model.reachedPageLimit {
                    ContentUnavailableView {
                        Label("No titles in this collection", systemImage: "rectangle.stack")
                    } description: {
                        Text(model.appliedFilters == nil ? "Refresh this collection or try another one on Home."
                             : "Try fewer filters or a wider year range.")
                    } actions: {
                        if model.appliedFilters != nil, model.supportsFilters {
                            Button("Edit filters", systemImage: "line.3.horizontal.decrease") { showsFilters = true }
                                .buttonStyle(VPButtonStyle(kind: .secondary))
                                .accessibilityIdentifier("discover.collection.edit-empty-filters")
                        } else {
                            Button("Refresh") { Task { await reload(force: true) } }
                                .buttonStyle(VPButtonStyle(kind: .secondary))
                                .accessibilityIdentifier("discover.collection.refresh")
                        }
                    }
                    .frame(maxWidth: .infinity)
                }
                if hasCurrentCollection, !lacksCatalog {
                    collectionGrid(posterWidth: gridPosterWidth, spacing: gridSpacing)
                    if let state = DiscoverCollectionPageState(
                        hasTitles: !model.items.isEmpty, hasConfigurationError: configurationError != nil,
                        isAvailable: model.unavailableMessage == nil, isLoading: model.isLoading,
                        pageError: model.errorMessage, hasMore: model.hasMore, reachedLimit: model.reachedPageLimit,
                        requiresContinuation: model.requiresManualContinuation) {
                        DiscoverCollectionPageFooter(count: model.items.count, state: state,
                            onLoadMore: { Task { await model.loadNextPage() } },
                            onRetry: { Task { await reload(retryingPage: true) } })
                            .disabled(model.isRefreshing)
                    }
                }
            }
            .padding(28)
            .padding(.bottom, 120)
        }
        .scrollPosition(id: scrollPosition(revision: model.contentRevision, lease: rendered))
        .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.25) { ids in
            guard let rendered, viewportRequest == rendered.input else { return }
            schedulePage(viewport.visibleChanged(ids, from: rendered))
        }
        .onScrollPhaseChange { _, phase, context in
            guard let rendered, viewportRequest == rendered.input else { return }
            let geometry = context.geometry
            let offset = geometry.contentOffset.y + geometry.contentInsets.top
            let end = geometry.contentSize.height + geometry.contentInsets.top + geometry.contentInsets.bottom
                - geometry.containerSize.height
            let atTop = geometry.containerSize.height > 0 && offset <= 1
            let atBottom = geometry.containerSize.height > 0 && end.isFinite && end > 1 && offset.isFinite && offset >= end - 1
            schedulePage(viewport.phaseChanged(phase, atTop: atTop, atBottom: atBottom, from: rendered))
        }
        .onGeometryChange(for: CGFloat.self) { geometry in
            geometry.size.width.isFinite ? geometry.size.width.rounded() : 0
        } action: { width in
            guard viewport.isCurrent(previous) else { return }
            viewportWidth = width
        }
        .onAppear {
            guard viewport.isCurrent(previous) else { return }
            viewportIsMounted = true
            updateViewport(request, replacing: previous)
        }
        .onChange(of: request) { _, request in updateViewport(request, replacing: previous) }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: model.currentPage) {
            guard FunctionalSimulatorQA.isEnabled, model.isUsingYAWFCatalog, model.allowsSeries,
                  model.currentPage == 1, model.appliedFilters == nil,
                  ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_COLLECTION_FILTERS"] == "1" else { return }
            applyFilters(DiscoverCollectionFilterDraft(type: .series, genreIDs: [16, 10765], yearFrom: 2020,
                yearTo: 2024, minimumRating: 7, minimumVotes: 500, originalLanguage: "ja", sort: .releaseDateDesc))
        }
        .task(id: ScrollProbe(page: model.currentPage, lease: rendered?.owner)) {
            guard FunctionalSimulatorQA.isEnabled, let rendered, viewport.accepts(rendered),
                  let raw = ProcessInfo.processInfo.environment["VPSTUDIO_QA_COLLECTION_SCROLL_PAGES"],
                  let pages = Int(raw), model.currentPage < min(pages, 20),
                  let last = model.items.last, model.errorMessage == nil else { return }
            try? await Task.sleep(for: .seconds(1))
            guard !Task.isCancelled, viewportRequest == rendered.input, viewport.accepts(rendered) else { return }
            // Moves the real grid into the next-page visibility threshold.
            schedulePage(viewport.phaseChanged(.interacting, atTop: false, from: rendered))
            viewport.remember(last.id, from: rendered)
            _ = viewport.phaseChanged(.idle, atTop: false, from: rendered)
        }
        #endif
        .background {
            if useObsidianGlass {
                VPBackground(suppressesMaterial: true)
            } else {
                VPMenuBackground().ignoresSafeArea()
            }
        }
        .modifier(VPNavigationTitleModifier(title: collectionTitle, replacesBackButton: true))
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                if hasCurrentCollection, !lacksCatalog, model.yawfAudience?.allows(kind) != false {
                    Button { showsFilters = true } label: {
                        Label("Filters", systemImage: model.appliedFilters == nil
                            ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill")
                    }.buttonStyle(VPBarButtonStyle())
                        .accessibilityIdentifier("discover.collection.filters")
                        .accessibilityValue(model.appliedFilters == nil ? "None applied" : "Filters applied")
                        .disabled(model.isUsingYAWFCatalog && !model.supportsFilters)
                }
            }
        }
        .sheet(isPresented: $showsFilters) {
            DiscoverCollectionFiltersSheet(model: model, kind: kind, onApply: applyFilters,
                                           onSettings: { appState.selectedTab = .settings })
        }
        .sheet(isPresented: $showsMetadataSettings, onDismiss: { Task { await reload(force: true) } }) {
            MetadataSettingsSheet(doneAccessibilityID: "discover.collection.metadataSettings.done",
                                  onDone: { showsMetadataSettings = false })
        }
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .opensTitle(detailRoute, appState.openTitle(appState.discoverCollectionDetailRoute, at: .collection(kind)))
        .task(id: kind) {
            await reload()
            #if DEBUG && targetEnvironment(simulator)
            if FunctionalSimulatorQA.isEnabled,
               ProcessInfo.processInfo.environment["VPSTUDIO_QA_COLLECTION_MENU"] == "filters" { showsFilters = true }
            #endif
        }
        .task(id: model.appliedFilters) {
            // Filtered state can also be restored directly or applied without
            // ever presenting the editor. Resolve labels without gating results.
            guard let filters = model.appliedFilters, !filters.genreIDs.isEmpty,
                  model.filterGenres.isEmpty else { return }
            await model.loadGenres(type: filters.type)
        }
        .refreshable { await reload(force: true) }
        .onReceive(NotificationCenter.default.publisher(for: .metadataProviderDidChange)) { _ in
            Task { await reload() }
        }
        .onChange(of: model.yawfAudience) { old, new in
            guard old != nil, old != new else { return }
            showsFilters = false
            appState.discoverCollectionDetailRoute = nil
        }
        .onDisappear {
            guard viewport.isCurrent(previous) else { return }
            reloadID = UUID()
            viewportIsMounted = false
            updateViewport(nil, replacing: previous)
        }
    }

    private func collectionGrid(posterWidth: CGFloat, spacing: CGFloat) -> some View {
        let columns = [GridItem(.adaptive(minimum: posterWidth + 4), spacing: spacing, alignment: .top)]
        return LazyVGrid(columns: columns, spacing: spacing) {
            ForEach(model.items) { item in
                let details = {
                    appState.discoverCollectionDetailRoute = DiscoverNavigationPolicy.browseRoute(for: item)
                }
                Button(action: details) {
                    MediaCardView(item: item,
                        posterWidth: posterWidth,
                        ratingSourceLabel: model.appliedFilters == nil ? nil : "IMDb",
                        showsTypeInCaption: !MediaCardCaptionPolicy.isSingleType(model.items))
                }
                .buttonStyle(.plain)
                .id(item.id)
                .accessibilityIdentifier("discover.collection.item.\(item.id)")
                .accessibilityHint("Show title details.")
                .posterHoldMenu(for: item, allowsLibrary: !model.isUsingYAWFCatalog, moreInfo: details)
                .limitArtworkDemandToScrollViewport()
            }
        }
        .scrollTargetLayout()
        .environment(\.artworkDemandSuspended, !ownsCollectionViewport)
    }

    private func updateViewport(_ request: DiscoverCollectionScrollSession.Ownership.Input?,
                                replacing previous: DiscoverCollectionScrollSession.Ownership.Lease?) {
        guard request == viewportRequest || request == nil else { return }
        if let request {
            if let next = viewport.attach(request, model: model, replacing: previous) { installedViewport = next }
        } else if let previous, viewport.detach(previous) {
            installedViewport = nil
        }
    }

    private func schedulePage(_ demand: DiscoverCollectionScrollSession.Demand?) {
        guard let demand else { return }
        Task { @MainActor in
            await viewport.load(demand, whileVisible: { viewportRequest == demand.lease.input })
        }
    }

    private func applyFilters(_ draft: DiscoverCollectionFilterDraft) {
        Task {
            do { try await model.applyFilters(draft) }
            catch { configurationError = IndexerLogSanitizer.displayMessage(for: error) }
        }
    }

    private func reload(force: Bool = false, retryingPage: Bool = false) async {
        let id = UUID()
        reloadID = id
        do {
            let configuration = try await appState.browserMetadataConfiguration()
            try Task.checkCancellation()
            guard id == reloadID else { return }
            configurationError = nil
            if force {
                await model.refresh(kind: kind, configuration: configuration)
            } else {
                await model.load(kind: kind, configuration: configuration, retryingPage: retryingPage)
            }
        } catch {
            guard id == reloadID, !DiscoverCollectionErrorPolicy.isCancellation(error), !Task.isCancelled else { return }
            if model.isUsingYAWFCatalog {
                showsFilters = false
                appState.discoverCollectionDetailRoute = nil
                model.invalidateYAWFCatalog()
            }
            configurationError = DiscoverCollectionErrorPolicy.message(for: error)
        }
    }
}

// MARK: - Collection presentation

/// One name for the missing thing in sentences: "movie and TV catalog" (journey J4, J12).
enum DiscoverCollectionCopy {
    static let catalogWithoutCollections =
        "This movie and TV catalog doesn't offer collections. Add a TMDB key in Settings → Movie & TV Metadata to browse them."
}

struct DiscoverCollectionMasthead: View {
    enum Context {
        case collection, snapshot, filtered

        var label: String {
            switch self {
            case .collection: "Home collection"
            case .snapshot: "Curated collection"
            case .filtered: "Filtered catalog"
            }
        }
    }

    let title: String
    let symbol: String
    let context: Context
    let usesYAWF: Bool

    static func addsInformation(context: Context, usesYAWF: Bool) -> Bool {
        context != .collection || usesYAWF
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            FlowLayout(spacing: VPSpace.normal, wrapsWideItems: true) {
                Label(context.label, systemImage: context == .filtered ? "line.3.horizontal.decrease" : symbol)
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.accentLight)
                    .fixedSize(horizontal: false, vertical: true)
                if usesYAWF {
                    Label("YAWF Stream catalog", systemImage: "server.rack")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            if context == .snapshot {
                Text("A curated selection, not a live ranking.")
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background {
            let shape = RoundedRectangle(cornerRadius: VPRadius.surface)
            shape.fill(VPColor.contentPlane)
                .overlay {
                    shape.fill(.linearGradient(colors: [VPColor.accent.opacity(0.09), .clear],
                                              startPoint: .topLeading, endPoint: .trailing))
                }
                .overlay { shape.strokeBorder(VPColor.neutral.opacity(0.12)) }
        }
        .accessibilityElement(children: .contain)
    }
}

struct DiscoverCollectionActiveFilters: View {
    let chips: [DiscoverCollectionFilterChip]
    @Binding var showsDetails: Bool
    let onRemove: (String) -> Void
    let onClear: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    private var canCollapse: Bool {
        chips.count > 8 || (chips.count > 3 && dynamicTypeSize.isAccessibilitySize)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if canCollapse {
                Button {
                    showsDetails.toggle()
                } label: {
                    HStack(spacing: VPSpace.tight) {
                        Text("\(chips.count) active filters").fixedSize(horizontal: false, vertical: true)
                        Image(systemName: showsDetails ? "chevron.up" : "chevron.down").accessibilityHidden(true)
                    }
                }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityValue(showsDetails ? "Expanded" : "Collapsed")
                .accessibilityHint(showsDetails ? "Hides the applied filters." : "Shows which filters are applied.")
                .accessibilityIdentifier("discover.collection.applied-filter-details")
            } else {
                Text("Active filters")
                    .font(VPFont.sectionHeader)
                    .foregroundStyle(VPColor.textSecondary)
                    .accessibilityAddTraits(.isHeader)
            }
            if !canCollapse || showsDetails { filterActions }
        }
        .accessibilityElement(children: .contain)
    }

    private var filterActions: some View {
        FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
            ForEach(chips) { chip in
                Button {
                    onRemove(chip.id)
                } label: {
                    HStack(spacing: VPSpace.tight) {
                        Text(chip.title).fixedSize(horizontal: false, vertical: true)
                        Image(systemName: "xmark")
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(VPColor.textSecondary)
                            .accessibilityHidden(true)
                    }
                }
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .accessibilityLabel("Remove \(chip.title) filter")
                .accessibilityIdentifier("discover.collection.active-filter.\(chip.id)")
            }
            Button("Clear filters", action: onClear)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("discover.collection.clear-filters")
        }
    }
}

struct DiscoverCollectionRefreshNotice: View {
    let message: String
    let isRefreshing: Bool
    let onRetry: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let layout = dynamicTypeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.normal))
            : AnyLayout(HStackLayout(alignment: .center, spacing: VPSpace.normal))
        layout {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Label("Couldn't refresh the collection", systemImage: "wifi.exclamationmark")
                    .font(VPFont.sectionHeader)
                    .foregroundStyle(VPColor.warning)
                Text("Showing the last loaded titles.")
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textPrimary)
                Text(message)
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Button(isRefreshing ? "Refreshing…" : "Retry refresh", action: onRetry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(isRefreshing)
                .accessibilityIdentifier("discover.collection.retry-refresh")
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.normal)
        .glassSurface(.rest, cornerRadius: VPRadius.card)
        .accessibilityElement(children: .contain)
    }
}

enum DiscoverCollectionPageState: Equatable {
    case more, continueLooking, loading, failed(String), finished, limited

    init?(hasTitles: Bool, hasConfigurationError: Bool, isAvailable: Bool, isLoading: Bool,
          pageError: String?, hasMore: Bool, reachedLimit: Bool, requiresContinuation: Bool = false) {
        guard !hasConfigurationError, hasTitles || (isAvailable && !isLoading && pageError == nil
            && (reachedLimit || (hasMore && requiresContinuation))) else { return nil }
        if let pageError { self = .failed(pageError) }
        else if !isAvailable { return nil }
        else if isLoading { self = .loading }
        else if hasMore { self = requiresContinuation ? .continueLooking : .more }
        else { self = reachedLimit ? .limited : .finished }
    }
}

struct DiscoverCollectionPageFooter: View {
    let count: Int
    let state: DiscoverCollectionPageState
    let onLoadMore: () -> Void
    let onRetry: () -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !dynamicTypeSize.isAccessibilitySize {
                HStack(spacing: VPSpace.roomy) {
                    summary
                    Spacer(minLength: 0)
                    action
                }
            }
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                summary
                action
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, VPSpace.roomy)
        .padding(.vertical, VPSpace.normal)
        .glassSurface(.rest, cornerRadius: VPRadius.card)
        .accessibilityElement(children: .contain)
    }

    private var summary: some View {
        VStack(alignment: .leading, spacing: VPSpace.micro) {
            if case .failed(let message) = state {
                Label("Couldn't load more titles", systemImage: "wifi.exclamationmark")
                    .font(VPFont.sectionHeader)
                    .foregroundStyle(VPColor.warning)
                    .fixedSize(horizontal: false, vertical: true)
                    .accessibilityIdentifier("discover.collection.page-error")
                Text(message)
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if count > 0 {
                Text(count == 1 ? "1 title loaded" : "\(count.formatted()) titles loaded")
                    .font(VPFont.captionEmph)
                    .foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if state == .continueLooking {
                Text("No new titles in the last few pages.")
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if state == .finished || state == .limited {
                Text(state == .limited ? "This collection’s browsing limit has been reached." : "End of this collection")
                    .font(VPFont.label)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    @ViewBuilder
    private var action: some View {
        switch state {
        case .more:
            Button("Load more", systemImage: "arrow.down", action: onLoadMore)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("discover.collection.load-more")
        case .continueLooking:
            Button("Keep Looking", systemImage: "arrow.down", action: onLoadMore)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("discover.collection.keep-looking")
        case .loading:
            Label("Loading more…", systemImage: "ellipsis")
                .font(VPFont.label)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
                .padding(.horizontal, VPSpace.roomy)
                .frame(minHeight: VPSpace.minTapTarget)
        case .failed:
            Button("Retry", systemImage: "arrow.clockwise", action: onRetry)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("discover.collection.retry-page")
        case .finished, .limited:
            EmptyView()
        }
    }
}
