#if os(visionOS)
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Immersive Track Picker")
struct ImmersiveTrackPickerTests {
    @Test func captionAppearanceUsesOwnedEditsWithoutSelectingATrackOrClosing() throws {
        let picker = ImmersiveTrackPicker()
        var selects = 0
        let off = ImmersiveTrackPicker.Choice("Off", isSelected: true) { selects += 1; return true }
        var edits: [ImmersiveTrackPicker.CaptionEdit] = []
        picker.showSubtitles(choices: [off], ownsInventory: { true }) { edit in
            edits.append(edit)
            return true
        }
        let tracks = try #require(picker.presentation)
        #expect(tracks.offersCaptionAppearance)
        #expect(!picker.editCaptionAppearance(.size(36), in: tracks.id))
        #expect(picker.openCaptionAppearance(from: tracks.id))
        let appearance = try #require(picker.presentation)
        #expect(appearance.kind == .captionAppearance)
        #expect(appearance.id != tracks.id)
        #expect(appearance.rows.isEmpty && !appearance.offersCaptionAppearance)
        #expect(!picker.select(off.row.id, in: tracks.id))
        #expect(selects == 0)
        let cyan = SubtitleTextAppearance(textColorHex: "#5CE1FF", backgroundOpacity: 0.8)
        #expect(picker.editCaptionAppearance(.size(36), in: appearance.id))
        #expect(picker.editCaptionAppearance(.appearance(cyan), in: appearance.id))
        #expect(picker.editCaptionAppearance(.retry, in: appearance.id))
        #expect(edits == [.size(36), .appearance(cyan), .retry])
        #expect(picker.presentation?.id == appearance.id)
    }

    @Test func retiredEditorAndInvalidSourceCannotEditOrRetry() throws {
        let picker = ImmersiveTrackPicker()
        var ownsMedia = true
        var writes = 0
        func open() throws -> UUID {
            picker.showSubtitles(choices: [], ownsInventory: { ownsMedia }) { _ in writes += 1; return true }
            #expect(picker.openCaptionAppearance(from: try #require(picker.presentation?.id)))
            return try #require(picker.presentation?.id)
        }
        let first = try open()
        ownsMedia = false
        #expect(!picker.editCaptionAppearance(.size(48), in: first))
        #expect(picker.presentation?.needsRefresh == true)
        ownsMedia = true
        #expect(!picker.editCaptionAppearance(.retry, in: first))
        let second = try open()
        #expect(second != first)
        #expect(!picker.editCaptionAppearance(.size(48), in: first))
        #expect(picker.presentation?.id == second)
        picker.dismiss(second)
        #expect(!picker.editCaptionAppearance(.retry, in: second))
        #expect(writes == 0)
    }

    @Test func appearanceIsNotOfferedByUnownedTrackMenus() throws {
        let picker = ImmersiveTrackPicker()
        picker.show(.subtitles, choices: [], ownsInventory: { true })
        let regular = try #require(picker.presentation)
        #expect(!regular.offersCaptionAppearance)
        #expect(!picker.openCaptionAppearance(from: regular.id))
        picker.showSubtitles(choices: [], ownsInventory: { false }) { _ in
            Issue.record("Retired tracks could edit appearance")
            return false
        }
        let retired = try #require(picker.presentation)
        #expect(!picker.openCaptionAppearance(from: retired.id))
        #expect(picker.presentation?.needsRefresh == true)
    }

    @Test func roomStyleGuidanceFollowsTheCurrentTrackWithoutLeakingAcrossMenus() throws {
        let picker = ImmersiveTrackPicker()
        var ownsInventory = true
        var context = PlayerCaptionAppearanceContext.imageTrack
        var edits: [ImmersiveTrackPicker.CaptionEdit] = []
        picker.showSubtitles(choices: [], ownsInventory: { ownsInventory }, captionAppearanceContext: { context }) {
            edits.append($0)
            return true
        }
        let tracks = try #require(picker.presentation?.id)
        #expect(picker.captionAppearanceContext(in: tracks) == .imageTrack)
        #expect(picker.openCaptionAppearance(from: tracks))
        let style = try #require(picker.presentation?.id)
        #expect(picker.captionAppearanceContext(in: tracks) == nil)
        #expect(picker.captionAppearanceContext(in: style) == .imageTrack)
        #expect(picker.editCaptionAppearance(.size(36), in: style))
        #expect(edits == [.size(36)])
        context = .noSelection
        #expect(picker.captionAppearanceContext(in: style) == .noSelection)
        ownsInventory = false
        #expect(picker.captionAppearanceContext(in: style) == nil)
        #expect(!picker.editCaptionAppearance(.size(48), in: style))
        picker.showSubtitles(choices: [], ownsInventory: { true }) { _ in false }
        let next = try #require(picker.presentation?.id)
        #expect(picker.captionAppearanceContext(in: next) == .preferences)
        #expect(picker.captionAppearanceContext(in: style) == nil)
        #expect(edits == [.size(36)])
    }

