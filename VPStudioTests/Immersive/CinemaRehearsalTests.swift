#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

@Suite("Cinema · Preview the house lights")
@MainActor
struct CinemaRehearsalTests {
    private func isolated(_ check: (CinemaSettings, UserDefaults) throws -> Void) throws {
        let name = "CinemaRehearsalTests.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        try check(CinemaSettings(defaults: defaults), defaults)
    }

    @Test func softPauseRetracesTheRoomFadeRatherThanTurningEveryZoneUp() throws {
        try isolated { settings, _ in
            settings.lightMode = .softPause
            let play = settings.movieLighting(requested: true, ended: false, failed: false, reduceMotion: false)
            let pause = settings.movieLighting(requested: false, ended: false, failed: false, reduceMotion: false, paused: true)
            #expect(play.target == 1 && pause.target > 0 && pause.target < 1)
            #expect(pause.duration < play.duration)
            let middle = pause.level(from: 1, elapsed: pause.duration / 2)
            #expect(middle < 1 && middle > pause.target)
            #expect(play.level(from: middle, elapsed: 0) == middle)
            #expect(pause.level(from: 1, elapsed: pause.duration) == pause.target)
            #expect(AsterLighting.Zone.aisles.dimmedFraction(pause.target) < 0.35)
            #expect(AsterLighting.Zone.screenWall.dimmedFraction(pause.target) > 0.75)
            for zone in AsterLighting.Zone.allCases {
                let tint = pause.tint(zone, at: pause.target)
                #expect(tint == play.tint(zone, at: pause.target))
                #expect(tint.x > play.tint(zone, at: 1).x && tint.x < play.tint(zone, at: 0).x)
            }
            let still = settings.movieLighting(requested: false, ended: false, failed: false, reduceMotion: true, paused: true)
            #expect(still.level(from: 1, elapsed: 0) == pause.target)
        }
    }

