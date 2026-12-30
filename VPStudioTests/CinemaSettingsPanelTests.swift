#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import simd
import UIKit
@testable import VPStudio

// Skipping the initial load doesn't prevent settings edits from saving.
private final class PanelStore {
    private let name = "cinema-panel-\(UUID())"
    let defaults: UserDefaults
    init() { defaults = UserDefaults(suiteName: name)! }
    deinit { defaults.removePersistentDomain(forName: name) }
}

// MARK: - CinemaSettingsPanel Tests

@Suite("CinemaSettingsPanel")
@MainActor
struct CinemaSettingsPanelTests {
    private let store = PanelStore()

    private func editablePreset(_ preset: CinemaPreset) -> CinemaSettings {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        settings.apply(preset: preset, baseAspectRatio: 16.0 / 9.0)
        return settings
    }

    // MARK: - Initialization

    @Test("panel stores the provided settings reference")
    func initializationStoresSettings() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings === settings)
    }

    @Test("panel reflects initial preset via settings")
    func initializationReflectsPreset() async throws {
        let settings = CinemaSettings(preset: .imax, baseAspectRatio: 16.0 / 9.0)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.activePreset == .imax)
        #expect(panel.settings.screenWidth == 10.0)
    }

    // MARK: - Bindings Propagation

    @Test("mutating screenWidth through settings propagates to panel")
    func screenWidthBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenWidth = 8.5
        #expect(panel.settings.screenWidth == 8.5)
    }

    @Test("mutating screenDistance through settings propagates to panel")
    func screenDistanceBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenDistance = 12.0
        #expect(panel.settings.screenDistance == 12.0)
    }

    @Test("mutating screenHeight through settings propagates to panel")
    func screenHeightBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenHeight = 2.5
        #expect(panel.settings.screenHeight == 2.5)
    }

    @Test("mutating screenTilt through settings propagates to panel")
    func screenTiltBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenTilt = -10.0
        #expect(panel.settings.screenTilt == -10.0)
    }

    @Test("mutating environmentDarkness through settings propagates to panel")
    func environmentDarknessBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.environmentDarkness = 0.35
        #expect(panel.settings.environmentDarkness == 0.35)
    }

    @Test("mutating ambientLighting through settings propagates to panel")
    func ambientLightingBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.ambientLighting = 0.75
        #expect(panel.settings.ambientLighting == 0.75)
    }

    @Test("mutating useSurroundingsEffect through settings propagates to panel")
    func useSurroundingsEffectBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.useSurroundingsEffect = false
        #expect(panel.settings.useSurroundingsEffect == false)
    }

    @Test("mutating immersionStyleRaw through settings propagates to panel")
    func immersionStyleRawBindingPropagation() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.immersionStyleRaw = CinemaImmersionStyle.progressive.rawValue
        #expect(panel.settings.immersionStyle == .progressive)
    }

    // MARK: - Seat geometry

    @Test(arguments: [0, 1, 2])
    func seatOffsetChangesOnlyTheEditedAxis(_ axis: Int) {
        let defaults = store.defaults
        let initial = [0.5, -0.3, 0.8]
        let target = [-1.2, 1.5, -1.9]
        var expected = SIMD3<Double>.zero
        expected[axis] = initial[axis]
        let settings = CinemaSettings(seatOffset: expected, loadPersisted: false, defaults: defaults)
        #expect(settings.seatingGeometry.seat == expected)
        settings.seatOffset[axis] = target[axis]
        expected[axis] = target[axis]
        #expect(settings.seatingGeometry.seat == expected)
        #expect(CinemaSettings(defaults: defaults).seatingGeometry.seat == expected)
    }

    @Test func seatOffsetChangesPreserveTheOtherAxes() {
        let defaults = store.defaults
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        settings.seatOffset.x = 1
        settings.seatOffset.y = 2
        settings.seatOffset.z = 3
        #expect(settings.seatingGeometry.seat == SIMD3(1, 2, 3))
        #expect(CinemaSettings(defaults: defaults).seatingGeometry.seat == SIMD3(1, 2, 3))
    }

    // MARK: - Preset Picker

    @Test("preset picker updates settings to frontRow")
    func presetPickerFrontRow() async throws {
        let settings = editablePreset(.default)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.activePreset = .frontRow
        #expect(panel.settings.activePreset == .frontRow)
        #expect(panel.settings.screenWidth == 5.0)
        #expect(panel.settings.screenDistance == 2.5)
    }

    @Test("preset picker updates settings to backRow")
    func presetPickerBackRow() async throws {
        let settings = editablePreset(.default)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.activePreset = .backRow
        #expect(panel.settings.activePreset == .backRow)
        #expect(panel.settings.screenDistance == 8.0)
        #expect(panel.settings.immersionStyle == .progressive)
    }

    @Test("preset picker updates settings to imax")
    func presetPickerImax() async throws {
        let settings = editablePreset(.default)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.activePreset = .imax
        #expect(panel.settings.activePreset == .imax)
        #expect(panel.settings.screenWidth == 10.0)
    }

    @Test("preset picker updates settings to custom")
    func presetPickerCustom() async throws {
        let settings = editablePreset(.default)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenWidth = 7.7
        #expect(panel.settings.activePreset == .custom)
    }


    @Test func chooseSeatAndUndoMaintainIndependentRoomPreferences() throws {
        let domain = "CinemaPanelFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(
            screenWidth: 7.25, screenDistance: 5.5, screenHeight: 0.6, screenTilt: 2,
            seatOffset: [0.2, 0, 0.4], environmentDarkness: 0.31, ambientLighting: 0.43,
            immersionStyle: .mixed, useSurroundingsEffect: false, autoDimOnPlay: false,
            videoAspectRatio: 2.39, loadPersisted: false, defaults: defaults
        )
        let original = settings.seatingGeometry
        let selection = settings.chooseSeat(.backRow)
        let change = try #require(selection)
        let repeated = settings.chooseSeat(.backRow)
        #expect(repeated == nil)
        #expect(settings.activeSeatingPreset == .backRow)
        #expect(settings.activePreset == .custom)
        #expect(settings.seatingGeometry == .init(width: 4.5, distance: 8, height: 0.5, tilt: -3, seat: .zero))

        func expectRoom(_ current: CinemaSettings, light: Double) {
            #expect(current.environmentDarkness == 0.31)
            #expect(current.ambientLighting == light)
            #expect(current.immersionStyle == .mixed)
            #expect(!current.useSurroundingsEffect)
            #expect(!current.autoDimOnPlay)
            #expect(current.videoAspectRatio == 2.39)
        }

        let reloadedSeat = CinemaSettings(defaults: defaults)
        #expect(reloadedSeat.seatingGeometry == settings.seatingGeometry)
        expectRoom(settings, light: 0.43)
        expectRoom(reloadedSeat, light: 0.43)

        settings.ambientLighting = 0.23
        let undone = settings.undoSeat(change)
        #expect(undone)
        #expect(settings.seatingGeometry == original)
        #expect(settings.activeSeatingPreset == .custom)
        let reloadedUndo = CinemaSettings(defaults: defaults)
        #expect(reloadedUndo.seatingGeometry == original)
        expectRoom(settings, light: 0.23)
        expectRoom(reloadedUndo, light: 0.23)
        let repeatedUndo = settings.undoSeat(change)
        #expect(!repeatedUndo)
    }

    @Test func manualGeometryChangeRetiresSeatUndo() throws {
        let domain = "CinemaPanelFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(loadPersisted: false, defaults: defaults)
        let selection = settings.chooseSeat(.backRow)
        let change = try #require(selection)
        settings.seatOffset.z = 0.4
        let adjusted = settings.seatingGeometry
        let undone = settings.undoSeat(change)
        #expect(!undone)
        #expect(settings.seatingGeometry == adjusted)
        #expect(CinemaSettings(defaults: defaults).seatingGeometry == adjusted)
    }


    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func seatSectionShowsTheSelectedGeometryAndUndoAtLargestText(size: DynamicTypeSize) throws {
        let width: CGFloat = size.isAccessibilitySize ? 440 : 540
        var selectedByAction: CinemaPreset?
        var undoCount = 0
        let source = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_PREVIEW_BUNDLE"]
        let bundle = try source.map { path in try #require(Bundle(path: path)) } ?? .main
        let section = CinemaSeatPresetSection(
            selected: .backRow,
            canUndo: true,
            onSelect: { selectedByAction = $0 },
            onUndo: { undoCount += 1 }
        )
        let renderer = ImageRenderer(content: section
            .environment(\.cinemaSeatPreview, .init(bundle: bundle))
            .padding(20).frame(width: width).background(VPColor.abyss)
            .environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, size))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #expect(image.width == Int(width * renderer.scale))
        #expect(image.height > Int(230 * renderer.scale))
        #expect(selectedByAction == nil)
        #expect(undoCount == 0)

        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_SEATING_OUTPUT"] {
            let folder = URL(fileURLWithPath: output, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let data = try #require(UIImage(cgImage: image).pngData())
            let name = size.isAccessibilitySize ? "seat-chooser-largest.png" : "seat-chooser-standard.png"
            try data.write(to: folder.appending(path: name))
        }
    }

    // MARK: - Action Buttons

    @Test("live preset and confirmed restore persist, without resetting the movie or unrelated keys")
    func restoreViewingDefaults() throws {
        let domain = "CinemaPanelFixture.\(UUID())"
        let defs = try #require(UserDefaults(suiteName: domain))
        defer { defs.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(videoAspectRatio: 2.39, loadPersisted: false, defaults: defs)
        defs.set("unchanged", forKey: "unrelated")
        settings.apply(preset: .backRow)
        #expect(CinemaSettings(defaults: defs).activePreset == .backRow)
        settings.seatOffset.z = 0.4
        settings.autoDimOnPlay = false
        #expect(settings.activePreset == .custom)
        settings.restoreViewingDefaults()
        let reloaded = CinemaSettings(defaults: defs)
        #expect(reloaded.activePreset == .default)
        #expect(reloaded.seatOffset == .zero && reloaded.autoDimOnPlay)
        #expect(reloaded.videoAspectRatio == 2.39)
        #expect(defs.string(forKey: "unrelated") == "unchanged")
    }

    @Test("reset to preset button applies active preset with current aspect ratio")
    func resetToPresetButton() async throws {
        let settings = editablePreset(.frontRow)
        settings.screenWidth = 2.0
        settings.screenDistance = 1.0
        let panel = CinemaSettingsPanel(settings: settings)
        // Explicitly apply frontRow preset since activePreset is now .custom after mutations
        panel.settings.apply(
            preset: .frontRow,
            baseAspectRatio: panel.settings.videoAspectRatio
        )
        #expect(panel.settings.screenWidth == 5.0)
        #expect(panel.settings.screenDistance == 2.5)
        #expect(panel.settings.videoAspectRatio == 16.0 / 9.0)
    }


    // MARK: - Comfort Warning Logic

    @Test("comfort warning is shown for default settings")
    func comfortWarningDefault() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.isComfortable == false)
    }

    @Test("comfort warning is hidden for comfortable configuration")
    func comfortWarningHidden() async throws {
        // width=3.0, distance=4.0 → FOV ≈ 36.9° ≤ 60°
        let settings = CinemaSettings(screenWidth: 3.0, screenDistance: 4.0, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.isComfortable == true)
    }

    @Test("comfort warning is shown for very close large screen")
    func comfortWarningCloseLargeScreen() async throws {
        let settings = CinemaSettings(screenWidth: 8.0, screenDistance: 1.2, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.isComfortable == false)
    }

    @Test("comfort warning is shown for close small screen with high FOV")
    func comfortWarningCloseSmallScreen() async throws {
        // width=1.5, distance=1.2 → FOV ≈ 64° > 60°, so NOT comfortable
        let settings = CinemaSettings(screenWidth: 1.5, screenDistance: 1.2, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.isComfortable == false)
    }

    @Test("comfort warning updates when screenWidth changes")
    func comfortWarningUpdatesOnWidthChange() async throws {
        let settings = CinemaSettings(screenWidth: 3.0, screenDistance: 4.0, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.isComfortable == true)
        panel.settings.screenWidth = 12.0
        #expect(panel.settings.isComfortable == false)
    }

    // MARK: - FOV & Screen Size

    @Test func widescreenGeometry() {
        let settings = CinemaSettings(screenWidth: 6.0, videoAspectRatio: 16.0 / 9.0, loadPersisted: false, defaults: store.defaults)
        #expect(settings.screenSize == CGSize(width: 6, height: 3.375))
    }

    @Test func fourByThreeGeometry() {
        let settings = CinemaSettings(screenWidth: 4.0, videoAspectRatio: 4.0 / 3.0, loadPersisted: false, defaults: store.defaults)
        #expect(settings.screenSize == CGSize(width: 4, height: 3))
    }

    @Test("horizontal FOV within expected range for default settings")
    func horizontalFOVDefault() async throws {
        let settings = CinemaSettings(screenWidth: 6.0, screenDistance: 4.0, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        let fov = panel.settings.horizontalFOV
        #expect(fov > 70.0 && fov < 75.0)
    }

    @Test("horizontal FOV approaches zero for tiny width")
    func horizontalFOVTinyWidth() async throws {
        let settings = CinemaSettings(screenWidth: 0.01, screenDistance: 4.0, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.horizontalFOV < 1.0)
    }

    // MARK: - Slider Range Validation

    @Test("screenWidth slider range is 1 to 10")
    func screenWidthSliderRange() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.screenWidth >= 1.0)
        #expect(panel.settings.screenWidth <= 10.0)
    }

    @Test("screenDistance slider range is 1.5 to 15")
    func screenDistanceSliderRange() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.screenDistance >= 1.5)
        #expect(panel.settings.screenDistance <= 15.0)
    }

    @Test("screenHeight slider range is -2 to 4")
    func screenHeightSliderRange() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.screenHeight >= -2.0)
        #expect(panel.settings.screenHeight <= 4.0)
    }

    @Test("screenTilt slider range is -15 to 15")
    func screenTiltSliderRange() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.screenTilt >= -15.0)
        #expect(panel.settings.screenTilt <= 15.0)
    }

    @Test("environmentDarkness slider range is 0 to 1")
    func environmentDarknessSliderRange() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.environmentDarkness >= 0.0)
        #expect(panel.settings.environmentDarkness <= 1.0)
    }

    @Test("ambientLighting slider range is 0 to 1")
    func ambientLightingSliderRange() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.ambientLighting >= 0.0)
        #expect(panel.settings.ambientLighting <= 1.0)
    }

    // MARK: - Immersion Style Picker

    @Test("immersion style picker options include all cases")
    func immersionStylePickerOptions() async throws {
        let styles = CinemaImmersionStyle.allCases
        #expect(styles.count == 3)
        #expect(styles.contains(.mixed))
        #expect(styles.contains(.full))
        #expect(styles.contains(.progressive))
    }

    @Test("immersion style picker updates raw value")
    func immersionStylePickerUpdates() async throws {
        let settings = CinemaSettings(immersionStyle: .full, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.immersionStyle = .mixed
        #expect(panel.settings.immersionStyleRaw == CinemaImmersionStyle.mixed.rawValue)
    }

    // MARK: - Panel Lifecycle & Derived Consistency

    @Test("panel screenSize is consistent with width and aspect ratio")
    func panelScreenSizeConsistency() async throws {
        let settings = CinemaSettings(screenWidth: 8.0, videoAspectRatio: 2.0, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.screenSize.width == 8.0)
        #expect(panel.settings.screenSize.height == 4.0)
    }

    @Test("panel preserves custom values after custom preset selection")
    func panelPreservesCustomValues() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenWidth = 7.2
        panel.settings.screenDistance = 5.5
        panel.settings.activePreset = .custom
        #expect(panel.settings.screenWidth == 7.2)
        #expect(panel.settings.screenDistance == 5.5)
    }

    @Test("panel resets all geometry values when switching from custom to default preset")
    func panelResetFromCustomToDefault() async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.screenWidth = 9.9
        panel.settings.screenDistance = 14.0
        panel.settings.screenHeight = 3.9
        panel.settings.screenTilt = -14.0
        panel.settings.activePreset = .default
        #expect(panel.settings.screenWidth == 6.0)
        #expect(panel.settings.screenDistance == 4.0)
        #expect(panel.settings.screenHeight == 0.0)
        #expect(panel.settings.screenTilt == 0.0)
    }

    @Test("panel surroundings effect toggle flips boolean")
    func surroundingsEffectToggle() async throws {
        let settings = CinemaSettings(useSurroundingsEffect: true, loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        panel.settings.useSurroundingsEffect.toggle()
        #expect(panel.settings.useSurroundingsEffect == false)
    }

    @Test("panel seat offset within stepper range")
    func seatOffsetWithinStepperRange() async throws {
        let settings = CinemaSettings(seatOffset: SIMD3(1.5, -1.5, 0.5), loadPersisted: false, defaults: store.defaults)
        let panel = CinemaSettingsPanel(settings: settings)
        #expect(panel.settings.seatOffset.x >= -2.0 && panel.settings.seatOffset.x <= 2.0)
        #expect(panel.settings.seatOffset.y >= -2.0 && panel.settings.seatOffset.y <= 2.0)
        #expect(panel.settings.seatOffset.z >= -2.0 && panel.settings.seatOffset.z <= 2.0)
    }
}
#endif

