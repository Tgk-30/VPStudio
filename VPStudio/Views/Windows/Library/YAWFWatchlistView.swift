import Combine
import SwiftUI

struct YAWFWatchlistView: View {
    @Environment(AppState.self) private var appState
    @State private var list: YAWFWatchlist?
    @State private var failure: String?
    @State private var notice: String?
    @State private var browse = YAWFWatchlist.BrowseContext()
    @State private var activity = YAWFWatchlist.ActivityWorkspace()
    @State private var resumeSheet: ResumeSheet?
    @State private var request: UUID?
    @State private var isVisible = false
    @State private var deviceTitles: [MediaPreview]?
    @State private var isChoosingTitle = false
    @State private var deviceSearch = ""
    @State private var deviceReadFailed = false
    @VPConfirmation private var proposal: Proposal?
    @State private var editTask: Task<Void, Never>?
    @State private var detail: MediaPreview?

    private struct ResumeSheet: Identifiable {
        let id = UUID()
        let watchlistRequest: UUID
        let activityRequest: UUID
        let titleID: String
        let selection: YAWFExactSearchResume
    }

    private struct Proposal {
        let edit: YAWFWatchlist.Edit
        let title: String
        let snapshot: YAWFWatchlist
        var removesEntry: Bool { if case .remove = edit { true } else { false } }
    }

