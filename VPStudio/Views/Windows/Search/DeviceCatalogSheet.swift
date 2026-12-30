import SwiftUI

@Observable
@MainActor
final class DeviceCatalogWorkspace {
    typealias Loader = (DeviceCatalogQuery, DeviceCatalogCursor?) async throws -> DeviceCatalogPage

    enum Phase { case loading, ready, failed }
    private(set) var query: DeviceCatalogQuery?
    private(set) var phase: Phase = .loading
    private(set) var titles: [MediaItem] = []
    private(set) var originalTitleMatchIDs: Set<String> = []
    private(set) var next: DeviceCatalogCursor?
    private(set) var isLoadingMore = false
    private(set) var pageFailed = false
    @ObservationIgnored private let read: Loader
    @ObservationIgnored private var generation = 0

    init(read: @escaping Loader) {
        self.read = read
    }

    func reload(_ query: DeviceCatalogQuery, debounce: Bool) async {
        guard !Task.isCancelled else { return }
        invalidate()
        let token = generation
        self.query = query
        do {
            if debounce { try await Task.sleep(for: .milliseconds(220)) }
            let page = try await read(query, nil)
            guard generation == token, !Task.isCancelled else { return }
            titles = page.titles
            originalTitleMatchIDs = page.originalTitleMatchIDs
            next = page.next
            phase = .ready
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            phase = .failed
        }
    }

    func loadMore() async {
        guard let query, let next, !isLoadingMore else { return }
        let token = generation
        isLoadingMore = true
        pageFailed = false
        defer { if generation == token { isLoadingMore = false } }
        do {
            let page = try await read(query, next)
            guard generation == token, !Task.isCancelled else { return }
            var seen = Set(titles.map(Self.identity))
            let newTitles = page.titles.filter { seen.insert(Self.identity($0)).inserted }
            titles += newTitles
            originalTitleMatchIDs.formUnion(newTitles.lazy.map(\.id).filter(page.originalTitleMatchIDs.contains))
            self.next = page.next
        } catch {
            guard generation == token, !Task.isCancelled else { return }
            pageFailed = true
        }
    }

    func bookmark(for query: DeviceCatalogQuery, visibleTitleID: String?) -> DeviceCatalogListBookmark? {
        guard self.query == query, phase == .ready else { return nil }
        return .init(query: query, titles: titles, originalTitleMatchIDs: originalTitleMatchIDs,
                     next: next, pageFailed: pageFailed,
                     visibleTitleID: visibleTitleID.flatMap { id in titles.contains { $0.id == id } ? id : nil })
    }

    @discardableResult
    func restore(_ bookmark: DeviceCatalogListBookmark, for query: DeviceCatalogQuery) -> Bool {
        guard bookmark.query == query else { return false }
        invalidate()
        self.query = query
        titles = bookmark.titles
        originalTitleMatchIDs = bookmark.originalTitleMatchIDs
        next = bookmark.next
        pageFailed = bookmark.pageFailed
        phase = .ready
        return true
    }

    func invalidate() {
        generation &+= 1
        query = nil
        titles = []
        originalTitleMatchIDs = []
        next = nil
        phase = .loading
        isLoadingMore = false
        pageFailed = false
    }

    private static func identity(_ item: MediaItem) -> String {
        if let id = item.tmdbId, id > 0 { return "\(item.type.rawValue)/tmdb/\(id)" }
        return "\(item.type.rawValue)/row/\(item.id)"
    }
}

struct DeviceCatalogSheet: View {
    @State private var workspace: DeviceCatalogWorkspace
    @State private var text: String
    @State private var type: MediaType?
    @State private var retry = 0
    @State private var previousRequest: Request?
    @State private var inspectedID: String?
    @State private var visibleTitleID: String?
    @State private var inspectedListAnchor: String?
    @State private var paging: Task<Void, Never>?
    let initialTitle: MediaItem?
    let restoringList: DeviceCatalogListBookmark?
    let readDownloads: (MediaItem, TitleSearchQueryPolicy.Intent) async throws -> DeviceCatalogDownloadLibrary
    let playDownload: (DeviceCatalogPlaybackBookmark, DeviceCatalogDownload, DeviceCatalogPlaybackIntent) async throws -> Void
    let playNext: (DeviceCatalogPlaybackBookmark, DownloadWatchPlayNext) async throws -> Void
    let openDownloads: () -> Void

