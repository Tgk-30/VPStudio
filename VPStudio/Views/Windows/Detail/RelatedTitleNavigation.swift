import Foundation

enum RelatedTitleScope: Hashable, Sendable {
    case discover, collection, search, library, calendar
}

/// In-memory route identity. A new title at the same browser root or another
/// occurrence of the same series cannot consume this return.
struct DetailBrowserOrigin: Equatable {
    let context: RelatedTitleNavigation.Context
    let entryID: UUID?
}

struct DetailEpisodeGuideReturn {
    let sessionID: UUID
    let origin: DetailBrowserOrigin
    let departingMountID: UUID
    var isReady = false
}

/// The main window is temporary during playback. Retain the title path in
/// memory alongside its browser root, never in the scene archive.
struct RelatedTitleNavigation {
    struct Context: Equatable {
        let scope: RelatedTitleScope
        fileprivate let generation: UInt64
    }

    /// One related title opened above another. An object, and made by the press, for the reason in `OpenTitle`.
    final class Entry: Identifiable, Hashable, Sendable {
        let id = UUID()
        let preview: MediaPreview
        let context: Context
        /// 1 for the first title above the browser's own.
        let depth: Int

        fileprivate init(preview: MediaPreview, context: Context, depth: Int) {
            self.preview = preview
            self.context = context
            self.depth = depth
        }

        static func == (one: Entry, other: Entry) -> Bool { one === other }
        func hash(into hasher: inout Hasher) { hasher.combine(id) }
    }

    static let maximumDepth = 16

    // A guide's original search/card target applies until the viewer browses.
    // Retain the write barrier, not a second copy of episode or progress data.
    struct GuideBrowse {
        let mediaID: String
        let updatedAt: Date
        let save: Task<Void, Never>
        var scope: SeriesGuideScope = .device
    }

    private struct Trail {
        var generation: UInt64 = 0
        var entries: [Entry] = []
        var guideBrowse: GuideBrowse?
        let versions = DetailVersionWorkspace()
    }

    private var trails: [RelatedTitleScope: Trail] = [:]

    func context(for scope: RelatedTitleScope) -> Context {
        Context(scope: scope, generation: trails[scope]?.generation ?? 0)
    }

    mutating func reset(_ scope: RelatedTitleScope) {
        trails[scope] = Trail(generation: context(for: scope).generation &+ 1)
    }

    func guideBrowse(in context: Context) -> GuideBrowse? {
        guard self.context(for: context.scope) == context else { return nil }
        return trails[context.scope]?.guideBrowse
    }

    mutating func rememberGuideBrowse(_ browse: GuideBrowse, in context: Context) {
        guard isLeaf(in: context, nil) else { return }
        trails[context.scope, default: Trail()].guideBrowse = browse
    }

    func versions(for origin: DetailBrowserOrigin) -> DetailVersionWorkspace? {
        guard origin.entryID == nil, isLeaf(in: origin.context, nil) else { return nil }
        return trails[origin.context.scope]?.versions
    }

    func child(in context: Context, of parentID: UUID?) -> Entry? {
        guard self.context(for: context.scope) == context,
              let entries = trails[context.scope]?.entries,
              let index = childIndex(in: entries, of: parentID),
              entries.indices.contains(index) else { return nil }
        return entries[index]
    }

    func isLeaf(in context: Context, _ id: UUID?) -> Bool {
        self.context(for: context.scope) == context && trails[context.scope]?.entries.last?.id == id
    }

    @discardableResult
    mutating func push(_ preview: MediaPreview, in context: Context, after parentID: UUID?) -> Bool {
        let depth = (trails[context.scope]?.entries.count ?? 0) + 1
        guard isLeaf(in: context, parentID), depth <= Self.maximumDepth else { return false }
        trails[context.scope, default: Trail()].entries.append(Entry(preview: preview, context: context, depth: depth))
        return true
    }

    @discardableResult
    mutating func popLeaf(_ id: UUID, in context: Context) -> Bool {
        guard isLeaf(in: context, id) else { return false }
        trails[context.scope]?.entries.removeLast()
        return true
    }

    /// SwiftUI may write nil to a destination binding during Back. Only
    /// remove the branch that particular binding was displaying.
    mutating func removeChild(_ id: UUID, in context: Context, of parentID: UUID?) {
        guard child(in: context, of: parentID)?.id == id,
              let entries = trails[context.scope]?.entries,
              let index = childIndex(in: entries, of: parentID) else { return }
        trails[context.scope]?.entries.removeSubrange(index...)
    }

    private func childIndex(in entries: [Entry], of parentID: UUID?) -> Int? {
        guard let parentID else { return 0 }
        return entries.firstIndex(where: { $0.id == parentID }).map { $0 + 1 }
    }
}
