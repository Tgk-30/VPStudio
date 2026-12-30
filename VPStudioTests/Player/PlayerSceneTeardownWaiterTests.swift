import Foundation
import Testing
@testable import VPStudio

@Suite("Player scene disconnection before browser restoration")
@MainActor
struct PlayerSceneTeardownWaiterTests {
    @Test func lateCloseDuringRoomExitStillWaitsForTheOriginalScenes() async {
        var connected: Set<String> = ["player", "theater"]
        var restoreRequested = false
        let (entered, startsTeardown) = AsyncStream<Void>.makeStream()
        let (held, completesTeardown) = AsyncStream<Void>.makeStream()
        var probes = 0
        let exit = Task { @MainActor in
            let snapshot = PlayerSceneTeardownWaiter.BrowserReturnSnapshot(hasRetainedOrigin: false) { connected }
            startsTeardown.finish()
            for await _ in held {}
            guard snapshot.requiresWait(restoreRequested: restoreRequested) else { return false }
            return await PlayerSceneTeardownWaiter.waitForDisconnection(isConnected: {
                !connected.isDisjoint(with: snapshot.sceneIDs)
            }, sleep: {
                probes += 1
                connected.remove(probes == 1 ? "theater" : "player")
            })
        }
        for await _ in entered {}
        // Close joins the existing dismiss. A scene that wasn't present
        // when the transaction started must not delay browser restoration.
        restoreRequested = true
        connected.insert("new")
        completesTeardown.finish()
        #expect(await exit.value)
        #expect(probes == 2)
        #expect(connected == ["new"])
    }

    @Test func retainedBrowserAndPlainRoomExitDoNotNeedASceneWait() {
        var snapshots = 0
        let retained = PlayerSceneTeardownWaiter.BrowserReturnSnapshot(hasRetainedOrigin: true) {
            snapshots += 1
            return ["player"]
        }
        let ordinaryExit = PlayerSceneTeardownWaiter.BrowserReturnSnapshot(hasRetainedOrigin: false) {
            snapshots += 1
            return ["player"]
        }
        #expect(snapshots == 1)
        #expect(!retained.requiresWait(restoreRequested: true))
        #expect(!ordinaryExit.requiresWait(restoreRequested: false))
        #expect(ordinaryExit.requiresWait(restoreRequested: true))
    }

    @Test func alreadyDisconnectedDoesNotDelayRestoration() async {
        var sleeps = 0
        let settled = await PlayerSceneTeardownWaiter.waitForDisconnection(
            isConnected: { false }, sleep: { sleeps += 1 }
        )
        #expect(settled)
        #expect(sleeps == 0)
    }

    @Test func observesDisconnectionInsteadOfUsingAFixedDelay() async {
        var sleeps = 0
        let settled = await PlayerSceneTeardownWaiter.waitForDisconnection(
            isConnected: { sleeps < 3 }, sleep: { sleeps += 1 }
        )
        #expect(settled)
        #expect(sleeps == 3)
    }

    @Test func retainedSceneCannotHoldTheBrowserIndefinitely() async {
        var sleeps = 0
        let settled = await PlayerSceneTeardownWaiter.waitForDisconnection(
            maximumPollCount: 2, isConnected: { true }, sleep: { sleeps += 1 }
        )
        #expect(!settled)
        #expect(sleeps == 2)
    }

    @Test func cancelledSleepStopsWaiting() async {
        let settled = await PlayerSceneTeardownWaiter.waitForDisconnection(
            isConnected: { true }, sleep: { throw CancellationError() }
        )
        #expect(!settled)
    }
}
