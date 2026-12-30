import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Native bridged chapters", .serialized)
struct NativeMatroskaChaptersTests {
    private func fixture(_ name: String, extension suffix: String = "mkv") throws -> URL {
        let bundleURL = Bundle(for: NativeChapterBundleMarker.self).url(forResource: name, withExtension: suffix)
        let sourceURL = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Fixtures/NativeMedia/\(name).\(suffix)")
        return try #require(bundleURL ?? (FileManager.default.fileExists(atPath: sourceURL.path) ? sourceURL : nil))
    }

    @MainActor @Test func coldResumeDoesNotOffsetAuthoredChaptersOrTheirSkipTarget() async throws {
        let url = try fixture("NativeMediaAuthoredChapters")
        let session = try NativeMediaVODSession { _ in try NativeMediaFileReader(url: url) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 6.125)
        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let chapters = try #require(item.authoredChapters)
        #expect(chapters.map(\.title) == ["Opening Titles", "Across the Harbor", "Closing Credits"])
        #expect(chapters.map(\.startTime) == [0, 6.125, 11])
        #expect(chapters.map(\.endTime) == [6.125, 11, 16])
        #expect(session.snapshot.generations == 2)
        let playlist = String(decoding: try await session.resource(.playlist(track: 0)), as: UTF8.self)
        #expect(playlist.contains("#EXT-X-START:TIME-OFFSET=6.125000,PRECISE=YES"))
        #expect(playlist.contains("#EXT-X-ENDLIST"))

        let engine = VPPlayerEngine()
        engine.duration = 16
        engine.loadChapters(chapters)
        engine.currentTime = 1.5
        #expect(engine.currentChapter(at: 1.5)?.title == "Opening Titles")
        #expect(engine.nextChapterTime() == 6.125)
        let markers = PlayerSkipMarkerPolicy.markers(chapters: engine.chapters.map {
            ($0.title, $0.startTime, $0.endTime)
        }, duration: engine.duration)
        let intro = try #require(PlayerSkipMarkerPolicy.activeMarker(at: 1.5, in: markers))
        #expect(intro.kind == .intro)
        #expect(PlayerSkipMarkerPolicy.skipTarget(for: intro, duration: engine.duration) == 6.125)
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 6.125, in: markers) == nil)
        #expect(engine.currentChapter(at: 6.125)?.title == "Across the Harbor")

        await session.shutdown()
        #expect(item.authoredChapters == nil)
    }

    @MainActor @Test func chapterlessSourceDoesNotReuseThePreviousMoviesChapters() async throws {
        let url = try fixture("NativeMediaProducer")
        let session = try NativeMediaVODSession { _ in try NativeMediaFileReader(url: url) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 0)
        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let engine = VPPlayerEngine()
        engine.loadChapters([.init(id: 0, title: "Previous intro", startTime: 0, endTime: 20)])
        engine.loadChapters(try #require(item.authoredChapters))
        #expect(engine.chapters.isEmpty)
        #expect(engine.nextChapterTime() == nil)
    }

    @MainActor @Test func indexedISOMovieKeepsChaptersAndCaptionsOnTheResumeClock() async throws {
        let url = try fixture("NativeMediaISOAuthoredChapters", extension: "mp4")
        let session = try NativeMediaVODSession(container: .isoBaseMedia) { _ in try NativeMediaFileReader(url: url) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 6.125, verifiesAuthoredCaptionsAtStartup: true,
                                                requiresPacketPreservation: true)
        let playlist = String(decoding: try await session.resource(.playlist(track: 0)), as: UTF8.self)
        let captions = String(decoding: try await session.resource(.subtitle(track: 1, sequence: 6)), as: UTF8.self)
        #expect(playlist.contains("#EXT-X-START:TIME-OFFSET=6.125000,PRECISE=YES"))
        #expect(captions.contains("Independent English captions"))
        #expect(session.snapshot.videoEncodingAttempts == 0)

        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let chapters = try #require(item.authoredChapters)
        #expect(chapters.map(\.title) == ["Opening Titles", "Across the Harbor", "Closing Credits"])
        #expect(chapters.map(\.startTime) == [0, 6.125, 9.75])
        #expect(chapters.map(\.endTime) == [6.125, 9.75, 12])
        let engine = VPPlayerEngine()
        engine.duration = 12
        engine.loadChapters(chapters)
        #expect(engine.currentChapter(at: 6.125)?.title == "Across the Harbor")
        let markers = PlayerSkipMarkerPolicy.markers(chapters: chapters.map {
            ($0.title, $0.startTime, $0.endTime)
        }, duration: engine.duration)
        let intro = try #require(PlayerSkipMarkerPolicy.activeMarker(at: 1.5, in: markers))
        #expect(intro.kind == .intro && PlayerSkipMarkerPolicy.skipTarget(for: intro, duration: 12) == 6.125)
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 6.125, in: markers) == nil)
        await session.shutdown()
        #expect(item.authoredChapters == nil)
    }

    @MainActor @Test func inspectedChapterlessISOProvidesAnEmptyInventory() async throws {
        let url = try fixture("WatchTogetherSilent", extension: "mp4")
        let session = try NativeMediaVODSession(container: .isoBaseMedia) { _ in try NativeMediaFileReader(url: url) }
        defer { session.stop() }
        let endpoint = try await session.start(requiresPacketPreservation: true)
        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        #expect(item.authoredChapters?.isEmpty == true)
    }

    @MainActor @Test(arguments: [false, true])
    func quickTimeChapterTrackPreservesChaptersWithoutBecomingAnotherSubtitle(middle: Bool) async throws {
        let url = try fixture(middle ? "NativeMediaISOMiddleChapterTrack" : "NativeMediaISOChapterTrack", extension: "mp4")
        let session = try NativeMediaVODSession(container: .isoBaseMedia) { _ in try NativeMediaFileReader(url: url) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 6.125, verifiesAuthoredCaptionsAtStartup: true,
                                                requiresPacketPreservation: true)
        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let chapters = try #require(item.authoredChapters)
        #expect(chapters.map(\.title) == ["Opening Titles", "Across the Harbor", "Closing Credits"])
        #expect(chapters.map(\.startTime) == [0, 6.125, 9.75])
        #expect(chapters.map(\.endTime) == [6.125, 9.75, 12])
        #expect(session.snapshot.videoEncodingAttempts == 0)
        let master = String(decoding: try await session.resource(.master), as: UTF8.self)
        #expect(master.components(separatedBy: "TYPE=SUBTITLES").count == 3)
        let english = String(decoding: try await session.resource(.subtitle(track: middle ? 2 : 1, sequence: 6)), as: UTF8.self)
        let french = String(decoding: try await session.resource(.subtitle(track: middle ? 3 : 2, sequence: 6)), as: UTF8.self)
        #expect(english.contains("Independent English captions"))
        #expect(french.contains("Sous-titres français indépendants"))
        await session.shutdown()
    }

    @MainActor @Test func unassociatedTextIsNotSilentlyDroppedAsChapterMetadata() async throws {
        let url = try fixture("NativeMediaISOChapterTrack", extension: "mp4")
        var bytes = try Data(contentsOf: url)
        // Change only the fixture's three 'chap' references to an unknown
        // atom. Track 4 still has exactly the same type, samples and bytes.
        let reference = Data([0, 0, 0, 12, 0x63, 0x68, 0x61, 0x70, 0, 0, 0, 4])
        var changed = 0
        while let range = bytes.range(of: reference) {
            let kind = range.lowerBound + 4 ..< range.lowerBound + 8
            bytes.replaceSubrange(kind, with: "free".utf8)
            changed += 1
        }
        try #require(changed == 3)
        let copy = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        try bytes.write(to: copy)
        defer { try? FileManager.default.removeItem(at: copy) }
        let session = try NativeMediaVODSession(container: .isoBaseMedia) { _ in try NativeMediaFileReader(url: copy) }
        defer { session.stop() }
        do {
            _ = try await session.start(requiresPacketPreservation: true)
            Issue.record("An unproved text track was omitted from the native inventory.")
        } catch {
            #expect(session.authoredChapters == nil)
        }
        await session.shutdown()
    }

    @Test func chapterRangesUseDeclaredTimebaseAndStayInsideMovieDuration() throws {
        let tail = try #require(NativeMediaChapter(index: 2, title: " \n ", start: 153,
            end: 500, numerator: 2, denominator: 50, duration: 16))
        #expect(abs(tail.startTime - 6.12) < 0.000_001)
        #expect(tail.endTime == 16)
        #expect(tail.title == "Chapter 3")
        for (start, end, num, den) in [(-1, 200, 1, 100), (0, 0, 1, 100), (0, 200, 0, 100),
                                      (0, 200, 1, 0), (100, 100, 1, 100), (1600, 1700, 1, 100)] {
            #expect(NativeMediaChapter(index: 0, title: "Intro", start: Int64(start), end: Int64(end),
                numerator: Int32(num), denominator: Int32(den), duration: 16) == nil)
        }
    }
}

private final class NativeChapterBundleMarker {}
