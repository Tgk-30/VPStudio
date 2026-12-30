import Foundation
import Observation

/// Uses the same shelf identities as the live scroll bookmarks.
struct DiscoverHomeLayout: Equatable, Sendable {
    static let optInShelves: Set<DiscoverHomeSection> = [.savedList(.watchlist), .savedList(.favorites)]
    /// The Featured lineup leads Home; Continue Watching follows it.
    static let defaultOrder: [DiscoverHomeSection] = [.featured, .continueWatching, .services, .recommendations]
        + DiscoverCatalogKind.allCases.map { .catalog($0.rowID) }
        + [.savedList(.watchlist), .savedList(.favorites)]

    private(set) var order: [DiscoverHomeSection]
    private(set) var hidden: Set<DiscoverHomeSection>

    init(order: [DiscoverHomeSection] = defaultOrder, hidden: Set<DiscoverHomeSection> = optInShelves) {
        let valid = Set(Self.defaultOrder)
        var seen: Set<DiscoverHomeSection> = []
        self.order = (order + Self.defaultOrder).filter { valid.contains($0) && seen.insert($0).inserted }
        let allowedHidden = hidden.intersection(valid)
        self.hidden = allowedHidden.count < valid.count ? allowedHidden : Self.optInShelves
    }

    var shownCount: Int { order.count - hidden.count }

    func isShown(_ section: DiscoverHomeSection) -> Bool {
        order.contains(section) && !hidden.contains(section)
    }

    func orderedShelves(available: Set<DiscoverHomeSection>) -> [DiscoverHomeSection] {
        order.filter { available.contains($0) && !hidden.contains($0) }
    }

    var enabledSavedLists: Set<UserLibraryEntry.ListType> {
        Set(Self.optInShelves.compactMap { section in
            guard isShown(section), case .savedList(let list) = section else { return nil }
            return list
        })
    }

    mutating func setShown(_ shown: Bool, for section: DiscoverHomeSection) {
        guard order.contains(section) else { return }
        if shown { hidden.remove(section) }
        else if shownCount > 1 { hidden.insert(section) }
    }

    func canMove(_ section: DiscoverHomeSection, by step: Int) -> Bool {
        guard step == -1 || step == 1, let index = order.firstIndex(of: section) else { return false }
        return order.indices.contains(index + step)
    }

    mutating func move(_ section: DiscoverHomeSection, by step: Int) {
        guard canMove(section, by: step), let index = order.firstIndex(of: section) else { return }
        order.swapAt(index, index + step)
    }

    mutating func putContinueWatchingFirst() {
        hidden.remove(.continueWatching)
        order.removeAll { $0 == .continueWatching }
        order.insert(.continueWatching, at: 0)
    }

    static func fromLegacyCatalogs(_ value: String) -> Self {
        let catalogs = DiscoverCatalogPreferencesPolicy.enabledKinds(from: value)
        let hidden = DiscoverCatalogKind.allCases.filter { !catalogs.contains($0) }
            .map { DiscoverHomeSection.catalog($0.rowID) }
        return .init(hidden: Set(hidden).union(optInShelves))
    }

    private struct Archive: Codable {
        let version: Int
        let order: [String]
        let hidden: [String]
    }

    func encoded() throws -> Data {
        try JSONEncoder().encode(Archive(version: 1, order: order.compactMap(\.layoutID),
            hidden: order.filter { hidden.contains($0) }.compactMap(\.layoutID)))
    }

    static func decode(_ data: Data) -> Self? {
        guard data.count <= 8_192, let archive = try? JSONDecoder().decode(Archive.self, from: data),
              archive.version == 1 else { return nil }
        let sections = Dictionary(uniqueKeysWithValues: defaultOrder.compactMap { section in
            section.layoutID.map { ($0, section) }
        })
        var archivedOrder = archive.order.compactMap { sections[$0] }
        // Preserve the viewer's ordering when adding a shelf to an older layout.
        if !archivedOrder.contains(.services), let featured = archivedOrder.firstIndex(of: .featured) {
            archivedOrder.insert(.services, at: featured + 1)
        }
        // A layout saved before these personal shelves existed never opted in.
        let unconfigured = optInShelves.subtracting(archivedOrder)
        return .init(order: archivedOrder,
            hidden: Set(archive.hidden.compactMap { sections[$0] }).union(unconfigured))
    }
}

extension DiscoverHomeSection {
    var layoutID: String? {
        switch self {
        case .heading: nil
        case .featured: "featured"
        case .services: "services"
        case .continueWatching: "continue-watching"
        case .recommendations: "recommendations"
        case .catalog(let id): id
        case .savedList(let list): "saved-\(list.rawValue)"
        }
    }