    init(workspace: DeviceCatalogWorkspace, text: String = "", type: MediaType? = nil,
         initialTitle: MediaItem? = nil,
         restoringList: DeviceCatalogListBookmark? = nil,
         readDownloads: @escaping (MediaItem, TitleSearchQueryPolicy.Intent) async throws -> DeviceCatalogDownloadLibrary,
         playDownload: @escaping (DeviceCatalogPlaybackBookmark, DeviceCatalogDownload, DeviceCatalogPlaybackIntent) async throws -> Void,
         playNext: @escaping (DeviceCatalogPlaybackBookmark, DownloadWatchPlayNext) async throws -> Void,
         openDownloads: @escaping () -> Void) {
        _workspace = State(initialValue: workspace)
        _text = State(initialValue: text)
        _type = State(initialValue: type)
        _inspectedID = State(initialValue: initialTitle?.id)
        self.initialTitle = initialTitle
        self.restoringList = restoringList
        self.readDownloads = readDownloads
        self.playDownload = playDownload
        self.playNext = playNext
        self.openDownloads = openDownloads
    }

    private struct Request: Hashable {
        let query: DeviceCatalogQuery
        let retry: Int
    }

    private var request: Request {
        .init(query: .init(text: String(text.prefix(DeviceCatalogSearch.maximumQueryLength)), type: type), retry: retry)
    }

    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 0) {
                header
                ScrollView {
                    results
                        .padding(.horizontal, 24)
                        .padding(.vertical, 16)
                }
                .id(workspace.query)
                .defaultScrollAnchor(.top)
                .scrollPosition(id: $visibleTitleID, anchor: .top)
            }
            .navigationTitle("On This Device")
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    VPDismissButton("Done").buttonStyle(VPBarButtonStyle(isText: true))
                }
            }
            .navigationDestination(item: $inspectedID) { id in
                if let item = workspace.titles.first(where: { $0.id == id }) ?? (initialTitle?.id == id ? initialTitle : nil) {
                    let query = request.query
                    DeviceCatalogSavedTitle(item: item, readDownloads: { try await readDownloads(item, query.titleIntent) },
                        playDownload: { file, intent in
                            try await playDownload(playbackBookmark(for: item, query: query), file, intent)
                        }, playNext: { try await playNext(playbackBookmark(for: item, query: query), $0) },
                        openDownloads: openDownloads)
                    .navigationTitle("Saved Title")
                }
            }
        }
        .frame(idealWidth: 660, idealHeight: 650)
        .onChange(of: inspectedID) { _, id in
            guard id == nil, let anchor = inspectedListAnchor else { return }
            visibleTitleID = anchor
            inspectedListAnchor = nil
        }
        .task(id: request) {
            let request = request
            let previous = previousRequest
            previousRequest = request
            paging?.cancel()
            paging = nil
            if previous == nil, let restoringList, workspace.restore(restoringList, for: request.query) {
                if inspectedID == nil {
                    visibleTitleID = restoringList.visibleTitleID
                } else {
                    inspectedListAnchor = restoringList.visibleTitleID
                }
                return
            }
            if previous == request, workspace.query == request.query, workspace.phase == .ready { return }
            visibleTitleID = nil
            let changedText = previous.map { $0.query.text != request.query.text } ?? false
            await workspace.reload(request.query, debounce: changedText)
            #if DEBUG && targetEnvironment(simulator)
            if inspectedID == nil, !Task.isCancelled, workspace.query == request.query,
               let title = workspace.titles.first(where: { $0.id == FunctionalSimulatorQA.deviceCatalogFixtureTitleID }),
               FunctionalSimulatorQA.claimDeviceCatalogStage("inspect") {
                inspect(title)
            }
            #endif
        }
        .onDisappear {
            paging?.cancel()
            workspace.invalidate()
        }
    }

    private func inspect(_ title: MediaItem) {
        inspectedListAnchor = visibleTitleID ?? title.id
        inspectedID = title.id
    }

    private func playbackBookmark(for title: MediaItem, query: DeviceCatalogQuery) -> DeviceCatalogPlaybackBookmark {
        .init(query: query, title: title, list: workspace.bookmark(for: query, visibleTitleID: inspectedListAnchor))
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Find saved titles and play their downloads without searching for a stream.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 10) {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("Search on this device", text: $text)
                    .textFieldStyle(.plain)
                    .accessibilityIdentifier("deviceCatalog.query")
                if !text.isEmpty {
                    VPClearFieldButton { text = "" }
                }
            }
            .padding(12)
            .background(.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
            Picker("Title type", selection: $type) {
                Text("All").tag(nil as MediaType?)
                Text("Movies").tag(MediaType.movie as MediaType?)
                Text("Series").tag(MediaType.series as MediaType?)
            }
            .pickerStyle(.segmented)
            .accessibilityIdentifier("deviceCatalog.type")
        }
        .padding(.horizontal, 24)
        .padding(.vertical, 12)
    }

    @ViewBuilder
    private var results: some View {
        if workspace.query != request.query || workspace.phase == .loading {
            ProgressView("Checking saved titles…")
                .frame(maxWidth: .infinity)
                .padding(.vertical, 28)
        } else if workspace.phase == .failed {
            resultMessage(title: "Saved titles couldn’t be opened", detail: "Try reading the local library again.",
                          symbol: "exclamationmark.circle", action: "Try Again", invoke: { retry &+= 1 })
        } else if workspace.titles.isEmpty {
            resultMessage(title: text.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty ? "No titles saved here yet" : "No saved matches",
                          detail: "This search only checks title information on this device. Check Downloads for saved files.",
                          symbol: "internaldrive", action: "Open Downloads", invoke: openDownloads)
        } else {
            LazyVStack(alignment: .leading, spacing: 6) {
                ForEach(workspace.titles) { item in
                    Button {
                        inspect(item)
                    } label: {
                        DeviceCatalogResultRow(item: item, matchedOriginalTitle: workspace.originalTitleMatchIDs.contains(item.id))
                    }
                    .buttonStyle(.plain)
                    .id(item.id)
                    .accessibilityIdentifier("deviceCatalog.title.\(item.id)")
                }
                if workspace.next != nil {
                    if workspace.pageFailed {
                        Text("More saved titles couldn’t be loaded.").font(.footnote).foregroundStyle(.secondary)
                    }
                    Button(workspace.isLoadingMore ? "Loading…" : (workspace.pageFailed ? "Retry Page" : "Show More"),
                           systemImage: "chevron.down") {
                        paging = Task { await workspace.loadMore() }
                    }
                    .disabled(workspace.isLoadingMore)
                    .padding(.top, 8)
                }
            }
            .scrollTargetLayout()
        }
    }

    private func resultMessage(title: String, detail: String, symbol: String, action: String, invoke: @escaping () -> Void) -> some View {
        VStack(spacing: 10) {
            Image(systemName: symbol).font(.title2).accessibilityHidden(true)
            Text(title).font(.headline)
            Text(detail).font(.subheadline).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button(action, action: invoke).padding(.top, 4)
        }
        .frame(maxWidth: .infinity)
        .padding(24)
    }
}

