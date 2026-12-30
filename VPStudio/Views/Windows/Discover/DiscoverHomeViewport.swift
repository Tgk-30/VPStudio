import SwiftUI

enum DiscoverHomeSection: Hashable, Sendable {
    case heading
    case services
    case featured
    case continueWatching
    case recommendations
    case catalog(String)
    case savedList(UserLibraryEntry.ListType)
}

/// Session-only vertical and horizontal identities. Coordinates wouldn't
/// survive changing artwork, font sizes, or a completed title leaving a shelf.
@MainActor
final class DiscoverHomeViewport {
    private struct ShelfBookmark {
        let item: String
        let order: [String]

        func target(in items: [String]) -> String? {
            if items.contains(item) { return item }
            guard let index = order.firstIndex(of: item) else { return nil }
            let available = Set(items)
            for distance in 1..<order.count {
                for neighbor in [index + distance, index - distance] where order.indices.contains(neighbor) {
                    if available.contains(order[neighbor]) { return order[neighbor] }
                }
            }
            return nil
        }
    }

    private var section: DiscoverHomeSection?
    private var order: [DiscoverHomeSection] = []
    /// Counts the bookmarks, so a mounted Home can tell one made on it from the one it was opened with.
    private(set) var bookmarkRevision = 0
    private var owner: UUID?
    private var shelfOwners: [DiscoverHomeSection: UUID] = [:]
    private var shelfBookmarks: [DiscoverHomeSection: ShelfBookmark] = [:]
    private var serverShelf: (scope: ServerShelfScope, viewport: DiscoverHomeViewport)?

    private struct ServerShelfScope: Equatable {
        let authority: YAWFHistoryAuthority
        let privacy: PlaybackTrackingAuthority
        let audience: YAWFDiscoveryAudience
    }

    /// Home lays the device and server rails in one vertical section.
    /// Their horizontal bookmarks must not share a lease or an item ID.
    /// Keep only the currently authorized server rail across browser recreation.
    func serverContinueWatchingViewport(for selection: YAWFExactSearchResume,
                                        audience: YAWFDiscoveryAudience) -> DiscoverHomeViewport {
        let scope = ServerShelfScope(authority: selection.authority, privacy: selection.privacyAuthority, audience: audience)
        if let serverShelf, serverShelf.scope == scope { return serverShelf.viewport }
        forgetServerContinueWatching()
        let viewport = DiscoverHomeViewport()
        serverShelf = (scope, viewport)
        return viewport
    }

    func forgetServerContinueWatching() {
        serverShelf?.viewport.reset()
        serverShelf = nil
    }

    func attach() -> UUID {
        let next = UUID()
        owner = next
        return next
    }

    func detach(_ candidate: UUID) {
        if owner == candidate { owner = nil }
    }

    func owns(_ candidate: UUID) -> Bool {
        owner == candidate
    }

    func remember(_ value: DiscoverHomeSection, in sections: [DiscoverHomeSection], owner candidate: UUID? = nil) {
        guard candidate == nil || owner == candidate, sections.contains(value) else { return }
        section = value
        order = sections
        bookmarkRevision &+= 1
    }

    func target(in sections: [DiscoverHomeSection], owner candidate: UUID) -> DiscoverHomeSection? {
        guard owner == candidate, let section, let previousIndex = order.firstIndex(of: section) else { return nil }
        if sections.contains(section) { return section }
        // A row can disappear when playback finishes or discovery preferences
        // change. Stay near it instead of jumping to the top of Home.
        for distance in 1..<order.count {
            for neighbor in [previousIndex + distance, previousIndex - distance] where order.indices.contains(neighbor) {
                if sections.contains(order[neighbor]) { return order[neighbor] }
            }
        }
        return sections.first
    }

    func hasBookmark(owner candidate: UUID) -> Bool {
        owner == candidate && section != nil
    }

    func restorationPath(in sections: [DiscoverHomeSection], owner candidate: UUID,
                         keeping appliedShelf: DiscoverHomeSection?,
                         awaiting pendingShelves: Set<DiscoverHomeSection> = []) -> [DiscoverHomeSection]? {
        guard owner == candidate, let section else { return nil }
        if let appliedShelf, let index = sections.firstIndex(of: appliedShelf) {
            return Array(sections[...index])
        }
        // A partial layout cannot prove that the saved shelf is gone. Once a
        // settled fallback has been applied, keep it across later insertions.
        if !sections.contains(section),
           pendingShelves.contains(section) || appliedShelf.map(pendingShelves.contains) == true {
            return nil
        }
        guard let target = target(in: sections, owner: candidate),
              let index = sections.firstIndex(of: target) else { return nil }
        return Array(sections[...index])
    }

    func attachShelf(_ shelf: DiscoverHomeSection) -> UUID {
        let next = UUID()
        shelfOwners[shelf] = next
        return next
    }

