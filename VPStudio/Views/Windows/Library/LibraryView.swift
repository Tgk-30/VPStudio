import SwiftUI
import os

enum LibraryLayoutPolicy {
    static let rootPinsContentToTop = true
    static let emptyStatePinsContentToTop = true
    static let emptyStateTopPadding: CGFloat = 20
    static let topTabMaxWidth: CGFloat = 720

    static func showsEmptyState(for selectedList: UserLibraryEntry.ListType, entryCount: Int, historyCount: Int) -> Bool {
        switch selectedList {
        case .history:
            return historyCount == 0
        default:
            return entryCount == 0
        }
    }
}

enum LibraryReadPresentation: Equatable {
    case loading, current, retained, unavailable

    init(hasSnapshot: Bool, isLoading: Bool, failed: Bool) {
        if hasSnapshot { self = failed ? .retained : .current }
        else { self = failed && !isLoading ? .unavailable : .loading }
    }
}

private let libraryImportLogger = Logger(subsystem: "com.vpstudio", category: "library-import")

enum LibraryFolderCreationPolicy {
    static let keyboardDismissDelayMilliseconds: UInt64 = 80

    static func normalizedName(_ input: String) -> String? {
        let trimmed = input.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? nil : trimmed
    }
}

enum LibraryFolderSelectionPolicy {
    static let maximumVisibleFolderCount = LibraryCSVImportService.maximumFoldersPerList

    static func boundedUniqueFolders(_ folders: [LibraryFolder]) -> [LibraryFolder] {
        var seenIDs = Set<String>()
        var result: [LibraryFolder] = []
        result.reserveCapacity(min(folders.count, maximumVisibleFolderCount))

        for selectsSystemFolders in [true, false] {
            for folder in folders where folder.isSystem == selectsSystemFolders {
                guard result.count < maximumVisibleFolderCount else { return result }
                guard seenIDs.insert(folder.id).inserted else { continue }
                result.append(folder)
            }
        }
        return result
    }

    static func selectedManualFolder(
        from folders: [LibraryFolder],
        selectedFolderID: String?
    ) -> LibraryFolder? {
        guard let selectedFolderID else { return nil }
        return folders.first(where: { $0.id == selectedFolderID && $0.isSystem == false })
    }

    static func selectedFolderIDAfterReload(
        loadedFolders: [LibraryFolder],
        currentSelection: String?
    ) -> String? {
        guard let currentSelection else { return nil }
        return loadedFolders.contains(where: { $0.id == currentSelection }) ? currentSelection : nil
    }

    static func manualFolderOrderIDs(afterReloading loadedFolders: [LibraryFolder]) -> [String] {
        loadedFolders.filter { !$0.isSystem }.map(\.id)
    }

    static func orderedUserFolders(
        _ userFolders: [LibraryFolder],
        manualFolderOrderIDs: [String]
    ) -> [LibraryFolder] {
        guard !manualFolderOrderIDs.isEmpty else { return Array(userFolders.prefix(maximumVisibleFolderCount)) }
        var byID: [String: LibraryFolder] = [:]
        for folder in userFolders where byID[folder.id] == nil {
            byID[folder.id] = folder
        }
        var seenIDs = Set<String>()
        var ordered = manualFolderOrderIDs.compactMap { id -> LibraryFolder? in
            guard seenIDs.insert(id).inserted else { return nil }
            return byID[id]
        }
        if ordered.count < userFolders.count {
            ordered.append(contentsOf: userFolders.filter { seenIDs.insert($0.id).inserted })
        }
        return Array(ordered.prefix(maximumVisibleFolderCount))
    }
}

enum LibrarySelectionTransitionPolicy {
    // Entering or leaving History already schedules the list load. Only
    // edits within an open History search need a second, debounced read.
    static func historyEditDelay(from previous: LibraryTextFilter.Query?, to current: LibraryTextFilter.Query?) -> Duration? {
        guard let previous, let current, previous != current else { return nil }
        return current.isEmpty ? .zero : .milliseconds(180)
    }

    static func shouldResetTransientFolderState(
        previous: UserLibraryEntry.ListType,
        next: UserLibraryEntry.ListType
    ) -> Bool {
        previous != next
    }
}

enum LibraryLoadingSurfacePolicy {
    static let title = "Loading Library"
    static let message = "Fetching watchlist, favorites, and history."

    static func shouldShowLoadingSurface(isLoadingSelection: Bool) -> Bool {
        isLoadingSelection
    }
}

enum LibraryActionFailurePolicy {
    enum Action: Equatable {
        case createFolder
        case editFolder
        case moveTitle
        case removeTitle(listName: String)
        case refreshTitles(listName: String)
        case reorderFolders
        case deleteFolder
    }

    static func appError(for error: Error, action: Action) -> AppError {
        AppError(error, fallback: .unknown(fallbackMessage(for: action)))
    }

    private static func fallbackMessage(for action: Action) -> String {
        switch action {
        case .createFolder:
            return "Couldn't create the folder."
        case .editFolder:
            return "Couldn't save changes to the folder."
        case .moveTitle:
            return "Couldn't move this title right now."
        case .removeTitle(let listName):
            return "Couldn't remove this title from \(listName)."
        case .refreshTitles(let listName):
            return "Couldn't refresh duplicate titles in \(listName)."
        case .reorderFolders:
            return "Couldn't save the new folder order."
        case .deleteFolder:
            return "Couldn't delete this folder."
        }
    }
}

enum LibraryFeedbackMessage: Equatable {
    case status(String)
    case error(AppError)
}

enum LibraryFeedbackPresentationPolicy {
    static func message(statusMessage: String?, actionError: AppError?) -> LibraryFeedbackMessage? {
        if let actionError {
            return .error(actionError)
        }

        guard let statusMessage, !statusMessage.isEmpty else { return nil }
        return .status(statusMessage)
    }
}

enum LibraryTitleRefreshPolicy {
    static func canStartRefresh(
        selectedList: UserLibraryEntry.ListType,
        isRefreshing: Bool
    ) -> Bool {
        selectedList != .history && !isRefreshing
    }

    static func refreshingMessage(for listType: UserLibraryEntry.ListType) -> String {
        "Refreshing \(listType.displayName)..."
    }

    static func completionMessage(
        for listType: UserLibraryEntry.ListType,
        removedCount: Int
    ) -> String {
        _ = removedCount
        return "\(listType.displayName) refreshed. Titles with different IDs were kept separate."
    }
}

enum LibraryHeaderActionKind: String, CaseIterable, Identifiable {
    case sort
    case export
    case `import`
    case refresh

    var id: String { rawValue }
}

struct LibraryHeaderActionSpec: Identifiable, Equatable {
    let kind: LibraryHeaderActionKind
    let title: String
    let systemImage: String
    let isEnabled: Bool

    var id: LibraryHeaderActionKind { kind }
}

enum LibraryActionRowPolicy {
    static func actions(
        selectedList: UserLibraryEntry.ListType,
        isRefreshing: Bool
    ) -> [LibraryHeaderActionSpec] {
        [
            LibraryHeaderActionSpec(
                kind: .sort,
                title: "Sort",
                systemImage: "arrow.up.arrow.down",
                isEnabled: true
            ),
            LibraryHeaderActionSpec(
                kind: .export,
                title: "Export",
                systemImage: "square.and.arrow.up",
                isEnabled: true
            ),
            LibraryHeaderActionSpec(
                kind: .import,
                title: "Import",
                systemImage: "square.and.arrow.down",
                isEnabled: true
            ),
            LibraryHeaderActionSpec(
                kind: .refresh,
                title: isRefreshing ? "Refreshing..." : "Refresh",
                systemImage: isRefreshing ? "hourglass" : "arrow.clockwise",
                isEnabled: LibraryTitleRefreshPolicy.canStartRefresh(
                    selectedList: selectedList,
                    isRefreshing: isRefreshing
                )
            ),
        ]
    }
}

enum LibraryFolderLabelPolicy {
    static let topLevelTitle = "Unsorted"
    private static let pathSeparator = " › "

    static func chipTitle(for folder: LibraryFolder, in allFolders: [LibraryFolder]) -> String {
        fullPath(for: folder, in: allFolders)
    }

    static func fullPath(for folder: LibraryFolder, in allFolders: [LibraryFolder]) -> String {
        guard !isSystemRoot(folder) else { return topLevelTitle }

        let segments = manualPathSegments(for: folder, in: allFolders)
        guard !segments.isEmpty else { return folder.name }
        return segments.joined(separator: pathSeparator)
    }

    static func fullPathsByID(in allFolders: [LibraryFolder]) -> [String: String] {
        let folderByID = Dictionary(uniqueKeysWithValues: allFolders.map { ($0.id, $0) })
        var labels: [String: String] = [:]
        labels.reserveCapacity(allFolders.count)

        for folder in allFolders {
            if isSystemRoot(folder) {
                labels[folder.id] = topLevelTitle
                continue
            }
            var segments = [folder.name]
            var visitedIDs: Set<String> = [folder.id]
            var parentID = folder.parentId
            var remainingDepth = 64
            while let id = parentID,
                  let parent = folderByID[id],
                  visitedIDs.insert(parent.id).inserted,
                  remainingDepth > 0 {
                remainingDepth -= 1
                if parent.isSystem || parent.folderKind == .systemRoot { break }
                segments.insert(parent.name, at: 0)
                parentID = parent.parentId
            }
            labels[folder.id] = segments.joined(separator: pathSeparator)
        }
        return labels
    }

    private static func manualPathSegments(for folder: LibraryFolder, in allFolders: [LibraryFolder]) -> [String] {
        guard !isSystemRoot(folder) else { return [topLevelTitle] }

        let folderByID = Dictionary(uniqueKeysWithValues: allFolders.map { ($0.id, $0) })
        var segments = [folder.name]
        var visitedIDs: Set<String> = [folder.id]
        var currentParentID: String? = folder.parentId

        while let pid = currentParentID,
              let parent = folderByID[pid],
              !visitedIDs.contains(parent.id) {
            visitedIDs.insert(parent.id)

            if parent.isSystem || parent.folderKind == .systemRoot {
                break
            }

            segments.insert(parent.name, at: 0)
            currentParentID = parent.parentId
        }

        return segments
    }

    private static func isSystemRoot(_ folder: LibraryFolder) -> Bool {
        folder.isSystem && folder.folderKind == .systemRoot
    }
}

enum LibraryFolderReorderPolicy {
    static func reorderedIDs(
        orderedFolderIDs: [String],
        draggedFolderID: String?,
        destinationFolderID: String
    ) -> [String]? {
        guard let draggedFolderID,
              draggedFolderID != destinationFolderID,
              let fromIndex = orderedFolderIDs.firstIndex(of: draggedFolderID),
              let toIndex = orderedFolderIDs.firstIndex(of: destinationFolderID),
              fromIndex != toIndex else {
            return nil
        }

        var reorderedIDs = orderedFolderIDs
        reorderedIDs.move(
            fromOffsets: IndexSet(integer: fromIndex),
            toOffset: toIndex > fromIndex ? toIndex + 1 : toIndex
        )
        return reorderedIDs
    }

    static func shouldPersist(reorderedIDs: [String], currentIDs: [String]) -> Bool {
        reorderedIDs != currentIDs
    }
}

enum LibraryImportOutcomePolicy {
    static func displayedHistoryMediaIDs(from historyEntries: [WatchHistory]) -> [String] {
        var seen = Set<String>()
        var ordered: [String] = []
        for entry in historyEntries {
            if seen.insert(entry.mediaId).inserted {
                ordered.append(entry.mediaId)
            }
        }
        return ordered
    }

    static func preferredListType(after summary: LibraryCSVImportSummary) -> UserLibraryEntry.ListType? {
        if summary.watchlistImported > 0 { return .watchlist }
        if summary.favoritesImported > 0 { return .favorites }
        if summary.historyImported > 0 { return .history }
        return nil
    }

    static func importStatusMessage(from summary: LibraryCSVImportSummary) -> String {
        if summary.watchlistImported == 0, summary.favoritesImported == 0, summary.historyImported == 0 {
            if summary.ratingsImported > 0 {
                return "Import finished: no new library items, but \(summary.ratingsImported) ratings were imported."
            }
            return "Import finished: no new library items were added."
        }
        return "Import added W:\(summary.watchlistImported) F:\(summary.favoritesImported) H:\(summary.historyImported) from \(summary.rowsImported) rows. Repeated IMDb IDs across files were merged."
    }
}

enum LibraryMetadataHydrationPolicy {
    struct Candidate: Sendable, Hashable, Equatable {
        let requestedID: String
        let detailID: String
        let type: MediaType
        let knownTMDBID: Int?

        init(
            requestedID: String,
            detailID: String,
            type: MediaType,
            knownTMDBID: Int? = nil
        ) {
            self.requestedID = requestedID
            self.detailID = detailID
            self.type = type
            self.knownTMDBID = knownTMDBID
        }
    }

    static func candidates(
        for ids: [String],
        mediaItems: [String: MediaItem],
        allowsTMDbIdentifier: Bool = true,
        prefersOMDbTitleLookup: Bool = false
    ) -> [Candidate] {
        var seen = Set<String>()

        return ids.compactMap { requestedID in
            guard seen.insert(requestedID).inserted else { return nil }
            guard let item = mediaItems[requestedID] else { return nil }
            let needsArtwork = !item.hasArtwork
            let needsIMDbRating = item.imdbRating == nil
            guard needsArtwork || needsIMDbRating else { return nil }

            if let imdbID = IMDbIdentifierPolicy.appScopedID(in: item.id) {
                return Candidate(
                    requestedID: requestedID,
                    detailID: imdbID,
                    type: item.type,
                    knownTMDBID: item.tmdbId
                )
            }

            if let imdbID = IMDbIdentifierPolicy.appScopedID(in: requestedID) {
                return Candidate(
                    requestedID: requestedID,
                    detailID: imdbID,
                    type: item.type,
                    knownTMDBID: item.tmdbId
                )
            }

            let title = item.title.trimmingCharacters(in: .whitespacesAndNewlines)
            if prefersOMDbTitleLookup, !title.isEmpty {
                return Candidate(
                    requestedID: requestedID,
                    detailID: OMDbTitleLookupPolicy.lookupID(title: title, year: item.year),
                    type: item.type,
                    knownTMDBID: item.tmdbId
                )
            }

            if allowsTMDbIdentifier, let tmdbID = item.tmdbId
                ?? MetadataProviderIdentifierPolicy.tmdbID(from: item.id)
                ?? MetadataProviderIdentifierPolicy.tmdbID(from: requestedID) {
                return Candidate(
                    requestedID: requestedID,
                    detailID: "tmdb-\(tmdbID)",
                    type: item.type,
                    knownTMDBID: tmdbID
                )
            }

            if !title.isEmpty {
                return Candidate(
                    requestedID: requestedID,
                    detailID: title,
                    type: item.type,
                    knownTMDBID: item.tmdbId
                )
            }

            return nil
        }
    }

    static func shouldPersist(
        hydratedType: MediaType,
        hydratedTMDBID: Int?,
        requestedType: MediaType,
        knownTMDBID: Int?
    ) -> Bool {
        guard hydratedType == requestedType else { return false }

        if let knownTMDBID, let hydratedTMDBID, knownTMDBID != hydratedTMDBID {
            return false
        }

        return true
    }

    static func identitiesAreCompatible(
        hydrated item: MediaItem,
        requestedItem: MediaItem,
        knownTMDBID: Int?
    ) -> Bool {
        guard item.type == requestedItem.type else { return false }
        if let knownTMDBID, let hydratedTMDBID = item.tmdbId {
            return hydratedTMDBID == knownTMDBID
        }

        let hydratedIMDbID = IMDbIdentifierPolicy.appScopedID(in: item.id)
        let requestedIMDbID = IMDbIdentifierPolicy.appScopedID(in: requestedItem.id)
        if let hydratedIMDbID, let requestedIMDbID {
            return hydratedIMDbID == requestedIMDbID
        }

        guard let hydratedYear = item.year,
              let requestedYear = requestedItem.year,
              hydratedYear == requestedYear else { return false }
        let hydratedTitle = normalizedIdentityTitle(item.title)
        let requestedTitle = normalizedIdentityTitle(requestedItem.title)
        return !hydratedTitle.isEmpty && hydratedTitle == requestedTitle
    }

    static func hydratedItemPreservingKnownAliases(
        _ item: MediaItem,
        requestedItem: MediaItem,
        knownTMDBID: Int?
    ) -> MediaItem {
        guard identitiesAreCompatible(
            hydrated: item,
            requestedItem: requestedItem,
            knownTMDBID: knownTMDBID
        ) else { return requestedItem }
        var bridgedItem = item
        if bridgedItem.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            bridgedItem.title = requestedItem.title
        }
        bridgedItem.year = bridgedItem.year ?? requestedItem.year
        bridgedItem.posterPath = bridgedItem.posterPath ?? requestedItem.posterPath
        bridgedItem.backdropPath = bridgedItem.backdropPath ?? requestedItem.backdropPath
        bridgedItem.overview = bridgedItem.overview ?? requestedItem.overview
        if bridgedItem.genres.isEmpty {
            bridgedItem.genres = requestedItem.genres
        }
        bridgedItem.imdbRating = bridgedItem.imdbRating ?? requestedItem.imdbRating
        bridgedItem.runtime = bridgedItem.runtime ?? requestedItem.runtime
        bridgedItem.status = bridgedItem.status ?? requestedItem.status
        if let requestedLastFetched = requestedItem.lastFetched {
            if let hydratedLastFetched = bridgedItem.lastFetched {
                bridgedItem.lastFetched = max(hydratedLastFetched, requestedLastFetched)
            } else {
                bridgedItem.lastFetched = requestedLastFetched
            }
        }
        if bridgedItem.tmdbId == nil {
            bridgedItem.tmdbId = knownTMDBID ?? requestedItem.tmdbId
        }
        return bridgedItem
    }

    static func itemsToPersist(hydrated item: MediaItem, requestedID: String) -> [MediaItem] {
        guard item.id != requestedID else { return [item] }
        return [item, item.withID(requestedID)]
    }

    private static func normalizedIdentityTitle(_ title: String) -> String {
        title.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: .current)
            .trimmingCharacters(in: .whitespacesAndNewlines)
            .replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression)
    }
}