/// The Cinema panel offers only real seats, lets a seat change be undone, and
/// restores defaults only after the viewer confirms.
@MainActor
@Suite("Cinema settings panel behaviour", .serialized)
struct CinemaSettingsPanelBehaviourTests {
    private let store = PanelStore()

    private func panel(_ configure: (CinemaSettings) -> Void = { _ in })
        -> (SwiftUIViewDiagnosticHost.LiveHost, CinemaSettings) {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        configure(settings)
        let host = SwiftUIViewDiagnosticHost.LiveHost(CinemaSettingsPanel(settings: settings)
            .defaultAppStorage(store.defaults), height: 3_000)
        return (host, settings)
    }

    @Test func onlyTheFourRealSeatsAreOffered() async throws {
        let (host, _) = panel()
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            let labels = host.accessibleText()
            return CinemaPreset.selectablePresets.allSatisfy { preset in
                labels.contains { $0.hasPrefix(preset.seatingTitle + ", ") }
            }
        }, "\(host.accessibleText())")
        #expect(CinemaPreset.selectablePresets.count == 4)
        #expect(!CinemaPreset.selectablePresets.contains(.custom))
        #expect(!host.accessibleText().contains { $0.hasPrefix(CinemaPreset.custom.seatingTitle + ", ") })
    }

    @Test func choosingASeatCanBeUndoneWithoutTouchingTheLights() async throws {
        let (host, settings) = panel()
        defer { host.close() }
        let seat = CinemaPreset.backRow.seatingTitle + ", "
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.hasPrefix(seat) }
        })
        let original = settings.seatingGeometry
        let dim = settings.dimAmount
        #expect(!host.accessibleText().contains("Undo Seat Change"))

        try #require(host.activate(seat))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains("Undo Seat Change")
        }, "\(host.accessibleText())")
        #expect(settings.activeSeatingPreset == .backRow)
        #expect(settings.seatingGeometry != original)

        try #require(host.activate("Undo Seat Change"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            settings.seatingGeometry == original && !host.accessibleText().contains("Undo Seat Change")
        })
        #expect(settings.dimAmount == dim)
    }

    #if DEBUG && targetEnvironment(simulator)
    @Test(arguments: [0, 143, 183, -1])
    func reopeningDuringCancelPresentsExactlyOnce(offsetMS: Int) async throws {
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        settings.setDimAmount(0.4)
        settings.movieReflections = false
        var flag: Binding<Bool>?
        var panel = CinemaSettingsPanel(settings: settings)
        panel.observeRestoreConfirmation = { flag = $0 }
        let host = SwiftUIViewDiagnosticHost.LiveHost(panel.defaultAppStorage(store.defaults), height: 3_000)
        defer { host.close() }
        let presenter = try #require(host.rootView.window?.rootViewController)
        func restore() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Restore Cinema Defaults" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        func asking() -> Bool {
            host.presentedText().contains { $0.contains("Restore Cinema defaults?") }
        }
        func ready() -> Bool {
            guard let alert = presenter.presentedViewController else { return false }
            return alert.viewIfLoaded?.window != nil && !alert.isBeingPresented && !alert.isBeingDismissed
                && alert.transitionCoordinator == nil && asking()
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { flag != nil && restore() != nil })
        let live = try #require(flag)
        let first = try #require(restore())
        try #require(first.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4), ready))
        let old = try #require(presenter.presentedViewController)
        try #require(host.activatePresented("Cancel"))
        if offsetMS < 0 {
            // Reproduce the original text-only dismissal gate at its earliest edge.
            let deadline = ContinuousClock.now + .seconds(4)
            while asking() && ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(1)) }
        } else if offsetMS > 0 {
            try await Task.sleep(for: .milliseconds(offsetMS))
        }
        let before = live.wrappedValue
        let second = restore() ?? first
        try #require(second.accessibilityActivate())
        let after = live.wrappedValue
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController !== old && live.wrappedValue && ready()
        }
        #expect(appeared, "Restore \(offsetMS) ms: \(before) → \(after); flag=\(live.wrappedValue), visible=\(asking())")
        if appeared { try #require(host.activatePresented("Cancel")) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController == nil && presenter.transitionCoordinator == nil
                && (!appeared || !live.wrappedValue) && restore() != nil
        })
        #expect(!live.wrappedValue)
        let third = try #require(restore())
        try #require(third.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { live.wrappedValue && ready() })
        try #require(host.activatePresented("Cancel"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            !live.wrappedValue && presenter.presentedViewController == nil
        })
        #expect(settings.dimAmount < 1 && !settings.movieReflections)
    }

    /// Batch 44: the stuck state of run 60 (143 ms) without machine load. A
    /// second Restore during Cancel's dismissal queues; when SwiftUI's false
    /// arrives the request re-arms at the earliest edge a slow main thread
    /// can produce. The panel must still present the confirmation exactly
    /// once and then answer the next Restore, never stay "asked for" with
    /// nothing shown.
    @Test func reopeningAtTheEarliestReArmStillPresentsTheConfirmation() async throws {
        VPConfirmationReplayTiming.immediate = true
        defer { VPConfirmationReplayTiming.immediate = false }
        let settings = CinemaSettings(loadPersisted: false, defaults: store.defaults)
        var flag: Binding<Bool>?
        var panel = CinemaSettingsPanel(settings: settings)
        panel.observeRestoreConfirmation = { flag = $0 }
        let host = SwiftUIViewDiagnosticHost.LiveHost(panel.defaultAppStorage(store.defaults), height: 3_000)
        defer { host.close() }
        let presenter = try #require(host.rootView.window?.rootViewController)
        func restore() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Restore Cinema Defaults" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        func asking() -> Bool { host.presentedText().contains { $0.contains("Restore Cinema defaults?") } }
        func ready() -> Bool {
            guard let alert = presenter.presentedViewController else { return false }
            return alert.viewIfLoaded?.window != nil && !alert.isBeingPresented && !alert.isBeingDismissed
                && alert.transitionCoordinator == nil && asking()
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { flag != nil && restore() != nil })
        let live = try #require(flag)
        try #require(try #require(restore()).accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4), ready))
        let old = try #require(presenter.presentedViewController)
        try #require(host.activatePresented("Cancel"))
        // Before Cancel's false arrives: this request queues.
        let queuedWhilePresented = live.wrappedValue
        try #require(try #require(restore()).accessibilityActivate())
        let appeared = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController !== old && live.wrappedValue && ready()
        }
        #expect(appeared, "queued while presented: \(queuedWhilePresented); flag=\(live.wrappedValue), visible=\(asking()), presented=\(presenter.presentedViewController != nil)")
        if appeared { try #require(host.activatePresented("Cancel")) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController == nil && presenter.transitionCoordinator == nil && restore() != nil
        })
        // Never "asked for" with nothing shown.
        #expect(!live.wrappedValue || presenter.presentedViewController != nil, "flag stuck on with no alert")
        // The next Restore is answered.
        try #require(try #require(restore()).accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { live.wrappedValue && ready() },
                "the next Restore was swallowed: flag=\(live.wrappedValue), visible=\(asking())")
        if ready() { try #require(host.activatePresented("Cancel")) }
    }
    #endif

    private struct RemovalFixture: View {
        @VPConfirmation private var target: String?
        let dialog: Bool
        let remove: (String) -> Void

        var body: some View {
            VStack {
                Button("First entry") { target = "First" }
                Button("Second entry") { target = "Second" }
            }
            .vpConfirmationReplay($target, dialog: dialog)
            .confirmationDialog("Remove entry?", isPresented: dialog ? $target.presentation : .constant(false),
                                titleVisibility: .visible, presenting: target) { entry in
                Button("Remove", role: .destructive) { remove(entry) }
                Button("Keep") {}
            } message: { entry in
                Text("Remove \(entry) from this list?")
            }
            .alert("Remove entry?", isPresented: dialog ? .constant(false) : $target.presentation, presenting: target) { entry in
                Button("Remove", role: .destructive) { remove(entry) }
                Button("Cancel", role: .cancel) {}
            } message: { entry in
                Text("Remove \(entry) from this list?")
            }
        }
    }

    @Test(arguments: [true, false])
    func queuedRemovalReopensOnlyTheConfirmationAndNeverReplaysTheDestructiveAction(dialog: Bool) async throws {
        var removed: [String] = []
        let host = SwiftUIViewDiagnosticHost.LiveHost(RemovalFixture(dialog: dialog) { removed.append($0) })
        defer { host.close() }
        let presenter = try #require(host.rootView.window?.rootViewController)
        func presented(_ target: String) -> Bool {
            guard let alert = presenter.presentedViewController,
                  !alert.isBeingPresented, !alert.isBeingDismissed, alert.transitionCoordinator == nil else { return false }
            return host.presentedText().contains { $0.contains("Remove \(target) from this list?") }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Second entry") })
        let second = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Second entry" && $0.accessibilityTraits.contains(.button)
        })
        try #require(host.activate("First entry"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { presented("First") })
        try #require(host.activatePresented(dialog ? "Keep" : "Cancel"))
        try #require(second.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { presented("Second") },
                     "\(host.presentedText())")
        #expect(removed.isEmpty)
        try #require(host.activatePresented("Remove"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            presenter.presentedViewController == nil && removed == ["Second"]
        })
        #expect(removed == ["Second"])
    }


    @Observable @MainActor fileprivate final class TabChoice {
        var tab = 0
    }

    private struct TabbedRemoval: View {
        @Bindable var choice: TabChoice
        let remove: (String) -> Void

        var body: some View {
            TabView(selection: $choice.tab) {
                RemovalFixture(dialog: true, remove: remove)
                    .tabItem { Label("Entries", systemImage: "list.bullet") }
                    .tag(0)
                Text("Another tab")
                    .tabItem { Label("Other", systemImage: "square") }
                    .tag(1)
            }
        }
    }

    /// Leaving the tab while a second removal waits for the first dialog to
    /// finish closing retires that request. Coming back must not ask about
    /// the waiting entry on its own, must remove nothing, and the next tap
    /// must ask exactly about the entry tapped.
    @Test func leavingTheTabDuringAQueuedRemovalNeitherReplaysItNorWedgesTheNextOne() async throws {
        var removed: [String] = []
        let choice = TabChoice()
        let host = SwiftUIViewDiagnosticHost.LiveHost(TabbedRemoval(choice: choice) { removed.append($0) })
        defer { host.close() }
        let presenter = try #require(host.rootView.window?.rootViewController)
        func presented(_ target: String) -> Bool {
            guard let alert = presenter.presentedViewController,
                  !alert.isBeingPresented, !alert.isBeingDismissed, alert.transitionCoordinator == nil else { return false }
            return host.presentedText().contains { $0.contains("Remove \(target) from this list?") }
        }
        func settled() -> Bool { presenter.presentedViewController == nil && presenter.transitionCoordinator == nil }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Second entry") })
        let second = try #require(SwiftUIViewDiagnosticHost.elements(host.rootView).first {
            $0.accessibilityLabel == "Second entry" && $0.accessibilityTraits.contains(.button)
        })
        try #require(host.activate("First entry"))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { presented("First") })
        // One turn: keep, ask about Second while the dialog is still closing,
        // and switch tabs before the dialog's delayed completion can run.
        try #require(host.activatePresented("Keep"))
        try #require(second.accessibilityActivate())
        choice.tab = 1
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            settled() && host.accessibleText().contains("Another tab")
        }, "\(host.accessibleText()) \(host.presentedText())")

        choice.tab = 0
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            host.accessibleText().contains("First entry")
        })
        // A replay of Second would now be presenting; this tap would then
        // only queue behind it, and a wedged request would never present.
        try #require(host.activate("First entry"))
        let asked = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { presented("First") }
        #expect(asked, "\(host.presentedText())")
        #expect(!host.presentedText().contains { $0.contains("Remove Second from this list?") })
        #expect(removed.isEmpty)
        if asked { try #require(host.activatePresented("Keep")) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { settled() })
        #expect(removed.isEmpty)
    }
    @Test func confirmationRetiresStaleDismissalsAndQueuedOwners() async throws {
        let request = VPConfirmationRequest<String?>(initial: "A", empty: nil, isActive: { $0 != nil })
        request.set("B")
        request.presentation.wrappedValue = false
        let old = try #require(request.dismissalID)
        request.set("C")
        #expect(request.current == nil)
        request.complete(old)
        // Batch 44b: a queued request is shown only after the closed
        // confirmation has been drawn, never inside the completing update.
        #expect(request.current == nil, "re-armed before the closed confirmation was drawn")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { request.current == "C" })

        request.presentation.wrappedValue = false
        let next = try #require(request.dismissalID)
        request.set("D")
        request.complete(old)
        #expect(request.current == nil)
        request.set(nil)
        request.complete(next)
        #expect(request.current == nil)
        // The owner's reset also cancels a replay: "D" must never appear later.
        let lateReplay = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .milliseconds(300)) { request.current != nil }
        #expect(!lateReplay, "a reset request reappeared: \(String(describing: request.current))")

        request.set("E")
        request.presentation.wrappedValue = false
        let detached = try #require(request.dismissalID)
        request.set("F")
        request.retire()
        request.complete(detached)
        #expect(request.current == nil)
    }

    @Test func restoringDefaultsWaitsForConfirmation() async throws {
        let (host, settings) = panel {
            _ = $0.chooseSeat(.backRow)
            $0.setDimAmount(0.4)
            $0.movieReflections = false
        }
        defer { host.close() }
        let changed = settings.seatingGeometry
        let isAsking = { host.presentedText().contains { $0.contains("Restore Cinema defaults?") } }

        let presenter = try #require(host.rootView.window?.rootViewController)
        func restoreButton() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Restore Cinema Defaults" && $0.accessibilityTraits.contains(.button)
                    && !$0.accessibilityTraits.contains(.notEnabled)
            }
        }
        func readyToPresent() -> Bool {
            presenter.presentedViewController == nil && presenter.transitionCoordinator == nil
                && presenter.viewIfLoaded?.window != nil && restoreButton() != nil
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(readyToPresent))
        let first = try #require(restoreButton())
        try #require(first.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4), isAsking),
                     "\(host.presentedText())")
        #expect(settings.seatingGeometry == changed && settings.dimAmount < 1 && !settings.movieReflections)

        // Alert text can be available before the presentation has completed.
        func answer(_ label: String) async throws {
            func liveAction() -> NSObject? {
                guard let alert = presenter.presentedViewController, !alert.isBeingPresented,
                      !alert.isBeingDismissed, alert.transitionCoordinator == nil,
                      let view = alert.viewIfLoaded, view.window != nil else { return nil }
                return SwiftUIViewDiagnosticHost.elements(view).first {
                    $0.accessibilityLabel == label && $0.accessibilityTraits.contains(.button)
                        && !$0.accessibilityTraits.contains(.notEnabled)
                }
            }
            try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { liveAction() != nil })
            let action = try #require(liveAction())
            try #require(action.accessibilityActivate())
        }
        let previousAlertView = try #require(presenter.presentedViewController?.viewIfLoaded)
        try await answer("Cancel")
        // Alert labels can leave the AX tree before dismissal ends. Calling
        // accessibilityActivate directly bypasses the modal's hit testing.
        var observedTextRemoval = false
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            guard !isAsking() else { return false }
            if !observedTextRemoval {
                observedTextRemoval = true
                print("CINEMA_RESTORE_CANCEL presented=\(presenter.presentedViewController != nil) "
                    + "transition=\(presenter.transitionCoordinator != nil) "
                    + "attached=\(previousAlertView.window != nil) enabled=\(restoreButton() != nil)")
            }
            return previousAlertView.window == nil && readyToPresent()
        })
        #expect(settings.seatingGeometry == changed && settings.dimAmount < 1 && !settings.movieReflections)

        let second = try #require(restoreButton())
        try #require(second.accessibilityActivate())
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4), isAsking))
        try await answer("Restore Defaults")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            settings.activeSeatingPreset == .default
        })
        #expect(settings.dimAmount == 1 && settings.movieReflections)
    }
}
