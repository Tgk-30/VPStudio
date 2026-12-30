#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@MainActor @Suite("Next in the windowed dock")
struct PlayerDockNextTests {
    typealias Candidate = PlayerSessionRequest.NextEpisodeCandidate
    private let next = Candidate(episodeId: "series-tmdb-42-s2e7", seasonNumber: 2, episodeNumber: 7, title: "The Cove")

    private func bookmarked() throws -> Candidate {
        let task = DownloadTask(mediaId: "series-tmdb-42", episodeId: next.episodeId, fileName: "Harbor.S02E07.mp4",
            status: .completed, mediaType: "series")
        let saved = try #require(PlayerSavedEpisode(download: task))
        var candidate = next
        candidate.savedFile = .init(saved, requiresResume: true)
        return candidate
    }

    @Test func labelDescribesTheConfirmedDestinationNotThePreviousSeason() throws {
        let opener = Candidate(episodeId: "series-tmdb-42-s3e1", seasonNumber: 3, episodeNumber: 1, title: "  A\n Return ")
        let row = PlayerToolsNextEpisodePresentation(opener)
        #expect(row.dockCoordinate == "S3 E1" && row.dockAction == nil)
        #expect(row.detail == "S3 · E1 · A Return")
        var saved = try bookmarked()
        let resume = PlayerToolsNextEpisodePresentation(saved)
        #expect(resume.resumes && resume.dockAction == "Resume" && resume.dockCoordinate == "S2 E7")
        saved.requiresDownloadChoice = true
        let choice = PlayerToolsNextEpisodePresentation(saved)
        #expect(!choice.resumes && choice.dockAction == "Versions" && choice.title == "Choose Version")
    }

    @Test func theTitleOnlyTakesOverAfterTheLastFullTransportSlot() {
        for layout in [PlayerControlPreferences.Layout.comfortable, .compact] {
            for large in [false, true] {
                var preferences = PlayerControlPreset.pictureFirst.applying(to: .standard)
                preferences.layout = layout
                let threshold: CGFloat = large ? 440 : 400
                let row: CGFloat = layout == .compact && !large ? 656 : 464
                for width in [CGFloat.nan, .infinity, 0, threshold - 0.5, threshold, row - 0.5, row, 840] {
                    let plan = PlayerChromeLayoutPolicy.dockPlan(width: width, hasEpisodes: true,
                        preferences: preferences, usesAccessibilityText: large)
                    let title = plan.fitsNextInTitle(width: width, prefersNext: true, accessibility: large)
                    #expect(title == (width >= threshold && width < row))
                    #expect(!(title && plan.showsNextInRow))
                    #expect(!plan.fitsNextInTitle(width: width, prefersNext: false, accessibility: large))
                }
            }
        }
    }