struct LibraryTitleOrganization {
    struct Scope: Equatable {
        let list: UserLibraryEntry.ListType
        let folderID: String?
        let query: LibraryTextFilter.Query
    }

    let scope: Scope
    private(set) var selectedIDs: Set<String> = []

    init(scope: Scope) { self.scope = scope }

    static func canUseSnapshot(_ presentation: LibraryReadPresentation?, isLoading: Bool,
                               resultsPending: Bool) -> Bool {
        !isLoading && !resultsPending && (presentation == nil || presentation == .current)
    }

    func shownEntries(in entries: [UserLibraryEntry], canRender: (String) -> Bool) -> [UserLibraryEntry] {
        var seen = Set<String>()
        return entries.filter { entry in
            entry.listType == scope.list && (scope.folderID == nil || entry.folderId == scope.folderID)
                && canRender(entry.mediaId) && seen.insert(entry.id).inserted
        }
    }

    func selection(in shown: [UserLibraryEntry]) -> [UserLibraryEntry] {
        guard !selectedIDs.isEmpty else { return [] }
        return shown.filter { selectedIDs.contains($0.id) }
    }

    @discardableResult
    mutating func selectAllShown(_ shown: [UserLibraryEntry]) -> Bool {
        guard !shown.isEmpty, shown.count <= LibraryTitleMoveError.maximumCount else { return false }
        selectedIDs = Set(shown.map(\.id))
        return true
    }

    @discardableResult
    mutating func toggle(_ id: String, in shown: [UserLibraryEntry]) -> Bool {
        guard shown.contains(where: { $0.id == id }) else { return false }
        if selectedIDs.remove(id) != nil { return true }
        let current = selection(in: shown)
        guard current.count < LibraryTitleMoveError.maximumCount else { return false }
        selectedIDs = Set(current.map(\.id))
        selectedIDs.insert(id)
        return true
    }

    mutating func clear() { selectedIDs.removeAll() }
}

struct LibraryTitleSelectionBar: View {
    let selectedCount: Int
    let shownCount: Int
    let canSelect: Bool
    let canClear: Bool
    let canMove: Bool
    let selectAll: () -> Void
    let clear: () -> Void
    let move: () -> Void
    let done: () -> Void

    private var exceedsLimit: Bool { shownCount > LibraryTitleMoveError.maximumCount }

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    count
                    selectionActions
                    Spacer(minLength: VPSpace.snug)
                    finishActions
                }
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    count
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.snug) { selectionActions }
                        VStack(alignment: .leading, spacing: VPSpace.snug) { selectionActions }
                    }
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: VPSpace.snug) { finishActions }
                        VStack(alignment: .leading, spacing: VPSpace.snug) { finishActions }
                    }
                }
            }
            if exceedsLimit {
                Text("Filter the list to select up to \(LibraryTitleMoveError.maximumCount) titles at once.")
                    .font(.footnote)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(VPSpace.normal)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.thinMaterial, in: RoundedRectangle(cornerRadius: VPRadius.control))
    }

    private var count: some View {
        Text("\(selectedCount) of \(shownCount) selected")
            .font(VPFont.label)
            .foregroundStyle(VPColor.textPrimary)
            .fixedSize(horizontal: false, vertical: true)
            .accessibilityIdentifier("library.organizer.count")
    }

    @ViewBuilder private var selectionActions: some View {
        Button("Select All Shown", action: selectAll)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(!canSelect || shownCount == 0 || selectedCount == shownCount || exceedsLimit)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("library.organizer.selectAll")
        Button("Clear Selection", action: clear)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(!canClear)
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("library.organizer.clear")
    }

    @ViewBuilder private var finishActions: some View {
        Button(action: move) {
            Label("Move to Folder", systemImage: "folder")
        }
        .buttonStyle(VPButtonStyle(kind: .primary))
        .disabled(!canMove)
        .fixedSize(horizontal: true, vertical: false)
        .accessibilityIdentifier("library.organizer.move")
        Button("Done", action: done)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .fixedSize(horizontal: true, vertical: false)
            .accessibilityIdentifier("library.organizer.done")
    }
}

private struct LibraryTitleMoveRequest: Identifiable {
    let id = UUID()
    let scope: LibraryTitleOrganization.Scope
    let entries: [UserLibraryEntry]
}

private struct LibraryFolderEditorRequest: Identifiable {
    let id = UUID()
    let listType: UserLibraryEntry.ListType
    var folder: LibraryFolder?
    var initialParentID: String {
        parentID ?? LibraryFolder.systemFolderID(for: listType)
    }
    var parentID: String?
}

private struct LibraryFolderOrderRequest: Identifiable, Sendable {
    let id = UUID()
    let list: UserLibraryEntry.ListType
    let rows: [LibraryFolderOrderRow]
}

private enum LibraryFolderAction {
    case edit(LibraryFolder), createChild(LibraryFolder), delete(LibraryFolder)
}

struct LibraryView: View {
    @Environment(\.vpLanguage) private var navText
    @Environment(\.dynamicTypeSize) private var appearanceTextSize
    @Environment(AppState.self) private var appState
    private var presentPlayerWindow = PlayerWindowPresentation()

    @State private var selectedList: UserLibraryEntry.ListType = .watchlist
    @State private var previewBrowseScope = LibraryBrowseScope()
    @State private var previewPosterViewport = LibraryPosterViewport()

    private struct BrowseSelection: Equatable {
        let list: UserLibraryEntry.ListType
        let folderID: String?
        let sort: LibrarySortOption
    }

    private struct SearchRequest: Equatable, Sendable {
        let list: UserLibraryEntry.ListType
        let folderID: String?
        let sort: LibrarySortOption
        let revision: Int
        let query: LibraryTextFilter.Query
    }

    private struct SearchResult: Sendable {
        let request: SearchRequest
        var entries: [UserLibraryEntry] = []
        var originalTitles: [String: String] = [:]
        var history: [LibraryHistoryPolicy.Row] = []
    }

    private struct PosterActivityRequest: Equatable {
        let selection: BrowseSelection
        let browseRevision: Int
        let watchRevision: Int
        let dataGeneration: UInt64
    }

    @State private var searchResult: SearchResult?
    @State private var browseDataRevision = 0
    @State private var loadedBrowseSelection: BrowseSelection?
    @State private var failedSavedSelection: BrowseSelection?
    @State private var posterActivity: [String: LibraryPosterActivity] = [:]
    @State private var posterWatchRevision = 0

    @State private var entries: [UserLibraryEntry] = []
    @State private var historyEntries: [WatchHistory] = []
    @State private var historyPage = LibraryHistoryPage()
    @State private var loadedHistoryQuery: LibraryTextFilter.Query?
    @State private var failedHistoryQuery: LibraryTextFilter.Query?
    @State private var historyViewport = LibraryHistoryViewport()
    @State private var historyRestorationAnchor: LibraryHistoryPolicy.Identity?
    @State private var isOlderHistoryLoadFailed = false
    @State private var isLoadingOlderHistory = false
    @State private var olderHistoryTask: Task<Void, Never>?
    @State private var folders: [LibraryFolder] = []
    @State private var mediaItems: [String: MediaItem] = [:]

    /// Pushed detail for the Library tab, hoisted to AppState so it survives the player
    /// dismissing/re-opening the main window (see `AppState.libraryDetailSelection`).
    private var librarySelection: Binding<MediaPreview?> {
        appState.retainedBrowserDestination(.library, \.libraryDetailSelection)
    }
    @State private var loadTask: Task<Void, Never>?
    @State private var metadataHydrationTask: Task<Void, Never>?
    @State private var didRestoreLibrarySelection = false
    @State private var historyResumeTask: Task<Void, Never>?
    @State private var historyResumeToken: UUID?
    @State private var historyResumeFence: ResumeHistoryCommitFence?
    @State private var resolvingHistory: LibraryHistoryPolicy.Identity?
    @VPConfirmation private var historyPendingRemoval: LibraryHistoryPolicy.Row?
    @State private var historyPendingSourceChoice: LibraryHistoryPolicy.Row?
    @State private var historySourceNotice: SavedResumeSourceNotice?

    private let initialUserRatings: [String: TasteEvent]
    private var userRatings: [String: TasteEvent] {
        disablesAutomaticTasks ? initialUserRatings : appState.browserTasteRatings.ratings
    }

    @State private var titleOrganization: LibraryTitleOrganization?
    @State private var titleMoveRequest: LibraryTitleMoveRequest?
    @State private var movedTitlesResult: (id: String, message: String)?
    @State private var folderEditorRequest: LibraryFolderEditorRequest?
    @State private var folderOrderRequest: LibraryFolderOrderRequest?
    @State private var isShowingFolderBrowser = false
    @State private var folderBrowserQuery = ""
    @State private var deferredFolderAction: LibraryFolderAction?
    @State private var isShowingCSVImportSheet = false
    @State private var isShowingTitleListImportSheet = false
    @State private var isShowingListBackupSheet = false
    @State private var isShowingCSVExportSheet = false
    @State private var isShowingViewingStats = false
    @AppStorage(LibraryViewingStatsPreference.storageKey) private var showsHistoryStats = LibraryViewingStatsPreference.defaultValue
    @State private var historyInsights = LibraryHistoryInsightsLoader()
    @State private var historyInsightsRevision: UInt64 = 0
    @State private var isShowingMediaSources = false
    @State private var isShowingYAWFViewingHistory = false
    @State private var isShowingYAWFRequests = false
    @State private var isShowingYAWFLibrary = false
    @State private var isShowingYAWFWatchlist = false
    #if DEBUG && targetEnvironment(simulator)
    @State private var didOpenYAWFHistoryForQA = false
    #endif
    @VPConfirmation private var folderPendingDeletion: LibraryFolder?
    @State private var statusMessage: String?
    @State private var actionError: AppError?
    @State private var isRefreshingTitleDuplicates = false
    @State private var draggedFolderID: String?
    @State private var manualFolderOrderIDs: [String] = []
    @State private var isLoadingSelection = true
    @State private var selectionLoadToken = 0
    #if DEBUG && targetEnvironment(simulator)
    @State private var didExerciseFolderEditor = false
    @State private var qaPosterScrollTarget: String?
    #endif
    @AppStorage(VPDesignFlags.useObsidianGlassKey) private var useObsidianGlass = true

    private let disablesAutomaticTasks: Bool
    private let initialCreateFolderName: String
    private let initialCreateFolderErrorMessage: String?
    private let initialCreateFolderIsSubmitting: Bool
    private let autoFocusesCreateFolderNameField: Bool
    private let isSettingsDestination: Bool

    init(
        isSettingsDestination: Bool = false,
        initialSelectedList: UserLibraryEntry.ListType = .watchlist,
        initialSelectedFolderID: String? = nil,
        initialEntries: [UserLibraryEntry] = [],
        initialHistoryEntries: [WatchHistory] = [],
        initialFolders: [LibraryFolder] = [],
        initialMediaItems: [String: MediaItem] = [:],
        initialSortOption: LibrarySortOption = .dateAddedDesc,
        initialUserRatings: [String: TasteEvent] = [:],
        initialIsShowingCreateFolderSheet: Bool = false,
        initialIsShowingCSVImportSheet: Bool = false,
        initialIsShowingCSVExportSheet: Bool = false,
        initialCreateFolderListType: UserLibraryEntry.ListType = .watchlist,
        initialFolderPendingDeletion: LibraryFolder? = nil,
        initialStatusMessage: String? = nil,
        initialActionError: AppError? = nil,
        initialIsRefreshingTitleDuplicates: Bool = false,
        initialManualFolderOrderIDs: [String] = [],
        initialIsLoadingSelection: Bool = true,
        initialCreateFolderName: String = "",
        initialCreateFolderErrorMessage: String? = nil,
        initialCreateFolderIsSubmitting: Bool = false,
        autoFocusesCreateFolderNameField: Bool = true,
        disablesAutomaticTasks: Bool = false
    ) {
        self.isSettingsDestination = isSettingsDestination
        _selectedList = State(initialValue: initialSelectedList)
        _previewBrowseScope = State(initialValue: LibraryBrowseScope(folderID: initialSelectedFolderID, sort: initialSortOption))
        _entries = State(initialValue: initialEntries)
        _historyEntries = State(initialValue: initialHistoryEntries)
        _folders = State(initialValue: initialFolders)
        _mediaItems = State(initialValue: initialMediaItems)
        self.initialUserRatings = initialUserRatings
        _folderEditorRequest = State(initialValue: initialIsShowingCreateFolderSheet
            ? LibraryFolderEditorRequest(listType: initialCreateFolderListType) : nil)
        _isShowingCSVImportSheet = State(initialValue: initialIsShowingCSVImportSheet)
        _isShowingCSVExportSheet = State(initialValue: initialIsShowingCSVExportSheet)
        _folderPendingDeletion = VPConfirmation(wrappedValue: initialFolderPendingDeletion)
        _statusMessage = State(initialValue: initialStatusMessage)
        _actionError = State(initialValue: initialActionError)
        _isRefreshingTitleDuplicates = State(initialValue: initialIsRefreshingTitleDuplicates)
        _manualFolderOrderIDs = State(initialValue: initialManualFolderOrderIDs)
        _isLoadingSelection = State(initialValue: initialIsLoadingSelection)
        self.initialCreateFolderName = initialCreateFolderName
        self.initialCreateFolderErrorMessage = initialCreateFolderErrorMessage
        self.initialCreateFolderIsSubmitting = initialCreateFolderIsSubmitting
        self.autoFocusesCreateFolderNameField = autoFocusesCreateFolderNameField
        self.disablesAutomaticTasks = disablesAutomaticTasks
    }

    private var displayedHistoryMediaIDs: [String] {
        LibraryImportOutcomePolicy.displayedHistoryMediaIDs(from: disablesAutomaticTasks ? historyEntries : historyPage.rows.map(\.history))
    }

    private var historyRows: [LibraryHistoryPolicy.Row] {
        disablesAutomaticTasks ? LibraryHistoryPolicy.rows(from: historyEntries, metadata: mediaItems) : historyPage.rows
    }

    private var browseScope: LibraryBrowseScope {
        get { disablesAutomaticTasks ? previewBrowseScope : appState.libraryBrowseByList[selectedList] ?? .init() }
        nonmutating set {
            guard newValue != browseScope else { return }
            if disablesAutomaticTasks { previewBrowseScope = newValue }
            else { appState.libraryBrowseByList[selectedList] = newValue }
        }
    }

    private var selectedFolderID: String? {
        get { browseScope.folderID }
        nonmutating set { browseScope.folderID = newValue }
    }

    private var sortOption: LibrarySortOption {
        get { browseScope.sort }
        nonmutating set { browseScope.sort = newValue }
    }

    private var searchText: Binding<String> {
        Binding(get: { browseScope.text }, set: {
            browseScope.changeText(to: String($0.prefix(LibraryTextFilter.maximumQueryLength)), isHistory: selectedList == .history)
        })
    }

    private var requestedBrowseSelection: BrowseSelection {
        BrowseSelection(list: selectedList, folderID: selectedFolderID, sort: sortOption)
    }

    private var isWaitingForLibrarySelection: Bool {
        if let presentation = savedTitlesPresentation ?? historyPresentation { return presentation == .loading }
        return isLoadingSelection
    }

    private var savedTitlesPresentation: LibraryReadPresentation? {
        guard !disablesAutomaticTasks, selectedList.supportsFolders else { return nil }
        let selection = requestedBrowseSelection
        return .init(hasSnapshot: loadedBrowseSelection == selection, isLoading: isLoadingSelection,
                     failed: failedSavedSelection == selection)
    }

    private var historyQuery: LibraryTextFilter.Query {
        LibraryTextFilter.Query(selectedList == .history && !disablesAutomaticTasks ? browseScope.text : "",
                                acceptsEpisodeLabels: true)
    }

    private var hasCurrentHistorySnapshot: Bool {
        loadedBrowseSelection == requestedBrowseSelection && loadedHistoryQuery == historyQuery
    }

    private var historyPresentation: LibraryReadPresentation? {
        guard !disablesAutomaticTasks, selectedList == .history else { return nil }
        return .init(hasSnapshot: hasCurrentHistorySnapshot, isLoading: isLoadingSelection,
                     failed: failedHistoryQuery == historyQuery)
    }

    private var canLoadOlderHistory: Bool {
        historyPresentation == .current && !isLoadingSelection
    }

    private var canShowHistoryInsights: Bool {
        LibraryViewingStatsPreference.shouldLoad(enabled: showsHistoryStats, isHistory: selectedList == .history,
            isFiltering: !historyQuery.isEmpty, canRead: !disablesAutomaticTasks && !appState.isResettingAllData)
    }

