import SwiftUI

struct DebridCloudBulkRemovalRequest: Identifiable, Sendable {
    let id = UUID()
    let selectionRevision: UUID
    let transfers: [DebridCloudTransfer]
    let identity: DebridCloudTransferConnection.Identity
}

@MainActor
@Observable
final class DebridCloudTransfersModel {
    static let maximumRemovalSelection = 24

    private(set) var rows: [DebridCloudTransfer] = [] {
        didSet {
            possibleDuplicateIDs = DebridCloudTransferRefinement.possibleDuplicateIDs(rows)
            refreshVisibleRows()
        }
    }
    private(set) var visibleRows: [DebridCloudTransfer] = []
    private(set) var possibleDuplicateIDs: Set<String> = []
    private(set) var filter: DebridCloudTransferRefinement.Filter = .all
    private(set) var searchQuery = ""
    private(set) var nextOffset: Int?
    private(set) var hasLoaded = false
    private(set) var message: String?
    private(set) var supportsRemoval = false
    private(set) var removalNotice: SettingsInlineNotice?
    private(set) var removalRequest: DebridCloudRemovalRequest?
    private(set) var bulkRemovalRequest: DebridCloudBulkRemovalRequest?
    private(set) var bulkRemovalCount = 0
    private(set) var isSelecting = false
    private(set) var selectedTransferIDs: Set<String> = []
    private var selectionRevision = UUID()
    private var requestID: UUID?
    @ObservationIgnored private var startedRemovalID: UUID?
    @ObservationIgnored private var identity: DebridCloudTransferConnection.Identity?

    var isLoading: Bool { requestID != nil }
    var isRemoving: Bool { removalRequest != nil || bulkRemovalRequest != nil }
    var isRefined: Bool { filter != .all || !DebridCloudTransferRefinement.searchTerm(searchQuery).isEmpty }

    func applyFilter(_ filter: DebridCloudTransferRefinement.Filter) {
        guard !isRemoving, filter != self.filter else { return }
        self.filter = filter
        clearSelectedRows()
        refreshVisibleRows()
    }

    func applySearch(_ query: String) {
        let bounded = DebridCloudTransferRefinement.boundedQuery(query)
        guard !isRemoving, bounded != searchQuery else { return }
        searchQuery = bounded
        clearSelectedRows()
        refreshVisibleRows()
    }

    private func refreshVisibleRows() {
        visibleRows = DebridCloudTransferRefinement.visibleRows(rows, filter: filter, query: searchQuery,
            possibleDuplicates: possibleDuplicateIDs)
    }

    func listScope() -> DebridListScope? {
        guard hasLoaded, let identity, !isLoading, !isRemoving else { return nil }
        let included = isSelecting ? visibleRows.filter { selectedTransferIDs.contains($0.id) } : visibleRows
        guard !isSelecting || (included.count == selectedTransferIDs.count && canShareSelection) else { return nil }
        return DebridListScope(identity: identity, visible: included, loadedHashes: Set(rows.compactMap(\.hash)),
            isRefined: isRefined, hasMore: nextOffset != nil, selectedOnly: isSelecting)
    }

    var canShareSelection: Bool {
        isSelecting && !selectedTransferIDs.isEmpty && visibleRows.contains {
            selectedTransferIDs.contains($0.id) && $0.hash?.utf8.count == 40
        }
    }

    func fileBrowser(for transfer: DebridCloudTransfer) -> DebridCloudFileBrowser? {
        guard !isRemoving, !isSelecting, let identity, transfer.canBrowseVideoFiles,
              visibleRows.contains(transfer) else { return nil }
        return DebridCloudFileBrowser(transfer: transfer, identity: identity)
    }

    func proposedRemoval(for transfer: DebridCloudTransfer) -> DebridCloudRemovalRequest? {
        guard supportsRemoval, !isLoading, !isRemoving, !isSelecting, let identity,
              transfer.hash != nil, visibleRows.contains(transfer) else { return nil }
        return DebridCloudRemovalRequest(transfer: transfer, identity: identity)
    }

    func confirmRemoval(_ request: DebridCloudRemovalRequest) {
        guard supportsRemoval, !isLoading, !isRemoving, !isSelecting,
              request.id != startedRemovalID, request.identity == identity,
              request.transfer.hash != nil, visibleRows.contains(request.transfer) else { return }
        removalNotice = nil
        removalRequest = request
    }

