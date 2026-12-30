import Foundation
import Observation
import os

/// Retained above the browser window so opening a movie does not discard its collection.
@MainActor
@Observable
final class DiscoverCollectionViewModel {
    struct ViewportStamp: Equatable {
        let owner: UUID?
        let revision: UUID
    }

    private(set) var kind: DiscoverCatalogKind?
    private(set) var items: [MediaPreview] = []
    private(set) var currentPage = 0
    private(set) var contentRevision = UUID()
    private(set) var hasMore = false
    private(set) var requiresManualContinuation = false
    private(set) var isLoading = false
    private(set) var isRefreshing = false
    private(set) var refreshErrorMessage: String?
    private(set) var errorMessage: String?
    private(set) var semantics: MetadataDiscoverySemantics = .unavailable
    private(set) var reachedPageLimit = false
    private(set) var appliedFilters: DiscoverCollectionFilterDraft?
    private(set) var genres: [Genre] = []
    private(set) var isLoadingGenres = false
    private(set) var genreError: String?
    private(set) var yawfAudience: YAWFDiscoveryAudience?
    // SwiftUI writes this on scroll. Keep it as a retained bookmark, not an
    // observable grid input that invalidates the surface for each new row.
    @ObservationIgnored var visibleItemID: String?
    @ObservationIgnored private var viewportOwner: UUID?
    @ObservationIgnored private var awaitingRestoredItemID: String?
    @ObservationIgnored private var waitsForViewportMovement = false
    @ObservationIgnored private var configuration: MetadataProviderConfiguration?
    @ObservationIgnored private var provider: (any MetadataProvider)?
    @ObservationIgnored private var requestID = UUID()
    @ObservationIgnored private var retainedItemIDs: Set<String> = []
    @ObservationIgnored private var previousPageTailIDs: Set<String> = []
    @ObservationIgnored private var genreRequestID = UUID()
    private var genreCache: [MediaType: [Genre]] = [:]
    @ObservationIgnored private let providerFactory: @Sendable (MetadataProviderConfiguration) -> any MetadataProvider
    private static let visiblePageThreshold = 6
    private static let pageScanBudget = 3
    private static let pageLimit = 500

    init(providerFactory: @escaping @Sendable (MetadataProviderConfiguration) -> any MetadataProvider = {
        if let access = $0.yawfCatalog { return YAWFCatalogProvider(access: access) }
        return CachingMetadataProvider(wrapping: MetadataProviderFactory.make(configuration: $0), configuration: $0)
    }) {
        self.providerFactory = providerFactory
    }

    var isUsingYAWFCatalog: Bool { configuration?.yawfCatalog != nil }
    /// Loaded with no movie and TV catalog at all (no key, no YAWF Stream catalogue).
    var lacksCatalog: Bool { configuration.map { !$0.isConfigured } ?? false }
    var allowsSeries: Bool { !isUsingYAWFCatalog || yawfAudience == .full }
    var supportsFilters: Bool {
        semantics == .live && (!isUsingYAWFCatalog || yawfAudience != nil)
            && (kind.map { yawfAudience?.allows($0) != false } ?? true)
            && provider?.supportsAdvancedDiscoveryFilters == true
    }
    var mediaType: MediaType { appliedFilters?.type ?? kind?.mediaType ?? .movie }
    var filterGenres: [Genre] { genreCache[mediaType] ?? [] }
    var collectionTitle: String {
        guard let kind else { return "Collection" }
        return yawfAudience?.collectionTitle(for: kind) ?? kind.title(for: semantics)
    }
    var title: String {
        appliedFilters == nil ? collectionTitle : (mediaType == .movie ? "Discover Movies" : "Discover TV Shows")
    }
    var unavailableMessage: String? {
        if let kind, yawfAudience?.allows(kind) == false { return "This YAWF Stream profile browses curated movies only." }
        if semantics == .unavailable { return DiscoverCollectionCopy.catalogWithoutCollections }
        if appliedFilters != nil && !supportsFilters { return "These filters need a live catalog with advanced discovery support. Clear the filters or connect a supported provider." }
        if kind?.isAvailable(for: semantics) == false { return "Upcoming releases need a live catalog. Your provider's featured snapshot cannot establish future release dates." }
        return nil
    }

    func attachViewport() -> UUID {
        let owner = UUID()
        viewportOwner = owner
        awaitingRestoredItemID = visibleItemID
        // The returned grid can expose a page that finished behind Details
        // or the player. Laying out those new rows is not scroll demand.
        waitsForViewportMovement = currentPage > 0 && hasMore
        return owner
    }