    private var historyInsightsSection: LibraryHistoryInsights? {
        guard canShowHistoryInsights else { return nil }
        return LibraryHistoryInsights(phase: historyInsights.phase, onDetails: { isShowingViewingStats = true },
            onRetry: { historyInsightsRevision &+= 1 })
    }

    private var historyInsightsRequest: UInt64? {
        canShowHistoryInsights ? historyInsightsRevision : nil
    }

    private var searchRequest: SearchRequest? {
        guard !isWaitingForLibrarySelection else { return nil }
        guard selectedList != .history || disablesAutomaticTasks else { return nil }
        let query = LibraryTextFilter.Query(browseScope.text, acceptsEpisodeLabels: selectedList == .history)
        guard !query.isEmpty else { return nil }
        return SearchRequest(list: selectedList, folderID: selectedFolderID, sort: sortOption,
                             revision: browseDataRevision, query: query)
    }

    private var currentSearchResult: SearchResult? {
        guard let request = searchRequest, searchResult?.request == request else { return nil }
        return searchResult
    }

    private var displayedEntries: [UserLibraryEntry] {
        searchRequest == nil ? entries : currentSearchResult?.entries ?? []
    }

    private var posterActivityRequest: PosterActivityRequest? {
        guard !disablesAutomaticTasks, selectedList.supportsFolders, !isWaitingForLibrarySelection else { return nil }
        return .init(selection: requestedBrowseSelection, browseRevision: browseDataRevision,
                     watchRevision: posterWatchRevision, dataGeneration: appState.dataMutationGeneration)
    }

    private var displayedHistoryRows: [LibraryHistoryPolicy.Row] {
        searchRequest == nil ? historyRows : currentSearchResult?.history ?? []
    }

    private var displayedHistoryPresentation: LibraryHistoryPresentation {
        // The isolated preview accepts arbitrary seed rows. Real history
        // queries already built the projection alongside the page.
        disablesAutomaticTasks ? .init(rows: displayedHistoryRows) : historyPage.presentation
    }

    private var isEmptyStateVisible: Bool {
        LibraryLayoutPolicy.showsEmptyState(
            for: selectedList,
            entryCount: entries.count,
            historyCount: historyRows.count
        )
    }

    private var titleCount: Int {
        selectedList == .history ? displayedHistoryRows.count : displayedEntries.count
    }

    private var allFolderOptions: [LibraryFolder] {
        LibraryFolderSelectionPolicy.boundedUniqueFolders(
            folders.filter { $0.listType == selectedList }
        )
    }

    private var folderLabelsByID: [String: String] {
        LibraryFolderLabelPolicy.fullPathsByID(in: allFolderOptions)
    }

    private var userFolders: [LibraryFolder] {
        allFolderOptions.filter { !$0.isSystem }
    }

    private var orderedUserFolders: [LibraryFolder] {
        LibraryFolderSelectionPolicy.orderedUserFolders(
            userFolders,
            manualFolderOrderIDs: manualFolderOrderIDs
        )
    }

    private var rootFolder: LibraryFolder? {
        allFolderOptions.first { $0.isSystem && $0.folderKind == .systemRoot }
    }

    private var folderPlaces: [LibraryFolderBrowserPolicy.Place] {
        LibraryFolderBrowserPolicy.places(root: rootFolder, orderedFolders: orderedUserFolders, paths: folderLabelsByID)
    }

    private var currentFolderPlace: LibraryFolderBrowserPolicy.Place {
        let options = allFolderOptions
        guard let folder = options.first(where: { $0.id == selectedFolderID }) else { return LibraryFolderBrowserPolicy.all }
        let parent = options.first { $0.id == folder.parentId && !$0.isSystem }
        return LibraryFolderBrowserPolicy.place(for: folder,
            parentPath: parent.map { LibraryFolderLabelPolicy.fullPath(for: $0, in: options) })
    }

    private typealias MetadataHydrationCandidate = LibraryMetadataHydrationPolicy.Candidate

    private var selectedManualFolder: LibraryFolder? {
        LibraryFolderSelectionPolicy.selectedManualFolder(
            from: allFolderOptions,
            selectedFolderID: selectedFolderID
        )
    }

    private var headerActions: [LibraryHeaderActionSpec] {
        LibraryActionRowPolicy.actions(
            selectedList: selectedList,
            isRefreshing: isRefreshingTitleDuplicates
        )
    }

    private var feedbackMessage: LibraryFeedbackMessage? {
        LibraryFeedbackPresentationPolicy.message(
            statusMessage: statusMessage,
            actionError: actionError
        )
    }

    private var librarySurface: some View {
        VStack(spacing: 0) {
            header
                .frame(maxWidth: .infinity, alignment: .leading)
                // The grid below takes any height. Without this, large text
                // squeezed the header until its rows overlapped.
                .fixedSize(horizontal: false, vertical: true)

            if selectedList == .history, let token = historyResumeToken {
                SavedResumePendingControls { cancelHistoryResume(token: token) }
                    .padding(.horizontal, LibraryGridPolicy.horizontalPadding)
                    .padding(.vertical, VPSpace.tight)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }

            if LibraryLoadingSurfacePolicy.shouldShowLoadingSurface(isLoadingSelection: isWaitingForLibrarySelection) {
                VStack {
                    Spacer()
                    LoadingOverlay(
                        title: LibraryLoadingSurfacePolicy.title,
                        message: LibraryLoadingSurfacePolicy.message
                    )
                    Spacer()
                }
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if savedTitlesPresentation == .unavailable {
                ContentUnavailableView {
                    Label("Couldn’t Load \(selectedList.displayName)", systemImage: "exclamationmark.circle")
                } description: {
                    Text("Your saved titles and folders haven’t changed.")
                } actions: {
                    Button("Retry", action: scheduleReload)
                        .accessibilityIdentifier("library.savedTitles.retry")
                }
            } else if searchRequest != nil, currentSearchResult == nil {
                ProgressView("Finding matches…")
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            } else if historyPresentation == .unavailable {
                ContentUnavailableView {
                    Label("Couldn’t Load History", systemImage: "clock.badge.exclamationmark")
                } description: {
                    Text("Your saved history hasn’t changed.")
                } actions: {
                    Button("Retry History", action: scheduleReload)
                        .accessibilityIdentifier("library.history.retry")
                }
            } else if (searchRequest != nil || !historyQuery.isEmpty), titleCount == 0 {
                ContentUnavailableView {
                    Label("No Matches", systemImage: "magnifyingglass")
                } description: {
                    Text("Try another title or clear the search to see everything in this selection.")
                } actions: {
                    Button("Clear Search") { searchText.wrappedValue = "" }
                }
            } else if isEmptyStateVisible {
                ScrollView {
                    LibraryEmptyStateView(listType: emptyStateCTAListType, onCTAAction: handleCTAAction)
                        .frame(maxWidth: .infinity)
                        .padding(.horizontal, LibraryGridPolicy.horizontalPadding)
                        .padding(.bottom, VPSpace.section)
                }
                .scrollBounceBehavior(.basedOnSize)
                .frame(
                    maxWidth: .infinity,
                    maxHeight: .infinity,
                    alignment: LibraryLayoutPolicy.emptyStatePinsContentToTop ? .top : .center
                )
                .padding(.top, LibraryLayoutPolicy.emptyStateTopPadding)
            } else if selectedList == .history {
                LibraryHistoryWorkspace(presentation: displayedHistoryPresentation, resolving: resolvingHistory,
                    resumeSourceNotice: historySourceNotice, playbackEngineSettings: appState.settingsManager,
                    viewport: historyViewport, query: historyQuery, restorationAnchor: historyRestorationAnchor,
                    hasOlder: !disablesAutomaticTasks && historyPage.hasMore,
                    isLoadingOlder: isLoadingOlderHistory, olderLoadFailed: isOlderHistoryLoadFailed,
                    canLoadOlder: canLoadOlderHistory,
                    insights: historyInsightsSection,
                    onLoadOlder: loadOlderHistory,
                    onResume: { resumeHistory($0) }, onStartOver: { resumeHistory($0, startsOver: true) },
                    onDetails: openHistoryDetails, onRemove: { historyPendingRemoval = $0 },
                    onDismissResumeRecovery: { if historySourceNotice?.rowID == $0 { historySourceNotice = nil } },
                    onOpenSources: { appState.openMediaSources() })
            } else {
                posterWorkspace
            }
        }
        .frame(
            maxWidth: .infinity,
            maxHeight: .infinity,
            alignment: LibraryLayoutPolicy.rootPinsContentToTop ? .top : .center
        )
        .background {
            if useObsidianGlass {
                VPBackground(suppressesMaterial: true)
            } else {
                VPMenuBackground()
                    .ignoresSafeArea()
            }
        }
    }

    private var libraryPresentations: some View {
        VPDeferredSection { AnyView(self.librarySurface) }
        .navigationTitle(useObsidianGlass ? "" : navText.title(.library))
        #if !os(macOS)
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(isSettingsDestination ? .visible : .hidden, for: .navigationBar)
        #endif
        .opensTitle(librarySelection, appState.openTitle(
            appState.libraryDetailSelection, at: .library, action: appState.libraryDetailInitialAction))
        .sheet(isPresented: $isShowingFolderBrowser, onDismiss: finishFolderBrowse) {
            let manual = userFolders
            let manualByID = Dictionary(uniqueKeysWithValues: manual.map { ($0.id, $0) })
            let initialOrder = manual.map(\.id)
            LibraryFolderBrowser(listName: navText.list(selectedList),
                                 places: LibraryFolderBrowserPolicy.matching(folderPlaces, query: folderBrowserQuery),
                                 query: $folderBrowserQuery, onDismiss: { isShowingFolderBrowser = false }) { place in
                folderBrowserRow(place, folder: place.folderID.flatMap { manualByID[$0] }, initialOrder: initialOrder)
            }
            #if DEBUG && targetEnvironment(simulator)
            .task { await exerciseFolderPickerIfRequested() }
            #endif
        }
        .sheet(item: $folderEditorRequest) { request in
            LibraryFolderEditorSheet(
                request: request,
                locations: folderEditorLocations(for: request),
                initialFolderName: request.folder?.name ?? initialCreateFolderName,
                initialErrorMessage: initialCreateFolderErrorMessage,
                initialIsSubmitting: initialCreateFolderIsSubmitting,
                autoFocusesNameField: autoFocusesCreateFolderNameField
            ) { name, parentID in
                await saveFolder(named: name, parentID: parentID, request: request)
            }
        }
        .sheet(item: $folderOrderRequest) { request in
            LibraryFolderOrderSheet(listName: navText.list(request.list), rows: request.rows) { ids in
                await saveFolderOrder(ids, request: request)
            }
        }
        .sheet(item: $titleMoveRequest) { request in
            LibraryTitleMoveSheet(count: request.entries.count, listName: navText.list(request.scope.list),
                                  destinations: titleMoveDestinations(for: request.entries)) { destination in
                await moveSelectedTitles(request, to: destination)
            }
        }
        .sheet(isPresented: $isShowingCSVImportSheet) {
            LibraryCSVImportSheet { summary in
                if let preferred = preferredListType(after: summary) {
                    selectedList = preferred
                }
                selectedFolderID = nil
                statusMessage = importStatusMessage(from: summary)
                let importStatus = statusMessage ?? ""
                libraryImportLogger.debug("visible-list=\(selectedList.rawValue, privacy: .public) status=\(importStatus, privacy: .private)")
                scheduleReload()
            }
        }
        .sheet(isPresented: $isShowingTitleListImportSheet) {
            LibraryTitleListImportSheet { summary in
                selectedList = .watchlist
                selectedFolderID = nil
                statusMessage = "\(summary.added) matched titles added to Watchlist."
                scheduleReload()
            }
        }
        .sheet(isPresented: $isShowingCSVExportSheet) {
            LibraryCSVExportSheet()
        }
        .sheet(isPresented: $isShowingListBackupSheet) {
            LibraryListBackupSheet { _ in scheduleReload() }
        }
        .sheet(isPresented: $isShowingViewingStats) {
            LibraryViewingStatsSheet {
                try await appState.database.fetchLibraryViewingStats()
            }
        }
        #if os(visionOS)
        .keptDestination(isPresented: $isShowingMediaSources) {
            MediaSourcesView()
                .toolbar(.visible, for: .navigationBar)
        }
        .onChange(of: appState.wantsMediaSources, initial: true) { _, wanted in
            guard wanted else { return }
            appState.wantsMediaSources = false
            if !appState.isResettingAllData { isShowingMediaSources = true }
        }
        #endif
        .keptDestination(isPresented: $isShowingYAWFViewingHistory) {
            YAWFViewingHistoryView()
        }
        .keptDestination(isPresented: $isShowingYAWFWatchlist) {
            YAWFWatchlistView()
        }
        .keptDestination(isPresented: $isShowingYAWFLibrary) {
            YAWFServerLibraryView()
                .modifier(VPNavigationTitleModifier(replacesBackButton: true))
        }
        .keptDestination(isPresented: $isShowingYAWFRequests) {
            YAWFTitleRequestsView()
                .modifier(VPNavigationTitleModifier(replacesBackButton: true))
        }
        .vpConfirmationReplay($folderPendingDeletion, dialog: true)
        .confirmationDialog(
            "Delete Folder",
            isPresented: $folderPendingDeletion.presentation,
            titleVisibility: .visible
        ) {
            if let folder = folderPendingDeletion {
                Button(
                    "Delete \"\(LibraryFolderLabelPolicy.fullPath(for: folder, in: allFolderOptions))\"",
                    role: .destructive
                ) {
                    let target = folder
                    folderPendingDeletion = nil
                    delete(folder: target)
                }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            if let folder = folderPendingDeletion {
                Text(
                    "Titles in this folder move to \(LibraryFolderLabelPolicy.topLevelTitle). Any subfolders move to the top level. Nothing is removed from \(folder.listType.displayName)."
                )
            }
        }
    }

    @ViewBuilder
    private var posterWorkspace: some View {
        let preferences = VPAppearanceStore.shared.preferences
        let renderableEntries = displayedEntries.filter { mediaItems[$0.mediaId] != nil }
        let originalTitles = currentSearchResult?.originalTitles
        let scope = LibraryPosterViewport.Scope(list: selectedList, folderID: selectedFolderID,
                                                sort: sortOption, query: .init(browseScope.text))
        let workspace = LibraryPosterWorkspace(
            viewport: disablesAutomaticTasks ? previewPosterViewport : appState.libraryPosterViewport,
            scope: scope,
            ids: renderableEntries.map(\.id),
            minimumWidth: LibraryGridPolicy.cardMinWidth(posterSize: preferences.posterSize,
                                                       accessibilitySize: appearanceTextSize.isAccessibilitySize),
            spacing: LibraryGridPolicy.gridSpacing(density: preferences.density)
        ) {
            ForEach(renderableEntries) { entry in
                if let preview = preview(for: entry.mediaId) {
                    posterCard(for: entry, preview: preview, matchedOriginalTitle: originalTitles?[entry.id])
                        .id(entry.id)
                }
            }
        }
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.isEnabled,
           ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_FOLDER_POSITIONS"] == "1" {
            ScrollViewReader { proxy in
                workspace.onChange(of: qaPosterScrollTarget) { _, target in
                    if let target { proxy.scrollTo(target, anchor: .top) }
                }
            }
        } else {
            workspace
        }
        #else
        workspace
        #endif
    }

    private func posterCard(for entry: UserLibraryEntry, preview: MediaPreview, matchedOriginalTitle: String?) -> some View {
        LibraryPosterTile(title: preview, activity: posterActivity[entry.mediaId], isOrganizing: isOrganizingTitles,
                          posterSize: VPAppearanceStore.shared.preferences.posterSize, openGuide: { episode in
            guard !isOrganizingTitles else { return }
            let current = posterActivity[entry.mediaId]?.episode
            appState.openLibraryEpisodeGuide(current == episode ? episode : nil, for: preview)
        }) { progress, label in
            posterButton(for: entry, preview: preview, matchedOriginalTitle: matchedOriginalTitle,
                         progress: progress, label: label)
        }
        .buttonStyle(.plain)
    }

    private func posterButton(for entry: UserLibraryEntry, preview: MediaPreview, matchedOriginalTitle: String?,
                              progress: Double?, label: LibraryPosterWatchStatus?) -> some View {
        let schedule = appState.releaseCalendarViewModel.scheduledEpisode(for: preview)
        let selected = titleOrganization?.selectedIDs.contains(entry.id) == true && isOrganizingTitles
        return Button {
            if isOrganizingTitles {
                toggleOrganizedTitle(entry.id)
            } else {
                appState.libraryDetailSelection = preview
            }
        } label: {
            MediaCardView(item: preview, userRating: userRating(for: preview, storedMediaID: entry.mediaId),
                          progressPercent: progress, libraryWatchStatus: label, libraryScheduledEpisode: schedule,
                          matchedOriginalTitle: matchedOriginalTitle)
                .overlay(alignment: .topLeading) {
                    if isOrganizingTitles {
                        Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                            .font(.title3.weight(.semibold))
                            .foregroundStyle(.white)
                            .frame(width: 36, height: 36)
                            .background(selected ? VPColor.accent : Color.black.opacity(0.72), in: Circle())
                            .padding(8)
                            .accessibilityHidden(true)
                    }
                }
        }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .accessibilityHint(isOrganizingTitles ? (selected ? "Deselects this title" : "Selects this title") : "")
        // VoiceOver gets the same actions as the context menu, from the rotor.
        .accessibilityActions {
            if !isOrganizingTitles {
                if let schedule {
                    scheduledEpisodeAction(schedule, for: preview)
                }
                if selectedList.supportsFolders {
                    ForEach(allFolderOptions, id: \.id) { folder in
                        if folder.id != entry.folderId {
                            Button("Move to \(folderLabelsByID[folder.id] ?? folder.name)") { move(entry: entry, to: folder) }
                        }
                    }
                }
                Button("Remove from \(entry.listType.displayName)") { remove(entry: entry) }
            }
        }
        .contextMenu {
            if !isOrganizingTitles {
                if let schedule {
                    scheduledEpisodeAction(schedule, for: preview)
                    Divider()
                }
                if selectedList.supportsFolders {
                    ForEach(allFolderOptions, id: \.id) { folder in
                        if folder.id != entry.folderId {
                            Button(
                                "Move to \(folderLabelsByID[folder.id] ?? folder.name)"
                            ) {
                                move(entry: entry, to: folder)
                            }
                        }
                    }
                    Divider()
                }
                Button(role: .destructive) { remove(entry: entry) } label: {
                    Label("Remove from \(entry.listType.displayName)", systemImage: "trash")
                }
            }
        }
    }

    private var libraryWithInsights: some View {
        libraryPresentations
            .task(id: historyInsightsRequest) { await readHistoryInsights() }
            .onChange(of: canShowHistoryInsights) { _, enabled in
                if !enabled { historyInsights.invalidate() }
            }
    }

    var body: some View {
        #if DEBUG
        let _ = QARuntimeOptions.printsRedrawCauses ? Self._printChanges() : ()
        #endif
        VPDeferredSection { AnyView(self.libraryWithInsights) }
        .task(id: searchRequest) { await refreshSearchResult() }
        .task(id: posterActivityRequest) { await refreshPosterActivity() }
        .task {
            guard !disablesAutomaticTasks else { return }
            if !didRestoreLibrarySelection {
                didRestoreLibrarySelection = true
                let initial = appState.libraryActiveList ?? QARuntimeOptions.libraryList ?? selectedList
                appState.libraryActiveList = initial
                if selectedList != initial {
                    selectedList = initial
                    return // The selection change schedules the load.
                }
            }
            scheduleReload()
        }
        .onDisappear {
            if selectedList == .history {
                rememberVisibleHistoryRow()
                historyRestorationAnchor = browseScope.historyAnchor
            }
            historyInsights.invalidate()
            cancelHistoryResume()
            historySourceNotice = nil
            cancelOlderHistoryRead()
            loadTask?.cancel()
            loadTask = nil
            metadataHydrationTask?.cancel()
            metadataHydrationTask = nil
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            historyInsights.invalidate()
            isShowingViewingStats = false
            isShowingMediaSources = false
            isShowingYAWFViewingHistory = false
            isShowingYAWFWatchlist = false
            isShowingYAWFRequests = false
            isShowingYAWFLibrary = false
            selectionLoadToken &+= 1
            loadTask?.cancel()
            loadTask = nil
            metadataHydrationTask?.cancel()
            metadataHydrationTask = nil
            entries = []
            posterActivity = [:]
            posterWatchRevision &+= 1
            historyEntries = []
            historyPage = LibraryHistoryPage()
            loadedHistoryQuery = nil
            failedHistoryQuery = nil
            historyViewport.reset()
            historyRestorationAnchor = nil
            cancelOlderHistoryRead()
            cancelHistoryResume()
            historyPendingRemoval = nil
            historyPendingSourceChoice = nil
            historySourceNotice = nil
            folders = []
            mediaItems = [:]
            searchResult = nil
            loadedBrowseSelection = nil
            failedSavedSelection = nil
            browseScope = .init()
            draggedFolderID = nil
            manualFolderOrderIDs = []
            statusMessage = nil
            actionError = nil
            folderPendingDeletion = nil
            folderEditorRequest = nil
            folderOrderRequest = nil
            titleOrganization = nil
            titleMoveRequest = nil
            movedTitlesResult = nil
            isShowingCSVImportSheet = false
            isShowingTitleListImportSheet = false
            isShowingListBackupSheet = false
            isShowingCSVExportSheet = false
            isRefreshingTitleDuplicates = false
        }
        .onChange(of: selectedList) { previous, next in
            if previous == .history {
                rememberVisibleHistoryRow()
                historyViewport.reset()
                historyRestorationAnchor = nil
            }
            cancelHistoryResume()
            historyPendingRemoval = nil
            historyPendingSourceChoice = nil
            historySourceNotice = nil

            if LibrarySelectionTransitionPolicy.shouldResetTransientFolderState(previous: previous, next: next) {
                draggedFolderID = nil
                manualFolderOrderIDs = []
                folderOrderRequest = nil
                mediaItems = [:]
                loadedBrowseSelection = nil
            }

            guard !disablesAutomaticTasks else { return }
            appState.libraryActiveList = next
            scheduleReload()
        }
        .onChange(of: titleOrganizationScope) { _, next in
            if titleOrganization?.scope != next {
                titleOrganization = nil
                titleMoveRequest = nil
            }
            if let result = movedTitlesResult, result.message == statusMessage { statusMessage = nil }
            movedTitlesResult = nil
        }
        .onChange(of: selectedFolderID) { _, _ in
            guard !disablesAutomaticTasks else { return }
            guard selectedList.supportsFolders, loadedBrowseSelection != requestedBrowseSelection else { return }
            scheduleReload()
        }
        .onChange(of: sortOption) { _, _ in
            guard !disablesAutomaticTasks else { return }
            scheduleReload()
        }
        .onChange(of: selectedList == .history ? historyQuery : nil) { previous, current in
            guard let delay = LibrarySelectionTransitionPolicy.historyEditDelay(from: previous, to: current) else { return }
            cancelHistoryResume()
            guard !disablesAutomaticTasks else { return }
            historyViewport.reset()
            historyRestorationAnchor = nil
            scheduleReload(announcingRefresh: false, after: delay)
        }
        .onReceive(NotificationCenter.default.publisher(for: .libraryDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            scheduleReload()
        }
        .onBrowserWatchHistoryChange {
            historyResumeFence?.recordHistoryChange()
            reloadAfterWatchHistoryChange()
        }
        .task(id: appState.isResettingAllData) {
            guard !disablesAutomaticTasks else { return }
            appState.refreshBrowserTasteRatings()
        }
        #if DEBUG && targetEnvironment(simulator)
        .task { await exerciseTitleOrganizerIfRequested() }
        .task { await exerciseSavedTitlesReadsIfRequested() }
        .task { await exerciseHistoryRefreshIfRequested() }
        #endif
        .onReceive(NotificationCenter.default.publisher(for: .tasteProfileDidChange)) { _ in
            guard !disablesAutomaticTasks else { return }
            if canShowHistoryInsights { historyInsightsRevision &+= 1 }
            appState.refreshBrowserTasteRatings(invalidatePending: true)
        }
        .vpConfirmationReplay($historyPendingRemoval)
        .alert("Remove history entry?", isPresented: $historyPendingRemoval.presentation, presenting: historyPendingRemoval) { row in
            Button("Remove Entry", role: .destructive) { confirmHistoryRemoval(row) }
            Button("Cancel", role: .cancel) {}
        } message: { row in
            Text("\(row.preview.title) · \(row.detail). This removes only this activity and its saved position.")
        }
        .alert("Choose another source", isPresented: historySourceChoicePresentation, presenting: historyPendingSourceChoice) { row in
            Button("Open Details") { openHistoryDetails(row) }
            Button("Cancel", role: .cancel) { historyPendingSourceChoice = nil }
        } message: { _ in
            Text("The saved source isn’t available. Your position is still saved.")
        }
        #if DEBUG && targetEnvironment(simulator)
        .task(id: historyRows.count) { await exerciseHistoryActionIfRequested() }
        .task(id: selectedList) { exerciseYAWFHistoryIfRequested() }
        .task(id: isLoadingSelection) { exerciseFolderEditorIfRequested() }
        .task { await exerciseLibrarySearchIfRequested() }
        .task { await exerciseLibraryFolderPositionsIfRequested() }
        .task { await openFolderPickerForQA() }
        #endif
    }

    private var libraryHeading: some View {
        // The picker below already names the active list.
        VPPageHeading(title: navText == .english ? "My Library" : navText.title(.library),
                      subtitle: librarySelectionSubtitle)
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 14) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    libraryHeading.fixedSize(horizontal: true, vertical: false)
                    Spacer(minLength: 0)
                    actionRow.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    libraryHeading
                    actionRow
                }
            }