    var body: some View {
        let target = browse.scrollTarget
        ScrollViewReader { proxy in
            VPPageShell(title: "YAWF Watchlist",
                        subtitle: "Saved to your YAWF viewing profile, separate from the Watchlist on this device.",
                        suppressesBackgroundMaterial: true) {
                pageContent
            }
            .task(id: target) {
                guard let target else { return }
                await Task.yield()
                guard !Task.isCancelled, isVisible, browse.takeScrollTarget(target) else { return }
                var transaction = Transaction(animation: nil)
                transaction.disablesAnimations = true
                withTransaction(transaction) { proxy.scrollTo(target.id, anchor: .top) }
            }
        }
        .navigationTitle("")
        .toolbar {
            #if os(macOS)
            ToolbarItem(placement: .navigation) { back }
            #else
            ToolbarItem(placement: .topBarLeading) { back }
            #endif
        }
        #if !os(macOS)
        .navigationBarBackButtonHidden()
        .modifier(VPBackGesture { dismiss in dismiss() })
        .navigationBarTitleDisplayMode(.inline)
        .toolbar(.visible, for: .navigationBar)
        #endif
        .opensTitle($detail, appState.openTitle(detail, at: .watchlist))
        .task(id: request) { if let request { await load(request) } }
        .task(id: activity.request) { if let id = activity.request { await loadActivity(id) } }
        .task(id: isChoosingTitle) { if isChoosingTitle { await loadDeviceTitles() } }
        .sheet(item: $resumeSheet) { sheet in
            NavigationStack {
                YAWFViewingHistoryView(searchResume: sheet.selection, ownsSearchResume: {
                    ownsResume(sheet)
                }, refreshSearchResume: {
                    if ownsResume(sheet) { refreshActivity() }
                }, resumeBackTitle: "Back to Watchlist")
            }
        }
        .onAppear { isVisible = true; reload() }
        .onDisappear {
            isVisible = false
            if detail == nil && appState.activePlayerSession == nil { browse = .init() }
            retire()
        }
        .onReceive(NotificationCenter.default.publisher(for: .yawfCatalogConnectionDidChange)) { _ in changeProfile() }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in changeProfile() }
        .onReceive(NotificationCenter.default.publisher(for: .recentSearchPrivacyDidChange)) { notification in
            if (notification.object as? SettingsManager) === appState.settingsManager { refreshActivity() }
        }
        .onChange(of: appState.isResettingAllData) { _, _ in changeProfile() }
        .onChange(of: appState.isSwitchingYAWFViewingProfile) { _, _ in changeProfile() }
        .onChange(of: appState.yawfHistoryProgressFeedback) { _, feedback in
            if feedback == .saved || feedback == .conflict { refreshActivity() }
        }
        .vpConfirmationReplay($proposal, dialog: true)
        .confirmationDialog(proposal?.removesEntry == true ? "Remove saved title?" : "Copy saved title?",
            isPresented: $proposal.presentation, titleVisibility: .visible, presenting: proposal) { plan in
                Button(plan.removesEntry ? "Remove from Server Watchlist" : "Copy to Server Watchlist",
                    role: plan.removesEntry ? .destructive : nil) { apply(plan) }
                Button("Cancel", role: .cancel) {}
            } message: { plan in
                Text("“\(plan.title)” · \(plan.snapshot.identity.displayName). The Watchlist on this device won’t change.")
            }
    }

    @ViewBuilder
    private var pageContent: some View {
        if let notice { Text(notice).font(VPFont.body) }
        if isChoosingTitle, list != nil {
            Button("Back to Server Watchlist", systemImage: "chevron.backward") { isChoosingTitle = false }
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .disabled(editTask != nil)
            if editTask != nil { ProgressView("Confirming the server change…") }
            devicePicker
        } else if let list {
            YAWFWatchlistContent(list: list, search: $browse.search, working: editTask != nil, activity: activity,
                onReload: { reload() }, onChooseTitle: { deviceSearch = ""; isChoosingTitle = true },
                onOpen: open, onRemove: { offer(.remove($0), title: $0.title) },
                onResume: openResume, onRetryActivity: refreshActivity)
        } else if let failure {
            ContentUnavailableView {
                Label("Server Watchlist unavailable", systemImage: "bookmark.slash")
            } description: {
                Text(failure)
            } actions: {
                Button("Reload Watchlist", systemImage: "arrow.clockwise") { reload() }
            }
        } else {
            ProgressView("Checking the current server profile…")
        }
    }

    private var back: some View {
        VPDismissButton { dismiss in dismiss() } label: {
            Label("Back to Library", systemImage: "chevron.backward")
        }
            .buttonStyle(VPBarButtonStyle())
            .modifier(VPBackShortcut { dismiss in dismiss() })
            .accessibilityIdentifier("library.yawfWatchlist.back")
    }

    private var devicePicker: some View {
        VPSettingsSection(title: "Copy From This Device", systemImage: "arrow.up.forward.square",
            footnote: "Only the title you confirm is copied. Your folders and on-device list stay unchanged.") {
            if let deviceTitles {
                if deviceTitles.isEmpty {
                    Text("No titles with a known movie or series ID in your on-device Watchlist.")
                        .foregroundStyle(VPColor.textSecondary)
                } else {
                    TextField("Find a title on this device", text: $deviceSearch, prompt: .fieldPrompt("Find a title on this device")).autocorrectionDisabled().vpSettingsFieldSurface()
                }
                let query = LibraryTextFilter.Query(deviceSearch)
                let matches = deviceTitles.filter { query.matches($0) }
                if !deviceTitles.isEmpty && matches.isEmpty {
                    Text("No matching titles").foregroundStyle(VPColor.textSecondary)
                }
                LazyVStack(alignment: .leading, spacing: VPSpace.snug) {
                    ForEach(matches) { item in
                        Button {
                            offer(.add(item), title: item.title)
                        } label: {
                            Label(item.title, systemImage: "plus.circle")
                                .fixedSize(horizontal: false, vertical: true)
                        }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(editTask != nil)
                    }
                }
            } else if deviceReadFailed {
                Text("Couldn’t open the Watchlist on this device. Close this section and try again.")
                    .foregroundStyle(VPColor.textSecondary)
            } else {
                ProgressView("Reading on-device titles…")
            }
        }
    }

    private func open(_ row: YAWFWatchlist.Entry) {
        guard let request, owns(request), detail == nil, editTask == nil, let list, list.entries.contains(row),
              let preview = row.preview, browse.opened(row.id, in: list) else { return }
        appState.relatedTitleNavigation.reset(.library)
        detail = preview
    }

    private func openResume(_ row: YAWFWatchlist.Entry, selection: YAWFExactSearchResume) {
        guard let request, owns(request), detail == nil, resumeSheet == nil, editTask == nil, !isChoosingTitle,
              appState.activePlayerSession == nil, let list, list.canEdit, list.entries.contains(row),
              let activityID = activity.request, activity.rows[row.id]?.resumeSelection == selection,
              browse.opened(row.id, in: list) else { return }
        resumeSheet = .init(watchlistRequest: request, activityRequest: activityID, titleID: row.id, selection: selection)
    }

    private func ownsResume(_ sheet: ResumeSheet) -> Bool {
        resumeSheet?.id == sheet.id && owns(sheet.watchlistRequest)
            && activity.request == sheet.activityRequest && activity.rows[sheet.titleID]?.resumeSelection == sheet.selection
    }

    private func offer(_ edit: YAWFWatchlist.Edit, title: String) {
        guard let list, list.canEdit, editTask == nil, let request, owns(request) else { return }
        proposal = .init(edit: edit, title: title, snapshot: list)
    }

    private func apply(_ plan: Proposal) {
        guard let request, owns(request), list == plan.snapshot, editTask == nil else { return }
        notice = nil
        proposal = nil
        editTask = Task { @MainActor in
            defer { if self.request == request { editTask = nil } }
            do {
                let updated = try await appState.yawfStreamClient.editServerWatchlist(plan.edit, from: plan.snapshot)
                guard owns(request) else { return }
                list = updated
                refreshActivity()
                notice = plan.removesEntry ? "Removed from the server Watchlist." : "Saved in the server Watchlist."
                isChoosingTitle = false
            } catch {
                guard owns(request) else { return }
                if let issue = error as? YAWFWatchlistError, issue == .unsupportedTitle {
                    notice = issue.localizedDescription
                } else {
                    // After an uncertain remote write don't let a stale row
                    // re-offer the same destructive action.
                    list = nil
                    refreshActivity()
                    isChoosingTitle = false
                    failure = (error as? YAWFWatchlistError)?.localizedDescription
                        ?? YAWFWatchlistError.changed.localizedDescription
                }
            }
        }
    }

    private func load(_ id: UUID) async {
        guard owns(id) else { return }
        do {
            let value = try await appState.yawfStreamClient.serverWatchlist()
            guard owns(id) else { return }
            browse.received(value)
            list = value
            refreshActivity()
        } catch {
            guard owns(id) else { return }
            failure = (error as? YAWFCatalogError)?.localizedDescription ?? YAWFWatchlistError.unavailable.localizedDescription
        }
    }

    private func refreshActivity() {
        resumeSheet = nil
        activity.reset(read: isVisible && list?.canEdit == true && list?.entries.contains { $0.preview != nil } == true)
    }

    private func loadActivity(_ id: UUID) async {
        guard let request, owns(request), activity.request == id, let list else { return }
        do {
            let rows = try await appState.yawfStreamClient.serverWatchlistActivity(for: list)
            guard owns(request), activity.request == id else { return }
            activity.received(rows, for: id)
        } catch {
            guard owns(request), activity.request == id else { return }
            let connection = error as? YAWFCatalogError
            if connection == .connectionChanged || connection == .sessionExpired
                || (error as? YAWFWatchlistError) == .changed {
                // The optional reading can discover that the underlying
                // title list no longer belongs to the current viewer.
                browse = .init()
                retire()
                failure = connection?.localizedDescription ?? YAWFWatchlistError.changed.localizedDescription
            } else {
                activity.unavailable(for: id)
            }
        }
    }

    private func loadDeviceTitles() async {
        guard let request, owns(request) else { return }
        deviceReadFailed = false
        deviceTitles = nil
        do {
            let entries = try await appState.database.fetchLibraryEntries(listType: .watchlist)
            var seen = Set<String>()
            let ordered = entries.map(\.mediaId).filter { seen.insert($0).inserted }
            let items = try await appState.database.fetchMediaItemsResolvingAliases(ids: ordered)
            guard owns(request), isChoosingTitle else { return }
            seen.removeAll()
            deviceTitles = ordered.compactMap { id in
                guard let item = items[id], seen.insert(item.id).inserted else { return nil }
                let preview = MediaPreview(id: item.id, type: item.type, title: item.title, year: item.year,
                                           tmdbId: item.tmdbId, catalogOriginalTitle: item.catalogOriginalTitle)
                return YAWFWatchlist.catalogID(preview) == nil ? nil : preview
            }
        } catch {
            guard owns(request) else { return }
            deviceReadFailed = true
        }
    }

    private func owns(_ id: UUID) -> Bool {
        !Task.isCancelled && request == id && isVisible
            && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile
    }

    private func changeProfile() {
        browse = .init()
        detail = nil
        reload()
    }

    private func reload() {
        retire()
        if isVisible && !appState.isResettingAllData && !appState.isSwitchingYAWFViewingProfile { request = UUID() }
    }

    private func retire() {
        request = nil
        browse.cancelScroll()
        activity.reset(read: false)
        resumeSheet = nil
        editTask?.cancel()
        editTask = nil
        list = nil
        failure = nil
        notice = nil
        proposal = nil
        isChoosingTitle = false
        deviceTitles = nil
    }
}

