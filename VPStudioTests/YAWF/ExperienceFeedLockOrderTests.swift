import Foundation
import Observation
import os
import Testing
@testable import VPStudio

/// Turn AE (candidate 75): switching viewing profile deadlocked the app. The
/// switch published the new viewer on the client's thread inside the feed's
/// lock; the observer callback waited for SwiftUI's update lock, which the main
/// thread held while a body waited for the feed's lock. `ui` below stands in
/// for SwiftUI's lock: the observer takes it, as SwiftUI's invalidation does,
/// and the main-actor reader holds it for each read, as a body does.
/// On 75's code the first test does not finish (it deadlocks).
@MainActor
@Suite("YAWF experience feed lock order")
struct ExperienceFeedLockOrderTests {
    private final class Seen: @unchecked Sendable {
        let state = OSAllocatedUnfairLock(initialState: (count: 0, onMain: true))
        func record() { state.withLock { $0.count += 1; $0.onMain = $0.onMain && Thread.isMainThread } }
        var count: Int { state.withLock { $0.count } }
        var onMain: Bool { state.withLock { $0.onMain } }
    }

    @Test func aSwitchWhileABodyReadsFinishesAndIsAnnouncedOnTheMainActor() async throws {
        let feed = LockedObservableValue<Int?>(nil)
        let ui = NSLock()
        let seen = Seen()
        let observerEntered = DispatchSemaphore(value: 0)
        withObservationTracking { _ = feed.current } onChange: {
            observerEntered.signal()
            ui.lock(); ui.unlock()
            seen.record()
        }
        let published = DispatchSemaphore(value: 0)
        ui.lock() // a body is being evaluated
        Thread.detachNewThread { feed.publish(2); published.signal() }
        // 75: the publisher is now inside the feed's lock, in the observer, waiting for `ui`.
        _ = observerEntered.wait(timeout: .now() + .milliseconds(500))
        let read = feed.current // 75: waits for the feed's lock forever
        ui.unlock()
        #expect(published.wait(timeout: .now() + .seconds(5)) == .success, "the switch finished")
        #expect(read == 2, "the published viewer is readable at once")

        let announced = await SwiftUIViewDiagnosticHost.waitUntil { seen.count == 1 }
        #expect(announced, "observers hear of the change")
        #expect(seen.onMain, "on the main actor, with no lock held")
    }

    @Test func repeatedSwitchesWhileTheMainActorReadsInALoopComplete() async throws {
        let feed = LockedObservableValue<Int?>(nil)
        let ui = NSLock()
        func observe() {
            withObservationTracking { _ = feed.current } onChange: { ui.lock(); ui.unlock() }
        }
        observe()
        let done = DispatchSemaphore(value: 0)
        Thread.detachNewThread {
            for value in 1...200 { feed.publish(value) }
            done.signal()
        }
        let deadline = ContinuousClock.now.advanced(by: .seconds(5))
        var finished = false
        while ContinuousClock.now < deadline {
            ui.lock(); _ = feed.current; ui.unlock()
            if done.wait(timeout: .now()) == .success { finished = true; break }
        }
        #expect(finished, "200 switches finished while the main actor read in a loop")
        #expect(feed.current == 200)
        observe()
    }

    @Test func aPublishOnTheMainActorIsAnnouncedAtOnceAndAnEqualValueIsNot() {
        let feed = LockedObservableValue<Int?>(1)
        let seen = Seen()
        withObservationTracking { _ = feed.current } onChange: { seen.record() }
        feed.publish(1)
        #expect(seen.count == 0, "no change, no announcement")
        feed.publish(3)
        #expect(seen.count == 1 && feed.current == 3)
    }
}
