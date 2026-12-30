#if os(visionOS)
import SwiftUI
import UniformTypeIdentifiers

/// Library supplies the navigation stack and the same player presentation
/// environment as Downloads. Browsing itself never starts a player.
struct MediaSourcesView: View {
    @Environment(AppState.self) private var appState
    private var presentPlayerWindow = PlayerWindowPresentation()
    @State private var browser: SourceBrowser?
    @State private var sources = [MediaSource]()
    @State private var selected: MediaSource?
    @State private var folders = [SourceItem]()
    @State private var listing: SourceListing?
    @State private var visible = SourceListing.pageSize
    @State private var watched = Set<String>()
    @State private var markRevision = UUID()
    @State private var order = SourceListing.Order.name
    @State private var videosOnly = true
    @State private var chooseFile = false
    @State private var chooseFolder = false
    @State private var configureServer = false
    @VPConfirmation private var pendingForget: MediaSource?
    @State private var work: Task<Void, Never>?
    @State private var ticket = UUID()
    @State private var message: String?
    /// What Retry does: the step that failed or was cancelled.
    @State private var unfinished: (@MainActor (SourceBrowser) async throws -> Void)?

    #if DEBUG
    /// Tests only: how often this page was built, opened or not.
    @MainActor static var timesBuilt = 0
    #endif

    init() {
        #if DEBUG
        Self.timesBuilt &+= 1
        #endif
    }

