#if os(visionOS)
import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Appearance window identity", .serialized)
@MainActor
struct AppearanceWindowIdentityTests {
    @Observable
    final class ProbeState {
        var glass: VPInterfaceGlass = .balanced
        var reduceTransparency = false
        var appearedIdentities: [UUID] = []
    }

    private struct StatefulContent: View {
        let state: ProbeState
        @State private var identity = UUID()
        var body: some View {
            Text("Retained navigation workspace")
                .onAppear { state.appearedIdentities.append(identity) }
        }
    }

    private struct Surface: View {
        let state: ProbeState
        let legacyControl: Bool
        var body: some View {
            if legacyControl {
                // Counterexample: the old app-owned conditional replaces the content graph.
                if state.reduceTransparency || state.glass == .solid {
                    StatefulContent(state: state)
                } else {
                    StatefulContent(state: state).glassBackgroundEffect()
                }
            } else {
                StatefulContent(state: state)
                    .modifier(MainWindowSurfaceTint(reduceTransparency: state.reduceTransparency, glass: state.glass))
                    .modifier(MainWindowGlassSurface(reduceTransparency: state.reduceTransparency, glass: state.glass))
            }
        }
    }

    @Test(arguments: [false, true])
    func translucencyKeepsProductionContentIdentity(legacyControl: Bool) throws {
        let scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first)
        let state = ProbeState()
        let host = UIHostingController(rootView: Surface(state: state, legacyControl: legacyControl))
        let window = UIWindow(windowScene: scene)
        window.rootViewController = host
        window.frame = CGRect(x: 0, y: 0, width: 980, height: 600)
        window.makeKeyAndVisible()
        defer {
            window.isHidden = true
            window.rootViewController = nil
        }
        func settle() {
            host.view.setNeedsLayout()
            host.view.layoutIfNeeded()
            RunLoop.main.run(until: Date().addingTimeInterval(0.16))
        }
        settle()
        let original = try #require(state.appearedIdentities.first)
        state.glass = .solid
        settle()
        if legacyControl {
            #expect(state.appearedIdentities.last != original)
        } else {
            #expect(state.appearedIdentities.last == original)
        }
        state.glass = .light
        settle()
        state.reduceTransparency = true
        settle()
        state.reduceTransparency = false
        state.glass = .balanced
        settle()
        #expect(legacyControl ? Set(state.appearedIdentities).count > 1 : Set(state.appearedIdentities) == Set([original]))
    }
}
#endif
