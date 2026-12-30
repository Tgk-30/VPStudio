import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Personal appearance looks")
struct AppearanceSavedLooksTests {
    @Test func namedLookRestoresExactChoicesAcrossStoresAndSupportsGuardedUndo() throws {
        try withDefaults { defaults in
            defaults.set("explore", forKey: "test.navigation")
            let store = VPAppearanceStore(defaults: defaults)
            var custom = VPInterfacePreset.warm.preferences
            custom.accent = .amber
            custom.posterSize = .compact
            custom.motion = .reduced
            let applied = store.update { $0 = custom }
            #expect(applied)
            let saved = try store.saveCurrentLook(named: "  Evening Studio  ", expected: custom)
            #expect(saved.name == "Evening Studio")
            #expect(saved.preferences == custom)
            #expect(store.applyPreset(.daylight) != nil)
            let cold = VPAppearanceStore(defaults: defaults)
            #expect(cold.savedLooks == [saved])
            #expect(cold.preferences == VPInterfacePreset.daylight.preferences)
            let change = try #require(try cold.applySavedLook(saved))
            #expect(cold.preferences == custom)
            #expect(VPAppearanceStore(defaults: defaults).preferences == custom)
            #expect(cold.undoPreset(change))
            #expect(cold.preferences == VPInterfacePreset.daylight.preferences)
            #expect(!cold.undoPreset(change))
            let second = try #require(try cold.applySavedLook(saved))
            cold.update { $0.contrast = .high }
            #expect(!cold.undoPreset(second))
            #expect(defaults.string(forKey: "test.navigation") == "explore")
        }
    }

    @Test func restoreAndDeletingTheActiveSnapshotNeverResetUnrelatedPreferences() throws {
        try withDefaults { defaults in
            let store = VPAppearanceStore(defaults: defaults)
            let other = VPAppearanceStore(defaults: defaults)
            store.update { $0 = VPInterfacePreset.quiet.preferences }
            let saved = try store.saveCurrentLook(named: "Late Night", expected: store.preferences)
            store.restoreDefaults()
            #expect(store.preferences == .init() && store.savedLooks == [saved])
            let change = try #require(try store.applySavedLook(saved))
            #expect(change.applied == VPInterfacePreset.quiet.preferences)
            try other.removeSavedLook(saved)
            #expect(other.preferences == change.applied)
            #expect(throws: VPSavedAppearanceLookError.changed) { try store.applySavedLook(saved) }
            #expect(throws: VPSavedAppearanceLookError.changed) { try store.removeSavedLook(saved) }
            #expect(VPAppearanceStore(defaults: defaults).savedLooks.isEmpty)
            #expect(VPAppearanceStore(defaults: defaults).preferences == change.applied)
        }
    }