    @Test func roomEditorUsesTheLiveSharedCaptionAndPersistenceHandlers() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        func source(_ path: String) throws -> String {
            try String(contentsOf: root.appendingPathComponent("VPStudio/Views/" + path), encoding: .utf8)
        }
        let room = try source("Immersive/ImmersivePlayerControlsView.swift")
        #expect(room.contains("ImmersiveCaptionAppearanceEditor(context: captionAppearanceContext, onEdit: onCaptionEdit)"))
        #expect(room.contains("PlayerCaptionAppearanceIntro(fontSize: fontSize, appearance: appearance, context: context)"))
        #expect(room.contains("captionAppearanceContext(in: presentation.id)"))
        #expect(room.contains("openCaptionAppearance(from: presentation.id)"))
        #expect(room.contains("editCaptionAppearance(edit, in: presentation.id)"))
        #expect(room.contains("engine.subtitleTextAppearance"))
        #expect(room.contains("engine.immersiveCaptionAppearanceStorage"))
        #expect(room.contains("PlayerCaptionSizePolicy.presets"))
        #expect(room.contains("SubtitleTextAppearance.presets"))
        let player = try source("Windows/Player/PlayerView.swift")
        #expect(player.contains("onCaptionEdit: applyImmersiveCaptionEdit"))
        let start = try #require(player.range(of: "private func applyImmersiveCaptionEdit("))
        let end = try #require(player.range(of: "private func immersiveAudioChoices("))
        let handler = String(player[start.lowerBound..<end.lowerBound])
        for boundary in ["ownsImmersiveTrackPicker", "subtitleTextAppearanceStorage.permitsEditing",
                         "applySubtitleFontSize(size)", "applySubtitleTextAppearance(appearance)",
                         "retrySubtitleTextAppearance()"] {
            #expect(handler.contains(boundary))
        }
    }

    @Test func cinemaSeatChoicesVerifyGeometryAndPersistWithoutResettingTheRoom() throws {
        let domain = "CinemaLiveSeatFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(environmentDarkness: 0.42, ambientLighting: 0.65,
            immersionStyle: .mixed, useSurroundingsEffect: false, autoDimOnPlay: false,
            videoAspectRatio: 2.39, loadPersisted: false, defaults: defaults)
        let picker = ImmersiveTrackPicker()
        picker.showCinemaSeats(settings: settings, ownsInventory: { true })
        let menu = try #require(picker.presentation)
        #expect(menu.kind == .cinemaSeats)
        #expect(menu.kind.notification == .immersiveControlChooseCinemaSeat)
        #expect(menu.rows.map(\.name) == ["Front Row", "Up Close", "Balanced", "Back Row"])
        #expect(menu.rows.filter(\.isSelected).map(\.name) == ["Balanced"])
        #expect(settings.activePreset == .custom)
        #expect(defaults.persistentDomain(forName: domain) == nil)
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: false, isChoosingTrack: picker.presentation != nil
        ))

        let back = try #require(menu.rows.first { $0.name == "Back Row" })
        #expect(menu.rows.first?.detail == AsterSeat(.imax).detail)
        #expect(menu.rows.last?.detail == AsterSeat(.backRow).detail)
        #expect(menu.rows[1].detail == AsterSeat(.frontRow).detail)
        #expect(back.detail == AsterSeat(.backRow).detail)
        #expect(back.detail?.contains("Row 5") == true)
        #expect(picker.select(back.id, in: menu.id))
        #expect(picker.presentation == nil)
        #expect(!picker.select(back.id, in: menu.id))
        let reopened = CinemaSettings(defaults: defaults)
        #expect(reopened.activeSeatingPreset == .backRow)
        #expect(reopened.screenWidth == 4.5 && reopened.viewingDepth == 8)
        #expect(reopened.screenHeight == 0.5 && reopened.screenTilt == -3)
        #expect(reopened.immersionStyle == .mixed && reopened.environmentDarkness == 0.42)
        #expect(reopened.ambientLighting == 0.65 && !reopened.useSurroundingsEffect && !reopened.autoDimOnPlay)
        #expect(reopened.videoAspectRatio == 2.39)
    }

    @Test func backingOutOrLeavingCinemaCannotApplyARetiredSeat() throws {
        let domain = "CinemaRetiredSeatFixture.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let settings = CinemaSettings(seatOffset: [0, 0.5, 0.75], loadPersisted: false, defaults: defaults)
        let picker = ImmersiveTrackPicker()
        var activeRoom = true
        picker.showCinemaSeats(settings: settings, ownsInventory: { activeRoom })
        let old = try #require(picker.presentation)
        #expect(old.rows.filter(\.isSelected).map(\.name) == ["Balanced"])
        let front = try #require(old.rows.first { $0.name == "Front Row" })
        activeRoom = false
        #expect(!picker.select(front.id, in: old.id))
        #expect(picker.presentation?.needsRefresh == true)
        activeRoom = true
        picker.showCinemaSeats(settings: settings, ownsInventory: { activeRoom })
        let new = try #require(picker.presentation)
        #expect(!picker.select(front.id, in: old.id))
        picker.dismiss(new.id)
        #expect(!picker.select(try #require(new.rows.last).id, in: new.id))
        #expect(settings.activeSeatingPreset == .custom)
        #expect(settings.seatOffset == [0, 0.5, 0.75])
        #expect(defaults.persistentDomain(forName: domain) == nil)
    }

    @Test func exactSpeedCanBeChosenDirectlyWithoutCyclingThroughOtherRates() throws {
        let picker = ImmersiveTrackPicker()
        var selections: [Float] = []
        picker.showSpeed(currentRate: 1.25, ownsInventory: { true }) { selections.append($0) }
        let menu = try #require(picker.presentation)
        #expect(menu.kind == .speed)
        #expect(menu.rows.map(\.name) == ["0.25×", "0.5×", "0.75×", "1×", "1.25×", "1.5×", "1.75×", "2×", "3×"])
        #expect(menu.rows.filter(\.isSelected).map(\.name) == ["1.25×"])
        #expect(selections.isEmpty)
        let slow = try #require(menu.rows.first)
        #expect(picker.select(slow.id, in: menu.id))
        #expect(!picker.select(slow.id, in: menu.id))
        #expect(picker.presentation == nil)
        #expect(selections == [0.25])
    }

    @Test func backAndReplacedSourceCannotChangeTheSpeed() throws {
        let picker = ImmersiveTrackPicker()
        var ownsInventory = true
        var selections: [Float] = []
        picker.showSpeed(currentRate: 1.75, ownsInventory: { ownsInventory }) { selections.append($0) }
        let stale = try #require(picker.presentation)
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: false, isChoosingTrack: picker.presentation != nil
        ))
        ownsInventory = false
        #expect(!picker.select(try #require(stale.rows.last).id, in: stale.id))
        #expect(picker.presentation?.needsRefresh == true)
        ownsInventory = true
        picker.showSpeed(currentRate: 1.5, ownsInventory: { ownsInventory }) { selections.append($0) }
        let current = try #require(picker.presentation)
        #expect(current.rows.filter(\.isSelected).map(\.name) == ["1.5×"])
        #expect(!picker.select(try #require(stale.rows.last).id, in: stale.id))
        picker.dismiss(current.id)
        #expect(!picker.select(try #require(current.rows.first).id, in: current.id))
        #expect(selections.isEmpty)
        #expect(picker.presentation == nil)
        #expect(ImmersiveControlsPolicy.shouldAutoDismissControls(
            isVoiceOverRunning: false, isChoosingTrack: picker.presentation != nil
        ))
    }

    @Test func sameNamedTracksDispatchTheExactChoiceOnlyOnce() throws {
        let picker = ImmersiveTrackPicker()
        var selected: [Int] = []
        let main = ImmersiveTrackPicker.Choice("English", detail: "Stereo", isSelected: true) {
            selected.append(5)
            return true
        }
        let commentary = ImmersiveTrackPicker.Choice("English", detail: "Commentary", isSelected: false) {
            selected.append(9)
            return true
        }
        picker.show(.audio, choices: [main, commentary], ownsInventory: { true })
        let menu = try #require(picker.presentation)
        #expect(menu.rows.map(\.detail) == ["Stereo", "Commentary"])
        #expect(menu.rows.map(\.isSelected) == [true, false])
        #expect(!picker.select(UUID(), in: menu.id))
        #expect(selected.isEmpty)
        #expect(picker.select(commentary.row.id, in: menu.id))
        #expect(picker.presentation == nil)
        #expect(!picker.select(main.row.id, in: menu.id))
        #expect(selected == [9])
    }

    @Test func roomAudioFilterKeepsOpaqueChoicesAndNeverSelectsOnSearch() throws {
        let picker = ImmersiveTrackPicker()
        var ownsInventory = true
        var selections: [Int] = []
        let tracks: [PlayerTitlePreferences.Track] = [
            .init(name: "English", language: "en"),
            .init(name: "English", language: "en", declaredRole: .audioDescription),
            .init(name: "Dialogue", language: "pt-BR"),
            .init(name: "Dialogue", language: "pt-PT"),
            .init(name: "English [AD]", language: "en"),
            .init(name: "English Commentary", language: "en")
        ]
        let rows = tracks.enumerated().map { index, track in
            ImmersiveTrackPicker.Choice(audio: track, isSelected: index == 0) {
                selections.append(index)
                return true
            }
        }
        picker.show(.audio, choices: rows, ownsInventory: { ownsInventory })
        let menu = try #require(picker.presentation)
        func filtered(_ query: String) -> ImmersiveAudioTrackMenu.Results {
            .init(rows: menu.rows, query: query)
        }
        let initial = filtered("")
        #expect(initial.showsFilter && initial.trackCount == 6)
        #expect(initial.matches.map(\.id) == menu.rows.map(\.id))
        #expect(initial.current == nil)
        let description = filtered("english ad")
        #expect(description.matches.map(\.id) == [menu.rows[1].id, menu.rows[4].id])
        #expect(description.current?.id == menu.rows[0].id)
        let portugal = filtered("pt-PT")
        #expect(portugal.current?.id == menu.rows[0].id)
        #expect(portugal.matches.map(\.id) == [menu.rows[3].id])
        #expect(filtered("Korean").matches.isEmpty)
        #expect(filtered("Korean").current?.id == menu.rows[0].id)
        #expect(filtered("").matches.count == 6)
        #expect(selections.isEmpty)
        #expect(picker.presentation?.id == menu.id)

        ownsInventory = false
        #expect(!picker.select(try #require(portugal.matches.first).id, in: menu.id))
        #expect(picker.presentation?.needsRefresh == true)
        #expect(selections.isEmpty)
    }

    @Test func invalidSourceCannotSelectEvenOffAndReopeningReplacesItsAuthority() throws {
        let picker = ImmersiveTrackPicker()
        var ownsInventory = true
        var offCalls = 0
        let off = ImmersiveTrackPicker.Choice("Off", isSelected: false) {
            offCalls += 1
            return true
        }
        picker.show(.subtitles, choices: [off], ownsInventory: { ownsInventory })
        let old = try #require(picker.presentation)
        ownsInventory = false
        #expect(!picker.select(off.row.id, in: old.id))
        #expect(picker.presentation?.needsRefresh == true)
        #expect(offCalls == 0)

        ownsInventory = true
        #expect(!picker.select(off.row.id, in: old.id))
        picker.show(.subtitles, choices: [off], ownsInventory: { ownsInventory })
        let refreshed = try #require(picker.presentation)
        picker.dismiss(old.id)
        #expect(refreshed.id != old.id)
        #expect(!picker.select(off.row.id, in: old.id))
        #expect(picker.select(off.row.id, in: refreshed.id))
        #expect(offCalls == 1)
    }

    @Test func decoderRejectingAnObsoleteChoiceOffersRefreshWithoutSelectingAnotherRow() throws {
        let picker = ImmersiveTrackPicker()
        var requests: [String] = []
        let old = ImmersiveTrackPicker.Choice("Original", isSelected: false) {
            requests.append("old")
            return false
        }
        let fallback = ImmersiveTrackPicker.Choice("Alternate", isSelected: true) {
            requests.append("fallback")
            return true
        }
        picker.show(.audio, choices: [old, fallback], ownsInventory: { true })
        let menu = try #require(picker.presentation)
        #expect(!picker.select(old.row.id, in: menu.id))
        #expect(picker.presentation?.needsRefresh == true)
        #expect(!picker.select(fallback.row.id, in: menu.id))
        #expect(requests == ["old"])
    }

    @Test func engineResetRevokesThePresentedTrackIDsEvenWhenRetainingLoadedText() throws {
        let engine = VPPlayerEngine()
        let source = UUID()
        engine.resetSessionState(loadedSubtitleOwner: source)
        let choice = ImmersiveTrackPicker.Choice("French", isSelected: false) {
            Issue.record("Reset picker invoked old track action")
            return true
        }
        let picker = engine.immersiveTrackPicker
        picker.show(.subtitles, choices: [choice], ownsInventory: { true })
        let menu = try #require(picker.presentation)
        engine.resetSessionState(loadedSubtitleOwner: source)
        #expect(picker.presentation == nil)
        #expect(!picker.select(choice.row.id, in: menu.id))
    }

    @Test func transportAutoHideWaitsForTrackChoiceAndResumesAfterBack() throws {
        let picker = ImmersiveTrackPicker()
        func canHide() -> Bool {
            ImmersiveControlsPolicy.shouldAutoDismissControls(
                isVoiceOverRunning: false, isChoosingTrack: picker.presentation != nil
            )
        }
        #expect(canHide())
        picker.show(.audio, choices: [], ownsInventory: { true })
        let menu = try #require(picker.presentation)
        #expect(!canHide())
        picker.dismiss(menu.id)
        #expect(canHide())
        #expect(!ImmersiveControlsPolicy.shouldAutoDismissControls(isVoiceOverRunning: true))
    }
}
#endif