    var body: some View {
        List {
            if let selected {
                Section {
                    Button { goBack() } label: {
                        Label(folders.dropLast().last?.name ?? (folders.isEmpty ? "Sources" : selected.name),
                              systemImage: "chevron.backward")
                    }
                    if selected.kind != .file { options }
                }
                status
                if work == nil {
                    SourceAccountAction(source: selected, hasError: message != nil) { configureServer = true }
                }
                if let listing { rows(listing, source: selected) }
            } else {
                Section {
                    Button { chooseFolder = true } label: { Label("Add Folder", systemImage: "folder.badge.plus") }
                    Button { chooseFile = true } label: { Label("Open File", systemImage: "doc.badge.plus") }
                    Button { configureServer = true } label: { Label("Add Server", systemImage: "server.rack") }
                } header: {
                    Text("Add a location")
                } footer: {
                    Text("Choose Add Server for WebDAV, Google Drive, Dropbox or OneDrive. For locations already in Files, choose Add Folder, then Browse → Locations.")
                }
                status
                if !sources.isEmpty {
                    Section("Saved locations") {
                        ForEach(sources) { source in
                            HStack {
                                Button {
                                    selected = source
                                    reload(refresh: true, playSingleFile: true)
                                } label: {
                                    Label(source.name, systemImage: source.address != nil ? "server.rack" :
                                            (source.kind == .folder ? "folder" : "film"))
                                        .lineLimit(2)
                                }
                                .disabled(work != nil)
                                Spacer()
                                Button("Forget", role: .destructive) { pendingForget = source }
                                    .buttonStyle(.borderless)
                                    .disabled(work != nil)
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle(folders.last?.name ?? selected?.name ?? "Sources")
        .fileImporter(isPresented: $chooseFolder, allowedContentTypes: [.folder], onCompletion: picked)
        .fileImporter(isPresented: $chooseFile, allowedContentTypes: [.data], onCompletion: picked)
        .sheet(isPresented: $configureServer) {
            if let browser {
                SourceServerForm(browser: browser, source: selected) { source in
                    selected = source
                    folders = []
                    reload()
                }
            }
        }
        .vpConfirmationReplay($pendingForget, dialog: true)
        .confirmationDialog("Forget this location?", isPresented: $pendingForget.presentation, presenting: pendingForget) { source in
            Button("Forget", role: .destructive) {
                perform { browser in
                    try await browser.store.forget(source)
                    try Task.checkCancellation()
                    sources.removeAll { $0.id == source.id }
                }
            }
        } message: { _ in Text("Removes access from VPStudio. Your files won’t be deleted.") }
        .onAppear {
            if browser == nil {
                browser = SourceBrowser(store: MediaSourceStore(database: appState.database, secrets: appState.secretStore,
                    gate: appState.dataMutationGate, generation: appState.dataMutationGeneration))
            }
            reload(refresh: true, keepsRows: true)
        }
        .onDisappear { cancel() }
        .task(id: markRevision) {
            let revision = markRevision
            guard let browser, let selected, let listing else { return }
            let marks = try? await browser.watched(selected, listing: listing, visible: visible)
            guard !Task.isCancelled, revision == markRevision else { return }
            watched = marks ?? []
        }
        .onReceive(NotificationCenter.default.publisher(for: .guestModeDidChange, object: appState)) { _ in
            watched = []
            markRevision = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .watchHistoryDidChange)) { _ in
            markRevision = UUID()
        }
        .onReceive(NotificationCenter.default.publisher(for: .appWillResetAllData)) { _ in
            cancel()
            sources = []
            folders = []
            selected = nil
            listing = nil
            markRevision = UUID()
            watched = []
            configureServer = false
            browser = nil
            unfinished = nil
        }
    }

    private var options: some View {
        HStack {
            Picker("Order", selection: $order) {
                ForEach(SourceListing.Order.allCases, id: \.self) { Text($0.rawValue) }
            }
            .onChange(of: order) { reload() }
            Toggle("Videos only", isOn: $videosOnly)
                .onChange(of: videosOnly) { reload() }
            Button { reload(refresh: true, keepsRows: true) } label: { Label("Refresh", systemImage: "arrow.clockwise") }
        }
        .disabled(work != nil)
    }

    @ViewBuilder private var status: some View {
        if work != nil {
            HStack {
                ProgressView()
                Spacer()
                Button("Cancel") {
                    cancel()
                    // Without rows to go back to, the page would be blank.
                    if selected != nil, listing == nil { message = "Loading was cancelled." }
                }
            }
        } else if let message {
            Section {
                Text(message)
                Button("Retry") { retry() }
            }
        }
    }

    @ViewBuilder private func rows(_ listing: SourceListing, source: MediaSource) -> some View {
        Section {
            if listing.items.isEmpty {
                Text(videosOnly ? "No videos or folders here. Turn off Videos only to see other files." : "This folder is empty.")
                    .foregroundStyle(.secondary)
            }
            ForEach(listing.items.prefix(visible)) { item in
                Button {
                    if item.isFolder {
                        folders.append(item)
                        reload(refresh: true)
                    } else {
                        perform(retrying: { try await reopen(item, source: source, browser: $0) }) {
                            try await play(item, source: source, browser: $0)
                        }
                    }
                } label: {
                    HStack {
                        Label(item.name, systemImage: item.isFolder ? "folder" : (item.playable ? "play.circle" : "doc"))
                            .lineLimit(2)
                        Spacer()
                        if watched.contains(item.id) { Label("Watched", systemImage: "checkmark.circle") }
                        if let size = item.size, !item.isFolder {
                            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                                .foregroundStyle(.secondary)
                        }
                    }
                }
                .disabled(work != nil || !(item.isFolder || item.playable))
            }
            if listing.items.count > visible {
                Button("Show More") {
                    visible += SourceListing.pageSize
                    markRevision = UUID()
                }
            } else if let offset = listing.nextOffset {
                Button("Load More") {
                    perform { try await loadMore(source, from: offset, browser: $0) }
                }
                .disabled(work != nil)
            }
        }
    }

    private func picked(_ result: Result<URL, Error>) {
        guard case .success(let url) = result else {
            unfinished = nil
            message = SourceIssue.permission.errorDescription
            return
        }
        perform { browser in
            let source = try await browser.save(url)
            try Task.checkCancellation()
            selected = source
            // It is saved now: Retry must not save it a second time.
            unfinished = { try await load($0, refresh: true, playSingleFile: true) }
            try await load(browser, refresh: true, playSingleFile: true)
        }
    }

    private func goBack() {
        if folders.isEmpty { selected = nil }
        else { folders.removeLast() }
        reload(refresh: true)
    }

    private func cancel() {
        ticket = UUID()
        work?.cancel()
        work = nil
    }

    /// Retry does `again` when that is not the operation itself.
    private func perform(retrying again: (@MainActor (SourceBrowser) async throws -> Void)? = nil,
                         _ operation: @escaping @MainActor (SourceBrowser) async throws -> Void) {
        guard let browser, !appState.isResettingAllData else { return }
        cancel()
        message = nil
        unfinished = again ?? operation
        let current = ticket
        work = Task { @MainActor in
            defer { if ticket == current { work = nil } }
            do { try await operation(browser) }
            catch is CancellationError { return }
            catch {
                guard !Task.isCancelled, ticket == current else { return }
                message = SourceIssue.from(error).errorDescription
            }
        }
    }

    private func retry() {
        guard let unfinished else { return reload(refresh: true, keepsRows: true) }
        perform(unfinished)
    }

    /// The folder first: the file may have been replaced, and is then opened as it is now.
    private func reopen(_ item: SourceItem, source: MediaSource, browser: SourceBrowser) async throws {
        try await load(browser, refresh: true, playSingleFile: false)
        while true {
            if let now = listing?.items.first(where: { $0.id == item.id }) {
                return try await play(now, source: source, browser: browser)
            }
            guard let offset = listing?.nextOffset else { throw SourceIssue.missing }
            try await loadMore(source, from: offset, browser: browser)
        }
    }

    private func loadMore(_ source: MediaSource, from offset: Int, browser: SourceBrowser) async throws {
        let next = try await browser.listing(source, path: folders.last?.id ?? "", order: order,
                                             videosOnly: videosOnly, refresh: false, offset: offset)
        try Task.checkCancellation()
        listing = next
        visible += SourceListing.pageSize
        markRevision = UUID()
    }

    /// `keepsRows`: the same folder again. Its rows stay until the new ones are here, also if that fails or is cancelled.
    private func reload(refresh: Bool = false, playSingleFile: Bool = false, keepsRows: Bool = false) {
        if !keepsRows {
            listing = nil
            watched = []
        }
        markRevision = UUID()
        perform { try await load($0, refresh: refresh, playSingleFile: playSingleFile) }
    }

    private func load(_ browser: SourceBrowser, refresh: Bool, playSingleFile: Bool) async throws {
        guard let selected else {
            let saved = try await browser.store.all()
            try Task.checkCancellation()
            sources = saved
            return
        }
        let page = try await browser.listing(selected, path: folders.last?.id ?? "", order: order,
                                             videosOnly: videosOnly, refresh: refresh)
        try Task.checkCancellation()
        visible = SourceListing.pageSize
        listing = page
        markRevision = UUID()
        if playSingleFile, selected.kind == .file, let item = page.items.first {
            try await play(item, source: selected, browser: browser)
        }
    }

    private func play(_ item: SourceItem, source: MediaSource, browser: SourceBrowser) async throws {
        let generation = appState.dataMutationGeneration
        let playback = try await browser.open(source, item: item)
        try Task.checkCancellation()
        let request = playback.request
        let admission = await appState.confirmEmbeddedPlayback(request.stream)
        try Task.checkCancellation()
        guard generation == appState.dataMutationGeneration, !appState.isResettingAllData else { return }
        guard admission == .allowed else { message = admission.message; return }
        guard appState.activePlayerSession == nil, !appState.isPlayerSessionClosing(nil) else { throw SourceIssue.playerBusy }
        appState.beginEmbeddedPlayerSession(request)
        playback.attach(to: appState)
        presentPlayerWindow(request)
    }
}

/// Drive grants individual files, so a successful listing can still be incomplete.
struct SourceAccountAction: View {
    let source: MediaSource
    let hasError: Bool
    let configure: () -> Void

    var body: some View {
        if source.kind == .googleDrive {
            Button(action: configure) {
                Label("Choose More Files", systemImage: "plus.rectangle.on.folder")
                    .frame(maxWidth: .infinity, minHeight: 60, alignment: .leading)
            }
        } else if hasError && source.requiresAccount {
            Button("Reconnect", action: configure)
        }
    }
}
#endif
