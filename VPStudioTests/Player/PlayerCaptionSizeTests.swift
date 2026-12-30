import AVFoundation
import Foundation
import GRDB
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Live caption size and rendering")
struct PlayerCaptionSizeTests {
    @Test(arguments: [12.0, 18, 24, 30, 36, 48])
    func fullMacScaleRangeRoundTrips(_ size: Double) {
        #expect(PlayerCaptionSizePolicy.fontSize(for: PlayerCaptionSizePolicy.scale(for: size)) == size)
        #expect(PlayerCaptionSizePolicy.scale(for: size) >= 0.5)
        #expect(PlayerCaptionSizePolicy.scale(for: size) <= 2)
    }

    @Test func malformedSizesNeverReachRenderers() {
        for size in [Double.nan, .infinity, -.infinity] {
            #expect(SubtitleSettingsPolicy.clampedFontSize(size) == 24)
            #expect(PlayerCaptionSizePolicy.scale(for: size) == 1)
            #expect(PlayerCaptionSizePolicy.fontSize(for: size) == 24)
        }
        #expect(SubtitleSettingsPolicy.resolvedFontSize("nan") == 24)
        #expect(SubtitleSettingsPolicy.resolvedFontSize("inf") == 24)
        #expect(PlayerCaptionSizePolicy.fontSize(for: -.greatestFiniteMagnitude) == 12)
        #expect(PlayerCaptionSizePolicy.fontSize(for: .greatestFiniteMagnitude) == 48)
    }

    @Test func fineNudgesAndBoundsHaveVisibleHonestLabels() {
        #expect(abs(PlayerCaptionSizePolicy.adjusted(24, by: 1) - 25.2) < 0.0001)
        #expect(PlayerCaptionSizePolicy.label(PlayerCaptionSizePolicy.adjusted(24, by: 1)) == "105%")
        #expect(PlayerCaptionSizePolicy.adjusted(12, by: -1) == 12)
        #expect(PlayerCaptionSizePolicy.adjusted(48, by: 1) == 48)
        #expect(PlayerCaptionSizePolicy.label(12) == "50%")
        #expect(PlayerCaptionSizePolicy.label(48) == "200%")
    }

    @Test(arguments: [36.0, 60, 80])
    func immersiveScalePreservesTheViewingDistanceDefault(_ base: Double) {
        #expect(PlayerCaptionSizePolicy.immersiveFontSize(fontSize: 12, base: base) == base / 2)
        #expect(PlayerCaptionSizePolicy.immersiveFontSize(fontSize: 24, base: base) == base)
        #expect(PlayerCaptionSizePolicy.immersiveFontSize(fontSize: 48, base: base) == base * 2)
    }

