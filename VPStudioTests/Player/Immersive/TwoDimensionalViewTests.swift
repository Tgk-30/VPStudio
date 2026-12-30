#if os(visionOS)
import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

/// J53 (batch 52): "2D" of a frame-packed 3D file is one eye's picture filling
/// the screen; "Not 3D" draws the whole frame as it is. Checked on the pixels
/// the frame publisher hands the room's (and the window's stereo) renderer:
/// the right eye here is the colour negative of the left, so a stray half
/// would show at once. Silent: generated frames, no file, no sound.
@Suite("2D and Not 3D of a packed file")
struct TwoDimensionalViewTests {
    private static let width = 64, height = 16
    /// BGRA of the left eye and of its colour negative (the right eye).
    private static let picture: [UInt8] = [0x30, 0x80, 0xC0]
    private static let negative: [UInt8] = [0xCF, 0x7F, 0x3F]
    private let name = "Harbor.2009.3D.HSBS.1080p.BluRay.x264.mkv"

    private final class Prepared: @unchecked Sendable {
        private let lock = NSLock()
        private var pictures: [CVPixelBuffer] = []
        func append(_ picture: CVPixelBuffer) { lock.withLock { pictures.append(picture) } }
        var last: CVPixelBuffer? { lock.withLock { pictures.last } }
    }