    var catalogKind: DiscoverCatalogKind? {
        if case .catalog(let id) = self { return DiscoverCatalogKind.allCases.first { $0.rowID == id } }
        return nil
    }

    func layoutLabel(semantics: MetadataDiscoverySemantics) -> String {
        switch self {
        case .heading: "Home"
        case .featured: "Featured"
        case .services: "Browse by Service"
        case .continueWatching: "Continue Watching"
        case .recommendations: "For You"
        case .catalog: catalogKind?.railTitle(for: semantics) ?? "Catalog"
        case .savedList(let list): list.displayName
        }
    }

    var layoutSymbol: String {
        switch self {
        case .heading: "house"
        case .featured: "rectangle.on.rectangle"
        case .services: "square.grid.2x2"
        case .continueWatching: "play.circle"
        case .recommendations: "sparkles"
        case .catalog: catalogKind?.symbol ?? "film"
        case .savedList(let list): list == .favorites ? "heart" : "bookmark"
        }
    }
}

@MainActor @Observable
final class DiscoverHomeLayoutStore {
    static let storageKey = "discover.home.layout.v1"
    static let shared = DiscoverHomeLayoutStore(defaults: .standard)

    struct Snapshot: Equatable {
        let layout: DiscoverHomeLayout
        let canEdit: Bool
        fileprivate let value: Data?
        fileprivate let otherValue: Data?
    }

    /// One reload answers every defaults write made before it runs.
    private final class ReloadGate: @unchecked Sendable {
        private let lock = NSLock()
        private var scheduled = false
        func claim() -> Bool {
            lock.withLock {
                guard !scheduled else { return false }
                scheduled = true
                return true
            }
        }
        func release() { lock.withLock { scheduled = false } }
    }

    @ObservationIgnored private let defaults: UserDefaults
    @ObservationIgnored private var observer: NSObjectProtocol?
    /// What defaults last held for the two keys a snapshot is read from, so
    /// an unrelated defaults write costs a comparison instead of a decode.
    @ObservationIgnored private var seen: (layout: NSObject?, legacy: NSObject?)
    /// Reads of the stored layout since this store was made (tests). On the
    /// main actor like the rest of this store, so a test reads it there too.
    @ObservationIgnored private(set) var readCount = 1
    private(set) var snapshot: Snapshot

    init(defaults: UserDefaults) {
        self.defaults = defaults
        seen = Self.stored(defaults)
        snapshot = Self.read(defaults)
        let gate = ReloadGate()
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            guard gate.claim() else { return }
            Task { @MainActor [weak self] in
                gate.release()
                self?.reload()
            }
        }
    }

    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    func reload() {
        let stored = Self.stored(defaults)
        guard !Self.same(stored.layout, seen.layout) || !Self.same(stored.legacy, seen.legacy) else { return }
        seen = stored
        readCount += 1
        let current = Self.read(defaults)
        if current != snapshot { snapshot = current }
    }

    private static func stored(_ defaults: UserDefaults) -> (layout: NSObject?, legacy: NSObject?) {
        (defaults.object(forKey: storageKey) as? NSObject,
         defaults.object(forKey: DiscoverCatalogPreferencesPolicy.storageKey) as? NSObject)
    }

    private static func same(_ a: NSObject?, _ b: NSObject?) -> Bool {
        if let a, let b { return a.isEqual(b) }
        return a == nil && b == nil
    }

    /// An editor that was open across another write cannot overwrite it.
    func apply(_ layout: DiscoverHomeLayout, from original: Snapshot, replacingUnreadable: Bool) -> Bool {
        reload()
        guard snapshot == original, snapshot.canEdit || replacingUnreadable,
              let bytes = try? layout.encoded() else { return false }
        defaults.set(bytes, forKey: Self.storageKey)
        reload()
        return true
    }

    private static func read(_ defaults: UserDefaults) -> Snapshot {
        let legacy = defaults.string(forKey: DiscoverCatalogPreferencesPolicy.storageKey)
            ?? DiscoverCatalogPreferencesPolicy.defaultStorageValue
        let fallback = DiscoverHomeLayout.fromLegacyCatalogs(legacy)
        guard let raw = defaults.object(forKey: storageKey) else {
            return .init(layout: fallback, canEdit: true, value: nil, otherValue: nil)
        }
        guard let bytes = raw as? Data else {
            let other = try? PropertyListSerialization.data(fromPropertyList: [raw], format: .binary, options: 0)
            return .init(layout: fallback, canEdit: false, value: nil, otherValue: other)
        }
        guard let layout = DiscoverHomeLayout.decode(bytes) else {
            return .init(layout: fallback, canEdit: false, value: bytes, otherValue: nil)
        }
        return .init(layout: layout, canEdit: true, value: bytes, otherValue: nil)
    }
}
