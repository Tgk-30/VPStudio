import Foundation
import Observation

enum ServiceTitleSort: String, CaseIterable, Identifiable {
    case popular = "Popular", newest = "Newest", oldest = "Oldest"
    var id: String { rawValue }

    func parameter(_ type: MediaType) -> String {
        if self == .popular { return "popularity.desc" }
        let key = type == .movie ? "primary_release_date" : "first_air_date"
        return key + (self == .oldest ? ".asc" : ".desc")
    }
}

/// One artwork row on a universe page, like Disney+'s hub rows.
struct UniverseShelf: Identifiable, Hashable, Sendable {
    let id: String
    let title: String
    let type: MediaType
    let sort: ServiceTitleSort

    static func rows(for service: StreamingService) -> [Self] {
        var rows: [Self] = []
        if !service.movies.isEmpty { rows.append(Self(id: "movies", title: "Popular Movies", type: .movie, sort: .popular)) }
        if !service.series.isEmpty { rows.append(Self(id: "series", title: "Popular Series", type: .series, sort: .popular)) }
        if let type = rows.first?.type { rows.append(Self(id: "newest", title: "Newest", type: type, sort: .newest)) }
        return rows
    }
}

/// The last guide selection that actually reached Details. No playback
/// progress, credentials or executable route is kept with the bookmark.
struct FranchiseVisit: Identifiable {
    let id = UUID()
    let authority: PlaybackTrackingAuthority
    let guideID: String
    let order: FranchiseGuide.Order
    let continuity: String?
    let length: FranchiseTimeline.Length
    let storyID: String?
    let storyName: String?
    let storyKind: FranchiseStory.Kind?
    let isDestination: Bool
    let entry: FranchiseTimeline.Entry
    let title: String
    let posterURL: URL?

    func guide(in directory: [FranchiseGuide]) -> FranchiseGuide? {
        directory.first { $0.id == guideID && $0.orders.contains(where: { $0.id == order.id }) }
    }

    func locate(in timeline: FranchiseTimeline) -> FranchiseTimeline.Entry? {
        guard timeline.id == guideID, timeline.order.id == order.id else { return nil }
        guard let row = timeline.counterpart(of: entry) else { return nil }
        if let storyID {
            guard let story = timeline.stories.first(where: { $0.id == storyID && $0.kind == storyKind }),
                  (isDestination ? story.destination : story.steps).contains(row) else { return nil }
        } else if let continuity, row.continuityId != continuity {
            return nil
        }
        return row
    }
}

/// A workspace per local catalog configuration. It lives above the browser
/// window, but never persists service IDs, selections or credentials to disk.
@MainActor @Observable
final class ServiceBrowser {
    enum Screen: Hashable {
        case home, directory, service(StreamingService), universe(StreamingService, ServiceUniverse)
        case franchises, guide(FranchiseGuide)
    }