struct DeviceCatalogResultRow: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: MediaItem
    let matchedOriginalTitle: Bool

    var body: some View {
        HStack(spacing: 14) {
            poster.frame(width: 40, height: 60)
                .clipShape(.rect(cornerRadius: VPRadius.tag))
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 4) {
                Text(item.title).font(.headline).lineLimit(dynamicTypeSize.isAccessibilitySize ? nil : 2)
                Text(DeviceCatalogSavedTitle.facts(item)).font(.subheadline).foregroundStyle(.secondary)
                if matchedOriginalTitle, let original = item.catalogOriginalTitle {
                    Text("Original title: \(original)")
                        .font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            Spacer(minLength: 4)
            Image(systemName: "chevron.forward").font(.footnote).foregroundStyle(.secondary).accessibilityHidden(true)
        }
        .padding(10)
        .background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
        .contentShape(.rect(cornerRadius: VPRadius.control))
        .accessibilityElement(children: .combine)
    }

    private var poster: some View {
        SavedPublicArtworkImage(url: item.posterURL) { image in
            if let image {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    Rectangle().fill(.primary.opacity(0.08))
                    Image(systemName: item.type == .movie ? "film" : "tv")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

}

struct DeviceCatalogSavedTitleHeader: View {
    @Environment(\.dynamicTypeSize) private var dynamicTypeSize
    let item: MediaItem

    var body: some View {
        Group {
            if !dynamicTypeSize.isAccessibilitySize, item.posterURL != nil || item.backdropURL != nil {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.roomy) {
                        savedArtwork
                        metadata.frame(minWidth: 176, idealWidth: 176, maxWidth: .infinity, alignment: .leading)
                    }
                    metadata
                }
            } else {
                // Keep the full title column and the download actions
                // close together when accessibility text is in use.
                metadata
            }
        }
        .padding(VPSpace.roomy)
        .frame(maxWidth: .infinity, alignment: .leading)
        .glassSurface(.rest)
        .accessibilityIdentifier("deviceCatalog.savedTitleHeader")
    }

    private var metadata: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Label("Saved Title", systemImage: "internaldrive")
                .font(VPFont.captionEmph)
                .foregroundStyle(VPColor.textSecondary)
            Text(item.title)
                .font(VPFont.title1)
                .foregroundStyle(VPColor.textPrimary)
                .accessibilityAddTraits(.isHeader)
            Text(DeviceCatalogSavedTitle.facts(item))
                .font(VPFont.label)
                .foregroundStyle(VPColor.textSecondary)
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private var savedArtwork: some View {
        // Unlike the online hero, this must never fetch a second copy of
        // the image. The same well fits either artwork shape without a crop.
        SavedPublicArtworkImage(url: item.posterURL) { poster in
            if let poster {
                artwork(poster)
            } else {
                SavedPublicArtworkImage(url: item.backdropURL, content: artwork)
            }
        }
        .frame(width: 144, height: 144)
        .background(VPColor.contentPlane, in: .rect(cornerRadius: VPRadius.control))
        .clipShape(.rect(cornerRadius: VPRadius.control))
        .accessibilityHidden(true)
    }

    @ViewBuilder private func artwork(_ image: Image?) -> some View {
        if let image {
            image.resizable().scaledToFit()
        } else {
            Image(systemName: item.type == .movie ? "film" : "tv")
                .font(.title2)
                .foregroundStyle(VPColor.textSecondary)
        }
    }
}

struct DeviceCatalogSavedTitle: View {
    let item: MediaItem
    let readDownloads: () async throws -> DeviceCatalogDownloadLibrary
    let playDownload: (DeviceCatalogDownload, DeviceCatalogPlaybackIntent) async throws -> Void
    let playNext: (DownloadWatchPlayNext) async throws -> Void
    let openDownloads: () -> Void

    @State private var library: DeviceCatalogDownloadLibrary?
    @State private var loadFailed = false
    @State private var retry = 0
    @State private var openingTask: Task<Void, Never>?
    @State private var playbackMessage: String?

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                DeviceCatalogSavedTitleHeader(item: item)
                downloads
                Divider()
                about
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(24)
        }
        .task(id: retry) {
            library = nil
            loadFailed = false
            do {
                let loaded = try await readDownloads()
                guard !Task.isCancelled else { return }
                library = loaded
                #if DEBUG && targetEnvironment(simulator)
                if item.id == FunctionalSimulatorQA.deviceCatalogFixtureTitleID,
                   let intent = FunctionalSimulatorQA.deviceCatalogPlaybackIntent,
                   let file = loaded.files.first(where: { $0.id == FunctionalSimulatorQA.deviceCatalogFixtureDownloadID }),
                   !intent.isResume || loaded.resume(for: file) != nil,
                   FunctionalSimulatorQA.claimDeviceCatalogStage("play") {
                    PlaybackTrace.emit("QA local catalog ready")
                    try await Task.sleep(for: .seconds(4))
                    guard !Task.isCancelled, openingTask == nil else { return }
                    let checked = intent.isResume ? loaded.resume(for: file).map(DeviceCatalogPlaybackIntent.checkedResume) : nil
                    openDownload(file, intent: checked ?? loaded.playIntent(for: file))
                }
                #endif
            } catch {
                guard !Task.isCancelled, !(error is CancellationError) else { return }
                loadFailed = true
            }
        }
        .onDisappear(perform: cancelOpening)
        .accessibilityIdentifier("deviceCatalog.detail")
    }

    private var about: some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text("About").font(VPFont.sectionHeader).accessibilityAddTraits(.isHeader)
            if let overview = item.overview?.trimmingCharacters(in: .whitespacesAndNewlines), !overview.isEmpty {
                Text(overview).foregroundStyle(VPColor.textPrimary)
            } else {
                Text("No description was saved for this title.").foregroundStyle(VPColor.textSecondary)
            }
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    @ViewBuilder
    private var downloads: some View {
        if let playbackMessage {
            Label(playbackMessage, systemImage: "exclamationmark.circle")
                .font(.subheadline)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityIdentifier("deviceCatalog.playbackMessage")
        }
        if let library {
            if openingTask != nil {
                HStack {
                    ProgressView("Checking download…")
                    Spacer(minLength: 8)
                    Button("Cancel", action: cancelOpening)
                }
            }
            DeviceCatalogDownloadShelf(title: item, library: library, isOpening: openingTask != nil,
                openDownload: openDownload, openNext: { next in startOpening { try await playNext(next) } },
                checkPositions: { retry &+= 1 }, openDownloads: openDownloads)
        } else if loadFailed {
            Text("Downloads couldn’t be checked.").font(.headline)
            Button("Check Again", systemImage: "arrow.clockwise") { retry &+= 1 }
            Button("Open Downloads", systemImage: "arrow.down.circle", action: openDownloads)
        } else {
            ProgressView("Checking downloads…")
        }
    }

    private func openDownload(_ file: DeviceCatalogDownload, intent: DeviceCatalogPlaybackIntent) {
        startOpening { try await playDownload(file, intent) }
    }

    private func cancelOpening() {
        openingTask?.cancel()
        openingTask = nil
    }

    private func startOpening(_ operation: @escaping @MainActor () async throws -> Void) {
        guard openingTask == nil else { return }
        playbackMessage = nil
        openingTask = Task {
            defer { if !Task.isCancelled { openingTask = nil } }
            do {
                try await operation()
            } catch is CancellationError {
                return
            } catch {
                guard !Task.isCancelled else { return }
                if let failure = error as? DeviceCatalogPlaybackError {
                    playbackMessage = failure.errorDescription
                    switch failure {
                    case .fileUnavailable, .checkpointUnavailable, .positionsUnavailable, .nextUnavailable, .episodeChanged, .chapterUnavailable:
                        retry &+= 1
                    case .playerBusy, .route: break
                    }
                } else {
                    playbackMessage = "The downloaded file couldn’t be opened. Try again."
                }
            }
        }
    }

    static func facts(_ item: MediaItem) -> String {
        [item.type.displayName, item.yearString, item.runtimeString].filter { !$0.isEmpty }.joined(separator: " · ")
    }
}