    func detachShelf(_ shelf: DiscoverHomeSection, owner candidate: UUID) {
        if shelfOwners[shelf] == candidate { shelfOwners[shelf] = nil }
    }

    func ownsShelf(_ shelf: DiscoverHomeSection, owner candidate: UUID) -> Bool {
        shelfOwners[shelf] == candidate
    }

    func rememberShelfItem(_ item: String, in items: [String], shelf: DiscoverHomeSection,
                           owner candidate: UUID) {
        guard shelfOwners[shelf] == candidate, items.contains(item) else { return }
        // The leading edge is a deliberate return to the latest ordering.
        shelfBookmarks[shelf] = item == items.first ? nil : ShelfBookmark(item: item, order: items)
    }

    func shelfRestorationPath(in items: [String], shelf: DiscoverHomeSection, owner candidate: UUID) -> [String]? {
        shelfRestorationPath(in: items, shelf: shelf, owner: candidate, keeping: nil)
    }

    func shelfRestorationPath(in items: [String], shelf: DiscoverHomeSection, owner candidate: UUID,
                              keeping appliedItem: String?) -> [String]? {
        guard ownsShelf(shelf, owner: candidate) else { return nil }
        // Once an available neighbor restores the shelf, keep it in place
        // when the original card (or another new card) is inserted later.
        if let appliedItem, let index = items.firstIndex(of: appliedItem) {
            return Array(items[...index])
        }
        guard let target = shelfBookmarks[shelf]?.target(in: items),
              let index = items.firstIndex(of: target) else { return [] }
        return Array(items[...index])
    }

    func reset() {
        section = nil
        order = []
        owner = nil
        shelfOwners.removeAll()
        shelfBookmarks.removeAll()
        forgetServerContinueWatching()
    }
}

struct DiscoverScrollOwnership {
    private(set) var tookControl = false
    private(set) var isMoving = false

    /// A potential gesture already owns the viewport, but a touch or tap
    /// without movement must not replace the last remembered position.
    mutating func update(_ phase: ScrollPhase) -> Bool {
        switch phase {
        case .tracking:
            tookControl = true
        case .interacting, .decelerating:
            tookControl = true
            isMoving = true
        case .idle:
            let shouldRemember = isMoving
            isMoving = false
            return shouldRemember
        case .animating:
            isMoving = false
        @unknown default:
            break
        }
        return false
    }
}

/// Keep a layout's authority separate from the mutable scroll phase. A
/// callback must use the inventory and mount it was installed for.
@MainActor
final class DiscoverShelfViewportSession {
    struct Inventory: Equatable {
        let viewport: ObjectIdentifier
        let shelf: DiscoverHomeSection
        let items: [String]
    }

    struct Layout: Equatable {
        let owner: UUID
        let revision: UUID
        let inventory: Inventory
    }

    private var viewport: DiscoverHomeViewport?
    private var layout: Layout?
    private var items = Set<String>()
    private var interaction = DiscoverScrollOwnership()
    private var appliedPath: [String]?

    func attach(viewport: DiscoverHomeViewport, inventory: Inventory) -> Layout {
        detach()
        self.viewport = viewport
        return install(inventory, owner: viewport.attachShelf(inventory.shelf))
    }

    func update(viewport: DiscoverHomeViewport, inventory: Inventory, replacing candidate: Layout?) -> Layout? {
        guard let candidate, candidate == layout else { return layout }
        if self.viewport !== viewport || candidate.inventory.shelf != inventory.shelf {
            return attach(viewport: viewport, inventory: inventory)
        }
        // An inventory update from a retiring view cannot reacquire a shelf
        // that its replacement already owns.
        guard viewport.ownsShelf(inventory.shelf, owner: candidate.owner) else { return nil }
        return candidate.inventory == inventory ? candidate : install(inventory, owner: candidate.owner)
    }

    private func install(_ inventory: Inventory, owner: UUID) -> Layout {
        let current = Layout(owner: owner, revision: UUID(), inventory: inventory)
        layout = current
        items = Set(inventory.items)
        return current
    }

    func detach() {
        if let layout { viewport?.detachShelf(layout.inventory.shelf, owner: layout.owner) }
        layout = nil
        viewport = nil
        items.removeAll()
        interaction = DiscoverScrollOwnership()
        appliedPath = nil
    }

    func restorationTarget(_ candidate: Layout?) -> String? {
        guard let candidate, accepts(candidate), !interaction.tookControl,
              let path = viewport?.shelfRestorationPath(in: candidate.inventory.items, shelf: candidate.inventory.shelf,
                  owner: candidate.owner, keeping: appliedPath?.last),
              path != appliedPath else { return nil }
        let needsResetToLeading = appliedPath?.isEmpty == false
        appliedPath = path
        return path.last ?? (needsResetToLeading ? candidate.inventory.items.first : nil)
    }

