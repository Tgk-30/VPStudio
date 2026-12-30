import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Window player parity rows", .serialized)
struct PlayerParityRowTests {
    @Test func backgroundFreezesOnlyAnActiveWindowAndReturnRequiresTheSameTransport() throws {
        var pauses = 0
        let source = UUID(), position = UUID()
        func pause() -> UUID { pauses += 1; return position }
        for (phase, windowed, playing) in [(ScenePhase.active, true, true), (.inactive, true, true),
                                          (.background, false, true), (.background, true, false)] {
            let ignored = PlayerWindowSuspension.capture(phase: phase, windowed: windowed, requestsPlayback: playing,
                source: source, pause: pause)
            #expect(ignored == nil)
        }
        #expect(pauses == 0)
        let ticket = PlayerWindowSuspension.capture(phase: .background, windowed: true, requestsPlayback: true,
            source: source, pause: pause)
        let saved = try #require(ticket)
        #expect(pauses == 1)
        #expect(saved.owns(source: source, position: position))
        #expect(!saved.owns(source: UUID(), position: position))
        #expect(!saved.owns(source: source, position: UUID()))
    }

    @Test func historyRestartsOnlyAnUnfinishedRowWithAnIdentifiedSource() {
        var entry = WatchHistory(id: "older", mediaId: "show", episodeId: "show-s1e3", title: "Series",
            progress: 75.5, duration: 300, downloadedCopyFingerprint: String(repeating: "a", count: 64),
            watchedAt: .now, isCompleted: false)
        var newer = entry
        newer.id = "newer"
        newer.episodeId = "show-s1e4"
        newer.downloadedCopyFingerprint = nil
        newer.watchedAt = entry.watchedAt.addingTimeInterval(2)
        let rows = LibraryHistoryPolicy.rows(from: [entry, newer], metadata: [:])
        #expect(rows.filter(\.canStartOver).map(\.history) == [entry])
        entry.isCompleted = true
        let completed = LibraryHistoryPolicy.rows(from: [entry], metadata: [:])
        #expect(completed.first?.canStartOver == false)
    }

    @Test func pauseAndAboutPreferThePlayingCutWithoutInventingCombinedEpisodeLengths() {
        let episode = PlayerEpisodeDetails(Episode(id: "show-s1e3", mediaId: "show",
            seasonNumber: 1, episodeNumber: 3, title: "Three", runtime: 45))
        let minutes = PlayerWindowRuntime.minutes(duration: 300, episodeInterval: nil, combined: false)
        let card = PlayerPauseScreenContent(title: "Series", coordinate: nil, episodeTitle: "Three",
            details: nil, episode: episode, elapsed: 88, duration: 300, runtimeMinutes: minutes)
        #expect(card.facts == ["5m", "4m left"])
        #expect(PlayerWindowRuntime.facts(details: nil, episode: episode, minutes: minutes, dock: false) == ["5m"])
        #expect(PlayerWindowRuntime.facts(details: nil, episode: episode, minutes: minutes, dock: true) == ["Episode · 5m"])
        #expect(PlayerWindowRuntime.minutes(duration: 900, episodeInterval: 300..<600, combined: true) == 5)
        #expect(PlayerWindowRuntime.minutes(duration: 900, episodeInterval: nil, combined: true) == nil)
        #expect(PlayerWindowRuntime.minutes(duration: .infinity, episodeInterval: nil, combined: false) == nil)
        #expect(PlayerWindowRuntime.facts(details: nil, episode: episode, minutes: nil, dock: false) == ["45m"])
    }

    @Test func everyGuideKeyPassesThroughTheWindowHandlerAndOffConsumesNothing() {
        for mode in PlayerKeyboardConfiguration.Mode.allCases {
            var sent: [PlayerKeyboardAction] = []
            let handler = PlayerKeyboardShortcuts(isEnabled: true,
                configuration: .init(mode: mode, buttonSkipSeconds: 15, forwardButtonSeconds: 30),
                onAction: { sent.append($0); return true })
            var keys: [(KeyEquivalent, PlayerKeyboardAction)] = [
                (.space, .togglePlayback), ("k", .togglePlayback),
                (.leftArrow, .seekRelative(mode == .classic ? -5 : -15)),
                (.rightArrow, .seekRelative(mode == .classic ? 5 : 30)),
                ("j", .seekRelative(-10)), ("l", .seekRelative(10)), (.upArrow, .changeVolume(0.1)),
                (.downArrow, .changeVolume(-0.1)), ("m", .toggleMute), ("f", .expandViewing),
                (.home, .seekToFraction(0)), (.end, .seekToFraction(1)), ("?", .showHelp)
            ]
            for digit in 0...9 {
                keys.append((KeyEquivalent(Character(String(digit))), .seekToFraction(Double(digit) / 10)))
            }
            for (key, _) in keys {
                let result = handler.dispatch(key, characters: String(key.character), modifiers: [], isRepeat: false)
                #expect(result == (mode == .off ? .ignored : .handled))
            }
            let expected = keys.map { $0.1 }
            #expect(sent == (mode == .off ? [] : expected))
        }
    }

