import Foundation

/// One pinned file, potentially several independent cursors. Creating a
/// cursor must not perform IO; cancel() must interrupt an in-flight read.
protocol NativeSourceInput: AnyObject, Sendable {
    func makeReader() throws -> any NativeMediaByteReader
}

enum NativeSourceFailure: LocalizedError, Equatable, Sendable {
    case sourceRemoved, authentication, notFound, unreachable, timedOut, rangeUnsupported, changed, invalidSeek, cancelled, blocked

    var errorDescription: String? {
        switch self {
        case .sourceRemoved: "This source is no longer saved. Add it again in Sources to play this file."
        case .authentication: "Sign in to the server again, then reopen this file."
        case .notFound: "This file is no longer available. Choose another file."
        case .unreachable: "Can’t reach the server. Check your connection, then try again."
        case .timedOut: "The server took too long to respond. Try again."
        case .rangeUnsupported: "This file can’t be read in sections. Download it before playing."
        case .changed: "The file changed. Reopen it to play the latest copy."
        case .invalidSeek: "Can’t reach that point in this file. Choose another position."
        case .cancelled: "Opening the file was cancelled."
        case .blocked: "This source can’t be opened. Check its settings or choose another file."
        }
    }
}

/// One exclusive non-main worker owns read/seek/size. Cancellation may arrive
/// from another thread; implementations retain their source validation/pin.
protocol NativeMediaByteReader: AnyObject, Sendable {
    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int
    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64
    func size() throws -> Int64
    func cancel()
}

/// Explicitly widen sequential read-ahead only after the owning demux worker
/// has reached its requested playback interval. Metadata must not opt in.
protocol NativeMediaReadAheadControlling: NativeMediaByteReader {
    var maximumReadAheadBytes: Int { get }
    func setReadAhead(bytes: Int) throws
}