    func performRemoval(_ request: DebridCloudRemovalRequest,
                        remove: (DebridCloudRemovalRequest) async throws -> Void) async {
        guard !Task.isCancelled, removalRequest?.id == request.id, startedRemovalID != request.id else { return }
        startedRemovalID = request.id
        defer { if removalRequest?.id == request.id { removalRequest = nil } }
        do {
            try await remove(request)
            guard removalRequest?.id == request.id, !Task.isCancelled else { return }
            rows.removeAll { $0.id == request.transfer.id }
            // Provider offsets shift after deletion. Continuing at the old
            // cursor would skip an item on the next page.
            nextOffset = nil
            removalNotice = .success("Cloud transfer removed. Refresh to see the updated list.")
        } catch {
            guard removalRequest?.id == request.id, !Task.isCancelled else { return }
            switch error {
            case DebridCloudTransferError.disconnected, DebridCloudTransferError.changedAccount:
                clearRows()
                removalNotice = .warning("The saved account changed. Refresh before making changes.")
            case DebridCloudTransferError.transferChanged:
                supportsRemoval = false
                nextOffset = nil
                removalNotice = .warning("This transfer changed. Refresh the list to select it again.")
            case DebridCloudTransferError.removalUnconfirmed:
                supportsRemoval = false
                nextOffset = nil
                removalNotice = .warning("Removal wasn’t confirmed. Refresh the list before trying again.")
            default:
                removalNotice = .warning("Couldn’t verify this transfer for removal. Refresh and try again.")
            }
        }
    }

    var selectableTransferCount: Int { visibleRows.lazy.filter { $0.hash != nil }.count }
    var canBeginSelection: Bool {
        supportsRemoval && !isLoading && !isRemoving && selectableTransferCount > 1
    }

    func beginSelection() {
        guard canBeginSelection, !isSelecting else { return }
        clearSelection()
        isSelecting = true
    }

    func endSelection() {
        guard !isRemoving else { return }
        clearSelection()
    }

    private func clearSelection() {
        isSelecting = false
        clearSelectedRows()
    }

    private func clearSelectedRows() {
        selectedTransferIDs = []
        selectionRevision = UUID()
    }

    func toggleSelection(for transfer: DebridCloudTransfer) {
        guard isSelecting, !isLoading, !isRemoving, transfer.hash != nil, visibleRows.contains(transfer) else { return }
        if selectedTransferIDs.contains(transfer.id) {
            selectedTransferIDs.remove(transfer.id)
        } else {
            guard selectedTransferIDs.count < Self.maximumRemovalSelection else { return }
            selectedTransferIDs.insert(transfer.id)
        }
        selectionRevision = UUID()
    }

    func toggleLoadedSelection() {
        guard isSelecting, !isLoading, !isRemoving else { return }
        let eligible = Set(visibleRows.lazy.filter { $0.hash != nil }.map(\.id))
        guard !eligible.isEmpty, eligible.count <= Self.maximumRemovalSelection else { return }
        selectedTransferIDs = selectedTransferIDs == eligible ? [] : eligible
        selectionRevision = UUID()
    }

    func proposedBulkRemoval() -> DebridCloudBulkRemovalRequest? {
        guard isSelecting, supportsRemoval, !isLoading, !isRemoving, let identity,
              !selectedTransferIDs.isEmpty, selectedTransferIDs.count <= Self.maximumRemovalSelection else { return nil }
        let transfers = visibleRows.filter { $0.hash != nil && selectedTransferIDs.contains($0.id) }
        guard transfers.count == selectedTransferIDs.count else { return nil }
        return .init(selectionRevision: selectionRevision, transfers: transfers, identity: identity)
    }

    func confirmBulkRemoval(_ request: DebridCloudBulkRemovalRequest) {
        guard let current = proposedBulkRemoval(), request.selectionRevision == current.selectionRevision,
              request.identity == current.identity, request.transfers == current.transfers else { return }
        removalNotice = nil
        clearSelection()
        bulkRemovalCount = 0
        bulkRemovalRequest = request
    }

    func requireActiveBulkRemoval(_ id: UUID) throws {
        try Task.checkCancellation()
        guard bulkRemovalRequest?.id == id, startedRemovalID == id else { throw CancellationError() }
    }

