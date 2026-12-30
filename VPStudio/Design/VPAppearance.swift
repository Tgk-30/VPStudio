import Foundation
import Observation
import SwiftUI

protocol VPAppearanceChoice: RawRepresentable, CaseIterable, Codable, Hashable, Sendable where RawValue == String {
    var title: String { get }
}

enum VPInterfaceTheme: String, VPAppearanceChoice {
    case studio, midnight, aurora, warm, daybreak
    var title: String { rawValue.capitalized }
    var browserColorScheme: ColorScheme? { self == .daybreak ? .light : nil }
}

enum VPInterfaceAccent: String, VPAppearanceChoice {
    case theme, violet, cyan, rose, green, amber
    var title: String { rawValue.capitalized }
}

enum VPInterfaceDensity: String, VPAppearanceChoice {
    case comfortable, compact
    var title: String { rawValue.capitalized }
    var spacing: CGFloat { self == .compact ? 10 : 16 }
}

enum VPInterfaceTextSize: String, VPAppearanceChoice {
    case system, small, medium, large, extraLarge
    var title: String { switch self { case .system: "System"; case .small: "S"; case .medium: "M"; case .large: "L"; case .extraLarge: "XL" } }

    func resolved(system: DynamicTypeSize) -> DynamicTypeSize {
        // Never shrink an accessibility size, even when an old compact preset is restored.
        guard !system.isAccessibilitySize else { return system }
        switch self {
        case .system: return system
        case .small: return .medium
        case .medium: return .large
        case .large: return .xxLarge
        case .extraLarge: return .xxxLarge
        }
    }
}

enum VPInterfaceCorners: String, VPAppearanceChoice {
    case sharp, standard, round
    var title: String { self == .standard ? "Default" : rawValue.capitalized }
    func radius(_ base: CGFloat) -> CGFloat { base * (self == .sharp ? 0.45 : self == .round ? 1.35 : 1) }
}

enum VPInterfaceBackdrop: String, VPAppearanceChoice {
    case ambient, subtle, plain
    var title: String { rawValue.capitalized }
    var strength: Double { self == .plain ? 0 : self == .subtle ? 0.35 : 1 }
}

enum VPInterfaceGlass: String, VPAppearanceChoice {
    case light, balanced, solid
    var title: String { rawValue.capitalized }
    var windowOpacity: Double { self == .light ? 0.18 : self == .balanced ? 0.50 : 1 }
}

enum VPInterfaceHeroSize: String, VPAppearanceChoice {
    case compact, standard, cinema
    var title: String { rawValue.capitalized }
    func height(_ baseline: CGFloat, accessibilitySize: Bool) -> CGFloat {
        guard !accessibilitySize else { return max(504, baseline) }
        return self == .compact ? max(280, baseline * 0.78) : self == .cinema ? min(640, baseline * 1.2) : baseline
    }
}

enum VPInterfaceContrast: String, VPAppearanceChoice {
    case soft, standard, high
    var title: String { rawValue.capitalized }
    // Soft changes panel edges, never lowers the established body-text contrast floor.
    var strokeOpacity: Double { self == .soft ? 0.22 : self == .high ? 0.60 : 0.32 }
}

enum VPInterfaceMotion: String, VPAppearanceChoice {
    case system, normal, reduced
    var title: String { rawValue.capitalized }
    func reducesMotion(system: Bool) -> Bool { system || self == .reduced }

    func constrain(_ transaction: inout Transaction, system: Bool) {
        guard reducesMotion(system: system) else { return }
        transaction.animation = nil
        // Clearing the inherited animation alone lets a descendant's
        // .animation modifier install its own animation.
        transaction.disablesAnimations = true
    }
}

enum VPInterfacePosterSize: String, VPAppearanceChoice {
    case compact, standard, large
    var title: String { self == .standard ? "Default" : rawValue.capitalized }
    func width(accessibilitySize: Bool) -> CGFloat {
        max(accessibilitySize ? 240 : 0, self == .compact ? 140 : self == .large ? 220 : 170)
    }
}

enum VPPosterRatingPlacement: String, VPAppearanceChoice {
    case artwork, caption, hidden

    var title: String {
        switch self {
        case .artwork: "On poster"
        case .caption: "Below title"
        case .hidden: "Hidden"
        }
    }

