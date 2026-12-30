import Foundation
import Observation

enum DownloadsWorkspaceTab: String, CaseIterable {
    case watch = "Watch"
    case manage = "Manage"

    var icon: String {
        switch self {
        case .watch: "play.rectangle"
        case .manage: "arrow.down.circle"
        }
    }
}

enum DownloadWatchSeason: Hashable {
    case numbered(Int)
    case other

    fileprivate init(task: DownloadTask) {
        if let number = task.seasonNumber, number >= 0 {
            self = .numbered(number)
        } else {
            self = .other
        }
    }

    var title: String {
        switch self {
        case .numbered(0): "Specials"
        case .numbered(let number): "Season \(number)"
        case .other: "Other episodes"
        }
    }
}

/// Only groups the Watch shelf's already verified copies. In particular,
/// search sees the full match set and files without coordinates stay reachable.
struct DownloadWatchSeasonSlice {
    struct Option: Identifiable, Equatable {
        let id: DownloadWatchSeason
        let fileCount: Int

        var fileCountLabel: String { fileCount == 1 ? "1 saved file" : "\(fileCount) saved files" }
    }

    let options: [Option]
    let selected: Option?
    let visibleTasks: [DownloadTask]

    init(tasks: [DownloadTask], preferred: DownloadWatchSeason?, groupsBySeason: Bool,
         activitySeason: @autoclosure () -> DownloadWatchSeason? = nil) {
        if groupsBySeason {
            let buckets = Dictionary(grouping: tasks, by: DownloadWatchSeason.init(task:))
            if buckets.count > 1 {
                let regularSeasons = buckets.keys.compactMap { key -> Int? in
                    guard case .numbered(let number) = key, number > 0 else { return nil }
                    return number
                }.sorted().map(DownloadWatchSeason.numbered)
                let order = regularSeasons + [DownloadWatchSeason.numbered(0), .other]
                let options = order.compactMap { key in buckets[key].map { Option(id: key, fileCount: $0.count) } }
                let choice = options.first(where: { $0.id == preferred })
                let activity = choice == nil ? activitySeason() : nil
                if let selected = choice ?? options.first(where: { $0.id == activity }) ?? options.first {
                    self.options = options
                    self.selected = selected
                    visibleTasks = buckets[selected.id] ?? []
                    return
                }
            }
        }
        options = []
        selected = nil
        visibleTasks = tasks
    }

    /// Use only the checked activity from the current Downloads snapshot.
    /// A restored checkpoint cannot prefer a file outside this collection
    /// or an edition that has replaced it under the same transfer ID.
    static func seasonFromActivity(in tasks: [DownloadTask], resumes: [String: DownloadWatchResume],
                                   headline: DownloadWatchSuggestion?) -> DownloadWatchSeason? {
        var latest: DownloadWatchResume?
        for task in tasks where task.mediaType == MediaType.series.rawValue && DownloadWatchCatalog.isReady(task) {
            if let headline, DownloadWatchCatalog.isSameCopy(headline.task, task) {
                return .init(task: task)
            }
            guard let resume = resumes[task.id], resume.episode != nil,
                  DownloadWatchCatalog.isSameCopy(resume.task, task) else { continue }
            if let latest {
                let stamp = resume.checkpoint.watchedAt
                let previous = latest.checkpoint.watchedAt
                guard stamp > previous || (stamp == previous && task.id < latest.task.id) else { continue }
            }
            latest = resume
        }
        return latest.map { .init(task: $0.task) }
    }
}

/// The browser window is recreated after playback. Keep these choices in the
/// app session, not in the view or on disk.
@MainActor
@Observable
final class DownloadsBrowseWorkspace {
    var selectedTab: DownloadsWorkspaceTab?
    private(set) var watchSearch = ""
    private(set) var watchQuery = LibraryTextFilter.Query("")
    private(set) var watchScope: UInt64 = 0
    private var watchSeasons: [String: DownloadWatchSeason] = [:]
    let watchViewport = DownloadWatchViewport()
    #if os(visionOS)
    private(set) var watchesNative3DOnly = false
    let native3D = DownloadNative3DCollection()

    func selectNative3D(_ enabled: Bool) {
        guard enabled != watchesNative3DOnly else { return }
        watchesNative3DOnly = enabled
        resetWatchViewport()
    }
    #endif

    func selectInitialTab(readyCount: Int) {
        if selectedTab == nil { selectedTab = readyCount > 0 ? .watch : .manage }
    }

    func updateWatchSearch(_ text: String) {
        let query = LibraryTextFilter.Query(text, acceptsEpisodeLabels: true)
        if query != watchQuery {
            resetWatchViewport()
        }
        watchSearch = text
        watchQuery = query
    }

    func watchSeason(for mediaID: String) -> DownloadWatchSeason? {
        watchSeasons[mediaID]
    }

    func selectWatchSeason(_ season: DownloadWatchSeason, for mediaID: String) {
        // Keep the title's scroll target intact when its list changes size.
        watchSeasons[mediaID] = season
    }

