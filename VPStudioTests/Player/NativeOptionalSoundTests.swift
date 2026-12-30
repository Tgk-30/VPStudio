import AVFoundation
import CryptoKit
import Foundation
import Testing
@testable import VPStudio

/// F27: for Apple's player a piece holds the picture and every copied soundtrack. When one soundtrack stopped before
/// the film did or had a hole, the picture and all other sound were refused with it, also for a viewer who never
/// chose that soundtrack. Silent films of 20 s in ten pieces; a player only in the one test that says so.
@Suite("A soundtrack nobody asked for does not stop the picture", .serialized)
struct NativeOptionalSoundTests {
    private static let picture: Int32 = 0, first: Int32 = 1, second: Int32 = 2

    struct Film: Sendable, CustomTestStringConvertible {
        let name: String
        /// The pieces that cannot be made of its last soundtrack.
        let without: [Int]
        var testDescription: String { name }
    }
    private static let secondEnds = Film(name: "NativeSoundSecondEnds", without: [5, 6, 7, 8, 9]) // at 11 s
    private static let secondHole = Film(name: "NativeSoundSecondHole", without: [3, 4, 5])       // 7 to 12 s
    static let films = [secondEnds, secondHole]
    /// Their only soundtrack ends at 11 s: as it is; with a last packet of 5 ms, less than half a frame; and with a line of
    /// text four seconds later. Then the same in AC-3 and E-AC-3.
    static let onlySoundEnds = ["NativeSoundOnlyEnds", "NativeSoundOnlyEndsShort", "NativeSoundOnlyEndsCaption",
                                "NativeSoundOnlyEndsAC3Stereo", "NativeSoundOnlyEndsAC3Surround",
                                "NativeSoundOnlyEndsEAC3Stereo", "NativeSoundOnlyEndsEAC3Surround"]

    /// The player asks for the picture and the soundtrack it plays. Both are what they are in the undamaged film.
    @Test(arguments: films) func pictureAndTheOtherSoundAreWholeWhenTheSecondIsNot(film: Film) async throws {
        let whole = try open("NativeSoundWhole"), session = try open(film.name)
        defer { whole.stop(); session.stop() }
        _ = try await whole.start()
        _ = try await session.start()
        for sequence in 0..<10 {
            for track in [Self.picture, Self.first] {
                let made = try? await session.resource(.segment(track: track, sequence: sequence))
                let expected = try await whole.resource(.segment(track: track, sequence: sequence))
                #expect(made == expected, "piece \(sequence) of track \(track)")
            }
        }
    }

    /// The film's only soundtrack stops at 11 s, in the sixth piece. From there on it is silence, without a gap to the end.
    @Test(arguments: onlySoundEnds) func whereTheOnlySoundEndsSilenceGoesOnToTheEndOfTheFilm(film: String) async throws {
        let session = try open(film)
        defer { session.stop() }
        _ = try await session.start()
        #expect(await refused(session, track: Self.picture) == [])
        #expect(await refused(session, track: Self.first) == [])
        var pieces: [NativeFragmentTiming] = []
        for sequence in 0..<10 {
            pieces.append(try NativeFragmentTiming(fragment: try await session.resource(.segment(track: Self.first, sequence: sequence))))
        }
        for (sequence, (piece, next)) in zip(pieces, pieces.dropFirst()).enumerated() {
            // Matroska keeps whole milliseconds: 48 samples, rounded at both ends.
            #expect(abs(piece.decodeTime + piece.duration - next.decodeTime) <= 96, "between \(sequence) and \(sequence + 1)")
        }
        // Gone back to after its end was found, the sound that is there is the film's own.
        let back = try open(film)
        defer { back.stop() }
        _ = try await back.start()
        _ = try await back.resource(.segment(track: Self.first, sequence: 7))
        for sequence in [0, 4] {
            let first = try await session.resource(.segment(track: Self.first, sequence: sequence))
            #expect(try await back.resource(.segment(track: Self.first, sequence: sequence)) == first)
        }
    }

