import Foundation
import AVFoundation
import AVKit
import CoreVideo
import CoreImage
import SwiftUI
import Testing
@testable import VPStudio

@Suite("On-demand native movie session", .serialized)
struct NativeMediaVODSessionTests {
    typealias Session = NativeMediaVODSession

    #if os(visionOS)
    @MainActor @Test func mountedExpandedAVKitBackwardSeekMustRetainSourcePixels() async throws {
        for (resource, audioLanguage, mounted) in [
            ("NativeMediaClosedHEVCClock", "en", false),
            ("NativeMediaClosedHEVCAC3Clock", "fr", false),
            ("NativeMediaClosedHEVCAC3Clock", "en", true)
        ] {
            try await assertMountedPausedSeek(resource: resource, audioLanguage: audioLanguage, mounted: mounted, reattachesItem: false)
        }
    }

    @MainActor @Test func reattachedAVKitItemRetainsPausedSeekPixelsAndExperience() async throws {
        for target in [44.75, 76.75] {
            try await assertMountedPausedSeek(resource: "NativeMediaClosedHEVCAC3Clock", audioLanguage: "en",
                mounted: true, reattachesItem: true, target: target)
        }
    }

    @MainActor private func assertMountedPausedSeek(resource: String, audioLanguage: String, mounted: Bool,
        reattachesItem: Bool, target: TimeInterval = 44.75) async throws {
        func stage(_ value: String) {
            print("NATIVE_LIFETIME stage=\(value) resource=\(resource) audio=\(audioLanguage) mounted=\(mounted) reattach=\(reattachesItem) target=\(target)")
        }
        stage("reference.begin")
        let referenceFixture = try await Task.detached { try NativeMediaLoopbackServerTests.remuxedFixtureResources(resource: resource) }.value
        let reference = try await NativeMediaLoopbackServerTests.referenceFrames(referenceFixture.resources,
            timeRange: CMTimeRange(start: CMTime(seconds: floor(target) - 1, preferredTimescale: 1_000), duration: CMTime(seconds: 3, preferredTimescale: 1_000)),
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        stage("reference.complete")
        let fixture = try await makeFixture(resource: resource)
        stage("prepare.begin")
        defer { fixture.origin.stop(); fixture.session.stop() }
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: fixture.stream, remuxMatroska: true, makePlayer: silentFixturePlayer)
        let preparedOwner = (prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession
        do {
            stage("prepare.complete")
            let player = try #require(prepared.avPlayer), item = try #require(player.currentItem)
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: [audioLanguage], preferredMediaCharacteristics: nil), forMediaCharacteristic: .audible)
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .legible)
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            item.add(output)
            defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
            stage("item-ready.begin")
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            stage("item-ready.complete")
            stage("legible.begin")
            let group = try await item.asset.loadMediaSelectionGroup(for: .legible)
            stage("legible.complete")
            player.play()
            stage("surface-ready.begin")
            try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
            stage("surface-ready.complete")
            stage("initial-seek.begin")
            try #require(await player.seek(to: CMTime(seconds: 38.134, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero))
            stage("initial-seek.complete")
            stage("initial-picture.begin")
            _ = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 38.134)
            stage("initial-picture.complete")
            let host = try VODNativePresentationHost(player: player, subtitles: group, usesAppPresentation: mounted)
            do {
                stage("expand.begin")
                try #require(await host.expand(player: player), "The real mounted AVKit experience must expand")
                stage("expand.complete")
                traceNativeTransport(player, phase: "expanded.begin")
                let deadline = ContinuousClock.now + .seconds(45)
                while player.currentTime().seconds < 74.75 {
                    if ContinuousClock.now >= deadline { traceNativeTransport(player, phase: "expanded.deadline") }
                    try #require(ContinuousClock.now < deadline, "Expanded controlled playback stopped progressing")
                    let time = player.currentTime()
                    if output.hasNewPixelBuffer(forItemTime: time) { _ = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) }
                    try await Task.sleep(for: .milliseconds(50))
                }
                stage("sustained.complete")
                player.pause()
                stage("audible.begin")
                let volume = player.volume
                let audio = try await item.asset.loadMediaSelectionGroup(for: .audible)
                let selectedAudio = audio.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0) }
                let selectedSubtitle = group.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0) }
                stage("audible.complete")
                if reattachesItem {
                    stage("original-seek.begin")
                    let original = AVPlayerSeekRequest(player: player, to: target)
                    try #require(await original.wait() == .completed)
                    stage("original-seek.complete")
                    try await Task.sleep(for: .milliseconds(300))
                }
                // Match the production user-seek API while the renderer remains
                // mounted and expanded, rather than testing an output-only player.
                stage("paused-seek.begin")
                let seek = AVPlayerSeekRequest(player: player, to: target, refreshesPausedRendering: true)
                try #require(await seek.wait() == .completed)
                stage("paused-seek.complete")
                try await Task.sleep(for: reattachesItem ? .seconds(3) : .milliseconds(300))
                #expect(host.isExpanded && player.currentItem === item)
                #expect(player.volume == volume && player.rate == 0)
                #expect(audio.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0) } == selectedAudio)
                #expect(group.flatMap { item.currentMediaSelection.selectedMediaOption(in: $0) } == selectedSubtitle)
                stage("paused-picture.begin")
                let before = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: target - 0.01)
                stage("paused-picture.complete")
                if let buffer = output.copyPixelBuffer(forItemTime: player.currentTime(), itemTimeForDisplay: nil),
                   let picture = CIContext().createCGImage(CIImage(cvPixelBuffer: buffer), from: CIImage(cvPixelBuffer: buffer).extent),
                   let jpeg = FrameCaptureService.encodeJPEG(picture),
                   let cache = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first {
                    let name = "qa-native-mount-control-" + UUID().uuidString + ".jpg"
                    try jpeg.write(to: cache.appendingPathComponent(name), options: .atomic)
                    print("NATIVE_MOUNT_PIXELS file=\(name) reattach=\(reattachesItem) resource=\(resource) time=\(player.currentTime().seconds)")
                }
                #expect(reference.contains { $0.hash == before.hash }, "Expanded paused seek must match actual source pixels")
                if !reference.contains(where: { $0.hash == before.hash }), let owner = (item as? NativeMediaVODPlayerItem)?.nativeMediaSession {
                    let initialization = try await owner.resource(.initialization(track: 0))
                    let fragment = try await owner.resource(.segment(track: 0, sequence: 22))
                    let cache = try #require(FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first)
                    let name = "qa-native-unit-segment-" + UUID().uuidString + ".mp4"
                    try (initialization + fragment).write(to: cache.appendingPathComponent(name), options: .atomic)
                    print("NATIVE_HEVC_AC3_FAILED_RESOURCE file=\(name) bytes=\(initialization.count + fragment.count)")
                }
                stage("collapse.begin")
                await host.collapse()
                stage("collapse.complete")
                try await Task.sleep(for: .milliseconds(300))
                stage("returned-picture.begin")
                let after = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: target - 0.01)
                stage("returned-picture.complete")
                #expect(reference.contains { $0.hash == after.hash }, "Mounted return must retain actual source pixels")
                #expect(player.rate == 0 && abs(player.currentTime().seconds - target) < 0.002)
                print("NATIVE_HEVC_AC3_MOUNTED reattach=\(reattachesItem) resource=\(resource) audio=\(audioLanguage) appPresentation=\(mounted) before=\(before.time) beforeMatches=\(reference.filter { $0.hash == before.hash }.map(\.time)) after=\(after.time) afterMatches=\(reference.filter { $0.hash == after.hash }.map(\.time))")
                stage("close.begin")
                await host.close()
                stage("close.complete")
            } catch {
                stage("failure.before-close")
                traceNativeTransport(player, phase: "mounted.failure")
                preparedOwner?.stop()
                player.pause()
                await host.close()
                stage("failure.after-close")
                throw error
            }
            stage("discard.begin")
            await AVPlayerEngine.discardPreparedSession(prepared)
            stage("discard.complete")
        } catch {
            await drainFailedNativeSession(prepared, owner: preparedOwner)
            throw error
        }
    }
    #endif

    @MainActor @Test(arguments: ["none", "relay", "relayAndStyle"], [false, true])
    func pausedBackwardHEVCAC3BoundarySeekKeepsIndependentSourcePixels(ownership: String, sustained: Bool) async throws {
        func stage(_ value: String) { print("NATIVE_LIFETIME stage=\(value) ownership=\(ownership) sustained=\(sustained)") }
        stage("backward.reference.begin")
        let resource = "NativeMediaClosedHEVCAC3Clock"
        let referenceFixture = try await Task.detached { try NativeMediaLoopbackServerTests.remuxedFixtureResources(resource: resource) }.value
        let reference = try await NativeMediaLoopbackServerTests.referenceFrames(referenceFixture.resources,
            timeRange: CMTimeRange(start: CMTime(seconds: 43, preferredTimescale: 1_000), duration: CMTime(seconds: 3, preferredTimescale: 1_000)),
            pixelFormat: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        stage("backward.reference.complete")
        let fixture = try await makeFixture(resource: resource)
        stage("backward.prepare.begin")
        defer { fixture.origin.stop(); fixture.session.stop() }
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: fixture.stream, remuxMatroska: true, makePlayer: silentFixturePlayer)
        let preparedOwner = (prepared.avPlayer?.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession
        do {
            stage("backward.prepare.complete")
            let player = try #require(prepared.avPlayer), item = try #require(player.currentItem)
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .audible)
            player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .legible)
            var group: AVMediaSelectionGroup?
            let relay: NativeEmbeddedCaptionRelay? = ownership == "none" ? nil : NativeEmbeddedCaptionRelay(item: item, selection: {
                guard let group, let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
                return AnyHashable(selected)
            }, clearNativeCaption: {
                guard let group, let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return false }
                NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(preservingMediaSelection: true,
                    isAutomatic: item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group),
                    clear: { item.select(nil, in: group) }, restoreExplicit: { item.select(selected, in: group) },
                    restoreAutomatic: { item.selectMediaOptionAutomatically(in: group) })
                return true
            }, onText: { _ in })
            relay?.renderInApp(true)
            defer { relay?.detach() }
            let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange])
            item.add(output)
            defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
            stage("backward.item-ready.begin")
            try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
            stage("backward.item-ready.complete")
            stage("backward.legible.begin")
            group = try await item.asset.loadMediaSelectionGroup(for: .legible)
            stage("backward.legible.complete")
            relay?.renderInApp(false)
            player.play()
            try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
            stage("backward.initial-seek.begin")
            try #require(await player.seek(to: CMTime(seconds: sustained ? 38.134 : 74.134, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero))
            stage("backward.initial-seek.complete")
            traceNativeTransport(player, phase: "backward.initial-seek.complete")
            if sustained {
                let deadline = ContinuousClock.now + .seconds(45)
                while player.currentTime().seconds < 74.134 {
                    if ContinuousClock.now >= deadline { traceNativeTransport(player, phase: "backward.deadline") }
                    try #require(ContinuousClock.now < deadline, "Controlled sustained playback stopped progressing")
                    let time = player.currentTime()
                    if output.hasNewPixelBuffer(forItemTime: time) { _ = output.copyPixelBuffer(forItemTime: time, itemTimeForDisplay: nil) }
                    try await Task.sleep(for: .milliseconds(50))
                }
            }
            stage("backward.initial-picture.begin")
            _ = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: 74.134)
            stage("backward.initial-picture.complete")
            player.pause()
            let target = 44.134
            stage("backward.paused-seek.begin")
            try #require(await player.seek(to: CMTime(seconds: target, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero))
            stage("backward.paused-seek.complete")
            let before = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: target - 0.01)
            #expect(reference.contains { $0.hash == before.hash }, "Paused backward seek must decode actual source pixels before return")
            relay?.renderInApp(true)
            if ownership == "relayAndStyle", let mask = NativeEmbeddedCaptionPolicy.nativeWebVTTMaskRule() { item.textStyleRules = [mask] }
            try await Task.sleep(for: .milliseconds(200))
            let after = try await NativeMediaLoopbackServerTests().nativePicture(player: player, output: output, after: target - 0.01)
            #expect(reference.contains { $0.hash == after.hash }, "Caption ownership return must retain actual source pixels")
            #expect(player.rate == 0 && abs(player.currentTime().seconds - target) < 0.002)
            print("NATIVE_HEVC_AC3_BACKWARD ownership=\(ownership) sustained=\(sustained) before=\(before.time) beforeMatches=\(reference.filter { $0.hash == before.hash }.map(\.time)) after=\(after.time) afterMatches=\(reference.filter { $0.hash == after.hash }.map(\.time))")
            stage("backward.discard.begin")
            await AVPlayerEngine.discardPreparedSession(prepared)
            stage("backward.discard.complete")
        } catch {
            await drainFailedNativeSession(prepared, owner: preparedOwner)
            throw error
        }
    }

    @MainActor private func traceNativeTransport(_ player: AVPlayer, phase: String) {
        let item = player.currentItem
        let owner = (item as? NativeMediaVODPlayerItem)?.nativeMediaSession
        let ranges = item?.loadedTimeRanges.map { "\($0.timeRangeValue.start.seconds)+\($0.timeRangeValue.duration.seconds)" } ?? []
        print("NATIVE_LIFETIME transport phase=\(phase) time=\(player.currentTime().seconds) rate=\(player.rate) status=\(player.timeControlStatus.rawValue) waiting=\(player.reasonForWaitingToPlay?.rawValue ?? "none") item=\(item?.status.rawValue ?? -1) errorCode=\((item?.error as NSError?)?.code ?? 0) bufferEmpty=\(item?.isPlaybackBufferEmpty ?? false) likelyToKeepUp=\(item?.isPlaybackLikelyToKeepUp ?? false) ranges=\(ranges) ownerJobs=\(owner?.snapshot.activeJobs ?? -1) ownerStopped=\(owner?.snapshot.stopped ?? false)")
    }

    @MainActor private func drainFailedNativeSession(_ prepared: PreparedPlaybackSession, owner: NativeMediaVODSession?) async {
        print("NATIVE_LIFETIME stage=failure.owner-drain.begin")
        // A scope's output/player defers may already have detached the item.
        // Drain the captured actual prepared owner, not the fixture's separate session.
        owner?.stop()
        await AVPlayerEngine.discardPreparedSession(prepared)
        await owner?.shutdown()
        if let owner {
            #expect(owner.snapshot.stopped && owner.snapshot.activeJobs == 0 && owner.snapshot.cacheBytes == 0)
        }
        print("NATIVE_LIFETIME stage=failure.owner-drain.complete")
    }

    @MainActor @Test func failedPreparedOwnerIsDrainedAfterItsItemWasDetached() async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: fixture.stream, remuxMatroska: true, makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer)
        let owner = try #require((player.currentItem as? NativeMediaVODPlayerItem)?.nativeMediaSession)
        player.replaceCurrentItem(with: nil)
        await drainFailedNativeSession(prepared, owner: owner)
        #expect(player.currentItem == nil && player.rate == 0)
        #expect(owner.snapshot.sourceCacheBytes == 0)
        await #expect(throws: Session.Failure.stopped) { _ = try await owner.resource(.initialization(track: 0)) }
    }

    @Test func coldStartupPreflightWarmsOnlyTheRequestedNeighborhood() async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        _ = try await fixture.session.start(preparingSourceTime: 8.5)
        #expect(fixture.session.snapshot.generations == 2)
        let before = fixture.origin.responseBodyByteCount
        for sequence in [8, 9] {
            _ = try await fixture.session.resource(.segment(track: 0, sequence: sequence))
            _ = try await fixture.session.resource(.segment(track: 1, sequence: sequence))
        }
        #expect(fixture.origin.responseBodyByteCount == before)
        _ = try await fixture.session.resource(.segment(track: 0, sequence: 0))
        #expect(fixture.session.snapshot.generations == 3)
        await fixture.session.shutdown()
    }

    /// x265 writes open groups by default. They are handed over as they are; `NativeMediaVODPlan` checks where each begins.
    @Test func indexedHEVCWithOpenGroupsIsHandedOver() async throws {
        let fixture = try await makeFixture(resource: "NativeMediaProducer")
        defer { fixture.origin.stop(); fixture.session.stop() }
        _ = try await fixture.session.start(preparingSourceTime: 8.5)
        let master = String(decoding: try await fixture.session.resource(.master), as: UTF8.self)
        #expect(master.contains("hvc1.1.") && !master.contains("avc1"), "\(master)")
        let video = try await fixture.session.resource(.segment(track: 0, sequence: 8))
        let timing = try NativeFragmentTiming(fragment: video)
        #expect(timing.sequenceNumber == 9 && timing.sampleCount > 0)
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.stopped && fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.sourceCacheBytes == 0)
    }

    @Test func startupJustBeforeEndValidatesTheLastIntervalButEndItselfCannotResume() async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        await #expect(throws: PlayerSourcePositionMismatch(requested: 12.021, duration: 12.021)) {
            _ = try await fixture.session.start(preparingSourceTime: 12.021)
        }
        #expect(fixture.session.transportSnapshot == nil && fixture.session.snapshot.generations == 0)
        _ = try await fixture.session.start(preparingSourceTime: 11.9)
        #expect(fixture.session.snapshot.generations == 1)
        let before = fixture.origin.responseBodyByteCount
        for track: Int32 in [0, 1, 2] {
            _ = try await fixture.session.resource(.segment(track: track, sequence: 11))
        }
        #expect(fixture.origin.responseBodyByteCount == before)
        await fixture.session.shutdown()
    }

    @Test func cancellingStartupPreflightInterruptsItsActualSourceWorker() async throws {
        let gate = VODReadGate(), fixture = try await makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        gate.arm()
        let preparation = Task { try await fixture.session.start(preparingSourceTime: 8.5) }
        for _ in 0..<200 where !gate.waiting { try await Task.sleep(for: .milliseconds(10)) }
        try #require(gate.waiting)
        preparation.cancel()
        await #expect(throws: (any Error).self) { try await preparation.value }
        await fixture.session.shutdown()
        #expect(gate.cancelled && fixture.session.snapshot.stopped && fixture.session.snapshot.activeJobs == 0)
    }

    @Test(arguments: [-1.0, Double.nan, Double.infinity, 20.0])
    func invalidStartupSourceTimesDoNotPublishAnEndpoint(time: Double) async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        if time == 20 {
            // A place the film doesn't have says so, with both times.
            await #expect(throws: PlayerSourcePositionMismatch(requested: 20, duration: 12.021)) {
                try await fixture.session.start(preparingSourceTime: time)
            }
        } else {
            await #expect(throws: NativeMediaVODPlan.Failure.invalidTiming) {
                try await fixture.session.start(preparingSourceTime: time)
            }
        }
        #expect(fixture.session.transportSnapshot == nil && fixture.session.snapshot.generations == 0)
        await fixture.session.shutdown()
    }

    @MainActor @Test(arguments: ["default", "nv12", "bgra"], [false, true])
    func coldHEVCResumeAndItsPausedRepeatMustMatchIndependentSourcePixels(format: String, ownsCaptions: Bool) async throws {
        let resource = "NativeMediaClosedHEVCClock"
        let referenceFixture = try await Task.detached { try NativeMediaLoopbackServerTests.remuxedFixtureResources(resource: resource) }.value
        let reference = try await NativeMediaLoopbackServerTests.referenceFrames(referenceFixture.resources,
            timeRange: CMTimeRange(start: CMTime(seconds: 34, preferredTimescale: 1_000), duration: CMTime(seconds: 3, preferredTimescale: 1_000)),
            pixelFormat: format == "bgra" ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange)
        let fixture = try await makeFixture(resource: resource)
        defer { fixture.origin.stop(); fixture.session.stop() }
        let prepared = try await AVPlayerEngine(resolveStream: { $0 }).prepare(stream: fixture.stream, remuxMatroska: true, makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer), item = try #require(player.currentItem)
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .audible)
        player.setMediaSelectionCriteria(AVPlayerMediaSelectionCriteria(preferredLanguages: ["en"], preferredMediaCharacteristics: nil), forMediaCharacteristic: .legible)
        var subtitleGroup: AVMediaSelectionGroup?, clears = 0, selectionChanges = 0
        let relay: NativeEmbeddedCaptionRelay? = ownsCaptions ? NativeEmbeddedCaptionRelay(item: item, selection: {
            guard let group = subtitleGroup, let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return nil }
            return AnyHashable(selected)
        }, clearNativeCaption: {
            guard let group = subtitleGroup, let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return false }
            clears += 1
            NativeEmbeddedCaptionPolicy.clearRetainedNativeCue(preservingMediaSelection: item is NativeMediaVODPlayerItem,
                isAutomatic: item.currentMediaSelection.mediaSelectionCriteriaCanBeAppliedAutomatically(to: group),
                clear: { selectionChanges += 1; item.select(nil, in: group) },
                restoreExplicit: { selectionChanges += 1; item.select(selected, in: group) },
                restoreAutomatic: { selectionChanges += 1; item.selectMediaOptionAutomatically(in: group) })
            return true
        }, onText: { _ in }) : nil
        // Apple's captions first: only what they showed has to be cleared.
        relay?.renderInApp(false)
        defer { relay?.detach() }
        let attributes: [String: Any]? = format == "default" ? nil : [kCVPixelBufferPixelFormatTypeKey as String:
            format == "bgra" ? kCVPixelFormatType_32BGRA : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange]
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: attributes)
        item.add(output)
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
        subtitleGroup = try await item.asset.loadMediaSelectionGroup(for: .legible)
        relay?.renderInApp(true)
        let target = 35.28
        let seek = AVPlayerSeekRequest(player: player, to: target)
        player.play()
        try await AVPlayerEngine.waitUntilReady(player: player, isMountedSurfaceReady: { true }, timeout: 18, onState: { _, _ in })
        #expect(await seek.wait() == .completed)
        if ownsCaptions {
            let deadline = ContinuousClock.now + .seconds(1)
            while clears == 0, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(20)) }
            #expect(clears > 0)
        }
        let helper = NativeMediaLoopbackServerTests()
        let first = try await helper.nativePicture(player: player, output: output, after: target)
        let firstMatches = reference.filter { $0.hash == first.hash }.map { $0.time - referenceFixture.shift }
        #expect(firstMatches.contains { abs($0 - first.time) <= 1 / 24.0 })
        player.pause()
        try #require(await player.seek(to: CMTime(seconds: target, preferredTimescale: 1_000), toleranceBefore: .zero, toleranceAfter: .zero))
        let paused = try await helper.nativePicture(player: player, output: output, after: target - 0.01)
        let pausedMatches = reference.filter { $0.hash == paused.hash }.map { $0.time - referenceFixture.shift }
        #expect(pausedMatches.contains { abs($0 - paused.time) <= 1 / 24.0 })
        #expect(player.rate == 0 && abs(player.currentTime().seconds - target) < 0.002)
        #expect(selectionChanges == 0)
        print("NATIVE_VOD_COLD_HEVC format=\(format) captions=\(ownsCaptions) clearRequests=\(clears) selectionChanges=\(selectionChanges) first=\(first.time) firstReferenceMatches=\(firstMatches) paused=\(paused.time) pausedReferenceMatches=\(pausedMatches) referenceFrames=\(reference.count)")
        await AVPlayerEngine.discardPreparedSession(prepared)
    }

    @Test func coldSeekUsesAuthoredIndexAndCachesEveryAudioRenditionWithoutScanningTheMovie() async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        let url = try await fixture.session.start()
        let bootstrapBytes = fixture.origin.responseBodyByteCount
        #expect(bootstrapBytes < fixture.sourceBytes)
        #expect(fixture.session.snapshot.generations == 0)
        let playlist = String(decoding: try await fixture.session.resource(.playlist(track: 0)), as: UTF8.self)
        #expect(playlist.contains("#EXT-X-PLAYLIST-TYPE:VOD") && playlist.contains("#EXT-X-ENDLIST") && playlist.contains("s11.m4s"))
        let video = try await fixture.session.resource(.segment(track: 0, sequence: 8))
        let timing = try NativeFragmentTiming(fragment: video)
        #expect(abs(Double(timing.decodeTime) / 90_000 - 8) < 0.002)
        #expect(timing.sequenceNumber == 9)
        #expect(fixture.session.snapshot.generations == 1)
        let firstBytes = fixture.origin.responseBodyByteCount
        let audio = try await fixture.session.resource(.segment(track: 1, sequence: 8))
        #expect(try NativeFragmentTiming(fragment: audio).sampleCount > 0)
        _ = try await fixture.session.resource(.segment(track: 2, sequence: 8))
        #expect(fixture.origin.responseBodyByteCount == firstBytes && fixture.session.snapshot.generations == 1)
        let caption = String(decoding: try await fixture.session.resource(.subtitle(track: 4, sequence: 8)), as: UTF8.self)
        #expect(caption.contains("Native French cue 3") && !caption.contains("cue 2"))
        _ = try await fixture.session.resource(.segment(track: 0, sequence: 1))
        #expect(fixture.session.snapshot.generations == 2 && fixture.session.snapshot.cacheBytes <= 64 * 1_024 * 1_024)
        let beforeInvalid = fixture.origin.responseBodyByteCount
        await #expect(throws: NativeMediaVODPlan.Failure.resourceUnavailable) { try await fixture.session.resource(.segment(track: 0, sequence: 12)) }
        await #expect(throws: NativeMediaVODPlan.Failure.resourceUnavailable) { try await fixture.session.resource(.segment(track: 3, sequence: 0)) }
        #expect(fixture.origin.responseBodyByteCount == beforeInvalid)
        print("NATIVE_VOD_ON_DEMAND bootstrapBytes=\(bootstrapBytes) sourceBytes=\(fixture.sourceBytes) coldEightSecondBytes=\(firstBytes - bootstrapBytes) sharedAudioGeneration=true backwardGeneration=2")
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.stopped && fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
        await #expect(throws: Session.Failure.stopped) { try await fixture.session.resource(.master) }
        let client = URLSession(configuration: .ephemeral)
        defer { client.invalidateAndCancel() }
        await #expect(throws: (any Error).self) { try await client.data(from: url) }
    }

    @MainActor @Test func realNativeClientDecodesAndSeeksOnDemandWithSourceClockAndLanguagesRetained() async throws {
        // A separately completed reference is only for independent decoded frame
        // matching; the session under test must generate its own lazy resources.
        let referenceFixture = try await Task.detached { try NativeMediaLoopbackServerTests.remuxedFixtureResources() }.value
        let reference = try await NativeMediaLoopbackServerTests.referenceFrames(referenceFixture.resources)
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        let url = try await fixture.session.start(), item = AVPlayerItem(url: url)
        item.preferredForwardBufferDuration = 1
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        item.add(output)
        let captions = VODLegibleTrace(), legible = AVPlayerItemLegibleOutput()
        legible.setDelegate(captions, queue: DispatchQueue(label: "VPStudioTests.vod-captions"))
        item.add(legible)
        let player = silentFixturePlayer(item)
        defer { player.pause(); player.replaceCurrentItem(with: nil); item.remove(output) }
        let deadline = ContinuousClock.now + .seconds(15)
        while item.status == .unknown {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(25))
        }
        try #require(item.status == .readyToPlay, "\(String(describing: item.error))")
        let audio = try #require(try await item.asset.loadMediaSelectionGroup(for: .audible))
        let subtitles = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        #expect(audio.options.count == 2 && subtitles.options.count == 2)
        let french = try #require(subtitles.options.first { $0.extendedLanguageTag == "fr" })
        item.select(french, in: subtitles)
        player.play()
        let helper = NativeMediaLoopbackServerTests()
        let first = try await helper.nativePicture(player: player, output: output, after: 0.5)
        player.pause()
        try #require(await player.seek(to: CMTime(seconds: 8.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero))
        player.play()
        let later = try await helper.nativePicture(player: player, output: output, after: 8.5)
        let matches = reference.filter { $0.hash == later.hash }.map { $0.time - referenceFixture.shift }
        #expect(matches.contains { abs($0 - later.time) <= 1 / 24.0 })
        let captionDeadline = ContinuousClock.now + .seconds(5)
        while !captions.values.contains(where: { $0.contains("Native French cue 3") }), ContinuousClock.now < captionDeadline {
            try await Task.sleep(for: .milliseconds(25))
        }
        #expect(captions.values.contains { $0.contains("Native French cue 3") })
        #expect(player.currentItem === item && item.currentMediaSelection.selectedMediaOption(in: subtitles) == french)
        player.pause()
        try #require(await player.seek(to: CMTime(seconds: 2.5, preferredTimescale: 600), toleranceBefore: .zero, toleranceAfter: .zero))
        #expect(player.rate == 0 && abs(player.currentTime().seconds - 2.5) < 0.05)
        #expect(item.seekableTimeRanges.contains { CMTimeRangeGetEnd($0.timeRangeValue).seconds > 11.9 })
        print("NATIVE_VOD_CLIENT first=\(first.time) sought=\(later.time) sourceMatches=\(matches) nativeDuration=\(item.duration.seconds) pausedBackward=\(player.currentTime().seconds) audio=2 subtitles=2 selected=fr decodedCues=\(captions.values) identityRetained=true generations=\(fixture.session.snapshot.generations)")
        player.replaceCurrentItem(with: nil)
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.activeJobs == 0)
    }

    @Test(arguments: [false, true]) func stoppingPendingSourceReadCancelsAndAwaitsTheActualWorker(cancelRequest: Bool) async throws {
        let gate = VODReadGate()
        let fixture = try await makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        _ = try await fixture.session.start()
        gate.arm()
        let request = Task { try await fixture.session.resource(.segment(track: 0, sequence: 3)) }
        let deadline = ContinuousClock.now + .seconds(5)
        while !gate.waiting {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(10))
        }
        if cancelRequest {
            request.cancel()
            await #expect(throws: (any Error).self) { try await request.value }
            #expect(fixture.session.snapshot.activeJobs == 0)
            _ = try await fixture.session.resource(.segment(track: 0, sequence: 3))
            #expect(fixture.session.snapshot.generations == 1)
        } else { fixture.session.stop() }
        await fixture.session.shutdown()
        await #expect(throws: (any Error).self) { try await request.value }
        #expect(gate.cancelled && fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
        #expect(fixture.session.snapshot.sourceCacheBytes == 0)
    }

    @Test func cacheEvictionIsBoundedAndColdRecreationRetainsTheSameMovieClock() async throws {
        let fixture = try await makeFixture(cacheBytes: 30_000)
        defer { fixture.origin.stop(); fixture.session.stop() }
        _ = try await fixture.session.start()
        let original = try await fixture.session.resource(.segment(track: 0, sequence: 1))
        for sequence in [4, 2, 5, 0] { _ = try await fixture.session.resource(.segment(track: 0, sequence: sequence)); #expect(fixture.session.snapshot.cacheBytes <= 30_000) }
        let again = try await fixture.session.resource(.segment(track: 0, sequence: 1))
        #expect(original == again && fixture.session.snapshot.generations == 6)
        await fixture.session.shutdown()
    }

    @MainActor @Test func actualEnginePreparerOwnsItsLocalCapabilityAndRevokesADiscardedItem() async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        let engine = AVPlayerEngine(resolveStream: { $0 })
        let prepared = try await engine.prepare(stream: fixture.stream, remuxMatroska: true, makePlayer: silentFixturePlayer)
        let player = try #require(prepared.avPlayer), item = try #require(player.currentItem as? NativeMediaVODPlayerItem)
        let asset = try #require(item.asset as? AVURLAsset)
        #expect(asset.url.host == "127.0.0.1" && asset.url.path.hasSuffix("master.m3u8"))
        #expect(asset.url != fixture.stream.streamURL && prepared.streamURL == fixture.stream.streamURL)
        #expect(!item.nativeMediaSession.snapshot.stopped)
        #expect(item.nativeMediaSession.snapshot.generations == 2)
        let original = try #require(AVTextStyleRule(textMarkupAttributes: [kCMTextMarkupAttribute_RelativeFontSize as String: 125]))
        item.textStyleRules = [original]
        let presentation = NativeApplePlayerPresentation(), empty = AnyView(Color.clear)
        _ = presentation.embeddedController(player: player, information: .init(title: "Fixture"), overlay: empty, interactiveOverlay: false,
                                             subtitles: empty, tools: empty)
        let mask = try #require(item.textStyleRules?.last?.textMarkupAttributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] as? [NSNumber])
        #expect(mask.map(\.doubleValue) == [0, 0, 0, 0])
        presentation.reset()
        #expect(item.textStyleRules?.count == 1 && item.textStyleRules?.first === original)
        await AVPlayerEngine.discardPreparedSession(prepared)
        #expect(player.currentItem == nil && item.nativeMediaSession.snapshot.stopped && item.nativeMediaSession.snapshot.activeJobs == 0)
    }

    @Test func audioPrerollAndTheFinalNativeFragmentsRetainTheirActualGlobalClocks() async throws {
        let fixture = try await makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        _ = try await fixture.session.start()
        let first = try NativeFragmentTiming(fragment: await fixture.session.resource(.segment(track: 1, sequence: 0)))
        // The source AAC decode primer starts at -21ms and the shared
        // source-to-output shift is +21ms. The primer is kept, not moved.
        #expect(first.decodeTime == 0)
        let playlist = String(decoding: try await fixture.session.resource(.playlist(track: 1)), as: UTF8.self)
        #expect(playlist.contains("#EXTINF:1.021000,"))
        _ = try await fixture.session.resource(.segment(track: 0, sequence: 11))
        let last = try NativeFragmentTiming(fragment: await fixture.session.resource(.segment(track: 1, sequence: 11)))
        #expect(Double(last.decodeTime + last.duration) / 48_000 > 12)
        #expect(Double(last.decodeTime + last.duration) / 48_000 < 12.15)
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.sourceCacheBytes == 0)
    }

    @Test func candidatePolicyUsesReleaseFilenameAndDefersAudioLabelsToActualProbing() {
        let extensionless = "https://93.184.216.34/media"
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h264, audio: .aac, hdr: .sdr, fileName: "movie.H264.mkv")))
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h265, audio: .aac, hdr: .sdr, fileName: "movie.HEVC.MKV")))
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h265, audio: .ac3, fileName: "movie.AC3.mkv")))
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h265, audio: .eac3, fileName: "movie.DDP.mkv")))
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .av1, audio: .aac, fileName: "movie.mkv")))
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .unknown, audio: .unknown, fileName: "movie.mkv")))
        for audio in AudioFormat.allCases {
            #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h265, audio: audio, fileName: "movie.mkv")))
        }
        #expect(Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h265, audio: .aac, hdr: .dolbyVision, fileName: "movie.mkv")))
        #expect(!Session.canAttempt(Fixtures.stream(url: extensionless, codec: .h265, audio: .aac, hdr: .dolbyVision, fileName: "movie.webm")))
        #expect(!Session.canAttempt(Fixtures.stream(url: "https://93.184.216.34/movie.mkv", codec: .h264, audio: .aac, fileName: "movie.mp4")))
        #expect(throws: Session.Failure.cacheLimit) { try Session(maximumCacheBytes: 0) { _ in throw URLError(.badURL) } }
    }

    /// The app copies open-GOP HEVC. `converts` is for the tests of the conversion itself; no piece is then encoded
    /// ahead of its request, so that the encodings can be counted.
    fileprivate func makeFixture(cacheBytes: Int = 64 * 1_024 * 1_024, gate: VODReadGate? = nil,
                             resource: String = "NativeMediaSeekableAVC", converts: Bool = false) async throws -> VODFixture {
        try await Task.detached {
            let bundle = Bundle(for: VODBundleMarker.self)
            let source = try Data(contentsOf: #require(bundle.url(forResource: resource, withExtension: "mkv")))
            let origin = try NativeMediaRangeFixtureServer(media: source)
            do {
                let url = try origin.start()
                let stream = Fixtures.stream(url: url.absoluteString, codec: resource == "NativeMediaSeekableAVC" ? .h264 : .h265,
                    fileName: resource + ".mkv").markingTrustedConfiguredServerURL()
                let session = try Session(maximumCacheBytes: cacheBytes,
                                          memoryHeadroom: { !converts && NativeVideoLookaheadPolicy.hasMemoryHeadroom() },
                                          copiesOpenGOPs: !converts) { pin in
                    let reader = try NativeMediaHTTPRangeReader(stream: stream, chunkBytes: 4_096, representationPin: pin)
                    if let gate { return VODGatedReader(reader: reader, gate: gate) }
                    return reader
                }
                return VODFixture(origin: origin, session: session, stream: stream, sourceBytes: source.count)
            } catch { origin.stop(); throw error }
        }.value
    }
}