    func phaseChanged(_ phase: ScrollPhase, reported: String?, layout candidate: Layout?) {
        guard let candidate, accepts(candidate), interaction.update(phase),
              let reported, items.contains(reported) else { return }
        remember(reported, layout: candidate)
    }

    func visibilityChanged(_ visible: [String], reported: String?, layout candidate: Layout?) {
        guard let candidate, accepts(candidate), interaction.isMoving else { return }
        let eligible = Set(visible).intersection(items)
        if let reported, eligible.contains(reported) {
            remember(reported, layout: candidate)
        } else if let first = candidate.inventory.items.first(where: eligible.contains) {
            remember(first, layout: candidate)
        }
    }

    private func accepts(_ candidate: Layout) -> Bool {
        candidate == layout && viewport?.ownsShelf(candidate.inventory.shelf, owner: candidate.owner) == true
    }

    private func remember(_ item: String, layout: Layout) {
        viewport?.rememberShelfItem(item, in: layout.inventory.items, shelf: layout.inventory.shelf, owner: layout.owner)
    }
}

struct DiscoverShelfViewportRetention: ViewModifier {
    let viewport: DiscoverHomeViewport
    let shelf: DiscoverHomeSection
    let items: [String]

    @State private var session = DiscoverShelfViewportSession()
    @State private var layout: DiscoverShelfViewportSession.Layout?
    @State private var scroll = ScrollPosition(idType: String.self)

    func body(content: Content) -> some View {
        let inventory = DiscoverShelfViewportSession.Inventory(viewport: ObjectIdentifier(viewport), shelf: shelf, items: items)
        let previousLayout = layout
        let renderedLayout = previousLayout?.inventory == inventory ? previousLayout : nil
        return ScrollViewReader { reader in
            content
                .scrollPosition($scroll, anchor: .leading)
                .onAppear { layout = session.attach(viewport: viewport, inventory: inventory) }
                .onChange(of: inventory) { _, current in
                    layout = session.update(viewport: viewport, inventory: current, replacing: previousLayout)
                }
                .onDisappear {
                    session.detach()
                    layout = nil
                }
                .task(id: renderedLayout) {
                    await Task.yield()
                    guard !Task.isCancelled, let item = session.restorationTarget(renderedLayout) else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    withTransaction(transaction) { reader.scrollTo(item, anchor: .leading) }
                }
                .onScrollPhaseChange { _, phase in
                    session.phaseChanged(phase, reported: scroll.viewID(type: String.self), layout: renderedLayout)
                }
                .onScrollTargetVisibilityChange(idType: String.self, threshold: 0.35) { visible in
                    session.visibilityChanged(visible, reported: scroll.viewID(type: String.self), layout: renderedLayout)
                }
        }
    }
}

/// Vertical layout callbacks may be delivered after Home has returned from
/// playback or after local progress adds or removes a shelf.
@MainActor
final class DiscoverHomeViewportSession {
    struct Inventory: Equatable {
        let viewport: ObjectIdentifier
        let sections: [DiscoverHomeSection]
        let pendingShelves: Set<DiscoverHomeSection>
    }

    struct Layout: Equatable {
        let owner: UUID
        let revision: UUID
        let inventory: Inventory
    }

    private var viewport: DiscoverHomeViewport?
    private var layout: Layout?
    private var interaction = DiscoverScrollOwnership()
    private var appliedPath: [DiscoverHomeSection]?
    private var needsReanchor = false
    /// The bookmark this page was first shown with. It stays through a title pushed on top, which makes the page
    /// disappear and appear again.
    private var opened: (viewport: ObjectIdentifier, revision: Int)?

    func attach(viewport: DiscoverHomeViewport, inventory: Inventory) -> Layout {
        if let layout { detach(owner: layout.owner) }
        self.viewport = viewport
        if opened?.viewport != inventory.viewport { opened = (inventory.viewport, viewport.bookmarkRevision) }
        return install(inventory, owner: viewport.attach())
    }

    func update(viewport: DiscoverHomeViewport, inventory: Inventory, replacing candidate: Layout?) -> Layout? {
        guard let candidate, accepts(candidate) else { return layout }
        if self.viewport !== viewport { return attach(viewport: viewport, inventory: inventory) }
        return candidate.inventory == inventory ? candidate : install(inventory, owner: candidate.owner)
    }

    private func install(_ inventory: Inventory, owner: UUID) -> Layout {
        let next = Layout(owner: owner, revision: UUID(), inventory: inventory)
        layout = next
        return next
    }