    @Test func productionPanelsAndImmersiveScenesShareTheLiveChoice() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        #expect(player.contains("playbackOptionsPage(\"Text Caption Style\") {\n                        captionAppearanceControls"))
        #expect(player.contains(".keptDestination(isPresented: $isShowingSubtitleTools) { subtitleToolsPage }"))
        let tools = try #require(player.range(of: "private var subtitleToolsPage: some View"))
        let styleLink = try #require(player[tools.upperBound...].range(of: #".accessibilityIdentifier("player.captions.appearance")"#))
        let style = player[tools.upperBound..<styleLink.lowerBound]
        #expect(style.contains("NavigationLink {"))
        #expect(style.contains("captionAppearanceShortcut"))
        #expect(style.contains("ScrollView { captionAppearanceControls.padding(24) }"))
        #expect(style.contains(#".navigationTitle("Text Caption Style")"#))
        #expect(style.contains(#"Button("Done", action: closeSubtitlePicker)"#))
        #expect(style.contains(#".accessibilityLabel("Close subtitle menu")"#))
        #expect(player.contains("PlayerCaptionAppearanceControl(fontSize: subtitleFontSize, appearance: engine.subtitleTextAppearance"))
        #expect(player.contains("savePlayerSubtitleFontSize(size)"))
        #expect(player.contains("nativeApplePlayer.updateSubtitleFontSize(size)"))
        #expect(player.contains("engine.subtitleFontSizeOverride = size"))
        #expect(player.contains("Button(action: closeSubtitlePicker)"))
        #expect(player.contains("let size = PlayerToolsMenuSize(container: measuredChromeContainerSize,\n            usesAccessibilityText: dynamicTypeSize.isAccessibilitySize)"))
        // Since candidate 76 the details panel is also held to the room above the dock.
        #expect(player.contains("presentationMinHeight: min(size.minHeight, aboveDock.maxHeight),\n            presentationMaxHeight: min(size.maxHeight, aboveDock.maxHeight)"))
        let standard = PlayerToolsMenuSize(container: .zero, usesAccessibilityText: false)
        let accessibility = PlayerToolsMenuSize(container: .zero, usesAccessibilityText: true)
        #expect(accessibility.maxHeight > standard.maxHeight && accessibility.maxWidth > standard.maxWidth)
        let ribbon = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Immersive/ImmersiveSubtitleRenderer.swift"), encoding: .utf8)
        #expect(ribbon.contains("fontSize: engine.subtitleFontSizeOverride ?? fallbackFontSize"))
        #expect(ribbon.contains("fontSize: PlayerCaptionSizePolicy.immersiveFontSize("))
        for file in ["CustomEnvironmentView.swift", "HDRISkyboxEnvironment.swift", "Cinema/CinemaImmersiveContent.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Immersive/\(file)"), encoding: .utf8)
            #expect(source.contains("ImmersiveScreenCaptions(baseFontSize:"))
            #expect(source.contains("fallbackFontSize: subtitleFontSize"))
            #expect(source.contains("settingsManager.playerSubtitleFontSize()"))
            #expect(source.contains("subtitleFontSize = SubtitleSettingsPolicy.resolvedSavedFontSize("))
            #expect(!source.contains("getString(key: SettingsKeys.subtitleFontSize)"))
        }
    }

    @Test func styleGuidanceDoesNotPromiseToRestyleImageOrSystemCaptions() {
        #expect(PlayerCaptionAppearanceContext.imageTrack.guidance.contains("keep their original look"))
        #expect(PlayerCaptionAppearanceContext.imageTrack.guidance.contains("Choose a text track"))
        #expect(PlayerCaptionAppearanceContext.imageTrack.shortcutDetail?.contains("text style only") == true)
        #expect(PlayerCaptionAppearanceContext.noSelection.guidance.contains("No subtitle track is selected"))
        #expect(PlayerCaptionAppearanceContext.appleTheater.guidance.contains("may use the track’s own styling"))
        #expect(PlayerCaptionAppearanceContext.preferences.guidance.contains("style text captions"))
        #expect(PlayerCaptionAppearanceContext.preferences.shortcutDetail == nil)
    }

    @Test func imageGuidanceUsesTheOwnedSelectionAndSeparatesStyleFromTiming() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private var captionAppearanceContext:"))
        let end = try #require(player.range(of: "private func setSubtitleTextAppearanceStorage("))
        let style = player[start.lowerBound..<end.lowerBound]
        #expect(style.contains("nativeApplePlayer.isPresented { return .appleTheater }"))
        #expect(style.contains("guard subtitlePresentationIsActive else { return .noSelection }"))
        #expect(style.contains("if hasSelectedNativeBitmapSubtitle { return .imageTrack }"))
        #expect(style.contains("let selected = coordinator.subtitles.selected, selected.isImageSubtitle"))
                #expect(style.contains("choice.owns(selected, in: compatibilityTrackScope"))
        #expect(style.contains("onSizeChange: applySubtitleFontSize"))
        #expect(style.contains("onChange: applySubtitleTextAppearance"))
        #expect(!style.contains("canAdjustSubtitleSync"))
        #expect(player.contains("isImageSubtitle: track.isImageSubtitle"))
        #expect(player.contains("formatDetail: track.isImageSubtitle ? \"Image subtitle\" : nil"))
    }

}