    func resolved(for size: DynamicTypeSize) -> Self {
        self == .artwork && size.isAccessibilitySize ? .caption : self
    }
}

struct VPAppearancePreferences: Codable, Equatable, Sendable {
    static let schemaVersion = 1
    var version = schemaVersion
    var theme: VPInterfaceTheme = .studio
    var accent: VPInterfaceAccent = .theme
    var density: VPInterfaceDensity = .comfortable
    var textSize: VPInterfaceTextSize = .system
    var corners: VPInterfaceCorners = .standard
    var backdrop: VPInterfaceBackdrop = .ambient
    var glass: VPInterfaceGlass = .balanced
    var heroSize: VPInterfaceHeroSize = .standard
    var contrast: VPInterfaceContrast = .standard
    var motion: VPInterfaceMotion = .system
    var posterSize: VPInterfacePosterSize = .standard
    var posterRatings: VPPosterRatingPlacement = .artwork

    init() {}

    enum CodingKeys: String, CodingKey {
        case version, theme, accent, density, textSize, corners, backdrop, glass, heroSize, contrast, motion, posterSize
        case posterRatings
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        version = try c.decodeIfPresent(Int.self, forKey: .version) ?? Self.schemaVersion
        // A removed/unknown option falls back independently; retain the other valid choices.
        theme = (try? c.decode(VPInterfaceTheme.self, forKey: .theme)) ?? .studio
        accent = (try? c.decode(VPInterfaceAccent.self, forKey: .accent)) ?? .theme
        density = (try? c.decode(VPInterfaceDensity.self, forKey: .density)) ?? .comfortable
        textSize = (try? c.decode(VPInterfaceTextSize.self, forKey: .textSize)) ?? .system
        corners = (try? c.decode(VPInterfaceCorners.self, forKey: .corners)) ?? .standard
        backdrop = (try? c.decode(VPInterfaceBackdrop.self, forKey: .backdrop)) ?? .ambient
        glass = (try? c.decode(VPInterfaceGlass.self, forKey: .glass)) ?? .balanced
        heroSize = (try? c.decode(VPInterfaceHeroSize.self, forKey: .heroSize)) ?? .standard
        contrast = (try? c.decode(VPInterfaceContrast.self, forKey: .contrast)) ?? .standard
        motion = (try? c.decode(VPInterfaceMotion.self, forKey: .motion)) ?? .system
        posterSize = (try? c.decode(VPInterfacePosterSize.self, forKey: .posterSize)) ?? .standard
        posterRatings = (try? c.decode(VPPosterRatingPlacement.self, forKey: .posterRatings)) ?? .artwork
    }
}

enum VPInterfacePreset: String, CaseIterable, Identifiable {
    case studio, midnight, compact, warm, quiet, daylight
    var id: String { rawValue }
    var title: String {
        switch self {
        case .studio: "VPStudio"
        case .midnight: "Midnight Studio"
        case .compact: "Compact Control"
        case .warm: "Warm Rose"
        case .quiet: "Quiet Focus"
        case .daylight: "Daylight Room"
        }
    }
    var summary: String {
        switch self {
        case .studio: "The original dark glass and red accent."
        case .midnight: "Cool cyan, subtle depth and clean edges."
        case .compact: "Smaller posters, tighter rows and stronger contrast."
        case .warm: "Rose accents, rounded cards and cinematic artwork."
        case .quiet: "Reduced motion and solid, distraction-free panels."
        case .daylight: "Light frosted panels, soft corners and larger text."
        }
    }
    var preferences: VPAppearancePreferences {
        var p = VPAppearancePreferences()
        switch self {
        case .studio: break
        case .midnight:
            p.theme = .midnight; p.accent = .cyan; p.backdrop = .subtle
        case .compact:
            p.theme = .midnight; p.accent = .cyan; p.density = .compact; p.textSize = .small
            p.corners = .sharp; p.backdrop = .plain; p.glass = .solid; p.heroSize = .compact
            p.contrast = .high; p.posterSize = .compact
        case .warm:
            p.theme = .warm; p.accent = .rose; p.corners = .round; p.heroSize = .cinema; p.posterSize = .large
        case .quiet:
            p.theme = .midnight; p.backdrop = .subtle; p.glass = .solid; p.motion = .reduced; p.contrast = .soft
        case .daylight:
            p.theme = .daybreak; p.backdrop = .subtle; p.corners = .round; p.textSize = .large
            p.heroSize = .cinema; p.posterSize = .large
        }
        return p
    }
}