    func performBulkRemoval(_ request: DebridCloudBulkRemovalRequest,
                            remove: (DebridCloudRemovalRequest) async throws -> Void) async {
        guard !Task.isCancelled, bulkRemovalRequest?.id == request.id, startedRemovalID != request.id else { return }
        startedRemovalID = request.id
        defer {
            if bulkRemovalRequest?.id == request.id {
                bulkRemovalRequest = nil
                bulkRemovalCount = 0
            }
        }
        do {
            for transfer in request.transfers {
                try requireActiveBulkRemoval(request.id)
                try await remove(.init(transfer: transfer, identity: request.identity))
                try requireActiveBulkRemoval(request.id)
                rows.removeAll { $0.id == transfer.id }
                // Confirmed removals shift provider offsets.
                nextOffset = nil
                bulkRemovalCount += 1
            }
            removalNotice = .success(bulkRemovalCount == 1
                ? "Cloud transfer removed. Refresh to see the updated list."
                : "\(bulkRemovalCount) cloud transfers removed. Refresh to see the updated list.")
        } catch {
            guard bulkRemovalRequest?.id == request.id else { return }
            // Stop before any other dispatch. A lost response is not
            // permission to retry or to remove that row from this list.
            let summary = "\(bulkRemovalCount) of \(request.transfers.count) removals confirmed."
            switch error {
            case DebridCloudTransferError.disconnected, DebridCloudTransferError.changedAccount:
                clearRows()
                removalNotice = .warning("\(summary) The saved account changed. Refresh to see its transfers.")
            case DebridCloudTransferError.removalUnconfirmed:
                removalNotice = .warning("\(summary) The last removal wasn’t confirmed. Refresh before making changes.")
            case DebridCloudTransferError.transferChanged:
                removalNotice = .warning("\(summary) A transfer changed. Refresh the list before making changes.")
            case is CancellationError:
                removalNotice = .warning("\(summary) Removal stopped. Refresh to check the provider’s list.")
            default:
                removalNotice = .warning("\(summary) The next transfer couldn’t be verified. Refresh before making changes.")
            }
            supportsRemoval = false
            nextOffset = nil
        }
    }

    func invalidate() {
        requestID = nil
        removalRequest = nil
        bulkRemovalRequest = nil
        bulkRemovalCount = 0
        removalNotice = nil
        clearRows()
        message = nil
    }

    func load(fromStart: Bool, readConnection: () async throws -> DebridCloudTransferConnection) async {
        guard !Task.isCancelled, !isLoading, !isRemoving, !isSelecting, fromStart || nextOffset != nil else { return }
        let attempt = UUID()
        requestID = attempt
        message = nil
        var canKeepRows = false
        defer { if requestID == attempt { requestID = nil } }

        do {
            let connection = try await readConnection()
            guard requestID == attempt, !Task.isCancelled else { return }
            if identity != connection.identity { clearRows() }
            let offset = fromStart ? 0 : nextOffset ?? 0
            let result: Result<DebridCloudTransferPage, Error>
            do { result = .success(try await connection.provider.cloudTransfers(offset: offset)) }
            catch { result = .failure(error) }
            try Task.checkCancellation()
            guard requestID == attempt else { return }

            // A saved token can change without changing the account/config ID.
            // Never append or publish a page across that boundary.
            let current = try await readConnection()
            guard requestID == attempt, !Task.isCancelled else { return }
            guard current.identity == connection.identity else { throw DebridCloudTransferError.changedAccount }
            canKeepRows = true
            let page = try result.get()
            if offset == 0 {
                rows = page.transfers
                removalNotice = nil
            } else {
                let loadedIDs = Set(rows.map(\.id))
                let unseen = page.transfers.filter { !loadedIDs.contains($0.id) }
                if unseen.isEmpty && !page.transfers.isEmpty && page.nextOffset != nil {
                    nextOffset = nil
                    throw DebridCloudTransferError.repeatedPage
                }
                rows.append(contentsOf: unseen)
            }
            identity = connection.identity
            supportsRemoval = current.provider is any DebridCloudTransferRemoving
            nextOffset = page.nextOffset
            hasLoaded = true
        } catch is CancellationError {
            return
        } catch {
            guard requestID == attempt, !Task.isCancelled else { return }
            if !canKeepRows { clearRows() }
            switch error {
            case DebridCloudTransferError.disconnected:
                message = "This account is no longer connected. Check your debrid settings."
            case DebridCloudTransferError.changedAccount:
                message = "The saved account changed. Refresh to see its transfers."
            case DebridCloudTransferError.repeatedPage:
                message = "The provider repeated the same transfers. Refresh to start a new list."
            case DebridError.unauthorized, DebridError.httpError(403, _):
                clearRows()
                message = "The provider didn't allow access. Check the saved account in Settings."
            case DebridError.rateLimited:
                message = "The provider asked us to slow down. Try again shortly."
            default:
                message = "Couldn't load cloud transfers. Try again."
            }
        }
    }