    @Test func theButtonDoesNotGuessAServerEpisodeOrExposeAnOptedOutCaption() throws {
        let long = Candidate(episodeId: "series-tmdb-42-s12e126", seasonNumber: 12, episodeNumber: 126, title: "")
        var choice = next
        choice.requiresDownloadChoice = true
        let cases: [(String, Candidate?)] = [("next", next), ("resume", try bookmarked()), ("versions", choice),
                                            ("check", nil), ("long", long)]
        for size in [DynamicTypeSize.large, .xxxLarge, .accessibility5] {
            func image(_ item: Candidate?, labels: Bool) throws -> UIImage {
                let label = PlayerDockNextLabel(presentation: item.map(PlayerToolsNextEpisodePresentation.init),
                    showsLabels: labels)
                    .background(VPColor.abyss).environment(\.dynamicTypeSize, size)
                return try #require(ImageRenderer(content: label).uiImage)
            }
            let icons = try image(next, labels: false)
            #expect(try image(long, labels: false).pngData() == icons.pngData())
            #expect(try image(nil, labels: false).pngData() == icons.pngData())
            try save(icons, "icon-\(size)")
            var faces = Set<Data>()
            for (key, item) in cases {
                let face = try image(item, labels: true)
                #expect(face.size == CGSize(width: VPSpace.minTapTarget, height: VPSpace.minTapTarget))
                try save(face, "\(key)-\(size)")
                faces.insert(try #require(face.pngData()))
            }
            #expect(faces.count == (size.isAccessibilitySize ? 3 : 5))
        }
    }

    @MainActor private final class TapRecorder {
        var actions: [() -> Void] = []
        var taps = 0
    }

    private struct Capture: PrimitiveButtonStyle {
        let recorder: TapRecorder
        func makeBody(configuration: Configuration) -> some View {
            recorder.actions.append { configuration.trigger() }
            return configuration.label.padding(1)
        }
    }

    @Test func renderingNeverCommitsTheActionAndAnActivationCallsItOnce() throws {
        for item in [next, try bookmarked(), nil] {
            let recorder = TapRecorder()
            let button = PlayerDockNextButton(presentation: item.map(PlayerToolsNextEpisodePresentation.init),
                showsLabels: true) { recorder.taps += 1 }
                .buttonStyle(Capture(recorder: recorder))
            let renderer = ImageRenderer(content: button)
            _ = try #require(renderer.uiImage)
            #expect(recorder.taps == 0)
            let activate = try #require(recorder.actions.last)
            withExtendedLifetime(renderer) { activate() }
            #expect(recorder.taps == 1)
        }
    }

    @Test func adjacentAccessibilityTargetsLeaveTheCurrentEpisodeRoomToBreathe() throws {
        #expect(PlayerEpisodeGuideLabel.showsText(detached: true, besideNext: false, accessibility: true))
        #expect(!PlayerEpisodeGuideLabel.showsText(detached: true, besideNext: true, accessibility: true))
        #expect(!PlayerEpisodeGuideLabel.showsText(detached: false, besideNext: false, accessibility: true))
        #expect(PlayerEpisodeGuideLabel.showsText(detached: true, besideNext: true, accessibility: false))
        for large in [false, true] {
            let size: DynamicTypeSize = large ? .accessibility5 : .xxxLarge
            let width: CGFloat = large ? 440 : 400
            let current = EpisodePlaybackCoordinate(season: 12, episode: 126)
            let opener = Candidate(episodeId: "series-tmdb-42-s13e1", seasonNumber: 13, episodeNumber: 1, title: "Home")
            let guide = PlayerNowPlayingEpisodeGuideButton(acceptsInput: true, isInDetachedDock: true, besideNext: true) {
                Issue.record("Rendering must not open the guide")
            }
            let button = PlayerDockNextButton(presentation: .init(opener), showsLabels: true) {
                Issue.record("Rendering must not activate Next")
            }.buttonStyle(.plain)
            let pair = HStack(spacing: 12) { guide.fixedSize(); button }
            let targets = try #require(ImageRenderer(content: pair.environment(\.dynamicTypeSize, size)).uiImage)
            let minimum = VPSpace.minTapTarget * 2 + 12
            #expect(targets.size.width >= minimum && targets.size.height >= VPSpace.minTapTarget)
            if large { #expect(targets.size.width == minimum) }
            let header = HStack(spacing: 12) {
                PlayerCompactNowPlayingLabel(title: "Harbor House", coordinate: current, episodeTitle: "The Lantern", warnings: [])
                    .frame(minHeight: VPSpace.minTapTarget)
                guide.fixedSize()
                button
            }
            .padding(.horizontal, 16).frame(width: width, alignment: .leading)
            .background(VPColor.abyss)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
            let image = try #require(ImageRenderer(content: header).uiImage)
            #expect(image.size.width == width && image.size.height == VPSpace.minTapTarget)
            try save(image, "title-\(size)")
        }
    }

    @Test func thePictureKeepsItsFullReadoutWhenTheGuideIsOnTheTransportRow() {
        func compact(_ width: CGFloat, guide: Bool) -> Bool {
            PlayerDockPictureLabel.usesCompactLabel(width: width, accessibility: false, besideGuide: guide, besideNext: true)
        }
        #expect(compact(639.5, guide: false))
        #expect(!compact(640, guide: false))
        #expect(compact(655, guide: true))
        #expect(!compact(712, guide: true))
    }

    @Test func titleFallbackPreservesThePictureAndBothGuideAndEngineAccess() throws {
        let signal = PlayerPictureSignal(activeEngine: .avPlayer, streamID: "sample",
            route: .init(streamID: "sample", playbackMode: .apple, orderedEngines: [.avPlayer]),
            nativeBridge: true, picture: .init(width: 3840, height: 2160))
        let resume = try bookmarked()
        var choice = next
        choice.requiresDownloadChoice = true
        for (width, size) in [(CGFloat(440), DynamicTypeSize.large), (480, .accessibility5),
                              (560, .xxxLarge), (695, .large), (696, .large), (960, .large)] {
            var prefs = PlayerControlPreset.pictureFirst.applying(to: .standard)
            prefs.layout = .compact
            func picture(_ candidate: Candidate?, _ enabled: Bool) throws -> UIImage {
                var preferences = prefs
                preferences.prefersNextInDock = enabled
                let context = try #require(PlayerDockPreviewContext(size: .init(width: width, height: 540),
                    reservesEpisodeSpace: true, hasNextEpisode: candidate != nil,
                    nextEpisode: candidate.map(PlayerToolsNextEpisodePresentation.init), mediaTitle: "Harbor House",
                    episodeTitle: "S2 · E6 · The Lantern", pictureSignal: signal))
                let panel = PlayerWindowDockPreview(preferences: preferences, context: context)
                    .frame(width: width).background(VPColor.abyss)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                return try #require(ImageRenderer(content: panel).uiImage)
            }
            let play = try picture(next, true)
            let continued = try picture(resume, true)
            let pick = try picture(choice, true)
            #expect(play.size == continued.size && pick.size == play.size && play.size.width == width)
            #expect(continued.pngData() != play.pngData() && pick.pngData() != play.pngData())
            #expect(try picture(nil, true).pngData() != play.pngData())
            try save(play, "dock-\(Int(width))")
            try save(continued, "continue-\(Int(width))")
            try save(pick, "choose-\(Int(width))")
            try save(picture(nil, true), "pending-\(Int(width))")
            try save(picture(next, false), "off-\(Int(width))")
        }
    }

    private func save(_ image: UIImage, _ name: String) throws {
        guard let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] else { return }
        try #require(image.pngData()).write(to: URL(fileURLWithPath: path).appendingPathComponent(name + ".png"))
    }
}
#endif
