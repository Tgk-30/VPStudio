import Foundation
import Observation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@Suite("Appearance preferences and native layout")
struct VPAppearanceTests {
    private final class ChangeFlag: @unchecked Sendable {
        private let lock = NSLock()
        private var value = false
        func mark() { lock.withLock { value = true } }
        var isSet: Bool { lock.withLock { value } }
    }
    private func withStore(_ action: (VPAppearanceStore, UserDefaults) throws -> Void) rethrows {
        let name = "VPAppearanceTests.\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: name)!
        defer { defaults.removePersistentDomain(forName: name) }
        try action(VPAppearanceStore(defaults: defaults), defaults)
    }

    @Test func existingInstallDefaultsDoNotWriteOrMigrateOtherPreferences() {
        withStore { store, defaults in
            defaults.set("sidebar", forKey: "navigation.layout")
            #expect(store.preferences == VPAppearancePreferences())
            #expect(store.canSave)
            #expect(defaults.object(forKey: VPAppearanceStore.storageKey) == nil)
            #expect(defaults.string(forKey: "navigation.layout") == "sidebar")
        }
    }

    @Test(arguments: VPInterfacePreset.allCases)
    func presetsRoundTrip(preset: VPInterfacePreset) throws {
        try withStore { store, defaults in
            #expect(store.update { $0 = preset.preferences })
            let second = VPAppearanceStore(defaults: defaults)
            #expect(second.preferences == preset.preferences)
            #expect(second.canSave)
            let data = try JSONEncoder().encode(preset.preferences)
            #expect(try JSONDecoder().decode(VPAppearancePreferences.self, from: data) == preset.preferences)
        }
    }

    @Test func selectingDaybreakAloneKeepsGlassLayoutAndMotionChoices() {
        withStore { store, defaults in
            store.update {
                $0.theme = .warm
                $0.glass = .solid
                $0.posterSize = .compact
                $0.motion = .reduced
                $0.accent = .amber
            }
            var expected = store.preferences
            expected.theme = .daybreak
            #expect(store.update { $0.theme = .daybreak })
            #expect(VPAppearanceStore(defaults: defaults).preferences == expected)
            #expect(expected.theme.browserColorScheme == .light)
            #expect(VPInterfacePreset.daylight.preferences.theme == .daybreak)
            #expect(VPInterfacePreset.daylight.preferences.textSize == .large)
            for theme in VPInterfaceTheme.allCases where theme != .daybreak {
                #expect(theme.browserColorScheme == nil)
            }
        }
    }

    @Test func independentChangesKeepAllPreviouslySavedChoices() {
        withStore { store, defaults in
            store.update { $0.accent = .amber }
            store.update { $0.posterSize = .large }
            store.update { $0.motion = .reduced }
            let restored = VPAppearanceStore(defaults: defaults).preferences
            #expect(restored.accent == .amber)
            #expect(restored.posterSize == .large)
            #expect(restored.motion == .reduced)
            #expect(restored.theme == .studio)
        }
    }

    @Test func auroraSurvivesAColdReopenWithoutReplacingFineTuning() {
        withStore { store, defaults in
            store.update {
                $0.accent = .amber
                $0.posterSize = .large
                $0.glass = .solid
                $0.motion = .reduced
                $0.corners = .round
            }
            defaults.set("keep-navigation", forKey: "unrelated")
            var expected = store.preferences
            expected.theme = .aurora
            #expect(store.update { $0.theme = .aurora })
            let reopened = VPAppearanceStore(defaults: defaults)
            #expect(reopened.preferences == expected)
            #expect(reopened.preferences.version == 1)
            #expect(reopened.preferences.theme.browserColorScheme == nil)
            #expect(defaults.string(forKey: "unrelated") == "keep-navigation")
            expected.accent = .theme
            #expect(reopened.update { $0.accent = .theme })
            #expect(VPAppearanceStore(defaults: defaults).preferences == expected)
        }
    }

