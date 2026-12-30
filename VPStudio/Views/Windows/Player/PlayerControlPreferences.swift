import Foundation
import os

/// App gain, not system volume. Store the mute bit and the last audible level
/// together so reopening while muted still has the right level to restore.
struct PlayerOutputPreference: Codable, Equatable, Sendable {
    static let storageKey = "player.output.preference"
    static let standard = Self()

    private(set) var audibleVolume: Float = 1
    private(set) var isMuted = false

    var outputVolume: Float { isMuted ? 0 : audibleVolume }

    func settingVolume(_ value: Float) -> Self {
        guard value.isFinite else { return self }
        var preference = self
        preference.isMuted = value <= 0
        if value > 0 { preference.audibleVolume = min(1, value) }
        return preference
    }

    func togglingMute() -> Self {
        var preference = self
        preference.isMuted.toggle()
        return preference
    }

    static func decode(_ data: Data) -> Self {
        guard var preference = try? JSONDecoder().decode(Self.self, from: data) else { return .standard }
        preference.audibleVolume = PlayerVolumePolicy.restoredVolume(lastAudibleVolume: preference.audibleVolume)
        return preference
    }

    var encoded: Data { (try? JSONEncoder().encode(self)) ?? Data() }
}

/// A single, non-sensitive UI preference shared by Settings, the player, and immersive controls.
/// AppStorage observes the encoded value across windows; Reset All Data clears its defaults domain.
struct PlayerControlPreferences: Codable, Equatable, Sendable {
    static let storageKey = "player.controls.configuration"
    static let seekIntervals = [5, 10, 15, 30]
    static let hideIntervals = [0, 3, 5, 8, 12]
    static let playbackSpeeds: [Float] = [0.25, 0.5, 0.75, 1, 1.25, 1.5, 1.75, 2, 3]

    enum Layout: String, Codable, CaseIterable, Identifiable, Sendable {
        case compact, comfortable
        var id: String { rawValue }
        var title: String { self == .compact ? "Compact" : "Comfortable" }
        var buttonScale: CGFloat { self == .compact ? 0.88 : 1 }
        var maximumWidth: CGFloat { self == .compact ? 680 : 840 }
    }

    enum Position: String, Codable, CaseIterable, Identifiable, Sendable {
        case bottom, raised, belowPicture
        var id: String { rawValue }
        var title: String {
            switch self {
            case .bottom: "Near the edge"
            case .raised: "Raised"
            case .belowPicture: "Below picture"
            }
        }
        var bottomPadding: CGFloat { self == .raised ? 56 : 18 }

        static var availableCases: [Self] {
            #if os(visionOS)
            allCases
            #else
            [.bottom, .raised]
            #endif
        }
    }

    enum TimelineClock: String, CaseIterable, Identifiable, Sendable {
        case remaining, totalDuration

        var id: String { rawValue }
        var title: String { self == .remaining ? "Time left" : "Total duration" }
    }

    enum DockShortcut: String, CaseIterable, Identifiable, Sendable {
        case automatic, episodes, chapters, audio
        #if os(visionOS)
        case viewing, versions, picture
        #endif
        case window, zoom, jump, off

        var id: String { rawValue }
        var title: String {
            switch self {
            case .automatic: "Auto"
            case .episodes: "Episodes"
            case .chapters: "Chapters"
            case .audio: "Audio"
            #if os(visionOS)
            case .viewing: "Viewing & Environments"
            case .versions: "Versions"
            case .picture: "Picture"
            #endif
            case .window: "Window fit"
            case .zoom: "Zoom"
            case .jump: "Jump"
            case .off: "Off"
            }
        }

        var symbol: String {
            switch self {
            case .automatic: "wand.and.stars"
            case .episodes: "rectangle.stack"
            case .chapters: "list.bullet.rectangle"
            case .audio: "waveform"
            #if os(visionOS)
            case .viewing: "mountain.2"
            case .versions: "film.stack"
            case .picture: "tv"
            #endif
            case .window: "rectangle.dashed"
            case .zoom: "crop"
            case .jump: "clock"
            case .off: "minus.circle"
            }
        }
    }

