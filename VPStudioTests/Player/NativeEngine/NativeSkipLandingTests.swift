import CoreMedia
import Testing
@testable import VPStudio

/// A film stores a later picture before the ones that need it. After a skip the renderer shows the first picture it can.
@Suite("A skip's own picture comes first")
struct NativeSkipLandingTests {
    /// Numbers at 24 a second. Decode times are those of the clip this was measured with: 500, 498, 497, 499.
    private static func sample(_ number: Int, decoded: Int?, key: Bool = false, hidden: Bool = false) throws -> CMSampleBuffer {
        var timing = CMSampleTimingInfo(duration: CMTime(value: 1, timescale: 24),
            presentationTimeStamp: CMTime(value: CMTimeValue(number), timescale: 24),
            decodeTimeStamp: decoded.map { CMTime(value: CMTimeValue($0), timescale: 24) } ?? .invalid)
        var size = 1
        var made: CMSampleBuffer?
        let status = CMSampleBufferCreate(allocator: nil, dataBuffer: nil, dataReady: true, makeDataReadyCallback: nil, refcon: nil,
            formatDescription: nil, sampleCount: 1, sampleTimingEntryCount: 1, sampleTimingArray: &timing,
            sampleSizeEntryCount: 1, sampleSizeArray: &size, sampleBufferOut: &made)
        try #require(status == noErr)
        let sample = try #require(made)
        let entries = try #require(CMSampleBufferGetSampleAttachmentsArray(sample, createIfNecessary: true))
        if !key {
            CFDictionarySetValue(unsafeBitCast(CFArrayGetValueAtIndex(entries, 0), to: CFMutableDictionary.self),
                Unmanaged.passUnretained(kCMSampleAttachmentKey_NotSync).toOpaque(), Unmanaged.passUnretained(kCFBooleanTrue).toOpaque())
        }
        if hidden { NativeEngineSamples.hide(sample) }
        return sample
    }
    private static func number(_ sample: CMSampleBuffer?) -> Int? {
        sample.map { Int((CMSampleBufferGetPresentationTimeStamp($0).seconds * 24).rounded()) }
    }

    @Test func aLaterPictureWaitsForTheSkipsOwnAndIsStillShown() throws {
        let queue = NativeEngineSampleQueue()
        queue.preparePlayingSeek(to: 20.7)
        queue.append(try Self.sample(496, decoded: 493, hidden: true), generation: 0)
        #expect(Self.number(queue.pop()) == 496, "what is only decoded never waits")
        queue.append(try Self.sample(500, decoded: 495), generation: 0)
        #expect(queue.pop() == nil, "500 would stand on the screen until 497 has come")
        queue.append(try Self.sample(498, decoded: 496), generation: 0)
        #expect(queue.pop() == nil)
        queue.append(try Self.sample(497, decoded: 497), generation: 0)
        var out: [Int?] = [], hidden = 0
        while let sample = queue.pop() { out.append(Self.number(sample)); if NativeEngineSamples.isHidden(sample) { hidden += 1 } }
        #expect(out == [500, 498, 497], "in the order they are decoded")
        #expect(hidden == 0, "none is lost")
        queue.append(try Self.sample(504, decoded: 499), generation: 0)
        #expect(Self.number(queue.pop()) == 504, "only the landing waits")
    }

    @Test func nothingWaitsWhereNothingCanComeBefore() throws {
        let key = NativeEngineSampleQueue()
        key.preparePlayingSeek(to: 20)
        key.append(try Self.sample(480, decoded: nil, key: true), generation: 0)
        #expect(Self.number(key.pop()) == 480, "a skip to a key picture is as quick as before")

        let end = NativeEngineSampleQueue()
        end.preparePlayingSeek(to: 20.7)
        end.append(try Self.sample(500, decoded: 495), generation: 0)
        #expect(end.pop() == nil)
        end.markEnded(generation: 0)
        #expect(Self.number(end.pop()) == 500, "the film ends here")

        let unknown = NativeEngineSampleQueue()
        unknown.preparePlayingSeek(to: 20.7)
        for number in 502..<511 { unknown.append(try Self.sample(number, decoded: nil), generation: 0) }
        #expect(Self.number(unknown.pop()) == 502, "nine pictures are as far as any film looks ahead")
    }

    @Test func anotherSkipForgetsTheFirst() throws {
        let queue = NativeEngineSampleQueue()
        queue.preparePlayingSeek(to: 20.7)
        let next = queue.reset()
        queue.append(try Self.sample(500, decoded: 495), generation: next)
        #expect(Self.number(queue.pop()) == 500)
    }
}
