import AudioToolbox
import CoreMedia
import Foundation
import Observation
import os

/// Optional gain for the native decoder's interleaved float PCM only. The
/// ordinary volume, format, channel layout and renderer clock are independent.
@MainActor @Observable
final class PlayerPCMBoost {
    enum Route {
        case system, waiting, noAudio, passthrough, decoded

        var reason: String? {
            switch self {
            case .system: "Volume boost requires audio decoded by VPStudio Player."
            case .waiting: "Wait for audio to be ready."
            case .noAudio: "No decoded audio track is available."
            case .passthrough: "Audio is sent directly to the system and can’t be boosted."
            case .decoded: nil
            }
        }
    }

    private struct State: Sendable {
        var revision: UInt64 = 0
        var target: Float = 1
        var gain: Float = 1
        var end = CMTime.invalid
        var channels: UInt32 = 0
        var rate: Double = 0
    }

    private(set) var level: Float = 1
    private nonisolated let state = OSAllocatedUnfairLock(initialState: State())

    func set(_ value: Float, route: Route) {
        guard route == .decoded, (1...2).contains(value) else { return }
        if value == 1 { reset(); return }
        // A control change is not an interruption: an in-flight buffer still
        // publishes the gain the next one must start from.
        state.withLock { $0.target = value }
        level = value
    }

    func reset(interrupted: Bool = false) {
        state.withLock { state in
            if interrupted { state = State(revision: state.revision &+ 1) }
            else { state.target = 1 }
        }
        level = 1
    }

    /// Called only on the serial audio feed, after episode trimming and before
    /// any time offset. After the release, Off never inspects or copies PCM.
    nonisolated func apply(to source: CMSampleBuffer) -> CMSampleBuffer {
        let snapshot = state.withLock { $0 }
        guard snapshot.target > 1 || snapshot.gain > 1 else { return source }
        guard let description = CMSampleBufferGetFormatDescription(source),
              let format = CMAudioFormatDescriptionGetStreamBasicDescription(description)?.pointee,
              format.mFormatID == kAudioFormatLinearPCM,
              format.mFormatFlags == kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
              format.mBitsPerChannel == 32, format.mFramesPerPacket == 1,
              (1...6).contains(format.mChannelsPerFrame),
              format.mBytesPerFrame == format.mChannelsPerFrame * 4,
              format.mBytesPerPacket == format.mBytesPerFrame,
              (8_000...384_000).contains(format.mSampleRate),
              CMSampleBufferDataIsReady(source), let data = CMSampleBufferGetDataBuffer(source) else { return source }

        let start = CMSampleBufferGetPresentationTimeStamp(source)
        let count = CMSampleBufferGetNumSamples(source)
        let length = CMBlockBufferGetDataLength(data)
        guard start.isNumeric, count > 0, count <= Int.max / Int(format.mBytesPerFrame),
              length == count * Int(format.mBytesPerFrame) else { return source }
        let joined = snapshot.rate == format.mSampleRate && snapshot.channels == format.mChannelsPerFrame
            && snapshot.end == start
        if !joined, snapshot.target == 1 {
            // A seek or format change has already interrupted the sound.
            state.withLock { state in
                guard state.revision == snapshot.revision else { return }
                state.gain = 1
                state.end = .invalid
            }
            return source
        }

        var copy: CMBlockBuffer?
        var address: UnsafeMutablePointer<Int8>?
        var contiguous = 0
        guard CMBlockBufferCreateContiguous(allocator: nil, sourceBuffer: data, blockAllocator: nil,
            customBlockSource: nil, offsetToData: 0, dataLength: length, flags: kCMBlockBufferAlwaysCopyDataFlag,
            blockBufferOut: &copy) == noErr, let copy,
              CMBlockBufferGetDataPointer(copy, atOffset: 0, lengthAtOffsetOut: &contiguous,
                totalLengthOut: nil, dataPointerOut: &address) == noErr, contiguous == length,
              let address else { return source }

        let samples = UnsafeMutableRawPointer(address).bindMemory(to: Float.self, capacity: length / 4)
        let gain = Self.limit(samples, count: count, channels: Int(format.mChannelsPerFrame),
            rate: format.mSampleRate, target: snapshot.target, previous: joined ? snapshot.gain : 1)
        var output: CMSampleBuffer?
        guard CMAudioSampleBufferCreateReadyWithPacketDescriptions(allocator: nil, dataBuffer: copy,
            formatDescription: description, sampleCount: count, presentationTimeStamp: start,
            packetDescriptions: nil, sampleBufferOut: &output) == noErr, let output,
              CMSampleBufferGetDuration(output) == CMSampleBufferGetDuration(source) else { return source }
        // Includes the episode end trim applied by PresentationLimit.
        CMPropagateAttachments(source, destination: output)
        let end = start + CMSampleBufferGetDuration(source)
        let current = state.withLock { state in
            guard state.revision == snapshot.revision else { return false }
            state.gain = gain
            state.channels = format.mChannelsPerFrame
            state.rate = format.mSampleRate
            state.end = end
            return true
        }
        return current ? output : source
    }

    /// A single gain for all channels in a frame preserves their balance.
    /// Immediate peak protection and an 80 ms ramp per unit of gain, with no lookahead
    /// or added samples. Never treat a buffer join as a new attack.
    private nonisolated static func limit(_ samples: UnsafeMutablePointer<Float>, count: Int, channels: Int,
                                          rate: Double, target: Float, previous: Float) -> Float {
        let step = Float(1 / (0.080 * rate))
        var gain = previous
        for frame in 0..<count {
            gain = gain > target ? max(target, gain - step) : min(target, gain + step)
            // The rest of the independent copy is already at unity.
            if target == 1, gain <= 1 { return 1 }
            let first = frame * channels
            var peak: Float = 0
            for i in first..<(first + channels) {
                if !samples[i].isFinite { samples[i] = 0 }
                peak = max(peak, abs(samples[i]))
            }
            if peak * gain > 0.98 { gain = 0.98 / peak }
            for i in first..<(first + channels) { samples[i] *= gain }
        }
        return gain
    }
}