    let region: CatalogLocale.Region
    let tmdb: TMDBService?
    let guides: FranchiseDirectory
    private(set) var services: [StreamingService] = []
    private(set) var franchises: [FranchiseGuide] = []
    private(set) var path: [Screen] = []
    var screen: Screen { path.last ?? .home }
    private(set) var titles: [MediaPreview] = []
    /// One popular title per universe of the open service, for its card art.
    private(set) var showcases: [String: MediaPreview] = [:]
    private var showcaseOwner: String?
    /// Rows of the open universe page, by `UniverseShelf.id`.
    private(set) var shelves: [String: [MediaPreview]] = [:]
    /// Watch-order banners from TMDB collections, kept for this workspace.
    private(set) var guideArt: [String: URL] = [:]
    private var guideArtRequests: Set<String> = []
    /// The service listing a universe was opened from, restored on Back.
    private struct ServiceListing {
        let titles: [MediaPreview]
        let nextPage: Int?
        let anchor: String?
        let mediaType: MediaType
        let sort: ServiceTitleSort
        let studio: CatalogStudio?
        let completed: Date?
    }
    private var serviceListing: ServiceListing?
    var universeAnchor: String?
    private(set) var timeline: FranchiseTimeline?
    var mediaType: MediaType = .movie { didSet { if mediaType != oldValue { clearTitles() } } }
    var sort: ServiceTitleSort = .popular { didSet { if sort != oldValue { clearTitles() } } }
    var studio: CatalogStudio? { didSet { if studio != oldValue { clearTitles() } } }
    var orderID = "" { didSet { if orderID != oldValue { changeOrder() } } }
    private(set) var plan = FranchiseTimeline.Plan(items: [], continuity: nil, length: .full)
    private(set) var locatedPosition: Int?
    private(set) var locationUnavailable = false
    private struct OrderChange {
        let anchor: FranchiseTimeline.Entry?
        let continuity: String?
        let length: FranchiseTimeline.Length
    }
    private var pendingOrder: OrderChange?
    var continuity: String? {
        didSet {
            guard continuity != oldValue else { return }
            rebuildPlan(plan.length)
            timelineAnchor = nil
            locatedPosition = nil
            locationUnavailable = false
            returnedPosition = nil
            opening = nil
            failedEntry = nil
        }
    }
    private(set) var storyID: String?
    var story: FranchiseStory? {
        guard let storyID else { return nil }
        return timeline?.stories.first { $0.id == storyID }
    }
    var storyAnchor: Int?
    private(set) var storyUnavailable = false
    private var visit: FranchiseVisit?
    var visitID: UUID? { visit?.id }
    private var pendingVisit: UUID?
    private(set) var returnedPosition: Int?
    private(set) var returnUnavailable = false
    var serviceSearch = ""
    var franchiseSearch = "" { didSet { guideAnchor = nil } }
    var brandID: String? { didSet { guideAnchor = nil } }
    var titleAnchor: String?
    var timelineAnchor: Int?
    var directoryAnchor: String?
    var guideAnchor: String?
    var shelfAnchor: String?
    var opening: FranchiseTimeline.Entry? {
        didSet { openingID = opening == nil ? nil : UUID() }
    }
    private(set) var openingID: UUID?
    var failedEntry: Int?
    private(set) var nextPage: Int?
    private(set) var retryPage = false
    func hasLoaded(_ section: Section) -> Bool { completed[section] != nil }
    private(set) var loading: Set<Section> = []
    private(set) var failures: Set<Section> = []
    private(set) var revision = UUID()
    private var completed: [Section: Date] = [:]
    private var requests: [Section: UUID] = [:]
    private var retired = false
    enum Section { case services, franchises, titles, order, universes, shelves }

    init(region: CatalogLocale.Region, tmdb: TMDBService?, guides: FranchiseDirectory = FranchiseDirectory()) {
        self.region = region
        self.tmdb = tmdb
        self.guides = guides
    }

    /// `session` lets a mounted Home run on a URL protocol harness.
    static func local(_ configuration: MetadataProviderConfiguration, session: URLSession? = nil) -> ServiceBrowser? {
        // Service listings come from TMDB; curated watch orders need no key.
        guard configuration.yawfCatalog == nil, configuration.hasAnyProvider else { return nil }
        #if DEBUG && targetEnvironment(simulator)
        guard !FunctionalSimulatorQA.isEnabled else { return nil }
        #endif
        let service = configuration.tmdbApiKey.map {
            TMDBService(apiKey: $0, plan: configuration.tmdbPlan, locale: configuration.catalogLocale, session: session)
        }
        return ServiceBrowser(region: configuration.catalogLocale.region, tmdb: service)
    }

    func open(_ destination: Screen) {
        guard !retired, !path.contains(destination), path.count < 5 else { return }
        switch destination {
        case .service(let service):
            guard services.contains(service) else { return }
            mediaType = service.movies.isEmpty ? .series : .movie
            sort = .popular
            clearTitles()
            universeAnchor = nil
            if showcaseOwner != service.id { clearShowcases() }
        case .universe(let service, let universe):
            // A universe opens only from the service screen that lists it.
            guard screen == .service(service), service.universes.contains(universe) else { return }
            serviceListing = ServiceListing(titles: titles, nextPage: nextPage, anchor: titleAnchor, mediaType: mediaType,
                                            sort: sort, studio: studio, completed: completed[.titles])
            studio = nil
            mediaType = service.movies.isEmpty ? .series : .movie
            sort = .popular
            clearTitles()
            clearShelves()
        case .guide(let guide):
            guard franchises.contains(guide), let first = guide.orders.first else { return }
            orderID = guide.orders.first(where: { $0.id == "release" })?.id ?? first.id
            clearOrder()
        case .franchises:
            brandID = nil
            franchiseSearch = ""
            guideAnchor = nil
        case .directory:
            serviceSearch = ""
            directoryAnchor = nil
        case .home: return
        }
        invalidateRequests()
        path.append(destination)
    }