@Suite("Native actual conversion cost", .serialized)
struct NativeMediaGenerationCostTests {
    @Test func convertedStartupEncodesEntryPointsOnceAndDefersLookaheadUntilRequested() async throws {
        let fixture = try await NativeMediaVODSessionTests().makeFixture(resource: "NativeMediaOpenGOPHEVCClock", converts: true)
        defer { fixture.origin.stop(); fixture.session.stop() }
        do {
            _ = try await fixture.session.start(preparingSourceTime: 35.25)
            let state = fixture.session.snapshot
            print("NATIVE_COST startup encodes=\(state.videoEncodingAttempts) requiredIntervals=1")
            #expect(state.videoEncodingAttempts == 1, "Prepare the actual resume interval without encoding the unrequested beginning or lookahead")
            for resource in [NativeMediaVODSession.Resource.master, .playlist(track: 0), .playlist(track: 1), .playlist(track: 2)] {
                let text = String(decoding: try await fixture.session.resource(resource), as: UTF8.self)
                #expect(text.contains("#EXT-X-START:TIME-OFFSET=35.250000,PRECISE=YES\n"))
                #expect(text.components(separatedBy: "#EXT-X-START:").count == 2)
            }
            _ = try await fixture.session.resource(.segment(track: 0, sequence: 17))
            #expect(fixture.session.snapshot.videoEncodingAttempts == 1, "The actual resume bytes must already be cached")
            for sequence in [0, 17] {
                _ = try await fixture.session.resource(.segment(track: 0, sequence: sequence))
            }
            #expect(fixture.session.snapshot.videoEncodingAttempts == 2, "Encode the beginning only on its explicit request, then reuse both intervals")
            for (ordinal, sequence) in [1, 18].enumerated() {
                let bytes = try await fixture.session.resource(.segment(track: 0, sequence: sequence))
                let timing = try NativeFragmentTiming(fragment: bytes)
                #expect(timing.sampleCount == 48 && timing.sequenceNumber == UInt32(sequence + 1))
                #expect(fixture.session.snapshot.videoEncodingAttempts == 3 + ordinal,
                        "Deferred lookahead must still be generated and validated on its real request")
            }
            await fixture.session.shutdown()
            #expect(fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
        } catch { await fixture.session.shutdown(); throw error }
    }

    @Test func convertedWarmStartupDoesNotEncodeTheNextIntervalBeforeFirstPlay() async throws {
        let fixture = try await NativeMediaVODSessionTests().makeFixture(resource: "NativeMediaOpenGOPHEVCClock", converts: true)
        defer { fixture.origin.stop(); fixture.session.stop() }
        do {
            _ = try await fixture.session.start(preparingSourceTime: 0)
            #expect(fixture.session.snapshot.videoEncodingAttempts == 1)
            let master = String(decoding: try await fixture.session.resource(.master), as: UTF8.self)
            #expect(!master.contains("#EXT-X-START:"))
            let first = try await fixture.session.resource(.segment(track: 0, sequence: 0))
            #expect(try NativeFragmentTiming(fragment: first).sampleCount == 48)
            #expect(fixture.session.snapshot.videoEncodingAttempts == 1)
            _ = try await fixture.session.resource(.segment(track: 0, sequence: 1))
            #expect(fixture.session.snapshot.videoEncodingAttempts == 2)
            await fixture.session.shutdown()
            #expect(fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
        } catch { await fixture.session.shutdown(); throw error }
    }

    @Test(arguments: ["HDR10", "HLG"])
    func actualFourKMovieDeliversItsFirstUncachedVideoIntervals(kind: String) async throws {
        let key = "VPSTUDIO_QA_NATIVE_GENERATION_PROFILE", previous = getenv("VPSTUDIO_QA_NATIVE_GENERATION_PROFILE").map { String(cString: $0) }
        setenv(key, "1", 1)
        defer { if let previous { setenv(key, previous, 1) } else { unsetenv(key) } }
        let fixture = try await NativeMediaVODSessionTests().makeFixture(resource: "NativeMedia4K\(kind)OpenGOPClock")
        defer { fixture.origin.stop(); fixture.session.stop() }
        do {
            print("NATIVE_COST kind=\(kind) phase=startup.begin")
            _ = try await fixture.session.start(preparingSourceTime: 0)
            let description = try NativeMediaHLSVideoDescription(initialization: await fixture.session.resource(.initialization(track: 0)))
            #expect(description.width == 3_840 && description.height == 2_160 && description.codec.hasPrefix("hvc1.2."))
            #expect(description.videoRange == (kind == "HDR10" ? "PQ" : "HLG"))
            let first = try NativeFragmentTiming(fragment: await fixture.session.resource(.segment(track: 0, sequence: 0)))
            for sequence in [2, 3] {
                print("NATIVE_COST kind=\(kind) phase=uncached.begin sequence=\(sequence)")
                let bytes = try await fixture.session.resource(.segment(track: 0, sequence: sequence))
                let timing = try NativeFragmentTiming(fragment: bytes)
                #expect(timing.sampleCount == 48 && timing.sequenceNumber == UInt32(sequence + 1))
                // Copied: the first piece is short by the pictures shown before the next key picture, and every later
                // one begins where it ended. A piece made alone may be a millisecond off, within the app's allowance.
                let start = first.decodeTime + first.duration + Int64((sequence - 1) * 2 * 90_000)
                let allowance = Int64(NativeMediaVODPlan.edgeAllowance * 90_000)
                #expect(abs(timing.decodeTime - start) <= allowance)
                #expect(abs(timing.decodeTime + timing.duration - start - 180_000) <= allowance)
                #expect(fixture.session.snapshot.videoEncodingAttempts == 0, "4K HDR must be copied, not re-encoded while it plays")
                print("NATIVE_COST kind=\(kind) phase=uncached.complete sequence=\(sequence) attempts=\(fixture.session.snapshot.videoEncodingAttempts)")
            }
            await fixture.session.shutdown()
            #expect(fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.sourceCacheBytes == 0)
        } catch { await fixture.session.shutdown(); throw error }
    }
}

