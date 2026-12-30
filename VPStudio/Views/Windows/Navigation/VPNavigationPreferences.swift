import Foundation
import Observation
import SwiftUI

enum VPNavigationLabels: String, VPAppearanceChoice {
    case auto, labels, icons
    var title: String { self == .auto ? "Auto" : rawValue.capitalized }

    func effectiveLayout(_ saved: NavigationLayout, accessibility: Bool) -> NavigationLayout {
        // Auto can reflow without changing the saved layout or any tab IDs.
        self == .auto && accessibility ? .leftSidebar : saved
    }

    func showsLabels(sidebar: Bool, accessibility: Bool) -> Bool {
        self == .labels || (self == .auto && (!sidebar || accessibility))
    }
}

enum VPNavigationSurface: String, VPAppearanceChoice {
    case appStyle, airy, balanced, solid
    var title: String { self == .appStyle ? "App style" : rawValue.capitalized }
    var glass: VPInterfaceGlass? {
        switch self { case .appStyle: nil; case .airy: .light; case .balanced: .balanced; case .solid: .solid }
    }
}

extension SidebarTab {
    /// Raw values also identify previously saved tabs and QA routes.
    var navigationTitle: String {
        switch self {
        case .discover: "Home"
        case .search: "Search"
        default: rawValue
        }
    }

    var navigationKey: String {
        switch self {
        case .discover: "discover"; case .search: "search"; case .library: "library"
        case .calendar: "calendar"; case .downloads: "downloads"
        case .environments: "environments"; case .settings: "settings"
        }
    }

    static func navigationTab(_ key: String) -> SidebarTab? {
        allCases.first { $0.navigationKey == key }
    }
}

struct VPNavigationPreferences: Codable, Equatable, Sendable {
    static let schemaVersion = 1
    static let mainKeys = ["discover", "search", "library", "calendar", "downloads"]
    var version = schemaVersion
    var labels: VPNavigationLabels = .auto
    var surface: VPNavigationSurface = .appStyle
    var order = mainKeys
    var hidden: [String] = []
    /// nil preserves existing last-used launch behavior.
    var start: String?

    init() {}

    private enum CodingKeys: CodingKey { case version, labels, surface, order, hidden, start }
    init(from decoder: Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        version = try values.decode(Int.self, forKey: .version)
        labels = try values.decodeIfPresent(VPNavigationLabels.self, forKey: .labels) ?? .auto
        surface = try values.decodeIfPresent(VPNavigationSurface.self, forKey: .surface) ?? .appStyle
        order = try values.decodeIfPresent([String].self, forKey: .order) ?? Self.mainKeys
        hidden = try values.decodeIfPresent([String].self, forKey: .hidden) ?? []
        start = try values.decodeIfPresent(String.self, forKey: .start)
        normalize()
    }

    mutating func normalize() {
        var seen = Set<String>()
        order = (order + Self.mainKeys).filter { Self.mainKeys.contains($0) && seen.insert($0).inserted }
        seen.removeAll()
        hidden = hidden.filter { $0 != "settings" && SidebarTab.navigationTab($0) != nil && seen.insert($0).inserted }
        if let start, SidebarTab.navigationTab(start) == nil || hidden.contains(start) { self.start = nil }
    }

    func isVisible(_ tab: SidebarTab) -> Bool { tab == .settings || !hidden.contains(tab.navigationKey) }
    var mainTabs: [SidebarTab] { order.compactMap(SidebarTab.navigationTab).filter(isVisible) }
    var bottomTabs: [SidebarTab] { mainTabs + (isVisible(.environments) ? [.environments] : []) }

    func startupTab(lastSelected: SidebarTab?) -> SidebarTab {
        if let start, let tab = SidebarTab.navigationTab(start), isVisible(tab) { return tab }
        if let lastSelected, isVisible(lastSelected) { return lastSelected }
        return bottomTabs.first ?? .settings
    }

    mutating func setVisible(_ visible: Bool, for tab: SidebarTab) {
        guard tab != .settings else { return }
        hidden.removeAll { $0 == tab.navigationKey }
        if !visible { hidden.append(tab.navigationKey) }
        normalize()
    }

    mutating func move(_ tab: SidebarTab, by offset: Int) {
        guard offset == -1 || offset == 1, let index = order.firstIndex(of: tab.navigationKey), order.indices.contains(index + offset) else { return }
        order.swapAt(index, index + offset)
    }
}