struct DeviceCatalogDownloadShelf: View {
    let title: MediaItem
    let library: DeviceCatalogDownloadLibrary
    let isOpening: Bool
    let openDownload: (DeviceCatalogDownload, DeviceCatalogPlaybackIntent) -> Void
    let openNext: (DownloadWatchPlayNext) -> Void
    let checkPositions: () -> Void
    let openDownloads: () -> Void

    var body: some View {
        LazyVStack(alignment: .leading, spacing: 12) {
            Label("Downloads", systemImage: "arrow.down.circle")
                .font(.headline)
                .accessibilityAddTraits(.isHeader)
            if let episode = library.requestedEpisode {
                let label = String(format: "S%02dE%02d", episode.season, episode.episode)
                Text("Requested Episode · \(label)")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if library.requestedFiles.isEmpty && library.requestedChapters.isEmpty {
                    Text("No playable copy of \(label) is saved on this device.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            } else if let season = library.requestedSeason {
                Text("Season \(season) downloads")
                    .font(.subheadline.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                if library.requestedFiles.isEmpty {
                    Text("No playable episodes from Season \(season) are saved on this device.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
            }
            if library.files.isEmpty {
                if library.requestedEpisode == nil, library.requestedSeason == nil {
                    Text("No playable download for this title.")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Button("Open Downloads", action: openDownloads)
            } else {
                if library.positionsUnavailable {
                    VPStateCard(systemImage: "clock.badge.exclamationmark", title: "Saved positions couldn’t be checked",
                        message: "You can check again or explicitly start a file over.", actionTitle: "Check Again", action: checkPositions)
                        .disabled(isOpening)
                }
                if let next = library.next {
                    VPCard(padding: VPSpace.snug) {
                        DownloadsWatchSeriesNext(item: next, playbackDisabled: isOpening) { openNext(next) }
                    }
                    .accessibilityIdentifier("deviceCatalog.upNext")
                }
                let requestedFiles = library.requestedFiles
                if let resume = library.resume, let file = requestedFiles.first(where: { $0.id == resume.task.id }) {
                    fileRow(file, resume: resume)
                }
                ForEach(requestedFiles.filter { $0.id != library.resume?.task.id }) { file in
                    fileRow(file, resume: library.resume(for: file))
                }
                ForEach(library.requestedChapters) { chapter in
                    chapterRow(chapter)
                }
                let otherFiles = library.otherFiles
                if !otherFiles.isEmpty {
                    Text(library.requestedSeason == nil ? "Other Downloaded Episodes" : "Other seasons on this device")
                        .font(.subheadline.weight(.semibold))
                        .accessibilityAddTraits(.isHeader)
                    ForEach(otherFiles) { file in fileRow(file, resume: library.resume(for: file)) }
                }
            }
        }
        .accessibilityIdentifier("deviceCatalog.downloads")
    }

    private func fileRow(_ file: DeviceCatalogDownload, resume: DownloadWatchResume?) -> some View {
        let label = resume?.episodeTitle ?? file.episode?.displayTitle ?? title.title
        let description = VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.headline).fixedSize(horizontal: false, vertical: true)
            if let resume {
                Text("Resume from \(resume.displayTime.formattedDuration)").font(.subheadline).foregroundStyle(.secondary)
            }
            Text(file.task.fileName).font(.caption).foregroundStyle(.secondary).lineLimit(2)
        }

        return ViewThatFits(in: .horizontal) {
            HStack(spacing: 16) {
                description.fixedSize(horizontal: true, vertical: true)
                Spacer(minLength: 0)
                fileActions(file, label: label, resume: resume).fixedSize()
            }
            VStack(alignment: .leading, spacing: 12) {
                description
                fileActions(file, label: label, resume: resume)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(.primary.opacity(resume == nil ? 0.05 : 0.10), in: RoundedRectangle(cornerRadius: VPRadius.control, style: .continuous))
    }

    private func chapterRow(_ chapter: DeviceCatalogRequestedChapter) -> some View {
        let label = String(format: "S%02dE%02d", chapter.coordinate.season, chapter.coordinate.episode)
        let fileName = chapter.file.task.fileName
        return VPCard(padding: VPSpace.snug) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("\(label) · Chapter in a combined download", systemImage: "film.stack")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text(fileName).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                action(.openChapter(chapter), file: chapter.file, label: label, detail: fileName)
                    .buttonStyle(.borderedProminent)
                    .disabled(library.positionsUnavailable)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    @ViewBuilder
    private func fileActions(_ file: DeviceCatalogDownload, label: String, resume: DownloadWatchResume?) -> some View {
        if let resume {
            let resumeAction = action(.checkedResume(resume), file: file, label: label,
                detail: "from \(resume.displayTime.formattedDuration)").buttonStyle(.borderedProminent)
            let restartAction = action(library.playIntent(for: file), file: file, label: label).buttonStyle(.bordered)
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { resumeAction.fixedSize(); restartAction.fixedSize() }
                VStack(alignment: .leading, spacing: 8) { resumeAction; restartAction }
            }
        } else {
            action(library.playIntent(for: file), file: file, label: label, detail: file.task.fileName).buttonStyle(.borderedProminent)
        }
    }

    private func action(_ intent: DeviceCatalogPlaybackIntent, file: DeviceCatalogDownload,
                        label: String, detail: String? = nil) -> some View {
        Button(intent.actionTitle, systemImage: intent.symbol) {
            openDownload(file, intent)
        }
        .disabled(isOpening)
        .accessibilityLabel([intent.actionTitle, label, detail].compactMap { $0 }.joined(separator: " "))
        .accessibilityIdentifier("deviceCatalog.\(intent.isResume ? "resume" : "play").\(file.id)")
    }
}