struct YAWFWatchlistContent: View {
    let list: YAWFWatchlist
    @Binding var search: String
    let working: Bool
    let activity: YAWFWatchlist.ActivityWorkspace
    let onReload: () -> Void
    let onChooseTitle: () -> Void
    let onOpen: (YAWFWatchlist.Entry) -> Void
    let onRemove: (YAWFWatchlist.Entry) -> Void
    let onResume: (YAWFWatchlist.Entry, YAWFExactSearchResume) -> Void
    let onRetryActivity: () -> Void
    @State private var isManaging = false

    var body: some View {
        let rows = list.matching(search)
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            Label("\(list.identity.displayName) · \(list.serverName)", systemImage: "person.crop.circle")
                .font(VPFont.rowTitle)
                .fixedSize(horizontal: false, vertical: true)
            YAWFWatchlistActions(canEdit: list.canEdit, hasTitles: !list.entries.isEmpty, isManaging: $isManaging,
                                 onReload: onReload, onChooseTitle: onChooseTitle)
            .disabled(working)
            if working { ProgressView("Confirming the server change…") }
            if !list.canEdit {
                Text("This session can view the list but can’t change it or open titles here.")
                    .foregroundStyle(VPColor.textSecondary)
            }
            if activity.failed {
                FlowLayout(spacing: VPSpace.tight) {
                    Text("Watch progress unavailable").foregroundStyle(VPColor.textSecondary)
                    Button("Retry Progress", systemImage: "arrow.clockwise", action: onRetryActivity)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(working)
                }
            }
            if !list.entries.isEmpty {
                TextField("Search server Watchlist", text: $search, prompt: .fieldPrompt("Search server Watchlist"))
                    .autocorrectionDisabled()
                    .vpSettingsFieldSurface()
            }
            if rows.isEmpty {
                ContentUnavailableView {
                    Label(list.entries.isEmpty ? "No titles saved on this server profile" : "No matching titles",
                        systemImage: "bookmark")
                } description: {
                    Text(list.entries.isEmpty ? "Titles saved in YAWF Stream appear here." : "Try searching for a different title.")
                } actions: {
                    if !list.entries.isEmpty { Button("Clear Search") { search = "" } }
                }
            } else {
                YAWFWatchlistPosterGrid(rows: rows, canEdit: list.canEdit, isManaging: isManaging,
                                       working: working, activity: activity.rows, onOpen: onOpen, onRemove: onRemove,
                                       onResume: onResume)
            }
        }
    }
}