@Suite("Caption size persistence and data protections", .serialized)
struct PlayerCaptionSizePersistenceTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Caption size never writes credentials") }
        func deleteSecret(for key: String) async throws {}
        func deleteAllSecrets() async throws {}
    }

    @Test func sizePersistsAcrossAReopenedStoreWithoutChangingPlaybackChoices() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.setString(key: "unrelated-choice", value: "keep")
        try await settings.savePlayerSubtitleFontSize(48)
        #expect(try await settings.playerSubtitleFontSize() == 48)
        try await settings.savePlayerSubtitleFontSize(12)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reopened.playerSubtitleFontSize() == 12)
        #expect(try await reopened.getString(key: "unrelated-choice") == "keep")
    }

    @Test func persistedInputIsBoundedBeforeItEntersTheStore() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.savePlayerSubtitleFontSize(.infinity)
        #expect(try await settings.playerSubtitleFontSize() == 24)
        try await settings.savePlayerSubtitleFontSize(1_000)
        #expect(try await settings.playerSubtitleFontSize() == 48)
        try await settings.setString(key: SettingsKeys.subtitleFontSize, value: "  30\n")
        #expect(try await settings.playerSubtitleFontSize() == 30)
    }

    @Test func guestModeDoesNotPersistSizeChanges() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.savePlayerSubtitleFontSize(30)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.savePlayerSubtitleFontSize(48)
        #expect(try await settings.playerSubtitleFontSize() == 30)
    }

    @Test func aPreResetStoreCannotRecreateTheSizePreference() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets(), mutationGate: gate, mutationGeneration: 0)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()
        await #expect(throws: DataMutationGateError.staleGeneration) { try await settings.savePlayerSubtitleFontSize(48) }
        #expect(try await database.getSetting(key: SettingsKeys.subtitleFontSize) == nil)
    }
}

@Suite("Subtitle text appearance and renderer ownership")
struct SubtitleTextAppearanceTests {
    @Test func mixedColorChangesOnlyTheRequestedByteAcrossItsFullRange() {
        let original = SubtitleTextAppearance(textColorHex: "#0257fc", backgroundOpacity: 0.37)
        for channel in SubtitleTextAppearance.Channel.allCases {
            for byte in 0...255 {
                let edited = original.adjusting(channel, to: Double(byte))
                #expect(edited.intensity(channel) == Double(byte))
                #expect(edited.adjusting(channel, to: original.intensity(channel)) == original)
                #expect(edited.backgroundOpacity == 0.37)
            }
        }
        #expect(original.adjusting(.red, to: 125.6).textColorHex == "#7e57fc")
        #expect(original.adjusting(.green, to: -1).textColorHex == "#0200fc")
        #expect(original.adjusting(.blue, to: .greatestFiniteMagnitude).textColorHex == "#0257ff")
        #expect(original.adjusting(.red, to: .nan) == original)
        #expect(original.adjusting(.blue, to: .infinity) == original)
        #expect(SubtitleTextAppearance.backgroundPresets == [0, 0.35, 0.65, 0.95])
    }

    @Test(arguments: ["", "#fff", "#12345g", "red", "url(secret)", "＃ffffff", "#fffffff"])
    func malformedColorsUseARealSafeDefault(_ value: String) {
        #expect(SubtitleTextAppearance(textColorHex: value).textColorHex == "#ffffff")
    }

    @Test func referenceColorsCustomValuesAndPercentagesRoundTrip() {
        for preset in SubtitleTextAppearance.presets {
            let value = SubtitleTextAppearance(textColorHex: preset.hex.uppercased(), backgroundOpacity: 0.55)
            #expect(value.textColorHex == preset.hex)
            #expect(value.colorName == preset.name)
            #expect(SubtitleTextAppearance(storage: value.storageValues) == value)
            #expect(value.backgroundLabel == "55%")
        }
        let custom = SubtitleTextAppearance(textColorHex: " #12AbEf ", backgroundOpacity: 0.333)
        #expect(custom.textColorHex == "#12abef" && custom.colorName == "Custom")
        #expect(custom.backgroundOpacity == 0.33)
        #expect(custom.rgb.red == Double(0x12) / 255)
        #expect(custom.rgb.green == Double(0xab) / 255)
        #expect(custom.rgb.blue == Double(0xef) / 255)
        #expect(SubtitleTextAppearance(storage: [:]) == .default)
        #expect(SubtitleTextAppearance.default.backgroundOpacity == 0.8)
    }

