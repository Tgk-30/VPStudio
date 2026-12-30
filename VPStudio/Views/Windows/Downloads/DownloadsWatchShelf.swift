import SwiftUI

enum DownloadsWatchPositionStatus: Equatable {
    case current
    case unavailable
    case retrying
}

struct DownloadsWatchPositionNotice: View {
    let status: DownloadsWatchPositionStatus
    let retry: () -> Void

    var body: some View {
        if status != .current {
            VPCard(elevation: .rest, padding: VPSpace.normal) {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Label(status == .retrying ? "Checking saved positions…" : "Couldn’t refresh saved positions",
                          systemImage: status == .retrying ? "hourglass" : "clock.badge.exclamationmark")
                        .font(.headline)
                        .fixedSize(horizontal: false, vertical: true)
                    Text("Resume and Play Next still check your latest position before opening.")
                        .font(.callout)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                    Button("Retry Saved Positions", systemImage: "arrow.clockwise", action: retry)
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                        .disabled(status == .retrying)
                        .accessibilityIdentifier("downloads.watch.savedPositions.retry")
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
}

struct DownloadsWatchMissingFilesNotice: View {
    let count: Int
    let manage: () -> Void

    var body: some View {
        VPCard(elevation: .rest, padding: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label(count == 1 ? "1 saved file is unavailable" : "\(count) saved files are unavailable",
                      systemImage: "externaldrive.badge.exclamationmark")
                    .font(.headline)
                    .fixedSize(horizontal: false, vertical: true)
                Text("You can check for the files again in Manage Downloads.")
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
                Button("Manage Downloads", systemImage: "arrow.forward", action: manage)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
                    .accessibilityIdentifier("downloads.watch.missingFiles.manage")
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

struct DownloadsWatchShelf: View {
    let catalog: DownloadWatchCatalog
    let workspace: DownloadsBrowseWorkspace
    let playbackDisabled: Bool
    private var readyCount: Int { catalog.ready.count }
    private var unavailableCount: Int { catalog.unavailableCount }
    var suggestion: DownloadWatchSuggestion? = nil
    var headlinePending = false
    var resumesByID: [String: DownloadWatchResume] = [:]
    var nextBySeries: [String: DownloadWatchPlayNext] = [:]
    var positionStatus: DownloadsWatchPositionStatus = .current
    var retryPositions: () -> Void = {}
    let manage: () -> Void
    let play: (DownloadTask, DownloadWatchFileAction) -> Void
    var continueWatching: ((DownloadWatchSuggestion) -> Void)? = nil

    @Environment(\.dynamicTypeSize) private var typeSize

    private var search: Binding<String> {
        Binding(get: { workspace.watchSearch }, set: { workspace.updateWatchSearch($0) })
    }

    private var native3DOnly: Bool {
        #if os(visionOS)
        workspace.watchesNative3DOnly
        #else
        false
        #endif
    }

    private func includesInCollection(_ task: DownloadTask) -> Bool {
        #if os(visionOS)
        if native3DOnly {
            return DownloadNative3DCopy(task).map(workspace.native3D.snapshot.matches.contains) == true
        }
        #endif
        return true
    }

    private var awaitsHeadline: Bool {
        if headlinePending { return true }
        #if os(visionOS)
        if native3DOnly, let suggestion, !includesInCollection(suggestion.task) {
            let scan = workspace.native3D.snapshot
            return scan.isChecking || (scan.total == 0 && readyCount > 0)
        }
        #endif
        return false
    }

    var body: some View {
        let query = workspace.watchQuery
        let results = native3DOnly
            ? catalog.matching(query, including: includesInCollection)
            : catalog.matching(query)
        let headline = query.isEmpty && continueWatching != nil
            ? suggestion.flatMap { includesInCollection($0.task) ? $0 : nil } : nil
        let targets = [DownloadWatchScrollTarget.top] +
            (headline == nil ? [] : [.continueWatching]) + results.map(\.watchScrollTarget)
        DownloadsWatchScroll(
            viewport: workspace.watchViewport,
            scope: workspace.watchScope,
            targets: targets,
            headlinePending: query.isEmpty && continueWatching != nil && awaitsHeadline,
            spacing: VPSpace.normal,
            horizontalPadding: VPSpace.roomy,
            bottomPadding: DownloadsLayoutPolicy.bottomContentPadding
        ) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                if native3DOnly {
                    Label("Saved native 3D video · Plays in Apple's player", systemImage: "eye")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                } else {
                    Label(DownloadWatchCatalog.fileCountLabel(readyCount) + " available offline",
                          systemImage: "arrow.down.circle")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                watchToolbar
                if !native3DOnly && unavailableCount > 0 {
                    DownloadsWatchMissingFilesNotice(count: unavailableCount, manage: manage)
                }
                if readyCount > 0 {
                    DownloadsWatchPositionNotice(status: positionStatus, retry: retryPositions)
                }
            }
            .id(DownloadWatchScrollTarget.top)

            if let headline, let continueWatching {
                DownloadsWatchHero(item: headline, playbackDisabled: playbackDisabled, perform: continueWatching)
                    .id(DownloadWatchScrollTarget.continueWatching)
            }

            if native3DOnly {
                #if os(visionOS)
                native3DResults(results, query: query, headline: headline)
                #endif
            } else if readyCount == 0 {
                if unavailableCount == 0 {
                    emptyState("No videos ready", message: "When a movie or episode finishes downloading, it appears here.",
                               icon: "arrow.down.circle", action: "Manage Downloads", perform: manage)
                }
            } else if results.isEmpty {
                emptyState("No matching downloads", message: "Try a title, an episode name, or Season 2 Episode 3.",
                           icon: "magnifyingglass", action: "Clear Search") { search.wrappedValue = "" }
            } else {
                ForEach(results, id: \.watchScrollTarget) { group in
                    titleCard(group, query: query, headline: headline)
                }
            }
        }
        .safeAreaInset(edge: .bottom) {
            VPBottomViewportScrim(height: DownloadsLayoutPolicy.bottomViewportInset)
        }
    }

    @ViewBuilder private var watchToolbar: some View {
        #if os(visionOS)
        if readyCount > 0 {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    searchField
                    collectionControl
                }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: VPSpace.normal) {
                        searchField.frame(minWidth: 260)
                        collectionControl.fixedSize(horizontal: true, vertical: false)
                    }
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        searchField
                        collectionControl
                    }
                }
            }
        } else if native3DOnly {
            collectionControl
        }
        #else
        if readyCount > 0 { searchField }
        #endif
    }

