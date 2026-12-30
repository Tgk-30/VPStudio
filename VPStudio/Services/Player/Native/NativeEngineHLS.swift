import CommonCrypto
import Foundation
import Libavformat
import Libavutil

/// HLS (an .m3u8 VOD) for VPStudio Player. FFmpeg's hls demuxer parses the
/// playlists and splits the segments, but it never opens anything itself:
/// its `io_open` callback lands here, and every variant playlist, key and
/// segment is read by VPStudio's own readers, with the same checks as a
/// progressive stream (public destinations only, no redirects, Privacy mode).
///
/// - A child URL keeps the parent's trust (a configured LAN server) and its
///   request headers only when it has the parent's exact origin. Anything
///   else is checked as an ordinary public stream URL, so a playlist can't
///   point playback at loopback, the LAN or a metadata endpoint.
/// - A local playlist may only reference files in its own folder.
/// - `data:`, `file:` from a remote playlist and every other scheme are refused.
/// - AES-128 segments (FFmpeg asks for `crypto+<url>` with the key and IV)
///   are decrypted here with CommonCrypto; FFmpeg's crypto protocol never runs.
final class NativeHLSSource: @unchecked Sendable {
    enum Refusal: Error, Equatable {
        case scheme, destination, outsidePlaylistFolder, malformedKey, budget, cancelled
    }

    let playlist: StreamInfo
    var playlistURL: URL { playlist.streamURL }
    private let lock = NSLock()
    private var cancelled = false
    private var live: [ObjectIdentifier: NativeHLSResource] = [:]
    private var opened = 0
    private var openingBytes = 0
    private var opening = true
    private var refused: [Refusal] = []
    private var allowance: (read: NativeMediaInput.ReadAllowance, refuse: @Sendable () -> Void)?

    /// Bounds a hostile playlist: total child opens, and bytes read by child
    /// opens (variant playlists, keys, first segments) while the input is
    /// still being inspected.
    static let maximumOpens = 50_000
    static let maximumOpeningBytes = 48 * 1_024 * 1_024

    init(playlist: StreamInfo) { self.playlist = playlist }

    /// Child URLs refused so far (tests and diagnostics; never the URLs).
    var refusals: [Refusal] { lock.withLock { refused } }
    var openCount: Int { lock.withLock { opened } }

    /// Called once the demuxer has inspected the streams.
    func finishOpening() { lock.withLock { opening = false } }

    func cancel() {
        let resources: [NativeHLSResource] = lock.withLock {
            cancelled = true
            return Array(live.values)
        }
        resources.forEach { $0.cancel() }
    }

    /// What the segments read counts against `allowance` until it is nil again. `refuse` runs when it is used up.
    func setAllowance(_ allowance: NativeMediaInput.ReadAllowance?, refuse: @escaping @Sendable () -> Void) {
        lock.withLock { self.allowance = allowance.map { ($0, refuse) } }
    }

    fileprivate func admitsRead() -> Bool {
        guard let allowance = lock.withLock({ allowance }) else { return true }
        // May wait, so not under the lock.
        if allowance.read.admits() { return true }
        allowance.refuse()
        return false
    }

    fileprivate func took(_ bytes: Int) { lock.withLock { allowance }?.read.took(bytes) }

    /// Counts bytes child opens read while the input is being inspected.
    fileprivate func admitOpeningRead(_ count: Int) -> Bool {
        lock.withLock {
            guard opening else { return true }
            openingBytes += count
            return openingBytes <= Self.maximumOpeningBytes
        }
    }

    fileprivate func close(_ resource: NativeHLSResource) {
        _ = lock.withLock { live.removeValue(forKey: ObjectIdentifier(resource)) }
        resource.cancel()
    }

    private func refuse(_ reason: Refusal) -> Refusal {
        lock.withLock { refused.append(reason) }
        PlaybackTrace.emit("native engine HLS refused a playlist entry: \(reason)")
        return reason
    }

    // MARK: Child resources

