import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("App environment opening lifecycle", .serialized)
@MainActor
struct ImmersiveOpenLifecycleTests {
    @Test(arguments: [ImmersiveOpenOutcome.userCancelled, .systemFailure])
    func unsuccessfulOpenKeepsTheSavedChoiceAndReleasesItsLock(outcome: ImmersiveOpenOutcome) async throws {
        let database = try DatabaseManager(inMemoryNamed: "room-open-\(UUID())")
        try await database.migrate()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("room.hdr")
        try Data("hdr".utf8).write(to: file)
        let environment = EnvironmentAsset(id: "test-room", name: "Test Room", sourceType: .imported, assetPath: file.path)
        try await database.saveEnvironmentAsset(environment)
        let catalog = EnvironmentCatalogManager(database: database, environmentsDirectory: folder)
        let app = AppState(database: database, environmentCatalogManager: catalog)

        let first = await app.performImmersiveOpen {
            #expect(await app.activateEnvironmentAsset(environment))
            return outcome
        }
        #expect(first == outcome)
        #expect(!app.isImmersiveTransitionInFlight && !app.isImmersiveSpaceOpen)
        #expect(app.selectedEnvironmentAsset?.id == environment.id)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == environment.id)
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == nil)
        #expect(try await database.fetchActiveEnvironmentAsset()?.id == environment.id)
        #expect(FileManager.default.fileExists(atPath: file.path))

