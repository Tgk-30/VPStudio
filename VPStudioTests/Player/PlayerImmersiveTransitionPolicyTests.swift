import Foundation
import Testing
@testable import VPStudio

@Suite("Player Immersive Transition Policy")
struct PlayerImmersiveTransitionPolicyTests {
    @Test @MainActor
    func sourceReplacementStopsEveryRemainingImportedRoomStep() async {
        let session = UUID(), revision = UUID()
        let source = PlayerImmersiveTransitionPolicy.ImportedRoomSource(
            sessionID: session, streamID: "combined-file", episodeID: "ep1", sourceRevision: revision, dataGeneration: 0)

        for (suspendedStep, replacement) in [
            (1, PlayerImmersiveTransitionPolicy.ImportedRoomSource(sessionID: session, streamID: source.streamID,
                episodeID: "ep2", sourceRevision: revision, dataGeneration: 0)),
            (2, .init(sessionID: session, streamID: source.streamID, episodeID: "ep1", sourceRevision: UUID(), dataGeneration: 0)),
            (3, .init(sessionID: session, streamID: source.streamID, episodeID: "ep1", sourceRevision: revision, dataGeneration: 1))
        ] {
            var liveSource = source
            var steps: [Int] = []
            let hold = RoomStepHold()
            func step(_ number: Int) async -> Bool {
                steps.append(number)
                if number == suspendedStep { await hold.suspend() }
                return true
            }
            let request = Task { @MainActor in
                await PlayerImmersiveTransitionPolicy.openImportedRoom(
                    ownsRequest: { liveSource == source },
                    checkFile: { await step(1) }, leaveCurrentRoom: { await step(2) },
                    saveSelection: { await step(3) }, presentRoom: { steps.append(4) }
                )
            }
            await hold.waitUntilHeld()
            liveSource = replacement
            hold.release()
            await request.value
            #expect(steps == Array(1...suspendedStep))
        }
    }

    @Test @MainActor
    func currentImportedRoomRequestChecksFileThenLeavesSavesAndPresentsOnce() async {
        var steps: [Int] = []
        await PlayerImmersiveTransitionPolicy.openImportedRoom(
            ownsRequest: { true },
            checkFile: { steps.append(1); return true },
            leaveCurrentRoom: { steps.append(2); return true },
            saveSelection: { steps.append(3); return true },
            presentRoom: { steps.append(4) }
        )
        #expect(steps == [1, 2, 3, 4])

        steps.removeAll()
        await PlayerImmersiveTransitionPolicy.openImportedRoom(
            ownsRequest: { false },
            checkFile: { steps.append(1); return true },
            leaveCurrentRoom: { steps.append(2); return true },
            saveSelection: { steps.append(3); return true },
            presentRoom: { steps.append(4) }
        )
        #expect(steps.isEmpty)
    }

    @MainActor
    private final class RoomStepHold {
        private var entered: CheckedContinuation<Void, Never>?
        private var pending: CheckedContinuation<Void, Never>?

        func suspend() async {
            await withCheckedContinuation {
                pending = $0
                entered?.resume()
                entered = nil
            }
        }

        func waitUntilHeld() async {
            if pending == nil { await withCheckedContinuation { entered = $0 } }
        }

        func release() {
            pending?.resume()
            pending = nil
        }
    }

    @Test
    func temporaryReadRefusalDoesNotTellTheViewerToReplaceTheirImport() {
        let temporary = PlayerImmersiveTransitionPolicy.assetAccessMessage(.temporarilyUnavailable, assetName: "Moon Room")
        #expect(temporary == "The environment file is temporarily unavailable. Your import is still saved. Try again.")
        #expect(PlayerImmersiveTransitionPolicy.activationFailureMessage(.temporarilyUnavailable, assetName: "Moon Room") == temporary)
        #expect(PlayerImmersiveTransitionPolicy.assetAccessMessage(.missing, assetName: "Moon Room")?.contains("Re-import") == true)

        let readable = EnvironmentAssetAccess.available(URL(fileURLWithPath: "/fixture/environment.hdr"))
        #expect(PlayerImmersiveTransitionPolicy.assetAccessMessage(readable, assetName: "Moon Room") == nil)
        #expect(PlayerImmersiveTransitionPolicy.activationFailureMessage(readable, assetName: "Moon Room") == "Could not select the environment. Try again.")
    }