    private func clearRows() {
        clearSelection()
        filter = .all
        searchQuery = ""
        identity = nil
        supportsRemoval = false
        rows = []
        nextOffset = nil
        hasLoaded = false
    }
}

struct DebridCloudTransfersView: View {
    private struct Request: Equatable {
        let id = UUID()
        let fromStart: Bool
    }
    private enum Review: Identifiable {
        case single(DebridCloudRemovalRequest)
        case batch(DebridCloudBulkRemovalRequest)

        var id: UUID {
            switch self {
            case .single(let request): request.id
            case .batch(let request): request.id
            }
        }

        var transfers: [DebridCloudTransfer] {
            switch self {
            case .single(let request): [request.transfer]
            case .batch(let request): request.transfers
            }
        }
    }

    let account: DebridCloudTransferAccount
    var accountLabel: String? = nil
    @Environment(AppState.self) private var appState
    @State private var model = DebridCloudTransfersModel()
    @State private var request = Request(fromStart: true)
    @State private var finishedRequestID: UUID?
    @State private var fileBrowser: DebridCloudFileBrowser?
    @State private var confirmation: Review?
    @State private var lists: DebridHashListModel?

    var body: some View {
        VPPageShell(title: "\(account.service.displayName) Transfers",
                    subtitle: "Transfers on your provider, separate from on-device downloads.",
                    suppressesBackgroundMaterial: true) {
            if let accountLabel {
                Text(accountLabel)
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
            }
            DebridCloudTransfersContent(model: model,
                onRefresh: { request = Request(fromStart: true) },
                onLoadMore: { request = Request(fromStart: false) },
                onBrowseFiles: { fileBrowser = model.fileBrowser(for: $0) },
                onRequestRemoval: { confirmation = model.proposedRemoval(for: $0).map(Review.single) },
                onRequestBatchRemoval: { confirmation = model.proposedBulkRemoval().map(Review.batch) },
                onOpenLists: {
                    guard let scope = model.listScope(), scope.identity.account == account else { return }
                    lists = DebridHashListModel(scope: scope)
                })
        }
        .navigationDestination(item: $fileBrowser) { browser in DebridCloudFileBrowserView(browser: browser) }
        .sheet(item: $lists) { session in
            DebridHashListView(model: session, accountLabel: accountLabel)
                .onDisappear {
                    session.invalidate()
                    if session.attemptedImport, !appState.isResettingAllData {
                        request = Request(fromStart: true)
                    }
                }
        }
        .sheet(item: $confirmation) { target in
            DebridCloudRemovalConfirmation(transfers: target.transfers, providerName: account.service.displayName,
                accountLabel: accountLabel, onCancel: { confirmation = nil }, onRemove: {
                    guard confirmation?.id == target.id, !appState.isResettingAllData else { return }
                    confirmation = nil
                    switch target {
                    case .single(let request): model.confirmRemoval(request)
                    case .batch(let request): model.confirmBulkRemoval(request)
                    }
                })
        }
        .navigationTitle("")
        .task(id: request) {
            let current = request
            guard finishedRequestID != current.id else { return }
            await load(fromStart: current.fromStart)
            guard !Task.isCancelled, request == current else { return }
            finishedRequestID = current.id
            #if DEBUG && targetEnvironment(simulator)
            if let transfer = model.rows.first, FunctionalSimulatorQA.claimCloudPlaybackReturn("browse") {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                guard request == current, !Task.isCancelled else { return }
                fileBrowser = model.fileBrowser(for: transfer)
            }
            #endif
        }
        .task(id: model.removalRequest?.id) {
            guard !appState.isResettingAllData, let removal = model.removalRequest else { return }
            let manager = appState.debridManager
            await model.performRemoval(removal) { try await manager.removeCloudTransfer($0) }
        }
        .task(id: model.bulkRemovalRequest?.id) {
            guard !appState.isResettingAllData, let removal = model.bulkRemovalRequest else { return }
            let manager = appState.debridManager
            let model = model
            await model.performBulkRemoval(removal) { row in
                try await manager.removeCloudTransfer(row, confirmBatchOwnership: {
                    try await model.requireActiveBulkRemoval(removal.id)
                })
            }
        }
        .refreshable { if lists == nil { await load(fromStart: true) } }
        .onReceive(NotificationCenter.default.publisher(for: .settingsDidChange)) { _ in
            closeLists()
            fileBrowser = nil
            confirmation = nil
            model.invalidate()
            request = Request(fromStart: true)
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            closeLists()
            fileBrowser = nil
            confirmation = nil
            model.invalidate()
        }
        .onReceive(NotificationCenter.default.publisher(for: .guestModeDidChange, object: appState)) { _ in
            closeLists()
        }
        .onDisappear {
            // Opening the files is a push, not leaving the account. Keep its
            // already delivered pages and the exact selected transfer behind it.
            if fileBrowser == nil {
                closeLists()
                model.invalidate()
                finishedRequestID = nil
            }
        }
    }

