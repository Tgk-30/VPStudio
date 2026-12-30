import Foundation
import Libavfilter
import Libavutil
import Libswscale

/// Bob-weaver deinterlacing (FFmpeg `bwdif`, LGPL) for interlaced sources:
/// DVD and broadcast 576i/480i, 1080i. Field mode outputs one picture per
/// field, so 25i/30i plays as smooth 50p/60p, as a TV would show it.
/// Progressive pictures inside the stream pass through untouched
/// (`deint=interlaced`).
final class NativeEngineDeinterlacer {
    enum Failure: Error { case unavailable, ffmpeg(Int32) }

    private var graph: UnsafeMutablePointer<AVFilterGraph>?
    private var source: UnsafeMutablePointer<AVFilterContext>?
    private var sink: UnsafeMutablePointer<AVFilterContext>?
    private var output: UnsafeMutablePointer<AVFrame>?
    private var unpacker: OpaquePointer?
    private var key: (width: Int32, height: Int32, format: Int32)?
    private let timeBase: AVRational
    private let aspect: AVRational

    init(timeBase: AVRational, sampleAspect: AVRational) {
        self.timeBase = timeBase
        aspect = sampleAspect.num > 0 && sampleAspect.den > 0 ? sampleAspect : AVRational(num: 1, den: 1)
        output = av_frame_alloc()
    }

    deinit {
        avfilter_graph_free(&graph)
        av_frame_free(&output)
        sws_freeContext(unpacker)
    }

    func reset() {
        avfilter_graph_free(&graph)
        source = nil; sink = nil; key = nil
    }

    /// Time base of emitted pictures (field mode halves the source's).
    var outputTimeBase: AVRational {
        guard let sink else { return timeBase }
        return av_buffersink_get_time_base(sink)
    }

    /// The emitted picture is valid only during the call. bwdif looks one
    /// frame ahead; drain it on EOF or a format boundary, not on a seek.
    func process(_ frame: UnsafeMutablePointer<AVFrame>, emit: (UnsafeMutablePointer<AVFrame>) throws -> Void) throws {
        var unpacked: UnsafeMutablePointer<AVFrame>?
        defer { av_frame_free(&unpacked) }
        if frame.pointee.format == AV_PIX_FMT_VIDEOTOOLBOX.rawValue {
            unpacked = try planarCopy(of: frame)
        }
        let picture = unpacked ?? frame
        if let key, key != (picture.pointee.width, picture.pointee.height, picture.pointee.format) {
            try finish(emit: emit)
        }
        try configure(for: picture)
        guard let source else { throw Failure.unavailable }
        try check(av_buffersrc_add_frame_flags(source, picture, Int32(AV_BUFFERSRC_FLAG_KEEP_REF)))
        try receive(emit: emit)
    }

    func finish(emit: (UnsafeMutablePointer<AVFrame>) throws -> Void) throws {
        guard let source else { return }
        defer { reset() }
        try check(av_buffersrc_add_frame_flags(source, nil, 0))
        try receive(emit: emit)
    }

    private func receive(emit: (UnsafeMutablePointer<AVFrame>) throws -> Void) throws {
        guard let sink, let output else { throw Failure.unavailable }
        while true {
            let status = av_buffersink_get_frame(sink, output)
            if status == -Int32(EAGAIN) || status == NativeEngineAudioDecoder.AVERROR_EOF_VALUE { return }
            try check(status)
            defer { av_frame_unref(output) }
            try emit(output)
        }
    }

    /// If field flags first arrive after VideoToolbox opened, bwdif needs
    /// planar samples, not a CVPixelBuffer or bi-planar NV12/P010. No resize.
    private func planarCopy(of frame: UnsafeMutablePointer<AVFrame>) throws -> UnsafeMutablePointer<AVFrame> {
        var transfer = av_frame_alloc(), buffer = av_frame_alloc()
        defer { av_frame_free(&transfer); av_frame_free(&buffer) }
        guard let downloaded = transfer, let planar = buffer else { throw Failure.unavailable }
        try check(av_hwframe_transfer_data(downloaded, frame, 0))
        let input = AVPixelFormat(rawValue: downloaded.pointee.format)
        guard input == AV_PIX_FMT_NV12 || input == AV_PIX_FMT_P010LE else { throw Failure.unavailable }
        let target = input == AV_PIX_FMT_P010LE ? AV_PIX_FMT_YUV420P10LE : AV_PIX_FMT_YUV420P
        let width = downloaded.pointee.width, height = downloaded.pointee.height
        unpacker = sws_getCachedContext(unpacker, width, height, input, width, height, target,
                                        SWS_POINT | SWS_BITEXACT, nil, nil, nil)
        guard let unpacker else { throw Failure.unavailable }
        planar.pointee.format = target.rawValue
        planar.pointee.width = width
        planar.pointee.height = height
        try check(av_frame_get_buffer(planar, 32))
        try check(sws_scale_frame(unpacker, planar, downloaded))
        try check(av_frame_copy_props(planar, frame))
        buffer = nil
        return planar
    }

    private func configure(for frame: UnsafeMutablePointer<AVFrame>) throws {
        let current = (frame.pointee.width, frame.pointee.height, frame.pointee.format)
        if let key, key == current, graph != nil { return }
        reset()
        guard let bufferFilter = avfilter_get_by_name("buffer"),
              let sinkFilter = avfilter_get_by_name("buffersink"),
              let bwdif = avfilter_get_by_name("bwdif"), let graph = avfilter_graph_alloc() else { throw Failure.unavailable }
        self.graph = graph
        let arguments = "video_size=\(current.0)x\(current.1):pix_fmt=\(current.2):time_base=\(timeBase.num)/\(timeBase.den)"
            + ":pixel_aspect=\(aspect.num)/\(aspect.den)"
        var sourceContext: UnsafeMutablePointer<AVFilterContext>?
        var sinkContext: UnsafeMutablePointer<AVFilterContext>?
        var deinterlace: UnsafeMutablePointer<AVFilterContext>?
        try check(avfilter_graph_create_filter(&sourceContext, bufferFilter, "in", arguments, nil, graph))
        try check(avfilter_graph_create_filter(&deinterlace, bwdif, "deinterlace", "mode=send_field:parity=auto:deint=interlaced", nil, graph))
        try check(avfilter_graph_create_filter(&sinkContext, sinkFilter, "out", nil, nil, graph))
        try check(avfilter_link(sourceContext, 0, deinterlace, 0))
        try check(avfilter_link(deinterlace, 0, sinkContext, 0))
        try check(avfilter_graph_config(graph, nil))
        source = sourceContext; sink = sinkContext
        key = current
    }

    private func check(_ code: Int32) throws { if code < 0 { throw Failure.ffmpeg(code) } }
}
