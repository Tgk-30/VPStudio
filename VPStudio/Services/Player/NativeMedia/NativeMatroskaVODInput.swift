import Libavcodec
import Libavformat
import Libavutil

extension NativeMediaInput {
    static func openingVOD(reader: any NativeMediaByteReader, container: Container,
                           matroska: NativeMatroskaCueCatalog?) throws -> NativeMediaInput {
        guard let matroska, matroska.indexOrigin != .authored else {
            return try NativeMediaInput(reader: reader, container: container)
        }
        guard container == .matroska, matroska.ownsRecoveredIndex(for: reader),
              (1...1_000_000_000).contains(matroska.timestampScaleNanoseconds),
              try reader.size() == matroska.sourceLength else { throw Failure.unsupportedInput }
        let input = try NativeMediaInput(reader: reader, container: container)
        // FFmpeg has no seek table for these files. Seed the verified
        // on-disk video seek points in each fresh demuxer,
        // including cold fragment, converted video, and converted audio reads.
        try input.withContext { context in
            let indexedVideo = matroska.tracks.enumerated().filter { $0.element.type == 1 }
            guard indexedVideo.count == 1, let (ordinal, track) = indexedVideo.first,
                  ordinal < context.pointee.nb_streams,
                  let video = context.pointee.streams[ordinal], video.pointee.index == Int32(ordinal),
                  video.pointee.disposition & AV_DISPOSITION_ATTACHED_PIC == 0,
                  let codec = video.pointee.codecpar, codec.pointee.codec_type == AVMEDIA_TYPE_VIDEO,
                  track.codecDelayNanoseconds == 0,
                  av_cmp_q(video.pointee.time_base,
                           AVRational(num: Int32(matroska.timestampScaleNanoseconds), den: 1_000_000_000)) == 0
            else { throw Failure.unsupportedInput }
            let cues = matroska.cues.filter { $0.trackNumber == track.number }
            guard !cues.isEmpty, cues.count <= 20_000 else { throw Failure.unsupportedInput }
            for cue in cues {
                let result = av_add_index_entry(video, cue.clusterOffset, cue.start, 0, 0, AVINDEX_KEYFRAME)
                guard result >= 0 else { throw Failure.ffmpeg(result) }
            }
        }
        return input
    }
}