@Suite("Native real-client segment demand", .serialized)
struct NativeMediaSegmentDemandTests {
    @MainActor @Test(arguments: ["none", "master", "video"])
    func independentVideoDeclarationAvoidsUnpreparedColdSeekPreroll(declaration: String) async throws {
        let fixture = try await NativeMediaVODSessionTests().makeFixture(resource: "NativeMedia4KHDR10OpenGOPClock80")
        let trace = SegmentTrace()
        let server = try NativeMediaLoopbackServer { resource in
            if case .segment(let track, let sequence) = resource, track == 0 {
                trace.record(sequence)
                // Stop at the first video request outside the resume interval and
                // its buffer. This diagnoses client demand, not decoded playback.
                guard SegmentTrace.served.contains(sequence) else { throw NativeMediaVODPlan.Failure.resourceUnavailable }
            }
            let bytes = try await fixture.session.resource(resource)
            switch resource {
            case .master, .playlist:
                let text = String(decoding: bytes, as: UTF8.self)
                if declaration == "video" { return bytes }
                let stripped = text.replacingOccurrences(of: "#EXT-X-INDEPENDENT-SEGMENTS\n", with: "")
                if declaration == "master", resource == .master {
                    return Data(stripped.replacingOccurrences(of: "#EXT-X-VERSION:7\n",
                        with: "#EXT-X-VERSION:7\n#EXT-X-INDEPENDENT-SEGMENTS\n").utf8)
                }
                return Data(stripped.utf8)
            default: return bytes
            }
        }
        defer { server.stop(); fixture.origin.stop(); fixture.session.stop() }
        do {
            _ = try await fixture.session.start(preparingSourceTime: 35.52)
            let item = AVPlayerItem(url: try await server.start())
            item.preferredForwardBufferDuration = 3
            let player = silentFixturePlayer(item)
            defer { player.pause(); player.replaceCurrentItem(with: nil) }
            // Undeclared, the client starts three seconds early. The piece it
            // wants first is refused here, so its item never becomes ready.
            var seek: AVPlayerSeekRequest?
            if declaration != "none" {
                try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 18)
                seek = AVPlayerSeekRequest(player: player, to: 35.52)
                player.automaticallyWaitsToMinimizeStalling = false
                player.playImmediately(atRate: 1)
            }
            let deadline = ContinuousClock.now + .seconds(15)
            while trace.firstUnprepared == nil, ContinuousClock.now < deadline {
                try await Task.sleep(for: .milliseconds(25))
            }
            player.pause()
            let outcome = await seek?.wait(timeout: .seconds(3))
            let firstMiss = try #require(trace.firstUnprepared, "The bounded diagnostic must reach an unprepared video request")
            print("NATIVE_SEGMENT_DEMAND declaration=\(declaration) sequences=\(trace.sequences) firstUnprepared=\(firstMiss) clock=\(player.currentTime().seconds) seek=\(outcome?.rawValue ?? "none")")
            if declaration == "none" {
                #expect(firstMiss < 17 && firstMiss > 1,
                        "The negative control must reproduce earlier unprepared-video demand")
            } else {
                #expect(firstMiss >= 20 && outcome == .completed,
                        "Independent video must let the real client acknowledge the already-prepared resume interval")
                #expect(!trace.sequences.contains { $0 > 1 && $0 < 17 })
            }
            server.stop()
            player.replaceCurrentItem(with: nil)
            await fixture.session.shutdown()
            #expect(fixture.session.snapshot.activeJobs == 0)
        } catch {
            server.stop()
            await fixture.session.shutdown()
            throw error
        }
    }

    private final class SegmentTrace: @unchecked Sendable {
        /// 35.52 s and the three seconds of buffer the item asks for before it is ready end in piece 19.
        static let served: Set<Int> = [0, 1, 17, 18, 19]
        private let lock = NSLock()
        private var values: [Int] = []
        var sequences: [Int] { lock.withLock { values } }
        var firstUnprepared: Int? { sequences.first { !Self.served.contains($0) } }
        func record(_ sequence: Int) { lock.withLock { values.append(sequence) } }
    }
}

