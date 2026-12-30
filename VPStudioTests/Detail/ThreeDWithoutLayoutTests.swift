#if os(visionOS)
import AVFoundation
import CoreVideo
import Foundation
import Testing
@testable import VPStudio

/// Releases that say "3D" but name no layout (YTS: "<Title> (<Year>) [3D]
/// [bluray]"): Watch in 3D counts them, the chosen release's claim sends the
/// file to VPStudio Player, and the layout is read from the picture only with a
/// clear margin. The fixture is silent: one H.264 video track, no audio.
@MainActor
@Suite("3D releases without a layout", .serialized)
struct ThreeDWithoutLayoutTests {
    // MARK: Counting rule

    @Test func aThreeDWordAfterTheTitleCountsUnlessItIsADiscOrAnaglyph() {
        func counts(_ name: String, _ title: String? = "Avatar") -> Bool {
            Fixtures.torrent(hash: name, title: name).isStereo3DRelease(forTitle: title)
        }
        #expect(counts("Avatar (2009) [3D] [bluray]"))
        #expect(counts("Avatar.2009.3D.1080p.BluRay.x264-[YTS]"))
        #expect(counts("Avatar (2009) [3D] [bluray]", nil), "no catalogue title: any 3D word")
        // A layout in the name counts as before.
        #expect(counts("Avatar.2009.3D.HSBS.1080p"))
        // Disc, MVC and anaglyph forms are not frame-packed 3D.
        for name in ["Avatar.2009.3D.BluRay.MVC.ISO", "Avatar 2009 3D BDMV", "Avatar.2009.3D.BD25",
                     "Avatar.2009.3D.BD50.Complete", "Avatar.2009.3D.1080p.AVC.REMUX",
                     "Avatar 2009 3D COMPLETE BLURAY", "Avatar.2009.3D.Anaglyph.1080p",
                     "Avatar.2009.3D.Red.Cyan.1080p", "Avatar.2009.3D.RedCyan"] {
            #expect(!counts(name), "\(name)")
        }
        #expect(!counts("Avatar.2009.1080p.BluRay.x264"))
    }

    @Test func aThreeDWordThatBelongsToTheTitleIsNotAThreeDVersion() {
        func counts(_ name: String, _ title: String) -> Bool {
            Fixtures.torrent(hash: name, title: name).isStereo3DRelease(forTitle: title)
        }
        // Catalogue title carries "3D": its 2D release is not counted, its 3D one is.
        #expect(!counts("Step.Up.3D.2010.1080p.BluRay.x264", "Step Up 3D"))
        #expect(counts("Step.Up.3D.2010.3D.1080p.BluRay.x264", "Step Up 3D"))
        #expect(counts("Step.Up.3D.2010.3D.HSBS.1080p", "Step Up 3D"))
        // Catalogue title without it: the 2D release is counted (the documented
        // risk; it then plays flat because the picture shows no eye pair).
        #expect(counts("Step.Up.3D.2010.1080p.BluRay.x264", "Step Up"))
        // The detector that routes engines by file name still says mono.
        #expect(SpatialVideoTitleDetector.stereoMode(fromTitle: "Avatar (2009) [3D] [bluray]") == .mono)
    }

    @Test func theToggleAndTheMergeUseTheSameRule() {
        let flat = Fixtures.torrent(hash: "a", title: "Avatar (2009) [1080p] [bluray]")
        let yts = Fixtures.torrent(hash: "b", title: "Avatar (2009) [3D] [bluray]")
        var options = SourceFilterOptions.default
        options.threeDOnly = true
        options.threeDTitle = "Avatar"
        #expect(SourceFilterPolicy.filtered([flat, yts], options: options).map(\.infoHash) == ["b"])
        let movie = PlaybackSourceQuery(imdbID: "tt0499549", type: .movie, season: nil, episode: nil,
                                        title: "Avatar", year: 2009)
        #expect(ThreeDReleaseSearchPolicy.merging([yts], into: [flat], for: movie).map(\.infoHash) == ["a", "b"])
    }

