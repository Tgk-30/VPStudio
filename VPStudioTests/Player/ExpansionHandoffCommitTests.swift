import Foundation
import Testing
@testable import VPStudio

#if os(visionOS)
@Suite("Cancellation through Apple Expanded staging and commit")
@MainActor
struct ExpansionHandoffCommitTests {
    private typealias Policy = PlayerAppleTheaterPolicy

    @Test func roomCanCancelStagedCaptionsAndTheDockStopsOfferingCancelAtCommit() {
        let id = UUID()
        #if VPSTUDIO_EXPANSION_COMMIT_BASELINE
        let room = ImmersiveExpansionControl.action(readiness: .ready, canQueueNative: true, pendingID: id,
            isTransitioning: true, isExpanded: false, hasNativeSurface: true)
        let dock = Policy.primaryControl(readiness: .ready, canQueueNative: true, pending: true, transitioning: true)
        #else
        var request = Policy.ExpansionRequest(id: id, destination: .expanded)
        let staging = request.presentation(waitingForSeek: false)
        let room = ImmersiveExpansionControl.action(readiness: .ready, canQueueNative: true, pendingID: staging.id,
            isTransitioning: true, isExpanded: false, hasNativeSurface: true, pendingIsOpening: staging.isOpening)
        let committed = request.beginCommit(for: id)
        #expect(committed)
        let opening = request.presentation(waitingForSeek: false)
        let dock = Policy.primaryControl(readiness: .ready, canQueueNative: true, pending: true,
            transitioning: true, pendingIsOpening: opening.isOpening)
        #expect(!dock.isEnabled)
        #endif
        #expect(room == .cancel(id))
        #expect(dock.title == "Changing view")
    }

    #if !VPSTUDIO_EXPANSION_COMMIT_BASELINE
    enum Destination: CaseIterable { case expanded, cinema }

    @Test(arguments: Destination.allCases)
    func everySurfaceRetiresOnlyTheOwnedCancelWhenTheRoomExitStarts(_ destination: Destination) async throws {
        let id = UUID(), newer = UUID()
        let target: PlayerSubtitleExpansionRecovery.Destination = destination == .expanded ? .expanded : .cinema
        var request = Policy.ExpansionRequest(id: id, destination: target)
        var eligible = true
        let staleCommit = request.beginCommit(for: newer)
        #expect(!staleCommit)

        func checkSurfaces(_ pending: Policy.PendingViewingExpansion, isCommitting: Bool) {
            let dock = Policy.primaryControl(readiness: .ready, canQueueNative: true, pending: true,
                transitioning: true, pendingIsOpening: pending.isOpening)
            let room = ImmersiveExpansionControl.action(readiness: .ready, canQueueNative: true, pendingID: pending.id,
                isTransitioning: true, isExpanded: false, hasNativeSurface: true, pendingIsOpening: pending.isOpening)
            let viewing = Policy.viewingOffer(readiness: .ready, activeEngine: .avPlayer, savedMode: .apple,
                isPreparing: false, sourceAdmitsAVPlayer: true, pendingExpansion: pending)
            #expect(dock == (isCommitting ? .opening : .cancelExpansion))
            #expect(room == (isCommitting ? .opening : .cancel(id)))
            #expect(viewing.action == (isCommitting ? .openingExpansion(target) : .cancelExpansion(id, target)))
            #expect(pending.cancelRequestID == (isCommitting ? nil : id))
            #expect(!pending.canCancel(newer))
            #expect(pending.canCancel(id) == !isCommitting)
            #expect(pending.status == target.pendingMessage(isOpening: isCommitting))
        }
        checkSurfaces(request.presentation(waitingForSeek: false), isCommitting: false)
        let (committing, started) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        let (released, release) = AsyncStream<Void>.makeStream(bufferingPolicy: .bufferingNewest(1))
        defer { started.finish(); release.finish() }
        let result = Task { @MainActor in
            await PlayerAppleTheaterPreflight.admitExpandedTransition(isCurrent: { eligible }, leaveAppSpace: {
                let claimed = request.beginCommit(for: id)
                started.yield(())
                for await _ in released { break }
                return claimed
            })
        }
        for await _ in committing { break }
        checkSurfaces(request.presentation(waitingForSeek: true), isCommitting: true)
        let duplicate = request.beginCommit(for: id)
        #expect(!duplicate)

        // Close or a source change may still retire the underlying request.
        // Its in-flight completion must not commit over a newer one.
        eligible = false
        request = Policy.ExpansionRequest(id: newer, destination: target)
        release.yield(())
        #expect(await result.value == false)
        let replacement = request.presentation(waitingForSeek: false)
        #expect(replacement.canCancel(newer) && !replacement.canCancel(id))
    }
    #endif
}
#endif