    @Test func corruptOpacityCannotEscapeTheRendererRange() {
        for value in [Double.nan, .infinity, -.infinity] {
            #expect(SubtitleTextAppearance(backgroundOpacity: value).backgroundOpacity == 0.8)
        }
        #expect(SubtitleTextAppearance(backgroundOpacity: -100).backgroundOpacity == 0)
        #expect(SubtitleTextAppearance(backgroundOpacity: 100).backgroundOpacity == 0.95)
        #expect(SubtitleTextAppearance(storage: [SettingsKeys.subtitleBackgroundOpacity: "nan"]).backgroundOpacity == 0.8)
        #expect(SubtitleTextAppearance(storage: [SettingsKeys.subtitleBackgroundOpacity: "bad"]).backgroundOpacity == 0.8)
    }

    @Test func onlyAnExplicitDifferenceRequiresWebVTTDefaults() {
        #expect(!SubtitleTextAppearance.default.requiresNativeStyleRule(fontSize: 24))
        #expect(!SubtitleTextAppearance.default.requiresNativeStyleRule(fontSize: .nan))
        #expect(SubtitleTextAppearance.default.requiresNativeStyleRule(fontSize: 36))
        #expect(SubtitleTextAppearance(textColorHex: "#ffe066").requiresNativeStyleRule(fontSize: 24))
        #expect(SubtitleTextAppearance(backgroundOpacity: 0).requiresNativeStyleRule(fontSize: 24))
        #expect(!CaptionAppearanceStorageState.loading.permitsEditing)
        #expect(!CaptionAppearanceStorageState.loadFailed.permitsEditing)
        #expect(CaptionAppearanceStorageState.ready.permitsEditing)
        #expect(CaptionAppearanceStorageState.saveFailed.permitsEditing)
    }

    #if os(visionOS)
    @Test func mixedColorAndClearBackgroundReachWebVTTStyleRules() throws {
        let appearance = SubtitleTextAppearance(backgroundOpacity: 0)
            .adjusting(.red, to: 16).adjusting(.green, to: 128).adjusting(.blue, to: 241)
        let rule = try #require(NativeEmbeddedCaptionPolicy.styleRule(fontSize: 24, appearance: appearance))
        let attributes = rule.textMarkupAttributes
        let expectedColor: [Double] = [1, 16.0 / 255, 128.0 / 255, 241.0 / 255]
        #expect((attributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] as? [Double]) == expectedColor)
        #expect((attributes[kCMTextMarkupAttribute_BackgroundColorARGB as String] as? [Double]) == [0, 0, 0, 0])
    }