    #if canImport(UIKit)
    @Test @MainActor func auroraUsesADistinctLivePaletteWithReadableNominalContrast() throws {
        var preferences = VPAppearancePreferences()
        let studio = VPColor.appearanceSample(for: preferences)
        preferences.theme = .aurora
        let sample = VPColor.appearanceSample(for: preferences)

        func rgb(_ color: Color) throws -> [Double] {
            var red: CGFloat = 0, green: CGFloat = 0, blue: CGFloat = 0
            try #require(UIColor(color).getRed(&red, green: &green, blue: &blue, alpha: nil))
            return [Double(red), Double(green), Double(blue)]
        }
        func luma(_ rgb: [Double]) -> Double {
            zip(rgb, [0.2126, 0.7152, 0.0722]).reduce(0) { current, pair in
                let (value, weight) = pair
                let linear = value <= 0.04045 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
                return current + weight * linear
            }
        }

        let panel = try rgb(sample.panel)
        #expect(try rgb(sample.canvas) != rgb(studio.canvas))
        #expect(try rgb(sample.accent) != rgb(studio.accent))
        for (actual, channel) in zip(panel, [23.0, 23.0, 41.0]) {
            #expect(abs(actual - channel / 255) < 0.005)
        }
        let simulatedInk = panel.map { 0.85 + $0 * 0.15 }
        #expect((luma(simulatedInk) + 0.05) / (luma(panel) + 0.05) >= 4.5)
        #expect((try luma(rgb(sample.accent)) + 0.05) / (luma(panel) + 0.05) >= 3)

        preferences.accent = .amber
        let overridden = VPColor.appearanceSample(for: preferences)
        #expect(try rgb(overridden.panel) == panel)
        #expect(try rgb(overridden.accent) != rgb(sample.accent))
    }

