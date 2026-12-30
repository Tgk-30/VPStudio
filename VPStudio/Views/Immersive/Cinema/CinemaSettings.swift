#if os(visionOS)
import SwiftUI
import Observation
import AVFoundation
import simd

/// Serializable proxy for ImmersionStyle because it is not Equatable/Codable.
public enum CinemaImmersionStyle: String, Codable, Hashable, CaseIterable, Sendable {
    case mixed
    case full
    case progressive
}

/// Preset configurations for the cinema environment.
public enum CinemaPreset: String, CaseIterable, Identifiable, Codable, Sendable {
    case `default`, frontRow, backRow, imax, custom

    /// Front to back on every surface. Keep the existing IDs for saved seats.
    public static let selectablePresets: [CinemaPreset] = [.imax, .frontRow, .default, .backRow]

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .default: return "Default"
        case .frontRow: return "Front Row"
        case .backRow: return "Back Row"
        case .imax: return "IMAX"
        case .custom: return "Custom"
        }
    }

    var seatingTitle: String {
        switch self {
        case .default: "Balanced"
        case .imax: "Front Row"
        case .frontRow: "Up Close"
        default: title
        }
    }

    // Keep the existing geometry signatures to read saved seats and undo
    // changes without rewriting preferences. AsterSeat defines the live room.
    struct Layout {
        let width: Double, distance: Double, height: Double, tilt: Double
        var seat: SIMD3<Double> = .zero
        let darkness: Double, light: Double
        var immersion: CinemaImmersionStyle = .full
        var surroundings = true
    }

    var layout: Layout? {
        switch self {
        case .default: Layout(width: 6, distance: 4, height: 0, tilt: 0, darkness: 0.8, light: 0.1)
        case .frontRow: Layout(width: 5, distance: 2.5, height: -0.3, tilt: 5, darkness: 1, light: 0.05)
        case .backRow: Layout(width: 4.5, distance: 8, height: 0.5, tilt: -3, darkness: 0.6, light: 0.2,
                              immersion: .progressive, surroundings: false)
        case .imax: Layout(width: 10, distance: 3.5, height: 1, tilt: 8, seat: [0, 0.1, 0], darkness: 1, light: 0)
        case .custom: nil
        }
    }
}

/// The single source of truth for cinema environment configuration.
/// Uses `@Observable` for fine-grained SwiftUI observation and persists to `UserDefaults`.
@Observable
@MainActor
public final class CinemaSettings {
    struct SeatingGeometry: Equatable {
        let width: Double
        let distance: Double
        let height: Double
        let tilt: Double
        let seat: SIMD3<Double>

        fileprivate var isRestorable: Bool {
            SpatialControlPolicy.screenWidthRange.contains(width)
                && SpatialControlPolicy.screenDistanceRange.contains(distance)
                && SpatialControlPolicy.screenHeightRange.contains(height)
                && SpatialControlPolicy.screenTiltRange.contains(tilt)
                && [seat.x, seat.y, seat.z].allSatisfy(SpatialControlPolicy.seatOffsetRange.contains)
        }
    }

    struct SeatingChange {
        fileprivate let previous: SeatingGeometry
        let applied: SeatingGeometry
    }

    @ObservationIgnored private var persistsChanges = true
    @ObservationIgnored private let defaults: UserDefaults
    let preshow = CinemaPreshow()

    // MARK: Screen Geometry (in meters / degrees)
    public var screenWidth: Double       { didSet { persistIfNeeded() } }
    public var screenDistance: Double    { didSet { persistIfNeeded() } }
    public var screenHeight: Double      { didSet { persistIfNeeded() } }
    public var screenTilt: Double        { didSet { persistIfNeeded() } }
    public var seatOffset: SIMD3<Double> { didSet { persistIfNeeded() } }

    // MARK: Environment
    public var environmentDarkness: Double  { didSet { persistIfNeeded() } }  // 0.0...1.0
    public var ambientLighting: Double      { didSet { persistIfNeeded() } }  // 0.0...1.0

    // MARK: Immersion
    public var immersionStyleRaw: String    { didSet { persistIfNeeded() } }  // CinemaImmersionStyle.rawValue
    public var useSurroundingsEffect: Bool  { didSet { persistIfNeeded() } }