    @Test func nativeRendererOwnershipAlwaysReturnsExpandedCaptionsToAVKit() {
        for expanded in [false, true] {
            for transitioning in [false, true] {
                #expect(NativeEmbeddedCaptionPolicy.appRendersCaptions(isExpanded: expanded,
                    isTransitioning: transitioning) == (!transitioning && !expanded))
            }
        }
    }

    @Test func webVTTDefaultsCarryRealSizeColorAndBackgroundAttributes() throws {
        let appearance = SubtitleTextAppearance(textColorHex: "#ffe066", backgroundOpacity: 0.5)
        let rule = try #require(NativeEmbeddedCaptionPolicy.styleRule(fontSize: 48, appearance: appearance))
        let attributes = rule.textMarkupAttributes
        #expect((attributes[kCMTextMarkupAttribute_RelativeFontSize as String] as? NSNumber)?.doubleValue == 200)
        #expect((attributes[kCMTextMarkupAttribute_ForegroundColorARGB as String] as? [Double]) == [1, 1, Double(0xe0) / 255, Double(0x66) / 255])
        #expect((attributes[kCMTextMarkupAttribute_BackgroundColorARGB as String] as? [Double]) == [0.5, 0, 0, 0])
        #expect(NativeEmbeddedCaptionPolicy.restoredStyleRules(nil).isEmpty)
    }

    @Test @MainActor func nativeAppearanceIsLiveAndRestoresSourceStylesWithoutReplacingOrSeeking() throws {
        let originalRule = try #require(AVTextStyleRule(textMarkupAttributes: [kCMTextMarkupAttribute_RelativeFontSize as String: 125]))
        let sourceItem = AVPlayerItem(asset: AVMutableComposition())
        sourceItem.textStyleRules = [originalRule]
        let player = AVPlayer(playerItem: sourceItem)
        let presentation = NativeApplePlayerPresentation()
        let empty = AnyView(EmptyView())
        let controller = presentation.embeddedController(player: player, information: .init(title: "Fixture"), overlay: empty,
            interactiveOverlay: false, subtitles: empty, tools: empty)
        let item = player.currentItem
        presentation.updateSubtitleFontSize(36)
        #expect(sourceItem.textStyleRules?.count == 2)
        presentation.updateSubtitleTextAppearance(SubtitleTextAppearance(textColorHex: "#ffe066", backgroundOpacity: 0.55))
        presentation.updateSubtitleFontSize(24)
        #expect(sourceItem.textStyleRules?.count == 2)
        presentation.updateSubtitleTextAppearance(.default)
        #expect(sourceItem.textStyleRules?.count == 1 && sourceItem.textStyleRules?.first === originalRule)
        let updated = presentation.embeddedController(player: player, information: .init(title: "Fixture"), overlay: empty,
            interactiveOverlay: false, subtitles: empty, tools: empty, existingController: controller)
        #expect(updated === controller && updated.player === player && player.currentItem === item)
        #expect(player.rate == 0)
        #expect(sourceItem.textStyleRules?.count == 1 && sourceItem.textStyleRules?.first === originalRule)
        presentation.reset()
        #expect(sourceItem.textStyleRules?.count == 1 && sourceItem.textStyleRules?.first === originalRule)
    }

    @Test func nativeCaptionObserverIsMountedBeforeExpandedReparenting() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let player = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        let start = try #require(player.range(of: "private var nativePlayerOverlay: AnyView"))
        let end = try #require(player.range(of: "private var nativePlayerSubtitleTools:", range: start.upperBound..<player.endIndex))
        let captions = player[start.upperBound..<end.lowerBound]
        let caption = try #require(captions.range(of: "NativeAppleSubtitleOverlay(presentation:"))
        #expect(!captions[..<caption.lowerBound].contains("if"))
        let presentation = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/NativeApplePlayerPresentation.swift"), encoding: .utf8)
        #expect(presentation.contains("if presentation.isPresented, !presentation.routesLoadedTextNatively,"))
        #expect(presentation.contains("let text = engine.currentSubtitleText, engine.subtitlesEnabled, !engine.hasPlaybackEnded"))
        #expect(presentation.contains("NativeEmbeddedCaptionPolicy.appRendersCaptions(isExpanded: isPresented, isTransitioning: isTransitioning)"))
    }

    @Test @MainActor func aNonTextNativeRepresentationKeepsSystemRenderingUntilRealTextReturns() {
        let item = AVPlayerItem(asset: AVMutableComposition())
        var text: String?
        let relay = NativeEmbeddedCaptionRelay(item: item) { text = $0 }
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [], nativeSampleBuffers: [Data([1])], forItemTime: .zero)
        #expect(text == nil && !relay.output.suppressesPlayerRendering)
        relay.renderInApp(true)
        #expect(!relay.output.suppressesPlayerRendering)
        relay.legibleOutput(relay.output, didOutputAttributedStrings: [NSAttributedString(string: "Text cue")], nativeSampleBuffers: [], forItemTime: .zero)
        #expect(text == "Text cue" && relay.output.suppressesPlayerRendering)
        relay.detach()
    }
    #endif

    @Test func everyCaptionSurfaceAndBothSettingsEntriesUseTheSharedAppearance() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        for relative in ["Views/Windows/Player/KSEmbeddedSubtitleOverlay.swift", "Views/Windows/Player/NativeWindowCaptionLayer.swift",
                         "Views/Windows/Player/NativeApplePlayerPresentation.swift", "Views/Immersive/ImmersiveSubtitleRenderer.swift"] {
            let source = try String(contentsOf: root.appendingPathComponent("VPStudio/" + relative), encoding: .utf8)
            #expect(source.contains(".foregroundStyle(appearance.textColor)"))
            #expect(source.contains(".background(appearance.backgroundColor"))
        }
        let embedded = try String(contentsOf: root.appendingPathComponent(
            "VPStudio/Views/Windows/Player/NativeEmbeddedCaptions.swift"), encoding: .utf8)
        #expect(embedded.contains("NativeWindowCaptionLayer(content: caption, fontSize: fontSize, appearance: appearance,"))
        let settings = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Settings/Destinations/SubtitleSettingsView.swift"), encoding: .utf8)
        #expect(settings.contains("PlayerCaptionAppearanceControl(fontSize: fontSize"))
        #expect(settings.contains("guard hasLoadedOpenSubtitlesKey, hasEditedOpenSubtitlesKey else { return }"))
        #expect(settings.contains("guard !isLoadingSettings, hasLoadedOpenSubtitlesKey else { return }"))
        #expect(settings.contains("hasLoadedOpenSubtitlesKey = false"))
        #expect(settings.contains("Binding(get: { openSubsApiKey }, set: editOpenSubtitlesKey)"))
        #expect(!settings.contains(".onChange(of: openSubsApiKey)"))
        #expect(settings.contains("Retry Loading") == false) // The shared control owns retry UI.
    }
}