    @Test func stoppedPreparingAndStalledAreNotAnIntentionalPause() {
        let engine = VPPlayerEngine()
        for phase in [PlayerPlaybackState.preparing, .buffering, .playing, .failed] {
            engine.playbackState = phase
            for requested in [true, false] {
                engine.isPlaybackRequested = requested
                for ended in [false, true] {
                    engine.hasPlaybackEnded = ended
                    let paused = !requested && !ended && (phase == .buffering || phase == .playing)
                    #expect(engine.pausedInCinema == paused)
                    let target = CinemaLightMode.softPause.dimLevel(requested: requested, paused: engine.pausedInCinema,
                                                                   ended: ended, failed: phase == .failed)
                    if ended || phase == .failed { #expect(target == 0) }
                    else if requested { #expect(target == 1) }
                    else if paused { #expect(target > 0 && target < 1) }
                    else { #expect(target == 0) }
                }
            }
        }
    }

    @Test func allThreeScenesMatchTheMovieCuesWithoutChangingTheRealMovie() throws {
        try isolated { settings, defaults in
            settings.environmentDarkness = 0.48
            settings.setDimAmount(0.4)
            let saved = settings.movieLighting(requested: true, ended: false, failed: false, reduceMotion: false)
            settings.beginRehearsal()
            let draft = try #require(settings.rehearsal)
            let editor = CinemaLightRehearsal(settings: settings, draft: draft, canEdit: { true })
            let name = "CinemaLightingReference.\(UUID())"
            let reference = try #require(UserDefaults(suiteName: name))
            defer { reference.removePersistentDomain(forName: name) }
            let other = CinemaSettings(defaults: reference)
            other.environmentDarkness = settings.environmentDarkness
            for mode in CinemaLightMode.allCases {
                editor.edit(.mode(mode))
                for amount in [0.1, 0.65, 1.0] {
                    editor.amount.wrappedValue = amount
                    other.lightMode = mode
                    if mode != .raised { other.setDimAmount(amount) }
                    for scene in CinemaSettings.Rehearsal.Scene.allCases {
                        editor.edit(.scene(scene))
                        for reduced in [true, false] {
                            let preview = settings.previewLighting(reduceMotion: reduced)
                            let actual = other.movieLighting(requested: scene == .watching, ended: scene == .finished,
                                failed: false, reduceMotion: reduced, paused: scene == .paused)
                            #expect(preview == actual)
                            #expect(settings.backdropDarkness(for: preview) == other.backdropDarkness(for: actual))
                        }
                    }
                }
            }
            #expect(settings.movieLighting(requested: true, ended: false, failed: false, reduceMotion: false) == saved)
            let unchanged = CinemaSettings(defaults: defaults)
            #expect(unchanged.lightMode == .automatic && unchanged.dimAmount == 0.4)
        }
    }

    @Test func editsAreOnlyPersistedOnSaveAndNeverWriteSeatOrMovieGeometry() throws {
        try isolated { settings, defaults in
            settings.applySeating(.frontRow)
            settings.videoAspectRatio = 2.39
            settings.movieReflections = false
            settings.previewLightsDimmed = true
            let quickPreview = settings.previewLighting(reduceMotion: false)
            settings.beginRehearsal()
            let draft = try #require(settings.rehearsal)
            let editor = CinemaLightRehearsal(settings: settings, draft: draft, canEdit: { true })
            editor.edit(.mode(.softPause))
            editor.amount.wrappedValue = 0.6
            editor.edit(.scene(.paused))
            settings.applySeating(.backRow)
            let reopened = CinemaSettings(defaults: defaults)
            #expect(reopened.lightMode == .automatic && reopened.dimAmount == 1)
            #expect(reopened.activeSeatingPreset == .backRow && !reopened.movieReflections)
            editor.edit(.cancel)
            #expect(settings.rehearsal == nil && settings.previewLighting(reduceMotion: false) == quickPreview)

            settings.beginRehearsal()
            let next = try #require(settings.rehearsal)
            let current = CinemaLightRehearsal(settings: settings, draft: next, canEdit: { true })
            current.edit(.mode(.softPause))
            current.amount.wrappedValue = 0.7
            // A separate surface wrote a newer value after opening this preview.
            reopened.videoAspectRatio = 1.43
            current.edit(.save)
            let result = CinemaSettings(defaults: defaults)
            #expect(result.lightMode == .softPause && result.autoDimOnPlay && result.dimAmount == 0.7)
            #expect(result.activeSeatingPreset == .backRow && result.videoAspectRatio == 1.43)
            #expect(!result.movieReflections && result.rehearsal == nil && !result.previewLightsDimmed)
            #expect(settings.videoAspectRatio == 2.39 && settings.rehearsal == nil)
            settings.restoreViewingDefaults()
            #expect(defaults.object(forKey: "CinemaEnvironment.softPause") == nil)
            #expect(CinemaSettings(defaults: defaults).lightMode == .automatic)
        }
    }

    @Test func staleSaveAndRetiredGesturesCannotEditAnotherVisitOrRestoreAfterReset() throws {
        try isolated { settings, defaults in
            @MainActor func open() throws -> CinemaLightRehearsal {
                settings.beginRehearsal()
                let draft = try #require(settings.rehearsal)
                return CinemaLightRehearsal(settings: settings, draft: draft, canEdit: { true })
            }
            let first = try open()
            first.edit(.mode(.softPause))
            let stale = first.amount
            settings.previewLightsDimmed = false
            let second = try open()
            second.amount.wrappedValue = 0.55
            stale.wrappedValue = 0.75
            first.edit(.save)
            first.edit(.cancel)
            #expect(settings.rehearsal?.id == second.draft.id && second.amount.wrappedValue == 0.55)
            let inactive = CinemaLightRehearsal(settings: settings, draft: second.draft, canEdit: { false })
            inactive.edit(.save)
            #expect(settings.rehearsal != nil && settings.dimAmount == 1)
            settings.lightMode = .dimmed
            second.edit(.save)
            #expect(settings.rehearsal == nil && CinemaSettings(defaults: defaults).lightMode == .dimmed)
            let third = try open()
            third.edit(.mode(.raised))
            settings.setDimAmount(0.35)
            third.edit(.save)
            #expect(settings.lightMode == .dimmed && settings.dimAmount == 0.35)
            let fourth = try open()
            fourth.edit(.mode(.softPause))
            settings.resetToDefaults()
            fourth.edit(.save)
            #expect(settings.rehearsal == nil && settings.lightMode == .automatic && settings.dimAmount == 1)
            #expect(CinemaSettings(defaults: defaults).lightMode == .dimmed)
        }
    }

    @Test func dimmerShowsTheEffectAndIgnoresNonFiniteOrDisabledChanges() throws {
        try isolated { settings, _ in
            settings.beginRehearsal()
            let draft = try #require(settings.rehearsal)
            let editor = CinemaLightRehearsal(settings: settings, draft: draft, canEdit: { true })
            editor.edit(.scene(.finished))
            let dimmer = CinemaDimmer(value: editor.amount)
            dimmer.nudge(-1)
            #expect(settings.rehearsal?.scene == .watching && editor.amount.wrappedValue == 0.95)
            editor.edit(.scene(.paused))
            editor.amount.wrappedValue = .nan
            #expect(settings.rehearsal?.scene == .paused && editor.amount.wrappedValue == 0.95)
            editor.amount.wrappedValue = -1
            #expect(settings.rehearsal?.scene == .watching && editor.amount.wrappedValue == 0.1)
            editor.edit(.mode(.softPause))
            editor.edit(.scene(.paused))
            dimmer.nudge(1)
            #expect(settings.rehearsal?.scene == .paused && editor.amount.wrappedValue == 0.15)
            editor.edit(.mode(.raised))
            dimmer.nudge(1)
            #expect(editor.amount.wrappedValue == 0.15)
        }
    }

    @Test func previewPanelsFitTheBrowserWithEverySceneAndTheLargestText() throws {
        try isolated { settings, _ in
            settings.beginRehearsal()
            let draft = try #require(settings.rehearsal)
            settings.editRehearsal(draft.id, .mode(.softPause))
            settings.editRehearsal(draft.id, .amount(0.7))
            for scene in CinemaSettings.Rehearsal.Scene.allCases {
                settings.editRehearsal(draft.id, .scene(scene))
                for (name,width,size) in [("compact", 376, DynamicTypeSize.large), ("wide", 920, .large),
                                          ("largest", 440, .accessibility5)] {
                    let content = CinemaPreviewControls(settings: settings)
                        .frame(width: CGFloat(width)).padding(16).background(VPColor.abyss)
                        .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                    let image = try #require(ImageRenderer(content: content).uiImage)
                    #expect(image.size.width == CGFloat(width + 32) && image.size.height > 260)
                    if let output = ProcessInfo.processInfo.environment["VPSTUDIO_CINEMA_LIGHTS_OUT"] {
                        let name = "preview-\(scene.rawValue)-\(name).png"
                        try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
                    }
                }
            }
        }
    }
}
#endif
