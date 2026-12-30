import Foundation
import Observation

/// Banner extras (logo, synopsis, genres, runtime, rating) for Featured
/// titles, fetched one title at a time as the banner shows it. A failed read
/// isn't retried until the provider changes; the banner keeps its plain copy.
@MainActor @Observable
final class DiscoverFeaturedDetails {
    static let capacity = 48

    private(set) var byTitle: [String: FeaturedTitleDetails] = [:]
    @ObservationIgnored private var attempted: Set<String> = []
    @ObservationIgnored private var order: [String] = []
    /// Bumped by `reset`. Observed: the banner asks again for the title it
    /// already shows when the provider changes.
    private(set) var generation: UInt64 = 0

    static func key(for item: MediaPreview) -> String { "\(item.type.rawValue)|\(item.id)" }

    func details(for item: MediaPreview) -> FeaturedTitleDetails? { byTitle[Self.key(for: item)] }

    /// A new provider can describe a different catalog; drop everything,
    /// including replies still in flight.
    func reset() {
        generation &+= 1
        attempted = []
        order = []
        if !byTitle.isEmpty { byTitle = [:] }
    }

    /// Loads the given titles in order, each at most once per provider.
    func load(_ items: [MediaPreview], using provider: (any MetadataProvider)?) async {
        guard let provider else { return }
        let started = generation
        for item in items {
            let key = Self.key(for: item)
            guard !attempted.contains(key) else { continue }
            attempted.insert(key)
            let details = await Self.read(item, from: provider)
            guard generation == started else { return }
            // A banner that moved on cancels its read; that isn't a failure.
            if Task.isCancelled { attempted.remove(key); return }
            guard let details, details.titleID == item.id, details.type == item.type else { continue }
            store(details, for: key)
        }
    }

    /// TMDB's banner read when the catalog has one, else the title's
    /// ordinary (response-cached) detail.
    private static func read(_ item: MediaPreview, from provider: any MetadataProvider) async -> FeaturedTitleDetails? {
        if let details = try? await provider.getFeaturedDetails(for: item) { return details }
        guard !Task.isCancelled, let detail = try? await provider.getDetail(id: item.id, type: item.type),
              detail.type == item.type else { return nil }
        return FeaturedTitleDetails(titleID: item.id, type: item.type, detail: detail)
    }

    private func store(_ details: FeaturedTitleDetails, for key: String) {
        if byTitle[key] == nil { order.append(key) }
        byTitle[key] = details
        while order.count > Self.capacity {
            let evicted = order.removeFirst()
            byTitle[evicted] = nil
            attempted.remove(evicted)
        }
    }
}
