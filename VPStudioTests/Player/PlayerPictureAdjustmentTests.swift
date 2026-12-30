#if os(visionOS)
import CoreMedia
import CoreVideo
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor
@Suite("SDR picture adjustments")
struct PlayerPictureAdjustmentTests {
    private final class Capture: @unchecked Sendable {
        let lock = NSLock()
        private var last: FramePicture?
        func receive(_ value: FramePicture) { lock.withLock { last = value } }
        var picture: FramePicture? { lock.withLock { last } }
    }

    private func picture(format: OSType = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange) throws -> FramePicture {
        let pool = try FramePool([
            kCVPixelBufferWidthKey as String: 64, kCVPixelBufferHeightKey as String: 48,
            kCVPixelBufferPixelFormatTypeKey as String: format,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any]
        ])
        let buffer = try pool.take()
        guard CVPixelBufferLockBaseAddress(buffer, []) == kCVReturnSuccess else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        if format == kCVPixelFormatType_32BGRA {
            let start = try #require(CVPixelBufferGetBaseAddress(buffer))
            let pixel: [UInt8] = [0, 0, 240, 92]
            pixel.withUnsafeBytes { bytes in _ = memcpy(start, bytes.baseAddress!, bytes.count) }
        } else {
            for plane in 0...1 {
                let start = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, plane))
                memset(start, plane == 0 ? 76 : 160,
                       CVPixelBufferGetBytesPerRowOfPlane(buffer, plane) * CVPixelBufferGetHeightOfPlane(buffer, plane))
            }
        }
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(buffer, "example" as CFString, "kept" as CFString, .shouldNotPropagate)
        return FramePicture(buffer: buffer, time: CMTime(value: 4001, timescale: 24000))
    }

    private func bytes(_ picture: FramePicture) throws -> [UInt8] {
        let buffer = picture.buffer
        guard CVPixelBufferLockBaseAddress(buffer, .readOnly) == kCVReturnSuccess else { throw FrameProcessingError.failed }
        defer { CVPixelBufferUnlockBaseAddress(buffer, .readOnly) }
        if CVPixelBufferIsPlanar(buffer) {
            return try [0, 1].map { index in
                let start = try #require(CVPixelBufferGetBaseAddressOfPlane(buffer, index))
                return start.load(as: UInt8.self)
            }
        }
        let start = try #require(CVPixelBufferGetBaseAddress(buffer))
        return Array(UnsafeBufferPointer(start: start.assumingMemoryBound(to: UInt8.self), count: 4))
    }

    @Test func windowAndRoomApplyIdenticalLevelsPreservingBothAttachmentModesAndTime() throws {
        for format in [kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, kCVPixelFormatType_420YpCbCr8BiPlanarFullRange] {
            let frame = try picture(format: format)
            let effects = PlayerFrameEffects(), adjustments = PlayerPictureAdjustments()
            let source = PlayerPictureSource(flat: true, declaredSDR: true, picture: frame.buffer)
            let signal = try #require(FrameSignal(frame.buffer))
            for room in [false, true] {
                effects.update(.init(flat: true, inRoom: room, window: signal.size), signal: signal)
                adjustments.apply(.init(brightness: 0.1, saturation: 0.5), source: source, in: effects)
                #expect(effects.needsWindowMirror && !effects.isActive)
                let capture = Capture()
                effects.processing.submit(frame) { capture.receive($0) }
                let output = try #require(capture.picture)
                #expect(output.time == frame.time && output.buffer !== frame.buffer)
                let original = try bytes(frame), adjusted = try bytes(output)
                #expect(original == [76, 160])
                let y: UInt8 = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange ? 98 : 102
                #expect(adjusted == [y, 144])
                #expect(PlayerSDRTransform.explicitSDR(output.buffer))
                var mode = CVAttachmentMode.shouldPropagate
                let value = CVBufferCopyAttachment(output.buffer, "example" as CFString, &mode) as? String
                #expect(value == "kept" && mode == .shouldNotPropagate)
                adjustments.apply(.init(contrast: 1.5), source: source, in: effects)
                effects.processing.submit(frame) { capture.receive($0) }
                let contrasted = try bytes(#require(capture.picture))
                #expect(contrasted[0] < 76 && contrasted[1] == 176)
                adjustments.reset(in: effects)
                #expect(!effects.needsWindowMirror && adjustments.levels.isNeutral)
                effects.processing.submit(frame) { capture.receive($0) }
                #expect(capture.picture?.buffer === frame.buffer)
            }
        }
    }

    @Test func bgraGreyPreservesAlpha() throws {
        let frame = try picture(format: kCVPixelFormatType_32BGRA)
        let output = try picture(format: kCVPixelFormatType_32BGRA)
        let transform = try #require(PlayerSDRTransform(.init(saturation: 0), format: kCVPixelFormatType_32BGRA))
        let success = transform.render(frame.buffer, into: output.buffer)
        let adjusted = try bytes(output)
        #expect(success && adjusted == [51, 51, 51, 92])
    }

    @Test func hdrUnknownSourceAndProjectionNeverEnableAdjustment() throws {
        let frame = try picture()
        let effects = PlayerFrameEffects(), adjustments = PlayerPictureAdjustments()
        effects.update(.init(flat: true, inRoom: false, window: FrameSize(64, 48)), signal: FrameSignal(frame.buffer))
        func source() -> PlayerPictureSource { .init(flat: true, declaredSDR: true, picture: frame.buffer) }
        #expect(source().reason == nil)
        #expect(PlayerPictureSource(flat: false, declaredSDR: true, picture: frame.buffer) == .format)
        #expect(PlayerPictureSource(flat: true, declaredSDR: false, picture: frame.buffer) == .colour)
        #expect(PlayerPictureSource.system.reason != nil)
        adjustments.apply(.init(brightness: 0.2), source: source(), in: effects)
        for transfer in [kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ, kCVImageBufferTransferFunction_ITU_R_2100_HLG] {
            CVBufferSetAttachment(frame.buffer, kCVImageBufferTransferFunctionKey, transfer, .shouldPropagate)
            #expect(source() == .colour)
            let capture = Capture()
            effects.processing.submit(frame) { capture.receive($0) }
            #expect(capture.picture?.buffer === frame.buffer)
        }
        CVBufferRemoveAttachment(frame.buffer, kCVImageBufferTransferFunctionKey)
        #expect(source() == .colour)
        CVBufferSetAttachment(frame.buffer, kCVImageBufferTransferFunctionKey,
                              kCVImageBufferTransferFunction_ITU_R_709_2, .shouldPropagate)
        CVBufferSetAttachment(frame.buffer, kCVImageBufferContentLightLevelInfoKey, Data([1]) as CFData, .shouldPropagate)
        #expect(source() == .colour)
        adjustments.apply(.init(brightness: 0.2), source: source(), in: effects)
        #expect(!effects.needsWindowMirror)
    }

    @Test func controlsGrowWithoutFixedTextBoxes() throws {
        var height: CGFloat = 0
        for size in [DynamicTypeSize.large, .accessibility5] {
            let controls = VStack {
                PlayerPictureAdjustmentControls(session: nil)
                PlayerPictureSliders(levels: .init(brightness: -0.15, contrast: 1.25, saturation: 1.5)) { _ in }
            }.frame(width: 260).environment(\.dynamicTypeSize, size)
            let image = try #require(ImageRenderer(content: controls).uiImage)
            #expect(image.size.width == 260 && image.size.height >= 4 * 60 && image.size.height > height)
            height = image.size.height
        }
    }
}