    // MARK: The chosen release's claim and routing

    @Test func aClaimedThreeDFileWithoutALayoutGoesToVPStudioPlayerFirst() {
        let selector = PlayerEngineSelector()
        let file = Fixtures.stream(url: "https://8.8.8.8/stream", codec: .h264, fileName: "Avatar.2009.3D.1080p.BluRay.x264.mp4")
        let claimed = file.claiming3D(from: "Avatar (2009) [3D] [bluray]", catalogueTitle: "Avatar")
        #expect(claimed.releaseClaims3D && !file.releaseClaims3D)
        #expect(claimed == file, "the claim is runtime-only, outside equality")
        #expect(selector.engineOrder(for: claimed, playbackMode: .apple) == [.ksPlayer])
        #expect(selector.engineOrder(for: claimed, playbackMode: .ksPlayerDirect) == [.ksPlayer])
        // The same file without the claim routes as it does today.
        #expect(selector.engineOrder(for: file, playbackMode: .apple) != [.ksPlayer])
        // A flat release name never claims.
        #expect(!file.claiming3D(from: "Avatar (2009) [1080p] [bluray]", catalogueTitle: "Avatar").releaseClaims3D)
    }

    // MARK: The picture comparison

    private func texture(_ x: Int, _ y: Int) -> UInt8 {
        // Blocky, deterministic detail (4-pixel cells).
        var h = UInt32(truncatingIfNeeded: (x / 4) &* 73_856_093 ^ (y / 4) &* 19_349_663)
        h ^= h >> 13; h = h &* 0x5BD1_E995; h ^= h >> 15
        return UInt8(30 + Int(h % 190))
    }

    private func buffer(width: Int = 192, height: Int = 108, _ luma: (Int, Int) -> UInt8) throws -> CVPixelBuffer {
        var made: CVPixelBuffer?
        CVPixelBufferCreate(nil, width, height, kCVPixelFormatType_32BGRA, nil, &made)
        let buffer = try #require(made)
        CVPixelBufferLockBaseAddress(buffer, [])
        defer { CVPixelBufferUnlockBaseAddress(buffer, []) }
        let base = try #require(CVPixelBufferGetBaseAddress(buffer))
        let rowBytes = CVPixelBufferGetBytesPerRow(buffer)
        for y in 0..<height {
            for x in 0..<width {
                let value = luma(x, y)
                let pixel = base.advanced(by: y * rowBytes + x * 4).assumingMemoryBound(to: UInt8.self)
                pixel[0] = value; pixel[1] = value; pixel[2] = value; pixel[3] = 255
            }
        }
        return buffer
    }

    @Test func eyePairsAreFoundAndTwoDPicturesAreDeclined() throws {
        // Side by side: the right eye is the left shifted by one cell (disparity).
        let sideBySide = try buffer { x, y in x < 96 ? texture(x, y) : texture(x - 96 + 4, y) }
        #expect(StereoLayoutGuess.verdict(for: sideBySide) == .sideBySide)
        let overUnder = try buffer { x, y in y < 54 ? texture(x, y) : texture(x + 4, y - 54) }
        #expect(StereoLayoutGuess.verdict(for: overUnder) == .overUnder)
        // A 2D picture with left-right mirror symmetry.
        let mirrored = try buffer { x, y in texture(min(x, 191 - x), y) }
        #expect(StereoLayoutGuess.verdict(for: mirrored) == .flat)
        // Black: not judged at all.
        let black = try buffer { _, _ in 0 }
        #expect(StereoLayoutGuess.verdict(for: black) == nil)
        // A horizon: smooth sky over textured ground.
        let horizon = try buffer { x, y in y < 54 ? UInt8(220 - y * 2) : texture(x, y) }
        #expect(StereoLayoutGuess.verdict(for: horizon) == .flat)
        // An ordinary 2D picture.
        let plain = try buffer { x, y in texture(x, y) }
        #expect(StereoLayoutGuess.verdict(for: plain) == .flat)
    }