    @Test
    func openFailedMessageNamesAssetOrFallsBackToGenericCopy() {
        #expect(
            PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: "  Moon Room  ")
                == "Could not open \"Moon Room\". Try again or choose a different environment."
        )
        #expect(
            PlayerImmersiveTransitionPolicy.openFailedMessage(assetName: "   ")
                == "Could not open this environment. Try again or choose a different environment."
        )
    }

    @Test
    func environmentOpenPlanSkipsOnlyWhenSelectedAssetIsAlreadyOpen() {
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: "theater",
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .alreadyOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: " theater ",
                selectedAssetID: "\ntheater\t",
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .alreadyOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "   ",
                selectedAssetID: "   ",
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .switchAndOpen
        )

        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: "theater",
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: false
            ) == .switchAndOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: "lounge",
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .switchAndOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: nil,
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .switchAndOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: "theater",
                activeEnvironment: .hdriSkybox,
                isImmersiveSpaceOpen: true
            ) == .alreadyOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: "theater",
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: true
            ) == .switchAndOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentOpenPlan(
                requestedAssetID: "theater",
                selectedAssetID: "theater",
                activeEnvironment: nil,
                isImmersiveSpaceOpen: true
            ) == .switchAndOpen
        )
    }

    @Test
    func cinemaOpenPlanRequiresCompatibleAVPlayerPlayback() {
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: false,
                hasAVPlayer: true,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .unavailable(message: PlayerCinemaEnvironmentPolicy.unavailableMessage)
        )
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: true,
                hasAVPlayer: false,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: false
            ) == .unavailable(message: PlayerCinemaEnvironmentPolicy.unavailableMessage)
        )
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: false,
                hasAVPlayer: false,
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: true
            ) == .unavailable(message: PlayerCinemaEnvironmentPolicy.unavailableMessage)
        )
    }

    @Test
    func cinemaOpenPlanSkipsAlreadyOpenCinemaAndOtherwiseOpens() {
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: true,
                hasAVPlayer: true,
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: true
            ) == .alreadyOpen
        )
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: true,
                hasAVPlayer: true,
                activeEnvironment: .cinemaEnvironment,
                isImmersiveSpaceOpen: false
            ) == .open
        )
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: true,
                hasAVPlayer: true,
                activeEnvironment: .customEnvironment,
                isImmersiveSpaceOpen: true
            ) == .open
        )
        #expect(
            PlayerImmersiveTransitionPolicy.cinemaOpenPlan(
                canOpen: true,
                hasAVPlayer: true,
                activeEnvironment: nil,
                isImmersiveSpaceOpen: true
            ) == .open
        )
    }

    @Test
    func openReadinessSkipsWhenTransitionIsAlreadyInFlight() {
        #expect(PlayerImmersiveTransitionPolicy.openReadiness(isTransitionInFlight: false) == .begin)
        #expect(PlayerImmersiveTransitionPolicy.openReadiness(isTransitionInFlight: true) == .skip)
        #expect(PlayerImmersiveTransitionPolicy.transitionBusyMessage.contains("Finish the current environment transition"))
    }

    @Test
    func dismissSpawnJoinsOnlyAnAlreadyStartedInFlightTask() {
        // Spawn a fresh dismiss unless a task is BOTH present and has started its
        // transaction — that is the only case where cancel-and-recreate would
        // strand a half-done dismiss and race a second one onto the scene manager.
        #expect(PlayerImmersiveTransitionPolicy.dismissSpawnDecision(hasInFlightTask: false, hasStarted: false) == .spawn)
        #expect(PlayerImmersiveTransitionPolicy.dismissSpawnDecision(hasInFlightTask: true, hasStarted: false) == .spawn)
        #expect(PlayerImmersiveTransitionPolicy.dismissSpawnDecision(hasInFlightTask: false, hasStarted: true) == .spawn)
        #expect(PlayerImmersiveTransitionPolicy.dismissSpawnDecision(hasInFlightTask: true, hasStarted: true) == .joinExisting)
    }

    @Test
    func missingAssetMessageNamesEnvironmentWhenAvailable() {
        #expect(
            PlayerImmersiveTransitionPolicy.missingAssetMessage(assetName: "Lunar Theater")
                == "Environment file missing for \"Lunar Theater\". Re-import it from Settings."
        )
        #expect(
            PlayerImmersiveTransitionPolicy.missingAssetMessage(assetName: "  ")
                == "Environment file missing for this environment. Re-import it from Settings."
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentAlreadyOpenMessage(assetName: "Lunar Theater")
                == "\"Lunar Theater\" is already open."
        )
        #expect(
            PlayerImmersiveTransitionPolicy.environmentAlreadyOpenMessage(assetName: "  ")
                == "Environment is already open."
        )
        #expect(PlayerImmersiveTransitionPolicy.cinemaAlreadyOpenMessage == "Cinema Environment is already open.")
    }

    @Test
    func dismissReadinessRequiresOpenSpaceAndNoInFlightTransition() {
        #expect(
            PlayerImmersiveTransitionPolicy.dismissReadiness(
                isImmersiveSpaceOpen: true,
                isTransitionInFlight: false
            ) == .begin
        )
        #expect(
            PlayerImmersiveTransitionPolicy.dismissReadiness(
                isImmersiveSpaceOpen: false,
                isTransitionInFlight: false
            ) == .skip
        )
        #expect(
            PlayerImmersiveTransitionPolicy.dismissReadiness(
                isImmersiveSpaceOpen: true,
                isTransitionInFlight: true
            ) == .skip
        )
        #expect(
            PlayerImmersiveTransitionPolicy.dismissReadiness(
                isImmersiveSpaceOpen: false,
                isTransitionInFlight: true
            ) == .skip
        )
    }

    @Test
    func completionActionEntersOnlyAfterOpenResult() {
        #expect(PlayerImmersiveTransitionPolicy.completionAction(didOpen: true) == .enterImmersiveMode)
        #expect(PlayerImmersiveTransitionPolicy.completionAction(didOpen: false) == .cancelTransition)
    }

    @Test
    func activeRestorePlanRequiresRestoreRequestAndSelectedAsset() {
        #expect(
            PlayerImmersiveTransitionPolicy.activeRestorePlan(
                hasRestoreRequest: true,
                hasSelectedAsset: true
            ) == .openSelectedAsset
        )
        #expect(
            PlayerImmersiveTransitionPolicy.activeRestorePlan(
                hasRestoreRequest: false,
                hasSelectedAsset: true
            ) == .skip
        )
        #expect(
            PlayerImmersiveTransitionPolicy.activeRestorePlan(
                hasRestoreRequest: true,
                hasSelectedAsset: false
            ) == .skip
        )
        #expect(
            PlayerImmersiveTransitionPolicy.activeRestorePlan(
                hasRestoreRequest: false,
                hasSelectedAsset: false
            ) == .skip
        )
    }

    @Test
    func memoryPressurePlanDismissesOnlyWhenImmersiveSpaceIsOpen() {
        #expect(PlayerImmersiveTransitionPolicy.memoryPressurePlan(isImmersiveSpaceOpen: false) == .ignore)
        #expect(
            PlayerImmersiveTransitionPolicy.memoryPressurePlan(isImmersiveSpaceOpen: true) == .dismiss(
                message: "Memory pressure detected. Closed immersive space to stabilize playback.",
                reason: .memoryPressure
            )
        )
    }
}
