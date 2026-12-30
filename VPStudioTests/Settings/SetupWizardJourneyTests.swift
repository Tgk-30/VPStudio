import SwiftUI
import Testing
import UIKit
@testable import VPStudio

#if os(visionOS)
/// The lead's first-launch journey on candidate 62 (review/journey/FINDINGS.md):
/// J8 the welcome cards were cut off with Get Started against them; J9 the
/// wizard's main buttons were coral while the app's are white; J10 steps taller
/// than the sheet gave no sign that they scroll and "Get TMDB API Key" was a
/// 14 pt target; J11 Continue with no key changed nothing on screen and the
/// metadata step had no Skip. Mounted at the sheet's 640 × 640.
@MainActor
@Suite("Setup wizard journey", .serialized)
struct SetupWizardJourneyTests {
    @MainActor private struct Mounted {
        let host: SwiftUIViewDiagnosticHost.LiveHost
        let state: AppState
        var root: UIView { host.rootView }

        func frames() -> [(label: String, frame: CGRect)] {
            let origin = root.accessibilityFrame.origin
            return SwiftUIViewDiagnosticHost.elements(root).map {
                ($0.accessibilityLabel ?? "", $0.accessibilityFrame.offsetBy(dx: -origin.x, dy: -origin.y))
            }
        }

        func frame(_ label: String) -> CGRect? { frames().first { $0.label == label }?.frame }

        /// The step's scroll area in the same coordinates, with the fade rule applied to its real geometry.
        func stepScroll() -> (frame: CGRect, fades: Bool)? {
            func all(_ view: UIView) -> [UIScrollView] {
                ((view as? UIScrollView).map { [$0] } ?? []) + view.subviews.flatMap(all)
            }
            guard let scroll = all(root).filter({ $0.bounds.height > 150 }).max(by: { $0.bounds.height < $1.bounds.height })
            else { return nil }
            let fades = SetupWizardScrollFadePolicy.showsLowerFade(contentHeight: scroll.contentSize.height,
                visibleHeight: scroll.bounds.height, offset: scroll.contentOffset.y + scroll.adjustedContentInset.top)
            return (scroll.convert(scroll.bounds, to: root), fades)
        }
    }