        let retry = await app.performImmersiveOpen {
            app.immersiveSpaceDidAppear(.hdriSkybox)
            return .opened
        }
        #expect(retry == .opened)
        #expect(app.activeEnvironment == .hdriSkybox && !app.isImmersiveTransitionInFlight)
    }

    @Test func anErrorAfterCallerCancellationStillAllowsAnotherOpen() async throws {
        let app = AppState()
        let gate = HeldImmersiveReply()
        let first = Task { await app.performImmersiveOpen { await gate.wait() } }
        defer { gate.release(.systemFailure) }
        try await gate.requireEntry()
        first.cancel()
        #expect(app.isImmersiveTransitionInFlight)
        let blocked = await app.performImmersiveOpen {
            Issue.record("A busy request must not activate or open another environment")
            return .opened
        }
        #expect(blocked == .busy)
        gate.release(.systemFailure)
        #expect(await first.value == .abandoned)
        #expect(!app.isImmersiveTransitionInFlight)
        #expect(await app.performImmersiveOpen { .userCancelled } == .userCancelled)
    }

    @Test func lateFailureCannotSettleANewerOpenOrDismiss() async throws {
        let app = AppState()
        let gate = HeldImmersiveReply()
        let first = Task { await app.performImmersiveOpen { await gate.wait() } }
        defer { gate.release(.systemFailure) }
        try await gate.requireEntry()
        app.cancelImmersiveTransition()
        try #require(app.beginImmersiveTransition())
        gate.release(.systemFailure)
        #expect(await first.value == .abandoned)
        #expect(app.isImmersiveTransitionInFlight)
        app.cancelImmersiveTransition()
    }

    @Test func openSuccessLeavesSceneAppearanceAsTheOwnerOfMountedState() async {
        let app = AppState()
        #expect(await app.performImmersiveOpen { .opened } == .opened)
        #expect(app.isImmersiveTransitionInFlight && !app.isImmersiveSpaceOpen)
        app.immersiveSpaceDidAppear(.cinemaEnvironment)
        #expect(app.isImmersiveSpaceOpen && !app.isImmersiveTransitionInFlight)
        #expect(await app.performImmersiveOpen { .opened } == .busy)
    }

    /// U42: the window's darkness fell on the room and its film, which then played at 0.4 of its light. From
    /// before the system is told to open a room until that room has closed the window says "no dimming" in so
    /// many words: silence let the light back too slowly. A room that does not open gives the darkness back.
    @Test func theMovieWindowSaysNoDimmingWhileARoomOpensOrIsOpen() async throws {
        let app = AppState()
        func says(_ dimmed: Bool = true) -> PlayerViewPolicy.SurroundingsRequest { PlayerViewPolicy.surroundingsRequest(isDimmed: dimmed, in: app) }
        #expect(says() == .dark && says(false) == .nothing)
        for refusal in [ImmersiveOpenOutcome.userCancelled, .systemFailure, .abandoned] {
            let outcome = await app.performImmersiveOpen {
                #expect(says() == .noDimming, "dark while the system was opening a room")
                return refusal
            }
            #expect(outcome == refusal && says() == .dark, "a room that did not open keeps the living room bright")
        }
        let opened = await app.performImmersiveOpen {
            #expect(says() == .noDimming)
            return .opened
        }
        #expect(opened == .opened && says() == .noDimming, "dark between the system's answer and the room")
        app.immersiveSpaceDidAppear(.customEnvironment)
        #expect(says() == .noDimming && says(false) == .nothing, "in the room")
        try #require(app.beginImmersiveTransition())
        app.stageImmersiveDismiss(reason: .userInitiated)
        #expect(says() == .noDimming, "dark while the room was closing")
        app.completeImmersiveDismissIfStillPending()
        #expect(says() == .dark && says(false) == .nothing)
        // "No dimming" has to be said. Silence was the fault.
        #expect(PlayerViewPolicy.SurroundingsRequest.noDimming.effect != nil && PlayerViewPolicy.SurroundingsRequest.nothing.effect == nil)
    }

    /// The system answers "opened" and no room comes: the opening is given up, and another room can be chosen.
    @Test(.timeLimit(.minutes(1))) func aRoomThatNeverAppearsDoesNotHoldTheNextOne() async throws {
        let app = IsolatedAppState.make()
        #expect(await app.performImmersiveOpen(appearsWithin: .milliseconds(50)) { .opened } == .opened)
        #expect(app.isImmersiveTransitionInFlight, "given up at once")
        app.spatialAudioManager.enterImmersiveMode()
        #expect(await app.performImmersiveOpen { .opened } == .busy)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !app.isImmersiveTransitionInFlight })
        #expect(!app.spatialAudioManager.isImmersiveMode, "the film keeps the sound of a room that never came")
        // A room that comes after all is the open room, sound included.
        let late = app.immersiveSpaceDidAppear(.customEnvironment)
        app.spatialAudioManager.enterImmersiveMode()
        #expect(app.isImmersiveSpaceOpen && app.activeEnvironment == .customEnvironment && !app.isImmersiveTransitionInFlight)
        #expect(app.retireImmersiveSpace(appearance: late) && !app.isImmersiveSpaceOpen && !app.spatialAudioManager.isImmersiveMode)
        // A room that comes in time: its closing is not cut short by the limit of its opening.
        #expect(await app.performImmersiveOpen(appearsWithin: .milliseconds(200)) { .opened } == .opened)
        let room = app.immersiveSpaceDidAppear(.customEnvironment)
        try #require(app.isImmersiveSpaceOpen && app.beginImmersiveTransition())
        app.stageImmersiveDismiss(reason: .userInitiated)
        try await Task.sleep(for: .milliseconds(500))
        #expect(app.isImmersiveTransitionInFlight && app.isImmersiveSpaceOpen, "the limit ended the closing")
        #expect(app.retireImmersiveSpace(appearance: room) && !app.isImmersiveTransitionInFlight)
    }

    /// The system holds a room open that never came: it is closed before another can be asked for, and once.
    /// With the film closed meanwhile it is closed too, but no transition says that anybody still waits.
    @Test(.timeLimit(.minutes(1)), arguments: [true, false]) func aRoomThatNeverAppearsIsClosedForTheSystemToo(filmStays: Bool) async throws {
        let app = IsolatedAppState.make()
        var closed: [Bool] = [], another: ImmersiveOpenOutcome?
        #expect(await app.performImmersiveOpen(appearsWithin: .milliseconds(200), { .opened }, ifNoRoomComes: {
            closed.append(app.isImmersiveTransitionInFlight)
            if filmStays { another = await app.performImmersiveOpen { .opened } }
        }) == .opened)
        if !filmStays { app.releasePlayerResources(clearSession: true) }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { !closed.isEmpty && !app.isImmersiveTransitionInFlight })
        #expect(closed == [filmStays] && another == (filmStays ? .busy : nil))
        // A room that did come, and was closed again, is not closed a second time.
        #expect(await app.performImmersiveOpen(appearsWithin: .milliseconds(100), { .opened }, ifNoRoomComes: { closed.append(true) }) == .opened)
        let room = app.immersiveSpaceDidAppear(.customEnvironment)
        app.retireImmersiveSpace(appearance: room)
        try await Task.sleep(for: .milliseconds(600))
        #expect(closed.count == 1, "a closed room was closed again")
    }

    /// The room comes while its own giving up closes the space: it is closed with it, and nothing is left behind.
    @Test(.timeLimit(.minutes(1))) func aRoomThatAppearsWhileItIsGivenUpIsClosedWithIt() async throws {
        let app = IsolatedAppState.make()
        var hasClosed = false
        #expect(await app.performImmersiveOpen(appearsWithin: .milliseconds(100), { .opened }, ifNoRoomComes: {
            app.stageImmersiveDismiss(reason: .userInitiated)
            app.immersiveSpaceDidAppear(.customEnvironment)
            app.spatialAudioManager.enterImmersiveMode()
            app.completeImmersiveDismissIfStillPending()
            hasClosed = true
        }) == .opened)
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(10)) { hasClosed })
        #expect(!app.isImmersiveSpaceOpen && app.activeEnvironment == nil && !app.isImmersiveTransitionInFlight)
        #expect(!app.spatialAudioManager.isImmersiveMode, "the film keeps the sound of a room that was closed")
        #expect(await app.performImmersiveOpen { .opened } == .opened, "the next room is refused")
    }

    /// One window's closing returns late: the room has settled itself, and another window is opening the next.
    @Test func aLateClosingDoesNotEndAnotherWindowsOpening() async throws {
        let app = IsolatedAppState.make()
        let old = app.immersiveSpaceDidAppear(.customEnvironment)
        try #require(app.beginImmersiveTransition())
        app.stageImmersiveDismiss(reason: .userInitiated)
        #expect(app.retireImmersiveSpace(appearance: old) && !app.isImmersiveTransitionInFlight)
        let outcome = await app.performImmersiveOpen {
            app.completeImmersiveDismissIfStillPending()
            #expect(app.isImmersiveTransitionInFlight, "the late closing ended the new opening")
            return .opened
        }
        #expect(outcome == .opened && app.isImmersiveTransitionInFlight)
        app.immersiveSpaceDidAppear(.cinemaEnvironment)
        app.completeImmersiveDismissIfStillPending()
        #expect(app.isImmersiveSpaceOpen && app.activeEnvironment == .cinemaEnvironment, "the late closing marked the new room as closed")
        // The next closing is settled as ever.
        try #require(app.beginImmersiveTransition())
        app.stageImmersiveDismiss(reason: .userInitiated)
        app.completeImmersiveDismissIfStillPending()
        #expect(!app.isImmersiveSpaceOpen && !app.isImmersiveTransitionInFlight)
    }

    /// With Reduce Motion the player switches off every animation below it. The light keeps its half second all
    /// the same, or a room gets a dimmed film; the window's content stays still. The plain `.animation` beside
    /// it is the control: it must not fade here.
    @Test func theLightFadesWithReduceMotionAndNothingElseMoves() async throws {
        let (light, plain, content) = (LightLog(), LightLog(), LightLog()), room = LightSwitch()
        let host = SwiftUIViewDiagnosticHost.LiveHost(LightFadeStage(room: room, light: light, plain: plain, content: content), width: 200, height: 200)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { light.values.last == 1 && plain.values.last == 1 && content.values.last == 1 })
        room.isDark = false
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { light.values.last == 0 && plain.values.last == 0 && content.values.last == 0 })
        #expect(light.between > 0, "the light jumped")
        #expect(plain.between == 0, "the control faded: this test proves nothing")
        #expect(content.between == 0, "the window's content moved")
    }

    /// The floor before a room is asked for, on a clock moved by hand. Off, nothing waits. On, it counts from
    /// the window's "no dimming", and time already gone is not waited for again.
    @Test func aRoomIsAskedForNoEarlierThanTheFloorAfterNoDimming() async {
        struct Hold: Equatable { var time: Duration, end: PlayerViewPolicy.LightWait? }
        let floor = Duration.milliseconds(250), clock = HandClock()
        var said: ContinuousClock.Instant?
        /// How long the room was held back, and why no longer, when the window had said it `ago`, nil for not drawn again yet.
        func held(_ floor: Duration, saidAgo ago: Duration?) async -> Hold {
            let start = clock.now; var asked: ContinuousClock.Instant?, end: PlayerViewPolicy.LightWait?
            said = ago.map { start - $0 }
            let outcome = await PlayerViewPolicy.openOnceLit(floor: floor, saidNoDimmingAt: { said }, clock: clock, isWanted: { true },
                                                             waitEnded: { end = $0 }, open: { asked = clock.now; return .opened })
            #expect(outcome == .opened)
            return Hold(time: asked.map { $0 - start } ?? .seconds(99), end: end)
        }
        #expect(await held(.zero, saidAgo: nil) == Hold(time: .zero, end: .notDue))
        #expect(await held(.zero, saidAgo: .zero) == Hold(time: .zero, end: .notDue))
        #expect(clock.sleeps == 0, "switched off, and still slept")
        #expect(await held(floor, saidAgo: .zero) == Hold(time: floor, end: .floorMet))
        #expect(await held(floor, saidAgo: .milliseconds(100)) == Hold(time: .milliseconds(150), end: .floorMet))
        #expect(clock.sleeps == 2)
        #expect(await held(floor, saidAgo: floor) == Hold(time: .zero, end: .alreadyGone))
        #expect(await held(floor, saidAgo: .seconds(90)) == Hold(time: .zero, end: .alreadyGone))
        #expect(clock.sleeps == 2, "waited on top of work that had already taken longer")
        // Drawn late: the window says it while the room already waits, and the floor counts from then. Up to the
        // last look, so the longest hold is the looks and the floor.
        for late in [16, 200, 990] {
            let drawn = clock.now + .milliseconds(late)
            clock.whileAsleep = { wakes in await MainActor.run { if wakes >= drawn { said = said ?? drawn } } }
            #expect(await held(floor, saidAgo: nil) == Hold(time: floor + .milliseconds(late), end: .floorMet))
        }
        // The app stands still for five seconds in the first look, and only afterwards is the window drawn: at
        // once, or in the next look. Lost time is not the window's silence.
        for late in [0, 100] {
            let wake = clock.now + .milliseconds(5250), drawn = wake + .milliseconds(late)
            clock.lateOnce = .seconds(5)
            clock.whileAsleep = { wakes in await MainActor.run { if wakes >= drawn { said = said ?? drawn } } }
            #expect(await held(floor, saidAgo: nil) == Hold(time: .milliseconds(5250 + late) + floor, end: .floorMet))
        }
        // Dim is switched off and on again while the floor runs: the floor counts from the newer word.
        // Switched off for good, the window never says it again.
        for newer in [Duration.milliseconds(100), nil] {
            let began = clock.now, wasSaid = began
            clock.whileAsleep = { _ in await MainActor.run { if said == wasSaid { said = newer.map { began + $0 } } } }
            #expect(await held(floor, saidAgo: .zero) == Hold(time: newer.map { $0 + floor } ?? .seconds(1), end: newer == nil ? .windowSilent : .floorMet))
        }
        // Never drawn again: the room is not held back for ever.
        clock.whileAsleep = nil
        #expect(await held(floor, saidAgo: nil) == Hold(time: .seconds(1), end: .windowSilent))
    }

    /// Something else can win while the floor runs: another choice, the film closing. The system is then never
    /// asked for the room, and the living room gets its darkness back.
    @Test(arguments: [false, true]) func aRoomNoLongerWantedAfterTheFloorIsNeverAskedFor(isCancelled: Bool) async {
        let app = AppState(), clock = HandClock()
        var isWanted = true, asks = 0
        func says() -> PlayerViewPolicy.SurroundingsRequest { PlayerViewPolicy.surroundingsRequest(isDimmed: true, in: app) }
        var end: PlayerViewPolicy.LightWait?
        clock.whileAsleep = { _ in
            await MainActor.run {
                #expect(says() == .noDimming, "dark while the light was to come back")
                if isCancelled { withUnsafeCurrentTask { $0?.cancel() } } else { isWanted = false }
            }
        }
        let outcome = await Task { @MainActor in
            await app.performImmersiveOpen {
                await PlayerViewPolicy.openOnceLit(floor: .milliseconds(250), saidNoDimmingAt: { nil }, clock: clock,
                                                   isWanted: { isWanted }, waitEnded: { end = $0 }, open: { asks += 1; return .opened })
            }
        }.value
        #expect(clock.sleeps == 1 && asks == 0 && outcome == .abandoned && end == .abandoned)
        #expect(says() == .dark && !app.isImmersiveTransitionInFlight, "the abandoned room keeps its lock or the light")
    }

    /// A film stops while its automatic room waits for the light: the room is withdrawn and the system never
    /// asked for it. Without a stop it is asked for once, and from then on the stop leaves it alone, as before.
    @Test(arguments: [false, true]) func aStoppedFilmTakesItsWaitingRoomBack(filmStops: Bool) async throws {
        let app = AppState(), clock = HandClock()
        var intent = PlayerEnvironmentAutoOpenIntent(), asks = 0
        /// The rule `PlayerView.retireOpening` applies when a film stops.
        func stop() { if intent.didReachStartupSuccess, intent.canBeWithdrawn { intent.supersede() } }
        intent.queue()
        intent.startupSucceeded()
        let ready = intent.consumeReadyRequestID(), request = try #require(ready)
        let said = clock.now
        clock.whileAsleep = { _ in await MainActor.run { if filmStops { stop() } } }
        let outcome = await app.performImmersiveOpen {
            guard intent.beginPresentation(for: request, kind: .appSpace) else { return .abandoned }
            #expect(intent.hasIssuedPresentation, "a room the viewer chooses now could not join this one")
            return await PlayerViewPolicy.openOnceLit(floor: .milliseconds(250), saidNoDimmingAt: { said }, clock: clock,
                                                      isWanted: { intent.isCurrent(request) }, open: {
                intent.willAskForAppSpace()
                asks += 1
                return .opened
            })
        }
        #expect(clock.sleeps == 1 && asks == (filmStops ? 0 : 1) && outcome == (filmStops ? .abandoned : .opened))
        stop()
        #expect(intent.isCurrent(request) == !filmStops, "a stop withdrew a room the system had been asked for")
        intent.settled()
        #expect(intent.canBeWithdrawn)
        // Apple's theater is withdrawn as it was: not once it has been issued.
        var theater = PlayerEnvironmentAutoOpenIntent()
        let id = try #require(theater.requestID)
        #expect(theater.canBeWithdrawn)
        let begun = theater.beginPresentation(for: id, kind: .nativeTheater)
        #expect(begun && !theater.canBeWithdrawn)
    }

    @Test func revealingTheAlreadyExpandedPlayerKeepsTheSavedRoomSelection() async throws {
        let database = try DatabaseManager(inMemoryNamed: "room-expand-\(UUID())")
        try await database.migrate()
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("room-\(UUID())")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("room.hdr")
        try Data("hdr".utf8).write(to: file)
        let asset = EnvironmentAsset(id: "expanded-room", name: "Evening Room", sourceType: .imported, assetPath: file.path)
        try await database.saveEnvironmentAsset(asset)
        let catalog = EnvironmentCatalogManager(database: database, environmentsDirectory: folder)
        let app = AppState(database: database, environmentCatalogManager: catalog)
        try #require(await app.activateEnvironmentAsset(asset))
        app.immersiveSpaceDidAppear(.hdriSkybox)
        let outcome = await PlayerAppleTheaterPreflight.leaveRoomAboveExpandedPlayer(
            isCurrent: { true }, isExpectedRoomOpen: { app.activeEnvironment == .hdriSkybox }, leaveRoom: {
                guard app.beginImmersiveTransition() else { return false }
                app.stageImmersiveDismiss(reason: .switchingEnvironment)
                app.completeImmersiveDismissIfStillPending()
                return true
            })
        #expect(outcome == .dismissed)
        #expect(!app.isImmersiveSpaceOpen && !app.isImmersiveTransitionInFlight && app.activeEnvironment == nil)
        #expect(app.selectedEnvironmentAsset?.id == asset.id)
        #expect(try await database.getSetting(key: SettingsKeys.preferredEnvironment) == asset.id)
        #expect(try await database.getSetting(key: SettingsKeys.activeEnvironmentSelectionCleared) == nil)
        #expect(try await database.fetchActiveEnvironmentAsset()?.id == asset.id)
        #expect(FileManager.default.fileExists(atPath: file.path))
    }
}