    @discardableResult
    func detach(owner: UUID) -> Bool {
        guard layout?.owner == owner else { return false }
        viewport?.detach(owner)
        viewport = nil
        layout = nil
        interaction = DiscoverScrollOwnership()
        appliedPath = nil
        needsReanchor = false
        return true
    }

    func restorationTarget(_ candidate: Layout?) -> DiscoverHomeSection? {
        guard let candidate, accepts(candidate), !interaction.tookControl, let viewport,
              viewport.hasBookmark(owner: candidate.owner),
              // A tap or a scroll on this page left its shelf as the bookmark, for a Home that is built again. This one
              // already stands where the viewer had it, also while that shelf is away behind a film or a title.
              viewport.bookmarkRevision == opened?.revision else { return nil }
        let sections = candidate.inventory.sections
        if let applied = appliedPath?.last, !sections.contains(applied) { needsReanchor = true }
        guard let path = viewport.restorationPath(in: sections, owner: candidate.owner, keeping: appliedPath?.last,
            awaiting: candidate.inventory.pendingShelves), let target = path.last,
            needsReanchor || path != appliedPath else { return nil }
        // Only changes up through the saved shelf can move its anchor.
        needsReanchor = false
        appliedPath = path
        return target
    }

    func phaseChanged(_ phase: ScrollPhase, reported: DiscoverHomeSection?, layout candidate: Layout?) {
        guard let candidate, accepts(candidate), interaction.update(phase) else { return }
        remember(reported, in: candidate)
    }

    func sectionChanged(_ section: DiscoverHomeSection?, layout candidate: Layout?) {
        // Capture deliberate movement even if the window closes before idle.
        guard let candidate, accepts(candidate), interaction.isMoving else { return }
        remember(section, in: candidate)
    }

    private func accepts(_ candidate: Layout) -> Bool {
        layout?.revision == candidate.revision && viewport?.owns(candidate.owner) == true
    }

    private func remember(_ section: DiscoverHomeSection?, in candidate: Layout) {
        guard let section else { return }
        viewport?.remember(section, in: candidate.inventory.sections, owner: candidate.owner)
    }
}

struct DiscoverHomeViewportRetention: ViewModifier {
    /// The first shelf can be drawn above its layout frame (the edge-to-edge
    /// banner covers the column gap). Returning to it scrolls to Home's top
    /// anchor instead, so the banner meets the window edge as on a fresh open.
    static func scrollAnchor(for target: DiscoverHomeSection,
                             sections: [DiscoverHomeSection]) -> DiscoverHomeSection {
        target == sections.dropFirst().first ? .heading : target
    }

    let viewport: DiscoverHomeViewport
    let sections: [DiscoverHomeSection]
    let disabled: Bool
    var pendingShelves: Set<DiscoverHomeSection> = []

    @State private var session = DiscoverHomeViewportSession()
    @State private var layout: DiscoverHomeViewportSession.Layout?
    @State private var scroll = ScrollPosition(idType: DiscoverHomeSection.self)

    func body(content: Content) -> some View {
        let inventory = DiscoverHomeViewportSession.Inventory(viewport: ObjectIdentifier(viewport),
            sections: sections, pendingShelves: pendingShelves)
        let previousLayout = layout
        let renderedLayout = !disabled && previousLayout?.inventory == inventory ? previousLayout : nil
        return ScrollViewReader { reader in
            content
                .scrollPosition($scroll, anchor: .top)
                .onAppear {
                    guard !disabled else { return }
                    layout = session.attach(viewport: viewport, inventory: inventory)
                }
                .onChange(of: inventory) { _, current in
                    guard !disabled else { return }
                    layout = session.update(viewport: viewport, inventory: current, replacing: previousLayout)
                }
                .onDisappear {
                    guard let owner = previousLayout?.owner, session.detach(owner: owner) else { return }
                    layout = nil
                }
                .task(id: renderedLayout) {
                    await Task.yield() // Wait for the newly mounted shelf layout.
                    guard !Task.isCancelled, let target = session.restorationTarget(renderedLayout) else { return }
                    var transaction = Transaction(animation: nil)
                    transaction.disablesAnimations = true
                    let anchor = Self.scrollAnchor(for: target, sections: sections)
                    withTransaction(transaction) { reader.scrollTo(anchor, anchor: .top) }
                    #if DEBUG && targetEnvironment(simulator)
                    if FunctionalSimulatorQA.verifiesDiscoverReturn {
                        PlaybackTrace.emit("QA Discover viewport target=\(String(describing: target))")
                    }
                    #endif
                }
                .onScrollPhaseChange { _, phase in
                    session.phaseChanged(phase, reported: scroll.viewID(type: DiscoverHomeSection.self), layout: renderedLayout)
                }
                .onChange(of: scroll.viewID(type: DiscoverHomeSection.self)) { _, section in
                    session.sectionChanged(section, layout: renderedLayout)
                }
        }
    }
}