    // MARK: Playback
    var lightMode: CinemaLightMode {
        didSet {
            if lightMode != oldValue { rehearsal = nil }
            persistIfNeeded()
        }
    }
    private(set) var dimAmount: Double = 1
    var movieReflections = true { didSet { persistIfNeeded() } }

    /// Keep the original toggle and saved value compatible. Off used to
    /// leave the house lights up; only an explicit Dimmed choice holds them low.
    public var autoDimOnPlay: Bool {
        get { lightMode == .automatic || lightMode == .softPause }
        set { lightMode = newValue ? .automatic : .raised }
    }

    func setDimAmount(_ amount: Double) {
        guard amount.isFinite else { return }
        let value = AsterLighting.dimAmount(amount)
        guard value != dimAmount else { return }
        rehearsal = nil
        dimAmount = value
        // A slider should not rewrite every saved seat and room property.
        if persistsChanges { saveDimAmount() }
    }

    /// Rehearse on the real room, not on the movie's transport or preferences.
    /// A pending drag or Save belongs to exactly one visit to the editor.
    struct Rehearsal: Identifiable {
        enum Scene: String, CaseIterable { case watching, paused, finished }
        enum Edit { case scene(Scene), mode(CinemaLightMode), amount(Double), save, cancel }

        let id = UUID()
        var mode: CinemaLightMode
        var amount: Double
        var scene = Scene.watching
    }

    private(set) var rehearsal: Rehearsal?
    var previewLightsDimmed = false { didSet { rehearsal = nil } }

    func beginRehearsal() {
        guard rehearsal == nil else { return }
        rehearsal = Rehearsal(mode: lightMode, amount: dimAmount)
    }

    func editRehearsal(_ id: UUID, _ edit: Rehearsal.Edit) {
        guard let current = rehearsal, current.id == id else { return }
        switch edit {
        case .scene(let scene):
            rehearsal?.scene = scene
        case .mode(let mode):
            rehearsal?.mode = mode
        case .amount(let value):
            guard current.mode != .raised, value.isFinite else { return }
            if current.scene == .finished || (current.scene == .paused && current.mode == .automatic) {
                rehearsal?.scene = .watching
            }
            rehearsal?.amount = AsterLighting.dimAmount(value)
        case .cancel:
            rehearsal = nil
        case .save:
            rehearsal = nil
            guard lightMode != current.mode || dimAmount != current.amount else { return }
            withPersistenceDisabled {
                lightMode = current.mode
                dimAmount = current.amount
            }
            if persistsChanges { saveHouseLights() }
        }
    }

    func previewLighting(reduceMotion: Bool) -> AsterLighting {
        if let rehearsal {
            return AsterLighting(darkness: environmentDarkness, ambient: ambientLighting,
                                 mode: rehearsal.mode, requested: rehearsal.scene == .watching,
                                 ended: rehearsal.scene == .finished, failed: false, reduceMotion: reduceMotion,
                                 dimAmount: rehearsal.amount, paused: rehearsal.scene == .paused)
        }
        return AsterLighting(darkness: environmentDarkness, ambient: ambientLighting,
                             mode: .automatic, requested: previewLightsDimmed, ended: false,
                             failed: false, reduceMotion: reduceMotion, dimAmount: dimAmount)
    }

    func movieLighting(requested: Bool, ended: Bool, failed: Bool, reduceMotion: Bool,
                       paused: Bool = false) -> AsterLighting {
        AsterLighting(darkness: environmentDarkness, ambient: ambientLighting,
                      mode: lightMode, requested: requested, ended: ended,
                      failed: failed, reduceMotion: reduceMotion, dimAmount: dimAmount, paused: paused)
    }

    func backdropDarkness(for lights: AsterLighting) -> Double {
        let base = SpatialControlPolicy.clampedX(environmentDarkness, within: 0...1)
        let target = SpatialControlPolicy.targetDarkness(isPlaying: lights.lowered, base: base, enabled: true)
        return base + (target - base) * lights.backdropDimAmount
    }