    var layout: Layout = .comfortable
    var position: Position = .bottom
    var hideAfterSeconds = 5
    // Retain the original shared interval as the fallback for both buttons.
    var seekInterval = 10
    private var backwardSkipOverride: Int?
    private var forwardSkipOverride: Int?
    var showsTechnicalInfo = false
    var showsSpeedShortcut = true
    var showsEnvironmentShortcut = true
    var showsDimShortcut = false
    // Missing keys retain the dock behavior of previously saved layouts.
    private var showsVolumeInDock: Bool?
    private var showsDockLabels: Bool?
    private var showsNextInDock: Bool?
    private var keyboardModeName: String?
    private var titleInDetachedDock: Bool?
    private var lastOverlayDockWasRaised: Bool?
    private var timelineClockName: String?
    // Keep the first pin in the original key so older layouts still round-trip.
    private var dockShortcutName: String?
    private var additionalDockShortcutNames: [String]?
    // Auto and Off temporarily hide the manual order. Older builds still
    // see the selected mode through dockShortcutName, never inactive pins.
    private var inactiveDockShortcutNames: [String]?

    var dockShortcut: DockShortcut {
        get { dockShortcutName.flatMap(DockShortcut.init(rawValue:)) ?? .automatic }
        set {
            dockShortcutName = newValue == .automatic ? nil : newValue.rawValue
            additionalDockShortcutNames = nil
            inactiveDockShortcutNames = nil
        }
    }

    private static func uniquePins(_ names: [String]) -> [DockShortcut] {
        var pins: [DockShortcut] = []
        for name in names {
            guard let pin = DockShortcut(rawValue: name), pin != .automatic, pin != .off,
                  !pins.contains(pin) else { continue }
            pins.append(pin)
        }
        return pins
    }

    var dockPins: [DockShortcut] {
        let first = dockShortcut
        guard first != .automatic, first != .off else { return [] }
        guard let extra = additionalDockShortcutNames else { return [first] }
        return Self.uniquePins([first.rawValue] + extra)
    }

    var inactiveDockPins: [DockShortcut] {
        guard let names = inactiveDockShortcutNames, dockPins.isEmpty else { return [] }
        return Self.uniquePins(names)
    }

    fileprivate mutating func useDockPins(_ pins: [DockShortcut]) {
        dockShortcut = pins.first ?? .off
        if pins.count > 1 { additionalDockShortcutNames = pins.dropFirst().map(\.rawValue) }
    }

    mutating func toggleDockShortcut(_ choice: DockShortcut) {
        var pins = dockPins
        guard choice != .automatic, choice != .off else {
            let saved = pins.isEmpty ? inactiveDockPins : pins
            dockShortcut = choice
            if !saved.isEmpty { inactiveDockShortcutNames = saved.map(\.rawValue) }
            return
        }
        if let index = pins.firstIndex(of: choice) {
            pins.remove(at: index)
        } else {
            pins.append(choice)
        }
        useDockPins(pins)
    }

    var timelineClock: TimelineClock {
        get { timelineClockName.flatMap(TimelineClock.init(rawValue:)) ?? .remaining }
        set { timelineClockName = newValue == .remaining ? nil : newValue.rawValue }
    }

    var prefersVolumeInDock: Bool {
        get { showsVolumeInDock ?? true }
        set { showsVolumeInDock = newValue ? nil : false }
    }

    var prefersDockLabels: Bool {
        get { showsDockLabels ?? true }
        set { showsDockLabels = newValue ? nil : false }
    }

    var prefersNextInDock: Bool {
        get { showsNextInDock ?? true }
        set { showsNextInDock = newValue ? nil : false }
    }

    var prefersTitleInDock: Bool {
        get { titleInDetachedDock == true }
        set { titleInDetachedDock = newValue ? true : nil }
    }

    var quickDockMove: PlayerDockMoveOffer {
        let destination: Position = position == .belowPicture
            ? (lastOverlayDockWasRaised == true ? .raised : .bottom)
            : .belowPicture
        return .init(from: position, to: destination)
    }

    /// A menu row can outlive its anchor while dismissing. Re-read the
    /// placement and change only it, not other settings edited meanwhile.
    func movingDock(_ offer: PlayerDockMoveOffer) -> Self? {
        guard offer == quickDockMove else { return nil }
        var value = self
        if offer.from != .belowPicture {
            value.lastOverlayDockWasRaised = offer.from == .raised ? true : nil
        }
        value.position = offer.to
        return value
    }