    private func closeLists() {
        lists?.invalidate()
        lists = nil
    }

    private func load(fromStart: Bool) async {
        let generation = appState.dataMutationGeneration
        await model.load(fromStart: fromStart) {
            guard !appState.isResettingAllData,
                  generation == appState.dataMutationGeneration else { throw DebridCloudTransferError.disconnected }
            let connection = try await appState.debridManager.cloudTransferConnection(for: account)
            guard !appState.isResettingAllData,
                  generation == appState.dataMutationGeneration else { throw DebridCloudTransferError.disconnected }
            return connection
        }
    }
}

struct DebridCloudRemovalConfirmation: View {
    let transfers: [DebridCloudTransfer]
    let providerName: String
    let accountLabel: String?
    let onCancel: () -> Void
    let onRemove: () -> Void

    init(transfer: DebridCloudTransfer, providerName: String, accountLabel: String?,
         onCancel: @escaping () -> Void, onRemove: @escaping () -> Void) {
        self.init(transfers: [transfer], providerName: providerName, accountLabel: accountLabel,
                  onCancel: onCancel, onRemove: onRemove)
    }

    init(transfers: [DebridCloudTransfer], providerName: String, accountLabel: String?,
         onCancel: @escaping () -> Void, onRemove: @escaping () -> Void) {
        self.transfers = transfers
        self.providerName = providerName
        self.accountLabel = accountLabel
        self.onCancel = onCancel
        self.onRemove = onRemove
    }

    var body: some View {
        VStack(spacing: 0) {
            ScrollView { details }
            Divider()
            actions
        }
        .frame(idealWidth: 500, idealHeight: 360)
    }

    var details: some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Label(transfers.count == 1 ? "Remove Cloud Transfer?" : "Remove \(transfers.count) Cloud Transfers?", systemImage: "trash")
                .font(.title2.weight(.semibold))
                .accessibilityAddTraits(.isHeader)
            Text("From \(providerName)")
                .font(VPFont.body)
                .foregroundStyle(.secondary)
            if let accountLabel {
                Text(verbatim: accountLabel)
                    .font(VPFont.caption)
                    .foregroundStyle(.secondary)
            }
            Text("Removal is permanent and may stop active streams. Files on this device stay.")
                .font(VPFont.body)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            ForEach(transfers) { transfer in
                Text(verbatim: transfer.title)
                    .font(VPFont.rowTitle)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(24)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var actions: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.snug) { buttons }
            VStack(alignment: .leading, spacing: VPSpace.snug) { buttons }
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder private var buttons: some View {
        Button("Cancel", role: .cancel, action: onCancel)
            .buttonStyle(VPButtonStyle(kind: .secondary))
        Button(transfers.count == 1 ? "Remove Transfer" : "Remove \(transfers.count) Transfers",
               role: .destructive, action: onRemove)
            .buttonStyle(VPButtonStyle(kind: .destructive))
            .disabled(transfers.isEmpty)
            .accessibilityIdentifier("debrid.cloud.confirmRemoval")
    }
}

