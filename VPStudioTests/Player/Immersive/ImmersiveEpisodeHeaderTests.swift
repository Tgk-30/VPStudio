#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Episode shortcuts in the room", .serialized)
struct ImmersiveEpisodeHeaderTests {
    typealias Links = ImmersiveEpisodeLinks
    typealias Candidate = Links.Candidate
    private let current = "series-tmdb-42-s2e6"
    private let following = Candidate(episodeId: "series-tmdb-42-s2e7", seasonNumber: 2, episodeNumber: 7, title: "The Cove")
    private let stream = UUID()
    private let session = UUID()
    private let series = "The Long Passage Across the Southern Ocean"

    private func context(_ engine: VPPlayerEngine, _ candidate: Candidate?, episodeID: String? = "series-tmdb-42-s2e6",
                         scope: PlaybackSessionScope = .standard, room: UInt64 = 1, guest: Bool = false,
                         revision: UUID? = nil, expansion: UUID? = nil, generation: UInt64 = 0) -> Links.Context? {
        let offer = PlayerNowPlayingEpisodeGuideOffer(scope: scope, sessionID: session, streamID: "source",
            trackRevision: revision ?? stream, episodeID: episodeID, dataGeneration: generation,
            deviceMediaID: "series-tmdb-42", serverEpisodeID: UUID())
        return .init(guide: offer, timeline: engine.immersiveTimelineRevision, room: room, expansion: expansion,
            guest: guest, series: series, episode: "  S02E06  -   After Dark ",
            coordinate: episodeID.flatMap(EpisodePlaybackCoordinate.init(episodeID:)), next: candidate)
    }

    @Test func onlyLocalEpisodesOfferTheGuideAndItNeverGuessesNext() throws {
        let engine = VPPlayerEngine()
        #expect(context(engine, following, episodeID: nil) == nil)
        #expect(context(engine, following, episodeID: "  ") == nil)
        #expect(context(engine, following, scope: .serverHistory) == nil)
        #expect(context(engine, following, scope: .cloudTransfer) == nil)
        let guide = try #require(context(engine, nil))
        #expect(guide.number == "S2 E6" && guide.episodeName == "After Dark")
        #expect(guide.next == nil)
        let offline = try #require(context(engine, following, scope: .downloadsOnly))
        #expect(offline.next == nil)
        for episode in [
            Candidate(episodeId: current, seasonNumber: 2, episodeNumber: 6, title: "Repeat"),
            Candidate(episodeId: "alias", seasonNumber: 2, episodeNumber: 6, title: "Same number"),
            Candidate(episodeId: following.episodeId, seasonNumber: 3, episodeNumber: 1, title: "Reassigned"),
            Candidate(episodeId: "unknown", seasonNumber: 2, episodeNumber: 0, title: "Bad number"),
            Candidate(episodeId: " ", seasonNumber: 2, episodeNumber: 7, title: "Missing ID")
        ] {
            #expect(context(engine, episode)?.next == nil)
        }
        let opener = Candidate(episodeId: "series-tmdb-42-s3e1", seasonNumber: 3, episodeNumber: 1, title: "Departure")
        #expect(context(engine, opener)?.next == opener)
    }

    @Test func aNewOfferOrOwnerCannotInheritAnOldTap() throws {
        let engine = VPPlayerEngine()
        let offer = try #require(context(engine, following))
        engine.updateImmersiveEpisodeLinks(offer)
        let first = try #require(engine.immersiveEpisodeLinks)
        let next = first.request(.next)
        engine.updateImmersiveEpisodeLinks(context(engine, following))
        #expect(engine.roomEpisodeAction(next, current: offer) == .next)
        for changed in [
            context(engine, following, room: 2), context(engine, following, guest: true),
            context(engine, following, revision: UUID()), context(engine, following, expansion: UUID()),
            context(engine, following, generation: 1), context(engine, nil),
            context(engine, following, episodeID: "series-tmdb-42-s2e5"), nil
        ] {
            #expect(engine.roomEpisodeAction(next, current: changed) == nil)
            #expect(engine.roomEpisodeAction(first.request(.guide), current: changed) == nil)
        }
        engine.updateImmersiveEpisodeLinks(nil)
        engine.updateImmersiveEpisodeLinks(offer)
        #expect(engine.roomEpisodeAction(next, current: offer) == nil)
        let reopened = try #require(engine.immersiveEpisodeLinks)
        engine.invalidateImmersiveTimeline()
        engine.updateImmersiveEpisodeLinks(offer)
        #expect(engine.immersiveEpisodeLinks == nil)
        #expect(engine.roomEpisodeAction(reopened.request(.next), current: offer) == nil)
    }

    @Test func contactBeforeTheFirstScrubSampleAndOpenToolsBothBlockActions() throws {
        let engine = VPPlayerEngine()
        let offer = try #require(context(engine, following))
        engine.updateImmersiveEpisodeLinks(offer)
        let links = try #require(engine.immersiveEpisodeLinks)
        let contact = engine.immersiveScrubFeedback.begin(sourceRevision: offer.timeline)
        #expect(engine.roomEpisodeAction(links.request(.next), current: offer) == nil)
        #expect(engine.roomEpisodeAction(links.request(.guide), current: offer) == nil)
        engine.immersiveScrubFeedback.end(contact)
        let tools = try #require(engine.openImmersiveRoomTools(source: offer.timeline))
        #expect(engine.roomEpisodeAction(links.request(.next), current: offer) == nil)
        #expect(engine.closeImmersiveRoomTools(tools))
        #expect(engine.roomEpisodeAction(links.request(.guide), current: offer) == .guide)
        #expect(ImmersiveControlsPolicy.autoDismissResetNotifications.contains(.immersiveControlEpisodeLink))
    }