    var keyboardMode: PlayerKeyboardConfiguration.Mode {
        get { keyboardModeName.flatMap(PlayerKeyboardConfiguration.Mode.init(rawValue:)) ?? .classic }
        set { keyboardModeName = newValue == .classic ? nil : newValue.rawValue }
    }

    private var inheritedSkipSeconds: Int { Self.seekIntervals.contains(seekInterval) ? seekInterval : 10 }

    var skipBackwardSeconds: Int {
        get { backwardSkipOverride.flatMap { Self.seekIntervals.contains($0) ? $0 : nil } ?? inheritedSkipSeconds }
        set { backwardSkipOverride = skipOverride(for: newValue) }
    }

    var skipForwardSeconds: Int {
        get { forwardSkipOverride.flatMap { Self.seekIntervals.contains($0) ? $0 : nil } ?? inheritedSkipSeconds }
        set { forwardSkipOverride = skipOverride(for: newValue) }
    }

    private func skipOverride(for seconds: Int) -> Int? {
        seconds != inheritedSkipSeconds && Self.seekIntervals.contains(seconds) ? seconds : nil
    }

    var keyboardConfiguration: PlayerKeyboardConfiguration {
        .init(mode: keyboardMode, buttonSkipSeconds: skipBackwardSeconds,
              forwardButtonSeconds: skipForwardSeconds == skipBackwardSeconds ? nil : skipForwardSeconds)
    }

    static let standard = Self()
    static var focused: Self {
        var value = Self()
        value.layout = .compact
        value.hideAfterSeconds = 3
        value.showsSpeedShortcut = false
        value.showsEnvironmentShortcut = false
        return value
    }

    var autoHideDelay: Duration? {
        hideAfterSeconds == 0 ? nil : .seconds(hideAfterSeconds)
    }

    var backSymbol: String { "gobackward.\(skipBackwardSeconds)" }
    var forwardSymbol: String { "goforward.\(skipForwardSeconds)" }

    private var normalized: Self {
        var value = self
        if !Position.availableCases.contains(value.position) { value.position = .bottom }
        if !Self.hideIntervals.contains(value.hideAfterSeconds) { value.hideAfterSeconds = 5 }
        if !Self.seekIntervals.contains(value.seekInterval) { value.seekInterval = 10 }
        value.backwardSkipOverride = value.skipOverride(for: value.skipBackwardSeconds)
        value.forwardSkipOverride = value.skipOverride(for: value.skipForwardSeconds)
        if value.showsVolumeInDock == true { value.showsVolumeInDock = nil }
        if value.showsDockLabels == true { value.showsDockLabels = nil }
        if value.showsNextInDock == true { value.showsNextInDock = nil }
        if value.titleInDetachedDock == false { value.titleInDetachedDock = nil }
        if value.lastOverlayDockWasRaised == false { value.lastOverlayDockWasRaised = nil }
        if value.keyboardMode == .classic { value.keyboardModeName = nil }
        if value.timelineClock == .remaining { value.timelineClockName = nil }
        if value.dockShortcut == .automatic { value.dockShortcutName = nil }
        if value.inactiveDockShortcutNames != nil {
            let saved = value.inactiveDockPins
            value.inactiveDockShortcutNames = saved.isEmpty ? nil : saved.map(\.rawValue)
        }
        if value.additionalDockShortcutNames != nil {
            let extra = value.dockPins.dropFirst()
            value.additionalDockShortcutNames = extra.isEmpty ? nil : extra.map(\.rawValue)
        }
        return value
    }

    /// The last value decoded. The player reads its preferences dozens of
    /// times each time it redraws, always from the same stored bytes, and
    /// parsing JSON each time was a measurable share of every redraw.
    private static let lastDecoded = OSAllocatedUnfairLock<(data: Data, value: PlayerControlPreferences)?>(initialState: nil)
    /// Decodes performed, not served from `lastDecoded` (tests).
    static var decodeCount: Int { decodes.withLock { $0 } }
    private static let decodes = OSAllocatedUnfairLock(initialState: 0)

    static func decode(_ data: Data) -> Self {
        if let last = lastDecoded.withLock({ $0 }), last.data == data { return last.value }
        let value = decodeStored(data)
        lastDecoded.withLock { $0 = (data, value) }
        return value
    }

