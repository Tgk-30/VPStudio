import Foundation

/// A publisher path references entries in the same guide. No route URL,
/// title guesses or extra title requests are needed to browse it.
struct FranchiseStory: Identifiable, Sendable {
    typealias Entry = FranchiseTimeline.Entry

    enum Kind: String, Decodable, CaseIterable, Sendable {
        case character, theme, prep
    }

    let id: String
    let kind: Kind
    let name: String
    let summary: String?
    let steps: [Entry]
    let destination: [Entry]

    static func matching(_ stories: [Self], query: String) -> [Self] {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !term.isEmpty else { return stories }
        return stories.filter { story in
            story.name.localizedStandardContains(term)
                || story.steps.contains { $0.title.localizedStandardContains(term) }
                || story.destination.contains { $0.title.localizedStandardContains(term) }
        }
    }

    private struct Record: Decodable {
        let id: String
        let kind: Kind
        let name: String
        let description: String?
        let titleIds: [String]
        let targetTitleId: String?
    }

    // Optional editorial data can evolve independently of the full order.
    private struct Candidate: Decodable {
        let value: Record?
        init(from decoder: Decoder) throws { value = try? Record(from: decoder) }
    }

    static func decode(from decoder: Decoder, entries: [Entry]) -> [Self] {
        guard entries.count <= 2_000, !entries.isEmpty,
              var list = try? decoder.unkeyedContainer(), let count = list.count,
              (1...200).contains(count) else { return [] }
        var records = [Record]()
        for _ in 0..<count {
            guard let candidate = try? list.decode(Candidate.self) else { return [] }
            if let record = candidate.value, CatalogText.slug(record.id), CatalogText.valid(record.name),
               (1...2_000).contains(record.titleIds.count) { records.append(record) }
        }
        let grouped = Dictionary(grouping: entries, by: \.titleId)
        let byID = Dictionary(grouping: records, by: \.id)
        var result = [Self]()
        for record in records where byID[record.id]?.count == 1 {
            var used = Set<Int>()
            func resolve(_ references: [String]) -> [Entry]? {
                var steps = [Entry]()
                for reference in references {
                    guard let matches = rows(for: reference, in: grouped),
                          matches.allSatisfy({ used.insert($0.position).inserted }) else { return nil }
                    steps += matches
                }
                return steps
            }
            // Never present a truncated story or quietly substitute another
            // season. The original order stays available if a path is stale.
            guard let steps = resolve(record.titleIds),
                  let destination = resolve(record.targetTitleId.map { [$0] } ?? []) else { continue }
            result.append(Self(id: record.id, kind: record.kind, name: record.name,
                summary: record.description.flatMap { CatalogText.valid($0) ? $0 : nil },
                steps: steps, destination: destination))
        }
        return result
    }

    private static func rows(for reference: String, in index: [String: [Entry]]) -> [Entry]? {
        guard reference.utf8.count <= 186 else { return nil }
        let parts = reference.split(separator: "#", omittingEmptySubsequences: false)
        guard let slug = parts.first, CatalogText.slug(String(slug)), let entries = index[String(slug)] else { return nil }
        if parts.count == 2 {
            guard let season = Int(parts[1]), (0...10_000).contains(season), String(season) == parts[1] else { return nil }
            let exact = entries.filter { $0.season == season && $0.kind == "series" }
            return exact.count == 1 ? exact : nil
        }
        guard parts.count == 1 else { return nil }
        let whole = entries.filter { $0.season == nil }
        if !whole.isEmpty { return whole.count == 1 ? whole : nil }
        // Some guides list a show only as separate seasons. A bare show ID
        // means the whole series, not whichever season happens to come first.
        guard entries.allSatisfy({ $0.kind == "series" }),
              Set(entries.compactMap(\.season)).count == entries.count else { return nil }
        return entries.sorted { ($0.season ?? 0) < ($1.season ?? 0) }
    }
}