    /// The stream a child URL is read as. Trust and headers follow the origin.
    func childStream(for url: URL) throws -> StreamInfo {
        var child = playlist.withStreamURL(url)
        child.fileName = url.lastPathComponent
        child.sizeBytes = nil
        if playlist.streamURL.isFileURL {
            guard url.isFileURL else { throw refuse(.scheme) }
            let folder = playlist.streamURL.deletingLastPathComponent().standardizedFileURL.resolvingSymlinksInPath().path
            let path = url.standardizedFileURL.resolvingSymlinksInPath().path
            guard path.hasPrefix(folder.hasSuffix("/") ? folder : folder + "/") else { throw refuse(.outsidePlaylistFolder) }
            return child
        }
        guard let scheme = url.scheme?.lowercased(), scheme == "https" || scheme == "http" else { throw refuse(.scheme) }
        let sameOrigin = Self.sameOrigin(url, playlist.streamURL)
        child.isTrustedDebridDirectURL = false
        if !sameOrigin { child.requestHeaders = nil }
        if playlist.isTrustedConfiguredServerURL {
            child.isTrustedConfiguredServerURL = sameOrigin
                && PlayerStreamURLPolicy.isTrustedConfiguredServerURL(url, sameOriginAs: playlist.streamURL)
        }
        guard PlayerStreamURLPolicy.isPlayable(child), PlayerStreamURLPolicy.permitsResolvedDestination(child) else {
            throw refuse(.destination)
        }
        return child
    }

    static func sameOrigin(_ a: URL, _ b: URL) -> Bool {
        func port(_ url: URL) -> Int? { url.port ?? (url.scheme?.lowercased() == "https" ? 443 : url.scheme?.lowercased() == "http" ? 80 : nil) }
        return a.scheme?.lowercased() == b.scheme?.lowercased() && a.host?.lowercased() == b.host?.lowercased()
            && port(a) == port(b)
    }

    /// Opens one resource FFmpeg asked for. `options` are the dictionary
    /// entries hls passed (`offset`/`end_offset` for a byte range, `key`/`iv`
    /// in hex for AES-128).
    fileprivate func open(_ requested: String, options: [String: String]) throws -> NativeHLSResource {
        try lock.withLock {
            if cancelled { throw Refusal.cancelled }
            opened += 1
            if opened > Self.maximumOpens { throw Refusal.budget }
        }
        var address = requested
        var decryption: (key: [UInt8], iv: [UInt8])?
        if address.hasPrefix("crypto+") || address.hasPrefix("crypto:") {
            address.removeFirst(7)
            guard let key = options["key"].flatMap(Self.hex), key.count == 16,
                  let iv = options["iv"].flatMap(Self.hex), iv.count == 16 else { throw refuse(.malformedKey) }
            decryption = (key, iv)
        }
        guard let url = address.hasPrefix("/") ? URL(fileURLWithPath: address) : URL(string: address) else {
            throw refuse(.scheme)
        }
        let child = try childStream(for: url)
        let reader: any NativeMediaByteReader = child.streamURL.isFileURL
            ? try NativeMediaFileReader(url: child.streamURL)
            : try NativeMediaHTTPRangeReader(stream: child, representationPin: .init())
        let offset = options["offset"].flatMap(Int64.init).map { max(0, $0) } ?? 0
        let end = options["end_offset"].flatMap(Int64.init).flatMap { $0 > offset ? $0 : nil }
        // Over HTTP hls expects the context to start at the byte range; for a
        // file it seeks there itself (see hls.c open_input).
        let window = child.streamURL.isFileURL ? nil : (offset, end)
        let resource = try NativeHLSResource(source: self, reader: reader, window: window, decryption: decryption)
        let stillOpen = lock.withLock {
            guard !cancelled else { return false }
            live[ObjectIdentifier(resource)] = resource
            return true
        }
        guard stillOpen else { resource.cancel(); throw Refusal.cancelled }
        return resource
    }

    private static func hex(_ text: String) -> [UInt8]? {
        let digits = text.hasPrefix("0x") || text.hasPrefix("0X") ? String(text.dropFirst(2)) : text
        guard digits.count % 2 == 0 else { return nil }
        var bytes: [UInt8] = []
        var index = digits.startIndex
        while index < digits.endIndex {
            let next = digits.index(index, offsetBy: 2)
            guard let byte = UInt8(digits[index..<next], radix: 16) else { return nil }
            bytes.append(byte)
            index = next
        }
        return bytes
    }