    // MARK: Content
    public var videoAspectRatio: Double     { didSet { persistIfNeeded() } }

    // MARK: Derived
    public var screenSize: CGSize {
        CGSize(width: screenWidth, height: screenWidth / videoAspectRatio)
    }
    public var immersionStyle: CinemaImmersionStyle {
        get { CinemaImmersionStyle(rawValue: immersionStyleRaw) ?? .full }
        set { immersionStyleRaw = newValue.rawValue }
    }

    // MARK: Validation / Comfort
    /// Legacy depth, retained for saved configurations.
    var viewingDepth: Double { max(screenDistance - seatOffset.z, 0.75) }

    /// Horizontal field of view in degrees subtended by the screen.
    public var horizontalFOV: Double {
        2 * atan((screenWidth / 2) / viewingDepth) * (180.0 / .pi)
    }
    /// Whether the current configuration exceeds comfortable viewing limits (>60° FOV or <1.5m distance with width >2m).
    public var isComfortable: Bool {
        horizontalFOV <= 60 && (viewingDepth >= 1.5 || screenWidth <= 2.0)
    }

    // MARK: Preset
    public func apply(preset: CinemaPreset, baseAspectRatio: Double? = nil) {
        guard let layout = preset.layout else {
            if let baseAspectRatio, baseAspectRatio != videoAspectRatio {
                videoAspectRatio = baseAspectRatio
            }
            return
        }
        withPersistenceDisabled {
            applyGeometry(layout)
            environmentDarkness = layout.darkness
            ambientLighting = layout.light
            immersionStyle = layout.immersion
            useSurroundingsEffect = layout.surroundings
            if let baseAspectRatio { videoAspectRatio = baseAspectRatio }
        }
        persistIfNeeded()
    }

    /// In the live room, changing seats must not change the immersion style
    /// (which could disturb an AVKit dock), room lighting, or the movie ratio.
    @discardableResult
    func applySeating(_ preset: CinemaPreset) -> Bool {
        guard let layout = preset.layout else { return false }
        if screenWidth == layout.width, screenDistance == layout.distance,
           screenHeight == layout.height, screenTilt == layout.tilt, seatOffset == layout.seat {
            return true
        }
        withPersistenceDisabled { applyGeometry(layout) }
        persistIfNeeded()
        return true
    }

    var activeSeatingPreset: CinemaPreset {
        CinemaPreset.selectablePresets.first { $0.layout.map(matchesGeometry) == true } ?? .custom
    }

    var seatingGeometry: SeatingGeometry {
        .init(width: screenWidth, distance: screenDistance, height: screenHeight, tilt: screenTilt, seat: seatOffset)
    }

    func chooseSeat(_ preset: CinemaPreset) -> SeatingChange? {
        let previous = seatingGeometry
        guard applySeating(preset), seatingGeometry != previous, previous.isRestorable else { return nil }
        return .init(previous: previous, applied: seatingGeometry)
    }

    @discardableResult
    func undoSeat(_ change: SeatingChange) -> Bool {
        guard change.applied == seatingGeometry else { return false }
        withPersistenceDisabled { applyGeometry(change.previous) }
        persistIfNeeded()
        return true
    }

    private func applyGeometry(_ layout: CinemaPreset.Layout) {
        applyGeometry(.init(width: layout.width, distance: layout.distance, height: layout.height,
                            tilt: layout.tilt, seat: layout.seat))
    }

    private func applyGeometry(_ geometry: SeatingGeometry) {
        screenWidth = geometry.width
        screenDistance = geometry.distance
        screenHeight = geometry.height
        screenTilt = geometry.tilt
        seatOffset = geometry.seat
    }

    private func matchesGeometry(_ layout: CinemaPreset.Layout) -> Bool {
        abs(layout.width - screenWidth) < 0.15
            && abs(layout.distance - screenDistance) < 0.15
            && abs(layout.height - screenHeight) < 0.15
            && abs(layout.tilt - screenTilt) < 1.5
            && simd_distance(layout.seat, seatOffset) < 0.02
    }