    /// Left (or top) half the picture, the other half its negative.
    private func packedFrame(sideBySide: Bool = true, rightFirst: Bool = false) throws -> CVPixelBuffer {
        var buffer: CVPixelBuffer?
        let attributes = [kCVPixelBufferIOSurfacePropertiesKey: [:]] as CFDictionary
        #expect(CVPixelBufferCreate(nil, Self.width, Self.height, kCVPixelFormatType_32BGRA, attributes, &buffer) == kCVReturnSuccess)
        let frame = try #require(buffer)
        CVPixelBufferLockBaseAddress(frame, [])
        defer { CVPixelBufferUnlockBaseAddress(frame, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(frame)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(frame)
        for row in 0..<Self.height {
            for column in 0..<Self.width {
                let firstHalf = sideBySide ? column < Self.width / 2 : row < Self.height / 2
                let colour = firstHalf != rightFirst ? Self.picture : Self.negative
                let pixel = base + row * rowBytes + column * 4
                pixel[0] = colour[0]; pixel[1] = colour[1]; pixel[2] = colour[2]; pixel[3] = 0xFF
            }
        }
        return frame
    }

    /// Every pixel's colour, as the left-eye picture (true) or its negative (false).
    private func showsPicture(_ frame: CVPixelBuffer) throws -> [[Bool]] {
        CVPixelBufferLockBaseAddress(frame, .readOnly)
        defer { CVPixelBufferUnlockBaseAddress(frame, .readOnly) }
        let base = try #require(CVPixelBufferGetBaseAddress(frame)).assumingMemoryBound(to: UInt8.self)
        let rowBytes = CVPixelBufferGetBytesPerRow(frame)
        return (0..<CVPixelBufferGetHeight(frame)).map { row in
            (0..<CVPixelBufferGetWidth(frame)).map { column in
                let pixel = base + row * rowBytes + column * 4
                let near = (0..<3).allSatisfy { abs(Int(pixel[$0]) - Int(Self.picture[$0])) <= 2 }
                return near
            }
        }
    }

    private func published(_ frame: CVPixelBuffer, packing: StereoFramePacking?) throws -> CVPixelBuffer {
        let publisher = RoomFramePublisher()
        publisher.begin(renderer: AVSampleBufferVideoRenderer(), packing: packing)
        defer { publisher.end() }
        let prepared = Prepared()
        publisher.observePublishedSources { prepared.append($0) }
        publisher.publish(frame, time: .zero)
        return try #require(prepared.last, "nothing was prepared for the renderer")
    }

    private func format(_ eyes: PlayerPictureFormat.Eyes?) -> PlayerPictureFormat {
        var format = PlayerPictureFormat(name: name, container: nil, stereo: nil, baseView: false)
        format.eyeChoice = eyes
        return format
    }

    @Test func twoDShowsTheLeftPictureEverywhereAndNoNegativeHalf() throws {
        let packing = try #require(format(.twoD).packing(name: name))
        let shown = try showsPicture(try published(try packedFrame(), packing: packing))
        #expect(shown.allSatisfy { $0.allSatisfy { $0 } }, "a negative half is still drawn")
        // Tagged side by side, so each eye gets that left picture, de-squeezed to full width.
        var cache: CMVideoFormatDescription?
        let sample = try #require(KSCinemaFrameBridge.sampleBuffer(try packedFrame(), time: .zero, packing: packing, cache: &cache))
        let description = try #require(CMSampleBufferGetFormatDescription(sample))
        #expect(StereoFramePacking.tagged(in: description) == .sideBySide)
        #expect(packing.eyeDisplaySize(width: Self.width, height: Self.height).width == CGFloat(Self.width))
    }

    @Test func twoDOfAnOverUnderFileShowsTheTopPictureOnly() throws {
        let name = "Harbor.2009.3D.HOU.1080p.BluRay.x264.mkv"
        var format = PlayerPictureFormat(name: name, container: nil, stereo: nil, baseView: false)
        format.eyeChoice = .twoD
        let packing = try #require(format.packing(name: name))
        #expect(packing.arrangement == .overUnder && packing.singleEye)
        let shown = try showsPicture(try published(try packedFrame(sideBySide: false), packing: packing))
        #expect(shown.allSatisfy { $0.allSatisfy { $0 } })
    }

    @Test func twoDOfARightEyeFirstFileStillShowsTheLeftEye() throws {
        var packing = try #require(format(.twoD).packing(name: name))
        packing.rightEyeFirst = true
        let shown = try showsPicture(try published(try packedFrame(rightFirst: true), packing: packing))
        #expect(shown.allSatisfy { $0.allSatisfy { $0 } })
    }

    @Test func notThreeDDrawsBothHalvesAsTheyAre() throws {
        #expect(format(.mono).packing(name: name) == nil)
        let shown = try showsPicture(try published(try packedFrame(), packing: nil))
        #expect(shown.allSatisfy { row in row.prefix(Self.width / 2).allSatisfy { $0 } && row.suffix(Self.width / 2).allSatisfy { !$0 } })
    }

    @Test func autoKeepsBothEyesForTheStereoScreen() throws {
        let packing = try #require(format(nil).packing(name: name))
        #expect(!packing.singleEye && packing.arrangement == .sideBySide)
        let shown = try showsPicture(try published(try packedFrame(), packing: packing))
        // The packed frame goes on whole; the screen shows each eye its own half.
        #expect(shown.allSatisfy { row in row.prefix(Self.width / 2).allSatisfy { $0 } && row.suffix(Self.width / 2).allSatisfy { !$0 } })
    }

    @Test func theListReadsAuto2DSideBySideOverUnderNot3D() {
        #expect(PlayerPictureFormat.Eyes.allCases.map(\.title) == ["2D", "Side by Side", "Over Under", "Not 3D"])
        #expect(format(nil).stereoMode == .sideBySide)
        #expect(format(.twoD).stereoMode == .sideBySide, "2D of a packed file still splits the frame")
        #expect(format(.mono).stereoMode == .mono)
        // 2D after the 3D guess replaced its own choice still knows the packing.
        var guessed = PlayerPictureFormat(name: "Harbor.2009.3D.1080p.mkv", container: nil, stereo: nil, baseView: false)
        #expect(guessed.detectedEyes == .mono)
        guessed.eyeChoice = .overUnder
        guessed.eyeChoice = .twoD
        #expect(guessed.packing(name: "Harbor.2009.3D.1080p.mkv")?.arrangement == .overUnder)
        // 2D of a flat file is the picture as it is.
        var flat = PlayerPictureFormat(name: "Example.mkv", container: nil, stereo: nil, baseView: false)
        flat.eyeChoice = .twoD
        #expect(flat.packing(name: "Example.mkv") == nil && flat.stereoMode == .mono)
    }
}
#endif