struct DebridCloudTransfersContent: View {
    let model: DebridCloudTransfersModel
    let onRefresh: () -> Void
    let onLoadMore: () -> Void
    let onBrowseFiles: (DebridCloudTransfer) -> Void
    let onRequestRemoval: (DebridCloudTransfer) -> Void
    var onRequestBatchRemoval: () -> Void = {}
    var onOpenLists: (() -> Void)?

    var body: some View {
        VPSettingsSection(title: "Cloud Transfers", systemImage: "cloud") {
            if let message = model.message {
                SettingsNoticeBanner(notice: .warning(message))
            }
            if let notice = model.removalNotice { SettingsNoticeBanner(notice: notice) }
            if model.hasLoaded, !model.rows.isEmpty || model.isRefined {
                DebridCloudTransferBrowseBar(model: model)
            }
            if model.isSelecting {
                DebridCloudTransferSelectionBar(selectedCount: model.selectedTransferIDs.count,
                    loadedCount: model.selectableTransferCount, limit: DebridCloudTransfersModel.maximumRemovalSelection,
                    onToggleLoaded: model.toggleLoadedSelection, onCancel: model.endSelection, onReview: onRequestBatchRemoval,
                    usesFilteredScope: model.isRefined, onShare: onOpenLists, canShare: model.canShareSelection)
            } else if model.hasLoaded && !model.isRemoving {
                DebridTransferActions(canSelect: model.canBeginSelection, onSelect: model.beginSelection, onLists: onOpenLists)
                    .disabled(model.isLoading)
            }
            if model.visibleRows.isEmpty, model.hasLoaded, model.message == nil, !model.isRemoving, !model.isLoading {
                if model.isRefined {
                    ContentUnavailableView("No Matching Transfers", systemImage: "magnifyingglass",
                        description: Text(noMatchesDetail))
                } else if model.removalNotice == nil {
                    ContentUnavailableView("No Cloud Transfers", systemImage: "cloud",
                        description: Text("Your provider returned an empty transfer list."))
                }
            } else if !model.visibleRows.isEmpty {
                LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                    ForEach(model.visibleRows) { transfer in
                        DebridCloudTransferRow(transfer: transfer, onBrowseFiles: { onBrowseFiles(transfer) },
                            onRequestRemoval: model.supportsRemoval && transfer.hash != nil
                                ? { onRequestRemoval(transfer) } : nil,
                            isBusy: model.isLoading || model.isRemoving,
                            isSelecting: model.isSelecting,
                            isSelected: model.selectedTransferIDs.contains(transfer.id),
                            canSelectMore: model.selectedTransferIDs.count < DebridCloudTransfersModel.maximumRemovalSelection,
                            onSelect: { model.toggleSelection(for: transfer) },
                            isPossibleDuplicate: model.possibleDuplicateIDs.contains(transfer.id))
                    }
                }
            }
            if let batch = model.bulkRemovalRequest {
                InlineLoadingStatusView(title: "Removing transfer \(min(model.bulkRemovalCount + 1, batch.transfers.count)) of \(batch.transfers.count)…")
            } else if model.isRemoving {
                InlineLoadingStatusView(title: "Removing cloud transfer…")
            } else if model.isLoading || (!model.hasLoaded && model.message == nil && model.removalNotice == nil) {
                InlineLoadingStatusView(title: model.rows.isEmpty ? "Loading cloud transfers…" : "Checking cloud transfers…")
            }
            if !model.isSelecting {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.snug) { actions }
                    VStack(alignment: .leading, spacing: VPSpace.snug) { actions }
                }
            }
        }
    }

    private var noMatchesDetail: String {
        guard model.nextOffset != nil else {
            return "No matches in the loaded transfers. Try a different filter or title."
        }
        return model.isSelecting
            ? "Try a different filter, or finish selecting to load more transfers."
            : "No matches yet. Load more transfers to check the next page."
    }

    @ViewBuilder private var actions: some View {
        if model.nextOffset != nil {
            Button("Load More", systemImage: "plus.circle", action: onLoadMore)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(model.isLoading || model.isRemoving)
                .accessibilityIdentifier("debrid.cloud.more")
        }
        Button(model.hasLoaded || model.message == nil ? "Refresh" : "Try Again",
               systemImage: "arrow.clockwise", action: onRefresh)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(model.isLoading || model.isRemoving)
            .accessibilityIdentifier("debrid.cloud.refresh")
    }
}