struct YAWFWatchlistActions: View {
    let canEdit: Bool
    let hasTitles: Bool
    @Binding var isManaging: Bool
    let onReload: () -> Void
    let onChooseTitle: () -> Void

    var body: some View {
        FlowLayout(spacing: VPSpace.tight) {
            if canEdit {
                Button("Copy a Title", systemImage: "square.and.arrow.up", action: onChooseTitle)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityLabel("Copy a title from this device")
                if hasTitles {
                    Button(isManaging ? "Done" : "Manage", systemImage: isManaging ? "checkmark" : "slider.horizontal.3") {
                        isManaging.toggle()
                    }
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityHint(isManaging ? "Hides removal actions" : "Shows removal actions for saved titles")
                }
            }
            Button("Reload", systemImage: "arrow.clockwise", action: onReload)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel("Reload Watchlist")
        }
    }
}

struct YAWFWatchlistPosterGrid: View {
    let rows: [YAWFWatchlist.Entry]
    let canEdit: Bool
    let isManaging: Bool
    let working: Bool
    var activity: [String: YAWFWatchlist.Activity] = [:]
    let onOpen: (YAWFWatchlist.Entry) -> Void
    let onRemove: (YAWFWatchlist.Entry) -> Void
    var onResume: (YAWFWatchlist.Entry, YAWFExactSearchResume) -> Void = { _, _ in }
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        let preferences = VPAppearanceStore.shared.preferences
        let width = preferences.posterSize.width(accessibilitySize: dynamicTypeSize.isAccessibilitySize)
        let spacing = LibraryGridPolicy.gridSpacing(density: preferences.density)
        let columns = [GridItem(.adaptive(minimum: width + 10), spacing: spacing, alignment: .topLeading)]
        LazyVGrid(columns: columns, alignment: .leading, spacing: spacing) {
            ForEach(rows) { row in
                let showsActivity = canEdit && !isManaging && row.preview != nil
                let status = showsActivity ? activity[row.id] : nil
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    poster(for: row, width: width, progress: status?.resumeSelection?.entry.progressFraction)
                    YAWFWatchlistActivityFooter(row: row, activity: status, reservesActionSpace: showsActivity) { selection in
                        onResume(row, selection)
                    }
                    .disabled(working)
                    if canEdit, isManaging, row.canRemove {
                        Button("Remove…", systemImage: "bookmark.slash") { onRemove(row) }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityLabel("Remove \(row.title) from server Watchlist")
                            .disabled(working)
                    }
                }
                .id(row.id)
            }
        }
    }

    @ViewBuilder
    private func poster(for row: YAWFWatchlist.Entry, width: CGFloat, progress: Double?) -> some View {
        if let preview = row.preview {
            if canEdit {
                Button { onOpen(row) } label: {
                    MediaCardView(item: preview, progressPercent: progress, posterWidth: width)
                }
                    .buttonStyle(.plain)
                    .accessibilityHint("Opens details")
                    .disabled(working)
            } else {
                MediaCardView(item: preview, posterWidth: width)
            }
        } else {
            VPCard(padding: VPSpace.normal) {
                VStack(alignment: .leading, spacing: VPSpace.snug) {
                    Image(systemName: "bookmark").accessibilityHidden(true)
                    Text("Details unavailable")
                        .font(VPFont.body)
                        .fixedSize(horizontal: false, vertical: true)
                        .accessibilityLabel(row.title)
                }
                .foregroundStyle(VPColor.textSecondary)
            }
            .frame(width: width)
        }
    }
}

