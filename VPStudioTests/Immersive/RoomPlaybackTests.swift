#if os(visionOS)
import AVFoundation
import CoreGraphics
import CoreVideo
import simd
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Watching inside a room: the room owns the sound, the hidden window gets
/// out of the way, and the playback bar sits in front of the seat.
@Suite("Room playback")
@MainActor
struct RoomPlaybackTests {
    // MARK: Sound

    @Test func roomSoundIsAnchoredToTheRoomSceneAndReturnsToTheWindow() {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }

        manager.setRoomScene("room-1")
        #expect(policies.isEmpty, "A scene alone, before the room is entered, changes nothing")
        manager.enterImmersiveMode()
        manager.exitImmersiveMode()
        #expect(policies == [.room(sceneID: "room-1"), .standard])
    }

    @Test func aSceneThatConnectsLateMovesTheSoundThere() {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }

        manager.enterImmersiveMode()
        manager.setRoomScene("room-1")
        manager.setRoomScene("room-1")
        #expect(policies == [.room(sceneID: "room-1")])
    }

    @Test func onlyTheRoomThatRegisteredASceneCanReleaseIt() {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }
        manager.enterImmersiveMode()
        manager.setRoomScene("old")
        manager.setRoomScene("new")
        // The replaced room disappears after its successor appeared.
        manager.releaseRoomScene("old")
        #expect(manager.roomSceneID == "new")
        manager.releaseRoomScene("new")
        #expect(manager.roomSceneID == nil)
        manager.leaveRoom()
        #expect(policies == [.room(sceneID: "old"), .room(sceneID: "new"), .standard])
    }

    @Test func leavingTheRoomForgetsItsSceneButCinemaPreviewKeepsIt() {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }
        manager.enterImmersiveMode()
        manager.setRoomScene("cinema")
        // Cinema's preview steps out of immersive sound inside the same space.
        manager.exitImmersiveMode()
        manager.enterImmersiveMode()
        #expect(policies.last == .room(sceneID: "cinema"))
        // The space closed: the next room must not anchor sound to its dead scene.
        manager.leaveRoom()
        #expect(manager.roomSceneID == nil)
        manager.enterImmersiveMode()
        #expect(policies.last == .standard, "Wait for the next scene instead of reusing a dead room")
    }

    @Test func aClosedSpaceTakesItsSceneWithItEvenWhenTheRoomNeverReleasedIt() {
        let appState = IsolatedAppState.make()
        // A scene registered without entering immersive sound changes nothing audible.
        appState.spatialAudioManager.setRoomScene("dead-room")
        let appearance = appState.immersiveSpaceDidAppear(.customEnvironment)
        #expect(appState.retireImmersiveSpace(appearance: appearance, now: 100))
        #expect(appState.spatialAudioManager.roomSceneID == nil)
    }

    @Test func aRoomThatDisappearedBeforeItsLookupRanRegistersNoScene() async {
        let manager = SpatialAudioManager { _ in }
        let lookups = LookupCount()
        // The task can't start before this synchronous code yields: it is
        // cancelled first, as a room's .task is by its onDisappear.
        let lookup = Task { await manager.attachConnectedRoomScene { lookups.value += 1; return "gone" } }
        lookup.cancel()
        #expect(await lookup.value == nil)
        #expect(lookups.value == 0 && manager.roomSceneID == nil)
    }

    @Test func roomSceneLookupRetriesUntilTheSceneConnects() async {
        var policies: [AudioSessionPlaybackPolicy] = []
        let manager = SpatialAudioManager { policies.append($0) }
        manager.enterImmersiveMode()
        var lookups = 0
        let id = await manager.attachConnectedRoomScene {
            lookups += 1
            return lookups < 3 ? nil : "late-room"
        }
        #expect(id == "late-room" && lookups == 3)
        #expect(policies == [.room(sceneID: "late-room")])

        var fallback: [AudioSessionPlaybackPolicy] = []
        let registry = PlayerSoundStageRegistry()
        let unavailable = SpatialAudioManager(soundStages: registry) { fallback.append($0) }
        unavailable.enterImmersiveMode()
        #expect(fallback.isEmpty)
        let missing = await unavailable.attachConnectedRoomScene { nil }
        #expect(missing == nil)
        #expect(fallback == [.immersive] && registry.stage == .front)
    }

    // MARK: Frames

    private func frame(_ width: Int, _ height: Int) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        #expect(CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess)
        return try #require(buffer)
    }

    /// What a publisher prepared for its renderer (written on the mirror thread).
    private final class PreparedPictures: @unchecked Sendable {
        private let lock = NSLock()
        private var pictures: [CVPixelBuffer] = []
        func append(_ picture: CVPixelBuffer) { lock.withLock { pictures.append(picture) } }
        var all: [CVPixelBuffer] { lock.withLock { pictures } }
    }

    private func blueOfFirstPixel(in picture: CVPixelBuffer, column: Int) -> UInt8? {
        CVPixelBufferLockBaseAddress(picture, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(picture, .readOnly) }
        guard let base = CVPixelBufferGetBaseAddress(picture) else { return nil }
        return base.assumingMemoryBound(to: UInt8.self)[column * 4]
    }

    /// Swap Eyes while paused starts a new screen renderer for the new eye
    /// order, and no new picture arrives. Before its screen takes pictures
    /// the renderer refuses them: the paused picture must be offered again,
    /// with its views swapped, not once and then never (a black screen).
    @Test func aPausedPackedPictureIsOfferedAgainWithTheOtherEyeFirst() async throws {
        let width = 64, height = 16
        let picture = try frame(width, height)
        CVPixelBufferLockBaseAddress(picture, [])
        let base = try #require(CVPixelBufferGetBaseAddress(picture)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(picture)
        for row in 0..<height {
            for column in 0..<width {
                let pixel = base + row * rowBytes + column * 4
                pixel[0] = column < width / 2 ? 0x20 : 0xE0 // left view dark, right view bright
                pixel[1] = 0x40; pixel[2] = 0x40; pixel[3] = 0xFF
            }
        }
        CVPixelBufferUnlockBaseAddress(picture, [])
        let paused = HeldFrameStepPicture()
        paused.picture = picture // the one picture a paused session shows
        let publisher = RoomFramePublisher()
        // An unattached renderer is never ready, like a new screen's renderer.
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: .init(.sideBySide, isHalf: false, rightEyeFirst: true))
        let prepared = PreparedPictures()
        publisher.observePublishedSources { prepared.append($0) }
        let mirror = RoomNativeMirror(source: AVSampleBufferVideoRenderer(), publisher: publisher, held: paused)
        defer { mirror.stop(); publisher.end() }
        let deadline = ContinuousClock.now + .seconds(3)
        while prepared.all.count < 3, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
        #expect(prepared.all.count >= 3, "the paused picture was offered \(prepared.all.count) time(s)")
        let first = try #require(prepared.all.first)
        #expect(blueOfFirstPixel(in: first, column: 0) == 0xE0, "the right view comes first after the swap")
        #expect(blueOfFirstPixel(in: first, column: width / 2) == 0x20)
        #expect(!publisher.hasPublishedFrame)
    }

    @Test func aMirrorTickPastItsStopCheckCannotReachTheNextRoomsRenderer() throws {
        let publisher = RoomFramePublisher()
        let picture = try frame(320, 180)
        let first = publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: nil)
        // detach() then start(): the old mirror's tick already read a picture.
        publisher.end()
        let second = publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: nil)
        #expect(first != second)
        publisher.publish(picture, time: .zero, applyingRotation: true, generation: first)
        #expect(!publisher.hasPublishedFrame && publisher.droppedFrames == 0,
                "A picture read for the old renderer is never offered to the new one")
        // The new room's own mirror is served (an unattached renderer may refuse it).
        publisher.publish(picture, time: .zero, applyingRotation: true, generation: second)
        #expect(publisher.hasPublishedFrame || publisher.droppedFrames == 1)
        // Ending the room retires its generation too.
        publisher.end()
        publisher.publish(picture, time: .zero, generation: second)
        #expect(!publisher.hasPublishedFrame && publisher.droppedFrames == 0)
        #expect(publisher.generation != second)
    }

    @Test func framesCanBePushedFromTheMirrorThreadWhileTheMainThreadStopsTheRoom() async throws {
        let publisher = RoomFramePublisher()
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: nil)
        let pictures = try (0..<40).map { _ in try frame(320, 180) }
        let box = UncheckedPictures(pictures)
        await Task.detached {
            for (index, picture) in box.pictures.enumerated() {
                publisher.publish(picture, time: CMTime(value: CMTimeValue(index), timescale: 24), applyingRotation: true)
            }
        }.value
        // An unattached renderer may refuse data: every frame is accounted for.
        #expect(publisher.hasPublishedFrame || publisher.droppedFrames == 40)
        publisher.end()
        #expect(!publisher.hasPublishedFrame && publisher.droppedFrames == 0)
        publisher.publish(pictures[0], time: .zero)
        #expect(!publisher.hasPublishedFrame && publisher.droppedFrames == 0, "A stopped room takes no frames")
    }

    /// Estimated depth makes a fresh left-first pair. While a packed title's
    /// eye order (here Swap Eyes' right-first side by side) is still installed
    /// on the surface, a generated pair is refused, never tagged or swapped
    /// with that order. Once the layout is cleared the same pair is offered.
    @Test func aGeneratedDepthPairNeverInheritsASwappedLayout() throws {
        let publisher = RoomFramePublisher()
        let pair = try frame(640, 180)
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: .init(.sideBySide, rightEyeFirst: true))
        publisher.publish(pair, time: .zero, generatedStereo: true)
        #expect(!publisher.hasPublishedFrame && publisher.droppedFrames == 0,
                "A generated pair is not offered under a swapped packed layout")
        publisher.setPacking(nil)
        publisher.publish(pair, time: .zero, generatedStereo: true)
        // An unattached renderer may refuse it: the pair was still offered.
        #expect(publisher.hasPublishedFrame || publisher.droppedFrames == 1)
        publisher.end()
    }

    @Test func aNewSurfaceStartsUprightUntilTheSourceSaysOtherwise() {
        let publisher = RoomFramePublisher()
        publisher.setRotation(90)
        publisher.setPacking(.init(.sideBySide, rightEyeFirst: true))
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: .init(.overUnder))
        #expect(publisher.rotation == 0, "A new surface starts upright until the source says otherwise")
        publisher.setRotation(270)
        publisher.end()
        #expect(publisher.rotation == 0)
    }

    @Test func mirrorTimingsSummariseEachIntervalAndStartAgain() {
        var stats = RoomMirrorStats()
        let start: UInt64 = 1_000_000_000
        var summary: String?
        // 90 Hz ticks for five seconds, one late tick, a picture every fourth tick.
        for index in 0...450 {
            let tick = start + UInt64(index) * 11_111_111
            let late: Double = index == 200 ? 1.0 / 30.0 : 0
            let timestamp: Double = Double(index) / 90.0 + late
            summary = stats.record(tickStart: tick, end: tick + 500_000, linkTimestamp: timestamp,
                                   linkDuration: 1.0 / 90, mirrored: index % 4 == 0) ?? summary
        }
        let text = try? #require(summary)
        #expect(text?.contains("ticks/s=90.") == true)
        #expect(text?.contains("frames/s=22.") == true)
        #expect(text?.contains("late=1") == true)
        #expect(text?.contains("avgTick=500us") == true)
        #expect(stats.ticks < 5, "The next interval starts from zero")
    }

    /// `frames/s` counts a picture the room refused as if it had been shown.
    @Test func theRoomsLineSaysHowManyPicturesItRefused() {
        var stats = RoomMirrorStats(refusedBefore: 3), asked = 0, second: UInt64 = 0
        func line(total: Int?) -> String? {
            var said: String?
            repeat {
                second += 1
                said = stats.record(tickStart: second * 1_000_000_000, end: second * 1_000_000_000, linkTimestamp: Double(second),
                                    linkDuration: 1, mirrored: true, refused: { asked += 1; return total }())
            } while said == nil && second < 100
            return said
        }
        #expect(line(total: 5)?.hasSuffix("refused=2") == true, "what was refused before this mirror is not its own")
        #expect(asked == 1, "the total is read only when a line is due, not at every refresh")
        #expect(line(total: 5)?.hasSuffix("refused=0") == true)
        #expect(line(total: 1)?.hasSuffix("refused=1") == true, "a new screen counts from nothing")
        #expect(line(total: nil)?.contains("refused") == false, "the main thread's line has no room")
    }

    @Test func aRunningMirrorReportsWhatItsScreenRefused() async throws {
        let paused = HeldFrameStepPicture()
        paused.picture = try frame(64, 16)
        let publisher = RoomFramePublisher()
        // A renderer without a screen takes nothing; the picture is offered again and again.
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: nil)
        let lines = MirrorLines()
        let mirror = RoomNativeMirror(source: AVSampleBufferVideoRenderer(), publisher: publisher, held: paused) { lines.append($0) }
        defer { mirror.stop(); publisher.end() }
        let deadline = ContinuousClock.now + .seconds(15)
        while !lines.all.contains(where: { $0.contains("refused=") }), ContinuousClock.now < deadline {
            try await Task.sleep(for: .milliseconds(20))
        }
        #expect(lines.all.filter { $0.hasPrefix("display ") && $0.hasSuffix(" Hz room opened") }.count == 1, "\(lines.all)")
        let line = try #require(lines.all.first { $0.contains("refused=") })
        let refused = try #require(line.components(separatedBy: "refused=").last.flatMap { Int($0) })
        #expect(refused >= 3 && refused <= publisher.droppedFrames, "\(line)")
        #expect(!publisher.hasPublishedFrame)
    }

    // MARK: Room screen

    /// Void's exported Screen mesh: a 3.4 × 1.9125 m plane in its local XZ plane.
    private let blenderScreen = SIMD3<Float>(3.4, 0, 1.9125)

    @Test func theDockedPictureFillsABlenderScreenEdgeToEdge() {
        let face = ImmersiveVideoDock.screenFace(extents: blenderScreen)
        #expect(face == SIMD2(3.4, 1.9125), "The y extent of an XZ plane is zero; its height is z")
        // AVKit fits the video in a 2.4:1 region of this width.
        func videoWidth(_ aspect: Float) -> Float {
            let region = ImmersiveVideoDock.regionWidth(width: face.x, height: face.y, aspect: aspect)
            return aspect <= 2.4 ? region / 2.4 * aspect : region
        }
        func videoHeight(_ aspect: Float) -> Float { videoWidth(aspect) / aspect }
        let wide: Float = 16.0 / 9.0, scope: Float = 2.39, classic: Float = 4.0 / 3.0, ultra: Float = 3
        let fullWidth: Float = 3.4, fullHeight: Float = 1.9125
        let wideWidth = videoWidth(wide), wideHeight = videoHeight(wide)
        #expect(abs(wideWidth - fullWidth) < 0.001)
        #expect(abs(wideHeight - fullHeight) < 0.001)
        // Scope and 4:3 letterbox and pillarbox inside the screen.
        let scopeWidth = videoWidth(scope), scopeHeight = videoHeight(scope)
        #expect(abs(scopeWidth - fullWidth) < 0.001)
        #expect(scopeHeight < fullHeight)
        let classicWidth = videoWidth(classic), classicHeight = videoHeight(classic)
        #expect(abs(classicHeight - fullHeight) < 0.001)
        #expect(classicWidth < fullWidth)
        let ultraWidth = videoWidth(ultra), ultraHeight = videoHeight(ultra)
        #expect(abs(ultraWidth - fullWidth) < 0.001)
        #expect(ultraHeight <= fullHeight)
        // The old height of zero gave a 2.4:1 region only 3.4 m wide: 74% width.
        let oldFraction: Float = (fullWidth / 2.4 * wide) / fullWidth
        #expect(abs(oldFraction - 0.74) < 0.01)
        let unknown = ImmersiveVideoDock.regionWidth(width: 6, height: 3.375, aspect: nil)
        let enclosing: Float = 3.375 * 2.4
        #expect(unknown == enclosing)
    }

    @Test func theRoomPictureIsFittedUprightAndFacesTheSeat() throws {
        // The Blender plane after the Z-up root turn: width along x, height up.
        let center = SIMD3<Float>(0, 1.5, -3.885)
        let fill = try #require(RoomScreenPicture.placement(center: center, halfWidth: [1.7, 0, 0],
            halfHeight: [0, -0.95625, 0] /* local +z points down here */, eye: [0, 1.6, 0], aspect: 16 / 9))
        let fillWidthError: Float = abs(fill.size.x - 3.4), fillHeightError: Float = abs(fill.size.y - 1.9125)
        #expect(fillWidthError < 0.001)
        #expect(fillHeightError < 0.001)
        #expect(fill.orientation.act([0, 1, 0]).y > 0.999, "Upright even when the mesh's axis points down")
        #expect(fill.orientation.act([0, 0, 1]).z > 0.999, "Faces the seat")
        #expect(fill.orientation.act([1, 0, 0]).x > 0.999, "Not mirrored")
        let lift: Float = fill.center.z - center.z
        #expect(lift > 0)
        #expect(lift < 0.01)

        let scope = try #require(RoomScreenPicture.placement(center: center, halfWidth: [1.7, 0, 0],
            halfHeight: [0, 0.95625, 0], eye: [0, 1.6, 0], aspect: 2.39))
        let scopeHeight: Float = 3.4 / 2.39
        let scopeWidthError: Float = abs(scope.size.x - 3.4), scopeHeightError: Float = abs(scope.size.y - scopeHeight)
        #expect(scopeWidthError < 0.001)
        #expect(scopeHeightError < 0.001)
        let square = try #require(RoomScreenPicture.placement(center: center, halfWidth: [1.7, 0, 0],
            halfHeight: [0, 0.95625, 0], eye: [0, 1.6, 0], aspect: 1))
        let squareWidthError: Float = abs(square.size.x - 1.9125), squareHeightError: Float = abs(square.size.y - 1.9125)
        #expect(squareWidthError < 0.001)
        #expect(squareHeightError < 0.001)
    }

    @Test func aScreenSeenFromBehindItsMeshFrontIsTurnedToTheViewer() throws {
        // The mesh's own +x runs to the viewer's left (its normal points away).
        let placement = try #require(RoomScreenPicture.placement(center: [0, 1.5, -4], halfWidth: [-1.7, 0, 0],
            halfHeight: [0, 0.95, 0], eye: [0, 1.6, 0], aspect: nil))
        #expect(placement.orientation.act([0, 0, 1]).z > 0.999)
        #expect(placement.orientation.act([1, 0, 0]).x > 0.999)
        #expect(RoomScreenPicture.placement(center: .zero, halfWidth: .zero, halfHeight: [0, 1, 0],
                                            eye: [0, 1.6, 0], aspect: nil) == nil)
        #expect(RoomScreenPicture.aspect(videoSize: 0, 1080) == nil)
    }

    // MARK: Lifecycle

    @Test func aTitleEndingInARoomWithNothingNextLeavesTheRoom() {
        typealias Policy = PlayerCinemaEnvironmentPolicy
        #expect(Policy.leavesRoomAtEnd(hasEnded: true, hasPlayedOnce: true, roomShowsMovie: true,
                                       offersNext: false, isClosing: false))
        // Up Next keeps the viewer in the room.
        #expect(!Policy.leavesRoomAtEnd(hasEnded: true, hasPlayedOnce: true, roomShowsMovie: true,
                                        offersNext: true, isClosing: false))
        #expect(!Policy.leavesRoomAtEnd(hasEnded: false, hasPlayedOnce: true, roomShowsMovie: true,
                                        offersNext: false, isClosing: false))
        // The window already shows the movie, or the player is closing anyway.
        #expect(!Policy.leavesRoomAtEnd(hasEnded: true, hasPlayedOnce: true, roomShowsMovie: false,
                                        offersNext: false, isClosing: false))
        #expect(!Policy.leavesRoomAtEnd(hasEnded: true, hasPlayedOnce: true, roomShowsMovie: true,
                                        offersNext: false, isClosing: true))
        #expect(!Policy.leavesRoomAtEnd(hasEnded: true, hasPlayedOnce: false, roomShowsMovie: true,
                                        offersNext: false, isClosing: false))
    }

    @Test func upNextKeepsTheRoomWhileItsPromptIsStillBeingPrepared() {
        typealias Policy = PlayerCinemaEnvironmentPolicy
        // Countdown asked for; the saved autoplay setting is still being read.
        let preparing = Policy.offersNextAtEnd(isShowingPrompt: false, isResolving: false, didRequestNext: true,
                                               didCancelNext: false, isPreparingPrompt: true)
        #expect(preparing)
        #expect(!Policy.leavesRoomAtEnd(hasEnded: true, hasPlayedOnce: true, roomShowsMovie: true,
                                        offersNext: preparing, isClosing: false))
        #expect(Policy.offersNextAtEnd(isShowingPrompt: true, isResolving: false, didRequestNext: true,
                                       didCancelNext: false, isPreparingPrompt: false))
        #expect(Policy.offersNextAtEnd(isShowingPrompt: false, isResolving: true, didRequestNext: false,
                                       didCancelNext: false, isPreparingPrompt: false))
        // Dismissed, or nothing next after all: the room may close.
        #expect(!Policy.offersNextAtEnd(isShowingPrompt: false, isResolving: false, didRequestNext: true,
                                        didCancelNext: true, isPreparingPrompt: true))
        #expect(!Policy.offersNextAtEnd(isShowingPrompt: false, isResolving: false, didRequestNext: true,
                                        didCancelNext: false, isPreparingPrompt: false))
    }

    @Test func aRoomTheSystemClosedJustBeforeBackgroundingIsRestored() {
        let appState = IsolatedAppState.make()
        appState.notePlayerWindowActivity(isActive: true, now: 90)
        appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        appState.immersiveSpaceDidDisappear(now: 100)
        // Doffing: the window stops being active with the room.
        appState.notePlayerWindowActivity(isActive: false, now: 100.4)
        #expect(appState.adoptSystemDismissalAsSuspension(now: 104))
        #expect(appState.suspendedImmersiveEnvironment == .cinemaEnvironment)
        #expect(appState.consumeSuspendedImmersiveRestoreRequest())
        #expect(!appState.adoptSystemDismissalAsSuspension(now: 105), "Adopted once")
    }

    @Test func aCrownExitStaysClosedWhenTheAppBackgroundsSecondsLater() {
        // Pressing the Crown closes the room but leaves the window in front.
        let crown = IsolatedAppState.make()
        crown.notePlayerWindowActivity(isActive: true, now: 90)
        crown.immersiveSpaceDidAppear(.customEnvironment)
        crown.immersiveSpaceDidDisappear(now: 100)
        crown.notePlayerWindowActivity(isActive: false, now: 106)
        #expect(!crown.adoptSystemDismissalAsSuspension(now: 106.5))
        #expect(!crown.consumeSuspendedImmersiveRestoreRequest())

        // Backgrounding already under way when the room closed.
        let leaving = IsolatedAppState.make()
        leaving.immersiveSpaceDidAppear(.customEnvironment)
        leaving.notePlayerWindowActivity(isActive: false, now: 99.8)
        leaving.immersiveSpaceDidDisappear(now: 100)
        #expect(leaving.adoptSystemDismissalAsSuspension(now: 100.6))
        #expect(leaving.suspendedImmersiveEnvironment == .customEnvironment)

        // The windows came back to the front in between: that's a new departure.
        let returned = IsolatedAppState.make()
        returned.immersiveSpaceDidAppear(.hdriSkybox)
        returned.notePlayerWindowActivity(isActive: false, now: 99.8)
        returned.immersiveSpaceDidDisappear(now: 100)
        returned.notePlayerWindowActivity(isActive: true, now: 100.2)
        returned.notePlayerWindowActivity(isActive: false, now: 104)
        #expect(!returned.adoptSystemDismissalAsSuspension(now: 104.3))

        // The .background handler with no inactive phase seen first: the
        // background itself counts as the departure.
        let direct = IsolatedAppState.make()
        direct.immersiveSpaceDidAppear(.hdriSkybox)
        direct.immersiveSpaceDidDisappear(now: 100)
        #expect(direct.adoptSystemDismissalAsSuspension(now: 101))
        #expect(!RoomLifecyclePolicy.adoptsSystemDismissal(dismissedAt: 100, windowLeftActiveAt: 105, now: 105))
    }

    @Test func aReplacedRoomsLateDisappearanceLeavesTheNewRoomAlone() {
        let appState = IsolatedAppState.make()
        let old = appState.immersiveSpaceDidAppear(.customEnvironment)
        // The next room appeared before the old one's onDisappear ran.
        let new = appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        #expect(!appState.retireImmersiveSpace(appearance: old, now: 100))
        #expect(appState.isImmersiveSpaceOpen && appState.activeEnvironment == .cinemaEnvironment)
        #expect(appState.systemDismissedImmersive == nil, "Not recorded as a system dismissal")
        #expect(appState.retireImmersiveSpace(appearance: new, now: 101))
        #expect(!appState.isImmersiveSpaceOpen && appState.activeEnvironment == nil)
        #expect(!appState.retireImmersiveSpace(appearance: nil, now: 102))
    }

    /// A switch: the app closes the old room, settles it and asks for the next. The old room's own onDisappear
    /// comes late, before the next one has appeared. The opening goes on, no second one can start beside it,
    /// and the next room opens and closes as ever. The last case is the usual order, where it settles the close.
    @Test(arguments: [ImmersiveOpenOutcome.opened, .systemFailure])
    func aLateDisappearanceDoesNotEndTheNextRoomsOpening(outcome: ImmersiveOpenOutcome) async throws {
        let appState = IsolatedAppState.make()
        let old = appState.immersiveSpaceDidAppear(.customEnvironment)
        try #require(appState.beginImmersiveTransition())
        appState.stageImmersiveDismiss(reason: .switchingEnvironment)
        appState.completeImmersiveDismissIfStillPending()
        try #require(!appState.isImmersiveSpaceOpen && !appState.isImmersiveTransitionInFlight)

        let result = await appState.performImmersiveOpen {
            #expect(appState.retireImmersiveSpace(appearance: old), "the closed room leaves its sound by this answer")
            #expect(appState.isImmersiveTransitionInFlight, "the old room ended the new one's opening")
            #expect(!appState.beginImmersiveTransition(), "a second transition beside the opening")
            return outcome
        }
        #expect(result == outcome && appState.isImmersiveTransitionInFlight == (outcome == .opened))
        guard outcome == .opened else { return }
        let new = appState.immersiveSpaceDidAppear(.cinemaEnvironment)
        #expect(appState.isImmersiveSpaceOpen && !appState.isImmersiveTransitionInFlight)

        try #require(appState.beginImmersiveTransition())
        appState.stageImmersiveDismiss(reason: .userInitiated)
        #expect(appState.retireImmersiveSpace(appearance: new))
        #expect(!appState.isImmersiveSpaceOpen && !appState.isImmersiveTransitionInFlight && appState.activeEnvironment == nil)
    }

    @Test func aCrownExitLongBeforeBackgroundingStaysClosed() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.customEnvironment)
        appState.immersiveSpaceDidDisappear(now: 100)
        #expect(!appState.adoptSystemDismissalAsSuspension(now: 160))
        #expect(!appState.consumeSuspendedImmersiveRestoreRequest())
    }

    @Test func aRoomTheAppClosedIsNeverTakenForASystemDismissal() {
        let appState = IsolatedAppState.make()
        appState.immersiveSpaceDidAppear(.hdriSkybox)
        #expect(appState.beginImmersiveTransition())
        appState.stageImmersiveDismiss(reason: .userInitiated)
        appState.immersiveSpaceDidDisappear(now: 100)
        #expect(appState.systemDismissedImmersive == nil)
        #expect(!appState.adoptSystemDismissalAsSuspension(now: 101))
        // Reopening forgets an older system dismissal.
        appState.immersiveSpaceDidAppear(.hdriSkybox)
        appState.immersiveSpaceDidDisappear(now: 200)
        appState.immersiveSpaceDidAppear(.hdriSkybox)
        #expect(!appState.adoptSystemDismissalAsSuspension(now: 201))
    }

    @Test func resetClosesAnyRoomStillOpenUnlessAClosingIsUnderWay() {
        #expect(RoomLifecyclePolicy.dismissesRoomForReset(isSpaceOpen: true, isTransitionInFlight: false))
        #expect(!RoomLifecyclePolicy.dismissesRoomForReset(isSpaceOpen: true, isTransitionInFlight: true))
        #expect(!RoomLifecyclePolicy.dismissesRoomForReset(isSpaceOpen: false, isTransitionInFlight: false))
        #expect(RoomLifecyclePolicy.isSystemDismissal(appStagedDismiss: false, transitionInFlight: false))
        #expect(!RoomLifecyclePolicy.isSystemDismissal(appStagedDismiss: true, transitionInFlight: false))
    }

    @Test func anImportedPanoramaRoomFitsThePictureInsteadOfStretchingIt() {
        let screen = ScreenSizePreset.cinema
        func close(_ a: SIMD2<Float>, _ b: SIMD2<Float>) -> Bool { abs(a.x - b.x) < 0.001 && abs(a.y - b.y) < 0.001 }
        #expect(close(screen.pictureSize(aspect: 16 / 9), [10, 5.625]))
        #expect(close(screen.pictureSize(aspect: 4 / 3), [7.5, 5.625]), "4:3 pillarboxes")
        #expect(close(screen.pictureSize(aspect: 2.39), [10, 10 / 2.39]), "Scope letterboxes")
        #expect(close(screen.pictureSize(aspect: nil), [10, 5.625]), "Unknown fills the frame")
        for preset in ScreenSizePreset.allCases {
            let fitted = preset.pictureSize(aspect: 2.39)
            #expect(abs(fitted.x / fitted.y - 2.39) < 0.001)
            #expect(fitted.x <= preset.width + 0.001 && fitted.y <= preset.height + 0.001)
        }
    }

    // MARK: Window

    @Test func aPlayerWhoseSessionResetClearedCanStillGiveTheWindowBarBack() {
        // Reset All Data clears the session before the player view goes; its
        // onDisappear may still clear `hidesPlayerWindowForRoom`.
        #expect(PlayerViewStatePolicy.canMutateSharedPlayerState(activeSessionID: nil, playerSessionID: UUID()))
        #expect(!PlayerViewStatePolicy.canMutateSharedPlayerState(activeSessionID: UUID(), playerSessionID: UUID()))
    }

    @Test func theWindowChromeHidesOnlyWhileTheRoomShowsTheMovie() {
        #expect(PlayerCinemaEnvironmentPolicy.hidesWindowChrome(suppressesWindow: true, isClosing: false))
        #expect(!PlayerCinemaEnvironmentPolicy.hidesWindowChrome(suppressesWindow: true, isClosing: true))
        #expect(!PlayerCinemaEnvironmentPolicy.hidesWindowChrome(suppressesWindow: false, isClosing: false))
        // A failure gives the window back.
        #expect(!PlayerCinemaEnvironmentPolicy.shouldSuppressWindowedPresentation(activeEnvironment: .customEnvironment,
            isImmersiveSpaceOpen: true, activeEngine: .ksPlayer, hasAVPlayer: false, playbackState: .failed,
            roomShowsPicture: true))
    }

    // MARK: Playback bar

    private func facesEye(_ pose: RoomControlsPlacement.Pose, eye: SIMD3<Float>) -> Bool {
        let front = pose.orientation.act(SIMD3<Float>(0, 0, 1))
        return simd_dot(front, simd_normalize(eye - pose.position)) > 0.999
    }

    @Test func theBarSitsInFrontOfTheSeatTowardTheScreenAndBelowThePicture() {
        let eye = SIMD3<Float>(0.2, 1.2, 0.5)
        // A screen off to the right and far away, as in a cabin corner.
        let center = SIMD3<Float>(6.2, 2.4, -7.5), bottom: Float = 1.4
        let pose = RoomControlsPlacement.pose(eye: eye, headForward: [0, 0, -1], screenCenter: center, screenBottomY: bottom)
        let offset = pose.position - eye
        let flat = SIMD3<Float>(offset.x, 0, offset.z)
        let toward = simd_normalize(SIMD3<Float>(center.x - eye.x, 0, center.z - eye.z))
        let reachError: Float = abs(simd_length(offset) - RoomControlsPlacement.distance)
        #expect(reachError < 0.001)
        #expect(simd_dot(simd_normalize(flat), toward) > 0.999)
        // The picture's lower edge is above the horizon: the bar keeps its usual glance.
        #expect(abs(pose.elevation - RoomControlsPlacement.preferredElevation) < 0.0001)
        #expect(facesEye(pose, eye: eye))
        // Rows stay level: the bar's right edge is horizontal.
        #expect(abs(pose.orientation.act(SIMD3<Float>(1, 0, 0)).y) < 0.001)
    }

    @Test func aLowBigPictureKeepsTheBarBelowItsLowerEdge() {
        let eye = SIMD3<Float>(0, 1.2, 0)
        // A near, tall screen whose lower edge is 25° below the eyes.
        let reach: Float = 3
        let tilt: Float = 25 * Float.pi / 180
        let bottom: Float = eye.y - reach * tan(tilt)
        let pose = RoomControlsPlacement.pose(eye: eye, headForward: [0, 0, -1],
                                              screenCenter: [0, 1.5, -reach], screenBottomY: bottom)
        let bottomElevation: Float = atan2(bottom - eye.y, reach)
        let highestAllowed: Float = bottomElevation - RoomControlsPlacement.pictureClearance + 0.0001
        #expect(pose.elevation <= highestAllowed)
        // Never below a comfortable glance, even for a picture reaching the floor.
        let floor = RoomControlsPlacement.pose(eye: eye, headForward: [0, 0, -1],
                                               screenCenter: [0, 1, -1.5], screenBottomY: 0)
        #expect(abs(floor.elevation - RoomControlsPlacement.lowestElevation) < 0.0001)
    }

    @Test func withoutTrackingTheBarUsesAStandingViewerAndTheirFront() {
        let pose = RoomControlsPlacement.pose(eye: nil, headForward: [0, 0, -1])
        let eye = RoomControlsPlacement.fallbackEye
        let offset = pose.position - eye
        let sideways: Float = abs(offset.x)
        #expect(offset.z < -0.8)
        #expect(sideways < 0.001)
        #expect(offset.y < -0.2)
        #expect(facesEye(pose, eye: eye))
        #expect(pose.scale == RoomControlsPlacement.scale)
    }

    @Test func aScreenStraightOverheadFallsBackToTheHeadDirection() {
        let eye = SIMD3<Float>(0, 1.6, 0)
        let pose = RoomControlsPlacement.pose(eye: eye, headForward: [1, 0, 0], screenCenter: [0.01, 5, 0], screenBottomY: 4)
        let drift: Float = abs(pose.position.z)
        #expect(pose.position.x > 0.8)
        #expect(drift < 0.001)
        let bad = RoomControlsPlacement.pose(eye: SIMD3(.nan, 1, 0), headForward: [0, 0, 0])
        #expect(bad.position.x.isFinite)
        #expect(bad.position.z < 0)
    }

    private func renderDeck(width: CGFloat, size: DynamicTypeSize = .large, name: String) throws -> UIImage {
        let engine = VPPlayerEngine()
        engine.currentTitle = "Room QA"
        engine.currentTime = 754
        engine.duration = 5_400
        engine.playbackState = .playing
        let renderer = ImageRenderer(content: ImmersivePlayerControlsView(showsScreenSizeControl: false,
            usesWideCinemaDeck: width > 600)
            .environment(engine)
            .environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark)
            .frame(width: width)
            .background(Color(white: 0.11)))
        renderer.scale = 2
        let image = try #require(renderer.uiImage)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_BAR_OUTPUT"] {
            try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
        }
        return image
    }

    @Test func theWideRoomDeckIsOneCompactControlRow() throws {
        let wide = try renderDeck(width: 760, name: "room-bar-wide")
        let narrow = try renderDeck(width: 520, name: "room-bar-narrow")
        let largest = try renderDeck(width: 760, size: .accessibility5, name: "room-bar-wide-largest")
        #expect(wide.size.width == 760 && narrow.size.width == 520)
        // Transport and room actions share one row only when they fit.
        #expect(wide.size.height + 50 < narrow.size.height)
        #expect(largest.size.height >= wide.size.height)
    }

    @Test func theBarIsAComfortableSizeAtItsDistance() {
        let pose = RoomControlsPlacement.pose(eye: nil, headForward: [0, 0, -1])
        let distance = simd_length(pose.position - RoomControlsPlacement.fallbackEye)
        // The 760-point wide deck at about 1360 points per metre.
        let unscaledWidth: Float = 760.0 / 1360.0
        let width: Float = unscaledWidth * pose.scale
        let halfAngle: Float = atan(width / 2 / distance)
        let degrees: Float = halfAngle * 360 / Float.pi
        #expect(degrees > 20)
        #expect(degrees < 32)
    }
}

@MainActor private final class LookupCount { var value = 0 }

private struct UncheckedPictures: @unchecked Sendable {
    let pictures: [CVPixelBuffer]
    init(_ pictures: [CVPixelBuffer]) { self.pictures = pictures }
}
/// Collects the mirror's lines from its own thread.
private final class MirrorLines: @unchecked Sendable {
    private let lock = NSLock()
    private var lines: [String] = []
    var all: [String] { lock.withLock { lines } }
    func append(_ line: String) { lock.withLock { lines.append(line) } }
}
#endif