    func detachViewport(_ owner: UUID) {
        guard viewportOwner == owner else { return }
        viewportOwner = nil
        awaitingRestoredItemID = nil
        waitsForViewportMovement = false
    }

    func ownsViewport(_ stamp: ViewportStamp) -> Bool {
        stamp.owner != nil && stamp.owner == viewportOwner && stamp.revision == contentRevision
    }

    func scrollTarget(for kind: DiscoverCatalogKind, revision: UUID) -> String? {
        // A real catalog replacement still invalidates the binding, while
        // paging and ordinary scroll samples keep the current target alive.
        guard self.kind == kind, contentRevision == revision else { return nil }
        return visibleItemID
    }

    func acceptVisibleRows(_ ids: Set<String>, from stamp: ViewportStamp) -> Bool {
        guard ownsViewport(stamp), !ids.isEmpty else { return false }
        if let target = awaitingRestoredItemID {
            guard ids.contains(target) else { return false }
            awaitingRestoredItemID = nil
        }
        return true
    }

    @discardableResult
    func beginViewportMovement(from stamp: ViewportStamp) -> Bool {
        guard ownsViewport(stamp) else { return false }
        awaitingRestoredItemID = nil
        let wasWaiting = waitsForViewportMovement
        waitsForViewportMovement = false
        return wasWaiting
    }

    func rememberVisibleItem(_ id: String, from stamp: ViewportStamp) {
        guard ownsViewport(stamp), awaitingRestoredItemID == nil, retainedItemIDs.contains(id),
              visibleItemID != id else { return }
        visibleItemID = id
    }

    func rememberLeadingEdge(from stamp: ViewportStamp) {
        guard ownsViewport(stamp), awaitingRestoredItemID == nil, visibleItemID != nil else { return }
        visibleItemID = nil
    }

    func applyFilters(_ draft: DiscoverCollectionFilterDraft) async throws {
        guard let kind, let configuration else { return }
        let normalized = try draft.normalized()
        guard normalized.type != .series || allowsSeries else { throw YAWFCatalogError.accessDenied }
        let next = normalized.isDefault(for: kind) ? nil : normalized
        guard next == nil || supportsFilters else { throw MetadataProviderIdentifierPolicy.unsupportedIdentifierError("advanced-discovery") }
        guard appliedFilters != next else { return }
        appliedFilters = next
        await load(kind: kind, configuration: configuration, force: true)
    }

    func clearFilters() async {
        guard let kind, let configuration, appliedFilters != nil else { return }
        appliedFilters = nil
        await load(kind: kind, configuration: configuration, force: true)
    }

    func loadGenres(type: MediaType) async {
        guard supportsFilters, type != .series || allowsSeries, let provider else { return }
        let id = UUID()
        genreRequestID = id
        genreError = nil
        if let cached = genreCache[type] { genres = cached; isLoadingGenres = false; return }
        genres = []
        isLoadingGenres = true
        defer { if genreRequestID == id { isLoadingGenres = false } }
        do {
            let result = try await provider.getGenres(type: type)
            try Task.checkCancellation()
            guard genreRequestID == id else { return }
            var seen: Set<Int> = []
            genres = result.filter { $0.id > 0 && !$0.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty && seen.insert($0.id).inserted }
                .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
            genreCache[type] = genres
        } catch {
            guard genreRequestID == id, !DiscoverCollectionErrorPolicy.isCancellation(error), !Task.isCancelled else { return }
            if error is YAWFCatalogError {
                clearDeniedResults()
                errorMessage = DiscoverCollectionErrorPolicy.message(for: error)
            }
            genreError = DiscoverCollectionErrorPolicy.message(for: error)
        }
    }

    func invalidateYAWFCatalog() {
        guard isUsingYAWFCatalog else { return }
        configuration = nil
        provider = nil
        semantics = .unavailable
        appliedFilters = nil
        clearDeniedResults()
        errorMessage = nil
    }

    private func clearDeniedResults() {
        requestID = UUID()
        genreRequestID = UUID()
        genreCache = [:]
        genres = []
        genreError = nil
        isLoadingGenres = false
        yawfAudience = nil
        resetPages()
        hasMore = false
        isLoading = false
    }

