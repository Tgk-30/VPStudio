import Testing
@testable import VPStudio

@Suite(.serialized)
struct AppStateImmersiveLifecycleTests {
    @Test
    @MainActor
    func transitionLockPreventsOverlappingImmersiveRequests() {
        let appState = IsolatedAppState.make()

        #expect(appState.beginImmersiveTransition())
        #expect(appState.beginImmersiveTransition() == false)

        appState.cancelImmersiveTransition()
        #expect(appState.beginImmersiveTransition())
    }

    @Test
    @MainActor
    func suspensionDismissQueuesSingleRestoreRequest() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.hdriSkybox)
        appState.stageImmersiveDismiss(reason: .suspension)
        appState.immersiveSpaceDidDisappear()

        #expect(appState.consumeSuspendedImmersiveRestoreRequest())
        #expect(appState.consumeSuspendedImmersiveRestoreRequest() == false)
    }

    @Test
    @MainActor
    func suspensionDismissRecordsSuspendedEnvironmentForRestore() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        appState.stageImmersiveDismiss(reason: .suspension)
        appState.immersiveSpaceDidDisappear()

        #expect(appState.suspendedImmersiveEnvironment == .cinemaEnvironment)
        #expect(appState.consumeSuspendedImmersiveRestoreRequest())
        #expect(appState.suspendedImmersiveEnvironment == nil)
    }

    @Test
    @MainActor
    func nonSuspensionDismissClearsSuspendedEnvironment() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        appState.stageImmersiveDismiss(reason: .suspension)
        appState.stageImmersiveDismiss(reason: .userInitiated)
        appState.immersiveSpaceDidDisappear()

        #expect(appState.suspendedImmersiveEnvironment == nil)
        #expect(appState.consumeSuspendedImmersiveRestoreRequest() == false)
    }

    @Test
    @MainActor
    func immersiveAppearClearsStaleSuspendedEnvironment() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        appState.stageImmersiveDismiss(reason: .suspension)
        appState.immersiveSpaceDidAppear(.hdriSkybox)

        #expect(appState.suspendedImmersiveEnvironment == nil)
    }

    @Test
    @MainActor
    func memoryPressureDismissDoesNotAutoRestore() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.customEnvironment)
        appState.stageImmersiveDismiss(reason: .memoryPressure)
        appState.immersiveSpaceDidDisappear()

        #expect(appState.consumeSuspendedImmersiveRestoreRequest() == false)
    }

    @Test
    @MainActor
    func immersiveAppearResetsTransitionState() {
        let appState = IsolatedAppState.make()

        #expect(appState.beginImmersiveTransition())
        appState.stageImmersiveDismiss(reason: .suspension)
        appState.immersiveSpaceDidAppear(.customEnvironment)

        #expect(appState.isImmersiveSpaceOpen)
        #expect(appState.isImmersiveTransitionInFlight == false)
        #expect(appState.consumeSuspendedImmersiveRestoreRequest() == false)
    }

    @Test
    @MainActor
    func completionAfterDismissClearsOpenStateAndTransitionLock() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.customEnvironment)

        #expect(appState.beginImmersiveTransition())
        appState.stageImmersiveDismiss(reason: .switchingEnvironment)
        appState.completeImmersiveDismissIfStillPending()

        #expect(appState.isImmersiveSpaceOpen == false)
        #expect(appState.activeEnvironment == nil)
        #expect(appState.isImmersiveTransitionInFlight == false)
        #expect(appState.beginImmersiveTransition())
    }

    @Test
    @MainActor
    func releasingResourcesKeepsTransitionFlagWhileImmersiveSceneOpen() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        // A dismiss task is now in flight (suspended inside dismissImmersiveSpace).
        #expect(appState.beginImmersiveTransition())
        #expect(appState.isImmersiveTransitionInFlight)

        // Deferred player teardown must NOT yank the flag while the scene is still
        // dismissing — that would let a second overlapping dismiss spawn and race
        // the scene manager.
        appState.releasePlayerResources(clearSession: true)
        #expect(appState.isImmersiveSpaceOpen)
        #expect(appState.isImmersiveTransitionInFlight)

        // The in-flight dismiss completing is what clears both.
        appState.completeImmersiveDismissIfStillPending()
        #expect(appState.isImmersiveSpaceOpen == false)
        #expect(appState.isImmersiveTransitionInFlight == false)
    }

    @Test
    @MainActor
    func releasingResourcesClearsTransitionFlagWhenNoImmersiveSceneOpen() {
        let appState = IsolatedAppState.make()
        #expect(appState.beginImmersiveTransition())
        appState.releasePlayerResources(clearSession: true)
        #expect(appState.isImmersiveTransitionInFlight == false)
    }

    @Test
    @MainActor
    func completionAfterDismissIsNoOpWhenNoDismissIsPending() {
        let appState = IsolatedAppState.make()

        appState.completeImmersiveDismissIfStillPending()

        #expect(appState.isImmersiveSpaceOpen == false)
        #expect(appState.activeEnvironment == nil)
        #expect(appState.isImmersiveTransitionInFlight == false)
        #expect(appState.consumeSuspendedImmersiveRestoreRequest() == false)
    }
}