struct DebridTransferActions: View {
    let canSelect: Bool
    let onSelect: () -> Void
    let onLists: (() -> Void)?

    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) { buttons }.fixedSize(horizontal: true, vertical: false)
            VStack(alignment: .leading, spacing: VPSpace.tight) { buttons }
        }
        .buttonStyle(VPButtonStyle(kind: .secondary))
    }

    @ViewBuilder private var buttons: some View {
        if canSelect {
            Button("Select Transfers", systemImage: "checkmark.circle", action: onSelect)
                .accessibilityIdentifier("debrid.cloud.selectTransfers")
        }
        if let onLists {
            Button("Transfer Lists", systemImage: "arrow.up.arrow.down", action: onLists)
                .accessibilityHint("Import, copy or make a YAWF Stream transfer list.")
                .accessibilityIdentifier("debrid.cloud.lists")
        }
    }
}

private struct DebridCloudTransferBrowseBar: View {
    let model: DebridCloudTransfersModel

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            HStack(spacing: VPSpace.tight) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search loaded transfers", text: Binding(get: { model.searchQuery }, set: model.applySearch))
                    .textFieldStyle(.plain)
                    .accessibilityLabel("Search loaded transfers by title")
                    .accessibilityIdentifier("debrid.cloud.search")
                if !model.searchQuery.isEmpty {
                    Button("Clear Search", systemImage: "xmark.circle.fill") { model.applySearch("") }
                        .labelStyle(.iconOnly)
                        .buttonStyle(.plain)
                        .frame(minWidth: VPSpace.minTapTarget, minHeight: VPSpace.minTapTarget)
                }
            }
            .padding(.horizontal, VPSpace.tight)
            .frame(minHeight: VPSpace.minTapTarget)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: VPRadius.control))
            DebridCloudTransferFilterControl(filter: model.filter, matchedCount: model.visibleRows.count,
                loadedCount: model.rows.count, isRefined: model.isRefined, onFilter: model.applyFilter)
        }
        .disabled(model.isRemoving)
    }
}

struct DebridCloudTransferFilterControl: View {
    typealias Filter = DebridCloudTransferRefinement.Filter
    let filter: Filter
    let matchedCount: Int
    let loadedCount: Int
    let isRefined: Bool
    let onFilter: (Filter) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.tight) { choices }.fixedSize(horizontal: true, vertical: false)
                VStack(alignment: .leading, spacing: VPSpace.tight) { choices }
            }
            if isRefined {
                Text("\(matchedCount) of \(loadedCount) loaded transfers")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("debrid.cloud.matchCount")
            }
            if let explanation {
                Text(explanation).font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var explanation: String? {
        switch filter {
        case .all: nil
        case .ready: "Ready transfers are finished and can open View Video Files."
        case .duplicates: "Matches among loaded transfers. Review copies before removing anything."
        }
    }

    @ViewBuilder private var choices: some View {
        ForEach(Filter.allCases) { choice in
            Button(choice.label, action: { onFilter(choice) })
                .buttonStyle(VPButtonStyle(kind: filter == choice ? .selected : .secondary))
                .accessibilityAddTraits(filter == choice ? .isSelected : [])
                .accessibilityIdentifier("debrid.cloud.filter.\(choice.rawValue)")
        }
    }
}

struct DebridCloudTransferSelectionBar: View {
    let selectedCount: Int
    let loadedCount: Int
    let limit: Int
    let onToggleLoaded: () -> Void
    let onCancel: () -> Void
    let onReview: () -> Void
    var usesFilteredScope = false
    var onShare: (() -> Void)?
    var canShare = true

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("\(selectedCount) selected")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if loadedCount > limit {
                Text("Select up to \(limit) transfers at a time.").font(.caption).foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) { actions }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    @ViewBuilder private var actions: some View {
        if let onShare {
            Button("Share Selected", systemImage: "square.and.arrow.up", action: onShare)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(selectedCount == 0 || !canShare)
                .accessibilityIdentifier("debrid.cloud.shareSelection")
        }
        Button("Review Removal", action: onReview)
            .buttonStyle(VPButtonStyle(kind: .secondary))
            .disabled(selectedCount == 0)
            .accessibilityIdentifier("debrid.cloud.reviewSelection")
        if loadedCount > 0, loadedCount <= limit {
            Button(selectedCount == loadedCount ? "Clear Selection" : (usesFilteredScope ? "Select Matches" : "Select Loaded"),
                   action: onToggleLoaded)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityIdentifier("debrid.cloud.selectLoaded")
        }
        Button("Done Selecting", action: onCancel)
            .buttonStyle(VPButtonStyle(kind: .tertiary))
    }
}