struct VPSavedAppearanceLook: Codable, Equatable, Sendable, Identifiable {
    let id: UUID
    let name: String
    let preferences: VPAppearancePreferences

    static let maximumCount = 8
    static let maximumNameLength = 40

    static func nameForSaving(_ raw: String) -> String? {
        let name = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, name.count <= maximumNameLength, name.utf8.count <= 160,
              !name.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains) else { return nil }
        return name
    }

    fileprivate static func nameKey(_ name: String) -> String {
        name.folding(options: [.caseInsensitive, .diacriticInsensitive, .widthInsensitive],
                     locale: Locale(identifier: "en_US_POSIX"))
    }
}

enum VPSavedAppearanceLookError: LocalizedError, Equatable {
    case invalidName, duplicateName, alreadySaved, limitReached, unavailable, changed, appearanceChanged

    var errorDescription: String? {
        switch self {
        case .invalidName: "Enter a name of up to \(VPSavedAppearanceLook.maximumNameLength) characters."
        case .duplicateName: "A saved look already uses that name."
        case .alreadySaved: "This combination is already in Your Looks."
        case .limitReached: "You can keep up to \(VPSavedAppearanceLook.maximumCount) looks. Remove one to make room."
        case .unavailable: "Your saved looks can’t be read by this version. They haven’t been changed."
        case .changed: "That look is no longer available."
        case .appearanceChanged: "Appearance changed in another window. Close and reopen this editor to save the current look."
        }
    }
}

/// The cached snapshot avoids decoding defaults in every lazy-grid cell. Storage is
/// serialized by the lock, including external defaults reloads. Observers are told
/// of a change only after the lock has been released: an observer called inside it
/// from another thread waits for SwiftUI, while a body waits for the lock.
@Observable
final class VPAppearanceStore: @unchecked Sendable {
    struct PresetChange: Equatable, Sendable {
        let previous: VPAppearancePreferences
        let applied: VPAppearancePreferences
    }

    static let storageKey = "appearance.preferences.v1"
    static let savedLooksKey = "appearance.saved-looks.v1"
    static let shared = VPAppearanceStore(defaults: .standard, checksMainActor: true)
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

    private struct Announcements: OptionSet, Sendable {
        let rawValue: Int
        static let preferences = Announcements(rawValue: 1)
        static let savedLooks = Announcements(rawValue: 2)
    }
    /// What defaults last held for one key, so an unrelated defaults write
    /// costs a comparison instead of a decode. Unknown after this store's
    /// own edits, which change the cached value without reading it back.
    private struct SeenRaw {
        var known = false
        var raw: NSObject?
        func matches(_ other: NSObject?) -> Bool {
            guard known else { return false }
            if let raw, let other { return raw.isEqual(other) }
            return raw == nil && other == nil
        }
    }
    @ObservationIgnored private let defaults: UserDefaults
    // Guarded by `lock`.
    @ObservationIgnored private var cached: VPAppearancePreferences
    @ObservationIgnored private var writable: Bool
    @ObservationIgnored private var cachedLooks: [VPSavedAppearanceLook]
    @ObservationIgnored private var looksWritable: Bool
    @ObservationIgnored private var seenPreferences = SeenRaw()
    @ObservationIgnored private var seenLooks = SeenRaw()
    @ObservationIgnored private var depth = 0
    @ObservationIgnored private var pending: Announcements = []
    @ObservationIgnored private var observer: NSObjectProtocol?
    @ObservationIgnored private let reloadGate = NSLock()
    @ObservationIgnored private var reloadScheduled = false

    var preferences: VPAppearancePreferences {
        access(keyPath: \.preferences)
        return lock.withLock { cached }
    }
    var canSave: Bool {
        access(keyPath: \.preferences)
        return lock.withLock { writable }
    }
    var savedLooks: [VPSavedAppearanceLook] {
        access(keyPath: \.savedLooks)
        return lock.withLock { cachedLooks }
    }
    var canEditSavedLooks: Bool {
        access(keyPath: \.savedLooks)
        return lock.withLock { looksWritable }
    }