struct YAWFWatchlistActivityFooter: View {
    let row: YAWFWatchlist.Entry
    let activity: YAWFWatchlist.Activity?
    let reservesActionSpace: Bool
    let onResume: (YAWFExactSearchResume) -> Void
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize

    var body: some View {
        content
            // An optional history response should not move the poster rows
            // that are already on screen.
            .frame(minHeight: reservesActionSpace ? (dynamicTypeSize.isAccessibilitySize ? 94 : VPSpace.minTapTarget) : 0,
                   alignment: .topLeading)
    }

    @ViewBuilder private var content: some View {
        switch activity {
        case .resume(let selection):
            let episode = selection.entry.coordinate.map { "S\($0.season) · E\($0.episode)" }
            Button { onResume(selection) } label: {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    Label("Resume", systemImage: "play.fill")
                    if let episode { Text(episode).font(VPFont.captionEmph) }
                }
                .padding(.vertical, VPSpace.micro)
                .fixedSize(horizontal: false, vertical: true)
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .accessibilityLabel("Resume \(row.title)")
            .accessibilityValue([episode, selection.entry.status].compactMap { $0 }.joined(separator: ", "))
            .accessibilityHint("Check instant sources for this saved position")
            .accessibilityIdentifier("library.yawfWatchlist.resume.\(row.id)")
        case .watched(let episode):
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Label(episode == nil ? "Watched" : "Episode watched", systemImage: "checkmark.circle.fill")
                if let episode { Text("S\(episode.season) · E\(episode.episode)") }
            }
            .font(VPFont.captionEmph)
            .foregroundStyle(VPColor.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
        case nil:
            Text("Saved \(row.addedAt, format: .dateTime.month(.abbreviated).day().year())")
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