    // MARK: FFmpeg callbacks

    /// Installs the callbacks on a context that hasn't been opened yet. The
    /// context keeps an unretained pointer; NativeMediaInput owns the source.
    func install(on context: UnsafeMutablePointer<AVFormatContext>) {
        context.pointee.opaque = Unmanaged.passUnretained(self).toOpaque()
        context.pointee.io_open = { context, pb, url, flags, options in
            guard let context, let pb, let url, let opaque = context.pointee.opaque else { return -Int32(EINVAL) }
            guard flags & AVIO_FLAG_WRITE == 0 else { return -Int32(EPERM) }
            let source = Unmanaged<NativeHLSSource>.fromOpaque(opaque).takeUnretainedValue()
            var values: [String: String] = [:]
            if let options {
                var entry: UnsafePointer<AVDictionaryEntry>?
                while let next = av_dict_get(options.pointee, "", entry, AV_DICT_IGNORE_SUFFIX) {
                    if let key = next.pointee.key, let value = next.pointee.value {
                        values[String(cString: key)] = String(cString: value)
                    }
                    entry = UnsafePointer(next)
                }
            }
            do {
                let resource = try source.open(String(cString: url), options: values)
                guard let io = resource.makeContext() else { source.close(resource); return -Int32(ENOMEM) }
                pb.pointee = io
                return 0
            } catch Refusal.cancelled {
                return -1_414_092_869 // AVERROR_EXIT
            } catch {
                return -Int32(EPERM)
            }
        }
        context.pointee.io_close2 = { _, pb in
            guard let pb else { return 0 }
            NativeHLSResource.release(pb)
            return 0
        }
    }
}

/// One child resource: a validated reader, optionally a byte range of it,
/// optionally AES-128-CBC decrypted.
final class NativeHLSResource: @unchecked Sendable {
    private weak var source: NativeHLSSource?
    private let reader: any NativeMediaByteReader
    private let start: Int64
    private let end: Int64?
    private var position: Int64 = 0
    private var cryptor: CCCryptorRef?
    private var plain: [UInt8] = []
    private var plainOffset = 0
    private var cipherEnded = false
    private let lock = NSLock()
    private var cancelled = false

    init(source: NativeHLSSource, reader: any NativeMediaByteReader, window: (Int64, Int64?)?,
         decryption: (key: [UInt8], iv: [UInt8])?) throws {
        self.source = source
        self.reader = reader
        start = window?.0 ?? 0
        end = window?.1
        if start > 0 { _ = try reader.seek(to: start, relativeTo: SEEK_SET) }
        if let decryption {
            var made: CCCryptorRef?
            let status = CCCryptorCreate(CCOperation(kCCDecrypt), CCAlgorithm(kCCAlgorithmAES), CCOptions(kCCOptionPKCS7Padding),
                                         decryption.key, decryption.key.count, decryption.iv, &made)
            guard status == CCCryptorStatus(kCCSuccess), let made else { throw NativeHLSSource.Refusal.malformedKey }
            cryptor = made
        }
    }

    deinit {
        if let cryptor { CCCryptorRelease(cryptor) }
    }

    func cancel() {
        lock.withLock { cancelled = true }
        reader.cancel()
    }

    /// An AVIOContext that reads this resource and owns one retain of it.
    func makeContext() -> UnsafeMutablePointer<AVIOContext>? {
        guard let buffer = av_malloc(32 * 1_024)?.assumingMemoryBound(to: UInt8.self) else { return nil }
        let opaque = Unmanaged.passRetained(self).toOpaque()
        guard let io = avio_alloc_context(buffer, 32 * 1_024, 0, opaque, { opaque, buffer, count in
            guard let opaque else { return -Int32(EINVAL) }
            return Unmanaged<NativeHLSResource>.fromOpaque(opaque).takeUnretainedValue().read(buffer, count: count)
        }, nil, { opaque, offset, whence in
            guard let opaque else { return -Int64(EINVAL) }
            return Unmanaged<NativeHLSResource>.fromOpaque(opaque).takeUnretainedValue().seek(offset, whence: whence)
        }) else {
            Unmanaged<NativeHLSResource>.fromOpaque(opaque).release()
            av_free(buffer)
            return nil
        }
        io.pointee.seekable = cryptor == nil ? AVIO_SEEKABLE_NORMAL : 0
        return io
    }