@Suite("Subtitle text appearance persistence", .serialized)
struct SubtitleTextAppearancePersistenceTests {
    private actor NoSecrets: SecretStore {
        func getSecret(for key: String) async throws -> String? { Issue.record("Appearance never reads credentials"); return nil }
        func setSecret(_ secret: String, for key: String) async throws { Issue.record("Appearance never writes credentials") }
        func deleteSecret(for key: String) async throws { Issue.record("Appearance never deletes credentials") }
        func deleteAllSecrets() async throws { Issue.record("Appearance never clears credentials") }
    }

    @Test func colorAndBackgroundPersistWithoutChangingFontTracksOrOtherSettings() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.savePlayerSubtitleFontSize(25.2)
        try await settings.setString(key: "unrelated-choice", value: "preserved")
        let desired = SubtitleTextAppearance(textColorHex: "#ffe066", backgroundOpacity: 0.55)
        try await settings.saveSubtitleTextAppearance(desired, respectsGuestMode: true)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reopened.subtitleTextAppearance() == desired)
        #expect(try await reopened.playerSubtitleFontSize() == 25.2)
        #expect(try await reopened.getString(key: "unrelated-choice") == "preserved")
        try await reopened.saveSubtitleTextAppearance(.default)
        #expect(try await reopened.subtitleTextAppearance() == .default)
        #expect(try await reopened.playerSubtitleFontSize() == 25.2)
    }

    @Test func mixedColorReopensWithTheSameOpacityAndRespectsGuestMode() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        let saved = SubtitleTextAppearance(backgroundOpacity: 0.35)
            .adjusting(.red, to: 254).adjusting(.green, to: 209).adjusting(.blue, to: 192)
        #expect(saved.textColorHex == "#fed1c0")
        #expect(saved.colorName == "Custom")
        try await settings.saveSubtitleTextAppearance(saved, respectsGuestMode: true)
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        try await settings.saveSubtitleTextAppearance(saved.adjusting(.green, to: 15), respectsGuestMode: true)
        let reopened = SettingsManager(database: database, secretStore: NoSecrets())
        #expect(try await reopened.subtitleTextAppearance() == saved)
        #expect(try await reopened.playerSubtitleFontSize() == nil)
    }

    @Test func guestPlayerChoicesRemainLiveOnlyButExplicitGlobalSettingsCanPersist() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.setBool(key: SettingsKeys.guestModeEnabled, value: true)
        let desired = SubtitleTextAppearance(textColorHex: "#9be7ff", backgroundOpacity: 0.15)
        try await settings.saveSubtitleTextAppearance(desired, respectsGuestMode: true)
        #expect(try await settings.subtitleTextAppearance() == .default)
        try await settings.saveSubtitleTextAppearance(desired)
        try await settings.savePlayerSubtitleFontSize(25.2, respectsGuestMode: false)
        #expect(try await settings.subtitleTextAppearance() == desired)
        #expect(try await settings.playerSubtitleFontSize() == 25.2)
    }

    @Test func failedTwoKeySaveRollsBackAndExplicitRetryDoesNotNeedARestart() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let path = directory.appendingPathComponent("appearance.sqlite").path
        let database = try DatabaseManager(path: path)
        try await database.migrate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets())
        try await settings.saveSubtitleTextAppearance(.default)
        let writer = try DatabaseQueue(path: path)
        try await writer.write { db in
            try db.execute(sql: "CREATE TRIGGER fail_appearance BEFORE INSERT ON app_settings WHEN NEW.key = 'subtitle_text_color' BEGIN SELECT RAISE(ABORT, 'controlled appearance write failure'); END")
        }
        let desired = SubtitleTextAppearance(textColorHex: "#9bffb0", backgroundOpacity: 0.15)
        await #expect(throws: (any Error).self) { try await settings.saveSubtitleTextAppearance(desired) }
        #expect(try await database.subtitleTextAppearanceSettings() == .default)
        await #expect(throws: (any Error).self) { _ = try await settings.subtitleTextAppearance() }
        try await writer.write { db in try db.execute(sql: "DROP TRIGGER fail_appearance") }
        try await settings.retryFailedSubtitleTextAppearanceSave()
        #expect(try await settings.subtitleTextAppearance() == desired)
        try await settings.retryFailedSubtitleTextAppearanceSave()
        #expect(try await settings.subtitleTextAppearance() == desired)
    }

    @Test func resetRejectsAnOldAppearanceWriterAndDoesNotRecreateItsKeys() async throws {
        let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
        try await database.migrate()
        let gate = DataMutationGate()
        let settings = SettingsManager(database: database, secretStore: NoSecrets(), mutationGate: gate, mutationGeneration: 0)
        await gate.beginReset(nextGeneration: 1)
        await gate.finishReset()
        await #expect(throws: DataMutationGateError.staleGeneration) {
            try await settings.saveSubtitleTextAppearance(SubtitleTextAppearance(textColorHex: "#ffe066"))
        }
        #expect(try await database.getSetting(key: SettingsKeys.subtitleTextColor) == nil)
        #expect(try await database.getSetting(key: SettingsKeys.subtitleBackgroundOpacity) == nil)
    }
}