@Suite("Native converted-movie audio demand", .serialized)
struct NativeMediaAudioDemandTests {
    @Test(arguments: [Int32(1), Int32(2)])
    func audioPrerollDoesNotConvertVideoThatWasNeverRequested(track: Int32) async throws {
        let fixture = try await NativeMediaVODSessionTests().makeFixture(resource: "NativeMediaOpenGOPHEVCClock", converts: true)
        defer { fixture.origin.stop(); fixture.session.stop() }
        do {
            _ = try await fixture.session.start(preparingSourceTime: 35.25)
            let master = String(decoding: try await fixture.session.resource(.master), as: UTF8.self)
            try #require(master.contains("avc1.") && !master.contains("hvc1."))
            #expect(!master.contains("#EXT-X-INDEPENDENT-SEGMENTS"))
            let videoPlaylist = String(decoding: try await fixture.session.resource(.playlist(track: 0)), as: UTF8.self)
            #expect(videoPlaylist.components(separatedBy: "#EXT-X-INDEPENDENT-SEGMENTS").count == 2)
            for audioTrack: Int32 in [1, 2] {
                let audioPlaylist = String(decoding: try await fixture.session.resource(.playlist(track: audioTrack)), as: UTF8.self)
                #expect(!audioPlaylist.contains("#EXT-X-INDEPENDENT-SEGMENTS"))
            }
            let before = fixture.session.snapshot
            let audio = try await fixture.session.resource(.segment(track: track, sequence: 11))
            let timing = try NativeFragmentTiming(fragment: audio)
            #expect(timing.sampleCount > 0 && timing.sequenceNumber == 12)
            #expect(abs(Double(timing.decodeTime) / 48_000 - 22.083) < 0.05)
            let afterAudio = fixture.session.snapshot
            #expect(afterAudio.generations == before.generations + 1)
            #expect(afterAudio.lastGenerationUptime == before.lastGenerationUptime,
                    "Audio-only progress must not be reported as fresh decoded-video generation")
            let otherTrack: Int32 = track == 1 ? 2 : 1
            let otherAudio = try await fixture.session.resource(.segment(track: otherTrack, sequence: 11))
            #expect(try NativeFragmentTiming(fragment: otherAudio).sampleCount > 0)
            #expect(fixture.session.snapshot.generations == afterAudio.generations)
            let video = try await fixture.session.resource(.segment(track: 0, sequence: 11))
            let videoTiming = try NativeFragmentTiming(fragment: video)
            #expect(fixture.session.snapshot.generations == afterAudio.generations + 1,
                    "An audio request must not pre-convert/cache the unrequested video interval")
            #expect(videoTiming.sampleCount == 48 && abs(Double(videoTiming.decodeTime) / 90_000 - 22.083) < 0.002)
            #expect(fixture.session.snapshot.lastGenerationUptime != afterAudio.lastGenerationUptime)
            await fixture.session.shutdown()
        } catch {
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test func cancelledAudioPrerollDoesNotPublishPartialGroupsOrLeaveReadersAlive() async throws {
        let gate = VODReadGate()
        let fixture = try await NativeMediaVODSessionTests().makeFixture(gate: gate, resource: "NativeMediaOpenGOPHEVCClock")
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        var pending: Task<Data, any Error>?
        do {
            _ = try await fixture.session.start(preparingSourceTime: 35.25)
            let before = fixture.session.snapshot
            gate.arm()
            pending = Task { try await fixture.session.resource(.segment(track: 1, sequence: 11)) }
            let deadline = ContinuousClock.now + .seconds(5)
            while !gate.waiting { try #require(ContinuousClock.now < deadline); try await Task.sleep(for: .milliseconds(5)) }
            pending?.cancel()
            await #expect(throws: (any Error).self) { try await pending?.value }
            #expect(gate.cancelled && fixture.session.snapshot.generations == before.generations)
            #expect(fixture.session.snapshot.lastGenerationUptime == before.lastGenerationUptime)
            await fixture.session.shutdown()
            #expect(fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
            #expect(fixture.session.snapshot.sourceCacheBytes == 0)
        } catch {
            gate.release(); fixture.session.stop(); _ = try? await pending?.value
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test func anAudioRequestStillRejectsUnknownTracksAndInvalidIntervalsWithoutIO() async throws {
        let fixture = try await NativeMediaVODSessionTests().makeFixture(resource: "NativeMediaOpenGOPHEVCClock")
        defer { fixture.origin.stop(); fixture.session.stop() }
        do {
            _ = try await fixture.session.start(preparingSourceTime: 35.25)
            let before = fixture.session.snapshot, bytes = fixture.origin.responseBodyByteCount
            for resource: NativeMediaLoopbackResource in [.segment(track: 3, sequence: 11), .segment(track: 99, sequence: 11),
                                                         .segment(track: 1, sequence: -1), .segment(track: 1, sequence: 40)] {
                await #expect(throws: NativeMediaVODPlan.Failure.resourceUnavailable) { try await fixture.session.resource(resource) }
            }
            #expect(fixture.origin.responseBodyByteCount == bytes && fixture.session.snapshot.generations == before.generations)
            await fixture.session.shutdown()
        } catch {
            await fixture.session.shutdown()
            throw error
        }
    }
}

@Suite("Native ready-response concurrency", .serialized)
struct NativeMediaReadyResponseTests {
    typealias Session = NativeMediaVODSession

    @Test(arguments: [NativeMediaLoopbackResource.master, .playlist(track: 0), .playlist(track: 3),
                      .initialization(track: 0), .segment(track: 0, sequence: 0), .segment(track: 1, sequence: 0),
                      .segment(track: 2, sequence: 0), .subtitle(track: 3, sequence: 0), .subtitle(track: 4, sequence: 0)])
    func readyBytesMustNotQueueBehindAnUnrelatedSourceRead(resource: NativeMediaLoopbackResource) async throws {
        let gate = VODReadGate(), fixture = try await NativeMediaVODSessionTests().makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        var blocked: Task<Data, any Error>?, response: Task<Data, any Error>?
        do {
            _ = try await fixture.session.start()
            _ = try await fixture.session.resource(.segment(track: 0, sequence: 0))
            let expected = try await fixture.session.resource(resource)
            gate.arm()
            blocked = Task { try await fixture.session.resource(.segment(track: 0, sequence: 8)) }
            try await waitUntil { gate.waiting }
            let before = fixture.origin.responseBodyByteCount, probe = VODReadyResponseProbe()
            response = Task { probe.begin(); let value = try await fixture.session.resource(resource); probe.finish(value); return value }
            try await waitUntil { probe.entered }
            let deadline = ContinuousClock.now + .milliseconds(500)
            while probe.value == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(probe.value == expected, "Already-ready bytes must be delivered before releasing the unrelated source-read gate")
            #expect(fixture.origin.responseBodyByteCount == before)
            #expect(fixture.session.snapshot.activeJobs == 1, "A ready response must not consume a source-generation slot")
            gate.release()
            _ = try await blocked?.value
            #expect(try await response?.value == expected)
            await fixture.session.shutdown()
        } catch {
            gate.release(); fixture.session.stop()
            _ = try? await blocked?.value; _ = try? await response?.value
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test func uncachedMediaStillUsesItsOwnedWorkerInsteadOfBorrowingOtherBytes() async throws {
        let gate = VODReadGate(), fixture = try await NativeMediaVODSessionTests().makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        var blocked: Task<Data, any Error>?, missing: Task<Data, any Error>?, ready: Task<Data, any Error>?
        do {
            _ = try await fixture.session.start()
            let expected = try await fixture.session.resource(.segment(track: 0, sequence: 0))
            gate.arm()
            blocked = Task { try await fixture.session.resource(.segment(track: 0, sequence: 8)) }
            try await waitUntil { gate.waiting }
            let missProbe = VODReadyResponseProbe(), hitProbe = VODReadyResponseProbe()
            missing = Task { missProbe.begin(); let value = try await fixture.session.resource(.segment(track: 0, sequence: 9)); missProbe.finish(value); return value }
            ready = Task { hitProbe.begin(); let value = try await fixture.session.resource(.segment(track: 0, sequence: 0)); hitProbe.finish(value); return value }
            try await waitUntil { missProbe.entered && hitProbe.entered }
            let deadline = ContinuousClock.now + .milliseconds(500)
            while hitProbe.value == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(hitProbe.value == expected)
            #expect(missProbe.value == nil && fixture.session.snapshot.generations == 1)
            gate.release()
            _ = try await blocked?.value
            let bytes = try #require(try await missing?.value)
            #expect(abs(Double(try NativeFragmentTiming(fragment: bytes).decodeTime) / 90_000 - 9) < 0.002)
            _ = try await ready?.value
            #expect(fixture.session.snapshot.generations == 3)
            await fixture.session.shutdown()
        } catch {
            gate.release(); fixture.session.stop()
            _ = try? await blocked?.value; _ = try? await missing?.value; _ = try? await ready?.value
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test(arguments: [Int32(3), Int32(4)])
    func freshCaptionsMustNotWaitBehindUnrelatedVideoGeneration(track: Int32) async throws {
        let gate = VODReadGate(), fixture = try await NativeMediaVODSessionTests().makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        var video: Task<Data, any Error>?, caption: Task<Data, any Error>?
        do {
            _ = try await fixture.session.start()
            gate.arm()
            video = Task { try await fixture.session.resource(.segment(track: 0, sequence: 8)) }
            try await waitUntil { gate.waiting }
            let probe = VODReadyResponseProbe()
            caption = Task { probe.begin(); let bytes = try await fixture.session.resource(.subtitle(track: track, sequence: 8)); probe.finish(bytes); return bytes }
            try await waitUntil { probe.entered }
            let deadline = ContinuousClock.now + .milliseconds(500)
            while probe.value == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(probe.value != nil && fixture.session.snapshot.activeJobs == 1,
                    "Fresh timed text must finish on its own reader before the unrelated video read is released")
            #expect(!gate.cancelled && fixture.session.snapshot.generations == 0)
            gate.release()
            _ = try await video?.value
            let text = String(decoding: try #require(try await caption?.value), as: UTF8.self)
            #expect(text.contains(track == 3 ? "Native English cue 3" : "Native French cue 3") && !text.contains("cue 2"))
            await fixture.session.shutdown()
        } catch {
            gate.release(); fixture.session.stop()
            _ = try? await video?.value; _ = try? await caption?.value
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test func cancellingACaptionDoesNotBlockOrCancelAnotherReadersVideo() async throws {
        let gate = VODReadGate(), fixture = try await NativeMediaVODSessionTests().makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        var caption: Task<Data, any Error>?, video: Task<Data, any Error>?
        do {
            _ = try await fixture.session.start()
            gate.arm()
            caption = Task { try await fixture.session.resource(.subtitle(track: 3, sequence: 8)) }
            try await waitUntil { gate.waiting }
            let probe = VODReadyResponseProbe()
            video = Task { probe.begin(); let bytes = try await fixture.session.resource(.segment(track: 0, sequence: 8)); probe.finish(bytes); return bytes }
            try await waitUntil { probe.entered }
            let deadline = ContinuousClock.now + .seconds(2)
            while probe.value == nil, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(5)) }
            #expect(probe.value != nil, "A slow caption reader cannot occupy the video-generation worker")
            try #require(caption != nil)
            caption?.cancel()
            await #expect(throws: (any Error).self) { try await caption?.value }
            let bytes = try #require(try await video?.value)
            #expect(abs(Double(try NativeFragmentTiming(fragment: bytes).decodeTime) / 90_000 - 8) < 0.002)
            #expect(gate.cancelled && !fixture.session.snapshot.stopped)
            #expect(try await fixture.session.resource(.master).isEmpty == false)
            await fixture.session.shutdown()
            #expect(fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.sourceCacheBytes == 0)
        } catch {
            gate.release(); fixture.session.stop()
            _ = try? await caption?.value; _ = try? await video?.value
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test func captionQueueKeepsTheExistingFourJobBoundAndIsDrainedByShutdown() async throws {
        let gate = VODReadGate(), fixture = try await NativeMediaVODSessionTests().makeFixture(gate: gate)
        defer { fixture.origin.stop(); fixture.session.stop(); gate.release() }
        var pending: [Task<Data, any Error>] = []
        do {
            _ = try await fixture.session.start()
            gate.arm()
            pending.append(Task { try await fixture.session.resource(.subtitle(track: 4, sequence: 8)) })
            try await waitUntil { gate.waiting }
            for sequence in [7, 9, 10] {
                pending.append(Task { try await fixture.session.resource(.subtitle(track: 4, sequence: sequence)) })
            }
            try await waitUntil { fixture.session.snapshot.activeJobs == 4 }
            await #expect(throws: Session.Failure.busy) { try await fixture.session.resource(.subtitle(track: 4, sequence: 11)) }
            #expect(try await fixture.session.resource(.master).isEmpty == false)
            await fixture.session.shutdown()
            for task in pending { await #expect(throws: (any Error).self) { try await task.value } }
            #expect(gate.cancelled && fixture.session.snapshot.stopped && fixture.session.snapshot.activeJobs == 0)
            #expect(fixture.session.snapshot.cacheBytes == 0 && fixture.session.snapshot.sourceCacheBytes == 0)
        } catch {
            gate.release(); fixture.session.stop()
            for task in pending { _ = try? await task.value }
            await fixture.session.shutdown()
            throw error
        }
    }

    @Test func privateStartupGenerationsCannotEscapeBeforeThePlanIsAccepted() async throws {
        let gate = VODReadGate(), reference = VODSessionReference()
        let url = try #require(Bundle(for: VODBundleMarker.self).url(forResource: "NativeMediaSeekableAVC", withExtension: "mkv"))
        let pin = NativeMediaFileReader.RepresentationPin()
        let owner = try Session { _ in
            if reference.generations > 0 { gate.arm() }
            return VODGatedReader(reader: try NativeMediaFileReader(url: url, representationPin: pin), gate: gate)
        }
        reference.install(owner)
        defer { owner.stop(); gate.release() }
        let preparation = Task { try await owner.start(preparingSourceTime: 8.5) }
        var response: Task<Data, any Error>?
        do {
            try await waitUntil { gate.waiting }
            try #require(owner.snapshot.generations == 1 && owner.snapshot.cacheBytes > 0)
            let probe = VODReadyResponseProbe()
            response = Task { probe.begin(); let value = try await owner.resource(.segment(track: 0, sequence: 0)); probe.finish(value); return value }
            try await waitUntil { probe.entered }
            try await Task.sleep(for: .milliseconds(50))
            #expect(probe.value == nil, "A private startup cache is not a published movie")
            gate.release()
            _ = try await preparation.value
            #expect(try await response?.value.isEmpty == false)
            await owner.shutdown()
        } catch {
            gate.release(); owner.stop()
            _ = try? await preparation.value; _ = try? await response?.value
            await owner.shutdown()
            throw error
        }
    }

    @Test func cancellationStopAndCallerMutationDoNotBypassResponseOwnership() async throws {
        let fixture = try await NativeMediaVODSessionTests().makeFixture()
        defer { fixture.origin.stop(); fixture.session.stop() }
        _ = try await fixture.session.start()
        let original = try await fixture.session.resource(.master)
        var copy = original
        copy[copy.startIndex] ^= 0xff
        #expect(try await fixture.session.resource(.master) == original)
        let cancelled = Task { withUnsafeCurrentTask { $0?.cancel() }; return try await fixture.session.resource(.master) }
        await #expect(throws: CancellationError.self) { try await cancelled.value }
        #expect(try await fixture.session.resource(.master) == original)
        fixture.session.stop()
        await #expect(throws: Session.Failure.stopped) { try await fixture.session.resource(.master) }
        await fixture.session.shutdown()
        #expect(fixture.session.snapshot.activeJobs == 0 && fixture.session.snapshot.cacheBytes == 0)
    }

    private func waitUntil(_ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now + .seconds(5)
        while !predicate() {
            try #require(ContinuousClock.now < deadline)
            try await Task.sleep(for: .milliseconds(5))
        }
    }
}

fileprivate struct VODFixture: Sendable { let origin: NativeMediaRangeFixtureServer; let session: NativeMediaVODSession; let stream: StreamInfo; let sourceBytes: Int }
private final class VODReadyResponseProbe: @unchecked Sendable {
    private let lock = NSLock()
    private var hasEntered = false
    private var bytes: Data?
    var entered: Bool { lock.withLock { hasEntered } }
    var value: Data? { lock.withLock { bytes } }
    func begin() { lock.withLock { hasEntered = true } }
    func finish(_ value: Data) { lock.withLock { bytes = value } }
}
private final class VODSessionReference: @unchecked Sendable {
    private let lock = NSLock()
    private weak var session: NativeMediaVODSession?
    var generations: Int { lock.withLock { session?.snapshot.generations ?? 0 } }
    func install(_ value: NativeMediaVODSession) { lock.withLock { session = value } }
}
private final class VODBundleMarker {}

#if os(visionOS)
@MainActor final class VODNativePresentationHost {
    let presenter = NativeApplePlayerPresentation()
    private let scene: UIWindowScene
    private let window: UIWindow
    private let controller: AVPlayerViewController
    private let previousKey: UIWindow?
    private var closed = false
    private let usesAppPresentation: Bool

    init(player: AVPlayer, subtitles: AVMediaSelectionGroup?, usesAppPresentation: Bool) throws {
        self.usesAppPresentation = usesAppPresentation
        scene = try #require(UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first {
            $0.session.role == .windowApplication && $0.activationState != .unattached
        })
        previousKey = scene.windows.first(where: \.isKeyWindow)
        window = UIWindow(windowScene: scene)
        let root = UIViewController()
        window.rootViewController = root
        if usesAppPresentation {
            controller = presenter.embeddedController(player: player, information: .init(title: "Controlled native movie"), overlay: AnyView(EmptyView()),
                interactiveOverlay: false, subtitles: AnyView(EmptyView()), tools: AnyView(EmptyView()), subtitleGroup: subtitles)
        } else {
            controller = AVPlayerViewController()
            controller.player = player
            controller.experienceController.allowedExperiences = .only([.embedded, .expanded])
        }
        root.addChild(controller)
        controller.view.frame = root.view.bounds
        controller.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
        root.view.addSubview(controller.view)
        controller.didMove(toParent: root)
        window.makeKeyAndVisible()
    }

    func expand(player: AVPlayer) async -> Bool {
        if usesAppPresentation {
            return await presenter.present(player: player, scene: scene, information: .init(title: "Controlled native movie"), preferredPlaybackRate: 1,
                overlay: AnyView(EmptyView()), interactiveOverlay: false)
        }
        let rate = player.rate
        player.pause()
        controller.experienceController.configuration.expanded.fallbackPlacement = .over(scene: scene)
        let result = await controller.experienceController.transition(to: .expanded)
        player.rate = rate
        return result == .completed
    }

    var isExpanded: Bool { controller.experienceController.experience == .expanded }

    func collapse() async {
        if usesAppPresentation { await presenter.dismiss() }
        else { _ = await controller.experienceController.transition(to: .embedded) }
    }

    func close() async {
        guard !closed else { return }
        closed = true
        await collapse()
        presenter.reset()
        await presenter.waitForTeardown()
        controller.player = nil
        controller.willMove(toParent: nil)
        controller.view.removeFromSuperview()
        controller.removeFromParent()
        window.isHidden = true
        window.rootViewController = nil
        previousKey?.makeKeyAndVisible()
    }
}
#endif

private final class VODLegibleTrace: NSObject, AVPlayerItemLegibleOutputPushDelegate, @unchecked Sendable {
    private let lock = NSLock()
    private var strings: [String] = []
    var values: [String] { lock.withLock { strings } }
    func legibleOutput(_ output: AVPlayerItemLegibleOutput, didOutputAttributedStrings values: [NSAttributedString],
                       nativeSampleBuffers: [Any], forItemTime itemTime: CMTime) {
        lock.withLock { strings.append(contentsOf: values.map(\.string)) }
    }
}

fileprivate final class VODReadGate: @unchecked Sendable {
    private let lock = NSLock(), semaphore = DispatchSemaphore(value: 0)
    private var armed = false, held = false, didCancel = false
    private var heldOwner: UUID?
    var waiting: Bool { lock.withLock { held } }
    var cancelled: Bool { lock.withLock { didCancel } }
    func arm() { lock.withLock { armed = true } }
    func wait(owner: UUID) throws {
        let hold = lock.withLock { if armed && !held { held = true; heldOwner = owner; return true }; return false }
        if hold {
            guard semaphore.wait(timeout: .now() + 10) == .success else { throw URLError(.timedOut) }
            if cancelled { throw CancellationError() }
        }
    }
    func cancel(owner: UUID) {
        let signal = lock.withLock { if heldOwner == owner { didCancel = true; return true }; return false }
        if signal { semaphore.signal() }
    }
    func release() { semaphore.signal() }
}

private final class VODGatedReader: NativeMediaByteReader, @unchecked Sendable {
    let reader: any NativeMediaByteReader
    let gate: VODReadGate
    private let id = UUID()
    init(reader: any NativeMediaByteReader, gate: VODReadGate) { self.reader = reader; self.gate = gate }
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int { try gate.wait(owner: id); return try reader.read(into: buffer, count: count) }
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try reader.seek(to: offset, relativeTo: origin) }
    func size() throws -> Int64 { try reader.size() }
    func cancel() { reader.cancel(); gate.cancel(owner: id) }
}