    private func resetPages() {
        contentRevision = UUID()
        awaitingRestoredItemID = nil
        waitsForViewportMovement = false
        isRefreshing = false
        refreshErrorMessage = nil
        retainedItemIDs = []
        previousPageTailIDs = []
        items = []
        currentPage = 0
        visibleItemID = nil
        reachedPageLimit = false
        requiresManualContinuation = false
    }

    func load(kind: DiscoverCatalogKind, configuration: MetadataProviderConfiguration, force: Bool = false,
              retryingPage: Bool = false) async {
        let kindChanged = self.kind != kind
        let configurationChanged = self.configuration != configuration
        let changed = kindChanged || configurationChanged
        let canRetry = retryingPage && errorMessage != nil
        guard changed || force || (!isLoading && !isRefreshing && (currentPage == 0 || canRetry)) else { return }
        let id = UUID()
        requestID = id
        if kindChanged { appliedFilters = nil }
        if configurationChanged {
            yawfAudience = nil
            genreRequestID = UUID()
            genreCache = [:]
            genres = []
            genreError = nil
            isLoadingGenres = false
        }
        if changed || force { resetPages() }
        self.kind = kind
        self.configuration = configuration
        provider = providerFactory(configuration)
        semantics = provider?.capabilities.discoverySemantics ?? .unavailable
        isLoading = false
        errorMessage = nil
        if let access = configuration.yawfCatalog, yawfAudience == nil || force {
            isLoading = true
            hasMore = false
            do {
                let audience = try await YAWFCatalogProvider(access: access).discoveryAudience()
                try Task.checkCancellation()
                guard requestID == id else { return }
                if yawfAudience != audience {
                    genreRequestID = UUID()
                    isLoadingGenres = false
                    genreCache = [:]
                    genres = []
                    genreError = nil
                    if audience == .moviesOnly, appliedFilters?.type == .series { appliedFilters = nil }
                }
                yawfAudience = audience
            } catch {
                guard requestID == id else { return }
                if !DiscoverCollectionErrorPolicy.isCancellation(error), !Task.isCancelled {
                    clearDeniedResults()
                    errorMessage = DiscoverCollectionErrorPolicy.message(for: error)
                }
                isLoading = false
                return
            }
            isLoading = false
        }
        hasMore = unavailableMessage == nil
        guard hasMore else { return }
        await loadNextPage()
    }

    func refresh(kind: DiscoverCatalogKind, configuration: MetadataProviderConfiguration) async {
        guard !Task.isCancelled else { return }
        // Keep only the confirmed catalog and filters. A new configuration
        // or a YAWF profile refresh must still re-check access before display.
        guard self.kind == kind, self.configuration == configuration, !isUsingYAWFCatalog,
              !items.isEmpty, unavailableMessage == nil, let provider else {
            await load(kind: kind, configuration: configuration, force: true)
            return
        }
        guard !isRefreshing else { return }
        await requestPage(1, provider: provider, kind: kind, replacingVisiblePages: true)
    }

    func loadNextPage() async {
        guard !isLoading, !isRefreshing, hasMore, let provider, let kind else { return }
        await requestPage(currentPage + 1, provider: provider, kind: kind, replacingVisiblePages: false)
    }

