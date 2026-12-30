import Darwin
import Foundation

/// Bounded local input for the same demux path as remote movies. Pin the opened
/// file across generations so a replaced or edited download cannot be spliced
/// into a playlist that describes its earlier contents.
final class NativeMediaFileReader: NativeMediaByteReader, @unchecked Sendable {
    enum Failure: Error, Equatable {
        case invalidSource, invalidExecutor, concurrentAccess, invalidSeek
        case changedRepresentation, transport, cancelled
    }

    fileprivate struct Representation: Equatable {
        let device: dev_t
        let inode: ino_t
        let length: Int64
        let modifiedSeconds: Int
        let modifiedNanoseconds: Int
        let changedSeconds: Int
        let changedNanoseconds: Int

        init(_ value: stat) {
            device = value.st_dev; inode = value.st_ino; length = value.st_size
            modifiedSeconds = value.st_mtimespec.tv_sec; modifiedNanoseconds = value.st_mtimespec.tv_nsec
            changedSeconds = value.st_ctimespec.tv_sec; changedNanoseconds = value.st_ctimespec.tv_nsec
        }
    }

    final class RepresentationPin: @unchecked Sendable {
        private let lock = NSLock()
        private var value: Representation?
        var isBound: Bool { lock.withLock { value != nil } }

        func stillDescribes(_ url: URL) -> Bool {
            isBound && (try? NativeMediaFileReader(url: url, representationPin: self)) != nil
        }

        fileprivate func accept(_ representation: Representation) throws {
            try lock.withLock {
                guard value == nil || value == representation else { throw Failure.changedRepresentation }
                value = representation
            }
        }
    }

    private let descriptor: Int32
    let representationPin: RepresentationPin
    private let sourceURL: URL
    private let scopedAccess: Bool
    private let representation: Representation
    private let workerLock = NSLock()
    private let stateLock = NSLock()
    private var terminalFailure: Failure?
    private var position: Int64 = 0

    init(url: URL, representationPin: RepresentationPin = RepresentationPin()) throws {
        guard url.isFileURL, url.host == nil || url.host == "" || url.host == "localhost",
              url.user == nil, url.password == nil, url.port == nil, url.query == nil, url.fragment == nil,
              !url.path.isEmpty, !url.path.utf8.contains(0) else { throw Failure.invalidSource }
        let scoped = url.startAccessingSecurityScopedResource()
        let fd = Darwin.open(url.path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW | O_NONBLOCK)
        guard fd >= 0 else {
            if scoped { url.stopAccessingSecurityScopedResource() }
            throw Failure.invalidSource
        }
        do {
            let value = try Self.inspect(fd)
            try representationPin.accept(value)
            descriptor = fd; sourceURL = url; scopedAccess = scoped; representation = value
            self.representationPin = representationPin
        } catch {
            Darwin.close(fd)
            if scoped { url.stopAccessingSecurityScopedResource() }
            if let failure = error as? Failure { PlaybackTrace.emit("native local input open outcome=\(failure)") }
            throw error
        }
    }

    deinit {
        Darwin.close(descriptor)
        if scopedAccess { sourceURL.stopAccessingSecurityScopedResource() }
    }

    func cancel() { stateLock.withLock { terminalFailure = .cancelled } }

    func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
        try onWorker {
            guard count > 0 else { throw Failure.invalidSeek }
            let amount = Int(min(Int64(min(count, 1_024 * 1_024)), representation.length - position))
            if amount == 0 { return 0 }
            var actual: Int
            repeat {
                try checkTerminal()
                actual = Darwin.pread(descriptor, buffer, amount, position)
            } while actual < 0 && errno == EINTR
            guard actual > 0 else { throw Failure.transport }
            position += Int64(actual)
            return actual
        }
    }

    func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 {
        try onWorker {
            let base: Int64
            switch origin {
            case SEEK_SET: base = 0
            case SEEK_CUR: base = position
            case SEEK_END: base = representation.length
            default: throw Failure.invalidSeek
            }
            let (target, overflow) = base.addingReportingOverflow(offset)
            guard !overflow, target >= 0, target <= representation.length else { throw Failure.invalidSeek }
            position = target
            return target
        }
    }

    func size() throws -> Int64 { try onWorker { representation.length } }

    private static func inspect(_ descriptor: Int32) throws -> Representation {
        var info = stat()
        guard Darwin.fstat(descriptor, &info) == 0 else { throw Failure.transport }
        guard info.st_mode & S_IFMT == S_IFREG, info.st_size >= 0 else { throw Failure.invalidSource }
        return Representation(info)
    }

    private func checkTerminal() throws {
        if let failure = stateLock.withLock({ terminalFailure }) { throw failure }
    }

    private func onWorker<T>(_ operation: () throws -> T) throws -> T {
        guard !Thread.isMainThread else { throw Failure.invalidExecutor }
        guard workerLock.try() else { throw Failure.concurrentAccess }
        defer { workerLock.unlock() }
        try checkTerminal()
        do {
            guard try Self.inspect(descriptor) == representation else { throw Failure.changedRepresentation }
            let result = try operation()
            guard try Self.inspect(descriptor) == representation else { throw Failure.changedRepresentation }
            try checkTerminal()
            return result
        } catch let error as Failure {
            if error != .invalidSeek {
                let failure = stateLock.withLock { terminalFailure = terminalFailure ?? error; return terminalFailure! }
                if failure != .cancelled { PlaybackTrace.emit("native local input outcome=\(failure)") }
                throw failure
            }
            throw error
        }
    }
}
