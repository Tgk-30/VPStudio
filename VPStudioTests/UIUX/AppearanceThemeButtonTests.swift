import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Acceptance, candidate 48: in Settings → Appearance the theme buttons were
/// not exposed to accessibility, so neither the press driver nor a VoiceOver
/// user could choose Daybreak. Mounted on a store with its own defaults.
@MainActor
@Suite("Appearance theme buttons", .serialized)
struct AppearanceThemeButtonTests {
    @Test func eachThemeIsANamedButtonThatSelectsIt() async throws {
        let suite = "appearance-theme-buttons-\(UUID().uuidString)"
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let store = VPAppearanceStore(defaults: defaults)
        try #require(store.canSave)
        let host = SwiftUIViewDiagnosticHost.LiveHost(AppearancePaletteControls(store: store).padding(),
                                                      width: 1_100, height: 900)
        defer { host.close() }

        func button(_ title: String) -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityTraits.contains(.button) && $0.accessibilityLabel == title
            }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            VPInterfaceTheme.allCases.allSatisfy { button($0.title) != nil }
        }, "\(SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel))")

        let current = store.preferences.theme
        let currentButton = try #require(button(current.title))
        #expect(currentButton.accessibilityTraits.contains(.selected), "\(current.title) reads as selected")
        #expect(currentButton.accessibilityValue == "Selected")

        let target = try #require(VPInterfaceTheme.allCases.first { $0 != current })
        let targetButton = try #require(button(target.title))
        #expect(!targetButton.accessibilityTraits.contains(.selected))
        #expect(targetButton.accessibilityActivate(), "\(target.title) can be chosen")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { store.preferences.theme == target })
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            button(target.title)?.accessibilityTraits.contains(.selected) == true
        }, "the chosen theme reads as selected")
        #expect(VPInterfaceTheme.allCases.contains(.daybreak) && button(VPInterfaceTheme.daybreak.title) != nil)
    }
}