    private func requestPage(_ firstPage: Int, provider: any MetadataProvider, kind: DiscoverCatalogKind,
                             replacingVisiblePages: Bool, continuesLookahead: (@MainActor () -> Bool)? = nil) async {
        let id = UUID()
        requestID = id
        isLoading = !replacingVisiblePages
        isRefreshing = replacingVisiblePages
        if replacingVisiblePages {
            if viewportOwner != nil { waitsForViewportMovement = true }
        } else {
            errorMessage = nil
        }
        defer {
            if requestID == id {
                isLoading = false
                isRefreshing = false
            }
        }
        do {
            let requestedFilters = appliedFilters
            let expectedType = requestedFilters?.type ?? kind.mediaType
            for page in firstPage..<(firstPage + Self.pageScanBudget) {
                try Task.checkCancellation()
                // The admitted page can still be kept. It doesn't authorize
                // another read after the viewer leaves that viewport or tail.
                if page != firstPage, continuesLookahead?() == false { return }
                let result = try await fetchPage(page, provider: provider, kind: kind, filters: requestedFilters)
                try Task.checkCancellation()
                guard requestID == id else { return }
                guard result.page == page else { throw URLError(.badServerResponse) }
                var sawValidTitle = false
                var newIDs: Set<String> = []
                let newItems = result.items.filter { item in
                    guard item.type == expectedType,
                          !item.id.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return false }
                    sawValidTitle = true
                    return (replacingVisiblePages || !retainedItemIDs.contains(item.id)) && newIDs.insert(item.id).inserted
                }
                guard sawValidTitle || result.items.isEmpty else { throw URLError(.badServerResponse) }
                let more = page < min(result.totalPages, Self.pageLimit)
                // Empty and overlap-only pages have no new cells to trigger a
                // request. Advance their cursor, but stop after a short scan.
                if newItems.isEmpty && more {
                    if !replacingVisiblePages {
                        currentPage = page
                        hasMore = true
                        if continuesLookahead == nil { requiresManualContinuation = true }
                    }
                    continue
                }
                if replacingVisiblePages {
                    // Publish only the confirmed new order. Keep the bookmark
                    // if the fresh page still contains it.
                    let bookmark = visibleItemID.flatMap { newIDs.contains($0) ? $0 : nil }
                    contentRevision = UUID()
                    previousPageTailIDs = []
                    retainedItemIDs = newIDs
                    awaitingRestoredItemID = viewportOwner == nil ? nil : bookmark
                    waitsForViewportMovement = viewportOwner != nil
                    items = newItems
                    visibleItemID = bookmark
                    errorMessage = nil
                    refreshErrorMessage = nil
                } else if !newItems.isEmpty {
                    previousPageTailIDs = Set(items.suffix(Self.visiblePageThreshold).map(\.id))
                    retainedItemIDs.formUnion(newIDs)
                    items += newItems
                }
                currentPage = page
                reachedPageLimit = page >= Self.pageLimit && result.totalPages > page
                hasMore = more
                requiresManualContinuation = false
                Logger(subsystem: "com.tgk30.VPStudio", category: "discover-collection")
                    .info("collection kind=\(kind.rawValue) filtered=\(requestedFilters != nil) page=\(page) count=\(self.items.count) hasMore=\(self.hasMore)")
                return
            }
            if replacingVisiblePages {
                refreshErrorMessage = "The first few pages returned no titles. Your previous results are still here."
            } else if hasMore {
                requiresManualContinuation = true
            }
        } catch {
            guard requestID == id else { return }
            if !DiscoverCollectionErrorPolicy.isCancellation(error), !Task.isCancelled {
                let message = DiscoverCollectionErrorPolicy.message(for: error)
                if error is YAWFCatalogError {
                    clearDeniedResults()
                    errorMessage = message
                } else if replacingVisiblePages {
                    refreshErrorMessage = message
                } else {
                    errorMessage = message
                }
                Logger(subsystem: "com.tgk30.VPStudio", category: "discover-collection")
                    .info("collection request failed kind=\(kind.rawValue) firstPage=\(firstPage) retained=\(self.items.count)")
            }
        }
    }

    private func fetchPage(_ page: Int, provider: any MetadataProvider, kind: DiscoverCatalogKind,
                           filters: DiscoverCollectionFilterDraft?) async throws -> MetadataSearchResult {
        if let filters {
            return try await provider.discover(type: filters.type, filters: filters.request(page: page))
        }
        if let access = configuration?.yawfCatalog, let yawfAudience {
            return try await YAWFCatalogProvider(access: access).collection(kind: kind, audience: yawfAudience, page: page)
        }
        return try await kind.fetch(using: provider, page: page)
    }

    func shouldLoadNextPageIfVisible(_ ids: Set<String>, revision: UUID) -> Bool {
        guard revision == contentRevision, !ids.isEmpty, currentPage > 0,
              hasMore, !isLoading, !isRefreshing, errorMessage == nil,
              !requiresManualContinuation, !waitsForViewportMovement else { return false }
        return hasVisibleUnservedTail(ids)
    }

    func hasVisibleUnservedTail(_ ids: Set<String>) -> Bool {
        items.suffix(Self.visiblePageThreshold).contains { item in
            ids.contains(item.id) && !previousPageTailIDs.contains(item.id)
        }
    }

    func loadNextPageIfVisible(_ ids: Set<String>, revision: UUID,
                               whileViewportDemandsPage: @escaping @MainActor () -> Bool = { true }) async {
        guard !Task.isCancelled, shouldLoadNextPageIfVisible(ids, revision: revision),
              whileViewportDemandsPage(), let provider, let kind else { return }
        let owner = viewportOwner
        await requestPage(currentPage + 1, provider: provider, kind: kind, replacingVisiblePages: false,
            continuesLookahead: {
                self.viewportOwner == owner && self.contentRevision == revision && whileViewportDemandsPage()
            })
    }
}