private struct DebridCloudTransferRow: View {
    let transfer: DebridCloudTransfer
    let onBrowseFiles: () -> Void
    let onRequestRemoval: (() -> Void)?
    let isBusy: Bool
    var isSelecting = false
    var isSelected = false
    var canSelectMore = true
    var onSelect: () -> Void = {}
    var isPossibleDuplicate = false

    var body: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            if isSelecting {
                if transfer.hash != nil {
                    Button(action: onSelect) {
                        Label(transfer.title, systemImage: isSelected ? "checkmark.circle.fill" : "circle")
                            .font(VPFont.rowTitle)
                            .fixedSize(horizontal: false, vertical: true)
                            .frame(maxWidth: .infinity, minHeight: VPSpace.minTapTarget, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .disabled(isBusy || (!isSelected && !canSelectMore))
                    .accessibilityAddTraits(isSelected ? .isSelected : [])
                    .accessibilityIdentifier("debrid.cloud.select.\(transfer.id)")
                } else {
                    titleText
                    Text("Not available for removal").font(.caption).foregroundStyle(.secondary)
                }
            } else {
                titleText
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: VPSpace.snug) { metadata }
                VStack(alignment: .leading, spacing: VPSpace.tight) { metadata }
            }
            if isPossibleDuplicate {
                Label("Possible duplicate", systemImage: "square.on.square")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
            if transfer.status == .downloading, let progress = transfer.progress {
                ProgressView(value: progress) { Text("Download progress") }
                    .labelsHidden()
                    .accessibilityValue(progress.formatted(.percent.precision(.fractionLength(0))))
            }
            if !isSelecting && (transfer.canBrowseVideoFiles || onRequestRemoval != nil) {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.snug) { actions }
                    VStack(alignment: .leading, spacing: VPSpace.snug) { actions }
                }
                .disabled(isBusy)
            }
        }
        .padding(.vertical, VPSpace.tight)
        .frame(maxWidth: .infinity, alignment: .leading)
        .vpSettingsRowDivider()
    }

    private var titleText: some View {
        Text(transfer.title)
            .font(VPFont.rowTitle)
            .foregroundStyle(VPColor.textPrimary)
            .lineLimit(3)
    }

    @ViewBuilder private var actions: some View {
        if transfer.canBrowseVideoFiles {
            Button("View Video Files", systemImage: "film", action: onBrowseFiles)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityHint("Lists the finished videos in this transfer.")
                .accessibilityIdentifier("debrid.cloud.files.\(transfer.id)")
        }
        if let onRequestRemoval {
            Button("Remove…", systemImage: "trash", action: onRequestRemoval)
                .buttonStyle(VPButtonStyle(kind: .tertiary))
                .accessibilityLabel("Remove \(transfer.title) from cloud")
                .accessibilityHint("Opens a confirmation before changing your provider account.")
                .accessibilityIdentifier("debrid.cloud.remove.\(transfer.id)")
        }
    }

    @ViewBuilder private var metadata: some View {
        Label(statusText, systemImage: statusIcon)
            .font(VPFont.captionEmph)
            .foregroundStyle(transfer.status == .needsAttention ? VPColor.warning : VPColor.textSecondary)
            .fixedSize(horizontal: true, vertical: false)
        if let size = transfer.sizeBytes {
            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
        }
    }

    private var statusText: String {
        switch transfer.status {
        case .finished: "Finished"
        case .downloading:
            transfer.progress.map { "Downloading · " + $0.formatted(.percent.precision(.fractionLength(0))) } ?? "Downloading"
        case .preparing: "Preparing"
        case .queued: "Queued"
        case .paused: "Paused"
        case .needsAttention: "Needs attention"
        case .unknown: "Status unavailable"
        }
    }

    private var statusIcon: String {
        switch transfer.status {
        case .finished: "checkmark.circle"
        case .downloading: "arrow.down.circle"
        case .preparing, .queued: "clock"
        case .paused: "pause.circle"
        case .needsAttention: "exclamationmark.triangle"
        case .unknown: "questionmark.circle"
        }
    }
}