            LibraryNavigationPicker(selectedList: $selectedList)
            .frame(maxWidth: appearanceTextSize.isAccessibilitySize ? .infinity : LibraryLayoutPolicy.topTabMaxWidth,
                   alignment: .leading)

            if selectedList == .history {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        librarySearchField.frame(minWidth: 250)
                        viewingStatsButton.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: VPSpace.snug) {
                        librarySearchField
                        viewingStatsButton
                    }
                }
            } else if appearanceTextSize.isAccessibilitySize {
                stackedSavedTitleControls
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        folderControls.frame(minWidth: 220, maxWidth: 320)
                        librarySearchField.frame(minWidth: 190)
                        titleOrganizerActions.fixedSize(horizontal: true, vertical: false)
                    }
                    stackedSavedTitleControls
                }
            }

            if isOrganizingTitles, let organization = titleOrganization {
                let shown = organizerEntries(for: organization)
                let selected = organization.selection(in: shown)
                LibraryTitleSelectionBar(selectedCount: selected.count, shownCount: shown.count,
                    canSelect: canUseTitleOrganizationSnapshot,
                    canClear: !organization.selectedIDs.isEmpty,
                    canMove: canUseTitleOrganizationSnapshot && hasTitleMoveDestination(for: selected),
                    selectAll: selectAllOrganizerTitles, clear: clearOrganizedTitles,
                    move: openTitleMoveSheet, done: { titleOrganization = nil })
            }

            if let feedbackMessage {
                switch feedbackMessage {
                case .status(let statusMessage):
                    VStack(alignment: .leading, spacing: VPSpace.snug) {
                        Text(statusMessage).font(.caption).foregroundStyle(.secondary)
                        if let result = movedTitlesResult, result.message == statusMessage,
                           allFolderOptions.contains(where: { $0.id == result.id }) {
                            Button("Open Folder", action: openMovedTitlesFolder)
                                .buttonStyle(VPButtonStyle(kind: .secondary))
                        }
                    }
                case .error(let error):
                    AppErrorInlineView(error: error)
                }
            }

            if savedTitlesPresentation == .retained || historyPresentation == .retained {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) { libraryReadRecovery }
                    VStack(alignment: .leading, spacing: VPSpace.snug) { libraryReadRecovery }
                }
            }

            if selectedList == .history, !isShowingYAWFViewingHistory,
               let feedback = appState.yawfHistoryProgressFeedback {
                YAWFHistoryProgressNotice(feedback: feedback) { appState.yawfHistoryProgressFeedback = nil }
            }
        }
        .padding(.horizontal, LibraryGridPolicy.horizontalPadding)
        .padding(.top, VPSpace.roomy)
        .padding(.bottom, VPSpace.normal)
    }

    private var stackedSavedTitleControls: some View {
        VStack(alignment: .leading, spacing: VPSpace.snug) {
            folderControls
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.normal) {
                    librarySearchField.frame(minWidth: 240)
                    titleOrganizerActions.fixedSize(horizontal: true, vertical: false)
                }
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    librarySearchField
                    titleOrganizerActions
                }
            }
        }
    }

    private var librarySelectionSubtitle: String {
        if isWaitingForLibrarySelection { return historyQuery.isEmpty ? "Loading…" : "Finding matches…" }
        if savedTitlesPresentation == .unavailable { return "\(selectedList.displayName) unavailable" }
        if historyPresentation == .unavailable { return "History unavailable" }
        if searchRequest != nil {
            return currentSearchResult == nil ? "Finding matches…" : (titleCount == 1 ? "1 match" : "\(titleCount) matches")
        }
        if selectedList == .history {
            let noun = historyQuery.isEmpty ? (titleCount == 1 ? "entry" : "entries") : (titleCount == 1 ? "match" : "matches")
            return "\(titleCount) \(noun)" + (!disablesAutomaticTasks && historyPage.hasMore ? " shown" : "")
        }
        return titleCount == 1 ? "1 title" : "\(titleCount) titles"
    }

    @ViewBuilder private var libraryReadRecovery: some View {
        Label("Couldn’t refresh. Showing the last loaded results.", systemImage: "exclamationmark.circle")
            .font(.subheadline)
            .foregroundStyle(.secondary)
        Button(isLoadingSelection ? "Retrying…" : "Retry", action: scheduleReload)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(isLoadingSelection)
            .accessibilityIdentifier(selectedList == .history ? "library.history.retry" : "library.savedTitles.retry")
    }

    private var librarySearchField: some View {
        HStack(spacing: VPSpace.snug) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            TextField("Search \(selectedList.displayName)", text: searchText, prompt: .fieldPrompt("Search \(selectedList.displayName)"))
                .textFieldStyle(.plain)
                .autocorrectionDisabled()
                .accessibilityIdentifier("library.search")
                // Once filled, a field without a name reads only what was typed.
                .accessibilityLabel("Search \(selectedList.displayName)")
            if !browseScope.text.isEmpty {
                Button { searchText.wrappedValue = "" } label: {
                    Image(systemName: "xmark")
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                        .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Clear Library Search")
                .accessibilityIdentifier("library.search.clear")
            }
        }
        .padding(.leading, VPSpace.normal)
        .padding(.trailing, VPSpace.snug)
        .frame(minHeight: VPSpace.minTapTarget)
        .background(.regularMaterial, in: VPPillShape())
        .frame(maxWidth: 550, alignment: .leading)
    }

    private var viewingStatsButton: some View {
        Button {
            isShowingViewingStats = true
        } label: {
            actionCapsuleLabel(title: "Viewing Stats", systemImage: "chart.bar", minHeight: VPSpace.minTapTarget)
        }
        .buttonStyle(.plain)
        .accessibilityIdentifier("library.history.viewingStats")
    }

    private var actionRow: some View {
        FlowLayout(spacing: VPSpace.snug, wrapsWideItems: true) {
            #if os(visionOS)
            Button {
                if !appState.isResettingAllData { isShowingMediaSources = true }
            } label: {
                actionCapsuleLabel(title: "Sources", systemImage: "server.rack")
            }
            .buttonStyle(.plain)
            .hoverEffect(.highlight)
            .accessibilityHint("Open files, folders and saved servers")
            #endif
            // Sort stays a first-class capsule; the infrequent maintenance
            // actions (Export/Import/Refresh) collapse into a trailing overflow.
            if selectedList != .history { sortMenu }
            overflowMenu
        }
        .padding(.vertical, 2)
    }

    private var overflowMenu: some View {
        Menu {
            if selectedList == .history {
                Button("YAWF Viewing History", systemImage: "clock.arrow.circlepath", action: openYAWFViewingHistory)
            } else if selectedList == .watchlist {
                Button("YAWF Watchlist", systemImage: "bookmark.circle") {
                    if !appState.isResettingAllData { isShowingYAWFWatchlist = true }
                }
                Button("YAWF Library", systemImage: "folder.circle") {
                    if !appState.isResettingAllData { isShowingYAWFLibrary = true }
                }
                Button("Household Requests", systemImage: "tray.full") {
                    if !appState.isResettingAllData { isShowingYAWFRequests = true }
                }
            }
            ForEach(headerActions.filter { $0.kind != .sort }) { action in
                overflowMenuItem(for: action)
            }
            if selectedList != .history {
                Section("Folders") { folderMenuItems }
            }
        } label: {
            actionCapsuleLabel(
                title: "More",
                systemImage: "ellipsis"
            )
            .labelStyle(.iconOnly)
        }
        .buttonStyle(.plain)
        .accessibilityLabel("More Library Actions")
    }

    private func openYAWFViewingHistory() {
        guard selectedList == .history, !appState.isResettingAllData else { return }
        isShowingYAWFViewingHistory = true
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseYAWFHistoryIfRequested() {
        guard selectedList == .history, !didOpenYAWFHistoryForQA, FunctionalSimulatorQA.isEnabled,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_YAWF_HISTORY"] == "1" else { return }
        didOpenYAWFHistoryForQA = true
        openYAWFViewingHistory()
    }
    #endif

    @ViewBuilder
    private func overflowMenuItem(for action: LibraryHeaderActionSpec) -> some View {
        switch action.kind {
        case .sort:
            EmptyView()
        case .export:
            Button {
                isShowingCSVExportSheet = true
            } label: {
                Label("Export CSV", systemImage: action.systemImage)
            }
            Button {
                isShowingListBackupSheet = true
            } label: {
                Label("List Backup", systemImage: "archivebox")
            }
        case .import:
            Button {
                isShowingCSVImportSheet = true
            } label: {
                Label("Import CSV", systemImage: action.systemImage)
            }
            Button {
                isShowingTitleListImportSheet = true
            } label: {
                Label("Match a Title List", systemImage: "text.magnifyingglass")
            }
        case .refresh:
            Button {
                refreshTitleDuplicates()
            } label: {
                Label(action.title, systemImage: action.systemImage)
            }
            .disabled(!action.isEnabled)
        }
    }

    private var titleOrganizationScope: LibraryTitleOrganization.Scope {
        .init(list: selectedList, folderID: selectedFolderID, query: .init(browseScope.text))
    }

    private var isOrganizingTitles: Bool { titleOrganization?.scope == titleOrganizationScope }

    private var canUseTitleOrganizationSnapshot: Bool {
        LibraryTitleOrganization.canUseSnapshot(savedTitlesPresentation, isLoading: isLoadingSelection,
                                                resultsPending: searchRequest != nil && currentSearchResult == nil)
    }

    private func organizerEntries(for organization: LibraryTitleOrganization) -> [UserLibraryEntry] {
        organization.shownEntries(in: displayedEntries) { mediaItems[$0] != nil }
    }

    private var selectedOrganizerEntries: [UserLibraryEntry] {
        guard isOrganizingTitles, let organization = titleOrganization else { return [] }
        return organization.selection(in: organizerEntries(for: organization))
    }

    private var canOrganizeTitles: Bool {
        selectedList.supportsFolders && canUseTitleOrganizationSnapshot && !userFolders.isEmpty
            && displayedEntries.contains { mediaItems[$0.mediaId] != nil }
    }

    @ViewBuilder private var titleOrganizerActions: some View {
        if !isOrganizingTitles, canOrganizeTitles {
            Button(action: startOrganizingTitles) {
                actionCapsuleLabel(title: "Select Titles", systemImage: "checkmark.circle")
            }
            .buttonStyle(.plain)
            .accessibilityIdentifier("library.organizer.start")
        }
    }

    private func startOrganizingTitles() {
        guard canOrganizeTitles else { return }
        titleOrganization = .init(scope: titleOrganizationScope)
        movedTitlesResult = nil
        actionError = nil
        statusMessage = nil
    }

    private func toggleOrganizedTitle(_ id: String) {
        guard var organization = titleOrganization, isOrganizingTitles,
              canUseTitleOrganizationSnapshot else { return }
        if organization.toggle(id, in: organizerEntries(for: organization)) {
            titleOrganization = organization
        }
    }

    private func selectAllOrganizerTitles() {
        guard var organization = titleOrganization, isOrganizingTitles, canUseTitleOrganizationSnapshot,
              organization.selectAllShown(organizerEntries(for: organization)) else { return }
        titleOrganization = organization
    }

    private func clearOrganizedTitles() {
        guard isOrganizingTitles else { return }
        titleOrganization?.clear()
    }

    private func titleMoveDestinations(for entries: [UserLibraryEntry]) -> [LibraryTitleMoveSheet.Destination] {
        guard !entries.isEmpty else { return [] }
        let sources = Set(entries.map(\.folderId))
        let labels = folderLabelsByID
        let rootID = LibraryFolder.systemFolderID(for: selectedList)
        return allFolderOptions.compactMap { folder in
            guard !folder.isSystem || folder.id == rootID,
                  sources.count != 1 || !sources.contains(folder.id) else { return nil }
            return .init(id: folder.id, name: labels[folder.id] ?? folder.name,
                         isNested: !folder.isSystem && folder.parentId != rootID)
        }
    }

    private func hasTitleMoveDestination(for entries: [UserLibraryEntry]) -> Bool {
        guard let first = entries.first else { return false }
        let rootID = LibraryFolder.systemFolderID(for: selectedList)
        let mixedSources = entries.contains { $0.folderId != first.folderId }
        return allFolderOptions.contains { folder in
            (!folder.isSystem || folder.id == rootID) && (mixedSources || folder.id != first.folderId)
        }
    }

    private func openTitleMoveSheet() {
        let selected = selectedOrganizerEntries
        guard isOrganizingTitles, canUseTitleOrganizationSnapshot,
              !titleMoveDestinations(for: selected).isEmpty else { return }
        titleMoveRequest = .init(scope: titleOrganizationScope, entries: selected)
    }

    private func moveSelectedTitles(_ request: LibraryTitleMoveRequest,
                                    to destination: LibraryTitleMoveSheet.Destination) async -> String? {
        guard titleMoveRequest?.id == request.id, request.scope == titleOrganizationScope,
              canUseTitleOrganizationSnapshot,
              Set(request.entries.map(\.id)) == Set(selectedOrganizerEntries.map(\.id)) else {
            return LibraryTitleMoveError.selectionChanged.localizedDescription
        }
        let database = appState.database
        let generation = appState.dataMutationGeneration
        do {
            let moved = try await appState.dataMutationGate.withPermit(generation: generation) {
                try Task.checkCancellation()
                return try await database.moveSelectedLibraryEntries(request.entries, toFolderID: destination.id)
            }
            guard appState.dataMutationGeneration == generation else { return nil }
            if request.scope == titleOrganizationScope {
                titleOrganization = nil
                actionError = nil
                let message = moved == 1 ? "Moved 1 title to \(destination.name)." : "Moved \(moved) titles to \(destination.name)."
                statusMessage = message
                movedTitlesResult = (destination.id, message)
            }
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            return nil
        } catch let error as LibraryTitleMoveError {
            return error.localizedDescription
        } catch {
            return "Couldn’t move the selected titles. Try again."
        }
    }

    private func openMovedTitlesFolder() {
        guard let result = movedTitlesResult, allFolderOptions.contains(where: { $0.id == result.id }) else { return }
        selectedFolderID = result.id
        searchText.wrappedValue = ""
        statusMessage = nil
        movedTitlesResult = nil
    }

    private var folderControls: some View {
        let place = currentFolderPlace
        return HStack(spacing: VPSpace.snug) {
            Button(action: openFolderBrowse) {
                HStack(spacing: VPSpace.normal) {
                    Image(systemName: place.systemImage)
                        .foregroundStyle(VPColor.accent)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(place.parentPath ?? "Folders")
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(appearanceTextSize.isAccessibilitySize ? nil : 1)
                        Text(place.title)
                            .font(.subheadline.weight(.semibold))
                            .lineLimit(appearanceTextSize.isAccessibilitySize ? nil : 1)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    Image(systemName: "chevron.up.chevron.down")
                        .font(.footnote.weight(.semibold))
                        .foregroundStyle(.secondary)
                        .accessibilityHidden(true)
                }
                .padding(.horizontal, VPSpace.normal)
                .padding(.vertical, VPSpace.tight)
                .frame(minHeight: VPSpace.minTapTarget)
                .background(.regularMaterial, in: .rect(cornerRadius: VPRadius.control))
                .contentShape(.rect(cornerRadius: VPRadius.control))
            }
            .buttonStyle(.plain)
            .vpInteractive()
            .accessibilityLabel("Browse Folders")
            .accessibilityValue(place.path)
            .accessibilityIdentifier("library.folderBrowser.open")
            .help(place.path)

            // Folder management lives in the header's one More menu (E2).
        }
    }

    @ViewBuilder private var folderMenuItems: some View {
        Button {
            folderEditorRequest = LibraryFolderEditorRequest(listType: selectedList)
        } label: {
            Label("New Folder", systemImage: "folder.badge.plus")
        }
        if let selectedManualFolder { folderActions(for: selectedManualFolder) }
        if userFolders.count > 1 {
            Button(action: openFolderOrderEditor) {
                Label("Reorder Folders…", systemImage: "arrow.up.arrow.down")
            }
            .disabled(isWaitingForLibrarySelection)
        }
    }

    private func openFolderBrowse() {
        folderBrowserQuery = ""
        isShowingFolderBrowser = true
    }

    private func chooseFolder(_ place: LibraryFolderBrowserPolicy.Place) {
        selectedFolderID = place.folderID
        isShowingFolderBrowser = false
    }

    @ViewBuilder private func folderBrowserRow(_ place: LibraryFolderBrowserPolicy.Place, folder: LibraryFolder?,
                                               initialOrder: [String]) -> some View {
        if let folder {
            folderChoice(place)
                .contextMenu {
                    folderActions(for: folder, closesBrowser: true)
                }
                .modifier(FolderBrowserDrag(
                    isEnabled: folderBrowserQuery.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                    folderID: folder.id, orderedFolderIDs: $manualFolderOrderIDs,
                    draggedFolderID: $draggedFolderID, initialOrder: initialOrder,
                    onCommit: commitFolderReorder
                ))
        } else {
            folderChoice(place)
        }
    }

    private func folderChoice(_ place: LibraryFolderBrowserPolicy.Place) -> some View {
        let selected = selectedFolderID == place.folderID
        return Button { chooseFolder(place) } label: {
            HStack(alignment: .center, spacing: VPSpace.normal) {
                Image(systemName: place.systemImage)
                    .foregroundStyle(VPColor.accent)
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text(place.title)
                        .font(.body.weight(selected ? .semibold : .medium))
                    if let path = place.parentPath {
                        Text(path)
                            .font(.subheadline)
                            .foregroundStyle(.secondary)
                    }
                }
                .fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading)
                if selected {
                    Image(systemName: "checkmark.circle.fill")
                        .foregroundStyle(VPColor.accent)
                        .accessibilityHidden(true)
                }
            }
            .padding(.horizontal, VPSpace.normal)
            .padding(.vertical, VPSpace.snug)
            .frame(minHeight: VPSpace.minTapTarget)
            .glassSurface(selected ? .raised : .rest)
            .contentShape(.rect(cornerRadius: VPRadius.control))
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .accessibilityLabel(place.path)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func finishFolderBrowse() {
        if draggedFolderID != nil {
            draggedFolderID = nil
            manualFolderOrderIDs = userFolders.map(\.id)
        }
        // A context action replaces the picker only after it has dismissed.
        let pending = deferredFolderAction
        deferredFolderAction = nil
        if let pending { performFolderAction(pending, closesBrowser: false) }
    }

    private func performFolderAction(_ action: LibraryFolderAction, closesBrowser: Bool) {
        if closesBrowser {
            deferredFolderAction = action
            isShowingFolderBrowser = false
            return
        }
        switch action {
        case .edit(let folder): openFolderEditor(for: folder)
        case .createChild(let folder): openSubfolderEditor(in: folder)
        case .delete(let folder): folderPendingDeletion = folder
        }
    }

    @ViewBuilder
    private func folderActions(for folder: LibraryFolder, closesBrowser: Bool = false) -> some View {
        Button {
            performFolderAction(.edit(folder), closesBrowser: closesBrowser)
        } label: {
            Label("Rename or Move…", systemImage: "pencil")
        }
        Button {
            performFolderAction(.createChild(folder), closesBrowser: closesBrowser)
        } label: {
            Label("New Subfolder", systemImage: "folder.badge.plus")
        }
        Button(role: .destructive) {
            performFolderAction(.delete(folder), closesBrowser: closesBrowser)
        } label: {
            Label("Delete Folder", systemImage: "trash")
        }
    }

    private var sortMenu: some View {
        Menu {
            Picker("Sort By", selection: Binding(get: { sortOption }, set: { sortOption = $0 })) {
                ForEach(LibrarySortOption.allCases, id: \.self) { option in
                    Label(option.displayName, systemImage: option.symbolName)
                        .tag(option)
                }
            }
        } label: {
            actionCapsuleLabel(
                title: "Sort",
                systemImage: "arrow.up.arrow.down"
            )
        }
        .buttonStyle(.plain)
        .accessibilityLabel("Sort")
    }

    private func actionCapsuleLabel(
        title: String,
        systemImage: String,
        isDestructive: Bool = false,
        minHeight: CGFloat = 44
    ) -> some View {
        Label(title, systemImage: systemImage)
            .font(.subheadline.weight(.semibold))
            .labelStyle(.titleAndIcon)
            .foregroundStyle(isDestructive ? AnyShapeStyle(VPColor.status(.red, light: VPColor.danger)) : AnyShapeStyle(.primary))
            .padding(.horizontal, 13)
            .padding(.vertical, 8)
            .frame(minHeight: minHeight)
            .contentShape(VPPillShape())
            .background(.thinMaterial, in: VPPillShape())
            .overlay {
                VPPillShape()
                    .strokeBorder(Color.white.opacity(0.18), lineWidth: 1)
                    .allowsHitTesting(false)
            }
            .shadow(color: .black.opacity(0.06), radius: 10, y: 2)
            .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
            .contentShape(Rectangle())
    }

    private func openFolderEditor(for folder: LibraryFolder) {
        folderEditorRequest = LibraryFolderEditorRequest(listType: folder.listType, folder: folder,
                                                         parentID: folder.parentId)
    }

    private func openSubfolderEditor(in folder: LibraryFolder) {
        folderEditorRequest = LibraryFolderEditorRequest(listType: folder.listType, parentID: folder.id)
    }

    private func folderEditorLocations(for request: LibraryFolderEditorRequest) -> [LibraryFolderEditorSheet.Location] {
        let byID = Dictionary(uniqueKeysWithValues: allFolderOptions.map { ($0.id, $0) })
        let titles = folderLabelsByID
        let rootID = LibraryFolder.systemFolderID(for: request.listType)
        var result = [LibraryFolderEditorSheet.Location(id: rootID, title: "Top Level")]
        result += orderedUserFolders.filter {
            LibraryFolderEditPolicy.canUseParent($0.id, of: request.folder?.id, listType: request.listType, foldersByID: byID)
        }.map { .init(id: $0.id, title: titles[$0.id] ?? $0.name) }
        return result
    }

    private var emptyStateCTAListType: LibraryEmptyStateCTAPolicy.ListType {
        if selectedList.supportsFolders, selectedFolderID != nil { return .folder }
        switch selectedList {
        case .watchlist: return .watchlist
        case .favorites: return .favorites
        case .history: return .history
        }
    }

    private func handleCTAAction(_ action: LibraryEmptyStateCTAPolicy.CTAAction) {
        switch action {
        case .showAllTitles:
            chooseFolder(LibraryFolderBrowserPolicy.all)
        case .switchToDiscover:
            appState.selectedTab = .discover
        case .openSettings:
            appState.selectedTab = .settings
        case .none:
            break
        }
    }

    private func preferredListType(after summary: LibraryCSVImportSummary) -> UserLibraryEntry.ListType? {
        LibraryImportOutcomePolicy.preferredListType(after: summary)
    }

    private func importStatusMessage(from summary: LibraryCSVImportSummary) -> String {
        LibraryImportOutcomePolicy.importStatusMessage(from: summary)
    }

    private func scheduleReload() {
        scheduleReload(announcingRefresh: false)
    }

    private func scheduleReload(announcingRefresh: Bool, after delay: Duration = .zero) {
        loadTask?.cancel()
        metadataHydrationTask?.cancel()
        cancelOlderHistoryRead()

        selectionLoadToken += 1
        let loadToken = selectionLoadToken
        isLoadingSelection = true
        isRefreshingTitleDuplicates = announcingRefresh

        loadTask = Task {
            if delay > .zero {
                do { try await Task.sleep(for: delay) } catch { return }
            }
            guard !Task.isCancelled, selectionLoadToken == loadToken else { return }
            await loadSelection(loadToken: loadToken)
            guard selectionLoadToken == loadToken else { return }
            isRefreshingTitleDuplicates = false
            if announcingRefresh, !Task.isCancelled, savedTitlesPresentation == .current {
                statusMessage = LibraryTitleRefreshPolicy.completionMessage(for: selectedList, removedCount: 0)
            }
        }
    }

    private func reloadAfterWatchHistoryChange() {
        guard !disablesAutomaticTasks else { return }
        if selectedList == .history {
            if canShowHistoryInsights { historyInsightsRevision &+= 1 }
            scheduleReload()
        } else {
            // Progress-only changes must not replace the grid and its
            // scroll position with the library loading screen.
            posterWatchRevision &+= 1
        }
    }

    private func readHistoryInsights() async {
        guard canShowHistoryInsights else { return }
        await historyInsights.read { try await appState.database.fetchLibraryViewingStats() }
    }

    private func refreshPosterActivity() async {
        guard let request = posterActivityRequest else { return }
        do {
            // Merge bursts of history commits and alias hydration into one
            // read. The grid is already visible and does not wait on this.
            try await Task.sleep(for: .milliseconds(100))
            guard posterActivityRequest == request else { return }
            let activity = try await appState.database.fetchLibraryPosterActivity(
                savedIDs: entries.map(\.mediaId), metadata: mediaItems)
            guard !Task.isCancelled, posterActivityRequest == request else { return }
            posterActivity = activity
        } catch {
            // A failed read is not evidence that a title became unwatched.
        }
    }

    private func refreshSearchResult() async {
        guard !Task.isCancelled else { return }
        guard let request = searchRequest else {
            searchResult = nil
            return
        }
        let entries = entries, history = historyEntries, metadata = mediaItems
        let work = Task.detached(priority: .userInitiated) {
            if request.list == .history {
                let rows = LibraryHistoryPolicy.rows(from: history, metadata: metadata)
                return SearchResult(request: request, history: LibraryTextFilter.history(rows, query: request.query))
            }
            let matches = LibraryTextFilter.savedMatches(entries, metadata: metadata, query: request.query)
            return SearchResult(request: request, entries: matches.entries, originalTitles: matches.originalTitles)
        }
        let result = await withTaskCancellationHandler { await work.value } onCancel: { work.cancel() }
        guard !Task.isCancelled, searchRequest == request else { return }
        searchResult = result
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.isEnabled, ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_SEARCH_RETURN"] == "1" {
            let match = result.entries.map(\.id) == ["qa-library-search-match"]
            PlaybackTrace.log.log("PBTRACE QA library search result count=\(result.entries.count, privacy: .public) fixtureMatch=\(match, privacy: .public) load=\(selectionLoadToken, privacy: .public)")
        }
        #endif
    }

    private func loadSelection(loadToken resolvedLoadToken: Int) async {

        RuntimeMemoryDiagnostics.capture(
            event: .libraryLoadStarted,
            enabled: appState.runtimeDiagnosticsEnabled,
            context: selectedList.displayName
        )
        defer {
            if selectionLoadToken == resolvedLoadToken {
                isLoadingSelection = false
            }

            RuntimeMemoryDiagnostics.capture(
                event: .libraryLoadFinished,
                enabled: appState.runtimeDiagnosticsEnabled,
                context: "\(selectedList.displayName):entries=\(entries.count),history=\(displayedHistoryMediaIDs.count)"
            )
        }

        if selectedList == .history {
            await loadHistoryEntries(loadToken: resolvedLoadToken)
            return
        }

        await loadSavedTitles(loadToken: resolvedLoadToken)
    }

    private func loadSavedTitles(loadToken: Int) async {
        let requested = requestedBrowseSelection
        guard requested.list.supportsFolders else { return }
        let generation = appState.dataMutationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && selectionLoadToken == loadToken && requested == requestedBrowseSelection
                && appState.dataMutationGeneration == generation && !appState.isResettingAllData
        }
        do {
            let snapshot = try await appState.database.fetchSavedLibrarySnapshot(
                list: requested.list, folderID: requested.folderID, sort: requested.sort,
                knownMediaIDs: Set(mediaItems.keys))
            guard isCurrent() else { return }
            folders = LibraryFolderSelectionPolicy.boundedUniqueFolders(snapshot.folders)
            draggedFolderID = nil
            manualFolderOrderIDs = LibraryFolderSelectionPolicy.manualFolderOrderIDs(afterReloading: folders)
            selectedFolderID = snapshot.selectedFolderID
            mediaItems.merge(snapshot.media) { _, fresh in fresh }
            if entries != snapshot.entries || loadedBrowseSelection != requestedBrowseSelection || !snapshot.media.isEmpty {
                entries = snapshot.entries
                browseDataRevision &+= 1
            }
            loadedBrowseSelection = requestedBrowseSelection
            failedSavedSelection = nil
            scheduleMetadataHydration(for: entries.map(\.mediaId))
        } catch {
            guard isCurrent() else { return }
            failedSavedSelection = requested
        }
    }

    private func loadHistoryEntries(loadToken: Int) async {
        let requested = requestedBrowseSelection
        guard requested.list == .history else { return }
        let query = historyQuery
        let database = appState.database
        let count = max(LibraryHistoryPage.size, browseScope.historyVisibleCount)
        let anchorToRestore = hasCurrentHistorySnapshot ? nil : browseScope.historyAnchor
        let generation = appState.dataMutationGeneration
        func isCurrent() -> Bool {
            !Task.isCancelled && selectionLoadToken == loadToken && requested == requestedBrowseSelection && query == historyQuery
                && appState.dataMutationGeneration == generation && !appState.isResettingAllData
        }
        let page: LibraryHistoryPage
        do {
            page = try await database.libraryHistoryReturn(matching: query, count: count, restoring: anchorToRestore)
        } catch {
            guard isCurrent() else { return }
            failedHistoryQuery = query
            return
        }
        guard isCurrent() else { return }
        selectedFolderID = nil
        draggedFolderID = nil
        manualFolderOrderIDs = []
        folders = []
        entries = []
        let preservesMountedRows = hasCurrentHistorySnapshot
        historyPage = page
        browseScope.historyVisibleCount = page.rows.count
        // A same-query refresh must not replay the initial scroll command.
        // The mounted scroll view reports which rows are actually visible.
        if !preservesMountedRows {
            let anchor = browseScope.historyAnchor
            let restored = anchor.flatMap { id in page.presentation.contains(id) ? id : nil }
            historyRestorationAnchor = restored
            browseScope.historyAnchor = restored
        }
        loadedHistoryQuery = query
        failedHistoryQuery = nil
        loadedBrowseSelection = requestedBrowseSelection
        if query.isEmpty {
            mediaItems.merge(page.metadata) { _, fresh in fresh }
            scheduleMetadataHydration(for: displayedHistoryMediaIDs)
        }
    }

    private func cancelOlderHistoryRead() {
        olderHistoryTask?.cancel()
        olderHistoryTask = nil
        isLoadingOlderHistory = false
        isOlderHistoryLoadFailed = false
    }

    private func rememberVisibleHistoryRow() {
        // Track the viewport locally while scrolling; publish it to AppState
        // only when leaving History or handing that scene back to the player.
        guard !disablesAutomaticTasks, var scope = appState.libraryBrowseByList[.history],
              let query = loadedHistoryQuery, query == LibraryTextFilter.Query(scope.text, acceptsEpisodeLabels: true),
              let row = historyViewport.row(for: query),
              scope.historyAnchor != row else { return }
        scope.historyAnchor = row
        appState.libraryBrowseByList[.history] = scope
    }

    private func loadOlderHistory() {
        guard canLoadOlderHistory, historyPage.hasMore, !isLoadingOlderHistory else { return }
        let token = selectionLoadToken
        let query = historyQuery
        let database = appState.database
        let firstNewIndex = historyPage.rows.count
        let generation = appState.dataMutationGeneration
        isLoadingOlderHistory = true
        isOlderHistoryLoadFailed = false
        olderHistoryTask = Task { @MainActor in
            let isCurrent: @MainActor () -> Bool = {
                !Task.isCancelled && selectedList == .history && selectionLoadToken == token && query == historyQuery
                    && generation == appState.dataMutationGeneration && !appState.isResettingAllData
            }
            defer {
                if isCurrent() {
                    isLoadingOlderHistory = false
                    olderHistoryTask = nil
                }
            }
            do {
                let extended = try await database.extendLibraryHistory(historyPage, matching: query)
                guard isCurrent() else { return }
                historyPage = extended
                browseScope.historyVisibleCount = extended.rows.count
                if query.isEmpty {
                    mediaItems.merge(extended.metadata) { cached, _ in cached }
                    scheduleMetadataHydration(for: extended.rows.dropFirst(firstNewIndex).map(\.history.mediaId))
                }
            } catch {
                if isCurrent() { isOlderHistoryLoadFailed = true }
            }
        }
    }

    private func userRating(for preview: MediaPreview, storedMediaID: String) -> TasteEvent? {
        TasteRatingLookupPolicy.rating(
            in: userRatings,
            mediaId: storedMediaID,
            type: preview.type,
            tmdbId: preview.tmdbId,
            resolvedMediaId: mediaItems[storedMediaID]?.id ?? preview.id
        )
    }

    private func preview(for mediaID: String) -> MediaPreview? {
        if let item = mediaItems[mediaID] {
            return MediaPreview(
                id: mediaID,
                type: item.type,
                title: item.title,
                year: item.year,
                posterPath: item.posterPath,
                backdropPath: item.backdropPath,
                imdbRating: item.imdbRating,
                tmdbId: item.tmdbId
            )
        }
        return nil
    }

    private func scheduledEpisodeAction(_ schedule: LibraryScheduledEpisode, for title: MediaPreview) -> some View {
        Button {
            guard !appState.isResettingAllData,
                  let current = appState.releaseCalendarViewModel.scheduledEpisode(for: title),
                  current.release == schedule.release else { return }
            appState.libraryDetailSelection = current.detail(for: title)
        } label: {
            Label("Open scheduled episode", systemImage: "calendar")
        }
    }

    private var historySourceChoicePresentation: Binding<Bool> {
        Binding(get: { historyPendingSourceChoice != nil }, set: { if !$0 { historyPendingSourceChoice = nil } })
    }

    private func openHistoryDetails(_ row: LibraryHistoryPolicy.Row) {
        rememberVisibleHistoryRow()
        cancelHistoryResume()
        historyPendingSourceChoice = nil
        historySourceNotice = nil
        appState.libraryDetailSelection = row.preview
    }

    private func cancelHistoryResume(token: UUID? = nil) {
        guard token == nil || historyResumeToken == token else { return }
        historyResumeTask?.cancel()
        historyResumeTask = nil
        historyResumeToken = nil
        historyResumeFence = nil
        resolvingHistory = nil
    }

    private func resumeHistory(_ row: LibraryHistoryPolicy.Row, startsOver: Bool = false) {
        guard historyResumeTask == nil, selectedList == .history, row.resume != nil,
              !startsOver || row.canStartOver else { return }
        rememberVisibleHistoryRow()
        guard appState.activePlayerSession == nil else {
            statusMessage = "Close the current player before resuming another title."
            return
        }
        let token = UUID()
        let generation = appState.dataMutationGeneration
        let query = historyQuery
        historySourceNotice = nil
        historyResumeToken = token
        let fence = ResumeHistoryCommitFence()
        historyResumeFence = fence
        resolvingHistory = row.id
        historyResumeTask = Task { @MainActor in
            defer {
                if historyResumeToken == token { cancelHistoryResume() }
            }
            @MainActor func acceptsResume() -> Bool {
                !Task.isCancelled && historyResumeToken == token && selectedList == .history
                    && historyQuery == query
                    && appState.dataMutationGeneration == generation && appState.activePlayerSession == nil
            }
            do {
                let request = try await appState.resolveContinueWatchingSession(history: row.history, preview: row.preview,
                    historyCommitFence: fence, startsOver: startsOver)
                guard acceptsResume() else { return }
                try fence.requireConfirmationForHandoff()
                guard let request else {
                    historyPendingSourceChoice = row
                    return
                }
                appState.beginEmbeddedPlayerSession(request)
                presentPlayerWindow(request)
            } catch let error as ContinueWatchingResumeError {
                guard acceptsResume() else { return }
                if let failure = error.sourceFailure {
                    historySourceNotice = .init(rowID: row.history.id, failure: failure,
                                                restartHistory: startsOver ? row.history : nil)
                    return
                }
                actionError = .unknown(error.localizedDescription)
                if error == .checkpointChanged || error == .checkpointUnconfirmed { scheduleReload() }
            } catch {
                // A superseded or cancelled task must not change the browser.
            }
        }
    }

    private func confirmHistoryRemoval(_ row: LibraryHistoryPolicy.Row) {
        historyPendingRemoval = nil
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        Task { @MainActor in
            do {
                let removed = try await mutationGate.withPermit(generation: generation) {
                    try await database.removeWatchHistorySnapshot(row.history)
                }
                guard appState.dataMutationGeneration == generation else { return }
                actionError = nil
                statusMessage = removed ? "History entry removed." : "This entry changed. Review it before removing."
                NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
            } catch {
                guard appState.dataMutationGeneration == generation else { return }
                actionError = AppError(error, fallback: .unknown("Couldn’t remove this history entry."))
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseHistoryRefreshIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, !disablesAutomaticTasks,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let mode = ProcessInfo.processInfo.environment["VPSTUDIO_QA_HISTORY_REFRESH"],
              mode == "1" || mode == "playback",
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        let actions = documents.appendingPathComponent("QA")
        func waitFor(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<500 {
                guard !Task.isCancelled, appState.selectedTab == .library else { return false }
                if selectedList == .history, condition() { return true }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            return false
        }
        func marker(_ name: String) -> Bool {
            FileManager.default.fileExists(atPath: actions.appendingPathComponent(name).path)
        }
        let anchorRecordID = "qa-history-refresh-080"
        let playbackMediaID = "movie-omdb-tt9786081"
        func reportPlaybackReturn() async {
            guard await waitFor({ marker("history-return") && appState.activePlayerSession == nil
                && !appState.isMainWindowSuppressedForPlayer && canLoadOlderHistory && historyPage.rows.count == 96 }),
                let expected = historyPage.rows.first(where: { $0.history.id == anchorRecordID })?.id,
                let played = historyPage.rows.first, played.history.mediaId == playbackMediaID,
                let resume = played.resume, resume > 18 else { return }
            func atAnchor() -> Bool { historyViewport.row(for: historyQuery) == expected }
            PlaybackTrace.emit("QA History playback returned count=96 anchor=\(atAnchor()) resume=\(resume)")
            guard await waitFor({ marker("history-older") }) else { return }
            loadOlderHistory()
            guard await waitFor({ historyPage.rows.count == 103 && !historyPage.hasMore }),
                  Set(historyPage.rows.map(\.id)).count == 103 else { return }
            PlaybackTrace.emit("QA History playback paginated unique=103 anchor=\(atAnchor())")
        }
        if mode == "playback", marker("history-resume") {
            await reportPlaybackReturn()
            return
        }
        guard await waitFor({ canLoadOlderHistory && historyPage.rows.count == 48 && historyPage.hasMore }) else { return }
        searchText.wrappedValue = "Harbor"
        guard await waitFor({ canLoadOlderHistory && !historyQuery.isEmpty && historyPage.rows.count == 48 }) else { return }
        loadOlderHistory()
        guard await waitFor({ historyPage.rows.count == 96 && !isLoadingOlderHistory }),
              let target = historyPage.rows.first(where: { $0.history.id == anchorRecordID }),
              target.resume == 73 else { return }
        historyRestorationAnchor = target.id
        func atTarget() -> Bool { historyViewport.row(for: historyQuery) == target.id }
        guard await waitFor({ atTarget() }) else { return }
        PlaybackTrace.emit("QA History refresh deep page ready")

        if mode == "playback" {
            guard await waitFor({ marker("history-resume") }),
                  let source = historyPage.rows.first(where: { $0.history.mediaId == playbackMediaID && $0.resume == 18 }) else { return }
            resumeHistory(source)
            await reportPlaybackReturn()
            return
        }
        guard await waitFor({ marker("history-fail") }) else { return }
        NotificationCenter.default.post(name: .watchHistoryDidChange, object: nil)
        guard await waitFor({ historyPresentation == .retained && !isLoadingSelection && historyPage.rows.count == 96 }) else { return }
        PlaybackTrace.emit("QA History refresh retained count=96 anchor=\(atTarget())")

        guard await waitFor({ marker("history-retry") }) else { return }
        scheduleReload()
        guard await waitFor({ canLoadOlderHistory && historyPage.rows.count == 96
            && historyPage.rows.first(where: { $0.id == target.id })?.resume == 101 }) else { return }
        PlaybackTrace.emit("QA History refresh recovered count=96 anchor=\(atTarget())")

        guard await waitFor({ marker("history-older") }) else { return }
        loadOlderHistory()
        guard await waitFor({ historyPage.rows.count == 103 && !historyPage.hasMore }),
              Set(historyPage.rows.map(\.id)).count == 103 else { return }
        PlaybackTrace.emit("QA History refresh paginated unique=103 anchor=\(atTarget())")

        guard await waitFor({ marker("history-query") }) else { return }
        searchText.wrappedValue = "Summit"
        guard await waitFor({ historyPresentation == .unavailable }) else { return }
        PlaybackTrace.emit("QA History refresh different query unavailable")

        guard await waitFor({ marker("history-query-retry") }) else { return }
        scheduleReload()
        guard await waitFor({ canLoadOlderHistory && historyPage.rows.map(\.history.id) == ["qa-history-refresh-103"] }) else { return }
        PlaybackTrace.emit("QA History refresh different query recovered")
    }

    private func exerciseSavedTitlesReadsIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, !disablesAutomaticTasks,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let mode = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_READ_RECOVERY"],
              mode == "retained" || mode == "cold",
              let documents = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first else { return }
        func waitFor(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<480 {
                guard !Task.isCancelled, appState.selectedTab == .library, selectedList == .watchlist else { return false }
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return false }
            }
            return false
        }
        let folder = "qa-library-read-folder"
        let actions = documents.appendingPathComponent("QA")
        if mode == "retained" {
            guard await waitFor({ savedTitlesPresentation == .current && folders.contains { $0.id == folder } }) else { return }
            selectedFolderID = folder
            searchText.wrappedValue = "harbor"
            guard await waitFor({ savedTitlesPresentation == .current && currentSearchResult != nil && titleCount == 1 }) else { return }
            PlaybackTrace.emit("QA saved library read ready")
            guard await waitFor({ FileManager.default.fileExists(atPath: actions.appendingPathComponent("library-fail").path) }) else { return }
            scheduleReload(announcingRefresh: true)
            guard await waitFor({ savedTitlesPresentation == .retained && !isLoadingSelection && titleCount == 1 }) else { return }
            PlaybackTrace.emit("QA saved library read retained")
        } else {
            guard await waitFor({ savedTitlesPresentation == .unavailable }) else { return }
            PlaybackTrace.emit("QA saved library read unavailable")
        }
        guard await waitFor({ FileManager.default.fileExists(atPath: actions.appendingPathComponent("library-retry").path) }) else { return }
        scheduleReload()
        guard await waitFor({ savedTitlesPresentation == .current && !isLoadingSelection && titleCount == 1 }) else { return }
        if mode == "retained", selectedFolderID != folder || browseScope.text != "harbor" { return }
        PlaybackTrace.emit("QA saved library read recovered")
    }

    private func exerciseTitleOrganizerIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled, !disablesAutomaticTasks,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_ORGANIZER"],
              ["cancel", "move", "cold"].contains(action) else { return }
        func waitUntil(_ ready: () -> Bool) async throws -> Bool {
            for _ in 0..<480 {
                try Task.checkCancellation()
                if ready() { return true }
                try await Task.sleep(for: .milliseconds(50))
            }
            return false
        }
        let ids = ["qa-organizer-north-watchlist", "qa-organizer-harbor-watchlist"]
        do {
            guard try await waitUntil({ selectedList == .watchlist && canOrganizeTitles
                && ids.allSatisfy { id in displayedEntries.contains { $0.id == id } } }),
                let destination = allFolderOptions.first(where: { $0.name == "Animated Films" }) else { return }
            if action == "cold" {
                selectedFolderID = destination.id
            } else {
                startOrganizingTitles()
                for id in ids { toggleOrganizedTitle(id) }
                PlaybackTrace.emit("QA Library organizer selected=\(selectedOrganizerEntries.count)")
                try await Task.sleep(for: .seconds(5))
                openTitleMoveSheet()
                if action == "cancel" {
                    guard try await waitUntil({ titleMoveRequest != nil }),
                          try await waitUntil({ titleMoveRequest == nil }) else { return }
                    PlaybackTrace.emit("QA Library organizer cancelled selected=\(selectedOrganizerEntries.count)")
                    return
                }
                guard try await waitUntil({ movedTitlesResult?.id == destination.id }) else { return }
                PlaybackTrace.emit("QA Library organizer committed")
                try await Task.sleep(for: .seconds(5))
                openMovedTitlesFolder()
            }
            guard try await waitUntil({ !isWaitingForLibrarySelection && selectedFolderID == destination.id
                && displayedEntries.count == 3 && displayedEntries.allSatisfy { $0.folderId == destination.id } }) else { return }
            PlaybackTrace.emit("QA Library organizer destination titleCount=\(displayedEntries.count)")
        } catch { return }
    }

    private func exerciseLibrarySearchIfRequested() async {
        guard !disablesAutomaticTasks, selectedList == .watchlist,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_SEARCH_RETURN"] == "1",
              FunctionalSimulatorQA.claimLibrarySearchProbe() else { return }
        @MainActor func waitUntil(_ condition: () -> Bool) async -> Bool {
            for _ in 0..<500 {
                guard !Task.isCancelled else { return false }
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(50)) } catch { return false }
            }
            return false
        }
        let folderID = "qa-library-search-folder"
        guard await waitUntil({ !isLoadingSelection && folders.contains { $0.id == folderID } }) else { return }
        selectedFolderID = folderID
        sortOption = .titleAsc
        guard await waitUntil({ !isLoadingSelection && entries.count == 2 && entries.allSatisfy { $0.folderId == folderID } }) else { return }
        let originalLoad = selectionLoadToken
        searchText.wrappedValue = "zzzxmissing"
        guard await waitUntil({ currentSearchResult?.entries.isEmpty == true }) else { return }
        PlaybackTrace.log.log("PBTRACE QA library search phase=empty load=\(originalLoad, privacy: .public)")
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        searchText.wrappedValue = "dune"
        guard await waitUntil({ currentSearchResult?.entries.map(\.id) == ["qa-library-search-match"] }),
              selectionLoadToken == originalLoad,
              let entry = currentSearchResult?.entries.first, let item = preview(for: entry.mediaId) else { return }
        let expected = browseScope
        PlaybackTrace.log.log("PBTRACE QA library search phase=filtered load=\(originalLoad, privacy: .public)")
        do { try await Task.sleep(for: .seconds(3)) } catch { return }
        let app = appState
        Task { @MainActor in
            guard await waitUntil({ app.activePlayerSession != nil }) else { return }
            for _ in 0..<1_600 {
                guard !Task.isCancelled else { return }
                if app.activePlayerSession == nil, !app.isMainWindowSuppressedForPlayer {
                    let retained = app.libraryBrowseByList[.watchlist] == expected && app.libraryActiveList == .watchlist
                    PlaybackTrace.log.log("PBTRACE QA library search phase=returned retained=\(retained, privacy: .public)")
                    app.libraryDetailSelection = nil
                    return
                }
                try? await Task.sleep(for: .milliseconds(50))
            }
        }
        appState.libraryDetailSelection = item
    }

    private func exerciseLibraryFolderPositionsIfRequested() async {
        guard !disablesAutomaticTasks, FunctionalSimulatorQA.isEnabled, selectedList == .watchlist,
              ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_FOLDER_POSITIONS"] == "1" else { return }

        @MainActor func visit(_ folder: LibraryFolder?, prefix: String, stage: String, scroll: Bool = false) async throws {
            selectedFolderID = folder?.id
            let target = "qa-library-position-\(prefix)-19"
            for _ in 0..<240 {
                if !isWaitingForLibrarySelection, displayedEntries.contains(where: { $0.id == target }) {
                    try await Task.sleep(for: .milliseconds(750))
                    if scroll {
                        qaPosterScrollTarget = target
                        try await Task.sleep(for: .milliseconds(750))
                    }
                    PlaybackTrace.emit("QA Library folder positions stage=\(stage)")
                    try await Task.sleep(for: .seconds(5))
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
            PlaybackTrace.emit("QA Library folder positions timed out at \(stage)")
            throw CancellationError()
        }

        do {
            try await visit(nil, prefix: "root", stage: "root-deep", scroll: true)
            guard let parent = folders.first(where: { $0.name == "Weekend Picks" }) else { return }
            try await visit(parent, prefix: "parent", stage: "parent-top")
            try await visit(parent, prefix: "parent", stage: "parent-deep", scroll: true)
            guard let child = folders.first(where: { $0.name == "Animated Films" && $0.parentId == parent.id })
            else { return }
            try await visit(child, prefix: "child", stage: "child-top")
            try await visit(parent, prefix: "parent", stage: "parent-return")
            try await visit(nil, prefix: "root", stage: "root-return")
        } catch { return }
    }

    private var folderPickerQAAction: String? {
        guard !disablesAutomaticTasks, FunctionalSimulatorQA.isEnabled,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_FOLDER_PICKER"],
              ["select", "edit"].contains(action) else { return nil }
        return action
    }

    private func openFolderPickerForQA() async {
        guard folderPickerQAAction != nil else { return }
        do {
            for _ in 0..<240 {
                if !isWaitingForLibrarySelection, folders.contains(where: { $0.name == "Animated Films" }) {
                    try await Task.sleep(for: .seconds(2))
                    PlaybackTrace.emit("QA Library folder picker stage=library")
                    try await Task.sleep(for: .seconds(5))
                    openFolderBrowse()
                    return
                }
                try await Task.sleep(for: .milliseconds(50))
            }
        } catch { return }
    }

    private func exerciseFolderPickerIfRequested() async {
        guard let action = folderPickerQAAction else { return }
        do {
            try await Task.sleep(for: .seconds(1))
            PlaybackTrace.emit("QA Library folder picker stage=picker")
            try await Task.sleep(for: .seconds(5))
            if action == "select" {
                folderBrowserQuery = "missing folder"
                try await Task.sleep(for: .seconds(1))
                PlaybackTrace.emit("QA Library folder picker stage=no-matches")
                try await Task.sleep(for: .seconds(5))
            }
            folderBrowserQuery = "weekend animated"
            let matches = LibraryFolderBrowserPolicy.matching(folderPlaces, query: folderBrowserQuery)
            guard matches.count == 1, let place = matches.first,
                  let folder = userFolders.first(where: { $0.id == place.folderID }) else { return }
            try await Task.sleep(for: .seconds(1))
            PlaybackTrace.emit("QA Library folder picker stage=found")
            try await Task.sleep(for: .seconds(5))
            if action == "select" {
                chooseFolder(place)
            } else {
                performFolderAction(.edit(folder), closesBrowser: true)
            }
        } catch { return }
    }

    private func exerciseFolderEditorIfRequested() {
        guard FunctionalSimulatorQA.isEnabled, !disablesAutomaticTasks, !didExerciseFolderEditor, !isLoadingSelection,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_FOLDER_EDITOR"],
              let folder = allFolderOptions.first(where: { $0.id == "qa-folder-editor-parent" }) else { return }
        didExerciseFolderEditor = true
        selectedFolderID = folder.id
        switch action {
        case "child", "duplicate": openSubfolderEditor(in: folder)
        case "edit", "cancel": openFolderEditor(for: folder)
        default: break
        }
        PlaybackTrace.log.log("PBTRACE QA library folder scenario=\(action, privacy: .public)")
    }

    private func exerciseHistoryActionIfRequested() async {
        guard !disablesAutomaticTasks, selectedList == .history,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_HISTORY_ACTION"],
              let row = historyRows.first(where: { $0.history.id == "owned-library-history-s02e04" }),
              FunctionalSimulatorQA.claimLibraryHistoryAction(action) else { return }
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        guard !Task.isCancelled, selectedList == .history else { return }
        PlaybackTrace.emit("QA library history action=\(action)")
        switch action {
        case "resume":
            resumeHistory(row)
            if FunctionalSimulatorQA.verifiesSavedSourceRefusal {
                await exerciseSavedSourceRefusal(row)
            }
        case "resumeDetails":
            resumeHistory(row)
            for _ in 0..<100 {
                guard !Task.isCancelled, selectedList == .history else { return }
                if historyPendingSourceChoice?.history.id == row.history.id {
                    PlaybackTrace.emit("QA unavailable history source opening Details")
                    openHistoryDetails(row)
                    return
                }
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
            }
        case "details": openHistoryDetails(row)
        case "confirm-remove", "cancel-remove":
            historyPendingRemoval = row
            do { try await Task.sleep(for: .seconds(6)) } catch { return }
            guard !Task.isCancelled, historyPendingRemoval?.history.id == row.history.id else { return }
            if action == "confirm-remove" { confirmHistoryRemoval(row) }
            else { historyPendingRemoval = nil }
        default: break
        }
    }

    private func exerciseSavedSourceRefusal(_ row: LibraryHistoryPolicy.Row) async {
        let markers = URL.documentsDirectory.appending(path: "QA", directoryHint: .isDirectory)
        let ownedNotice = SavedResumeSourceNotice(rowID: row.history.id, failure: .unavailable)
        func wait(_ condition: () -> Bool) async -> Bool {
            let deadline = ContinuousClock.now + .seconds(20)
            while !Task.isCancelled, selectedList == .history, appState.selectedTab == .library,
                  ContinuousClock.now < deadline {
                if condition() { return true }
                do { try await Task.sleep(for: .milliseconds(80)) } catch { return false }
            }
            return false
        }
        func marker(_ file: String) -> Bool {
            FileManager.default.fileExists(atPath: markers.appendingPathComponent(file).path)
        }
        guard await wait({ historySourceNotice == ownedNotice && historyResumeTask == nil }) else { return }
        PlaybackTrace.emit("QA saved source recovery shown in History")
        guard await wait({ marker("retry-saved-source") }), historySourceNotice == ownedNotice else { return }
        resumeHistory(row)
        guard await wait({ historySourceNotice == ownedNotice && historyResumeTask == nil }) else { return }
        PlaybackTrace.emit("QA saved source retry returned to History")
        guard await wait({ marker("open-saved-source-details") }), historySourceNotice == ownedNotice else { return }
        openHistoryDetails(row)
        PlaybackTrace.emit("QA saved source recovery opened exact Details")
    }
    #endif

    private func scheduleMetadataHydration(for ids: [String]) {
        metadataHydrationTask?.cancel()

        guard !ids.isEmpty else {
            metadataHydrationTask = nil
            return
        }
        let mediaItemsSnapshot = mediaItems
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate

        metadataHydrationTask = Task {
            let configuration = (try? await appState.settingsManager.getMetadataProviderConfiguration()) ?? MetadataProviderConfiguration()
            guard configuration.isConfigured else {
                await MainActor.run {
                    metadataHydrationTask = nil
                }
                return
            }

            let candidates = Array(
                LibraryMetadataHydrationPolicy.candidates(
                    for: ids,
                    mediaItems: mediaItemsSnapshot,
                    allowsTMDbIdentifier: configuration.hasTMDb,
                    prefersOMDbTitleLookup: configuration.hasOMDb
                )
                .prefix(24)
            )
            guard !candidates.isEmpty else {
                await MainActor.run {
                    metadataHydrationTask = nil
                }
                return
            }

            let metadataService = appState.createMetadataService(configuration: configuration)

            for candidate in candidates {
                guard !Task.isCancelled else { break }
                guard let requestedItem = mediaItemsSnapshot[candidate.requestedID] else { continue }
                guard let hydrated = try? await metadataService.getDetail(id: candidate.detailID, type: candidate.type) else {
                    continue
                }
                guard !Task.isCancelled,
                      appState.dataMutationGeneration == generation else { break }
                guard LibraryMetadataHydrationPolicy.shouldPersist(
                    hydratedType: hydrated.type,
                    hydratedTMDBID: hydrated.tmdbId,
                    requestedType: candidate.type,
                    knownTMDBID: candidate.knownTMDBID
                ), LibraryMetadataHydrationPolicy.identitiesAreCompatible(
                    hydrated: hydrated,
                    requestedItem: requestedItem,
                    knownTMDBID: candidate.knownTMDBID
                ) else {
                    continue
                }

                let displayItem = LibraryMetadataHydrationPolicy.hydratedItemPreservingKnownAliases(
                    hydrated,
                    requestedItem: requestedItem,
                    knownTMDBID: candidate.knownTMDBID
                )
                let itemsToPersist = LibraryMetadataHydrationPolicy.itemsToPersist(
                    hydrated: displayItem,
                    requestedID: candidate.requestedID
                )
                do {
                    try await mutationGate.withPermit(generation: generation) {
                        for item in itemsToPersist {
                            try await database.saveMediaItem(item)
                        }
                    }
                } catch {
                    break
                }

                guard !Task.isCancelled,
                      appState.dataMutationGeneration == generation else { break }

                await MainActor.run {
                    mediaItems[candidate.requestedID] = displayItem
                    if selectedList == .history {
                        historyPage.updatePresentation(for: candidate.requestedID, with: displayItem)
                    }
                    browseDataRevision &+= 1
                }
            }

            await MainActor.run {
                metadataHydrationTask = nil
            }
        }
    }

    private func metadataHydrationCandidates(
        for ids: [String],
        allowsTMDbIdentifier: Bool = true,
        prefersOMDbTitleLookup: Bool = false
    ) -> [MetadataHydrationCandidate] {
        LibraryMetadataHydrationPolicy.candidates(
            for: ids,
            mediaItems: mediaItems,
            allowsTMDbIdentifier: allowsTMDbIdentifier,
            prefersOMDbTitleLookup: prefersOMDbTitleLookup
        )
    }

    private func saveFolder(named name: String, parentID: String, request: LibraryFolderEditorRequest) async -> String? {
        statusMessage = nil
        actionError = nil
        let generation = appState.dataMutationGeneration
        let database = appState.database
        do {
            try Task.checkCancellation()
            let folder = try await appState.dataMutationGate.withPermit(generation: generation) {
                try await database.saveManualLibraryFolder(id: request.folder?.id, name: name,
                    listType: request.listType, parentID: parentID,
                    maximumFolderCount: LibraryFolderSelectionPolicy.maximumVisibleFolderCount)
            }
            guard appState.dataMutationGeneration == generation else { return nil }
            if !Task.isCancelled, selectedList == request.listType {
                selectedFolderID = folder.id
                statusMessage = request.folder == nil ? "Created \(folder.name)." : "Saved \(folder.name)."
            }
            NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            return nil
        } catch {
            guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return nil }
            if let error = error as? LibraryFolderEditError { return error.localizedDescription }
            return LibraryActionFailurePolicy.appError(for: error,
                action: request.folder == nil ? .createFolder : .editFolder).errorDescription
        }
    }

    private func move(entry: UserLibraryEntry, to folder: LibraryFolder) {
        guard entry.listType == selectedList else { return }
        let destinationLabel = LibraryFolderLabelPolicy.fullPath(for: folder, in: allFolderOptions)

        loadTask?.cancel()
        statusMessage = nil
        actionError = nil
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        loadTask = Task {
            do {
                try await mutationGate.withPermit(generation: generation) {
                    try await database.moveLibraryEntry(
                        mediaId: entry.mediaId,
                        listType: entry.listType,
                        toFolderId: folder.id
                    )
                }
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                actionError = nil
                statusMessage = "Moved to \(destinationLabel)."
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            } catch {
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                statusMessage = nil
                actionError = LibraryActionFailurePolicy.appError(for: error, action: .moveTitle)
            }
        }
    }

    private func remove(entry: UserLibraryEntry) {
        guard entry.listType == selectedList else { return }

        loadTask?.cancel()
        statusMessage = nil
        actionError = nil
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        loadTask = Task {
            do {
                try await mutationGate.withPermit(generation: generation) {
                    try await database.removeFromLibrary(mediaId: entry.mediaId, listType: entry.listType)
                }
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                actionError = nil
                statusMessage = "Removed from \(entry.listType.displayName)."
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            } catch {
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                statusMessage = nil
                actionError = LibraryActionFailurePolicy.appError(
                    for: error,
                    action: .removeTitle(listName: entry.listType.displayName)
                )
            }
        }
    }

    @MainActor
    private func refreshTitleDuplicates() {
        guard LibraryTitleRefreshPolicy.canStartRefresh(selectedList: selectedList, isRefreshing: isRefreshingTitleDuplicates) else {
            return
        }

        actionError = nil
        statusMessage = nil
        // A title is display metadata, not identity. Refresh only reads it.
        scheduleReload(announcingRefresh: true)
    }

    private func openFolderOrderEditor() {
        guard selectedList.supportsFolders, userFolders.count > 1, !isWaitingForLibrarySelection else { return }
        let labels = folderLabelsByID
        // Start from the persisted order, not a transient drag preview.
        let rows = userFolders.map { LibraryFolderOrderRow(id: $0.id, path: labels[$0.id] ?? $0.name) }
        folderOrderRequest = .init(list: selectedList, rows: rows)
    }

    private func saveFolderOrder(_ ids: [String], request: LibraryFolderOrderRequest) async -> String? {
        guard folderOrderRequest?.id == request.id, selectedList == request.list else {
            return LibraryFolderOrderError.foldersChanged.localizedDescription
        }
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let expectedOrder = request.rows.map(\.id)
        do {
            try await appState.dataMutationGate.withPermit(generation: generation) {
                try Task.checkCancellation()
                try await database.reorderLibraryFolders(ids: ids, listType: request.list, expectedOrder: expectedOrder)
            }
            guard !Task.isCancelled, appState.dataMutationGeneration == generation, selectedList == request.list else { return nil }
            actionError = nil
            statusMessage = "Folder order updated."
            scheduleReload()
            return nil
        } catch let failure as LibraryFolderOrderError {
            return failure.localizedDescription
        } catch {
            return LibraryActionFailurePolicy.appError(for: error, action: .reorderFolders).errorDescription
                ?? "Couldn’t save the folder order. Try again."
        }
    }

    private func commitFolderReorder(_ reorderedIDs: [String]) {
        let currentIDs = userFolders.map(\.id)
        guard LibraryFolderReorderPolicy.shouldPersist(reorderedIDs: reorderedIDs, currentIDs: currentIDs) else {
            return
        }
        persistFolderOrder(reorderedIDs, expectedOrder: currentIDs)
    }

    private func persistFolderOrder(_ reorderedIDs: [String], expectedOrder: [String]) {
        let listType = selectedList
        loadTask?.cancel()
        statusMessage = nil
        actionError = nil
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        loadTask = Task {
            do {
                try await mutationGate.withPermit(generation: generation) {
                    try await database.reorderLibraryFolders(
                        ids: reorderedIDs,
                        listType: listType,
                        expectedOrder: expectedOrder
                    )
                }
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                actionError = nil
                statusMessage = "Folder order updated."
                if selectedList == listType {
                    scheduleReload()
                }
            } catch {
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                if selectedList == listType { manualFolderOrderIDs = userFolders.map(\.id) }
                statusMessage = nil
                actionError = LibraryActionFailurePolicy.appError(for: error, action: .reorderFolders)
            }
        }
    }

    private func delete(folder: LibraryFolder) {
        guard folder.isSystem == false else { return }
        let deletedLabel = LibraryFolderLabelPolicy.fullPath(for: folder, in: allFolderOptions)

        loadTask?.cancel()
        statusMessage = nil
        actionError = nil
        let generation = appState.dataMutationGeneration
        let database = appState.database
        let mutationGate = appState.dataMutationGate
        loadTask = Task {
            do {
                try await mutationGate.withPermit(generation: generation) {
                    try await database.deleteLibraryFolder(id: folder.id, listType: folder.listType)
                }
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                if selectedFolderID == folder.id {
                    selectedFolderID = nil
                }
                actionError = nil
                statusMessage = "Deleted \(deletedLabel)."
                NotificationCenter.default.post(name: .libraryDidChange, object: nil)
            } catch {
                guard !Task.isCancelled, appState.dataMutationGeneration == generation else { return }
                statusMessage = nil
                actionError = LibraryActionFailurePolicy.appError(for: error, action: .deleteFolder)
            }
        }
    }
}