@MainActor
@Suite("SDR signal and source lifetime", .serialized)
struct NativeEnginePictureAdjustmentTests {
    @Test func explicitSignalEnablesPictureAndAnotherTitleResetsIt() async throws {
        let session = VPPlaybackSession(muted: true)
        let window = try VPSessionFixture.requireDisplayWindow()
        session.view.frame = CGRect(x: 0, y: 0, width: 320, height: 180)
        window.addSubview(session.view)
        defer { session.shutdown(); session.view.removeFromSuperview() }
        // Both files are video only. The second has no declared transfer;
        // the engine's inferred 709 for display must not enable processing.
        for name in ["NativeSeekAnamorphicVP9Clock.mkv", "ForegroundResumeSilent.mp4"] {
            let url = try NativeEngineFixtures.url(name)
            session.prepare(.init(stream: .nativeLocal(url)))
            let effects = session.frameEffects
            #expect(session.pictureAdjustments.levels.isNeutral && !effects.needsWindowMirror)
            let ready = await NativeEngineFixtures.wait(15) { session.state == .paused && session.hasDisplayedPicture }
            try #require(ready)
            effects.update(.init(flat: true, inRoom: false, window: FrameSize(320, 180)), signal: session.frameSignal)
            if name.hasSuffix(".mkv") {
                #expect(session.pictureAdjustmentSource.reason == nil)
                session.pictureAdjustments.apply(.init(brightness: 0.1), source: session.pictureAdjustmentSource, in: effects)
                #expect(effects.needsWindowMirror)
            } else {
                #expect(session.pictureAdjustmentSource == .colour)
                #expect(!effects.needsWindowMirror)
            }
        }
    }
}
#endif
