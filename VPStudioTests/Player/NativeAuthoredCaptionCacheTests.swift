import Foundation
import Testing
@testable import VPStudio

private final class IndexedCaptionFixtureMarker: NSObject {}

@Suite("Authored native caption source cache")
struct NativeAuthoredCaptionCacheTests {
    private let body = Data("WEBVTT\nX-TIMESTAMP-MAP=LOCAL:00:00:50.083,MPEGTS:4507470\n\ncue11\n00:00:50.083 --> 00:00:55.083\nEnglish cue 11\n\n".utf8)

    private func entry(track: Int32 = 2, sequence: Int = 25, interval: Range<Double> = 50..<52,
                       offset: Double = 0.083, data: Data? = nil) throws -> NativeAuthoredCaptionCache.Entry {
        try #require(.init(webVTT: data ?? body, track: track, sequence: sequence,
                           sourceInterval: interval, clockOffset: offset))
    }

    @Test func actualAuthoredClockAndCompleteCueBoundsSurviveMissingNativeCallbacks() throws {
        var cache = NativeAuthoredCaptionCache()
        for sequence in 25...27 {
            #expect(cache.retain(try entry(sequence: sequence, interval: Double(sequence * 2)..<Double(sequence * 2 + 2))))
        }
        for time in [50.0, 51.75, 53.833, 54.999] {
            #expect(cache.presentation(track: 2, at: time)?.text == "English cue 11")
        }
        #expect(cache.presentation(track: 2, at: 55)?.text == nil)
        #expect(cache.presentation(track: 2, at: 55) != nil)
        #expect(cache.presentation(track: 2, at: 49.999) == nil)
        #expect(cache.presentation(track: 2, at: 56) == nil)
        #expect(cache.presentation(track: 2, at: .nan) == nil)
    }

    @Test func coverageDistinguishesAnAuthoredGapFromAnUnavailableSegment() throws {
        var cache = NativeAuthoredCaptionCache()
        #expect(cache.retain(try entry(data: Data("WEBVTT\n\n".utf8))))
        let visible = cache.presentation(track: 2, at: 51)
        let gap = try #require(visible)
        #expect(gap.text == nil && gap.track == 2 && gap.sequence == 25)
        #expect(cache.presentation(track: 2, at: 52) == nil)
        #expect(cache.presentation(track: 3, at: 51) == nil)
        #expect(cache.contains(track: 2, sequence: 25))
        #expect(!cache.contains(track: 2, sequence: 26))
    }

    @Test func shiftedClockUsesHalfOpenSourceWindowsAndNeverRepeatsTheFirstCueBeforeZero() throws {
        let boundaries: [Double] = [0, 2, 3.5, 6.25, 12]
        let earlier = try #require(PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: 2, milliseconds: 1500))
        let later = try #require(PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: 4, milliseconds: -2001))
        #expect(NativeMediaVODPlan.captionSequence(at: earlier, boundaries: boundaries) == 2)
        #expect(NativeMediaVODPlan.captionSequence(at: later, boundaries: boundaries) == 0)
        #expect(NativeMediaVODPlan.captionSequence(at: 6.249, boundaries: boundaries) == 2)
        #expect(NativeMediaVODPlan.captionSequence(at: 6.25, boundaries: boundaries) == 3)
        #expect(NativeMediaVODPlan.captionSequence(at: 12, boundaries: boundaries) == nil)
        #expect(NativeMediaVODPlan.captionSequence(at: .infinity, boundaries: boundaries) == nil)
        #expect(PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: 4, milliseconds: -5000) == nil)
        #expect(PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: .nan, milliseconds: 5000) == nil)
        #expect(PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: 10, milliseconds: .max) == 20)
    }

    @Test func indexedNativeTimingRequiresActualTextSelectionAndSubtitlesOn() {
        #expect(PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: true, externalTrackIndex: -1,
            compatibilityTextTrack: false, indexedNativeTextTrack: true))
        #expect(!PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: false, externalTrackIndex: -1,
            compatibilityTextTrack: false, indexedNativeTextTrack: true))
        #expect(!PlayerSubtitleSyncPolicy.supportsTiming(subtitlesEnabled: true, externalTrackIndex: -1,
            compatibilityTextTrack: false, indexedNativeTextTrack: false))
    }

    @Test func coldShiftedWindowReadsOnlyTheDemandedTrackWithoutGeneratingVideo() async throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let fixture = Bundle(for: IndexedCaptionFixtureMarker.self).url(forResource: "NativeMediaSeekableAVC", withExtension: "mkv")
            ?? root.appendingPathComponent("VPStudioTests/Fixtures/NativeMedia/NativeMediaSeekableAVC.mkv")
        let stream = Fixtures.stream(url: fixture.absoluteString, fileName: fixture.lastPathComponent)
        let session = try NativeMediaVODSession(stream: stream)
        do {
            _ = try await session.start(preparingSourceTime: 1)
            let before = session.snapshot.generations
            let en = try #require(session.authoredCaptionTrack(names: [], language: "en"))
            let fr = try #require(session.authoredCaptionTrack(names: [], language: "fr"))
            #expect(en != fr)
            let time = try #require(PlayerSubtitleSyncPolicy.indexedCaptionTime(sourceTime: 1, milliseconds: 8_000))
            let english = try #require(session.captionWindow(track: en, at: time))
            let french = try #require(session.captionWindow(track: fr, at: time))
            #expect(!session.hasCaptionWindow(english))
            #expect(!session.hasCaptionWindow(french))
            #expect(try await session.loadCaptionWindow(english))
            #expect(session.captionPresentation(track: en, at: time)?.text == "Native English cue 3")
            #expect(session.captionPresentation(track: fr, at: time) == nil)
            #expect(try await session.loadCaptionWindow(french))
            #expect(session.captionPresentation(track: fr, at: time)?.text == "Native French cue 3")
            #expect(session.snapshot.generations == before)
            #expect(session.snapshot.activeJobs == 0)
        } catch {
            await session.shutdown()
            throw error
        }
        await session.shutdown()
        #expect(session.captionWindow(track: 3, at: 9) == nil)
        #expect(session.captionPresentation(track: 3, at: 9) == nil)
    }

    @Test func languageCachesNeverBorrowAnotherTrackAndReplacementDoesNotLeaveOldText() throws {
        var cache = NativeAuthoredCaptionCache()
        cache.retain(try entry())
        let french = Data(String(decoding: body, as: UTF8.self).replacingOccurrences(of: "English cue 11", with: "French cue 11").utf8)
        cache.retain(try entry(track: 3, data: french))
        #expect(cache.presentation(track: 2, at: 51)?.text == "English cue 11")
        #expect(cache.presentation(track: 3, at: 51)?.text == "French cue 11")
        cache.retain(try entry(data: Data("WEBVTT\n\n".utf8)))
        #expect(cache.presentation(track: 2, at: 51)?.text == nil)
        #expect(cache.presentation(track: 3, at: 51)?.text == "French cue 11")
        cache.removeAll()
        #expect(cache.count == 0 && cache.retainedBytes == 0 && cache.presentation(track: 3, at: 51) == nil)
    }

    @Test func overlappingCoverageIsRejectedInsteadOfPickingAnArbitraryRendition() throws {
        var cache = NativeAuthoredCaptionCache()
        cache.retain(try entry())
        #expect(cache.presentation(track: 2, at: 51.5)?.text == "English cue 11")
        cache.retain(try entry(sequence: 26, interval: 51..<53))
        #expect(cache.presentation(track: 2, at: 51.5) == nil)
    }

    @Test func repeatedClockSamplesPreserveStyledOverlapAndExactClearsAfterRewind() throws {
        let webVTT = Data("""
        WEBVTT

        00:00:01.125 --> 00:00:03.125 line:15%,start position:75%,center align:center
        <b>Station</b>

        00:00:02.125 --> 00:00:04.125
        <i>Last train</i>

        """.utf8)
        let source = try #require(NativeAuthoredCaptionCache.Entry(webVTT: webVTT, track: 2, sequence: 0,
            sourceInterval: 0..<5, clockOffset: 0.125, preservesStyling: true))
        var cache = NativeAuthoredCaptionCache()
        let retained = cache.retain(source)
        #expect(retained)
        let times: [Double] = [0, 0.999, 1, 1.5, (2.0).nextDown, 2, 2.5, (3.0).nextDown, 3, 3.5, 4, 4.5, 3, 2, 1, 0, 4]
        for time in times {
            // Independent un-reused presentation at the actual authored clock.
            let expected = NativeWindowCaptionContent.active(at: time + 0.125, in: source.cues, styles: source.styles)
            let actual = cache.presentation(track: 2, at: time)
            #expect(actual?.sequence == 0 && actual?.text == expected.text && actual?.content == expected.content)
        }
        #expect(cache.presentation(track: 2, at: 5) == nil)
        #expect(cache.presentation(track: 3, at: 2) == nil)
    }

    @Test func oneReusableFrameFitsTheBudgetWithoutEvictingRenditions() throws {
        let source = try entry()
        var tight = NativeAuthoredCaptionCache(maximumBytes: source.cost + 100)
        let retainedWithoutFrame = tight.retain(source)
        #expect(retainedWithoutFrame)
        #expect(tight.presentation(track: 2, at: 51)?.text == "English cue 11")
        #expect(tight.presentation(track: 2, at: 51.1)?.text == "English cue 11")
        #expect(tight.retainedBytes == source.cost && tight.count == 1)

        var cache = NativeAuthoredCaptionCache(maximumBytes: source.cost + 1024)
        let retainedWithRoom = cache.retain(source)
        #expect(retainedWithRoom)
        #expect(cache.presentation(track: 2, at: 51)?.text == "English cue 11")
        #expect(cache.retainedBytes == source.cost)
        #expect(cache.presentation(track: 2, at: 51.5)?.text == "English cue 11")
        #expect(cache.retainedBytes == source.cost)
        #expect(cache.presentation(track: 2, at: 51.6)?.text == "English cue 11")
        let withFrame = cache.retainedBytes
        #expect(withFrame > source.cost && withFrame <= source.cost + 1024)
        #expect(cache.presentation(track: 2, at: 51.5)?.text == "English cue 11")
        #expect(cache.retainedBytes == withFrame && cache.count == 1)
        cache.removeAll()
        #expect(cache.retainedBytes == 0 && cache.presentation(track: 2, at: 51.5) == nil)
    }

    @Test func countAndMemoryStayBoundedAndOversizeEntriesCannotPersist() throws {
        var cache = NativeAuthoredCaptionCache(maximumEntries: 2, maximumBytes: 1_024)
        for sequence in 0..<100 {
            cache.retain(try entry(sequence: sequence, interval: Double(sequence)..<Double(sequence + 1)))
            #expect(cache.count <= 2 && cache.retainedBytes <= 1_024)
        }
        #expect(cache.presentation(track: 2, at: 1) == nil)
        var small = NativeAuthoredCaptionCache(maximumBytes: 256)
        #expect(!small.retain(try entry()) && small.retainedBytes == 0 && small.count == 0)
    }

    @Test func malformedOrUnparsedBodiesCannotMasqueradeAsEmptyCoverage() {
        for data in [Data([0xff]), Data("not WebVTT".utf8), Data("WEBVTT\n\nbad --> time\nnot a cue\n".utf8), Data(repeating: 65, count: 512 * 1_024 + 1)] {
            #expect(NativeAuthoredCaptionCache.Entry(webVTT: data, track: 2, sequence: 25,
                sourceInterval: 50..<52, clockOffset: 0.083) == nil)
        }
        #expect(NativeAuthoredCaptionCache.Entry(webVTT: body, track: -1, sequence: 25, sourceInterval: 50..<52, clockOffset: 0.083) == nil)
        #expect(NativeAuthoredCaptionCache.Entry(webVTT: body, track: 2, sequence: -1, sourceInterval: 50..<52, clockOffset: 0.083) == nil)
        #expect(NativeAuthoredCaptionCache.Entry(webVTT: body, track: 2, sequence: 25, sourceInterval: -1..<52, clockOffset: 0.083) == nil)
        #expect(NativeAuthoredCaptionCache.Entry(webVTT: body, track: 2, sequence: 25, sourceInterval: 50..<52, clockOffset: .infinity) == nil)
    }

    @Test func sourceWiringIsItemSelectionAndLifetimeScopedWithoutNewSeeks() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let presenter = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        let catalog = try String(contentsOf: root.appendingPathComponent("VPStudio/Services/Player/NativeMedia/NativeMatroskaCueCatalog.swift"), encoding: .utf8)
        #expect(presenter.contains("captionSelectionItem === item, let group = captionSelectionGroup"))
        #expect(presenter.contains("guard let selected = item.currentMediaSelection.selectedMediaOption(in: group) else { return nil }"))
        #expect(presenter.contains("native.nativeMediaSession.captionUpdates.sink"))
        #expect(presenter.contains("player.currentItem === item, player.timeControlStatus == .paused"))
        #expect(presenter.contains("!isPresented, !isTransitioning, !item.isPlaybackBufferEmpty"))
        #expect(presenter.contains("captionSourceObservation = nil"))
        #expect(presenter.contains("VPSTUDIO_QA_DISABLE_AUTHORED_CAPTION_SOURCE"))
        #expect(catalog.contains("clockOffsetSeconds: Double(offset) * Double(base.numerator) / Double(base.denominator)"))
    }
}