    private func mount(step: Int, size: DynamicTypeSize = .large, debridKey: String = "", tmdbKey: String = "") async -> Mounted {
        let state = IsolatedAppState.make()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            SetupWizardView(initialStep: step, initialDebridApiKey: debridKey, initialTMDbApiKey: tmdbKey)
                .environment(state).environment(\.dynamicTypeSize, size),
            width: 640, height: 640)
        try? await Task.sleep(for: .milliseconds(1_200))
        return Mounted(host: host, state: state)
    }

    private let cardText = ["Stream Anywhere", "Immersive Cinema", "Smart Discovery", "Track Progress"]

    /// J8: at the standard size the four cards fit above Get Started, clear of it.
    @Test func theWelcomeCardsFitAboveGetStartedAtTheStandardSize() async throws {
        let mounted = await mount(step: 0)
        defer { mounted.host.close() }
        let button = try #require(mounted.frame("Get Started"), "\(mounted.frames().map(\.label))")
        let scroll = try #require(mounted.stepScroll())
        print("QA_SETUP_WELCOME standard button=\(button) scroll=\(scroll.frame) fades=\(scroll.fades)")
        #expect(!scroll.fades, "the welcome step scrolls at the standard size")
        #expect(button.minY >= scroll.frame.maxY + 8, "Get Started touches the cards: \(button) vs \(scroll.frame)")
        for title in cardText {
            let card = try #require(mounted.frame(title), "\(title) missing")
            #expect(card.maxY <= scroll.frame.maxY && card.minY >= scroll.frame.minY, "\(title) clipped: \(card) in \(scroll.frame)")
        }
        let descriptions = mounted.frames().filter { $0.label.hasPrefix("Automatically save") || $0.label.hasPrefix("Find new content") }
        #expect(descriptions.count == 2)
        for text in descriptions {
            #expect(text.frame.maxY <= scroll.frame.maxY, "\(text.label) clipped: \(text.frame) in \(scroll.frame)")
        }
    }

    /// J8 and J10: at the largest size the cards scroll in one column, the fade
    /// shows while more is below, and Get Started stays fixed and clear.
    @Test func theWelcomeScrollsWithAFadeAtTheLargestSize() async throws {
        let mounted = await mount(step: 0, size: .accessibility5)
        defer { mounted.host.close() }
        let button = try #require(mounted.frame("Get Started"), "\(mounted.frames().map(\.label))")
        let scroll = try #require(mounted.stepScroll())
        print("QA_SETUP_WELCOME ax5 button=\(button) scroll=\(scroll.frame) fades=\(scroll.fades)")
        #expect(scroll.fades, "the cards are taller than the sheet but show no fade")
        #expect(button.minY >= scroll.frame.maxY + 8, "Get Started touches the scrolling cards")
        let first = try #require(mounted.frame("Stream Anywhere")), second = try #require(mounted.frame("Immersive Cinema"))
        #expect(second.minY > first.maxY, "two columns at the largest size: \(first) \(second)")
    }

    /// J10, J56: the catalogue step's key link is a full target, and what a new user can leave
    /// for later sits behind one "More options" row (the sign that the step continues).
    @Test func theCatalogStepLeadsWithTheKeyAndKeepsOptionsBehindOneRow() async throws {
        let mounted = await mount(step: SetupWizardStepIndex.catalog)
        defer { mounted.host.close() }
        let link = try #require(mounted.frame("Get TMDB API Key"), "\(mounted.frames().map(\.label))")
        #expect(link.height >= 44, "Get TMDB API Key is \(link.height) pt high")
        #expect(mounted.frame("More options") != nil, "no More options row: \(mounted.frames().map(\.label))")
        #expect(mounted.frame("TMDB images") == nil, "TMDB images is out before More options is opened")
    }

    /// J11: no key typed, the step says Skip for Now with the reason under the
    /// fields, and skipping advances without saving a catalogue key.
    @Test func theMetadataStepSkipsWithoutAKey() async throws {
        let mounted = await mount(step: SetupWizardStepIndex.catalog)
        defer { mounted.host.close() }
        let text = mounted.host.accessibleText()
        #expect(text.contains(SetupWizardValidationPolicy.metadataSkipNote), "\(text)")
        #expect(mounted.frame("Continue") == nil, "Continue with no key: \(text)")
        try #require(mounted.host.activate("Skip for Now"), "no Skip for Now: \(text)")
        let advanced = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) {
            mounted.host.accessibleText().contains("Setup progress: Step 3 of 5")
        }
        #expect(advanced, "Skip did not advance: \(mounted.host.accessibleText())")
        #expect(try await mounted.state.settingsManager.getValue(forKey: SettingsKeys.tmdbApiKey) == nil)

        let keyed = await mount(step: SetupWizardStepIndex.catalog, tmdbKey: "fixture-not-a-key")
        defer { keyed.host.close() }
        #expect(keyed.frame("Continue") != nil && keyed.frame("Skip for Now") == nil, "\(keyed.host.accessibleText())")
        #expect(!keyed.host.accessibleText().contains(SetupWizardValidationPolicy.metadataSkipNote))
    }

    /// J11: a reason for not continuing is drawn directly above the Back/Continue row, in view.
    @Test func theReasonForNotContinuingSitsAboveTheButtons() async throws {
        let mounted = await mount(step: SetupWizardStepIndex.debrid, debridKey: "abc")
        defer { mounted.host.close() }
        try #require(mounted.host.activate("Continue"), "\(mounted.host.accessibleText())")
        let message = "This key looks too short. Double-check that you pasted the full key."
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { mounted.frame(message) != nil }
        try #require(shown, "\(mounted.host.accessibleText())")
        let reason = try #require(mounted.frame(message)), button = try #require(mounted.frame("Continue"))
        // The step gives up its room one layout pass after the reason is placed: run 91 read
        // the reason in its place and the step still at its height without one.
        _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2)) { (mounted.stepScroll()?.frame.maxY ?? .infinity) <= reason.minY }
        let scroll = try #require(mounted.stepScroll())
        print("QA_SETUP_REASON reason=\(reason) continue=\(button) scroll=\(scroll.frame)")
        #expect(reason.maxY <= button.minY && button.minY - reason.maxY <= 40, "reason \(reason) is not just above \(button)")
        #expect(reason.minY >= scroll.frame.maxY, "reason inside the scrolling content: \(reason) vs \(scroll.frame)")
        #expect(mounted.root.bounds.contains(reason))
    }

    /// J9: the wizard's main button draws the app's primary fill, not the accent gradient.
    @Test func theWizardsMainButtonIsTheAppsPrimaryButton() throws {
        func pixel(_ view: some View) throws -> (r: Int, g: Int, b: Int) {
            let renderer = ImageRenderer(content: view.environment(\.colorScheme, .dark).padding(4))
            renderer.scale = 1
            let image = try #require(renderer.cgImage)
            var data = [UInt8](repeating: 0, count: image.width * image.height * 4)
            let context = try #require(CGContext(data: &data, width: image.width, height: image.height, bitsPerComponent: 8,
                bytesPerRow: image.width * 4, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.draw(image, in: CGRect(x: 0, y: 0, width: image.width, height: image.height))
            let i = ((image.height / 2) * image.width + 12) * 4
            return (Int(data[i]), Int(data[i + 1]), Int(data[i + 2]))
        }
        let wizard = try pixel(WizardAccentButton(title: "Continue", icon: "arrow.right") {})
        let app = try pixel(Button("Continue", systemImage: "arrow.right") {}.buttonStyle(VPButtonStyle(kind: .primary)))
        print("QA_SETUP_PRIMARY wizard=\(wizard) app=\(app)")
        #expect(abs(wizard.r - app.r) <= 6 && abs(wizard.g - app.g) <= 6 && abs(wizard.b - app.b) <= 6, "\(wizard) vs \(app)")
        #expect(!(wizard.r > wizard.g + 60), "still the coral accent: \(wizard)")
    }
}
#endif