    init(defaults: UserDefaults, checksMainActor: Bool = false, announcesOnMainActor: Bool? = nil) {
        self.defaults = defaults
        self.checksMainActor = checksMainActor
        self.announcesOnMainActor = announcesOnMainActor ?? checksMainActor
        let raw = defaults.object(forKey: Self.storageKey) as? NSObject
        let loaded = Self.load(raw)
        cached = loaded.value; writable = loaded.writable
        seenPreferences = SeenRaw(known: true, raw: raw)
        let rawLooks = defaults.object(forKey: Self.savedLooksKey) as? NSObject
        let looks = Self.loadSavedLooks(rawLooks)
        cachedLooks = looks.value; looksWritable = looks.writable
        seenLooks = SeenRaw(known: true, raw: rawLooks)
        decodes = 2
        observer = NotificationCenter.default.addObserver(forName: UserDefaults.didChangeNotification, object: nil, queue: nil) { [weak self] _ in
            // Never enter another store's lock synchronously from a defaults write.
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

    /// Runs `body` under the lock. What it changed is announced once the
    /// outermost call on this thread has released the lock.
    private func locked<T>(_ body: () throws -> T) rethrows -> T {
        lock.lock()
        depth += 1
        defer {
            depth -= 1
            var changes: Announcements = []
            if depth == 0 { changes = pending; pending = [] }
            lock.unlock()
            announce(changes)
        }
        return try body()
    }

    private func announce(_ changes: Announcements) {
        guard !changes.isEmpty else { return }
        if !announcesOnMainActor || Thread.isMainThread {
            notify(changes)
        } else {
            Task { @MainActor [self] in notify(changes) }
        }
    }

    /// Observers re-read; the values are already stored.
    private func notify(_ changes: Announcements) {
        if changes.contains(.preferences) { withMutation(keyPath: \.preferences) {} }
        if changes.contains(.savedLooks) { withMutation(keyPath: \.savedLooks) {} }
    }

    @discardableResult
    func update(_ change: (inout VPAppearancePreferences) -> Void) -> Bool {
        checkPublishThread()
        return locked {
            guard writable else { return false }
            var next = cached
            change(&next)
            next.version = VPAppearancePreferences.schemaVersion
            guard next != cached else { return true }
            guard let data = try? JSONEncoder().encode(next) else { return false }
            cached = next
            seenPreferences.known = false
            defaults.set(data, forKey: Self.storageKey)
            pending.insert(.preferences)
            return true
        }
    }

    func applyPreset(_ preset: VPInterfacePreset) -> PresetChange? {
        locked {
            reload()
            return applyLook(preset.preferences)
        }
    }

    @discardableResult
    func saveCurrentLook(named rawName: String, expected: VPAppearancePreferences) throws -> VPSavedAppearanceLook {
        try locked {
            reload()
            guard writable, looksWritable else { throw VPSavedAppearanceLookError.unavailable }
            guard expected == cached else { throw VPSavedAppearanceLookError.appearanceChanged }
            guard let name = VPSavedAppearanceLook.nameForSaving(rawName) else { throw VPSavedAppearanceLookError.invalidName }
            guard cachedLooks.count < VPSavedAppearanceLook.maximumCount else { throw VPSavedAppearanceLookError.limitReached }
            let key = VPSavedAppearanceLook.nameKey(name)
            guard !cachedLooks.contains(where: { VPSavedAppearanceLook.nameKey($0.name) == key }) else {
                throw VPSavedAppearanceLookError.duplicateName
            }
            guard !cachedLooks.contains(where: { $0.preferences == cached }) else { throw VPSavedAppearanceLookError.alreadySaved }
            let saved = VPSavedAppearanceLook(id: UUID(), name: name, preferences: cached)
            try persistLooks(cachedLooks + [saved])
            return saved
        }
    }

    func applySavedLook(_ look: VPSavedAppearanceLook) throws -> PresetChange? {
        try locked {
            reload()
            guard looksWritable, writable else { throw VPSavedAppearanceLookError.unavailable }
            guard cachedLooks.contains(look) else { throw VPSavedAppearanceLookError.changed }
            return applyLook(look.preferences)
        }
    }

    func removeSavedLook(_ look: VPSavedAppearanceLook) throws {
        try locked {
            reload()
            guard looksWritable else { throw VPSavedAppearanceLookError.unavailable }
            guard cachedLooks.contains(look) else { throw VPSavedAppearanceLookError.changed }
            try persistLooks(cachedLooks.filter { $0.id != look.id })
        }
    }

    private func applyLook(_ preferences: VPAppearancePreferences) -> PresetChange? {
        let change = PresetChange(previous: cached, applied: preferences)
        guard writable, change.previous != change.applied, update({ $0 = change.applied }) else { return nil }
        return change
    }

    /// A one-step undo is valid only until another appearance edit wins.
    /// Re-read storage before comparing in case its notification is pending.
    @discardableResult
    func undoPreset(_ change: PresetChange) -> Bool {
        locked {
            reload()
            guard writable, cached == change.applied else { return false }
            return update { $0 = change.previous }
        }
    }

    /// Explicit appearance-only recovery. Never clears navigation, accounts, media or history.
    func restoreDefaults() {
        checkPublishThread()
        locked {
            defaults.removeObject(forKey: Self.storageKey)
            cached = VPAppearancePreferences(); writable = true
            seenPreferences.known = false
            pending.insert(.preferences)
        }
    }

    func reload() {
        checkPublishThread()
        locked {
            // Any defaults write in the app arrives here. Decode only when
            // this store's own bytes are not the ones it last decoded.
            let raw = defaults.object(forKey: Self.storageKey) as? NSObject
            if !seenPreferences.matches(raw) {
                let loaded = Self.load(raw)
                decodes += 1
                seenPreferences = SeenRaw(known: true, raw: raw)
                if loaded.value != cached || loaded.writable != writable {
                    cached = loaded.value; writable = loaded.writable
                    pending.insert(.preferences)
                }
            }
            let rawLooks = defaults.object(forKey: Self.savedLooksKey) as? NSObject
            if !seenLooks.matches(rawLooks) {
                let looks = Self.loadSavedLooks(rawLooks)
                decodes += 1
                seenLooks = SeenRaw(known: true, raw: rawLooks)
                if looks.value != cachedLooks || looks.writable != looksWritable {
                    cachedLooks = looks.value; looksWritable = looks.writable
                    pending.insert(.savedLooks)
                }
            }
        }
    }

    private struct SavedLooksEnvelope: Codable {
        var version = 1
        let looks: [VPSavedAppearanceLook]
    }

    /// Called with the lock held.
    private func persistLooks(_ looks: [VPSavedAppearanceLook]) throws {
        checkPublishThread()
        let data = try JSONEncoder().encode(SavedLooksEnvelope(looks: looks))
        defaults.set(data, forKey: Self.savedLooksKey)
        cachedLooks = looks
        seenLooks.known = false
        pending.insert(.savedLooks)
    }

    private static func loadSavedLooks(_ raw: NSObject?) -> (value: [VPSavedAppearanceLook], writable: Bool) {
        guard let raw else { return ([], true) }
        guard let data = raw as? Data, data.count <= 32 * 1_024,
              let envelope = try? JSONDecoder().decode(SavedLooksEnvelope.self, from: data),
              envelope.version == 1, envelope.looks.count <= VPSavedAppearanceLook.maximumCount else { return ([], false) }
        let looks = envelope.looks
        guard looks.allSatisfy({ VPSavedAppearanceLook.nameForSaving($0.name) == $0.name
            && $0.preferences.version == VPAppearancePreferences.schemaVersion }),
              Set(looks.map(\.id)).count == looks.count,
              Set(looks.map { VPSavedAppearanceLook.nameKey($0.name) }).count == looks.count else { return ([], false) }
        return (looks, true)
    }

    private static func load(_ raw: NSObject?) -> (value: VPAppearancePreferences, writable: Bool) {
        guard let raw else { return (.init(), true) }
        guard let data = raw as? Data,
              let value = try? JSONDecoder().decode(VPAppearancePreferences.self, from: data),
              value.version == VPAppearancePreferences.schemaVersion else { return (.init(), false) }
        return (value, true)
    }
}

struct VPBrowserAppearanceModifier: ViewModifier {
    @Environment(\.dynamicTypeSize) private var systemTextSize

    func body(content: Content) -> some View {
        let p = VPAppearanceStore.shared.preferences
        content
            .modifier(VPSystemTextModifier())
            .dynamicTypeSize(p.textSize.resolved(system: systemTextSize))
            .preferredColorScheme(p.theme.browserColorScheme)
            .buttonBorderShape(p.corners.buttonBorder)
            .modifier(VPInterfaceMotionModifier())
    }
}

/// visionOS draws `.primary` and `.secondary` in white in both color schemes.
/// Give those styles the light look's ink once, for every screen. The colors
/// still turn white wherever a view keeps the dark scheme, such as artwork.
struct VPSystemTextModifier: ViewModifier {
    func body(content: Content) -> some View {
        #if os(visionOS)
        let light = VPColor.usesDaybreak
        content.foregroundStyle(
            // Bar buttons resolve an inherited `.primary` as black, so name it.
            light ? AnyShapeStyle(VPColor.textPrimary) : AnyShapeStyle(Color.white),
            light ? AnyShapeStyle(VPColor.textSecondary) : AnyShapeStyle(.secondary),
            light ? AnyShapeStyle(VPColor.textTertiary) : AnyShapeStyle(.tertiary)
        )
        #else
        content
        #endif
    }
}

/// A button that may leave its page. The environment's `dismiss` changes with
/// every move of a navigation stack and redraws whatever reads it, so the
/// button reads it and the page behind it does not. Pages that read it were
/// rebuilt on every push and Back above them (cold runs of candidate 91).
struct VPDismissButton<Label: View>: View {
    let action: (DismissAction) -> Void
    @ViewBuilder let label: () -> Label
    @Environment(\.dismiss) private var dismiss

    var body: some View { Button { action(dismiss) } label: { label() } }
}

/// Done, Cancel or Close in a bar. Without an action it only leaves.
extension VPDismissButton where Label == Text {
    init(_ title: LocalizedStringKey, action: @escaping (DismissAction) -> Void = { $0() }) {
        self.init(action: action) { Text(title) }
    }

    @_disfavoredOverload
    init(_ title: String, action: @escaping (DismissAction) -> Void = { $0() }) {
        self.init(action: action) { Text(title) }
    }
}

/// The system draws its bar title and back chevron in white, whatever is
/// behind them. In the light look, show the same title and action in ink.
/// Sheets keep the dark scheme and their own system bar.
struct VPNavigationTitleModifier: ViewModifier {
    /// `nil` leaves the page's own title alone.
    var title: String?
    /// Only for pages that are always pushed.
    var replacesBackButton = false
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        #if os(visionOS)
        let light = VPColor.usesDaybreak && colorScheme == .light
        let back = light && replacesBackButton
        titled(content)
            // Always for a pushed page: the look can change while it is open.
            .modifier(VPBackGesture(isActive: replacesBackButton) { dismiss in dismiss() })
            .navigationBarBackButtonHidden(back)
            .toolbar {
                if back {
                    ToolbarItem(placement: .topBarLeading) {
                        // The bar recolors a button's label, so the style draws it.
                        VPDismissButton { dismiss in dismiss() } label: {
                            Label("Back", systemImage: "chevron.backward")
                        }
                        .buttonStyle(VPBarButtonStyle())
                        .modifier(VPBackShortcut { dismiss in dismiss() })
                    }
                }
                if light, let title, !title.isEmpty {
                    ToolbarItem(placement: .topBarLeading) {
                        Text(title).font(VPFont.title1).foregroundStyle(VPColor.textPrimary)
                            .fixedSize().accessibilityAddTraits(.isHeader)
                    }
                    ToolbarItem(placement: .principal) { Color.clear.frame(width: 1, height: 1).accessibilityHidden(true) }
                }
            }
        #else
        titled(content)
        #endif
    }

    @ViewBuilder private func titled(_ content: Content) -> some View {
        if let title { content.navigationTitle(title) } else { content }
    }
}

struct VPInterfaceMotionModifier: ViewModifier {
    @Environment(\.accessibilityReduceMotion) private var systemReduceMotion

    func body(content: Content) -> some View {
        let motion = VPAppearanceStore.shared.preferences.motion
        content.transaction { motion.constrain(&$0, system: systemReduceMotion) }
    }
}

/// Keep video and on-artwork controls on their established dark contrast plane.
/// Unlike a preference this only affects descendants, not the browser window.
struct VPCinematicAppearanceModifier: ViewModifier {
    @Environment(\.colorScheme) private var colorScheme

    func body(content: Content) -> some View {
        content.environment(\.colorScheme, VPColor.usesDaybreak ? .dark : colorScheme)
            // The player's windows and the sheets that keep the dark plane follow the same corners.
            .buttonBorderShape(VPAppearanceStore.shared.preferences.corners.buttonBorder)
    }
}
