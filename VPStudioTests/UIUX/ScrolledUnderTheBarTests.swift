#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U77 (frame l-totp-on-wrong-code.png): on a scrolled page at the largest text, Back stood on the heading and on the QR code.
/// The dark edge began below the bar and drew a streak across the code instead.
@MainActor
@Suite("What scrolls under the bar", .serialized, .timeLimit(.minutes(1)))
struct ScrolledUnderTheBarTests {
    @Observable final class Page { var path = ["page"]; var reveal: VPPageReveal? }

    private struct Stack: View {
        @Bindable var page: Page
        var body: some View {
            NavigationStack(path: $page.path) {
                Color.clear.navigationDestination(for: String.self) { _ in
                    VPPageShell(title: "", reveal: page.reveal) {
                        Color.white.frame(height: 900)
                        Color.white.frame(height: 900).id("middle")
                        Color.white.frame(height: 900)
                    }
                    .navigationTitle("")
                }
            }
        }
    }

    private func scrollView(_ view: UIView) -> UIScrollView? {
        (view as? UIScrollView) ?? view.subviews.lazy.compactMap { scrollView($0) }.first
    }

    @Test func isDimmedThere() async throws {
        let page = Page()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Stack(page: page), width: 900, height: 700)
        defer { host.close() }
        func scroll() -> UIScrollView? { scrollView(host.rootView) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { scroll().map { $0.contentSize.height > 2_000 } == true })
        let bar = try #require(scroll()).adjustedContentInset.top
        try #require(bar >= 40, "the page has no bar to scroll under: \(bar)")
        page.reveal = VPPageReveal(id: "middle")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { (scroll()?.contentOffset.y ?? 0) > 500 }, "the page did not scroll")
        try await Task.sleep(for: .milliseconds(500))

        let picture = try #require(WindowPicture(host.rootView))
        func light(_ y: CGFloat) -> CGFloat { picture.brightness(at: CGPoint(x: 600, y: y)) ?? -1 }
        print("U77 bar=\(bar) under=\(light(bar / 2)) edge=\(light(bar - 4)) page=\(light(bar + 200))")
        try #require(light(bar + 200) > 0.9, "the white page is not in the picture")
        #expect(light(bar / 2) < 0.3, "the page shows through behind Back")
        #expect(light(bar - 4) < 0.3)
    }
}
#endif
