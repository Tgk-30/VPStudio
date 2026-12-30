#if os(visionOS)
import CoreMedia
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

/// Generated pixel buffers only. No player, renderer, provider account or audio fixture.
@Suite("Native frame effects")
struct NativeEngineFrameEffectsTests {
    private static func picture(_ size: FrameSize = FrameSize(640, 360)) throws -> FramePicture {
        let pool = try FramePool([
            kCVPixelBufferWidthKey as String: size.width, kCVPixelBufferHeightKey as String: size.height,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange,
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        let buffer = try pool.take()
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        for plane in 0..<2 {
            let base = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
            for y in 0..<CVPixelBufferGetHeightOfPlane(buffer, plane) {
                let row = base.advanced(by: y * CVPixelBufferGetBytesPerRowOfPlane(buffer, plane))
                memset(row, plane == 0 ? 16 : 128, size.width)
                if plane == 0 { row.storeBytes(of: UInt8(235), toByteOffset: size.width / 2, as: UInt8.self) }
            }
        }
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, .shouldPropagate)
        return FramePicture(buffer: buffer, time: CMTime(value: 24001, timescale: 24000))
    }

    private static func map(_ values: [Float] = [0, 1, 1, 0], scene: Float = 0) throws -> FrameDepth {
        try FrameDepth(size: FrameSize(values.count, 1), values: values, scene: [scene])
    }

    private func eyes(_ frame: FramePicture) throws -> ([UInt8], [UInt8]) {
        let buffer = frame.buffer
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        let width = CVPixelBufferGetWidth(buffer)
        let start = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, 0))
        let row = start.advanced(by: 120 * CVPixelBufferGetBytesPerRowOfPlane(buffer, 0)).assumingMemoryBound(to: UInt8.self)
        let line = UnsafeBufferPointer(start: row, count: width)
        return (Array(line.prefix(width / 2)), Array(line.suffix(width / 2)))
    }

    @Test func realMetalZeroStrengthAndFlatDepthAreNeutral() async throws {
        let picture = try Self.picture()
        let renderer = FrameStereo()
        let regular = try Self.map()
        let flat = try Self.map([0.9, 0.9, 0.9, 0.9])
        for (depth, strength) in [(regular, Float.zero), (flat, 1)] {
            let frame = try await renderer.stereo(picture, depth: depth, strength: strength)
            let (left, right) = try eyes(frame)
            #expect(frame.sideBySide)
            #expect(frame.time == picture.time)
            #expect(FrameSize(frame.buffer) == FrameSize(1280, 360))
            #expect(left == right)
            #expect(left[320] == 235)
        }
    }

    @Test func nearLineShiftsInOppositeDirectionsInsideLimitAndKeepsSampleTime() async throws {
        let picture = try Self.picture()
        let depth = try Self.map()
        let frame = try await FrameStereo().stereo(picture, depth: depth, strength: 1)
        let (left, right) = try eyes(frame)
        func shift(_ row: [UInt8]) -> Float {
            var weight: Float = 0, moment: Float = 0
            for (i, value) in row.enumerated() where value > 16 {
                weight += Float(value - 16)
                moment += Float(value - 16) * Float(i - 320)
            }
            return moment / weight
        }
        let a = shift(left), b = shift(right)
        let bound = FrameStereo.maximumShift(width: 640) + 0.01 // 8-bit interpolation
        #expect(a > 0 && b < 0)
        #expect(a <= bound && -b <= bound)
        #expect(abs(a + b) < 0.01)
        var cache: CMVideoFormatDescription?
        let sample = KSCinemaFrameBridge.sampleBuffer(frame.buffer, time: frame.time,
            packing: StereoFramePacking(.sideBySide, isHalf: false), cache: &cache)
        let output = try #require(sample)
        let format = try #require(cache)
        #expect(CMSampleBufferGetPresentationTimeStamp(output) == picture.time)
        #expect(StereoFramePacking.tagged(in: format) == .sideBySide)
    }

    @Test func onlyRelatedFramesShareSmoothedDepth() throws {
        let previous = try Self.map()
        let flipped: [Float] = [1, 0, 0, 1]
        let sameShot = try Self.map(flipped, scene: 0.03).smoothed(after: previous)
        let cut = try Self.map(flipped, scene: 0.9).smoothed(after: previous)
        #expect(sameShot.values[0] > 0 && sameShot.values[0] < 1)
        #expect(cut.values == flipped)
    }

    @MainActor @Test func nativeOnlyAndNeverOfferedOnStereoOrProjection() {
        func allows(_ name: String, _ stereo: NativeStereoLayout? = nil, projection: PictureProjection? = nil,
                    base: Bool = false) -> Bool {
            PlayerFrameEffects.allows(.nativeLocal(URL(fileURLWithPath: "/\(name).mkv")),
                stereo: stereo, baseView: base, rotation: 0, containerProjection: projection)
        }
        #expect(allows("Flat"))
        #expect(!allows("Flat", .init(packing: .sideBySide)))
        #expect(!allows("Flat", .init(packing: .overUnder)))
        #expect(!allows("Flat", projection: .half))
        #expect(!allows("Flat", projection: .full))
        #expect(!allows("Flat", projection: .fisheye))
        #expect(!allows("Flat", base: true))
        for title in ["Movie.HSBS", "Movie.3D", "Movie.MV-HEVC", "Grid.VR180", "Grid.VR360",
                      "Grid.VR.180", "Grid.Fisheye180", "Grid.360TB", "Grid.180LR", "Grid.VR180.VR360"] {
            #expect(!allows(title))
        }
    }

    @MainActor @Test func explicitConsentAndPressureStopWithoutAutomaticRestart() throws {
        let input = try Self.picture()
        let signal = try #require(FrameSignal(input.buffer))
        let effects = PlayerFrameEffects()
        effects.update(.init(flat: true, inRoom: false, window: FrameSize(1920, 1080)), signal: signal)
        #expect(!effects.isActive)
        effects.enable(.depth, signal: signal, thermal: .nominal)
        #expect(!effects.isActive)
        effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
        #expect(effects.showsDepth && effects.preparing)
        effects.thermalChanged(.serious)
        effects.thermalChanged(.nominal)
        #expect(!effects.isActive && !effects.processing.stamp.active)
        #expect(effects.notice == FrameProcessingError.hot.rawValue)
        effects.close()
        #expect(!effects.acceptedWarning && !effects.context.flat)
    }

    @MainActor @Test func changingLayoutRetiresDepthAndDoesNotEnableItOnReturningToFlat() throws {
        let input = try Self.picture()
        let signal = try #require(FrameSignal(input.buffer))
        let effects = PlayerFrameEffects()
        let window = FrameSize(1280, 720)
        effects.update(.init(flat: true, inRoom: false, window: window), signal: signal)
        effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
        #expect(effects.isActive)
        effects.update(.init(flat: false, inRoom: false, window: window), signal: signal)
        #expect(!effects.isActive && !effects.processing.stamp.active)
        #expect(effects.notice == FrameProcessingError.changed.rawValue)
        effects.update(.init(flat: true, inRoom: false, window: window), signal: signal)
        #expect(!effects.isActive)
    }

    @MainActor @Test func depthKeepsItsStrengthAcrossResizeAndRoomEntryButUpscalingCannotFollow() throws {
        let input = try Self.picture()
        let signal = try #require(FrameSignal(input.buffer))
        let effects = PlayerFrameEffects()
        defer { effects.close() }
        effects.update(.init(flat: true, inRoom: false, window: FrameSize(1280, 720)), signal: signal)
        effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
        try #require(effects.showsDepth)
        effects.strength = 0.6
        effects.update(.init(flat: true, inRoom: false, window: FrameSize(480, 270)), signal: signal)
        #expect(effects.showsDepth && effects.strength == 0.6 && effects.notice == nil)
        effects.update(.init(flat: true, inRoom: true, window: FrameSize(1920, 1080)), signal: signal)
        #expect(effects.showsDepth && effects.strength == 0.6)
        #expect(throws: FrameProcessingError.room) { _ = try effects.scaling(signal) }
    }

    @MainActor @Test func losingTheDepthSignalKeepsTheIndependentPictureAdjustmentInTheWindow() throws {
        let source = try Self.picture(), adjusted = try Self.picture()
        let signal = try #require(FrameSignal(source.buffer))
        let effects = PlayerFrameEffects()
        defer { effects.close() }
        let context = PlayerFrameEffects.Context(flat: true, inRoom: false, window: FrameSize(1280, 720))
        effects.setPicturePreparation { _ in adjusted.buffer }
        effects.update(context, signal: signal)
        effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
        try #require(effects.showsDepth)
        effects.update(context, signal: nil)
        #expect(!effects.isActive && effects.notice == FrameProcessingError.changed.rawValue)
        effects.update(context, signal: signal)
        let trace = Trace()
        effects.processing.submit(source) { trace.record($0) }
        let output = try #require(trace.pictures.first)
        #expect(effects.needsWindowMirror && !effects.showsDepth)
        #expect(output.buffer === adjusted.buffer && output.time == source.time)
        effects.setPicturePreparation(nil)
        #expect(!effects.needsWindowMirror)
    }

    private final class Trace: @unchecked Sendable {
        private let lock = NSLock()
        private var clock: TimeInterval = 0
        private var outputs: [FramePicture] = []
        private var reasons: [FrameProcessingError] = []
        private var depths: [[Float]] = []
        private var starts = 0, cancellations = 0
        var now: TimeInterval { lock.withLock { clock } }
        var pictures: [FramePicture] { lock.withLock { outputs } }
        var failures: [FrameProcessingError] { lock.withLock { reasons } }
        var used: [[Float]] { lock.withLock { depths } }
        var started: Int { lock.withLock { starts } }
        var cancelled: Int { lock.withLock { cancellations } }
        func advance(_ time: TimeInterval) { lock.withLock { clock += time } }
        func record(_ frame: FramePicture) { lock.withLock { outputs.append(frame) } }
        func stop(_ reason: FrameProcessingError) { lock.withLock { reasons.append(reason) } }
        func depth(_ map: FrameDepth?) { lock.withLock { depths.append(map?.values ?? []) } }
        func hold() async throws {
            lock.withLock { starts += 1 }
            do { try await Task.sleep(for: .seconds(30)) }
            catch { lock.withLock { cancellations += 1 }; throw error }
        }
    }

    private actor HeldDepth: FrameDepthProviding {
        let trace: Trace
        var warmed: Bool
        init(_ trace: Trace, warmed: Bool = false) { self.trace = trace; self.warmed = warmed }
        func estimate(_ picture: FramePicture) async throws -> FrameDepth {
            if warmed { try await trace.hold() }
            warmed = true
            return try NativeEngineFrameEffectsTests.map()
        }
    }

    private struct RecordingStereo: FrameSynthesizing {
        let trace: Trace
        func stereo(_ picture: FramePicture, depth: FrameDepth?, strength: Float) async throws -> FramePicture {
            trace.depth(depth)
            return try FrameStereo.neutral(picture, pool: FrameStereo.eyePool(for: picture.buffer))
        }
    }

    private struct FakeScaler: FrameScaling {
        var hold: Trace?
        func scale(_ picture: FramePicture, target: FrameSize) async throws -> FramePicture {
            try await hold?.hold()
            let fresh = try NativeEngineFrameEffectsTests.picture(target)
            CVBufferRemoveAllAttachments(fresh.buffer)
            return FramePicture(buffer: fresh.buffer, time: .zero)
        }
    }

    private func wait(_ condition: () -> Bool) async throws {
        let until = ContinuousClock.now + .seconds(3)
        while !condition(), ContinuousClock.now < until { try await Task.sleep(for: .milliseconds(5)) }
        try #require(condition())
    }

    @Test func heldInferenceReusesPreviousDepthThenSwitchesOffWithReason() async throws {
        let input = try Self.picture()
        let signal = try #require(FrameSignal(input.buffer))
        let trace = Trace()
        let pipeline = FrameProcessing(now: { trace.now })
        defer { pipeline.close() }
        pipeline.start(.depth(HeldDepth(trace), RecordingStereo(trace: trace)), signal: signal) { trace.stop($0) }
        let start = pipeline.stamp.revision
        pipeline.submit(input) { trace.record($0) }
        try await wait { trace.pictures.count == 1 && pipeline.stamp.revision > start && !pipeline.stamp.rendering }
        trace.advance(0.12)
        pipeline.submit(input) { trace.record($0) }
        try await wait { trace.started == 1 && trace.pictures.count == 2 }
        trace.advance(0.25)
        pipeline.submit(input) { trace.record($0) }
        try await wait { trace.pictures.count == 3 }
        #expect(trace.started == 1 && trace.cancelled == 0)
        #expect(trace.used == [[], [0, 1, 1, 0], [0, 1, 1, 0]])
        #expect(trace.pictures.allSatisfy { $0.time == input.time })
        trace.advance(0.7)
        pipeline.submit(input) { trace.record($0) }
        try await wait { trace.cancelled == 1 }
        #expect(!pipeline.stamp.active && trace.failures == [.overloaded])
        // Await the owner's stop acknowledgement before returning to mono.
        pipeline.submit(input) { trace.record($0) }
        #expect(trace.pictures.count == 3 && trace.pictures.allSatisfy(\.sideBySide))
        pipeline.close()
        pipeline.submit(input) { trace.record($0) }
        #expect(trace.pictures.count == 4 && trace.pictures.last?.buffer === input.buffer)
    }

    private struct HeldStereo: FrameSynthesizing {
        let trace: Trace
        func stereo(_ picture: FramePicture, depth: FrameDepth?, strength: Float) async throws -> FramePicture {
            try await trace.hold()
            throw FrameProcessingError.failed
        }
    }

    @Test func warmSeekAndLateFramesStayFullStereoUntilOff() async throws {
        // Exercise row padding as well as luma/chroma duplication.
        let input = try Self.picture(FrameSize(642, 360))
        let trace = Trace()
        let pipeline = FrameProcessing(now: { trace.now })
        defer { pipeline.close() }
        let signal = try #require(FrameSignal(input.buffer))
        pipeline.start(.depth(HeldDepth(Trace()), HeldStereo(trace: trace)), signal: signal) { trace.stop($0) }
        pipeline.submit(input) { trace.record($0) }
        try await wait { trace.started == 1 }
        pipeline.seek()
        try await wait { trace.cancelled == 1 && !pipeline.stamp.rendering }
        let next = FramePicture(buffer: input.buffer, time: CMTime(value: 65, timescale: 1))
        pipeline.submit(next) { trace.record($0) }
        try await wait { trace.started == 2 }
        let late = FramePicture(buffer: input.buffer, time: CMTime(value: 1561, timescale: 24))
        pipeline.submit(late) { trace.record($0) }
        let pairs = trace.pictures
        try #require(pairs.count == 3)
        #expect(pairs.map(\.time) == [input.time, next.time, late.time])
        var cache: CMVideoFormatDescription?
        for pair in pairs {
            try #require(pair.sideBySide && FrameSize(pair.buffer) == FrameSize(1284, 360))
            let (left, right) = try eyes(pair)
            #expect(left == right && left[321] == 235)
            try #require(CVPixelBufferLockBaseAddress(pair.buffer, .readOnly) == kCVReturnSuccess)
            let uv = CVPixelBufferGetBaseAddressOfPlane(pair.buffer, 1)?.assumingMemoryBound(to: UInt8.self)
            #expect(uv?[641] == 128 && uv?[1283] == 128)
            CVPixelBufferUnlockBaseAddress(pair.buffer, .readOnly)
            let sample = try #require(KSCinemaFrameBridge.sampleBuffer(pair.buffer, time: pair.time,
                packing: StereoFramePacking(.sideBySide, isHalf: false), cache: &cache))
            #expect(CMSampleBufferGetPresentationTimeStamp(sample) == pair.time)
            let format = try #require(cache)
            #expect(StereoFramePacking.tagged(in: format) == .sideBySide)
        }
        pipeline.close()
        pipeline.submit(late) { trace.record($0) }
        try await wait { trace.cancelled == 2 && !pipeline.stamp.rendering }
        try #require(trace.pictures.count == 4)
        let mono = try #require(trace.pictures.last)
        #expect(!mono.sideBySide && mono.buffer === late.buffer)
        _ = try #require(KSCinemaFrameBridge.sampleBuffer(mono.buffer, time: mono.time, cache: &cache))
        let original = try #require(cache)
        #expect(StereoFramePacking.tagged(in: original) == nil)
        #expect(trace.failures.isEmpty)
    }

    @Test func neutralPairsCopyEveryBGRAChannelAcrossPaddedRows() throws {
        let source = try FramePool([
            kCVPixelBufferWidthKey as String: 66, kCVPixelBufferHeightKey as String: 8,
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ]).take()
        try #require(CVPixelBufferLockBaseAddress(source, []) == kCVReturnSuccess)
        let stride = CVPixelBufferGetBytesPerRow(source)
        if let data = CVPixelBufferGetBaseAddress(source) {
            for row in 0..<8 {
                let pixels = data.advanced(by: row * stride).assumingMemoryBound(to: UInt8.self)
                for column in 0..<(66 * 4) { pixels[column] = UInt8(truncatingIfNeeded: row + column) }
            }
        }
        CVPixelBufferUnlockBaseAddress(source, [])
        let result = try FrameStereo.neutral(FramePicture(buffer: source, time: .zero), pool: FrameStereo.eyePool(for: source))
        let output = result.buffer
        try #require(CVPixelBufferLockBaseAddress(output, .readOnly) == kCVReturnSuccess)
        defer { CVPixelBufferUnlockBaseAddress(output, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(output))
        for row in 0..<8 {
            let pixels = base.advanced(by: row * CVPixelBufferGetBytesPerRow(output)).assumingMemoryBound(to: UInt8.self)
            let expected = (0..<(66 * 4)).map { UInt8(truncatingIfNeeded: row + $0) }
            let actual = Array(UnsafeBufferPointer(start: pixels, count: 132 * 4))
            #expect(actual == expected + expected)
        }
    }

    @Test func seekAndCloseCancelWorkAndRejectStaleCompletions() async throws {
        let input = try Self.picture()
        let signal = try #require(FrameSignal(input.buffer))
        let trace = Trace()
        let pipeline = FrameProcessing()
        defer { pipeline.close() }
        pipeline.start(.depth(HeldDepth(trace, warmed: true), RecordingStereo(trace: trace)), signal: signal) { trace.stop($0) }
        let old = pipeline.stamp.epoch
        pipeline.submit(input) { trace.record($0) }
        try await wait { trace.started == 1 && trace.pictures.count == 1 && !pipeline.stamp.rendering }
        pipeline.seek()
        pipeline.submit(input, epoch: old) { trace.record($0) }
        try await wait { trace.cancelled == 1 }
        #expect(pipeline.stamp.active)
        pipeline.start(.upscale(.init(target: FrameSize(960, 540), scaler: FakeScaler(hold: trace))),
                       signal: signal) { trace.stop($0) }
        pipeline.submit(input) { trace.record($0) }
        // The scaler is held, but the original still arrives synchronously while warming.
        #expect(trace.pictures.count == 2 && trace.pictures.last?.buffer === input.buffer)
        try await wait { trace.started == 2 }
        pipeline.close()
        try await wait { trace.cancelled == 2 && !pipeline.stamp.rendering }
        #expect(!pipeline.stamp.active && trace.failures.isEmpty && trace.pictures.count == 2)
    }

    @MainActor @Test func independentPictureStageRequestsMirrorAndPreservesSignal() throws {
        let effects = PlayerFrameEffects()
        let trace = Trace()
        let source = try Self.picture()
        let target = try Self.picture()
        CVBufferRemoveAllAttachments(target.buffer)
        effects.setPicturePreparation { _ in target.buffer }
        #expect(effects.needsWindowMirror && !effects.isActive)
        effects.processing.submit(source) { trace.record($0) }
        let result = try #require(trace.pictures.first)
        #expect(result.buffer === target.buffer && result.time == source.time)
        #expect(CVBufferHasAttachment(result.buffer, kCVImageBufferTransferFunctionKey))
        effects.stop()
        #expect(effects.needsWindowMirror)
        effects.close()
        #expect(!effects.needsWindowMirror && !effects.processing.stamp.active)
    }

    @Test func scalingUsesSupportedTargetAndKeepsActualSignalAndTime() async throws {
        let input = try Self.picture()
        let factor = try FrameUpscaling.scaleFactor(source: FrameSize(input.buffer), window: FrameSize(900, 520),
                                                    supported: [2, 1.5])
        #expect(factor == 1.5)
        let plan = FrameUpscaling(target: FrameSize(960, 540), scaler: FakeScaler())
        let output = try await plan.process(input)
        #expect(FrameSize(output.buffer) == plan.target)
        #expect(output.time == input.time)
        #expect(CVPixelBufferGetPixelFormatType(output.buffer) == CVPixelBufferGetPixelFormatType(input.buffer))
        for key in [kCVImageBufferTransferFunctionKey, kCVImageBufferColorPrimariesKey, kCVImageBufferYCbCrMatrixKey] {
            let before = CVBufferCopyAttachment(input.buffer, key, nil) as? String
            let after = CVBufferCopyAttachment(output.buffer, key, nil) as? String
            #expect(before != nil && before == after)
        }
    }


    // MARK: Picture adjustment crossed with a running effect

    /// Records which raster each stage was handed, by identity.
    private final class Inputs: @unchecked Sendable {
        private let lock = NSLock()
        private var estimates: [ObjectIdentifier] = [], pairs: [ObjectIdentifier] = [], scales: [ObjectIdentifier] = []
        var estimated: [ObjectIdentifier] { lock.withLock { estimates } }
        var synthesized: [ObjectIdentifier] { lock.withLock { pairs } }
        var scaled: [ObjectIdentifier] { lock.withLock { scales } }
        func estimate(_ buffer: CVPixelBuffer) { lock.withLock { estimates.append(ObjectIdentifier(buffer)) } }
        func synthesize(_ buffer: CVPixelBuffer) { lock.withLock { pairs.append(ObjectIdentifier(buffer)) } }
        func scale(_ buffer: CVPixelBuffer) { lock.withLock { scales.append(ObjectIdentifier(buffer)) } }
    }

    private struct SeenDepth: FrameDepthProviding {
        let inputs: Inputs
        func estimate(_ picture: FramePicture) async throws -> FrameDepth {
            inputs.estimate(picture.buffer)
            return try NativeEngineFrameEffectsTests.map()
        }
    }

    private struct SeenStereo: FrameSynthesizing {
        let inputs: Inputs
        func stereo(_ picture: FramePicture, depth: FrameDepth?, strength: Float) async throws -> FramePicture {
            inputs.synthesize(picture.buffer)
            return try FrameStereo.neutral(picture, pool: FrameStereo.eyePool(for: picture.buffer))
        }
    }

    private struct SeenScaler: FrameScaling {
        let inputs: Inputs
        func scale(_ picture: FramePicture, target: FrameSize) async throws -> FramePicture {
            inputs.scale(picture.buffer)
            let fresh = try NativeEngineFrameEffectsTests.picture(target)
            CVBufferRemoveAllAttachments(fresh.buffer)
            return FramePicture(buffer: fresh.buffer, time: .zero)
        }
    }

    /// The same raster shape as `picture()`, a uniformly brighter luma plane
    /// and no highlight column: what a brightness preparation returns.
    private static func brightened() throws -> FramePicture {
        let frame = try picture()
        guard CVPixelBufferLockBaseAddress(frame.buffer, []) == kCVReturnSuccess else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(frame.buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddressOfPlane(frame.buffer, 0))
        let stride = CVPixelBufferGetBytesPerRowOfPlane(frame.buffer, 0)
        for y in 0..<CVPixelBufferGetHeightOfPlane(frame.buffer, 0) {
            memset(base.advanced(by: y * stride), 90, CVPixelBufferGetWidthOfPlane(frame.buffer, 0))
        }
        return frame
    }

    /// Changing brightness while estimated depth is on must change the 3D
    /// picture: inference and synthesis both receive the adjusted raster, and
    /// neither turning the adjustment on nor off switches depth off.
    @Test func aPictureAdjustmentChangedDuringEstimatedDepthReachesBothEyes() async throws {
        let source = try Self.picture(), adjusted = try Self.brightened()
        let signal = try #require(FrameSignal(source.buffer))
        let trace = Trace(), inputs = Inputs()
        let pipeline = FrameProcessing(now: { trace.now })
        defer { pipeline.close() }
        pipeline.start(.depth(SeenDepth(inputs: inputs), SeenStereo(inputs: inputs)), signal: signal) { trace.stop($0) }
        let started = pipeline.stamp.revision
        pipeline.submit(source) { trace.record($0) }
        // The first map has landed (its revision), so the inference slot is free.
        try await wait { trace.pictures.count == 1 && inputs.estimated.count == 1 && inputs.synthesized.count == 1
            && pipeline.stamp.revision > started && !pipeline.stamp.rendering }
        let plain = try eyes(try #require(trace.pictures.first))
        try #require(plain.0[320] == 235 && plain.0 == plain.1)

        pipeline.setPicturePreparation { _ in adjusted.buffer }
        trace.advance(0.2)
        pipeline.submit(source) { trace.record($0) }
        try await wait { trace.pictures.count == 2 && inputs.estimated.count == 2 && inputs.synthesized.count == 2
            && !pipeline.stamp.rendering }
        let brighter = try #require(trace.pictures.last)
        let (left, right) = try eyes(brighter)
        #expect(brighter.sideBySide && brighter.time == source.time)
        #expect(left.allSatisfy { $0 == 90 } && right == left)
        #expect(inputs.estimated.last == ObjectIdentifier(adjusted.buffer))
        #expect(inputs.synthesized.last == ObjectIdentifier(adjusted.buffer))
        #expect(pipeline.stamp.active && trace.failures.isEmpty)

        pipeline.setPicturePreparation(nil)
        trace.advance(0.2)
        pipeline.submit(source) { trace.record($0) }
        try await wait { trace.pictures.count == 3 && inputs.synthesized.count == 3 && !pipeline.stamp.rendering }
        let restored = try eyes(try #require(trace.pictures.last))
        #expect(restored.0[320] == 235 && restored.0 == restored.1)
        #expect(inputs.synthesized.last == ObjectIdentifier(source.buffer))
        #expect(pipeline.stamp.active && trace.failures.isEmpty)
    }

    /// The owner of both choices: adding or removing an adjustment keeps the
    /// viewer's depth on, with no notice; only the depth choice turns it off.
    @MainActor @Test func adjustingThePictureDoesNotTurnOffEstimatedDepth() throws {
        let source = try Self.picture(), adjusted = try Self.brightened()
        let signal = try #require(FrameSignal(source.buffer))
        let effects = PlayerFrameEffects()
        defer { effects.close() }
        effects.update(.init(flat: true, inRoom: false, window: FrameSize(1280, 720)), signal: signal)
        effects.enable(.depth, signal: signal, acceptingWarning: true, thermal: .nominal)
        try #require(effects.showsDepth)
        effects.setPicturePreparation { _ in adjusted.buffer }
        #expect(effects.showsDepth && effects.notice == nil && effects.processing.stamp.active)
        effects.setPicturePreparation(nil)
        #expect(effects.showsDepth && effects.notice == nil && effects.needsWindowMirror)
        effects.stop()
        #expect(!effects.isActive && !effects.needsWindowMirror && effects.notice == nil)
    }

    /// Upscaling enlarges the adjusted picture, not the original, and removing
    /// the adjustment returns the scaler to the original without stopping it.
    @Test func upscalingEnlargesTheAdjustedPictureAndFollowsItsRemoval() async throws {
        let source = try Self.picture(), adjusted = try Self.brightened()
        let signal = try #require(FrameSignal(source.buffer))
        let trace = Trace(), inputs = Inputs()
        let pipeline = FrameProcessing()
        defer { pipeline.close() }
        pipeline.start(.upscale(.init(target: FrameSize(960, 540), scaler: SeenScaler(inputs: inputs))),
                       signal: signal) { trace.stop($0) }
        pipeline.setPicturePreparation { _ in adjusted.buffer }
        // Warming delivers the prepared picture at once, then the scaled one.
        pipeline.submit(source) { trace.record($0) }
        #expect(trace.pictures.first?.buffer === adjusted.buffer)
        try await wait { inputs.scaled.count == 1 && !pipeline.stamp.rendering }
        pipeline.submit(source) { trace.record($0) }
        try await wait { trace.pictures.count == 2 && !pipeline.stamp.rendering }
        let enlarged = try #require(trace.pictures.last)
        #expect(FrameSize(enlarged.buffer) == FrameSize(960, 540) && enlarged.time == source.time)
        #expect(inputs.scaled == [ObjectIdentifier(adjusted.buffer), ObjectIdentifier(adjusted.buffer)])

        pipeline.setPicturePreparation(nil)
        pipeline.submit(source) { trace.record($0) }
        #expect(trace.pictures.count == 3 && trace.pictures.last?.buffer === source.buffer)
        try await wait { inputs.scaled.count == 3 && !pipeline.stamp.rendering }
        #expect(inputs.scaled.last == ObjectIdentifier(source.buffer))
        #expect(pipeline.stamp.active && trace.failures.isEmpty)
    }
    @Test func unsupportedInputReturnsOriginalAndExplainsRefusal() async throws {
        let input = try Self.picture()
        let signal = try #require(FrameSignal(input.buffer))
        let trace = Trace()
        let pipeline = FrameProcessing()
        pipeline.start(.upscale(.init(target: FrameSize(320, 180), scaler: FakeScaler())),
                       signal: signal) { trace.stop($0) }
        pipeline.submit(input) { trace.record($0) }
        try await wait { !trace.pictures.isEmpty && !trace.failures.isEmpty }
        #expect(trace.pictures.first?.buffer === input.buffer)
        #expect(trace.failures == [.size])
        #expect(throws: FrameProcessingError.smallWindow) {
            try FrameUpscaling.scaleFactor(source: signal.size, window: signal.size, supported: [2])
        }
        #expect(throws: FrameProcessingError.size) {
            try FrameUpscaling.scaleFactor(source: signal.size, window: FrameSize(1920, 1080), supported: [])
        }
        #if targetEnvironment(simulator)
        #expect(throws: FrameProcessingError.simulator) {
            try FrameUpscaling.plan(for: signal, window: FrameSize(1920, 1080))
        }
        #endif
        CVBufferSetAttachment(input.buffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, .shouldPropagate)
        #expect(FrameSignal(input.buffer) == nil)
    }
}
#endif