    @Test @MainActor func paletteChooserRendersRealSwatchesAtStandardAndLargestText() throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_PALETTE_OUTPUT"] else { return }
        try withStore { store, _ in
            store.update { $0.theme = .aurora }
            for (name, size) in [("large", DynamicTypeSize.large), ("ax5", .accessibility5)] {
                let renderer = ImageRenderer(content: VPCard { AppearancePaletteControls(store: store) }
                    .padding(20)
                    .frame(width: 560)
                    .background(VPColor.appearanceSample(for: store.preferences).canvas)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, size))
                let png = try #require(renderer.uiImage?.pngData())
                try png.write(to: URL(fileURLWithPath: path).appending(path: "palette-\(name).png"))
            }
        }
    }
    #endif

    @Test func unknownFieldsFallBackIndividuallyWithoutRewritingRawData() throws {
        try withStore { store, defaults in
            let raw = Data(#"{"version":1,"accent":"cyan","posterSize":"giant","motion":"reduced","textSize":17}"#.utf8)
            defaults.set(raw, forKey: VPAppearanceStore.storageKey)
            store.reload()
            #expect(store.canSave)
            #expect(store.preferences.accent == .cyan)
            #expect(store.preferences.posterSize == .standard)
            #expect(store.preferences.motion == .reduced)
            #expect(store.preferences.textSize == .system)
            #expect(defaults.data(forKey: VPAppearanceStore.storageKey) == raw)
            #expect(store.update { $0.density = .compact })
            let saved = try #require(defaults.data(forKey: VPAppearanceStore.storageKey))
            #expect(try JSONDecoder().decode(VPAppearancePreferences.self, from: saved).accent == .cyan)
        }
    }

    @Test(arguments: [#"{"version":99,"accent":"amber"}"#, #"{"version":-1}"#, "not json", "[]", #"{"version":"one"}"#])
    func unreadableOrFutureDataIsProtected(raw: String) {
        withStore { store, defaults in
            let data = Data(raw.utf8)
            defaults.set(data, forKey: VPAppearanceStore.storageKey)
            store.reload()
            #expect(!store.canSave)
            #expect(store.preferences == VPAppearancePreferences())
            #expect(!store.update { $0.accent = .green })
            #expect(defaults.data(forKey: VPAppearanceStore.storageKey) == data)
            store.restoreDefaults()
            #expect(store.canSave)
            #expect(defaults.object(forKey: VPAppearanceStore.storageKey) == nil)
        }
    }

    @Test func externalRemovalAndAppearanceRestoreKeepUnrelatedData() {
        withStore { store, defaults in
            defaults.set("preserve-history", forKey: "unrelated")
            store.update { $0 = VPInterfacePreset.warm.preferences }
            defaults.removeObject(forKey: VPAppearanceStore.storageKey)
            store.reload()
            #expect(store.preferences == VPAppearancePreferences())
            store.update { $0 = VPInterfacePreset.compact.preferences }
            store.restoreDefaults()
            #expect(store.preferences == VPAppearancePreferences())
            #expect(defaults.string(forKey: "unrelated") == "preserve-history")
        }
    }

    @Test func applyingAndUndoingPresetRestoresTheWholeCustomLookAndKeepsOtherSettings() throws {
        try withStore { store, defaults in
            defaults.set("keep-navigation", forKey: "unrelated")
            store.update {
                $0.accent = .amber
                $0.posterSize = .compact
                $0.motion = .reduced
            }
            let original = store.preferences
            let change = try #require(store.applyPreset(.daylight))
            #expect(change.previous == original && store.preferences == VPInterfacePreset.daylight.preferences)
            #expect(store.applyPreset(.daylight) == nil)
            #expect(VPAppearanceStore(defaults: defaults).preferences == change.applied)
            #expect(store.undoPreset(change))
            #expect(!store.undoPreset(change))
            #expect(VPAppearanceStore(defaults: defaults).preferences == original)
            #expect(defaults.string(forKey: "unrelated") == "keep-navigation")
        }
    }

    @Test func undoDoesNotClobberAnEditInAnotherStoreOrFutureSettings() throws {
        try withStore { store, defaults in
            let change = try #require(store.applyPreset(.daylight))
            let other = VPAppearanceStore(defaults: defaults)
            #expect(other.update { $0.glass = .solid })
            #expect(!store.undoPreset(change))
            #expect(store.preferences == other.preferences)
            let future = Data(#"{"version":2,"theme":"daybreak"}"#.utf8)
            defaults.set(future, forKey: VPAppearanceStore.storageKey)
            #expect(!store.undoPreset(change))
            #expect(store.applyPreset(.studio) == nil)
            #expect(defaults.data(forKey: VPAppearanceStore.storageKey) == future)
        }
    }

    @Test func computedSnapshotParticipatesInObservation() {
        withStore { store, _ in
            let changed = ChangeFlag()
            withObservationTracking { _ = store.preferences.accent } onChange: { changed.mark() }
            store.update { $0.accent = .cyan }
            #expect(changed.isSet)
        }
    }

    @Test(arguments: VPInterfaceTextSize.allCases, [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5])
    func appTextSizeNeverShrinksAccessibility(size: VPInterfaceTextSize, system: DynamicTypeSize) {
        #expect(size.resolved(system: system) == system)
    }

    @Test(arguments: VPInterfaceMotion.allCases)
    func motionNeverOverridesSystemAccessibility(choice: VPInterfaceMotion) {
        #expect(choice.reducesMotion(system: true))
        #expect(choice.reducesMotion(system: false) == (choice == .reduced))
    }

    @Test(arguments: VPInterfacePosterSize.allCases)
    func artworkSizeAndHitTargetFloors(choice: VPInterfacePosterSize) {
        #expect(choice.width(accessibilitySize: true) >= 240)
        #expect(choice.width(accessibilitySize: false) >= 140)
        #expect(VPSpace.minTapTarget >= 60)
    }

    @Test(arguments: VPInterfaceCorners.allCases)
    func cornerChoicesKeepOrderedRadii(choice: VPInterfaceCorners) {
        let values = ([12, 16, 22, 28, 34] as [CGFloat]).map { choice.radius($0) }
        #expect(values == values.sorted())
        #expect(Set(values).count == 5)
    }

    @Test(arguments: VPInterfaceHeroSize.allCases)
    func heroDoesNotClipAccessibility(choice: VPInterfaceHeroSize) {
        #expect(choice.height(504, accessibilitySize: true) >= 504)
        #expect(choice.height(320, accessibilitySize: false) >= 280)
    }

    @Test func appearanceIsARealReleaseDestination() {
        #expect(SettingsNavigationCatalog.destination(from: "appearance", includingDebugOnly: false) == .appearance)
        #expect(SettingsNavigationCatalog.groups(matching: "poster").flatMap(\.destinations).contains(.appearance))
        #expect(!SettingsDestination.appearance.isEssential)
    }

    @Test func pinnedAppearanceDoesNotDuplicateContinueShortcut() {
        #expect(!SettingsAppearancePolicy.showsRecentDestinationShortcut(.appearance, query: "", pinsAppearance: true))
        #expect(SettingsAppearancePolicy.showsRecentDestinationShortcut(.appearance, query: "theme", pinsAppearance: false))
        #expect(SettingsAppearancePolicy.showsRecentDestinationShortcut(.player, query: "playback", pinsAppearance: true))
        #expect(!SettingsAppearancePolicy.showsRecentDestinationShortcut(.player, query: "theme", pinsAppearance: true))
    }

    @Test(arguments: VPInterfacePosterSize.allCases, [false, true])
    func libraryCellRemainsWiderThanItsActualPoster(size: VPInterfacePosterSize, accessibility: Bool) {
        #expect(LibraryGridPolicy.cardMinWidth(posterSize: size, accessibilitySize: accessibility) == size.width(accessibilitySize: accessibility) + 10)
        #expect(LibraryGridPolicy.cardMinWidth(posterSize: .standard, accessibilitySize: false) == LibraryGridPolicy.cardMinWidth)
    }

    @Test(arguments: VPInterfaceDensity.allCases)
    func libraryUsesSelectedDensity(density: VPInterfaceDensity) {
        #expect(LibraryGridPolicy.gridSpacing(density: density) == density.spacing)
        #expect(LibraryGridPolicy.gridSpacing(density: .comfortable) == LibraryGridPolicy.gridSpacing)
    }
}