    public var activePreset: CinemaPreset {
        get {
            for p in CinemaPreset.selectablePresets {
                guard let layout = p.layout else { continue }
                let match = matchesGeometry(layout)
                    && layout.immersion.rawValue == immersionStyleRaw
                    && layout.surroundings == useSurroundingsEffect
                    && abs(layout.darkness - environmentDarkness) < 0.05
                    && abs(layout.light - ambientLighting) < 0.05
                if match { return p }
            }
            return .custom
        }
        set {
            apply(preset: newValue, baseAspectRatio: videoAspectRatio)
        }
    }

    // MARK: Persistence Keys
    private enum Key {
        static let prefix = "CinemaEnvironment."
        static let screenWidth = prefix + "screenWidth"
        static let screenDistance = prefix + "screenDistance"
        static let screenHeight = prefix + "screenHeight"
        static let screenTilt = prefix + "screenTilt"
        static let seatOffsetX = prefix + "seatOffsetX"
        static let seatOffsetY = prefix + "seatOffsetY"
        static let seatOffsetZ = prefix + "seatOffsetZ"
        static let environmentDarkness = prefix + "environmentDarkness"
        static let ambientLighting = prefix + "ambientLighting"
        static let immersionStyle = prefix + "immersionStyle"
        static let useSurroundingsEffect = prefix + "useSurroundingsEffect"
        static let videoAspectRatio = prefix + "videoAspectRatio"
        static let autoDimOnPlay = SettingsKeys.cinemaAutoDimOnPlay
        static let softPause = prefix + "softPause"
        static let holdDimmed = prefix + "holdDimmed"
        static let dimAmount = prefix + "dimAmount"
        static let movieReflections = prefix + "movieReflections"
    }

    // MARK: Init
    public init(
        screenWidth: Double = 6.0,
        screenDistance: Double = 4.0,
        screenHeight: Double = 0.0,
        screenTilt: Double = 0.0,
        seatOffset: SIMD3<Double> = .zero,
        environmentDarkness: Double = 0.8,
        ambientLighting: Double = 0.1,
        immersionStyle: CinemaImmersionStyle = .full,
        useSurroundingsEffect: Bool = true,
        autoDimOnPlay: Bool = true,
        videoAspectRatio: Double = 16.0 / 9.0,
        loadPersisted: Bool = true,
        defaults: UserDefaults = .standard
    ) {
        self.defaults = defaults
        self.screenWidth = screenWidth
        self.screenDistance = screenDistance
        self.screenHeight = screenHeight
        self.screenTilt = screenTilt
        self.seatOffset = seatOffset
        self.environmentDarkness = environmentDarkness
        self.ambientLighting = ambientLighting
        self.immersionStyleRaw = immersionStyle.rawValue
        self.useSurroundingsEffect = useSurroundingsEffect
        self.lightMode = autoDimOnPlay ? .automatic : .raised
        self.videoAspectRatio = videoAspectRatio
        if loadPersisted { load() }
    }

    /// Convenience init from preset (does NOT auto-save).
    public convenience init(preset: CinemaPreset, baseAspectRatio: Double = 16.0 / 9.0) {
        self.init(loadPersisted: false)
        withPersistenceDisabled {
            apply(preset: preset, baseAspectRatio: baseAspectRatio)
        }
    }

    /// Restores the live, long-lived settings object after Reset All Data.
    ///
    /// `VPStudioApp` owns one `CinemaSettings` instance for the lifetime of the
    /// process. Removing the app's `UserDefaults` domain does not mutate that
    /// instance, and its next property change would otherwise persist the old
    /// pre-reset values again. Keep this update non-persisting so a reset leaves
    /// both memory and the defaults domain in a true fresh-install state.
    public func resetToDefaults() {
        previewLightsDimmed = false
        withPersistenceDisabled {
            apply(preset: .default, baseAspectRatio: 16.0 / 9.0)
            autoDimOnPlay = true
            dimAmount = 1
            movieReflections = true
        }
    }

    /// The settings sheet resets only Cinema preferences. The current
    /// movie's known aspect ratio is not a preference to reset mid-play.
    func restoreViewingDefaults() {
        previewLightsDimmed = false
        withPersistenceDisabled {
            apply(preset: .default)
            autoDimOnPlay = true
            dimAmount = 1
            movieReflections = true
        }
        persistIfNeeded()
    }

