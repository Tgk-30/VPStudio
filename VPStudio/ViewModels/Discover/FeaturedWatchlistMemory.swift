import Foundation

/// Which of the Featured banner's titles are in the Watchlist, remembered beside the app's
/// other browser state. The banner's button used to be the only one to know, so every button
/// built anew (a rebuilt Home, the banner turning to a title) showed the plus until its own
/// read had answered, and then changed to the tick. It starts from here instead.
///
/// The whole lineup is read together, once per lineup and again after any change to the
/// library, also while no Home is mounted: a title saved in Library has its tick on return.
@MainActor @Observable
final class FeaturedWatchlistMemory {
    typealias Read = @MainActor (DatabaseManager, [String]) async throws -> [String: Bool]

    private(set) var saved: [String: Bool] = [:]
    @ObservationIgnored private var lineup: [String] = []
    @ObservationIgnored private var database: DatabaseManager?
    @ObservationIgnored private var worker: Task<Void, Never>?
    /// Counts everything that makes a read in progress out of date.
    @ObservationIgnored private var revision: UInt64 = 0
    @ObservationIgnored private let read: Read

    init(center: NotificationCenter = .default, read: @escaping Read = FeaturedWatchlistMemory.memberships) {
        self.read = read
        // Never removed: this lives as long as the app does. A test's copy leaves a call that does nothing.
        center.addObserver(forName: .libraryDidChange, object: nil, queue: nil) { [weak self] _ in
            Task { @MainActor [weak self] in self?.libraryChanged() }
        }
    }

    /// The titles the banner goes through now. Answers for any other title are dropped.
    @discardableResult
    func learn(_ titles: [String], in database: DatabaseManager) -> Task<Void, Never>? {
        guard titles != lineup || database !== self.database else { return worker }
        if database !== self.database { saved = [:] }
        self.database = database
        lineup = titles
        let kept = saved.filter { titles.contains($0.key) }
        if kept != saved { saved = kept }
        return refresh()
    }

    /// The button read or wrote this itself, so it is newer than any read in progress here.
    func note(_ membership: DiscoverFeaturedWatchlistMembership) {
        guard lineup.contains(membership.titleID), saved[membership.titleID] != membership.saved else { return }
        saved[membership.titleID] = membership.saved
        if worker != nil { revision &+= 1 }
    }

    func reset() {
        worker?.cancel()
        worker = nil
        revision &+= 1
        lineup = []
        database = nil
        if !saved.isEmpty { saved = [:] }
    }

    private func libraryChanged() {
        guard database != nil, !lineup.isEmpty else { return }
        refresh()
    }

    @discardableResult
    private func refresh() -> Task<Void, Never>? {
        revision &+= 1
        if let worker { return worker }
        let task = Task { [weak self] in
            // A change during a read asks for another one; the overtaken answer is not shown.
            while !Task.isCancelled, let self, let database = self.database {
                let asked = self.revision, titles = self.lineup
                let answers = titles.isEmpty ? [:] : try? await self.read(database, titles)
                guard !Task.isCancelled else { return }
                guard asked == self.revision else { continue }
                if let answers {
                    let next = self.saved.merging(answers) { _, new in new }
                    if next != self.saved { self.saved = next }
                }
                break
            }
            if !Task.isCancelled { self?.worker = nil }
        }
        worker = task
        return task
    }

    /// The same membership query as a poster's menu, for all titles in one snapshot. One title
    /// that cannot be read keeps what was known of it.
    static func memberships(in database: DatabaseManager, of titles: [String]) async throws -> [String: Bool] {
        try await database.readSnapshot { db in
            var found: [String: Bool] = [:]
            for id in titles {
                if let lists = try? DatabaseManager.posterMembership(in: db, mediaID: id) { found[id] = lists[.watchlist] }
            }
            return found
        }
    }
}