    private func bookmarked() throws -> Candidate {
        let task = DownloadTask(mediaId: "series-tmdb-42", episodeId: following.episodeId,
            fileName: "Series.S02E07.mp4", status: .completed, mediaType: "series")
        var saved = following
        saved.savedFile = .init(try #require(PlayerSavedEpisode(download: task)), requiresResume: true)
        return saved
    }

    @Test func aChangeOfDownloadIntentRequiresFreshControls() throws {
        let engine = VPPlayerEngine()
        var choose = following
        choose.requiresDownloadChoice = true
        let versions = try #require(context(engine, choose, scope: .downloadsOnly))
        let resume = try #require(context(engine, bookmarked(), scope: .downloadsOnly))
        #expect(versions.next?.needsDownloadChoice == true)
        #expect(resume.next?.savedFile?.requiresResume == true)
        engine.updateImmersiveEpisodeLinks(versions)
        let request = try #require(engine.immersiveEpisodeLinks?.request(.next))
        #expect(engine.roomEpisodeAction(request, current: versions) == .next)
        #expect(engine.roomEpisodeAction(request, current: resume) == nil)
        let guideOnly = try #require(context(engine, nil))
        engine.updateImmersiveEpisodeLinks(guideOnly)
        let guide = try #require(engine.immersiveEpisodeLinks)
        #expect(engine.roomEpisodeAction(guide.request(.next), current: guideOnly) == nil)
        #expect(engine.roomEpisodeAction(guide.request(.guide), current: guideOnly) == .guide)
    }

    @Test func iconOnlyControlsDistinguishTheThreeDestinationsFromNextChapter() throws {
        var versions = following
        versions.requiresDownloadChoice = true
        var symbols: Set<String> = ["forward.end.fill"]
        for candidate in [following, try bookmarked(), versions] {
            let symbol = ImmersiveEpisodeHeader.nextSymbol(.init(candidate))
            #expect(UIImage(systemName: symbol) != nil)
            #expect(symbols.insert(symbol).inserted)
        }
    }

    @MainActor private final class Recorder {
        var triggers: [() -> Void] = []
        var received: [Links.Action] = []
    }

    private struct Capture: PrimitiveButtonStyle {
        let recorder: Recorder
        func makeBody(configuration: Configuration) -> some View {
            recorder.triggers.append { configuration.trigger() }
            return configuration.label.background(Color.clear)
        }
    }

    @Test func theRenderedButtonsAreSeparateAndDoNotFireDuringLayout() throws {
        let engine = VPPlayerEngine()
        for candidate in [nil, following, try bookmarked()] {
            let state = try #require(context(engine, candidate))
            engine.updateImmersiveEpisodeLinks(state)
            let links = try #require(engine.immersiveEpisodeLinks)
            let recorder = Recorder()
            let header = ImmersiveEpisodeHeader(links: links, chapter: nil, showsLabels: true) { request in
                if let action = engine.roomEpisodeAction(request, current: state) { recorder.received.append(action) }
            }.buttonStyle(Capture(recorder: recorder)).frame(width: 328)
            let renderer = ImageRenderer(content: header)
            let image = try #require(renderer.uiImage)
            #expect(image.size.height == 60 && image.size.width == 328)
            #expect(recorder.received.isEmpty)
            let expected = candidate == nil ? 1 : 2
            try #require(recorder.triggers.count == expected)
            withExtendedLifetime(renderer) { recorder.triggers.forEach { $0() } }
            #expect(recorder.received.count == expected && recorder.received.contains(.guide))
            #expect(recorder.received.contains(.next) == (candidate != nil))
        }
    }

    @Test func episodeAndScrubUseTheSameHeaderAtBothDeckWidths() throws {
        let engine = VPPlayerEngine()
        engine.duration = 2_000
        engine.currentTime = 360
        engine.currentTitle = series
        var versions = following
        versions.requiresDownloadChoice = true
        let long = Candidate(episodeId: "long", seasonNumber: 100, episodeNumber: 9_999, title: "Far shore")
        for (name, candidate) in [("next", following), ("resume", try bookmarked()), ("versions", versions),
                                  ("guide", nil), ("long", long), ("icons", following)] {
            let offer = try #require(context(engine, candidate))
            engine.updateImmersiveEpisodeLinks(offer)
            for width in [520, 760] {
                for (label, size) in [("regular", DynamicTypeSize.large), ("large", .accessibility5)] {
                    func capture(_ suffix: String) throws -> CGSize {
                        let view = HStack(spacing: VPSpace.tight) {
                            ImmersiveMediaHeader(engine: engine, showsLabels: name != "icons")
                            CinemaLightsButton(mode: .automatic, lowered: true) {}
                            Image(systemName: "chevron.down").frame(width: 60, height: 60)
                        }
                        .frame(width: CGFloat(width - 56)).padding(16)
                        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                        .foregroundStyle(.white).background(VPColor.abyss)
                        let image = try #require(ImageRenderer(content: view).uiImage)
                        if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_EPISODE_OUTPUT"] {
                            let url = URL(fileURLWithPath: folder).appendingPathComponent("\(name)-\(width)-\(label)\(suffix).png")
                            try #require(image.pngData()).write(to: url)
                        }
                        return image.size
                    }
                    let normal = try capture("")
                    #expect(normal.width == CGFloat(width - 24) && normal.height >= 92)
                    if name == "next" {
                        let feedback = engine.immersiveScrubFeedback
                        let contact = feedback.begin(sourceRevision: engine.immersiveTimelineRevision)
                        feedback.move(to: 396, duration: 2_000, contact: contact)
                        let scrub = try capture("-scrub")
                        #expect(scrub == normal)
                        feedback.end(contact)
                    }
                }
            }
        }
    }
}
#endif