@MainActor
private final class HeldImmersiveReply {
    private var continuation: CheckedContinuation<ImmersiveOpenOutcome, Never>?
    private var earlyResult: ImmersiveOpenOutcome?

    func wait() async -> ImmersiveOpenOutcome {
        if let earlyResult { return earlyResult }
        return await withCheckedContinuation { continuation = $0 }
    }

    func requireEntry() async throws {
        let deadline = ContinuousClock.now + .seconds(2)
        while continuation == nil, ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(5))
        }
        try #require(continuation != nil)
    }

    func release(_ outcome: ImmersiveOpenOutcome) {
        if let continuation {
            self.continuation = nil
            continuation.resume(returning: outcome)
        } else {
            earlyResult = outcome
        }
    }
}

/// Stands still until something sleeps on it, then stands at the end of that sleep.
private final class HandClock: Clock, @unchecked Sendable {
    private(set) var now = ContinuousClock.now
    private(set) var sleeps = 0
    /// Told the moment at which the sleep will end.
    var whileAsleep: (@Sendable (ContinuousClock.Instant) async -> Void)?
    /// How much later than asked the next sleep ends, as in an app that stood still.
    var lateOnce = Duration.zero
    var minimumResolution: Duration { .zero }

    func sleep(until deadline: ContinuousClock.Instant, tolerance: Duration?) async throws {
        sleeps += 1
        let wakes = deadline + lateOnce
        lateOnce = .zero
        await whileAsleep?(wakes)
        now = wakes
        try Task.checkCancellation()
    }
}

private final class LightLog {
    var values: [Double] = []
    /// Values on the way, neither the start nor the end.
    var between: Int { values.count { $0 > 0.02 && $0 < 0.98 } }
}

@MainActor @Observable private final class LightSwitch { var isDark = true }

private struct LightProbe: ViewModifier, Animatable {
    var level: Double
    let log: LightLog
    nonisolated var animatableData: Double {
        get { level }
        set { level = newValue }
    }

    func body(content: Content) -> some View {
        let _ = log.values.append(level)
        content.opacity(1 - level / 2)
    }
}

private struct LightFadeStage: View {
    let room: LightSwitch
    let light, plain, content: LightLog

    var body: some View {
        let level: Double = room.isDark ? 1 : 0
        VStack {
            Color.red.modifier(LightProbe(level: level, log: content))
                .keepingItsLightFade { $0.modifier(LightProbe(level: level, log: light)) }
            Color.red.modifier(LightProbe(level: level, log: plain))
                .animation(.easeInOut(duration: 0.50), value: room.isDark)
        }
        .transaction { VPInterfaceMotion.reduced.constrain(&$0, system: true) }
    }
}