    private static func decodeStored(_ data: Data) -> Self {
        decodes.withLock { $0 += 1 }
        #if os(visionOS)
        // Only the AppStorage absence sentinel opts in. An encoded Balanced
        // layout (or other saved choice) must keep its placement.
        if data.isEmpty { return PlayerControlPreset.pictureFirst.applying(to: .standard) }
        #endif
        return (try? JSONDecoder().decode(Self.self, from: data))?.normalized ?? .standard
    }

    var encoded: Data {
        (try? JSONEncoder().encode(normalized)) ?? Data()
    }
}

/// Apply a displayed edit to the current preferences, not a copy of every
/// setting from when the button appeared. A stale arrow must not move a
/// different shortcut after another player or Settings edits the list.
struct PlayerDockShortcutEdit: Equatable {
    typealias Shortcut = PlayerControlPreferences.DockShortcut

    enum Action: Equatable {
        case select(Shortcut), restore, earlier(Shortcut), later(Shortcut)
    }

    let action: Action
    private let mode: Shortcut
    private let pins: [Shortcut]

    init(_ action: Action, in preferences: PlayerControlPreferences) {
        self.action = action
        mode = preferences.dockShortcut
        pins = preferences.dockPins.isEmpty ? preferences.inactiveDockPins : preferences.dockPins
    }

    func applying(to current: PlayerControlPreferences) -> PlayerControlPreferences? {
        guard self == Self(action, in: current) else { return nil }
        var result = current
        switch action {
        case .select(let choice):
            guard current.inactiveDockPins.isEmpty || choice == .automatic || choice == .off else { return nil }
            result.toggleDockShortcut(choice)
        case .restore:
            guard !current.inactiveDockPins.isEmpty else { return nil }
            result.useDockPins(pins)
        case .earlier(let pin), .later(let pin):
            var order = current.dockPins
            guard let index = order.firstIndex(of: pin) else { return nil }
            let destination = index + (action == .earlier(pin) ? -1 : 1)
            guard order.indices.contains(destination) else { return nil }
            order.swapAt(index, destination)
            result.useDockPins(order)
        }
        return result == current ? nil : result
    }
}

struct PlayerDockMoveOffer: Hashable {
    let from: PlayerControlPreferences.Position
    let to: PlayerControlPreferences.Position
}

enum PlayerControlPreset: String, CaseIterable, Identifiable {
    #if os(visionOS)
    case pictureFirst
    #endif
    case balanced
    case focused

    var id: Self { self }
    var title: String {
        switch self {
        case .balanced: "Balanced"
        #if os(visionOS)
        case .pictureFirst: "Picture First"
        #endif
        case .focused: "Focused"
        }
    }

    var symbol: String {
        switch self {
        case .balanced: "rectangle.bottomthird.inset.filled"
        #if os(visionOS)
        case .pictureFirst: "arrow.down.to.line"
        #endif
        case .focused: "viewfinder"
        }
    }

    var detail: String {
        switch self {
        case .balanced: "Roomier controls on the picture."
        #if os(visionOS)
        case .pictureFirst: "Title and controls below the movie."
        #endif
        case .focused: "A slimmer dock on the picture."
        }
    }

    func applying(to current: PlayerControlPreferences) -> PlayerControlPreferences {
        var value = current
        value.layout = self == .focused ? .compact : .comfortable
        #if os(visionOS)
        value.position = self == .pictureFirst ? .belowPicture : .bottom
        value.prefersTitleInDock = self == .pictureFirst
        #else
        value.position = .bottom
        #endif
        return value
    }

    static func matching(_ preferences: PlayerControlPreferences) -> Self? {
        allCases.first { $0.applying(to: preferences) == preferences }
    }
}

struct PlayerControlPresetChange {
    let previous: PlayerControlPreferences
    let applied: PlayerControlPreferences

    init?(current: PlayerControlPreferences, preset: PlayerControlPreset) {
        let next = preset.applying(to: current)
        guard current != next else { return nil }
        previous = current
        applied = next
    }

    func undo(ifCurrent current: PlayerControlPreferences) -> PlayerControlPreferences? {
        current == applied ? previous : nil
    }
}