    func selectStory(_ id: String?) {
        guard !retired, case .guide = screen,
              id == nil || timeline?.stories.contains(where: { $0.id == id }) == true else { return }
        storyID = id
        returnedPosition = nil
        returnUnavailable = false
        storyUnavailable = false
        storyAnchor = nil
        opening = nil
        failedEntry = nil
    }

    private func rebuildPlan(_ length: FranchiseTimeline.Length) {
        plan = .init(items: timeline?.order.items ?? [], continuity: continuity, length: length)
    }

    func chooseLength(_ length: FranchiseTimeline.Length, revision: UUID) {
        guard !retired, timeline?.revision == revision, storyID == nil,
              plan.length != length, plan.lengths.contains(length) else { return }
        opening = nil
        failedEntry = nil
        rebuildPlan(length)
        timelineAnchor = nil
        locatedPosition = nil
        locationUnavailable = false
        returnedPosition = nil
    }

    /// Find is entirely local. Landing on a row is not a title lookup, a
    /// visit to Details or a watched mark. A retired sheet cannot jump.
    @discardableResult
    func locate(_ row: FranchiseTimeline.Entry, revision: UUID) -> Bool {
        guard !retired, storyID == nil, let timeline, timeline.revision == revision,
              timeline.order.items.contains(row) else { return false }
        opening = nil
        failedEntry = nil
        if !plan.rows.contains(row) {
            continuity = nil
            rebuildPlan(.full)
        }
        timelineAnchor = row.position
        locatedPosition = row.position
        locationUnavailable = false
        returnUnavailable = false
        return true
    }

    private func changeOrder() {
        // A second change during loading still refers to the last visible
        // guide. Starting at the top is not an implicit request for row 1.
        var change = pendingOrder
        if let timeline, storyID == nil {
            let row = plan.rows.first { $0.position == timelineAnchor }
            let atStart = row == plan.rows.first && locatedPosition == nil && returnedPosition != row?.position
            change = OrderChange(anchor: atStart ? nil : row.flatMap(timeline.counterpart),
                                 continuity: continuity, length: plan.length)
        }
        clearOrder()
        pendingOrder = change
    }

    func back() {
        if storyID != nil { selectStory(nil); return }
        guard let previous = path.popLast() else { return }
        invalidateRequests()
        if case .guide = previous { clearOrder() }
        if case .service = previous { studio = nil; clearTitles(); clearShowcases() }
        if case .universe = previous { clearShelves(); restoreServiceListing() }
    }

    private func clearShelves() {
        shelves = [:]
        requests[.shelves] = nil
        loading.remove(.shelves)
        failures.remove(.shelves)
        completed[.shelves] = nil
    }

    /// Loads one watch order's banner once. A failure can be retried by the next appearance.
    func loadGuideArt(_ guide: FranchiseGuide) async {
        guard !retired, let tmdb, guideArt[guide.id] == nil, guideArtRequests.insert(guide.id).inserted else { return }
        let url = try? await tmdb.guideArtwork(named: guide.name)
        guideArtRequests.remove(guide.id)
        guard !retired, let url else { return }
        guideArt[guide.id] = url
    }

    private func restoreServiceListing() {
        let listing = serviceListing
        serviceListing = nil
        guard let listing else { clearTitles(); return }
        // Each of these can clear titles, so put the listing back last.
        mediaType = listing.mediaType
        sort = listing.sort
        studio = listing.studio
        clearTitles()
        titles = listing.titles
        nextPage = listing.nextPage
        titleAnchor = listing.anchor
        completed[.titles] = listing.completed
    }

    private func clearShowcases() {
        showcases = [:]
        showcaseOwner = nil
        requests[.universes] = nil
        loading.remove(.universes)
        failures.remove(.universes)
        completed[.universes] = nil
    }