    /// The same where the app converts the picture (MPEG-2). Its packets get no piece in this run either.
    @Test func whereTheOnlySoundEndsBesideAConvertedPictureSilenceGoesOn() async throws {
        let file = try fixture("NativeSoundOnlyEndsMPEG2")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0, memoryHeadroom: { true }) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        _ = try await session.start()
        let pieces = try await count(session)
        #expect(pieces >= 4)
        #expect(await refused(session, track: Self.first, of: pieces) == [])
    }

    /// Marked as Dolby Atmos. Silence without its objects would not be what the mark says: nothing is put in its place.
    @Test func whereTheOnlySoundIsMarkedAsAtmosNothingIsPutInItsPlace() async throws {
        let session = try open("NativeSoundOnlyEndsAtmosMark")
        defer { session.stop() }
        _ = try await session.start()
        #expect(await refused(session, track: Self.first) == [5, 6, 7, 8, 9])
        #expect(await refused(session, track: Self.picture) == [])
    }

    struct DolbyFrame: Sendable, CustomTestStringConvertible {
        let kind: String, opening: String, length: Int, silence: String?
        init(_ kind: String, _ opening: String, _ length: Int, _ silence: String?) {
            self.kind = kind; self.opening = opening; self.length = length; self.silence = silence
        }
        var testDescription: String { kind }
    }
    /// The first 16 bytes of a frame, its length, and the sum of the silent frame like it. The sums come from the same
    /// steps written a second time in Python; those frames were decoded by ffmpeg with its checks on and by Apple's
    /// decoder on the Mac: every sample is zero. Without a sum, the frame has to be refused.
    static let dolbyFrames: [DolbyFrame] = [
        .init("AC-3 mono", "0b7703910c402f842bc189f6870dfbe7", 384, "95ea02ec1548b352f1e0dedf5b385b48368aad2bfc9c13e4a4d10bf842dce845"),
        .init("AC-3 2.0", "0b77e301144043e106f46370c0c0c218", 768, "828186b3a95a3b0c3e76c7754d19a6972ea5e0bcb8efb59301fbfa1744501827"),
        .init("AC-3 2.0, 44.1 kHz", "0b77ade0544043e106f575f0c0c21818", 834, "99e27cff322099350e82c98cafc5e2a7869d01ee90761e250fec5d0aee3bfd10"),
        .init("AC-3 5.1", "0b7738812440ebf8403e9d5e1861861f", 2560, "09609680c920bd45bf67c310eaec90b0685dbce94459e2cfaa8e7566f5b1bfdf"),
        .init("AC-3 5.1 with mixing and room fields", "0b77090b1e30ebd954d9ae840007dff3", 1792, "5caf4802d12507ad0b130b979cf36bab112357c6edf044ebfad2ac4673a42e9c"),
        .init("E-AC-3 mono", "0b7700bf3287c0002106a060c4fb4386", 384, "f3887d059cfdd8591c5724394febfcd124e2eac4c68381b5e5014e3dd62e0383"),
        .init("E-AC-3 2.0", "0b77017f3487c000208421083d808c06", 768, "ec9df0ff3ad72658e94b9102329e038b47085058ce4cc03f8be7f0d3b8640ae0"),
        .init("E-AC-3 2.0, 44.1 kHz", "0b7701a07487c000208421083960ae06", 834, "60cc72ea492e3c5a116b1b02395052e16ba8005b92997257b2b1ccdff6465b04"),
        .init("E-AC-3 5.1", "0b7704ff3f87c0000004000040080000", 2560, "5884348a47c4a41e8e76c27f63a918fdd7266cb92ecaf7467fddd36d80ca1498"),
        .init("E-AC-3 5.1 with mixing and room fields", "0b77037f3f86d65d8084aa8001040100", 1792, "1d66329e53f323a4fd274d78eee97198ddfb1a6788844b7b8b1904f957627994"),
        .init("E-AC-3 7.1, two frames in a packet", "0b7702ff3f87c0002000000002000000", 2308, nil),
        .init("E-AC-3 marked as Atmos", "0b7700bf3f87c41011082003ff000000", 384, nil),
        .init("AC-3 cut short", "0b7738812440ebf8403e9d5e1861861f", 2558, nil),
        .init("two mono programmes", "0b77e301144003e106f46370c0c0c218", 768, nil),
        .init("no Dolby sound", "00000000000000000000000000000000", 384, nil),
    ]

    @Test(arguments: dolbyFrames) func aSilentDolbyFrameIsLikeTheFilmsOwnOrRefused(frame: DolbyFrame) throws {
        let hex = Array(frame.opening)
        var packet = Data(stride(from: 0, to: hex.count, by: 2).compactMap { UInt8(String(hex[$0...$0 + 1]), radix: 16) })
        try #require(packet.count == 16)
        packet.append(Data(count: frame.length - packet.count))
        let unit = NativeDolbySilence.unit(like: packet)
        #expect(unit.map { SHA256.hash(data: $0).map { String(format: "%02x", $0) }.joined() } == frame.silence)
        #expect(unit == nil || unit?.count == frame.length)
    }

    /// The only soundtrack is missing from 7 to 12 s and there again after that: a fault, not an end. Nothing is put in its place.
    @Test func aHoleInTheOnlySoundIsStillRefused() async throws {
        let session = try open("NativeSoundOnlyHole")
        defer { session.stop() }
        _ = try await session.start()
        #expect(await refused(session, track: Self.picture) == [])
        #expect(await refused(session, track: Self.first) == [3, 4, 5])
    }

    /// The same film in the system's player, from 9 s to its end. Before the repair it showed one picture and stood at 9.0:
    /// the sound piece at 10 s was refused and the playlist names the sound as the default one (F27, candidate 98).
    /// Nothing can be heard, even if muting failed: the soundtrack is digital silence, made with ffmpeg's `anullsrc`
    /// (make-films.sh) and measured on this file: `ffmpeg -i NativeSoundOnlyEnds.mkv -map 0:a -af volumedetect -f null -`
    /// gives mean and maximum -91.0 dB, all 1,056,768 samples in the lowest class; the other two AAC films measure the same. The
    /// four Dolby films are encoded silence too: -120 dB at most in Apple's decoder, below the lowest step of 16 bits.
    /// What is put after it has no spectrum at all.
    @MainActor @Test(.timeLimit(.minutes(2)), arguments: onlySoundEnds) func theRealPlayerPlaysToTheEndWhereTheOnlySoundEnds(film: String) async throws {
        let session = try open(film), asked = Asked()
        defer { session.stop() }
        _ = try await session.start()
        // The app's own endpoint once more, with a list of what is asked for between it and the session.
        let endpoint = try NativeMediaLoopbackServer { resource in
            do {
                let data = try await session.resource(resource)
                asked.add(resource, made: true)
                return data
            } catch {
                if !(error is CancellationError) { asked.add(resource, made: false) }
                throw error
            }
        }
        defer { endpoint.stop() }

        let player = AVPlayer()
        player.isMuted = true
        player.volume = 0
        try #require(player.isMuted && player.currentItem == nil, "muted before there is a film")
        let item = NativeMediaVODPlayerItem(url: try await endpoint.start(), session: session)
        let output = AVPlayerItemVideoOutput(pixelBufferAttributes: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        ])
        item.add(output)
        let ended = Counter(), stalled = Counter(), failed = Counter()
        let watches = [(AVPlayerItem.didPlayToEndTimeNotification, ended), (AVPlayerItem.playbackStalledNotification, stalled),
                       (AVPlayerItem.failedToPlayToEndTimeNotification, failed)].map { name, counter in
            NotificationCenter.default.addObserver(forName: name, object: item, queue: nil) { _ in counter.add(1) }
        }
        defer {
            watches.forEach { NotificationCenter.default.removeObserver($0) }
            player.pause(); item.remove(output); player.replaceCurrentItem(with: nil)
        }
        player.replaceCurrentItem(with: item)
        try await AVPlayerEngine.waitUntilItemReady(player: player, timeout: 8)
        try #require(await AVPlayerSeekRequest(player: player, to: 9).wait(timeout: .seconds(6)) == .completed)
        player.play()

        // Until the end is reported or the clock has stood still for 12 s.
        var clock = 9.0, picture = 0.0, pictures = 0, reasons: Set<String> = []
        var moved = ContinuousClock.now
        let limit = moved + .seconds(60)
        while ended.bytes == 0, ContinuousClock.now < limit, ContinuousClock.now - moved < .seconds(12) {
            let now = player.currentTime()
            if now.seconds > clock + 0.01 { clock = now.seconds; moved = .now }
            var shown = CMTime.invalid
            if output.hasNewPixelBuffer(forItemTime: now),
               output.copyPixelBuffer(forItemTime: now, itemTimeForDisplay: &shown) != nil, shown.seconds > picture {
                picture = shown.seconds; pictures += 1
            }
            if player.timeControlStatus == .waitingToPlayAtSpecifiedRate, let reason = player.reasonForWaitingToPlay {
                reasons.insert(reason.rawValue)
            }
            try await Task.sleep(for: .milliseconds(15))
        }
        // No address: the item's log holds the endpoint's.
        let errors = Set((item.errorLog()?.events ?? []).map { "\($0.errorDomain) \($0.errorStatusCode)" }).sorted()
        let seen = "clock=\(clock) picture=\(picture) pictures=\(pictures) end=\(ended.bytes) failed=\(failed.bytes) stalls=\(stalled.bytes) "
            + "waiting=\(reasons.sorted()) status=\(item.status.rawValue) code=\((item.error as NSError?)?.code ?? 0) errors=\(errors) "
            + "sound made=\(asked.pieces(Self.first, made: true)) refused=\(asked.pieces(Self.first, made: false)) "
            + "picture made=\(asked.pieces(Self.picture, made: true)) refused=\(asked.pieces(Self.picture, made: false))"

        #expect(player.isMuted)
        #expect(asked.pieces(Self.first, made: true).contains(9), "the sound was not asked for after its end: \(seen)")
        #expect(asked.pieces(Self.first, made: false) == [] && asked.pieces(Self.picture, made: false) == [], "\(seen)")
        #expect(ended.bytes == 1 && failed.bytes == 0 && clock > 19.5 && picture > 19.5, "\(seen)")
    }

    /// The faulty soundtrack is never delivered in part or in the wrong place: asked for, it is refused as before.
    @Test(arguments: films) func theFaultySoundIsStillRefusedWhenItIsAskedFor(film: Film) async throws {
        let session = try open(film.name)
        defer { session.stop() }
        _ = try await session.start()
        #expect(await refused(session, track: Self.second) == film.without)
        // And not because of what was asked before: the picture first, then the sound.
        let again = try open(film.name)
        defer { again.stop() }
        _ = try await again.start()
        #expect(await refused(again, track: Self.picture) == [])
        #expect(await refused(again, track: Self.second) == film.without)
    }

    /// The faulty soundtrack is asked for first. What was made beside it is kept and not read a second time.
    @Test func thePictureMadeBesideARefusedSoundIsKept() async throws {
        let session = try open(Self.secondEnds.name)
        defer { session.stop() }
        _ = try await session.start()
        // `start` alone makes no piece. This one gives the watch a time to compare.
        _ = try await session.resource(.segment(track: Self.picture, sequence: 0))
        let before = session.snapshot, progress = try #require(before.lastGenerationUptime)
        await #expect(throws: (any Error).self) { try await session.resource(.segment(track: Self.second, sequence: 6)) }
        let made = session.snapshot.generations
        #expect(made == before.generations + 1, "the picture beside it was not made")
        // The player asks for refused sound again and again. That is no progress: it must not put off the watch that ends a standstill.
        #expect(session.snapshot.lastGenerationUptime == progress)
        _ = try await session.resource(.segment(track: Self.picture, sequence: 6))
        _ = try await session.resource(.segment(track: Self.first, sequence: 6))
        #expect(session.snapshot.generations == made)
    }

    /// Resumed at 15 s, after the second soundtrack or the only one has ended, and just before that at 9 s.
    @Test func aFilmOpensAfterItsSecondSoundOrItsOnlyOneHasEnded() async throws {
        let session = try open(Self.secondEnds.name)
        defer { session.stop() }
        _ = try await session.start(preparingSourceTime: 15)
        _ = try await session.resource(.segment(track: Self.picture, sequence: 7))
        for place in [9.0, 15] {
            let silent = try open("NativeSoundOnlyEnds")
            defer { silent.stop() }
            _ = try await silent.start(preparingSourceTime: place)
            _ = try await silent.resource(.segment(track: Self.first, sequence: 7))
        }
        // The same place in a hole: what the film starts with has to be there.
        let hole = try open("NativeSoundOnlyHole")
        defer { hole.stop() }
        await #expect(throws: (any Error).self) { _ = try await hole.start(preparingSourceTime: 9) }
    }

    /// The second soundtrack lies four seconds behind its picture in the file. It is there, so it is not lost. One
    /// piece is made in a second go; from then on the soundtrack is waited for, and the film is not read twice.
    @Test func aSoundFarBehindItsPictureIsStillFound() async throws {
        let whole = try open("NativeSoundWhole"), session = try open("NativeSoundSecondFarBehind")
        defer { whole.stop(); session.stop() }
        _ = try await whole.start()
        _ = try await session.start()
        for sequence in 0..<10 {
            for track in [Self.picture, Self.first, Self.second] {
                let made = try? await session.resource(.segment(track: track, sequence: sequence))
                let expected = try await whole.resource(.segment(track: track, sequence: sequence))
                #expect(made == expected, "piece \(sequence) of track \(track)")
            }
        }
        #expect(session.snapshot.generations <= 11)
    }

    /// The same in an MP4. Its index says that the sound is there, so nothing is made twice.
    @Test func anMP4WithItsSoundFarBehindIsReadOnce() async throws {
        let whole = try open("NativeFileCaptionNamedAudio", .isoBaseMedia), session = try open("NativeSoundSecondFarBehind", .isoBaseMedia)
        defer { whole.stop(); session.stop() }
        _ = try await whole.start()
        _ = try await session.start()
        let pieces = try await count(session)
        #expect(pieces > 3)
        for sequence in 0..<pieces {
            for track in [Self.picture, Self.first, Self.second] {
                let made = try? await session.resource(.segment(track: track, sequence: sequence))
                let expected = try await whole.resource(.segment(track: track, sequence: sequence))
                #expect(made == expected, "piece \(sequence) of track \(track)")
            }
        }
        #expect(session.snapshot.generations == pieces)
    }

    /// In an MP4 whose second soundtrack ends at 6.5 of 12 s the picture and the first go on.
    @Test func anMP4GoesOnWhenItsSecondSoundEnds() async throws {
        let session = try open("NativeSoundSecondEnds", .isoBaseMedia)
        defer { session.stop() }
        _ = try await session.start()
        let pieces = try await count(session)
        #expect(await refused(session, track: Self.picture, of: pieces) == [])
        #expect(await refused(session, track: Self.first, of: pieces) == [])
        #expect(session.snapshot.generations == pieces)
        #expect(await refused(session, track: Self.second, of: pieces).contains(pieces - 1))
    }

    /// In an undamaged film every piece is still made once, with everything in it.
    @Test func anOrdinaryFilmIsReadOnce() async throws {
        let session = try open("NativeSoundWhole")
        defer { session.stop() }
        _ = try await session.start()
        for track in [Self.picture, Self.first, Self.second] { #expect(await refused(session, track: track) == []) }
        #expect(session.snapshot.generations == 10)
    }

    /// A missing soundtrack used to be looked for to the end of the film, for every piece. Now one second past the piece.
    @Test func theRestOfTheFilmIsNotReadForAMissingSound() async throws {
        let counter = Counter(), file = try fixture("NativeSoundSecondEndsHeavy")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in
            CountingReader(try NativeMediaFileReader(url: file), counter: counter)
        }
        defer { session.stop() }
        _ = try await session.start()
        let before = counter.bytes
        _ = try await session.resource(.segment(track: Self.picture, sequence: 5))
        let size = try #require(try file.resourceValues(forKeys: [.fileSizeKey]).fileSize)
        // A piece is a tenth of the film. The piece, a second more and the opening make about a fifth; to the end is half.
        #expect(counter.bytes - before < size * 35 / 100, "\(counter.bytes - before) of \(size) bytes")
    }

    private func refused(_ session: NativeMediaVODSession, track: Int32, of pieces: Int = 10) async -> [Int] {
        var result: [Int] = []
        for sequence in 0..<pieces where (try? await session.resource(.segment(track: track, sequence: sequence))) == nil { result.append(sequence) }
        return result
    }

    private func count(_ session: NativeMediaVODSession) async throws -> Int {
        let list = String(decoding: try await session.resource(.playlist(track: Self.picture)), as: UTF8.self)
        return list.components(separatedBy: "#EXTINF:").count - 1
    }

    private func open(_ name: String, _ container: NativeMediaInput.Container = .matroska) throws -> NativeMediaVODSession {
        let file = try fixture(name, container == .matroska ? "mkv" : "m4v")
        return try NativeMediaVODSession(container: container, maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
    }

    private func fixture(_ name: String, _ type: String = "mkv") throws -> URL {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let url = Bundle(for: OptionalSoundFixture.self).url(forResource: name, withExtension: type)
            ?? root.appendingPathComponent("Fixtures/NativeMedia/\(name).\(type)")
        try #require(FileManager.default.fileExists(atPath: url.path))
        return url
    }

    private final class Asked: @unchecked Sendable {
        private let lock = NSLock()
        private var list: [(resource: NativeMediaLoopbackResource, made: Bool)] = []
        func add(_ resource: NativeMediaLoopbackResource, made: Bool) { lock.withLock { list.append((resource, made)) } }
        /// The pieces of a track that were asked for and made, or refused. Each once.
        func pieces(_ track: Int32, made: Bool) -> [Int] {
            let list = lock.withLock { self.list }
            return Set(list.compactMap { entry -> Int? in
                guard entry.made == made, case .segment(track, let sequence) = entry.resource else { return nil }
                return sequence
            }).sorted()
        }
    }

    private final class Counter: @unchecked Sendable {
        private let lock = NSLock()
        private var count = 0
        var bytes: Int { lock.withLock { count } }
        func add(_ value: Int) { lock.withLock { count += value } }
    }

    private final class CountingReader: NativeMediaByteReader, @unchecked Sendable {
        private let base: NativeMediaFileReader, counter: Counter
        init(_ base: NativeMediaFileReader, counter: Counter) { self.base = base; self.counter = counter }
        func read(into buffer: UnsafeMutablePointer<UInt8>, count: Int) throws -> Int {
            let read = try base.read(into: buffer, count: count)
            counter.add(max(0, read))
            return read
        }
        func seek(to offset: Int64, relativeTo origin: Int32) throws -> Int64 { try base.seek(to: offset, relativeTo: origin) }
        func size() throws -> Int64 { try base.size() }
        func cancel() { base.cancel() }
    }
}

private final class OptionalSoundFixture {}
