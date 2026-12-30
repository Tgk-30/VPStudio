#if os(visionOS)
import AVKit
import SwiftUI
import Testing
@testable import VPStudio

@Suite("AVKit expansion dispatch ownership", .serialized)
@MainActor
struct NativeAppleExpansionDispatchTests {
    private typealias Result = NativeApplePlayerPresentation.ExperienceResult
    private let refusal: Result = .reversed(reason: .transitionCancelled)

    @Test func aRetiredIntentDoesNotReachTheFramework() async {
        var destinations: [AVExperienceController.Experience] = []
        let presenter = NativeApplePlayerPresentation { _, experience in
            destinations.append(experience)
            return refusal
        }
        let controller = mount(presenter)
        #if VPSTUDIO_EXPANSION_DISPATCH_BASELINE
        let result = await presenter.requestExpandedExperience(controller)
        #else
        let result = await presenter.requestExpandedExperience(controller, canStart: { false })
        #endif
        #expect(result == nil && destinations.isEmpty)
        #expect(controller.player?.currentItem == nil)
    }

    #if !VPSTUDIO_EXPANSION_DISPATCH_BASELINE
    @Test func cancellationAtTheFinalGateDoesNotDispatch() async throws {
        var destinations: [AVExperienceController.Experience] = []
        let presenter = NativeApplePlayerPresentation { _, experience in
            destinations.append(experience)
            return refusal
        }
        let controller = mount(presenter)
        var owner: Task<Result?, Never>?
        var passedOwnerCheck = false
        owner = Task {
            await presenter.requestExpandedExperience(controller, canStart: {
                passedOwnerCheck = true
                owner?.cancel()
                return true
            })
        }
        let task = try #require(owner)
        #expect(await task.value == nil)
        #expect(passedOwnerCheck && task.isCancelled && destinations.isEmpty)
        #expect(await presenter.requestExpandedExperience(controller) == refusal)
        #expect(destinations == [.expanded])
    }
    #endif

    @Test func issuedTransitionStaysOwnedUntilTheFrameworkReturns() async throws {
        let (release, answer) = AsyncStream<Void>.makeStream()
        defer { answer.finish() }
        var destinations: [AVExperienceController.Experience] = []
        let presenter = NativeApplePlayerPresentation { _, experience in
            destinations.append(experience)
            for await _ in release {}
            return refusal
        }
        let controller = mount(presenter)
        let owner = Task { await presenter.requestExpandedExperience(controller) }
        let deadline = ContinuousClock.now + .seconds(2)
        while destinations.isEmpty, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(destinations == [.expanded])
        owner.cancel()
        #expect(await presenter.requestExpandedExperience(controller) == nil)
        #expect(destinations == [.expanded])
        answer.finish()
        #expect(await owner.value == refusal)
        #expect(await presenter.requestExpandedExperience(controller) == refusal)
        #expect(destinations == [.expanded, .expanded])
        #expect(controller.player?.currentItem == nil)
    }

    // No item, transport, AVKit transition or simulator scene is started.
    private func mount(_ presenter: NativeApplePlayerPresentation) -> AVPlayerViewController {
        let empty = AnyView(EmptyView())
        return presenter.embeddedController(player: AVPlayer(), information: NativePlayerInformation(title: "Detached fixture"),
            overlay: empty, interactiveOverlay: false, subtitles: empty, tools: empty)
    }
}
#endif