/// Synchronous writes let a launch immediately following an edit use the saved choice.
/// Observers are told of a change only after the lock has been released: an observer
/// called inside it from another thread waits for SwiftUI, while a body waits for the lock.
@Observable
final class VPNavigationStore: @unchecked Sendable {
    static let storageKey = "navigation.preferences.v1"
    static let shared = VPNavigationStore(defaults: .standard, checksMainActor: true)
    @ObservationIgnored private let lock = NSRecursiveLock()
    /// The app's store announces changes only on the main actor (Turn AE):
    /// at once when changed there, and from a main-actor task otherwise.
    /// Debug builds also stop a change made from another thread
    /// (`checksMainActor`). Test stores are their own and announce on the
    /// calling thread unless they ask for the app's behaviour.
    @ObservationIgnored private let checksMainActor: Bool
    @ObservationIgnored private let announcesOnMainActor: Bool
    /// Decodes of stored bytes since this store was made (tests). Counted
    /// and read under `lock`, like everything else a reload touches.
    @ObservationIgnored private var decodes = 0
    var decodeCount: Int { lock.withLock { decodes } }

    private func checkPublishThread() {
        #if DEBUG
        if checksMainActor { dispatchPrecondition(condition: .onQueue(.main)) }
        #endif
    }
    @ObservationIgnored private let defaults: UserDefaults
    // Guarded by `lock`.
    @ObservationIgnored private var cached: VPNavigationPreferences
    @ObservationIgnored private var writable: Bool
    /// What defaults last held, so an unrelated defaults write costs a
    /// comparison instead of a decode. Unknown after this store's own edits.
    @ObservationIgnored private var seen: (known: Bool, raw: NSObject?) = (false, nil)
    @ObservationIgnored private var depth = 0
    @ObservationIgnored private var changed = false
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let reloadGate = NSLock()
    @ObservationIgnored private var reloadScheduled = false

    var preferences: VPNavigationPreferences {
        access(keyPath: \.preferences)
        return lock.withLock { cached }
    }
    var canSave: Bool {
        access(keyPath: \.preferences)
        return lock.withLock { writable }
    }

    init(defaults: UserDefaults, checksMainActor: Bool = false, announcesOnMainActor: Bool? = nil) {
        self.defaults = defaults
        self.checksMainActor = checksMainActor
        self.announcesOnMainActor = announcesOnMainActor ?? checksMainActor
        let raw = defaults.object(forKey: Self.storageKey) as? NSObject
        let loaded = Self.load(raw)
        cached = loaded.value; writable = loaded.writable
        seen = (true, raw)
        decodes = 1
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            self?.scheduleReload()
        }
    }
    deinit { if let observer { NotificationCenter.default.removeObserver(observer) } }

    /// One reload answers every defaults write made before it runs.
    private func scheduleReload() {
        let isFirst = reloadGate.withLock { () -> Bool in
            guard !reloadScheduled else { return false }
            reloadScheduled = true
            return true
        }
        guard isFirst else { return }
        Task { @MainActor [weak self] in
            guard let self else { return }
            self.reloadGate.withLock { self.reloadScheduled = false }
            self.reload()
        }
    }

    /// Runs `body` under the lock. A change it made is announced once the
    /// outermost call on this thread has released the lock.
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        depth += 1
        defer {
            depth -= 1
            let announces = depth == 0 && changed
            if announces { changed = false }
            lock.unlock()
            if announces { announce() }
        }
        return try body()
    }

    private func announce() {
        if !announcesOnMainActor || Thread.isMainThread {
            notify()
        } else {
            Task { @MainActor [self] in notify() }
        }
    }

    /// Observers re-read; the value is already stored.
    private func notify() { withMutation(keyPath: \.preferences) {} }

    @discardableResult
    func update(_ change: (inout VPNavigationPreferences) -> Void) -> Bool {
        checkPublishThread()
        return locked {
            guard writable else { return false }
            var next = cached
            change(&next)
            next.version = VPNavigationPreferences.schemaVersion
            next.normalize()
            guard next != cached else { return true }
            guard let data = try? JSONEncoder().encode(next) else { return false }
            cached = next
            seen.known = false
            defaults.set(data, forKey: Self.storageKey)
            changed = true
            return true
        }
    }

    func restoreDefaults() {
        checkPublishThread()
        locked {
            defaults.removeObject(forKey: Self.storageKey)
            cached = .init(); writable = true
            seen.known = false
            changed = true
        }
    }

    func reload() {
        checkPublishThread()
        locked {
            // Any defaults write in the app arrives here. Decode only when
            // this store's own bytes are not the ones it last decoded.
            let raw = defaults.object(forKey: Self.storageKey) as? NSObject
            if seen.known {
                if let last = seen.raw, let raw, last.isEqual(raw) { return }
                if seen.raw == nil, raw == nil { return }
            }
            let loaded = Self.load(raw)
            decodes += 1
            seen = (true, raw)
            guard loaded.value != cached || loaded.writable != writable else { return }
            cached = loaded.value; writable = loaded.writable
            changed = true
        }
    }

    private static func load(_ raw: NSObject?) -> (value: VPNavigationPreferences, writable: Bool) {
        guard let raw else { return (.init(), true) }
        guard let data = raw as? Data,
              let value = try? JSONDecoder().decode(VPNavigationPreferences.self, from: data),
              value.version == VPNavigationPreferences.schemaVersion else { return (.init(), false) }
        return (value, true)
    }
}