    func clearWatchState() {
        watchSearch = ""
        watchQuery = .init("")
        watchSeasons.removeAll()
        #if os(visionOS)
        watchesNative3DOnly = false
        native3D.invalidate()
        #endif
        resetWatchViewport()
    }

    func reset() {
        selectedTab = nil
        clearWatchState()
    }

    private func resetWatchViewport() {
        watchScope &+= 1
        watchViewport.reset(to: watchScope)
    }
}

/// Window-local ownership of a Play, Resume or Play Next file check.
@MainActor
@Observable
final class DownloadPlaybackPreparation {
    struct Attempt: Equatable {
        let id = UUID()
        let title: String
        let dataGeneration: UInt64
    }

    private(set) var active: Attempt?
    @ObservationIgnored private var task: Task<Void, Never>?

    @discardableResult
    func start(title: String, dataGeneration: UInt64,
               perform: @escaping @MainActor (Attempt) async -> Void) -> Task<Void, Never>? {
        guard active == nil else { return nil }
        let attempt = Attempt(title: title, dataGeneration: dataGeneration)
        active = attempt
        let worker = Task { [weak self] in
            guard !Task.isCancelled, self?.active == attempt else { return }
            defer {
                if self?.active == attempt {
                    self?.active = nil
                    self?.task = nil
                }
            }
            await perform(attempt)
        }
        task = worker
        return worker
    }

    func owns(_ attempt: Attempt, dataGeneration: UInt64) -> Bool {
        active == attempt && attempt.dataGeneration == dataGeneration
    }

    func cancel(id: UUID? = nil) {
        guard let active, id == nil || active.id == id else { return }
        let old = task
        self.active = nil
        task = nil
        old?.cancel()
    }

    func cancelIfStale(dataGeneration: UInt64) {
        if let active, active.dataGeneration != dataGeneration {
            cancel(id: active.id)
        }
    }
}

enum DownloadWatchScrollTarget: Hashable {
    case top
    case continueWatching
    case title(String)

    var isTitle: Bool {
        if case .title = self { true } else { false }
    }
}

/// Non-observable: scrolling must not invalidate the Downloads screen.
@MainActor
final class DownloadWatchViewport {
    private struct Surface {
        let owner: UUID
        let targets: [DownloadWatchScrollTarget]
        let index: [DownloadWatchScrollTarget: Int]
        let hasTitles: Bool
        var waitsForHeadline: Bool

        init(owner: UUID, targets: [DownloadWatchScrollTarget], waitsForHeadline: Bool) {
            self.owner = owner
            self.targets = targets
            self.waitsForHeadline = waitsForHeadline
            index = Dictionary(targets.enumerated().map { ($0.element, $0.offset) },
                               uniquingKeysWith: { first, _ in first })
            hasTitles = targets.contains(where: \.isTitle)
        }
    }

    private var scope: UInt64 = 0
    private var surface: Surface?
    private var candidates: [DownloadWatchScrollTarget] = []

    func attach(owner: UUID, scope: UInt64, targets: [DownloadWatchScrollTarget],
                headlinePending: Bool = false) -> DownloadWatchScrollTarget? {
        guard scope == self.scope else { return nil }
        let waitsForHeadline = headlinePending && candidates.first == .continueWatching
            && !targets.contains(.continueWatching)
        let next = Surface(owner: owner, targets: targets, waitsForHeadline: waitsForHeadline)
        surface = next
        // Ready rows can arrive before the saved position. Neither that layout
        // nor a heading-only load can settle an absent bookmark yet.
        guard next.hasTitles, !next.waitsForHeadline else { return nil }
        guard let target = candidates.first(where: { next.index[$0] != nil }) else {
            candidates = []
            return nil
        }
        remember(target, on: next)
        return target
    }

    func rememberVisible(_ targets: [DownloadWatchScrollTarget], owner: UUID) {
        guard let surface, surface.owner == owner, surface.hasTitles, !surface.waitsForHeadline,
              let first = targets.compactMap({ surface.index[$0] }).min() else { return }
        remember(surface.targets[first], on: surface)
    }

    func waitsForHeadline(owner: UUID) -> Bool {
        surface?.owner == owner && surface?.waitsForHeadline == true
    }

    func owns(owner: UUID) -> Bool { surface?.owner == owner }

    func cancelHeadlineRestore(owner: UUID) {
        guard waitsForHeadline(owner: owner) else { return }
        surface?.waitsForHeadline = false
        candidates = [.top]
    }

    func detach(owner: UUID) {
        if surface?.owner == owner { surface = nil }
    }

    func reset(to scope: UInt64) {
        self.scope = scope
        surface = nil
        candidates = []
    }

    private func remember(_ target: DownloadWatchScrollTarget, on surface: Surface) {
        guard let index = surface.index[target] else { return }
        candidates = [target]
        guard target != .top else { return }
        if target == .continueWatching {
            // Once the lookup settles, an absent headline falls back to the heading.
            candidates.append(.top)
            return
        }
        if index + 1 < surface.targets.count { candidates.append(surface.targets[index + 1]) }
        if index > 0 { candidates.append(surface.targets[index - 1]) }
    }
}