    /// io_close2: frees the context and drops its retain.
    static func release(_ io: UnsafeMutablePointer<AVIOContext>) {
        if let opaque = io.pointee.opaque {
            let resource = Unmanaged<NativeHLSResource>.fromOpaque(opaque).takeRetainedValue()
            resource.source?.close(resource)
        }
        av_free(io.pointee.buffer)
        var context: UnsafeMutablePointer<AVIOContext>? = io
        avio_context_free(&context)
    }

    private var isCancelled: Bool { lock.withLock { cancelled } }

    private func read(_ buffer: UnsafeMutablePointer<UInt8>?, count: Int32) -> Int32 {
        guard let buffer, count > 0 else { return -Int32(EINVAL) }
        if isCancelled || source?.admitsRead() == false { return -1_414_092_869 }
        do {
            let amount = cryptor == nil ? try readPlain(into: buffer, count: Int(count))
                : try readDecrypted(into: buffer, count: Int(count))
            source?.took(max(0, amount))
            if amount > 0, source?.admitOpeningRead(amount) == false { return -Int32(E2BIG) }
            return amount == 0 ? -541_478_725 : Int32(amount)
        } catch NativeMediaHTTPRangeReader.Failure.cancelled {
            return -1_414_092_869
        } catch NativeMediaFileReader.Failure.cancelled {
            return -1_414_092_869
        } catch {
            return -Int32(EIO)
        }
    }

    private func readPlain(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        var wanted = count
        if let end { wanted = Int(min(Int64(count), max(0, end - start - position))) }
        guard wanted > 0 else { return 0 }
        let amount = try reader.read(into: buffer, count: wanted)
        position += Int64(max(0, amount))
        return amount
    }

    private func readDecrypted(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        guard let cryptor else { return 0 }
        while plainOffset >= plain.count, !cipherEnded {
            plain.removeAll(keepingCapacity: true)
            plainOffset = 0
            var cipher = [UInt8](repeating: 0, count: 64 * 1_024)
            let amount = try cipher.withUnsafeMutableBufferPointer { try readPlain(into: $0.baseAddress!, count: $0.count) }
            var output = [UInt8](repeating: 0, count: max(amount, 0) + kCCBlockSizeAES128)
            var moved = 0
            let status: CCCryptorStatus
            if amount > 0 {
                status = CCCryptorUpdate(cryptor, cipher, amount, &output, output.count, &moved)
            } else {
                cipherEnded = true
                status = CCCryptorFinal(cryptor, &output, output.count, &moved)
            }
            guard status == CCCryptorStatus(kCCSuccess) else { throw NativeHLSSource.Refusal.malformedKey }
            plain.append(contentsOf: output[0..<moved])
        }
        let available = min(count, plain.count - plainOffset)
        guard available > 0 else { return 0 }
        plain.withUnsafeBufferPointer { buffer.update(from: $0.baseAddress! + plainOffset, count: available) }
        plainOffset += available
        return available
    }

    private func seek(_ offset: Int64, whence: Int32) -> Int64 {
        let origin = whence & ~AVSEEK_FORCE
        let length: Int64? = {
            if let end { return end - start }
            return try? reader.size() - start
        }()
        if origin == AVSEEK_SIZE { return cryptor == nil ? length ?? -Int64(ENOSYS) : -Int64(ENOSYS) }
        // Decrypted bytes are read once, in order.
        guard cryptor == nil else { return offset == position && origin == SEEK_SET ? position : -Int64(ESPIPE) }
        let target: Int64
        switch origin {
        case SEEK_SET: target = offset
        case SEEK_CUR: target = position + offset
        case SEEK_END:
            guard let length else { return -Int64(ENOSYS) }
            target = length + offset
        default: return -Int64(EINVAL)
        }
        guard target >= 0, length.map({ target <= $0 }) ?? true else { return -Int64(EINVAL) }
        do {
            _ = try reader.seek(to: start + target, relativeTo: SEEK_SET)
            position = target
            return target
        } catch {
            return -Int64(EIO)
        }
    }
}