    func retire() {
        retired = true
        forgetVisit()
        path.removeAll()
        invalidateRequests()
        services = []
        studio = nil
        franchises = []
        serviceListing = nil
        guideArt = [:]
        guideArtRequests = []
        clearTitles()
        clearShowcases()
        clearShelves()
        clearOrder()
    }

    func forgetVisit() {
        visit = nil
        pendingVisit = nil
        returnedPosition = nil
        returnUnavailable = false
        opening = nil
    }

    func verifiedVisit(_ id: UUID, privacy: () async -> PlaybackTrackingAuthority?) async -> FranchiseVisit? {
        let owner = revision
        guard !retired, visitID == id else { return nil }
        let authority = await privacy()
        guard !Task.isCancelled, owner == revision, let visit, visit.id == id else { return nil }
        guard visit.authority == authority, visit.guide(in: franchises) != nil else {
            forgetVisit()
            return nil
        }
        return visit
    }

    /// Only an explicit return should change the starting order. A regular
    /// guide button still opens Release, even for the last visited guide.
    func returnToVisit(_ id: UUID, privacy: () async -> PlaybackTrackingAuthority?) async {
        guard let visit = await verifiedVisit(id, privacy: privacy),
              let guide = visit.guide(in: franchises) else { return }
        switch screen {
        case .franchises, .service: break
        default: return
        }
        open(.guide(guide))
        guard screen == .guide(guide) else { return }
        orderID = visit.order.id
        pendingVisit = id
    }

    private func restoreVisit(in result: FranchiseTimeline) {
        guard let visit, visit.guideID == result.id, visit.order.id == result.order.id else { return }
        let requested = pendingVisit == visit.id
        pendingVisit = nil
        guard let row = visit.locate(in: result) else {
            returnUnavailable = requested || returnedPosition != nil
            returnedPosition = nil
            self.visit = nil
            return
        }
        if requested {
            continuity = result.continuities.first { $0.id == visit.continuity }?.id
            rebuildPlan(visit.length)
            if visit.storyID == nil, !plan.rows.contains(row) { rebuildPlan(.full) }
            if let id = visit.storyID {
                storyID = id
                storyAnchor = row.position
            }
            if plan.rows.contains(row) { timelineAnchor = row.position }
        }
        if requested || returnedPosition != nil { returnedPosition = row.position }
    }

    private func invalidateRequests() {
        revision = UUID()
        requests.removeAll()
        loading.removeAll()
        opening = nil
        failedEntry = nil
    }

    private func clearTitles() {
        retryPage = false
        requests[.titles] = nil
        loading.remove(.titles)
        failures.remove(.titles)
        completed[.titles] = nil
        titleAnchor = nil
        titles = []
        nextPage = nil
    }

    private func clearOrder() {
        pendingOrder = nil
        locatedPosition = nil
        locationUnavailable = false
        pendingVisit = nil
        returnedPosition = nil
        returnUnavailable = false
        requests[.order] = nil
        loading.remove(.order)
        failures.remove(.order)
        completed[.order] = nil
        opening = nil
        failedEntry = nil
        continuity = nil
        timelineAnchor = nil
        storyID = nil
        storyAnchor = nil
        storyUnavailable = false
        timeline = nil
        rebuildPlan(.full)
        revision = UUID()
    }

    func refresh(force: Bool = false) async {
        switch screen {
        case .home, .directory: await load(.services, force: force)
        case .franchises: await load(.franchises, force: force)
        case .service(let service):
            async let page: Void = load(.titles, force: force)
            async let art: Void = service.universes.isEmpty ? () : load(.universes, force: force)
            if !service.collections.isEmpty { await load(.franchises, force: force) }
            await page
            await art
        case .universe(_, let universe):
            async let page: Void = load(.titles, force: force)
            async let rows: Void = load(.shelves, force: force)
            if !universe.guides.isEmpty { await load(.franchises, force: force) }
            await page
            await rows
        case .guide: await load(.order, force: force)
        }
    }