private struct FolderBrowserDrag: ViewModifier {
    let isEnabled: Bool
    let folderID: String
    @Binding var orderedFolderIDs: [String]
    @Binding var draggedFolderID: String?
    let initialOrder: [String]
    let onCommit: ([String]) -> Void

    func body(content: Content) -> some View {
        if isEnabled {
            content
                .onDrag {
                    draggedFolderID = folderID
                    if orderedFolderIDs.isEmpty { orderedFolderIDs = initialOrder }
                    return NSItemProvider(object: folderID as NSString)
                }
                .onDrop(of: ["public.text"], delegate: FolderBrowserDropDelegate(
                    destinationFolderID: folderID, orderedFolderIDs: $orderedFolderIDs,
                    draggedFolderID: $draggedFolderID, onCommit: onCommit))
        } else {
            content
        }
    }
}

private struct FolderBrowserDropDelegate: DropDelegate {
    let destinationFolderID: String
    @Binding var orderedFolderIDs: [String]
    @Binding var draggedFolderID: String?
    let onCommit: ([String]) -> Void

    func dropEntered(info: DropInfo) {
        guard let reorderedIDs = LibraryFolderReorderPolicy.reorderedIDs(
            orderedFolderIDs: orderedFolderIDs,
            draggedFolderID: draggedFolderID,
            destinationFolderID: destinationFolderID
        ) else {
            return
        }

        withAnimation(.easeInOut(duration: 0.14)) {
            orderedFolderIDs = reorderedIDs
        }
    }