    @Test func duplicateInvalidOverLimitAndStaleSavesDontChangeStorage() throws {
        try withDefaults { defaults in
            let store = VPAppearanceStore(defaults: defaults)
            let initial = store.preferences
            _ = try store.saveCurrentLook(named: "Café", expected: initial)
            let stored = defaults.data(forKey: VPAppearanceStore.savedLooksKey)
            #expect(throws: VPSavedAppearanceLookError.alreadySaved) {
                try store.saveCurrentLook(named: "Duplicate combination", expected: initial)
            }
            store.update { $0.density = .compact }
            #expect(throws: VPSavedAppearanceLookError.duplicateName) {
                try store.saveCurrentLook(named: " CAFE ", expected: store.preferences)
            }
            for name in [" ", "Line\nBreak", String(repeating: "a", count: 41)] {
                #expect(throws: VPSavedAppearanceLookError.invalidName) {
                    try store.saveCurrentLook(named: name, expected: store.preferences)
                }
            }
            #expect(throws: VPSavedAppearanceLookError.appearanceChanged) {
                try store.saveCurrentLook(named: "Retired editor", expected: initial)
            }
            #expect(defaults.data(forKey: VPAppearanceStore.savedLooksKey) == stored)
            let additional: [(VPInterfaceTheme, VPInterfaceAccent)] = [
                (.studio, .amber), (.studio, .rose), (.aurora, .theme), (.warm, .theme),
                (.daybreak, .theme), (.midnight, .cyan), (.midnight, .green),
            ]
            for (index, pair) in additional.enumerated() {
                store.update { $0.theme = pair.0; $0.accent = pair.1 }
                _ = try store.saveCurrentLook(named: "Look \(index)", expected: store.preferences)
            }
            #expect(store.savedLooks.count == VPSavedAppearanceLook.maximumCount)
            #expect(throws: VPSavedAppearanceLookError.limitReached) {
                try store.saveCurrentLook(named: "Extra", expected: store.preferences)
            }
        }
    }

    @Test func futureOrUnreadableLooksSurviveAnActiveAppearanceReset() throws {
        try withDefaults { defaults in
            for contents in ["broken", #"{"version":27,"looks":[]}"#] {
                let raw = Data(contents.utf8)
                defaults.set(raw, forKey: VPAppearanceStore.savedLooksKey)
                let store = VPAppearanceStore(defaults: defaults)
                #expect(!store.canEditSavedLooks)
                #expect(store.savedLooks.isEmpty)
                #expect(throws: VPSavedAppearanceLookError.unavailable) {
                    try store.saveCurrentLook(named: "Don't replace", expected: store.preferences)
                }
                store.restoreDefaults()
                #expect(defaults.data(forKey: VPAppearanceStore.savedLooksKey) == raw)
                #expect(store.canSave && !store.canEditSavedLooks)
            }
        }
    }

    @Test func rendersSavedLooksAndTheNameEditorAtStandardAndLargestText() throws {
        var first = VPInterfacePreset.quiet.preferences
        first.accent = .amber
        let look = VPSavedAppearanceLook(id: UUID(), name: "Quiet Amber Studio", preferences: first)
        let other = VPSavedAppearanceLook(id: UUID(), name: "Daylight Reading", preferences: VPInterfacePreset.daylight.preferences)
        var actions = 0
        let layouts: [(String, CGFloat, DynamicTypeSize)] = [
            ("standard", 710, .large), ("largest", 380, .accessibility5),
        ]
        for (name, width, size) in layouts {
            let panel = AppearanceSavedLooksPanel(looks: [look, other], current: first,
                canEdit: true, canApply: true, message: nil,
                onSave: { actions += 1 }, onApply: { _ in actions += 1 }, onDelete: { _ in actions += 1 })
            let dimensions = try capture(panel, width: width, text: size, name: "looks-\(name)")
            #expect(dimensions.width == width && dimensions.height > 240)
            let editor = AppearanceSaveLookSheet(preferences: first, onSave: { _ in actions += 1 }, onCancel: { actions += 1 })
                .frame(height: name == "largest" ? 510 : 360)
            let editSize = try capture(editor, width: width, text: size, name: "name-\(name)")
            #expect(editSize.width == width && editSize.height > 300)
        }
        #expect(actions == 0)
    }

    @Test func activeLookAndSectionShortcutsRenderWithoutChangingPreferences() throws {
        #expect(AppearanceSettingsSection.allCases == [.yourLooks, .presets, .style, .layout, .library])
        try withDefaults { defaults in
            let store = VPAppearanceStore(defaults: defaults)
            var look = VPInterfacePreset.quiet.preferences
            look.theme = .midnight
            look.density = .compact
            store.update { $0 = look }
            let saved = try store.saveCurrentLook(named: "Evening Cinema and Quiet Reading", expected: look)
            var undoAttempts = 0
            var destinations: [AppearanceSettingsSection] = []
            let layouts: [(String, CGFloat, DynamicTypeSize)] = [
                ("standard", 780, .large), ("largest", 390, .accessibility5),
            ]
            for (name, width, size) in layouts {
                let overview = AppearanceLookOverview(name: saved.name, preferences: store.preferences,
                    onUndo: { undoAttempts += 1 }, onJump: { destinations.append($0) })
                let dimensions = try capture(overview, width: width, text: size, name: "overview-\(name)")
                #expect(dimensions.width == width && dimensions.height > 140)
            }
            #expect(undoAttempts == 0 && destinations.isEmpty)
            #expect(VPAppearanceStore(defaults: defaults).savedLooks == [saved] && store.preferences == look)
        }
    }

    private func withDefaults(_ body: (UserDefaults) throws -> Void) throws {
        let name = "VPStudio.SavedLooks.\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try body(defaults)
    }

    private func capture(_ content: some View, width: CGFloat, text: DynamicTypeSize, name: String) throws -> CGSize {
        let renderer = ImageRenderer(content: content.padding(12).frame(width: width)
            .background(Color(red: 0.10, green: 0.13, blue: 0.18))
            .environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, text))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #if canImport(UIKit)
        if let root = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SAVED_LOOKS_OUTPUT"] {
            let folder = URL(fileURLWithPath: root, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            let png = try #require(UIImage(cgImage: image).pngData())
            try png.write(to: folder.appending(path: name + ".png"))
        }
        #endif
        return CGSize(width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
    }
}