    func load(_ section: Section, force: Bool = false, more: Bool = false, now: Date = .now) async {
        guard !retired, !Task.isCancelled, !more || section == .titles && nextPage != nil else { return }
        if !force && !more, let stamp = completed[section], (0..<21_600).contains(now.timeIntervalSince(stamp)) { return }
        if more && loading.contains(.titles) { return }
        let request = UUID()
        requests[section] = request
        loading.insert(section)
        failures.remove(section)
        defer {
            if requests[section] == request {
                requests[section] = nil
                loading.remove(section)
            }
        }
        func current() -> Bool { requests[section] == request && !Task.isCancelled && !retired }
        do {
            switch section {
            case .services:
                guard let tmdb else { return }
                let result = try await tmdb.streamingServices()
                guard current() else { return }
                services = result
            case .franchises:
                let index = try await guides.list()
                guard current() else { return }
                franchises = index
                if let visit, visit.guide(in: index) == nil { forgetVisit() }
            case .universes:
                guard let tmdb, case .service(let service) = screen, !service.universes.isEmpty else { return }
                let types: [MediaType] = (service.movies.isEmpty ? [] : [.movie]) + (service.series.isEmpty ? [] : [.series])
                // One chain per card, all at once: this service's popular
                // movie, then series, then the credit's most popular title
                // anywhere. A card whose art still fails keeps opening.
                let picks = await withTaskGroup(of: (String, MediaPreview?, Bool).self) { group in
                    for universe in service.universes {
                        group.addTask {
                            var reached = false
                            // Leaving the service cancels this load: stop before
                            // each fallback instead of reading a cancelled request
                            // as a miss and asking TMDB again.
                            for type in types {
                                guard !Task.isCancelled else { return (universe.id, nil, false) }
                                guard let page = try? await tmdb.serviceTitles(service, type: type, page: 1, sort: .popular,
                                                                               studio: nil, universe: universe) else { continue }
                                reached = true
                                if let pick = page.items.first(where: { $0.backdropURL != nil }) { return (universe.id, pick, true) }
                            }
                            guard !Task.isCancelled else { return (universe.id, nil, false) }
                            if let pick = try? await tmdb.universeArtwork(universe, type: types.first ?? .movie) {
                                return (universe.id, pick, true)
                            }
                            return (universe.id, nil, reached)
                        }
                    }
                    var picks: [(String, MediaPreview?, Bool)] = []
                    for await pick in group { picks.append(pick) }
                    return picks
                }
                guard current(), screen == .service(service) else { return }
                for (id, preview, _) in picks { if let preview { showcases[id] = preview } }
                showcaseOwner = service.id
                if !picks.contains(where: { $0.2 }) { throw URLError(.cannotLoadFromNetwork) }
            case .shelves:
                guard let tmdb, case .universe(let service, let universe) = screen else { return }
                let rows = UniverseShelf.rows(for: service)
                let results = await withTaskGroup(of: (String, [MediaPreview]?).self) { group in
                    for row in rows {
                        group.addTask {
                            let page = try? await tmdb.serviceTitles(service, type: row.type, page: 1, sort: row.sort,
                                                                     studio: nil, universe: universe)
                            return (row.id, page?.items)
                        }
                    }
                    var results: [(String, [MediaPreview]?)] = []
                    for await result in group { results.append(result) }
                    return results
                }
                guard current(), screen == .universe(service, universe) else { return }
                for (id, items) in results { if let items { shelves[id] = items } }
                if results.contains(where: { $0.1 == nil }) {
                    // A partial refresh must invalidate even a prior fresh stamp.
                    completed[.shelves] = nil
                    throw URLError(.cannotLoadFromNetwork)
                }
            case .titles:
                let service: StreamingService, universe: ServiceUniverse?
                switch screen {
                case .service(let listed): (service, universe) = (listed, nil)
                case .universe(let listed, let hub): (service, universe) = (listed, hub)
                default: return
                }
                guard let tmdb else { return }
                retryPage = more
                let requestedType = mediaType, requestedSort = sort, requestedStudio = universe == nil ? studio : nil
                let page = more ? nextPage ?? 1 : 1
                let result = try await tmdb.serviceTitles(service, type: requestedType, page: page,
                                                          sort: requestedSort, studio: requestedStudio, universe: universe)
                guard current(), mediaType == requestedType, sort == requestedSort, studio == requestedStudio else { return }
                var seen = more ? Set(titles.map(\.id)) : []
                let unique = result.items.filter { seen.insert($0.id).inserted }
                if more { titles += unique } else { titles = unique }
                nextPage = !unique.isEmpty && page < result.totalPages ? page + 1 : nil
            case .order:
                guard case .guide(let guide) = screen else { return }
                let order = orderID
                let result = try await guides.timeline(guide, order: order)
                guard current(), order == orderID else { return }
                opening = nil
                failedEntry = nil
                // Positions are only stable within this response. A new
                // release can renumber every entry in the chronology.
                let prior = timeline
                timeline = result
                if let pendingOrder { continuity = pendingOrder.continuity }
                if let continuity, !result.continuities.contains(where: { $0.id == continuity })
                    || !result.order.items.contains(where: { $0.continuityId == continuity }) {
                    self.continuity = nil
                }
                rebuildPlan(pendingOrder?.length ?? plan.length)
                if let anchor = pendingOrder?.anchor {
                    if let match = result.counterpart(of: anchor), plan.rows.contains(match) {
                        timelineAnchor = match.position
                        locatedPosition = match.position
                    } else {
                        locationUnavailable = true
                    }
                }
                pendingOrder = nil
                if let prior {
                    func restored(_ position: Int?) -> FranchiseTimeline.Entry? {
                        guard let position, let row = prior.order.items.first(where: { $0.id == position }) else { return nil }
                        return result.counterpart(of: row)
                    }
                    timelineAnchor = restored(timelineAnchor).flatMap { plan.rows.contains($0) ? $0.position : nil }
                    if let position = locatedPosition {
                        locatedPosition = restored(position).flatMap { plan.rows.contains($0) ? $0.position : nil }
                        locationUnavailable = locatedPosition == nil
                    }
                    if let story {
                        storyAnchor = restored(storyAnchor).flatMap { row in
                            story.steps.contains(row) || story.destination.contains(row) ? row.position : nil
                        }
                    } else if storyID != nil {
                        selectStory(nil)
                        storyUnavailable = true
                    }
                }
                restoreVisit(in: result)
            }
            if !more { completed[section] = now }
        } catch {
            if current() { failures.insert(section) }
        }
    }