    func dropUpdated(info: DropInfo) -> DropProposal? {
        DropProposal(operation: .move)
    }

    func performDrop(info: DropInfo) -> Bool {
        guard draggedFolderID != nil else { return false }
        draggedFolderID = nil
        onCommit(orderedFolderIDs)
        return true
    }
}

private struct LibraryTitleMoveSheet: View {
    struct Destination: Identifiable {
        let id: String
        let name: String
        let isNested: Bool
    }

    let count: Int
    let listName: String
    let destinations: [Destination]
    let onMove: (Destination) async -> String?
    @Environment(\.dismiss) private var dismiss
    @State private var query = ""
    @State private var selection: String?
    @State private var error: String?
    @State private var commitTask: Task<Void, Never>?

    private var chosen: Destination? { destinations.first { $0.id == selection } }
    private var visibleDestinations: [Destination] {
        let normalized = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return normalized.isEmpty ? destinations : destinations.filter { $0.name.localizedStandardContains(normalized) }
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: VPSpace.normal) {
                Text(count == 1 ? "Choose a folder for 1 title in \(listName)."
                     : "Choose a folder for \(count) titles in \(listName).")
                    .font(VPFont.body).foregroundStyle(VPColor.textPrimary)
                if destinations.count > 6 {
                    TextField("Find a folder", text: $query, prompt: .fieldPrompt("Find a folder")).textFieldStyle(.roundedBorder)
                        .disabled(commitTask != nil)
                }
                if let chosen {
                    Label("Destination: \(chosen.name)", systemImage: "folder.badge.checkmark")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .accessibilityIdentifier("library.organizer.destination")
                }
                if let error {
                    Label(error, systemImage: "exclamationmark.triangle")
                        .font(VPFont.caption).foregroundStyle(VPColor.warning)
                }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                        if visibleDestinations.isEmpty {
                            Text("No matching folders").font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        }
                        ForEach(visibleDestinations) { folder in
                            destinationRow(folder)
                        }
                    }
                }
                .defaultScrollAnchor(.top)
            }
            .padding(VPSpace.roomy)
            .frame(minWidth: 400, idealWidth: 560, minHeight: 320)
            .navigationTitle("Move to Folder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel", action: cancel).buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(commitTask != nil)
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(commitTask == nil ? "Move Here" : "Moving…", action: submit).buttonStyle(VPBarButtonStyle(isText: true))
                        .disabled(chosen == nil || commitTask != nil)
                }
            }
        }
        .interactiveDismissDisabled(commitTask != nil)
        .onDisappear { commitTask?.cancel() }
        #if DEBUG && targetEnvironment(simulator)
        .task { await exerciseMoveSheetIfRequested() }
        #endif
    }

    private func destinationRow(_ folder: Destination) -> some View {
        let isSelected = selection == folder.id
        return Button { choose(folder) } label: {
            HStack(alignment: .top, spacing: VPSpace.normal) {
                Image(systemName: folder.isNested ? "folder.fill" : "folder").foregroundStyle(VPColor.accent)
                Text(folder.name).foregroundStyle(VPColor.textPrimary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
                Image(systemName: isSelected ? "checkmark.circle.fill" : "circle")
                    .foregroundStyle(isSelected ? VPColor.accent : VPColor.textSecondary)
                    .accessibilityHidden(true)
            }
            .font(VPFont.body)
            .padding(.horizontal, VPSpace.normal)
            .padding(.vertical, VPSpace.snug)
            .frame(minHeight: VPSpace.minTapTarget)
            .glassSurface(isSelected ? .raised : .rest)
        }
        .buttonStyle(.plain)
        .vpInteractive()
        .accessibilityAddTraits(isSelected ? .isSelected : [])
        .disabled(commitTask != nil)
    }

    private func choose(_ folder: Destination) {
        guard commitTask == nil else { return }
        selection = folder.id
        error = nil
    }

    private func cancel() {
        guard commitTask == nil else { return }
        dismiss()
    }

    private func submit() {
        guard let chosen, commitTask == nil else { return }
        error = nil
        commitTask = Task { @MainActor in
            let failure = await onMove(chosen)
            guard !Task.isCancelled else { return }
            commitTask = nil
            if let failure {
                error = failure
            } else {
                dismiss()
            }
        }
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseMoveSheetIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled,
              Bundle.main.bundleIdentifier?.hasPrefix("com.tgk30.VPStudio.QuietExploreQA.") == true,
              count == 2,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_ORGANIZER"],
              ["cancel", "move"].contains(action),
              let folder = destinations.first(where: { $0.name.hasSuffix("Animated Films") }) else { return }
        do {
            try await Task.sleep(for: .seconds(2))
            choose(folder)
            PlaybackTrace.emit("QA Library organizer chose destination")
            try await Task.sleep(for: .seconds(6))
            if action == "cancel" { cancel() } else { submit() }
        } catch { return }
    }
    #endif
}