    @Test func failedManualSwitchRetainsTheSelectedPositionAndIntentForRetryAndNextChoice() throws {
        let handoff = try #require(PlayerSourceSwitchHandoff.capture(from: "a", to: "b", episodeID: "episode",
            ownedPosition: 75.5, pending: nil, hasEnded: false, requestsPlayback: false))
        let retry = PlayerSourceSwitchHandoff.retry(streamID: "b", episodeID: "episode", position: 0,
            pending: handoff, hasEnded: false)
        #expect(retry == handoff)
        let next = PlayerSourceSwitchHandoff.capture(from: "b", to: "c", episodeID: "episode",
            ownedPosition: nil, pending: retry, hasEnded: false, requestsPlayback: false)
        #expect(next?.position == 75.5)
        #expect(next?.requestsPlayback == false)
        #expect(PlayerSourceSwitchHandoff.pendingOpening(next, streamID: "c", episodeID: "other", hasEnded: false) == nil)
    }

    #if os(visionOS)
    @Test func theShortcutGuideNamesTheActualWindowAction() async throws {
        for (control, label) in [(PlayerAppleTheaterPolicy.PrimaryControl.expand, "Expand view"),
                                 (.viewingOptions, "Expand view options"), (.cancelExpansion, "Cancel expansion")] {
            let host = SwiftUIViewDiagnosticHost.LiveHost(
                PlayerKeyboardGuideContent(configuration: .init(), viewingControl: control), width: 640, height: 1200)
            defer { host.close() }
            let visible = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("\(label): F") }
            #expect(visible, "\(host.accessibleText())")
        }
    }

    @Test func appleExpandedInfoUsesTheMeasuredMovieLengthWithoutChangingCatalogData() {
        let movie = MediaItem(id: "movie", type: .movie, title: "Short cut", year: 2024, runtime: 60)
        let details = PlayerMediaDetails(media: movie, preview: .init(id: movie.id, type: .movie,
            title: movie.title, year: movie.year, posterPath: nil, backdropPath: nil, imdbRating: nil, tmdbId: nil))
        let info = NativePlayerInformation(title: movie.title, details: details, runtimeMinutes: 5)
        #expect(info.subtitle == "2024 · 5m")
        #expect(details.runtime == 60)
    }

    @Test func audioTimingButtonsDeliverSignedMillisecondsAndResetWithoutAnAudioRenderer() async throws {
        for (label, start, end) in [("Audio 0.1 seconds earlier", 0, -100),
                                    ("Audio 0.1 seconds later", 0, 100), ("Reset", 100, 0)] {
            var received: [Int] = []
            let host = SwiftUIViewDiagnosticHost.LiveHost(
                PlayerAudioSyncControl(milliseconds: start, onChange: { received.append($0) }),
                width: 520, height: 640)
            defer { host.close() }
            let ready = await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains(label) }
            try #require(ready)
            let activated = host.activate(label)
            try #require(activated)
            await SwiftUIViewDiagnosticHost.waitUntil { !received.isEmpty }
            #expect(received == [end])
        }
    }
    #endif

    #if DEBUG && targetEnvironment(simulator)
    @Test func aSecondLoopbackCopyRequiresEveryOptInAndADistinctCanonicalPort() {
        for path in ["native", "compatibility"] {
            let first = "http://127.0.0.1:5111/\(path)"
            let flags = ["VPSTUDIO_QA_SAMPLE_URL": first, "VPSTUDIO_QA_FUNCTIONAL_FIXTURE": "1",
                         "VPSTUDIO_QA_LOCAL_HTTP_MEDIA": "1", "VPSTUDIO_QA_ALTERNATE_RANGE_PORT": "5112"]
            let urls = QARuntimeOptions.sampleURLs(from: .init(flags))
            #expect(urls.map(\.absoluteString) == [first, "http://127.0.0.1:5112/\(path)"])
            for key in flags.keys {
                var missing = flags
                missing[key] = nil
                let result = QARuntimeOptions.sampleURLs(from: .init(missing))
                #expect(result.count == (key == "VPSTUDIO_QA_ALTERNATE_RANGE_PORT" ? 1 : 0))
            }
            for port in ["5111", "0", "1024", "65536", "05112", "other"] {
                var invalid = flags
                invalid["VPSTUDIO_QA_ALTERNATE_RANGE_PORT"] = port
                let result = QARuntimeOptions.sampleURLs(from: .init(invalid))
                #expect(result.map(\.absoluteString) == [first])
            }
        }
    }

    @Test func captionFixtureSearchRequiresIdentityAndDownloadsOnlyTheOfferedFile() async throws {
        let service = PlayerCaptionCatalogFixture()
        let empty = try await service.search(imdbId: nil, tmdbId: nil, query: nil, season: nil, episode: nil, languages: ["en"])
        #expect(empty.isEmpty)
        let rows = try await service.search(imdbId: nil, tmdbId: nil, query: "Test", season: nil, episode: nil, languages: ["en"])
        let id = try #require(rows.first?.fileId)
        let content = try await service.downloadSubtitle(fileId: id, language: "en")
        #expect(content.contains("Hello there."))
        await #expect(throws: URLError.self) { try await service.downloadSubtitle(fileId: id + 1) }
    }
    #endif
}