    @discardableResult
    func resolve(_ entry: FranchiseTimeline.Entry,
                 privacy: () async -> PlaybackTrackingAuthority? = { nil },
                 present: (DiscoverDetailRoute) -> Bool = { _ in true }) async -> DiscoverDetailRoute? {
        guard !retired, case .guide(let guide) = screen, timeline?.id == guide.id,
              let order = timeline?.order, order.id == orderID, opening == entry, let openingID else { return nil }
        if let story {
            guard story.steps.contains(entry) || story.destination.contains(entry) else { opening = nil; return nil }
        } else {
            guard storyID == nil, plan.rows.contains(entry) else { opening = nil; return nil }
        }
        let owner = revision
        let selected = continuity
        func current() -> Bool {
            owner == revision && !retired && !Task.isCancelled && orderID == order.id && continuity == selected
                && self.openingID == openingID
        }
        failedEntry = nil
        defer { if current() { opening = nil } }
        do {
            let authority = await privacy()
            guard current() else { return nil }
            if let visit, visit.authority != authority {
                self.visit = nil
                returnedPosition = nil
            }
            let preview = try await guides.resolve(entry, in: guide.id, allowsTMDB: tmdb != nil)
            guard current() else { return nil }
            let confirmed = await privacy()
            guard current() else { return nil }
            guard confirmed == authority else { forgetVisit(); return nil }
            let route = DiscoverDetailRoute(preview: preview, initialAction: preview.requestsExactGuideSeason ? .browseEpisodes : .none)
            guard present(route) else { return nil }
            if current(), let authority, let selectedOrder = guide.orders.first(where: { $0.id == order.id }) {
                visit = FranchiseVisit(authority: authority, guideID: guide.id, order: selectedOrder,
                    continuity: selected, length: plan.length, storyID: storyID, storyName: story?.name, storyKind: story?.kind,
                    isDestination: story?.destination.contains(entry) == true, entry: entry,
                    title: preview.title, posterURL: preview.posterURL)
                returnedPosition = entry.position
                returnUnavailable = false
            }
            return route
        } catch {
            if current() { failedEntry = entry.position }
            return nil
        }
    }
}
