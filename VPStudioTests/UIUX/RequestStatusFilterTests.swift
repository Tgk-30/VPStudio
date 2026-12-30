#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U80: VoiceOver read "Request status" for all three filters.
@MainActor
@Suite("Household request filters", .serialized, .timeLimit(.minutes(1)))
struct RequestStatusFilterTests {
    @Observable final class Choice { var status = YAWFTitleRequest.Status.pending }
    private struct Page: View {
        @Bindable var choice: Choice
        var body: some View { YAWFRequestStatusFilter(status: $choice.status) }
    }

    @Test func eachFilterHasItsOwnNameAndStillAnswers() async throws {
        let choice = Choice()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Page(choice: choice), width: 640, height: 200)
        defer { host.close() }
        func buttons() -> [NSObject] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).filter { $0.accessibilityTraits.contains(.button) }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { buttons().count >= 3 })
        #expect(buttons().compactMap(\.accessibilityLabel) == ["Waiting", "Approved", "Declined"])
        // By its place, so that a filter without its name still shows what else it lost.
        #expect(buttons()[1].accessibilityActivate())
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { choice.status == .approved })
    }
}
#endif