    @Test func votesDecideAndAnyDoubtBetweenLayoutsDeclines() {
        #expect(StereoLayoutGuess.settle([.sideBySide, .sideBySide]) == .undecided)
        #expect(StereoLayoutGuess.settle([.sideBySide, .sideBySide, .sideBySide]) == .sideBySide)
        #expect(StereoLayoutGuess.settle([.overUnder, .flat, .overUnder, .overUnder]) == .overUnder)
        #expect(StereoLayoutGuess.settle([.sideBySide, .flat]) == .undecided, "one weak frame doesn't veto")
        #expect(StereoLayoutGuess.settle([.sideBySide, .overUnder]) == .declined)
        #expect(StereoLayoutGuess.settle(Array(repeating: .flat, count: 7)) == .undecided)
        #expect(StereoLayoutGuess.settle(Array(repeating: .flat, count: 8)) == .declined)
        #expect(StereoLayoutGuess.settle([]) == .undecided)
        #expect(StereoLayoutGuess.settle([], timedOut: true) == .declined)
        #expect(StereoLayoutGuess.settle([.sideBySide, .sideBySide], timedOut: true) == .declined)
    }

    // Grids as the comparison sees them (96 × 54 luma), one per sampled frame.
    private func grid(_ luma: (Int, Int) -> Double) -> [Double] {
        (0..<StereoLayoutGuess.gridHeight).flatMap { y in (0..<StereoLayoutGuess.gridWidth).map { x in luma(x, y) } }
    }
    private func cell(_ x: Int, _ y: Int, frame: Int) -> Double {
        Double(texture(x * 2 + frame * 1_000, y * 2))
    }
    private func sideBySideGrid(frame: Int) -> [Double] {
        grid { x, y in x < 48 ? cell(x, y, frame: frame) : cell(x - 48 + 2, y, frame: frame) }
    }
    private func overUnderGrid(frame: Int) -> [Double] {
        grid { x, y in y < 27 ? cell(x, y, frame: frame) : cell(x + 2, y - 27, frame: frame) }
    }
    private func flatGrid(frame: Int) -> [Double] { grid { x, y in cell(x, y, frame: frame) } }
    private var blackGrid: [Double] { grid { _, _ in 0 } }