#if os(visionOS)
@MainActor
@Suite("Caption editor layout")
struct PlayerCaptionEditorLayoutTests {
    @Test func oneToolAndItsPreviewFitWithoutTheOtherTwoPanels() throws {
        for (name, width, type, fontSize, limit) in [
            ("window", 392.0, DynamicTypeSize.large, 24.0, 440.0),
            ("settings", 520, .large, 24, 440),
            ("narrow", 256, .large, 24, 550),
            ("largest", 392, .accessibility5, 48, 760),
            ("narrow-largest", 276, .accessibility5, 24, 760)
        ] {
            let appearance = SubtitleTextAppearance(textColorHex: "#ffe066", backgroundOpacity: 0.65)
            for section in PlayerCaptionAppearanceControl.Section.allCases {
                let view = PlayerCaptionAppearanceControl(fontSize: fontSize, appearance: appearance,
                    onSizeChange: { _ in Issue.record("Layout changed the size") },
                    onChange: { _ in Issue.record("Layout changed the style") }, initialSection: section)
                let height = try render(view, "\(name)-\(section.rawValue)", width: width, type: type)
                print("CAPTION_EDITOR \(name) \(section.rawValue) \(height) of \(limit)")
                #expect(height < limit, "\(name) \(section) is \(height) pt, taller than a single tool (\(limit))")
            }
            let mixer = PlayerCaptionColorMixer(fontSize: fontSize, appearance: appearance,
                onCancel: { Issue.record("Unexpected cancellation") }, onApply: { _ in Issue.record("Unexpected save") })
            let height = try render(mixer, "\(name)-mix", width: width, type: type)
            #expect(height < limit)
        }
    }