    // MARK: Persistence
    public func load() {
        withPersistenceDisabled { loadValues() }
    }

    private func loadValues() {
        let defs = defaults
        screenWidth = defs.object(forKey: Key.screenWidth) as? Double ?? screenWidth
        screenDistance = defs.object(forKey: Key.screenDistance) as? Double ?? screenDistance
        screenHeight = defs.object(forKey: Key.screenHeight) as? Double ?? screenHeight
        screenTilt = defs.object(forKey: Key.screenTilt) as? Double ?? screenTilt
        let sx = defs.object(forKey: Key.seatOffsetX) as? Double ?? seatOffset.x
        let sy = defs.object(forKey: Key.seatOffsetY) as? Double ?? seatOffset.y
        let sz = defs.object(forKey: Key.seatOffsetZ) as? Double ?? seatOffset.z
        seatOffset = SIMD3(sx, sy, sz)
        environmentDarkness = defs.object(forKey: Key.environmentDarkness) as? Double ?? environmentDarkness
        ambientLighting = defs.object(forKey: Key.ambientLighting) as? Double ?? ambientLighting
        immersionStyleRaw = defs.string(forKey: Key.immersionStyle) ?? immersionStyleRaw
        useSurroundingsEffect = defs.object(forKey: Key.useSurroundingsEffect) as? Bool ?? useSurroundingsEffect
        if let automatic = defs.object(forKey: Key.autoDimOnPlay) as? Bool {
            lightMode = automatic ? (defs.bool(forKey: Key.softPause) ? .softPause : .automatic)
                                  : (defs.bool(forKey: Key.holdDimmed) ? .dimmed : .raised)
        }
        rehearsal = nil
        dimAmount = AsterLighting.dimAmount(defs.object(forKey: Key.dimAmount) as? Double ?? 1)
        movieReflections = defs.object(forKey: Key.movieReflections) as? Bool ?? true
        videoAspectRatio = defs.object(forKey: Key.videoAspectRatio) as? Double ?? videoAspectRatio
    }

    public func save() {
        let defs = defaults
        defs.set(screenWidth, forKey: Key.screenWidth)
        defs.set(screenDistance, forKey: Key.screenDistance)
        defs.set(screenHeight, forKey: Key.screenHeight)
        defs.set(screenTilt, forKey: Key.screenTilt)
        defs.set(seatOffset.x, forKey: Key.seatOffsetX)
        defs.set(seatOffset.y, forKey: Key.seatOffsetY)
        defs.set(seatOffset.z, forKey: Key.seatOffsetZ)
        defs.set(environmentDarkness, forKey: Key.environmentDarkness)
        defs.set(ambientLighting, forKey: Key.ambientLighting)
        defs.set(immersionStyleRaw, forKey: Key.immersionStyle)
        defs.set(useSurroundingsEffect, forKey: Key.useSurroundingsEffect)
        saveHouseLights()
        if movieReflections { defs.removeObject(forKey: Key.movieReflections) }
        else { defs.set(false, forKey: Key.movieReflections) }
        defs.set(videoAspectRatio, forKey: Key.videoAspectRatio)
    }

    private func saveHouseLights() {
        let defs = defaults
        defs.set(autoDimOnPlay, forKey: Key.autoDimOnPlay)
        if lightMode == .softPause { defs.set(true, forKey: Key.softPause) }
        else { defs.removeObject(forKey: Key.softPause) }
        if lightMode == .dimmed {
            defs.set(true, forKey: Key.holdDimmed)
        } else {
            defs.removeObject(forKey: Key.holdDimmed)
        }
        saveDimAmount()
    }

    private func saveDimAmount() {
        if dimAmount == 1 { defaults.removeObject(forKey: Key.dimAmount) }
        else { defaults.set(dimAmount, forKey: Key.dimAmount) }
    }

    private func persistIfNeeded() {
        guard persistsChanges else { return }
        save()
    }

    private func withPersistenceDisabled(_ body: () -> Void) {
        let previous = persistsChanges
        persistsChanges = false
        body()
        persistsChanges = previous
    }
}
#endif