    @Test func blackOpeningFramesDontUseUpTheAttempt() {
        var tally = StereoLayoutGuess.Tally()
        for _ in 0..<3 { #expect(tally.add(grid: blackGrid) == .undecided) }
        #expect(tally.verdicts.isEmpty)
        tally.add(grid: sideBySideGrid(frame: 1))
        tally.add(grid: sideBySideGrid(frame: 2))
        #expect(tally.add(grid: sideBySideGrid(frame: 3)) == .sideBySide)
    }

    @Test func aWeakFrameAmongEyePairsDoesntVeto() {
        var tally = StereoLayoutGuess.Tally()
        tally.add(grid: sideBySideGrid(frame: 1))
        #expect(tally.add(grid: flatGrid(frame: 2)) == .undecided)
        tally.add(grid: sideBySideGrid(frame: 3))
        #expect(tally.add(grid: sideBySideGrid(frame: 4)) == .sideBySide)
    }

    @Test func bothLayoutsOrEightFlatFramesDecline() {
        var mixed = StereoLayoutGuess.Tally()
        mixed.add(grid: sideBySideGrid(frame: 1))
        #expect(mixed.add(grid: overUnderGrid(frame: 2)) == .declined)
        var flat = StereoLayoutGuess.Tally()
        for frame in 1...7 { #expect(flat.add(grid: flatGrid(frame: frame)) == .undecided) }
        #expect(flat.add(grid: flatGrid(frame: 8)) == .declined)
    }

    @Test func anUnchangedPictureCountsOnce() {
        var tally = StereoLayoutGuess.Tally()
        let still = sideBySideGrid(frame: 1)
        for _ in 0..<5 { tally.add(grid: still) }
        #expect(tally.verdicts == [.sideBySide])
        #expect(tally.decision == .undecided)
        #expect(tally.finish() == .declined)
    }

    /// The acceptance fixture: a half side-by-side H.264 MP4 whose name says
    /// "3D" and no layout, with no stereo flag in the file.
    @Test func theFixturesFramesReadAsSideBySide() async throws {
        let url = try NativeEngineFixtures.url("Harbor.2009.3D.1080p.BluRay.x264.mp4")
        #expect(SpatialVideoTitleDetector.stereoMode(fromTitle: url.lastPathComponent) == .mono)
        let asset = AVURLAsset(url: url)
        #expect(try await asset.loadTracks(withMediaType: .audio).isEmpty, "the fixture must be silent")
        let track = try #require(try await asset.loadTracks(withMediaType: .video).first)
        let reader = try AVAssetReader(asset: asset)
        let output = AVAssetReaderTrackOutput(track: track, outputSettings: [
            kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA])
        reader.add(output)
        #expect(reader.startReading())
        var verdicts: [StereoLayoutGuess.Verdict] = []
        var frame = 0
        while let sample = output.copyNextSampleBuffer(), verdicts.count < 3 {
            defer { frame += 1 }
            guard frame % 24 == 0, let picture = CMSampleBufferGetImageBuffer(sample) else { continue }
            if let verdict = StereoLayoutGuess.verdict(for: picture) { verdicts.append(verdict) }
        }
        reader.cancelReading()
        #expect(StereoLayoutGuess.settle(verdicts) == .sideBySide, "\(verdicts)")
    }

    // MARK: Through the title page

    private actor YTSIndexer: TorrentIndexer {
        nonisolated let name = "YTS-style fixture"
        let flat: TorrentResult
        let stereo: TorrentResult
        let threeDText: String
        private(set) var asked: [String] = []

        init(flat: TorrentResult, stereo: TorrentResult, threeDText: String) {
            self.flat = flat; self.stereo = stereo; self.threeDText = threeDText
        }

        func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] { [flat] }

        func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
            asked.append(query)
            return query == threeDText ? [stereo] : [flat]
        }
    }

    @Test func theTitlePageCountsAndShowsAThreeDRowWithoutALayout() async throws {
        let flat = Fixtures.torrent(hash: String(repeating: "a", count: 40), title: "Harbor (2009) [1080p] [bluray]")
        let stereo = Fixtures.torrent(hash: String(repeating: "c", count: 40), title: "Harbor (2009) [3D] [bluray]")
        let movie = PlaybackSourceQuery(imdbID: "tt0499549", type: .movie, season: nil, episode: nil, title: "Harbor", year: 2009)
        let threeDText = ThreeDReleaseSearchPolicy.query(for: movie).text
        let indexer = YTSIndexer(flat: flat, stereo: stereo, threeDText: threeDText)
        let database = IsolatedAppState.migratedDatabase()
        let app = IsolatedAppState.make(database: database)
        let manager = IndexerManager(database: database, secretStore: TestSecretStore(), indexers: [indexer], hasInitialized: true)
        let model = DetailViewModel(appState: app, indexerManager: manager, downloadManager: StubDownloadManager())
        defer { model.cancelInFlightWork() }
        model.mediaItem = MediaItem(id: "tt0499549", type: .movie, title: "Harbor", year: 2009)

        await model.searchTorrents()
        #expect(model.torrentSearch.results.map(\.infoHash) == [flat.infoHash])

        model.setWatchesIn3D(true)
        let deadline = ContinuousClock.now + .seconds(10)
        while ContinuousClock.now < deadline,
              !(await indexer.asked.contains(threeDText) && !model.isLoadingTorrents && model.threeDVersionCount == 1) {
            try? await Task.sleep(for: .milliseconds(20))
        }
        #expect(model.threeDVersionCount == 1)
        #expect(model.torrentSearch.results.map(\.infoHash) == [stereo.infoHash],
                "\(model.torrentSearch.results.map(\.title))")
        model.setWatchesIn3D(false)
    }
}
#endif