    /// The chosen preset carries its tick in its corner, so it is exactly as wide as the others:
    /// six 60 pt presets, 4 pt apart, in one row of the window editor's 392 pt. (With the tick
    /// beside the label the chosen one was wider, the row wrapped to a grid and the Size tool
    /// stood 449 pt in a panel that holds 440: run 86.)
    @Test func theChosenSizePresetIsAsWideAsTheOthersAndTheRowFitsTheWindowEditor() async throws {
        let control = PlayerCaptionSizeControl(fontSize: 24) { _ in Issue.record("Layout changed the size") }
            .frame(width: 392).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, .large)
        let host = SwiftUIViewDiagnosticHost.LiveHost(control, width: 392, height: 320)
        defer { host.close() }
        func presets() -> [(label: String, frame: CGRect, chosen: Bool)] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap { element -> (label: String, frame: CGRect, chosen: Bool)? in
                guard let label = element.accessibilityLabel, label.hasSuffix("% subtitle size"),
                      element.accessibilityTraits.contains(.button) else { return nil }
                return (label, element.accessibilityFrame, element.accessibilityTraits.contains(.selected))
            }.sorted { $0.frame.minX < $1.frame.minX }
        }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { presets().count == 6 },
                     "presets found: \(presets().map(\.label)); shown: \(host.accessibleText())")
        let found = presets()
        print("CAPTION_PRESETS \(found.map { "\($0.label.prefix(4)) \($0.frame)\($0.chosen ? " chosen" : "")" })")
        #expect(found.filter(\.chosen).map(\.label) == ["100% subtitle size"])
        let widths = found.map(\.frame.width)
        #expect((widths.max() ?? 0) - (widths.min() ?? 0) <= 0.5, "the chosen preset is not the others' width: \(widths)")
        #expect(widths.allSatisfy { $0 >= VPSpace.minTapTarget - 0.5 }, "\(widths)")
        #expect(Set(found.map { ($0.frame.minY * 2).rounded() }).count == 1, "the presets wrapped: \(found.map(\.frame))")
        for (left, right) in zip(found, found.dropFirst()) {
            #expect(abs(right.frame.minX - left.frame.maxX - VPSpace.micro) <= 0.5,
                    "\(left.label) and \(right.label) are \(right.frame.minX - left.frame.maxX) pt apart, not \(VPSpace.micro)")
        }
    }

    @Test func failedLoadDoesNotExposeEditorsAndFailedSaveKeepsTheDraft() throws {
        func measure(_ state: CaptionAppearanceStorageState, _ name: String) throws -> CGFloat {
            let view = PlayerCaptionAppearanceControl(fontSize: 24,
                appearance: SubtitleTextAppearance(textColorHex: "#fed1c0", backgroundOpacity: 0.35),
                context: .expandedWebVTT, storageState: state, onSizeChange: { _ in Issue.record("Size edit") },
                onChange: { _ in Issue.record("Style edit") }, onRetry: { Issue.record("Implicit retry") },
                initialSection: .color)
            return try render(view, name, width: 392, type: .large)
        }
        let loadFailure = try measure(.loadFailed, "retry-load")
        let ready = try measure(.ready, "webvtt")
        let saveFailure = try measure(.saveFailed, "retry-save")
        #expect(loadFailure < ready)
        #expect(saveFailure > ready)
    }

    // ImageRenderer measures the SwiftUI layout; it doesn't draw native slider thumbs.
    private func render(_ view: some View, _ name: String, width: CGFloat, type: DynamicTypeSize) throws -> CGFloat {
        let root = view.frame(width: width).fixedSize(horizontal: false, vertical: true)
            .background(Color(white: 0.08)).environment(\.colorScheme, .dark).environment(\.dynamicTypeSize, type)
        let renderer = ImageRenderer(content: root)
        renderer.scale = 1
        let image = try #require(renderer.uiImage)
        #expect(image.size.width == width)
        #expect(image.size.height > 104)
        if let directory = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_STYLE_OUTPUT"] {
            let dest = URL(fileURLWithPath: directory).appendingPathComponent(name + ".png")
            try #require(image.pngData()).write(to: dest)
        }
        return image.size.height
    }
}
#endif