private struct LibraryFolderEditorSheet: View {
    struct Location: Identifiable {
        let id: String
        let title: String
    }

    let request: LibraryFolderEditorRequest
    let locations: [Location]
    let onSave: (String, String) async -> String?

    @Environment(\.dismiss) private var dismiss
    @State private var folderName = ""
    @State private var parentID: String
    @State private var errorMessage: String?
    @State private var isSubmitting = false
    @State private var createTask: Task<Void, Never>?
    @FocusState private var isNameFieldFocused: Bool
    private let autoFocusesNameField: Bool

    init(
        request: LibraryFolderEditorRequest,
        locations: [Location],
        initialFolderName: String = "",
        initialErrorMessage: String? = nil,
        initialIsSubmitting: Bool = false,
        autoFocusesNameField: Bool = true,
        onSave: @escaping (String, String) async -> String?
    ) {
        self.request = request
        self.locations = locations
        self.onSave = onSave
        _folderName = State(initialValue: initialFolderName)
        _parentID = State(initialValue: request.initialParentID)
        _errorMessage = State(initialValue: initialErrorMessage)
        _isSubmitting = State(initialValue: initialIsSubmitting)
        self.autoFocusesNameField = autoFocusesNameField
    }

    private var canSubmit: Bool {
        LibraryFolderCreationPolicy.normalizedName(folderName) != nil
            && locations.contains(where: { $0.id == parentID }) && !isSubmitting
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 14) {
                Text(request.folder == nil ? "Create a folder in \(request.listType.displayName)."
                    : "Change the folder’s name or location. Its titles and subfolders stay with it.")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)