    #if os(visionOS)
    private var collectionControl: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: VPSpace.tight) {
                collectionButton(false).fixedSize(horizontal: true, vertical: false)
                collectionButton(true).fixedSize(horizontal: true, vertical: false)
            }
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                collectionButton(false)
                collectionButton(true)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel("Download collection")
    }

    private func collectionButton(_ is3D: Bool) -> some View {
        Button {
            workspace.selectNative3D(is3D)
        } label: {
            Label(is3D ? "Native 3D" : "All Downloads", systemImage: is3D ? "eye" : "film.stack")
                .fixedSize(horizontal: false, vertical: true)
        }
        .buttonStyle(VPButtonStyle(kind: native3DOnly == is3D ? .selected : .secondary))
        .accessibilityAddTraits(native3DOnly == is3D ? [.isSelected] : [])
        .accessibilityIdentifier(is3D ? "downloads.collection.native3D" : "downloads.collection.all")
    }

    @ViewBuilder private func native3DResults(_ results: [DownloadMediaGroup], query: LibraryTextFilter.Query,
                                              headline: DownloadWatchSuggestion?) -> some View {
        let snapshot = workspace.native3D.snapshot
        if snapshot.isChecking || (snapshot.total == 0 && readyCount > 0) {
            HStack(spacing: VPSpace.tight) {
                ProgressView()
                Text("Checking saved files for native 3D…").font(.subheadline)
            }
            .accessibilityElement(children: .combine)
        } else if snapshot.unavailable > 0 {
            VPCard(elevation: .rest, padding: VPSpace.normal) {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Text("Some files couldn’t be checked").font(.headline)
                    Button("Check Again", systemImage: "arrow.clockwise") { workspace.native3D.invalidate() }
                        .buttonStyle(VPButtonStyle(kind: .secondary))
                }
            }
        }
        if !results.isEmpty {
            ForEach(results, id: \.watchScrollTarget) { group in titleCard(group, query: query, headline: headline) }
        } else if !snapshot.isChecking && (snapshot.total > 0 || readyCount == 0) {
            if snapshot.matches.isEmpty {
                emptyState("No confirmed native 3D downloads",
                           message: "Only playable files with verified multiview video appear in this collection.",
                           icon: "eye", action: "Show All Downloads") { workspace.selectNative3D(false) }
            } else {
                emptyState("No matching downloads", message: "Try a title, an episode name, or Season 2 Episode 3.",
                           icon: "magnifyingglass", action: "Clear Search") { search.wrappedValue = "" }
            }
        }
    }
    #endif

    private var searchField: some View {
        HStack(spacing: VPSpace.snug) {
            Image(systemName: "magnifyingglass")
                .foregroundStyle(VPColor.textSecondary)
                .accessibilityHidden(true)
            TextField("Find a saved title or episode", text: search, prompt: .fieldPrompt("Find a saved title or episode"))
                .textFieldStyle(.plain)
                .font(VPFont.body)
                .foregroundStyle(VPColor.textPrimary)
                .accessibilityLabel("Search downloads")
            if !workspace.watchSearch.isEmpty {
                VPCloseButton(accessibilityLabel: "Clear download search") { search.wrappedValue = "" }
            }
        }
        .padding(.horizontal, VPSpace.normal)
        .frame(minHeight: VPSpace.minTapTarget)
        .background(VPColor.glassTintRaised, in: RoundedRectangle(cornerRadius: VPRadius.control))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.control).strokeBorder(VPColor.specularDim)
                .allowsHitTesting(false)
        }
    }

    private func titleCard(_ group: DownloadMediaGroup, query: LibraryTextFilter.Query,
                           headline: DownloadWatchSuggestion?) -> some View {
        let series = group.mediaType == "series" || group.tasks.contains { $0.episodeId != nil }
        let title = group.mediaTitle.isEmpty ? (group.tasks.first?.displayTitle ?? "Untitled") : group.mediaTitle
        let singleMovie = !series && group.tasks.count == 1 ? group.tasks.first : nil
        let next = query.isEmpty ? nextBySeries[group.mediaId].flatMap { $0.isInReadyGroup(group.tasks) ? $0 : nil } : nil
        let seriesActivity = next.map(DownloadWatchSuggestion.playNext) ?? headline
        let seasons = DownloadWatchSeasonSlice(tasks: group.tasks, preferred: workspace.watchSeason(for: group.mediaId),
            groupsBySeason: query.isEmpty && series,
            activitySeason: DownloadWatchSeasonSlice.seasonFromActivity(in: group.tasks, resumes: resumesByID, headline: seriesActivity))
        let seriesNext = next.flatMap { headline == .playNext($0) ? nil : $0 }
        return VPCard(elevation: .raised, padding: VPSpace.normal) {
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: VPSpace.normal) {
                    HStack(alignment: .top, spacing: VPSpace.normal) {
                        poster(group, series: series)
                        titleDetails(title, group: group, series: series, singleMovie: singleMovie)
                    }
                    if let singleMovie {
                        fileActions(singleMovie, label: title)
                    } else {
                        fileRows(seasons, mediaID: group.mediaId, title: title, series: series, query: query, next: seriesNext)
                    }
                }
            } else {
                HStack(alignment: .top, spacing: VPSpace.normal) {
                    poster(group, series: series)
                    VStack(alignment: .leading, spacing: VPSpace.normal) {
                        if let singleMovie {
                            HStack(spacing: VPSpace.normal) {
                                titleDetails(title, group: group, series: series, singleMovie: singleMovie)
                                fileActions(singleMovie, label: title)
                            }
                        } else {
                            titleDetails(title, group: group, series: series, singleMovie: nil)
                            fileRows(seasons, mediaID: group.mediaId, title: title, series: series, query: query, next: seriesNext)
                        }
                    }
                }
            }
        }
    }

    private func titleDetails(_ title: String, group: DownloadMediaGroup, series: Bool, singleMovie: DownloadTask?) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.tight) {
            Text(title)
                .font(VPFont.title2)
                .foregroundStyle(VPColor.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
                .accessibilityAddTraits(.isHeader)
            if series {
                Text(DownloadWatchCatalog.fileCountLabel(group.tasks.count))
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            } else if let singleMovie {
                fileSize(singleMovie)
            } else {
                Text("\(group.tasks.count) saved versions")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func fileRows(_ seasons: DownloadWatchSeasonSlice, mediaID: String, title: String, series: Bool,
                          query: LibraryTextFilter.Query, next: DownloadWatchPlayNext?) -> some View {
        let versionCount = Dictionary(grouping: seasons.visibleTasks, by: \.episodeSortKey).mapValues(\.count)
        return LazyVStack(alignment: .leading, spacing: VPSpace.tight) {
            // Next belongs to the show, not to whichever season its file list is showing.
            if let next, let continueWatching {
                DownloadsWatchSeriesNext(item: next, playbackDisabled: playbackDisabled) {
                    continueWatching(.playNext(next))
                }
                .padding(.bottom, VPSpace.tight)
            }
            if let selected = seasons.selected {
                DownloadWatchSeasonPicker(title: title, current: selected, options: seasons.options) {
                    workspace.selectWatchSeason($0, for: mediaID)
                }
            }
            ForEach(seasons.visibleTasks) { task in
                Divider().overlay(VPColor.specularDim)
                fileRow(task, title: title, series: series, hasAlternate: (versionCount[task.episodeSortKey] ?? 0) > 1, query: query)
            }
        }
    }

    private func poster(_ group: DownloadMediaGroup, series: Bool) -> some View {
        SecureAsyncArtworkImage(url: group.posterURL, maximumPixelSize: MediaCardPresentation.poster.maximumPixelSize) { phase in
            if case .success(let image) = phase {
                image.resizable().scaledToFill()
            } else {
                ZStack {
                    VPColor.glassTintRaised
                    Image(systemName: series ? "tv" : "film")
                        .font(.title2)
                        .foregroundStyle(VPColor.textSecondary)
                }
            }
        }
        .frame(width: typeSize.isAccessibilitySize ? 64 : 96, height: typeSize.isAccessibilitySize ? 96 : 144)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip).strokeBorder(VPColor.specularDim)
        }
        .accessibilityHidden(true)
    }

    private func fileRow(_ task: DownloadTask, title: String, series: Bool, hasAlternate: Bool,
                         query: LibraryTextFilter.Query) -> some View {
        let coverage = series ? DownloadWatchCatalog.combinedLabel(for: task) : nil
        let episode = coverage ?? (series ? PlayerEpisodeDisplayPolicy.label(season: task.seasonNumber,
            episode: task.episodeNumber, title: task.episodeTitle) : nil)
        let label = episode ?? task.fileName
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        return layout {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text(label)
                    .font(VPFont.bodyEmphasis)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if coverage != nil {
                    Text("Combined file · Episode numbers from the filename")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                if episode != nil, hasAlternate {
                    Text(task.fileName)
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .lineLimit(2)
                }
                fileSize(task)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            let detail = episode != nil && hasAlternate ? "\(label), \(task.fileName)" : label
            #if os(macOS)
            let searchedEpisode: EpisodePlaybackCoordinate? = nil
            #else
            let searchedEpisode = DownloadWatchCatalog.searchedCombinedEpisode(in: task, matching: query)
            #endif
            fileActions(task, label: "\(title), \(detail)", searchedEpisode: searchedEpisode)
        }
    }

    @ViewBuilder
    private func fileSize(_ task: DownloadTask) -> some View {
        if let size = task.expectedPlaybackBytes, size > 0 {
            Text(ByteCountFormatter.string(fromByteCount: size, countStyle: .file))
                .font(VPFont.caption)
                .foregroundStyle(VPColor.textSecondary)
        }
    }

    private func fileActions(_ task: DownloadTask, label: String, searchedEpisode: EpisodePlaybackCoordinate? = nil) -> some View {
        let resume = resumesByID[task.id].flatMap { DownloadWatchCatalog.isSameCopy($0.task, task) ? $0 : nil }
        return DownloadWatchFileActions(label: label, resume: resume, disabled: playbackDisabled,
                                        searchedEpisode: searchedEpisode) { play(task, $0) }
    }

    private func emptyState(_ title: String, message: String, icon: String, action: String, perform: @escaping () -> Void) -> some View {
        VPCard(elevation: .raised, padding: VPSpace.roomy) {
            VStack(alignment: .leading, spacing: VPSpace.snug) {
                Label(title, systemImage: icon)
                    .font(VPFont.sectionHeader)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                Text(message)
                    .font(VPFont.body)
                    .foregroundStyle(VPColor.textSecondary)
                Button(action, action: perform)
                    .buttonStyle(VPButtonStyle(kind: .secondary))
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

private extension DownloadMediaGroup {
    var watchScrollTarget: DownloadWatchScrollTarget { .title(id) }
}

struct DownloadWatchFileActions: View {
    let label: String
    let resume: DownloadWatchResume?
    let disabled: Bool
    var searchedEpisode: EpisodePlaybackCoordinate? = nil
    let perform: (DownloadWatchFileAction) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        Group {
            if let episode = searchedEpisode, let shortLabel = PlayerEpisodeDisplayPolicy.label(season: episode.season,
                episode: episode.episode, title: nil) {
                Button { perform(.openEpisode(episode)) } label: {
                    Label("Open \(shortLabel)", systemImage: "play.fill")
                        .fixedSize(horizontal: false, vertical: true)
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityLabel("Open \(shortLabel) in \(label)")
            } else if let resume {
                VStack(alignment: .leading, spacing: VPSpace.micro) {
                    let time = resume.displayTime.formattedDuration
                    let selectedLabel = resume.isCombinedEpisode ? (resume.episodeTitle ?? label) : label
                    if resume.isCombinedEpisode, let episode = resume.episodeTitle {
                        Text(episode)
                            .font(VPFont.caption)
                            .foregroundStyle(VPColor.textSecondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                    Text("Resume from \(time)")
                        .font(VPFont.caption)
                        .foregroundStyle(VPColor.textSecondary)
                        .monospacedDigit()
                        .accessibilityHidden(true)
                    let layout = typeSize.isAccessibilitySize
                        ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
                        : AnyLayout(HStackLayout(spacing: VPSpace.tight))
                    layout {
                        Button { perform(.resume(resume)) } label: {
                            Label("Resume", systemImage: "play.fill")
                        }
                        .buttonStyle(VPButtonStyle(kind: .primary))
                        .accessibilityLabel("Resume \(selectedLabel) from \(time)")
                        Button("Start Over") {
                            perform(resume.isCombinedEpisode ? .startOverEpisode(resume) : .startOver)
                        }
                            .buttonStyle(VPButtonStyle(kind: .secondary))
                            .accessibilityLabel("Start \(selectedLabel) over")
                    }
                }
            } else {
                Button { perform(.play) } label: {
                    Label("Play", systemImage: "play.fill")
                }
                .buttonStyle(VPButtonStyle(kind: .primary))
                .accessibilityLabel("Play \(label)")
            }
        }
        .disabled(disabled)
    }
}

struct DownloadsWatchSeriesNext: View {
    let item: DownloadWatchPlayNext
    let playbackDisabled: Bool
    let play: () -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        let layout = typeSize.isAccessibilitySize
            ? AnyLayout(VStackLayout(alignment: .leading, spacing: VPSpace.tight))
            : AnyLayout(HStackLayout(spacing: VPSpace.normal))
        layout {
            VStack(alignment: .leading, spacing: VPSpace.micro) {
                Text("Up next")
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
                Text(item.episode.displayTitle)
                    .font(VPFont.bodyEmphasis)
                    .foregroundStyle(VPColor.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .accessibilityElement(children: .combine)

            Button("Play Next", systemImage: "play.fill", action: play)
                .buttonStyle(VPButtonStyle(kind: .secondary))
                .accessibilityLabel("Play next, \(item.title), \(item.episode.displayTitle)")
                .accessibilityHint(item.availabilityMessage)
                .accessibilityIdentifier("downloads.series.playNext.\(item.task.mediaId)")
                .disabled(playbackDisabled)
        }
    }
}

struct DownloadsWatchHero: View {
    let item: DownloadWatchSuggestion
    let playbackDisabled: Bool
    let perform: (DownloadWatchSuggestion) -> Void

    @Environment(\.dynamicTypeSize) private var typeSize

    private struct Presentation {
        let title: String
        let episode: String?
        let detail: String
        let action: String
        let identifier: String
        let accessibilityLabel: String
        let progress: Double?

        init(_ item: DownloadWatchSuggestion) {
            switch item {
            case .resume(let resume):
                let time = resume.displayTime.formattedDuration
                title = resume.title
                episode = resume.episodeTitle
                detail = "Resume from \(time)"
                action = "Resume"
                identifier = "downloads.continue.resume"
                accessibilityLabel = "Resume \(title)\(episode.map { ", \($0)" } ?? "") from \(time)"
                progress = resume.progress
            case .playNext(let next):
                title = next.title
                episode = next.episode.displayTitle
                detail = next.availabilityMessage
                action = "Play Next"
                identifier = "downloads.continue.next"
                accessibilityLabel = "Play next episode of \(title), \(next.episode.displayTitle)"
                progress = nil
            }
        }
    }

    var body: some View {
        let presentation = Presentation(item)
        return VPCard(elevation: .raised, padding: VPSpace.normal) {
            if typeSize.isAccessibilitySize {
                stacked(presentation)
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(alignment: .center, spacing: VPSpace.roomy) {
                        details(presentation).frame(minWidth: 260, maxWidth: .infinity, alignment: .leading)
                        artwork(width: 272)
                    }
                    stacked(presentation)
                }
            }
        }
    }

    private func stacked(_ presentation: Presentation) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            details(presentation)
            artwork(width: 184)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func details(_ presentation: Presentation) -> some View {
        VStack(alignment: .leading, spacing: VPSpace.normal) {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("Continue Watching", systemImage: "arrow.down.circle")
                    .font(VPFont.caption.weight(.semibold))
                    .foregroundStyle(VPColor.textSecondary)
                Text(presentation.title)
                    .font(VPFont.title1)
                    .foregroundStyle(VPColor.textPrimary)
                    .accessibilityAddTraits(.isHeader)
                if let episode = presentation.episode {
                    Text(episode)
                        .font(VPFont.body)
                        .foregroundStyle(VPColor.textPrimary)
                }
                if let progress = presentation.progress {
                    ProgressView(value: progress)
                        .tint(VPColor.textPrimary)
                        .frame(maxWidth: 232)
                        .accessibilityHidden(true)
                }
                Text(presentation.detail)
                    .font(VPFont.caption)
                    .foregroundStyle(VPColor.textSecondary)
            }
            .fixedSize(horizontal: false, vertical: true)
            Button { perform(item) } label: {
                Label(presentation.action, systemImage: "play.fill")
            }
            .buttonStyle(VPButtonStyle(kind: .primary))
            .accessibilityIdentifier(presentation.identifier)
            .accessibilityLabel(presentation.accessibilityLabel)
            .disabled(playbackDisabled)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func artwork(width: CGFloat) -> some View {
        DownloadContinueArtwork(artwork: item.artwork,
            isSeries: item.task.mediaType == MediaType.series.rawValue, width: width)
    }
}

private struct DownloadContinueArtwork: View {
    let artwork: DownloadWatchArtwork
    let isSeries: Bool
    let width: CGFloat
    private let thumbnailSize = 640

    var body: some View {
        ZStack {
            VPColor.glassTintRaised
            if let still = artwork.still, let image = cached(still) {
                // A known episode still is stable across seeks and playback.
                // Prefer a warm hit without delaying or downloading artwork.
                image.resizable().scaledToFit()
            } else if let frame = artwork.frame {
                LocalFrameArtworkImage(frame: frame, loading: { identityTile }, fallback: { catalogArtwork })
            } else {
                catalogArtwork
            }
        }
        .frame(width: width, height: width * 9 / 16)
        .clipShape(RoundedRectangle(cornerRadius: VPRadius.chip))
        .overlay {
            RoundedRectangle(cornerRadius: VPRadius.chip).strokeBorder(VPColor.specularDim)
        }
        .accessibilityHidden(true)
    }

    @ViewBuilder
    private var catalogArtwork: some View {
        if let still = artwork.still {
            SecureAsyncArtworkImage(url: still, maximumPixelSize: thumbnailSize) { phase in
                switch phase {
                case .success(let image): image.resizable().scaledToFit()
                case .empty:
                    if let image = cached(still) { image.resizable().scaledToFit() } else { identityTile }
                default: posterArtwork
                }
            }
        } else {
            posterArtwork
        }
    }

    @ViewBuilder
    private var posterArtwork: some View {
        if let poster = artwork.poster {
            SecureAsyncArtworkImage(url: poster, maximumPixelSize: thumbnailSize) { phase in
                let picture = phase.image ?? cached(poster)
                if let picture {
                    picture.resizable().scaledToFit().padding(VPSpace.tight)
                } else {
                    identityTile
                }
            }
        } else {
            identityTile
        }
    }

    private func cached(_ url: URL) -> Image? {
        SecureArtworkMemoryCache.shared.image(for: url, maximumPixelSize: thumbnailSize)
            .map(SecureArtworkImagePolicy.image(from:))
    }

    /// Use real episode metadata, not a stand-in poster, on a cache miss or offline.
    private var identityTile: some View {
        VStack(spacing: VPSpace.micro) {
            Image(systemName: "arrow.down.circle.fill").font(.title3)
            Text(artwork.episode?.shortLabel ?? (isSeries ? "Episode" : "Movie"))
                .font(.system(.headline, design: .rounded))
                .monospacedDigit()
        }
        .foregroundStyle(VPColor.textSecondary)
        .dynamicTypeSize(...DynamicTypeSize.large)
    }
}