                // One element: named "Folder name", its value what was typed
                // (empty until then). A text field with a placeholder reports
                // the placeholder as its value when empty and carries it as a
                // label of its own inside (acceptance, 51 to 54). So the field
                // has no placeholder; the hint is drawn beside it, hidden from
                // accessibility, and only while nothing is typed.
                TextField("", text: $folderName)
                    .textFieldStyle(.plain)
                    .padding(.horizontal, VPSpace.snug)
                    .frame(minHeight: VPSpace.minTapTarget)
                    .background(alignment: .leading) {
                        if folderName.isEmpty {
                            Text("Folder name")
                                .foregroundStyle(VPColor.textTertiary)
                                .padding(.horizontal, VPSpace.snug)
                                .allowsHitTesting(false)
                                .accessibilityHidden(true)
                        }
                    }
                    .background(VPColor.neutral.opacity(0.08), in: RoundedRectangle(cornerRadius: VPRadius.control))
                    .accessibilityLabel(Text("Folder name"))
                    .focused($isNameFieldFocused)
                    .submitLabel(.done)
                    .disabled(isSubmitting)
                    .onSubmit {
                        submit()
                    }

                Picker("Location", selection: $parentID) {
                    if !locations.contains(where: { $0.id == parentID }) {
                        Text("Unavailable location").tag(parentID)
                    }
                    ForEach(locations) { location in
                        Text(location.title).tag(location.id)
                    }
                }
                .disabled(isSubmitting)
                .accessibilityIdentifier("library.folderEditor.location")

                if let errorMessage, !errorMessage.isEmpty {
                    Text(errorMessage)
                        .font(.caption)
                        .foregroundStyle(.red)
                }

                Spacer(minLength: 0)
            }
            .padding(20)
            .navigationTitle(request.folder == nil ? "Create Folder" : "Edit Folder")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") {
                        dismissSafely()
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(isSubmitting)
                }

                ToolbarItem(placement: .confirmationAction) {
                    Button(isSubmitting ? "Saving…" : (request.folder == nil ? "Create" : "Save")) {
                        submit()
                    }.buttonStyle(VPBarButtonStyle(isText: true))
                    .disabled(!canSubmit)
                }
            }
            .onAppear {
                guard autoFocusesNameField else { return }
                Task { @MainActor in
                    try? await Task.sleep(for: .milliseconds(120))
                    isNameFieldFocused = true
                }
            }
            #if DEBUG && targetEnvironment(simulator)
            .task { await exerciseFolderEditorIfRequested() }
            #endif
            .onDisappear {
                createTask?.cancel()
                createTask = nil
            }
            .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
                createTask?.cancel()
                createTask = nil
                dismiss()
            }
        }
        .frame(minWidth: 420, minHeight: 260)
        .interactiveDismissDisabled(isSubmitting)
    }

    #if DEBUG && targetEnvironment(simulator)
    private func exerciseFolderEditorIfRequested() async {
        guard FunctionalSimulatorQA.isEnabled,
              let action = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LIBRARY_FOLDER_EDITOR"] else { return }
        let isFixture = request.folder?.id == "qa-folder-editor-parent"
            || (request.folder == nil && request.parentID == "qa-folder-editor-parent")
        guard isFixture else { return }
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        switch action {
        case "child", "duplicate": folderName = "Science Fiction"
        case "edit", "cancel":
            folderName = "Weekend Cinema"
            guard locations.contains(where: { $0.id == "qa-folder-editor-destination" }) else { return }
            parentID = "qa-folder-editor-destination"
        default: return
        }
        PlaybackTrace.log.log("PBTRACE QA library folder draft=\(action, privacy: .public)")
        do { try await Task.sleep(for: .seconds(4)) } catch { return }
        if action == "cancel" { dismissSafely() }
        else { submit() }
    }
    #endif

    private func dismissSafely() {
        isNameFieldFocused = false
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: LibraryFolderCreationPolicy.keyboardDismissDelayMilliseconds * 1_000_000)
            dismiss()
        }
    }

    private func submit() {
        guard canSubmit else { return }
        guard let normalizedName = LibraryFolderCreationPolicy.normalizedName(folderName) else { return }
        let destination = parentID

        isSubmitting = true
        errorMessage = nil

        createTask?.cancel()
        createTask = Task {
            let creationError = await onSave(normalizedName, destination)
            guard !Task.isCancelled else { return }
            await MainActor.run {
                isSubmitting = false
                if let creationError {
                    errorMessage = creationError
                    isNameFieldFocused = true
                } else {
                    dismissSafely()
                }
            }
        }
    }
}

/// Use the measured labels, not a character limit. In large text the three
/// list actions must stay readable even when the sidebar narrows the page.
struct LibraryNavigationPicker: View {
    @Binding var selectedList: UserLibraryEntry.ListType
    @Environment(\.vpLanguage) private var language
    @Environment(\.dynamicTypeSize) private var size

    var body: some View {
        ViewThatFits(in: .horizontal) {
            if !size.isAccessibilitySize {
                GlassPillPicker(options: UserLibraryEntry.ListType.libraryTopTabs,
                                selection: $selectedList, label: language.list)
                    .fixedSize(horizontal: true, vertical: true)
            }
            HStack(spacing: VPSpace.snug) { tabs(fillsWidth: false) }
            VStack(spacing: VPSpace.snug) { tabs(fillsWidth: true) }
        }
    }

    private func tabs(fillsWidth: Bool) -> some View {
        ForEach(UserLibraryEntry.ListType.libraryTopTabs, id: \.self) { list in
            let selected = list == selectedList
            Button { selectedList = list } label: {
                HStack {
                    Text(language.list(list)).fixedSize(horizontal: !fillsWidth, vertical: true)
                    if fillsWidth { Spacer(minLength: VPSpace.snug) }
                    if selected { Image(systemName: "checkmark").accessibilityHidden(true) }
                }
                .frame(minHeight: VPSpace.minTapTarget)
            }
            .buttonStyle(VPButtonStyle(kind: selected ? .selected : .secondary))
            .accessibilityAddTraits(selected ? .isSelected : [])
        }
    }
}
