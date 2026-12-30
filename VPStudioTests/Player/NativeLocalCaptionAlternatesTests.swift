#if os(visionOS)
import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@Suite("Named native subtitle alternatives for local video", .serialized)
@MainActor
struct NativeLocalCaptionAlternatesTests {
    private let sources: [NativeLoadedSubtitleHLS.Source] = [
        .init(id: 72, name: "Original edit", language: "en", offset: 0,
              cues: [.init(id: 1, startTime: 1.25, endTime: 3.25, text: "BLUE WINDOW")]),
        .init(id: 97, name: "Second edit", language: "eng", offset: 0.25,
              cues: [.init(id: 1, startTime: 1.25, endTime: 3.25, text: "GOLD LANTERN")])
    ]

    @Test func mp4MenusListEachTimedTextTrackOnceUnlessItsForcedCompanionIsPlaying() async throws {
        let item = AVPlayerItem(url: try fixture("NativeFileCaptionMultilingual"))
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let derived = group.options.filter { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        #expect(derived.count == 2)
        let listed = group.options.filter {
            !PlayerNativeTrackInventory.isDerivedForcedCompanion($0, in: group, selected: nil)
        }
        #expect(listed.map(\.extendedLanguageTag) == ["en", "fr"])
        #expect(listed.allSatisfy { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) })
        #expect(!PlayerNativeTrackInventory.isDerivedForcedCompanion(derived[0], in: group, selected: derived[0]))
    }

    @Test func matroskaForcedSignsStayInFullDialogueWithoutDuplicates() async throws {
        let file = try fixture("NativeMediaForcedDialogue", fileExtension: "mkv")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        let item = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let group = try #require(try await item.asset.loadMediaSelectionGroup(for: .legible))
        let ordinary = try #require(group.options.first { item.authoredCaptionTrack(for: $0) == 1 })
        let forced = try #require(group.options.first { item.authoredCaptionTrack(for: $0) == 2 })
        #expect(!ordinary.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        #expect(forced.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        let master = try await text(from: endpoint)
        let forcedLine = try #require(master.split(separator: "\n").first { $0.contains("URI=\"t2/index.m3u8\"") })
        #expect(forcedLine.contains("FORCED=YES") && forcedLine.contains("AUTOSELECT=YES"))
        #expect(forcedLine.contains("DEFAULT=NO"))
        #expect(!master.split(separator: "\n").contains { $0.contains("TYPE=SUBTITLES") && $0.contains("DEFAULT=YES") })

        func captions(_ track: Int, _ sequence: Int) async throws -> String {
            let segment = try #require(URL(string: "t\(track)/s\(sequence).vtt", relativeTo: endpoint)?.absoluteURL)
            return try await text(from: segment)
        }
        item.select(ordinary, in: group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: group) == ordinary)
        let first = try await captions(1, 0), resumed = try await captions(1, 1)
        let signTiming = "00:00:01.850 --> 00:00:03.800"
        #expect(first.components(separatedBy: "SAME SIGN").count == 2)
        #expect(first.contains(signTiming) && resumed.contains(signTiming))
        #expect(resumed.contains("ENGLISH TRANSLATED SIGN") && resumed.contains("FULL ENGLISH DIALOGUE"))
        let seamID = try #require(first.components(separatedBy: "\n").firstIndex(of: signTiming))
        let identity = first.components(separatedBy: "\n")[seamID - 1]
        #expect(resumed.components(separatedBy: "\n").contains(identity))
        let window = try #require(session.captionWindow(track: 1, at: 3.25))
        #expect(try await session.loadCaptionWindow(window))
        let presented = session.captionPresentation(track: 1, at: 3.25)?.text
        print("QA_FORCED_DIALOGUE_COMBINED=\(resumed.contains("ENGLISH TRANSLATED SIGN"))")
        #expect(presented?.contains("ENGLISH TRANSLATED SIGN") == true)
        #expect(presented?.contains("FULL ENGLISH DIALOGUE") == true)
        #expect(session.captionPresentation(track: 1, at: 3.95)?.text == nil)
        let forcedOnly = try await captions(2, 1), french = try await captions(3, 1)
        #expect(forcedOnly.contains("ENGLISH TRANSLATED SIGN") && !forcedOnly.contains("FULL ENGLISH DIALOGUE"))
        #expect(french.contains("DIALOGUE FRANÇAIS") && !french.contains("ENGLISH TRANSLATED SIGN"))
        #expect(session.snapshot.videoEncodingAttempts == 0)
    }

    @Test func importedMatroskaDialogueKeepsForcedSignsOnTheOriginalClock() async throws {
        let file = try fixture("NativeMediaForcedDialogue", fileExtension: "mkv")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let fileURL = directory.appendingPathComponent("Imported dialogue.en.srt")
        let expected = """
            1
            00:00:00,850 --> 00:00:01,550
            SAME SIGN

            2
            00:00:02,650 --> 00:00:03,500
            IMPORTED DIALOGUE
            """
        try expected.write(to: fileURL, atomically: true, encoding: .utf8)
        let engine = VPPlayerEngine()
        engine.subtitleOffset = 0.25
        try await ExternalSubtitleFileImportTransaction.validateAndCommit(fileURL, isCurrent: { true }) { prepared in
            #expect(prepared.subtitle.downloadURL == nil && prepared.subtitle.language == "en")
            let id = try engine.addPreparedExternalSubtitle(prepared, key: .localFile(prepared.subtitle.id))
            engine.selectSubtitleTrack(id)
        }
        let language = try #require(engine.selectedLoadedSubtitleLanguage)
        let forced = try #require(session.forcedCaptionTrack(forLoadedLanguage: language))
        #expect(forced == 2 && session.forcedCaptionTrack(forLoadedLanguage: "en-US") == forced)
        #expect(session.forcedCaptionTrack(forLoadedLanguage: "ja") == nil)
        #expect(session.forcedCaptionTrack(forLoadedLanguage: "und") == nil)
        func windowed(at time: TimeInterval) async throws -> String? {
            engine.updateSubtitleText(at: time)
            let window = try #require(session.captionWindow(track: forced, at: time))
            #expect(try await session.loadCaptionWindow(window))
            return NativeWindowCaptionContent.selected(loadedTextSelected: engine.hasSelectedLoadedTextSubtitle,
                externalText: engine.currentSubtitleText, externalFormatting: engine.currentSubtitleFormatting,
                loadedForcedSigns: session.captionPresentation(track: forced, at: time)?.content,
                native: nil)?.dialogue.map(\.text).joined()
        }
        #expect(try await windowed(at: 0.75) == "SAME SIGN")
        #expect(try await windowed(at: 2.0) == "ENGLISH TRANSLATED SIGN")
        #expect(try await windowed(at: 3.25) == "ENGLISH TRANSLATED SIGN")
        #expect(try await windowed(at: 3.0) == "IMPORTED DIALOGUE\nENGLISH TRANSLATED SIGN")
        #expect(try await windowed(at: 3.95) == nil)
        let snapshot = try #require(engine.nativeLoadedSubtitleSnapshot)
        let selectedID = try #require(snapshot.preferredID)
        let alternate = try await NativeLoadedSubtitleRendition.prepareHLS(original: original, sources: snapshot.sources,
            preferredID: selectedID, sourceTime: 3.25)
        let selected = try #require(alternate.preferredLoadedOption)
        let url = try #require((alternate.item.asset as? AVURLAsset)?.url)
        alternate.item.select(selected, in: alternate.group)
        #expect(alternate.item.currentMediaSelection.selectedMediaOption(in: alternate.group) == selected)
        #expect(alternate.loadedID(for: selected) == selectedID)
        #expect(alternate.embedded?.original(for: selected) == nil)
        func payload(_ sequence: Int) async throws -> String {
            let segment = try #require(URL(string: "t4/s\(sequence).vtt", relativeTo: url)?.absoluteURL)
            return try await text(from: segment)
        }
        let earlier = try await payload(0)
        let resumed = try await payload(1)
        let later = try await payload(2)
        let timing = "00:00:01.850 --> 00:00:03.800"
        #expect(earlier.contains(timing) && resumed.contains(timing))
        #expect(resumed.contains("ENGLISH TRANSLATED SIGN") && resumed.contains("IMPORTED DIALOGUE"))
        #expect(!resumed.contains("AUTHORED") && !resumed.contains("FULL ENGLISH DIALOGUE"))
        #expect(!later.contains("ENGLISH TRANSLATED SIGN") && !later.contains("IMPORTED DIALOGUE"))
        let earlyCues = SubtitleParser.parseVTT(earlier)
        #expect(earlyCues.filter { $0.text == "SAME SIGN" && $0.startTime <= 0.75 && $0.endTime > 0.75 }.count == 1)
        let resumedCues = SubtitleParser.parseVTT(resumed)
        #expect(resumedCues.contains { $0.text == "IMPORTED DIALOGUE" && abs($0.startTime - 2.4) < 0.001 })
        alternate.item.select(nil, in: alternate.group)
        #expect(alternate.item.currentMediaSelection.selectedMediaOption(in: alternate.group) == nil)
        engine.selectSubtitleTrack(-1)
        #expect(engine.selectedLoadedSubtitleLanguage == nil)
        #expect(try String(contentsOf: fileURL, encoding: .utf8) == expected)
        print("QA_LOADED_FORCED_MKV=\(resumed.contains("ENGLISH TRANSLATED SIGN"))")
    }

    @Test func authoredMatroskaAccessibilityCaptionsKeepTheirNativeRoleWhenLoadingText() async throws {
        let file = try fixture("NativeMediaAccessibleCaptions", fileExtension: "mkv")
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: file)
        }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let master = try await text(from: endpoint)
        let lines = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") }
        let accessible = try #require(lines.first { $0.contains("URI=\"t3/index.m3u8\"") })
        let ordinary = try #require(lines.first { $0.contains("URI=\"t2/index.m3u8\"") })
        #expect(accessible.contains("AUTOSELECT=YES") && accessible.contains("FORCED=NO"))
        #expect(accessible.contains("CHARACTERISTICS=\"public.accessibility.transcribes-spoken-dialog,public.accessibility.describes-music-and-sound\""))
        #expect(!ordinary.contains("CHARACTERISTICS"))
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .legible))
        let caption = try #require(group.options.first { original.authoredCaptionTrack(for: $0) == 3 })
        #expect(caption.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility))
        #expect(caption.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility))
        #expect(!caption.hasMediaCharacteristic(.containsOnlyForcedSubtitles))
        let program = try #require(group.options.first { original.authoredCaptionTrack(for: $0) == 2 })
        let tracks = [program, caption].map { option in
            PlayerNativeSubtitlePolicy.track(for: option,
                name: original.authoredCaptionTitle(for: option) ?? option.displayName, language: option.extendedLanguageTag)
        }
        #expect(tracks.map(\.role) == [.main, .sdh])
        #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty, candidates: tracks,
            languages: ["en"], usesAutomaticSelection: true, prefersSDH: true) == 1)
        #expect(PlayerNativeDefaultSubtitlePolicy.startupIndex(preferences: .empty, candidates: tracks,
            languages: ["en"], usesAutomaticSelection: true) == 0)
        let oldSaved = PlayerTitlePreferences.Track(name: "English Alternate", language: "en")
        #expect(PlayerNativeSubtitlePolicy.matchingIndex(for: oldSaved, in: tracks) == 1)
        let saved = PlayerTitlePreferences(subtitle: tracks[1])
        #expect(PlayerTitlePreferences.decode(saved.encoded).subtitle?.declaredRole == .sdh)
        original.select(caption, in: group)

        let alternate = try await NativeLoadedSubtitleRendition.prepareHLS(original: original, sources: sources,
            preferredID: 97, sourceTime: 3.25)
        let mapping = try #require(alternate.embedded)
        try #require(mapping.copyToAlternate(from: original, to: alternate.item))
        let selected = try #require(alternate.item.currentMediaSelection.selectedMediaOption(in: alternate.group))
        #expect(mapping.original(for: selected) == caption)
        #expect(selected.hasMediaCharacteristic(.transcribesSpokenDialogForAccessibility))
        #expect(selected.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility))
        let loaded = try #require(alternate.preferredLoadedOption)
        #expect(!loaded.hasMediaCharacteristic(.describesMusicAndSoundForAccessibility))
        let url = try #require((alternate.item.asset as? AVURLAsset)?.url)
        let cue = try await text(from: #require(URL(string: "t3/s1.vtt", relativeTo: url)?.absoluteURL))
        #expect(cue.contains("[FOOTSTEPS APPROACH]") && cue.contains("WAIT BY THE DOOR"))
        #expect(!cue.contains("AUTHORED FULL DIALOGUE"))
    }

    @Test func indexedSameLanguageCaptionsRemainDistinctAcrossLoadedCaptionHandoff() async throws {
        let file = try fixture("NativeMediaNamedCaptions", fileExtension: "mkv")
        let originalBytes = try Data(contentsOf: file)
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: file)
        }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .legible))
        let labels = ["English Dialogue (3)", "English Signs Edit (4)"]
        var options: [String: AVMediaSelectionOption] = [:]
        for option in group.options {
            let tag = try #require(option.commonMetadata.first { $0.identifier?.rawValue == "m3u8/NAME" })
            let name = try #require(try await tag.load(.stringValue))
            #expect(options.updateValue(option, forKey: name) == nil)
        }
        #expect(Set(options.keys) == Set(labels))
        let dialogue = try #require(options[labels[0]])
        let signs = try #require(options[labels[1]])
        for (option, track, title, expected) in [
            (dialogue, Int32(2), "English Dialogue", "AUTHORED FULL DIALOGUE"),
            (signs, Int32(3), "English Signs Edit", "AUTHORED SIGNS EDIT"),
        ] {
            #expect(original.authoredCaptionTrack(for: option) == track)
            #expect(original.authoredCaptionTitle(for: option) == title)
            let window = try #require(session.captionWindow(track: track, at: 3.25))
            #expect(try await session.loadCaptionWindow(window))
            #expect(session.captionPresentation(track: track, at: 3.25)?.text == expected)
            let timeline = try await session.prepareEmbeddedTextCopy(track: track)
            #expect(timeline.frame(at: 3.25)?.text == expected)
        }
        original.select(signs, in: group)
        #expect(original.currentMediaSelection.selectedMediaOption(in: group) == signs)
        print("QA_INDEXED_CAPTIONS localizedLabels=\(group.options.map(\.displayName)) authored=\(options.keys.sorted())")

        let alternate = try await NativeLoadedSubtitleRendition.prepareHLS(original: original, sources: sources,
            preferredID: 97, sourceTime: 3.25)
        let mapping = try #require(alternate.embedded)
        #expect(mapping.count == 2)
        try #require(mapping.copyToAlternate(from: original, to: alternate.item))
        let transferred = try #require(alternate.item.currentMediaSelection.selectedMediaOption(in: alternate.group))
        #expect(mapping.original(for: transferred) == signs)
        let indexedAlternate = try #require(alternate.item as? NativeMediaVODPlayerItem)
        #expect(indexedAlternate.authoredCaptionTrack(for: transferred) == 3)
        let loaded = try #require(alternate.preferredLoadedOption)
        alternate.item.select(loaded, in: alternate.group)
        #expect(alternate.loadedID(for: loaded) == 97 && mapping.original(for: loaded) == nil)
        #expect(indexedAlternate.authoredCaptionTrack(for: loaded) == nil)
        #expect(original.currentMediaSelection.selectedMediaOption(in: group) == signs)

        let url = try #require((alternate.item.asset as? AVURLAsset)?.url)
        for (track, expected, excluded) in [
            (2, "AUTHORED FULL DIALOGUE", "AUTHORED SIGNS EDIT"),
            (3, "AUTHORED SIGNS EDIT", "AUTHORED FULL DIALOGUE"),
            (5, "GOLD LANTERN", "BLUE WINDOW")
        ] {
            let segment = try #require(URL(string: "t\(track)/s1.vtt", relativeTo: url)?.absoluteURL)
            let payload = try await text(from: segment)
            #expect(payload.contains(expected) && !payload.contains(excluded))
        }
        #expect(try Data(contentsOf: file) == originalBytes)
        #expect(session.snapshot.videoEncodingAttempts == 0)
    }

    @Test func indexedMatroskaCommentariesStayManualAndKeepTheirIdentityWithLoadedCaptions() async throws {
        let file = try fixture("NativeMediaNamedMixes", fileExtension: "mkv")
        let originalBytes = try Data(contentsOf: file)
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: file)
        }
        defer { session.stop() }
        let endpoint = try await session.start(preparingSourceTime: 3.25)
        let original = NativeMediaVODPlayerItem(url: endpoint, session: session)
        let master = try await text(from: endpoint)
        let lines = master.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") }
        try #require(lines.count == 5)
        let authored = [
            (1, "Director Commentary (2)", "en", "NO", "NO"),
            (2, "Original Soundtrack (3)", "en", "YES", "YES"),
            (3, "Japanese Commentary (4)", "ja", "NO", "NO"),
            (4, "Japanese Soundtrack (5)", "ja", "NO", "YES"),
            (5, "Audio Description (6)", "en", "NO", "YES"),
        ]
        for (track, name, language, isDefault, automatic) in authored {
            let line = try #require(lines.first { $0.contains("URI=\"t\(track)/index.m3u8\"") })
            #expect(line.contains("NAME=\"\(name)\"") && line.contains("LANGUAGE=\"\(language)\""))
            #expect(line.contains("DEFAULT=\(isDefault),AUTOSELECT=\(automatic)"), "\(line)")
            #expect(line.contains("public.accessibility.describes-video") == (track == 5))
        }

        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        var options: [String: AVMediaSelectionOption] = [:]
        for option in group.options {
            let tag = try #require(option.commonMetadata.first { $0.identifier?.rawValue == "m3u8/NAME" })
            let name = try #require(try await tag.load(.stringValue))
            #expect(options.updateValue(option, forKey: name) == nil)
        }
        #expect(Set(options.keys) == Set(authored.map { $0.1 }))
        #expect(group.defaultOption == options["Original Soundtrack (3)"])
        let description = try #require(options["Audio Description (6)"])
        #expect(description.hasMediaCharacteristic(.describesVideoForAccessibility))
        for name in ["Director Commentary (2)", "Japanese Commentary (4)"] {
            let commentary = try #require(options[name])
            #expect(commentary.hasMediaCharacteristic(.isAuxiliaryContent))
            original.select(commentary, in: group)
            #expect(original.currentMediaSelection.selectedMediaOption(in: group) == commentary)
            let alternate = try await NativeLoadedSubtitleRendition.prepareHLS(original: original, sources: sources,
                preferredID: 97, sourceTime: 3.25)
            let mapping = try #require(alternate.audio)
            #expect(mapping.count == 5)
            try #require(mapping.copyToAlternate(from: original, to: alternate.item))
            let actual = try #require(alternate.item.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup))
            #expect(mapping.original(for: actual) == commentary)
            let caption = try #require(alternate.preferredLoadedOption)
            alternate.item.select(caption, in: alternate.group)
            #expect(alternate.loadedID(for: caption) == 97)
            let indexedAlternate = try #require(alternate.item as? NativeMediaVODPlayerItem)
            #expect(indexedAlternate.authoredCaptionTrack(for: caption) == nil,
                "Even a unique authored English track must not take ownership of a loaded English caption")
            #expect(alternate.item.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup) == actual)
            let nativeURL = try #require((alternate.item.asset as? AVURLAsset)?.url)
            let alternateMaster = try await text(from: nativeURL)
            #expect(alternateMaster.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") } == lines)
        }
        let captionURL = try #require(URL(string: "t6/s1.vtt", relativeTo: endpoint)?.absoluteURL)
        #expect(try await text(from: captionURL).contains("Independent English captions"))
        #expect(try Data(contentsOf: file) == originalBytes)
        #expect(session.snapshot.videoEncodingAttempts == 0)

        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_QA_NAMED_MATROSKA_AUDIO_OUTPUT"] {
            let directory = URL(fileURLWithPath: output, isDirectory: true)
            try master.write(to: directory.appendingPathComponent("master.m3u8"), atomically: true, encoding: .utf8)
            for index in 0...5 {
                try await exportTrack("t\(index)", from: endpoint, to: directory.appendingPathComponent("t\(index).mp4"))
            }
        }
    }

    @Test(arguments: ["NativeMediaHEAACCaptionResume", "NativeMediaHEAACv2CaptionResume"])
    func localHEAACFileKeepsItsSoundtrackSelectionWhenImportingAnExpandedCaption(_ name: String) async throws {
        let file = try fixture(name)
        let original = AVPlayerItem(url: file)
        let player = silentFixturePlayer(original)
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        let japanese = try #require(group.options.first { $0.extendedLanguageTag == "ja" })
        original.select(japanese, in: group)
        let source = NativeLoadedSubtitleHLS.Source(id: 11, name: "Italian import", language: "it", offset: 0,
            cues: [.init(id: 1, startTime: 15.75, endTime: 18.75, text: "SOTTOTITOLO IMPORTATO")])
        let alternate = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: [source],
            preferredID: 11, sourceTime: 16.25, scratch: FileManager.default.temporaryDirectory)
        let item = try #require(alternate.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        let mapping = try #require(alternate.audio)
        #expect(mapping.count == 2 && mapping.copyToAlternate(from: original, to: item))
        #expect(item.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup).flatMap(mapping.original(for:)) == japanese)
        let option = try #require(alternate.preferredLoadedOption)
        item.select(option, in: alternate.group)
        #expect(alternate.loadedID(for: option) == 11 && alternate.embedded?.count == 1)
        #expect(item.currentMediaSelection.selectedMediaOption(in: alternate.group) == option)
        #expect(player.currentItem === original && player.rate == 0)
        await item.nativeMediaSession.shutdown()
    }

    @Test(arguments: ["NativeMediaISOChapterTrack", "NativeMediaISOMiddleChapterTrack", "NativeMediaISOChapterTrackVideoOnly"])
    func localImportedCaptionKeepsAuthoredChaptersAndTheOriginalItem(_ name: String) async throws {
        let file = try fixture(name)
        let originalBytes = try Data(contentsOf: file)
        let original = AVPlayerItem(url: file)
        let player = AVPlayer(playerItem: original)
        let originalGroup = try await original.asset.loadMediaSelectionGroup(for: .legible)
        let french = originalGroup?.options.first { $0.extendedLanguageTag == "fr" && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        if let originalGroup, let french { original.select(french, in: originalGroup) }
        let imported = NativeLoadedSubtitleHLS.Source(id: 42, name: "Harbor import", language: "it", offset: 0.25,
            cues: [.init(id: 1, startTime: 6.25, endTime: 8.5, text: "SUL MOLO")])
        let began = ContinuousClock.now
        let alternate = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: [imported],
            preferredID: 42, sourceTime: 6.125, scratch: FileManager.default.temporaryDirectory)
        let elapsed = began.duration(to: .now)
        let item = try #require(alternate.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        let chapters = try #require(item.authoredChapters)
        #expect(chapters.map(\.title) == ["Opening Titles", "Across the Harbor", "Closing Credits"])
        #expect(chapters.map(\.startTime) == [0, 6.125, 9.75])
        #expect(chapters.map(\.endTime) == [6.125, 9.75, 12])
        let markers = PlayerSkipMarkerPolicy.markers(chapters: chapters.map { ($0.title, $0.startTime, $0.endTime) }, duration: 12)
        let intro = try #require(PlayerSkipMarkerPolicy.activeMarker(at: 1.5, in: markers))
        #expect(intro.kind == .intro && PlayerSkipMarkerPolicy.skipTarget(for: intro, duration: 12) == 6.125)
        #expect(PlayerSkipMarkerPolicy.activeMarker(at: 6.125, in: markers) == nil)
        if name == "NativeMediaISOChapterTrackVideoOnly" {
            #expect(originalGroup == nil && alternate.embedded == nil)
            #expect(alternate.group.options.count == 1)
        } else {
            let mapping = try #require(alternate.embedded)
            let selectedFrench = try #require(french)
            #expect(mapping.count == 2)
            #expect(mapping.copyToAlternate(from: original, to: item))
            #expect(item.currentMediaSelection.selectedMediaOption(in: alternate.group).flatMap(mapping.original(for:)) == selectedFrench)
        }
        let loaded = try #require(alternate.preferredLoadedOption)
        item.select(loaded, in: alternate.group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: alternate.group) == loaded)
        #expect(alternate.loadedID(for: loaded) == 42)
        #expect(item.authoredCaptionTrack(for: loaded) == nil)
        let master = try #require((item.asset as? AVURLAsset)?.url)
        let playlist = try await text(from: master)
        let line = try #require(playlist.split(separator: "\n").first { $0.contains("NAME=\"Harbor import · Loaded ") })
        let path = try #require(line.components(separatedBy: "URI=\"").last?.dropLast())
        let index = try #require(URL(string: String(path), relativeTo: master)?.absoluteURL)
        let captions = try await text(from: #require(URL(string: "s6.vtt", relativeTo: index)?.absoluteURL))
        #expect(captions.contains("SUL MOLO"))
        let videoPlaylist = try #require(URL(string: "t0/index.m3u8", relativeTo: master)?.absoluteURL)
        #expect(try await text(from: videoPlaylist).contains("#EXT-X-START:TIME-OFFSET=6.125000,PRECISE=YES"))
        #expect(item.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        if let destination = ProcessInfo.processInfo.environment["VPSTUDIO_QA_LOCAL_CHAPTER_ALTERNATE_OUTPUT"] {
            print("QA_LOCAL_CHAPTER_ALTERNATE_READY \(name) \(elapsed)")
            let output = URL(fileURLWithPath: destination, isDirectory: true)
            var fragment = try await bytes(from: #require(URL(string: "init.mp4", relativeTo: videoPlaylist)?.absoluteURL))
            fragment.append(try await bytes(from: #require(URL(string: "s6.m4s", relativeTo: videoPlaylist)?.absoluteURL)))
            try fragment.write(to: output.appendingPathComponent("\(name).mp4"))
            try captions.write(to: output.appendingPathComponent("\(name).vtt"), atomically: true, encoding: .utf8)
        }
        #expect(player.currentItem === original && player.rate == 0)
        #expect(originalGroup.flatMap { original.currentMediaSelection.selectedMediaOption(in: $0) } == french)
        #expect(try Data(contentsOf: file) == originalBytes)
        await item.nativeMediaSession.shutdown()
    }

    @Test func inlineChaptersDoNotMakeAmbiguousEmbeddedSubtitlesSafeToRemap() async throws {
        let file = try fixture("NativeMediaISOAuthoredChapters")
        let original = AVPlayerItem(url: file)
        let player = AVPlayer(playerItem: original)
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .legible))
        let regular = group.options.filter { !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) }
        try #require(regular.count == 2 && regular.first?.extendedLanguageTag == regular.last?.extendedLanguageTag)
        let imported = NativeLoadedSubtitleHLS.Source(id: 42, name: "Harbor import", language: "it", offset: 0,
            cues: [.init(id: 1, startTime: 6.25, endTime: 8.5, text: "SUL MOLO")])
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: NativeLoadedSubtitleComposition.Failure.invalidComposition) {
            try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: [imported],
                preferredID: 42, sourceTime: 6.125, scratch: scratch)
        }
        #expect(player.currentItem === original && player.rate == 0)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test func alternateRequiresTheOriginalChapterTrackAndMarkerClock() async throws {
        let url = try fixture("NativeMediaISOChapterTrack")
        let inspection = try await NativeLoadedSubtitleComposition.inspect(source: AVURLAsset(url: url),
            allowsEmbeddedText: true, allowsIndexedChapters: true)
        let actual = inspection.chapters
        let session = try NativeMediaVODSession(container: .isoBaseMedia, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: url)
        }
        defer { session.stop() }
        _ = try await session.start(requiresPacketPreservation: true)
        let indexed = try #require(session.authoredChapters)
        let first = try #require(indexed.first)
        let moved = try #require(NativeMediaChapter(index: first.id, title: first.title, start: 0, end: 6_126,
                                                   numerator: 1, denominator: 1_000, duration: 12))
        #expect(actual.matches(trackIDs: [4], markers: indexed))
        #expect(!actual.matches(trackIDs: [], markers: indexed))
        #expect(!actual.matches(trackIDs: [4], markers: []))
        #expect(!actual.matches(trackIDs: [4], markers: [moved] + Array(indexed.dropFirst())))
        await session.shutdown()
    }

    @Test func localHEVCInspectionRequiresThePacketCopyPathAndRejectsProjection() async throws {
        let plain = AVURLAsset(url: try fixture("SpatialFixtureUntagged", fileExtension: "mov"))
        let inventory = try await NativeLoadedSubtitleComposition.inspect(source: plain, allowsPacketCopiedHEVC: true)
        #expect(inventory.videoCodec == .hevc && inventory.hdr == nil && inventory.forcedByTextID.isEmpty)
        await #expect(throws: NativeLoadedSubtitleComposition.Failure.unsupportedSource) {
            _ = try await NativeLoadedSubtitleComposition.inspect(source: plain)
        }

        for name in ["SpatialFixture180", "SpatialFixture360"] {
            let projected = AVURLAsset(url: try fixture(name, fileExtension: "mov"))
            let screen = try #require(try await projected.loadTracks(withMediaType: .video).first)
            #expect(try await screen.load(.mediaCharacteristics).contains(.indicatesNonRectilinearProjection))
            await #expect(throws: NativeLoadedSubtitleComposition.Failure.unsupportedSource) {
                _ = try await NativeLoadedSubtitleComposition.inspect(source: projected, allowsPacketCopiedHEVC: true)
            }
        }
    }

    @Test(arguments: [false, true])
    func authoredISOSoundtrackNamesKeepCommentaryDuringNativeCaptionPreparation(_ oneNameOnly: Bool) async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = try namedAudioControl(in: folder, variant: oneNameOnly ? .oneName : .bothNames)
        let before = try Data(contentsOf: file)
        let original = AVPlayerItem(url: file)
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        try #require(group.options.count == 2)
        #expect(group.options.allSatisfy {
            $0.extendedLanguageTag == "en" && !$0.hasMediaCharacteristic(.describesVideoForAccessibility)
        })
        var commentaryOption: AVMediaSelectionOption?
        for option in group.options {
            if try await trackName(for: option) == "Director Commentary" { commentaryOption = option }
        }
        let commentary = try #require(commentaryOption)
        let soundtrack = try #require(group.options.first { $0 != commentary })
        let expectedSoundtrack = oneNameOnly ? nil : "Original Soundtrack"
        #expect(try await trackName(for: soundtrack) == expectedSoundtrack)
        original.select(commentary, in: group)

        let scratch = folder.appendingPathComponent("alternate")
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: sources,
            preferredID: 97, sourceTime: 1.25, scratch: scratch)
        let alternate = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { alternate.nativeMediaSession.stop() }
        let mapping = try #require(prepared.audio)
        #expect(mapping.count == 2 && mapping.copyToAlternate(from: original, to: alternate))
        let selected = try #require(alternate.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup))
        let selectedLabel = try #require(selected.commonMetadata.first { $0.identifier?.rawValue == "m3u8/NAME" })
        #expect(try await selectedLabel.load(.stringValue) == "Director Commentary (3)")
        #expect(mapping.original(for: selected) == commentary)
        let loaded = try #require(prepared.preferredLoadedOption)
        alternate.select(loaded, in: prepared.group)
        #expect(alternate.currentMediaSelection.selectedMediaOption(in: prepared.group) == loaded)
        #expect(prepared.loadedID(for: loaded) == 97)
        #expect(alternate.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup) == selected)
        let other = try #require(mapping.alternateGroup.options.first { $0 != selected })
        alternate.select(other, in: mapping.alternateGroup)
        #expect(mapping.original(for: other) == soundtrack)
        #expect(original.currentMediaSelection.selectedMediaOption(in: group) == commentary)
        #expect(prepared.embedded?.count == 2)
        #expect(alternate.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        #expect(try Data(contentsOf: file) == before)

        let endpoint = try #require((alternate.asset as? AVURLAsset)?.url)
        let master = try await text(from: endpoint)
        let audioLines = master.components(separatedBy: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") }
        #expect(audioLines.count == 2)
        #expect(audioLines.contains {
            $0.contains("NAME=\"Director Commentary (3)\"") && $0.contains("URI=\"t2/index.m3u8\"")
                && $0.contains("DEFAULT=NO,AUTOSELECT=NO")
        })
        let mainLabel = expectedSoundtrack ?? "English"
        #expect(audioLines.contains {
            $0.contains("NAME=\"\(mainLabel) (2)\"") && $0.contains("URI=\"t1/index.m3u8\"")
                && $0.contains("DEFAULT=YES,AUTOSELECT=YES")
        })
        let loadedLine = try #require(master.components(separatedBy: "\n").first { $0.contains("NAME=\"Second edit · Loaded") })
        let relative = try #require(loadedLine.components(separatedBy: "URI=\"").last?.dropLast())
        let variant = try #require(URL(string: String(relative), relativeTo: endpoint)?.absoluteURL)
        let segments = try await text(from: variant).components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
        var cues = ""
        for segment in segments { cues += try await text(from: #require(URL(string: segment, relativeTo: variant)?.absoluteURL)) }
        #expect(cues.contains("GOLD LANTERN") && !cues.contains("BLUE WINDOW"))

        if !oneNameOnly, let output = ProcessInfo.processInfo.environment["VPSTUDIO_NAMED_ISO_AUDIO_OUTPUT"] {
            let directory = URL(fileURLWithPath: output)
            for (path, label) in [("t0", "picture"), ("t1", "soundtrack"), ("t2", "commentary")] {
                try await exportTrack(path, from: endpoint, to: directory.appendingPathComponent("\(label).mp4"))
            }
            try master.write(to: directory.appendingPathComponent("named-master.m3u8"), atomically: true, encoding: .utf8)
        }
    }

    @Test func duplicateAuthoredISOSoundtrackNamesDoNotGuessANativeOption() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: folder) }
        let original = AVPlayerItem(url: try namedAudioControl(in: folder, variant: .duplicate))
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        try #require(group.options.count == 2)
        for option in group.options { #expect(try await trackName(for: option) == "Director Commentary") }
        let chosen = try #require(group.options.last)
        original.select(chosen, in: group)
        await #expect(throws: NativeLoadedSubtitleComposition.Failure.invalidComposition) {
            try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: sources,
                preferredID: 97, sourceTime: 1.25, scratch: folder.appendingPathComponent("alternate"))
        }
        #expect(original.currentMediaSelection.selectedMediaOption(in: group) == chosen)
    }

    @Test func authoredISOAudioDescriptionMakesSameLanguageNativeAlternatesUnambiguous() async throws {
        let file = try fixture("NativeFileCaptionDescribedAudio", fileExtension: "m4v")
        let before = try Data(contentsOf: file)
        let original = AVPlayerItem(url: file)
        let sourceTracks = try await original.asset.loadTracks(withMediaType: .audio)
        try #require(sourceTracks.count == 2)
        let taggedTrack = try #require(sourceTracks.first { $0.trackID == 3 })
        let characteristic = AVMediaCharacteristic.describesVideoForAccessibility
        #expect(try await taggedTrack.load(.mediaCharacteristics).contains(characteristic))
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        try #require(group.options.count == 2)
        let described = try #require(group.options.first { $0.hasMediaCharacteristic(characteristic) })
        let main = try #require(group.options.first { $0 != described })
        #expect(described.extendedLanguageTag == "en" && main.extendedLanguageTag == "en")
        original.select(described, in: group)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: sources,
            preferredID: 97, sourceTime: 1.25, scratch: scratch)
        let alternate = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { alternate.nativeMediaSession.stop() }
        let mapping = try #require(prepared.audio)
        #expect(mapping.count == 2 && mapping.copyToAlternate(from: original, to: alternate))
        let alternativeDescription = try #require(alternate.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup))
        #expect(alternativeDescription.hasMediaCharacteristic(characteristic))
        #expect(mapping.original(for: alternativeDescription) == described)
        let alternativeMain = try #require(mapping.alternateGroup.options.first { $0 != alternativeDescription })
        alternate.select(alternativeMain, in: mapping.alternateGroup)
        #expect(!alternativeMain.hasMediaCharacteristic(characteristic) && mapping.original(for: alternativeMain) == main)
        #expect(prepared.preferredLoadedOption.map { prepared.loadedID(for: $0) } == 97)
        #expect(prepared.embedded?.count == 2)
        #expect(alternate.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        #expect(try Data(contentsOf: file) == before && !FileManager.default.fileExists(atPath: scratch.path))

        let endpoint = try #require((alternate.asset as? AVURLAsset)?.url)
        let master = try await text(from: endpoint)
        let audioLines = master.components(separatedBy: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") }
        #expect(audioLines.count == 2)
        #expect(audioLines.contains {
            $0.contains("CHARACTERISTICS=\"public.accessibility.describes-video\"") && $0.contains("URI=\"t2/index.m3u8\"")
        })
        #expect(audioLines.contains {
            !$0.contains("describes-video") && $0.contains("URI=\"t1/index.m3u8\"")
        })
        let loadedLine = try #require(master.components(separatedBy: "\n").first { $0.contains("NAME=\"Second edit · Loaded") })
        let relative = try #require(loadedLine.components(separatedBy: "URI=\"").last?.dropLast())
        let rendition = try #require(URL(string: String(relative), relativeTo: endpoint)?.absoluteURL)
        let segments = try await text(from: rendition).components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
        var cues = ""
        for segment in segments {
            let url = try #require(URL(string: segment, relativeTo: rendition)?.absoluteURL)
            cues += try await text(from: url)
        }
        #expect(cues.contains("GOLD LANTERN") && !cues.contains("BLUE WINDOW"))
        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_ISO_AUDIO_ROLE_EXPORT"] {
            let directory = URL(fileURLWithPath: output)
            for (path, label) in [("t0", "picture"), ("t1", "program"), ("t2", "description")] {
                try await exportTrack(path, from: endpoint, to: directory.appendingPathComponent("\(label).mp4"))
            }
            try master.write(to: directory.appendingPathComponent("iso-master.m3u8"), atomically: true, encoding: .utf8)
        }
    }

    @Test(arguments: ["AAC", "FLAC"])
    func matroskaAudioDescriptionSurvivesIndexedPlaybackAndLoadedCaptions(_ codec: String) async throws {
        let file = try fixture("NativeMediaDescribed\(codec)", fileExtension: "mkv")
        let sourceBytes = try Data(contentsOf: file)
        let session = try NativeMediaVODSession(maximumVideoLookahead: 0) { _ in try NativeMediaFileReader(url: file) }
        defer { session.stop() }
        let url = try await session.start(preparingSourceTime: 1.25)
        let original = NativeMediaVODPlayerItem(url: url, session: session)
        let playlist = try await text(from: url)
        let audio = playlist.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") }
        try #require(audio.count == 2)
        let describedLine = try #require(audio.first { $0.contains("URI=\"t1/index.m3u8\"") })
        let mainLine = try #require(audio.first { $0.contains("URI=\"t2/index.m3u8\"") })
        #expect(describedLine.contains("CHARACTERISTICS=\"public.accessibility.describes-video\""))
        #expect(describedLine.contains("Audio Description"))
        #expect(describedLine.contains("DEFAULT=NO") && describedLine.contains("AUTOSELECT=YES"))
        #expect(mainLine.contains("DEFAULT=YES") && !mainLine.contains("describes-video"))
        #expect(audio.allSatisfy { $0.contains("LANGUAGE=\"en\"") })

        let originalAudio = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        try #require(originalAudio.options.count == 2)
        let described = try #require(originalAudio.options.first { $0.hasMediaCharacteristic(.describesVideoForAccessibility) })
        let main = try #require(originalAudio.options.first { $0 != described })
        original.select(described, in: originalAudio)
        #expect(original.currentMediaSelection.selectedMediaOption(in: originalAudio) == described)

        let prepared = try await NativeLoadedSubtitleRendition.prepareHLS(original: original,
            sources: sources, preferredID: 97, sourceTime: 1.25)
        let alternate = try #require(prepared.item as? NativeMediaVODPlayerItem)
        let endpoint = try #require((alternate.asset as? AVURLAsset)?.url)
        let alternateMaster = try await text(from: endpoint)
        #expect(alternateMaster.split(separator: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=AUDIO") } == audio)
        let mapping = try #require(prepared.audio)
        #expect(mapping.count == 2 && mapping.copyToAlternate(from: original, to: alternate))
        let selected = try #require(alternate.currentMediaSelection.selectedMediaOption(in: mapping.alternateGroup))
        #expect(selected.hasMediaCharacteristic(.describesVideoForAccessibility) && mapping.original(for: selected) == described)
        let alternateMain = try #require(mapping.alternateGroup.options.first { $0 != selected })
        alternate.select(alternateMain, in: mapping.alternateGroup)
        #expect(mapping.original(for: alternateMain) == main)
        #expect(prepared.preferredLoadedOption.map { prepared.loadedID(for: $0) } == 97)
        let loadedLine = try #require(alternateMaster.components(separatedBy: "\n").first { $0.contains("NAME=\"Second edit · Loaded") })
        let loadedPath = try #require(loadedLine.components(separatedBy: "URI=\"").last?.dropLast())
        let loadedPlaylist = try #require(URL(string: String(loadedPath), relativeTo: endpoint)?.absoluteURL)
        let segments = try await text(from: loadedPlaylist).components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
        try #require(!segments.isEmpty)
        var captionBytes = ""
        for path in segments {
            let url = try #require(URL(string: path, relativeTo: loadedPlaylist)?.absoluteURL)
            captionBytes += try await text(from: url)
        }
        #expect(captionBytes.contains("GOLD LANTERN"))
        #expect(!captionBytes.contains("BLUE WINDOW"))
        #expect(session.snapshot.videoEncodingAttempts == 0)
        #expect(try Data(contentsOf: file) == sourceBytes)

        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_MATROSKA_AUDIO_ROLE_EXPORT"] {
            let directory = URL(fileURLWithPath: output)
            for (path, label) in [("t0", "picture"), ("t1", "description"), ("t2", "program")] {
                try await exportTrack(path, from: endpoint, to: directory.appendingPathComponent("\(codec)-\(label).mp4"))
            }
            try alternateMaster.write(to: directory.appendingPathComponent("\(codec)-master.m3u8"), atomically: true, encoding: .utf8)
        }
    }

    @Test(arguments: [false, true])
    func realFileExposesTwoSameLanguageOptionsWithTheirOwnCues(hasAudio: Bool) async throws {
        let file = try fixture(hasAudio ? "NativeFileCaptionStereo" : "NativeFileCaptionPicture")
        let before = try Data(contentsOf: file)
        let original = AVPlayerItem(asset: AVURLAsset(url: file))
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: sources,
            preferredID: hasAudio ? 97 : nil, sourceTime: 1.25, scratch: scratch)

        let item = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        #expect(prepared.group.options.count == 2)
        #expect(prepared.group.allowsEmptySelection)
        #expect(prepared.embedded == nil)
        #expect(item.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
        if hasAudio {
            let mapping = try #require(prepared.audio)
            let old = try #require(mapping.originalGroup.options.first)
            original.select(old, in: mapping.originalGroup)
            #expect(mapping.copyToAlternate(from: original, to: item))
            #expect(mapping.original(for: try #require(item.currentMediaSelection.selectedMediaOption(
                in: mapping.alternateGroup))) == old)
            #expect(prepared.preferredLoadedOption.map { prepared.loadedID(for: $0) } == 97)
        } else {
            #expect(prepared.audio == nil)
            #expect(prepared.preferredLoadedOption == nil)
        }
        for (id, name) in [(72, "Original edit"), (97, "Second edit")] {
            let option = try #require(prepared.group.options.first { prepared.loadedID(for: $0) == id })
            #expect(option.displayName.contains(name) && option.extendedLanguageTag == "en")
            item.select(option, in: prepared.group)
            #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group).flatMap { prepared.loadedID(for: $0) } == id)
        }
        item.select(nil, in: prepared.group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == nil)

        let master = try #require((item.asset as? AVURLAsset)?.url)
        let playlist = try await text(from: master)
        #expect(playlist.contains("#EXT-X-START:TIME-OFFSET=1.250000,PRECISE=YES"))
        let expected = [("Original edit", "BLUE WINDOW"), ("Second edit", "GOLD LANTERN")]
        let variants = try expected.map { entry in
            let line = try #require(playlist.components(separatedBy: "\n").first {
                $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") && $0.contains("NAME=\"\(entry.0) · Loaded")
            })
            let relative = try #require(line.components(separatedBy: "URI=\"").last?.dropLast())
            return try #require(URL(string: String(relative), relativeTo: master)?.absoluteURL)
        }
        var onsets: [Int] = []
        for (index, variant) in variants.enumerated() {
            let media = try await text(from: variant)
            let segments = media.components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
            var served = ""
            for segment in segments {
                let url = try #require(URL(string: segment, relativeTo: variant)?.absoluteURL)
                served += try await text(from: url)
            }
            #expect(served.contains(expected[index].1))
            #expect(!served.contains(expected[(index + 1) % 2].1))
            let first = try #require(served.components(separatedBy: "\n").first { $0.contains(" --> ") })
            let timestamp = try #require(first.components(separatedBy: " --> ").first)
            let fields = timestamp.split { $0 == ":" || $0 == "." }.compactMap { Int($0) }
            try #require(fields.count == 4)
            onsets.append(fields[0] * 3_600_000 + fields[1] * 60_000 + fields[2] * 1_000 + fields[3])
        }
        // Check the common fMP4 shift as well as the difference between
        // captions. These fixture shifts come from their actual authored
        // negative decode times, not the selected cue's clock.
        let commonShift = hasAudio ? 21 : 83
        #expect(abs(onsets[0] - (1_250 + commonShift)) <= 1)
        #expect(abs(onsets[1] - (1_000 + commonShift)) <= 1)
        #expect(onsets[0] - onsets[1] == 250)
        print("Local caption packet clock audio=\(hasAudio) onsetsMS=\(onsets)")
        #expect(try Data(contentsOf: file) == before)
        #expect(original.asset is AVURLAsset)
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_LOCAL_CAPTION_PACKET_OUTPUT"]
        if let output {
            try await exportTrack("t0", from: master, to: URL(fileURLWithPath: output)
                .appendingPathComponent(hasAudio ? "stereo-picture.mp4" : "picture.mp4"))
            if hasAudio {
                try await exportTrack("t1", from: master, to: URL(fileURLWithPath: output).appendingPathComponent("stereo-audio.mp4"))
            }
        }
    }

    @Test func oneSelectedTrackStillUsesTheExistingReferenceComposition() async throws {
        let file = try fixture("NativeFileCaptionPicture")
        let original = AVPlayerItem(url: file)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original,
            sources: [sources[1]], preferredID: 97, sourceTime: 1.25, scratch: folder)
        #expect(prepared.item.asset is AVComposition)
        #expect(prepared.preferredLoadedOption.map { prepared.loadedID(for: $0) } == 97)
    }

    @Test func trimmedLocalVideoKeepsItsNativeStyledCaption() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Trimmed.mp4")
        var bytes = try Data(contentsOf: fixture("NativeFileCaptionPicture"))
        func replaceClock(in box: String, offset: Int, old: [UInt8], new: [UInt8]) throws {
            let header = try #require(bytes.range(of: Data(box.utf8)))
            try #require(bytes[header.upperBound] == 0)
            let start = header.upperBound + offset
            let range = start..<start + old.count
            try #require(bytes.subdata(in: range) == Data(old))
            bytes.replaceSubrange(range, with: new)
        }
        // Trim the existing 24-fps edit by 125ms, past the initial sync
        // sample. The video remains valid for the native reference composition.
        for (box, durationOffset) in [("mvhd", 16), ("tkhd", 20), ("elst", 8)] {
            try replaceClock(in: box, offset: durationOffset, old: [0, 0, 0x13, 0x88], new: [0, 0, 0x13, 0x0b])
        }
        try replaceClock(in: "elst", offset: 12, old: [0, 0, 4, 0], new: [0, 0, 10, 0])
        try bytes.write(to: file)
        let original = AVPlayerItem(url: file)
        let video = try #require(try await original.asset.loadTracks(withMediaType: .video).first)
        let range = try await video.load(.timeRange)
        try #require(range.duration == CMTime(value: 39, timescale: 8))
        let style = try #require(NativeWindowCaptionContent.StyledCue(payload: "<i>Gold Lantern</i>",
            settings: "", visibleText: "Gold Lantern"))
        let source = NativeLoadedSubtitleHLS.Source(id: 97, name: "Emphasis", language: "en", offset: 0.25,
            cues: [.init(id: 1, startTime: 1.25, endTime: 3.25, text: "Gold Lantern")], styles: [1: style])
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original,
            sources: [source], preferredID: 97, sourceTime: 1.25, scratch: folder)
        let alternate = prepared.item.asset
        try #require(alternate is AVComposition)
        let alternateVideo = try #require(try await alternate.loadTracks(withMediaType: .video).first)
        #expect(try await alternateVideo.load(.timeRange) == range)
        #expect(try await alternate.load(.duration) == original.asset.load(.duration))
        let option = try #require(prepared.preferredLoadedOption)
        prepared.item.select(option, in: prepared.group)
        #expect(prepared.item.currentMediaSelection.selectedMediaOption(in: prepared.group)
            .flatMap { prepared.loadedID(for: $0) } == 97)
        prepared.item.select(nil, in: prepared.group)
        #expect(prepared.item.currentMediaSelection.selectedMediaOption(in: prepared.group) == nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test func originalAndTranslatedCaptionsJoinExpandedWithoutDroppingEitherAudioLanguage() async throws {
        let file = try fixture("NativeFileCaptionMultilingual")
        let before = try Data(contentsOf: file)
        let original = AVPlayerItem(url: file)
        let audioGroup = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        let japanese = try #require(audioGroup.options.first { $0.extendedLanguageTag == "ja" })
        let english = try #require(audioGroup.options.first { $0.extendedLanguageTag == "en" })
        try #require(audioGroup.options.count == 2)
        original.select(japanese, in: audioGroup)

        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let imported = folder.appendingPathComponent("OriginalEdit.srt")
        try """
        1
        00:00:04,200 --> 00:00:05,100
        MIDNIGHT CAFE
        """.write(to: imported, atomically: true, encoding: .utf8)
        let engine = VPPlayerEngine()
        engine.currentTime = 4.0
        engine.installPreparedExternalSubtitle(try PreparedExternalSubtitle.loadLocalFile(imported))
        let source = try #require(engine.subtitleTranslationSource)
        let translated = source.cues.map { cue in
            SubtitleParser.SubtitleCue(id: cue.id, startTime: cue.startTime, endTime: cue.endTime, text: "CAFÉ DE MINUIT")
        }
        let id = try engine.installSubtitleTranslation(translated, from: source, language: .french)
        engine.selectSubtitleTrack(id)
        let selection = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(250, for: selection))
        #expect(engine.currentSubtitleText == "CAFÉ DE MINUIT")
        let snapshot = try #require(engine.nativeLoadedSubtitleSnapshot)
        let scratch = folder.appendingPathComponent("unused-reference-composition")
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: snapshot.sources,
            preferredID: snapshot.preferredID, sourceTime: 4.0, scratch: scratch)
        let item = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        #expect(item.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        #expect(prepared.group.options.count == 4)
        let translation = try #require(prepared.preferredLoadedOption)
        let originalImport = try #require(prepared.group.options.first { prepared.loadedID(for: $0) == source.trackID })
        let embeddedFrench = try #require(prepared.group.options.first {
            prepared.loadedID(for: $0) == nil && $0.extendedLanguageTag == "fr"
        })
        #expect(prepared.loadedID(for: translation) == id)
        #expect(embeddedFrench != translation && embeddedFrench.extendedLanguageTag == translation.extendedLanguageTag)
        for option in [translation, originalImport, embeddedFrench] {
            item.select(option, in: prepared.group)
            #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == option)
        }
        item.select(nil, in: prepared.group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == nil)

        let audio = try #require(prepared.audio)
        #expect(audio.count == 2 && audio.alternateGroup.options.count == 2)
        #expect(audio.copyToAlternate(from: original, to: item))
        let carried = try #require(item.currentMediaSelection.selectedMediaOption(in: audio.alternateGroup))
        #expect(carried.extendedLanguageTag == "ja" && audio.original(for: carried) == japanese)
        let alternateEnglish = try #require(audio.alternateGroup.options.first { $0.extendedLanguageTag == "en" })
        item.select(alternateEnglish, in: audio.alternateGroup)
        #expect(item.currentMediaSelection.selectedMediaOption(in: audio.alternateGroup).flatMap(audio.original(for:)) == english)
        #expect(original.currentMediaSelection.selectedMediaOption(in: audioGroup) == japanese)

        let master = try #require((item.asset as? AVURLAsset)?.url)
        let playlist = try await text(from: master)
        #expect(playlist.contains("#EXT-X-START:TIME-OFFSET=4.000000,PRECISE=YES"))
        let lines = playlist.components(separatedBy: "\n")
        let captions = [("OriginalEdit", "MIDNIGHT CAFE"), ("French · Translated", "CAFÉ DE MINUIT")]
        for (name, dialogue) in captions {
            let line = try #require(lines.first {
                $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") && $0.contains("NAME=\"\(name)")
            })
            let uri = try #require(line.components(separatedBy: "URI=\"").last?.dropLast())
            let variant = try #require(URL(string: String(uri), relativeTo: master)?.absoluteURL)
            let files = try await text(from: variant).components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
            try #require(!files.isEmpty)
            var payload = ""
            for path in files { payload += try await text(from: #require(URL(string: path, relativeTo: variant)?.absoluteURL)) }
            #expect(payload.contains(dialogue))
            #expect(captions.filter { $0.1 != dialogue }.allSatisfy { !payload.contains($0.1) })
        }

        if let output = ProcessInfo.processInfo.environment["VPSTUDIO_LOCAL_CAPTION_PACKET_OUTPUT"] {
            let directory = URL(fileURLWithPath: output)
            for (suffix, track) in [("video", "t0"), ("en", "t1"), ("ja", "t2")] {
                try await exportTrack(track, from: master, to: directory.appendingPathComponent("multi-\(suffix).mp4"))
            }
        }
        #expect(try Data(contentsOf: file) == before && !FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test func ambiguousAudioLanguagesCannotBeGuessedWhenPreparingLoadedText() async throws {
        let file = try fixture("NativeFileCaptionAmbiguousAudio")
        let original = AVPlayerItem(url: file)
        let group = try #require(try await original.asset.loadMediaSelectionGroup(for: .audible))
        #expect(group.options.count == 2)
        #expect(group.options.allSatisfy { $0.extendedLanguageTag == "en" })
        let chosen = try #require(group.options.last)
        original.select(chosen, in: group)
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: NativeLoadedSubtitleComposition.Failure.invalidComposition) {
            // Even a selected-only subtitle must not trigger a fallback
            // reference composition that drops the other audio option.
            try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: [sources[1]],
                preferredID: sources[1].id, sourceTime: 1.25, scratch: scratch)
        }
        #expect(original.currentMediaSelection.selectedMediaOption(in: group) == chosen)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test(arguments: [false, true], [SubtitleFormat.vtt, .srt])
    func importedSidecarKeepsItsNativeChoiceAndEmphasis(usesExistingBridge: Bool, format: SubtitleFormat) async throws {
        let movie = try usesExistingBridge ? fixture("NativeMediaSeekableAVC", fileExtension: "mkv")
            : fixture("NativeFileCaptionPicture")
        let before = try Data(contentsOf: movie)
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: folder) }
        let file = folder.appendingPathComponent("Emphasis.\(format.rawValue)")
        let contents = format == .vtt ? """
            WEBVTT

            00:01.250 --> 00:02.250
            <b>Keep &lt;b&gt; &amp; listen.</b>

            00:02.250 --> 00:03.250
            <i>Keep &lt;b&gt; &amp; listen.</i>

            00:02.750 --> 00:03.250
            <u>駆けろ</u>
            """ : """
            7
            00:00:01,250 --> 00:00:02,250
            <B>Keep &lt;b&gt; &amp; listen.</B>

            7
            00:00:02,250\t-->\t00:00:03,250 X1:021 X2:106 Y1:010 Y2:062
            <I>Keep &lt;b&gt; &amp; listen.</I>

            7
            00:00:02,750 --> 00:00:03,250
            <U>駆けろ</U>
            """
        try contents.write(to: file, atomically: true, encoding: .utf8)

        let engine = VPPlayerEngine()
        engine.currentTime = 1.3
        engine.installPreparedExternalSubtitle(try PreparedExternalSubtitle.loadLocalFile(file))
        let selection = try #require(engine.externalSubtitleTimingSelection)
        #expect(engine.setExternalSubtitleTiming(250, for: selection))
        #expect(engine.currentSubtitleText == "Keep <b> & listen.")
        #expect(engine.currentSubtitleFormatting?.dialogue.first?.emphasis == .bold)
        let snapshot = try #require(engine.nativeLoadedSubtitleSnapshot)
        #expect(snapshot.preferredID == selection.trackID)
        #expect(snapshot.sources.map(\.id) == [selection.trackID])

        let prepared: NativeLoadedSubtitleRendition
        let original: AVPlayerItem
        if usesExistingBridge {
            let session = try NativeMediaVODSession(container: .matroska, maximumVideoLookahead: 0) { _ in
                try NativeMediaFileReader(url: movie)
            }
            let url = try await session.start(preparingSourceTime: 1.3)
            let item = NativeMediaVODPlayerItem(url: url, session: session)
            original = item
            prepared = try await .prepareHLS(original: item, sources: snapshot.sources,
                                             preferredID: snapshot.preferredID, sourceTime: 1.3)
        } else {
            original = AVPlayerItem(url: movie)
            prepared = try await .prepareLocalFile(original: original, sources: snapshot.sources,
                preferredID: snapshot.preferredID, sourceTime: 1.3, scratch: folder)
        }
        // The production handoff retains the original item for return to
        // Window. Its deinit would stop the shared native VOD session.
        defer { withExtendedLifetime(original) {} }
        let item = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        let option = try #require(prepared.preferredLoadedOption)
        item.select(option, in: prepared.group)
        #expect(prepared.group.options.count == (usesExistingBridge ? 3 : 1))
        #expect(prepared.embedded?.count == (usesExistingBridge ? 2 : nil))
        #expect(prepared.audio?.count == (usesExistingBridge ? 2 : nil))
        #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group)
            .flatMap { prepared.loadedID(for: $0) } == selection.trackID)
        let master = try #require((item.asset as? AVURLAsset)?.url)
        let masterText = try await text(from: master)
        let alternate = try #require(masterText.components(separatedBy: "\n").first {
            $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") && $0.contains("NAME=\"Emphasis")
        })
        let address = try #require(alternate.components(separatedBy: "URI=\"").last?.dropLast())
        let playlist = try #require(URL(string: String(address), relativeTo: master)?.absoluteURL)
        let paths = try await text(from: playlist).components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
        try #require(!paths.isEmpty)
        var payloads: [String] = []
        var starts: [String: Double] = [:]
        for path in paths {
            let url = try #require(URL(string: path, relativeTo: playlist)?.absoluteURL)
            let response = try await text(from: url)
            _ = SubtitleParser.parseVTT(response) { cue, payload, settings in
                #expect(settings.isEmpty)
                payloads.append(payload)
                starts[payload] = min(starts[payload] ?? .infinity, cue.startTime)
            }
        }
        let bold = "<b>Keep &lt;b&gt; &amp; listen.</b>"
        let italic = "<i>Keep &lt;b&gt; &amp; listen.</i>"
        let overlap = italic + "\n<u>駆けろ</u>"
        #expect(Set(payloads) == [bold, italic, overlap])
        // The source has a common 83 ms decode shift in addition to the
        // viewer's 250 ms timing correction. Formatting alone changes at 2.083.
        for (payload, timestamp) in [(bold, 1.083), (italic, 2.083), (overlap, 2.583)] {
            #expect(abs((starts[payload] ?? .infinity) - timestamp) <= 0.001)
        }
        item.select(nil, in: prepared.group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == nil)
        #expect(item.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        #expect(try Data(contentsOf: movie) == before)
        #expect(engine.ownsNativeLoadedSubtitleSnapshot(snapshot) && engine.currentTime == 1.3)
        print("Styled \(format.rawValue) sidecar bridge=\(usesExistingBridge) onsets=\(starts.values.sorted())")
    }

    @Test(arguments: [false, true], [false, true])
    func embeddedAndImportedFrenchRemainDifferentChoices(prefersImported: Bool, forcedEnglish: Bool) async throws {
        let source = try fixture("WatchTogetherSilent")
        let file = forcedEnglish ? try forceFixture(source, flag: 0xc0) : source
        defer { if forcedEnglish { try? FileManager.default.removeItem(at: file) } }
        let before = try Data(contentsOf: file)
        let original = AVPlayerItem(url: file)
        let originalGroup = try #require(try await original.asset.loadMediaSelectionGroup(for: .legible))
        let french = try #require(originalGroup.options.first {
            $0.extendedLanguageTag == "fr" && !$0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        })
        original.select(french, in: originalGroup)
        let loaded = NativeLoadedSubtitleHLS.Source(id: 82, name: "Imported French", language: "fr", offset: 0,
            cues: [.init(id: 1, startTime: 4.2, endTime: 5.1, text: "CAFÉ DE MINUIT")])
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original,
            sources: [loaded], preferredID: prefersImported ? 82 : nil, sourceTime: 4.3, scratch: scratch)

        let item = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        let embedded = try #require(prepared.embedded)
        #expect(embedded.count == 2)
        #expect(prepared.group.options.count == 3)
        #expect(prepared.audio == nil)
        #expect(item.nativeMediaSession.snapshot.videoEncodingAttempts == 0)
        #expect(original.currentMediaSelection.selectedMediaOption(in: originalGroup) == french)
        #expect(embedded.canCopySelection(from: original))
        let alternateFrench = try #require(embedded.alternateSelection(in: original))
        let importedFrench = try #require(prepared.group.options.first { prepared.loadedID(for: $0) == 82 })
        let english = try #require(prepared.group.options.first { $0.extendedLanguageTag == "en" })
        #expect(alternateFrench != importedFrench)
        #expect(alternateFrench.extendedLanguageTag == importedFrench.extendedLanguageTag)
        #expect(embedded.original(for: alternateFrench) == french)
        #expect(embedded.original(for: english)?.extendedLanguageTag == "en")
        #expect(english.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == forcedEnglish)
        #expect(embedded.original(for: english)?.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == forcedEnglish)
        #expect(embedded.original(for: importedFrench) == nil)
        #expect(prepared.loadedID(for: alternateFrench) == nil)
        #expect(prepared.preferredLoadedOption == (prefersImported ? importedFrench : nil))
        for option in [alternateFrench, importedFrench, english] {
            item.select(option, in: prepared.group)
            #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == option)
        }
        item.select(nil, in: prepared.group)
        #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == nil)
        if let virtualForced = originalGroup.options.first(where: {
            $0.extendedLanguageTag == "fr" && $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles)
        }) {
            original.select(virtualForced, in: originalGroup)
            #expect(original.currentMediaSelection.selectedMediaOption(in: originalGroup) == virtualForced)
            #expect(!embedded.canCopySelection(from: original))
        }
        if forcedEnglish {
            let forcedOriginal = try #require(embedded.original(for: english))
            original.select(forcedOriginal, in: originalGroup)
            #expect(embedded.canCopySelection(from: original))
            #expect(embedded.alternateSelection(in: original) == english)
        }
        original.select(nil, in: originalGroup)
        #expect(embedded.canCopySelection(from: original))
        #expect(embedded.alternateSelection(in: original) == nil)

        let master = try #require((item.asset as? AVURLAsset)?.url)
        let playlist = try await text(from: master)
        #expect(playlist.contains("#EXT-X-START:TIME-OFFSET=4.300000,PRECISE=YES"))
        let expected = ["Independent English captions", "Sous-titres français indépendants", "CAFÉ DE MINUIT"]
        let renditions = playlist.components(separatedBy: "\n").filter { $0.hasPrefix("#EXT-X-MEDIA:TYPE=SUBTITLES") }
        #expect(renditions.count == expected.count)
        for line in renditions {
            let index = line.contains("NAME=\"Imported French · Loaded") ? 2 : (line.contains("LANGUAGE=\"fr\"") ? 1 : 0)
            #expect(line.contains("FORCED=YES") == (forcedEnglish && index == 0))
            if forcedEnglish { #expect(line.contains("DEFAULT=NO")) }
            if forcedEnglish && index == 0 { #expect(line.contains("AUTOSELECT=YES")) }
            let uri = try #require(line.components(separatedBy: "URI=\"").last?.dropLast())
            let variant = try #require(URL(string: String(uri), relativeTo: master)?.absoluteURL)
            let media = try await text(from: variant)
            var captions = ""
            for location in media.components(separatedBy: "\n") where location.hasSuffix(".vtt") {
                let segment = try #require(URL(string: location, relativeTo: variant)?.absoluteURL)
                captions += try await text(from: segment)
            }
            #expect(captions.contains(expected[index]))
            #expect(expected.enumerated().filter { $0.offset != index }.allSatisfy { !captions.contains($0.element) })
        }
        #expect(try Data(contentsOf: file) == before)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test(arguments: [false, true])
    func mixedForcedOrAmbiguousEmbeddedTracksKeepTheOriginal(hasMixedForcing: Bool) async throws {
        let fixture = try fixture("WatchTogetherSilent")
        let file: URL
        if hasMixedForcing {
            file = try forceFixture(fixture, flag: 0x40) // Some, but not all, samples are forced.
        } else {
            var bytes = try Data(contentsOf: fixture)
            let frenchLanguage = try #require(bytes.range(of: Data([0, 0xb5, 0x94, 0x60, 0x1a, 0x41])))
            bytes.replaceSubrange((frenchLanguage.upperBound - 2)..<frenchLanguage.upperBound, with: [0x15, 0xc7])
            file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
            try bytes.write(to: file)
        }
        defer { try? FileManager.default.removeItem(at: file) }
        let bytes = try Data(contentsOf: file)
        let original = AVPlayerItem(url: file)
        let scratch = file.deletingPathExtension()
        let failure: NativeLoadedSubtitleComposition.Failure = hasMixedForcing ? .unsupportedSource : .invalidComposition
        await #expect(throws: failure) {
            try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: sources,
                preferredID: nil, sourceTime: 1.25, scratch: scratch)
        }
        #expect(try Data(contentsOf: file) == bytes)
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    @Test(arguments: ["en", "eng-US"])
    func sameLanguageISOImportKeepsTheOriginalForcedTranslation(language: String) async throws {
        let file = try forceFixture(fixture("WatchTogetherSilent"), flag: 0xc0)
        defer { try? FileManager.default.removeItem(at: file) }
        let original = AVPlayerItem(url: file)
        let incomplete = NativeLoadedSubtitleHLS.Source(id: 82, name: "Imported English", language: language, offset: 0,
            cues: [.init(id: 1, startTime: 1.25, endTime: 3.25, text: "This file omits the screen translation")])
        let prepared = try await NativeLoadedSubtitleRendition.prepareLocalFile(original: original, sources: [incomplete],
            preferredID: 82, sourceTime: 1.25, scratch: file.deletingPathExtension())
        let item = try #require(prepared.item as? NativeMediaVODPlayerItem)
        defer { item.nativeMediaSession.stop() }
        let selected = try #require(prepared.preferredLoadedOption)
        item.select(selected, in: prepared.group)
        #expect(prepared.loadedID(for: selected) == 82)
        #expect(item.currentMediaSelection.selectedMediaOption(in: prepared.group) == selected)
        let forced = try #require(prepared.group.options.first { $0.hasMediaCharacteristic(.containsOnlyForcedSubtitles) })
        #expect(prepared.embedded?.original(for: forced)?.hasMediaCharacteristic(.containsOnlyForcedSubtitles) == true)
        let master = try #require((item.asset as? AVURLAsset)?.url)
        let opening = try #require(URL(string: "t3/s0.vtt", relativeTo: master)?.absoluteURL)
        let segment = try #require(URL(string: "t3/s1.vtt", relativeTo: master)?.absoluteURL)
        let early = try await text(from: opening)
        let captions = try await text(from: segment)
        #expect(early.contains("Independent English captions"))
        #expect(!early.contains("This file omits the screen translation"))
        #expect(captions.contains("Independent English captions"))
        #expect(captions.contains("This file omits the screen translation"))
        #expect(!captions.contains("Sous-titres français indépendants"))
        print("QA_LOADED_FORCED_ISO=\(language):\(captions.contains("Independent English captions"))")
    }

    private func forceFixture(_ source: URL, flag: UInt8) throws -> URL {
        var bytes = try Data(contentsOf: source)
        let entry = try #require(bytes.range(of: Data([0, 0, 0, 84] + Array("tx3g".utf8))))
        let flags = entry.lowerBound + 16
        try #require(bytes[flags] == 0)
        bytes[flags] = flag
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID()).mp4")
        try bytes.write(to: file)
        return file
    }

    @Test func aMissingRequiredChoiceAndAnUnqualifiedMovieCannotReplaceTheOriginalItem() async throws {
        let source = try fixture("NativeFileCaptionPicture")
        let unqualified = try fixture("NativeMediaRange")
        let scratch = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        await #expect(throws: NativeLoadedSubtitleComposition.Failure.invalidComposition) {
            try await NativeLoadedSubtitleRendition.prepareLocalFile(original: AVPlayerItem(url: source),
                sources: sources, preferredID: 45, sourceTime: 1.25, scratch: scratch)
        }
        await #expect(throws: NativeLoadedSubtitleComposition.Failure.unsupportedSource) {
            try await NativeLoadedSubtitleRendition.prepareLocalFile(original: AVPlayerItem(url: unqualified),
                sources: sources, preferredID: nil, sourceTime: 1.25, scratch: scratch)
        }
        #expect(!FileManager.default.fileExists(atPath: scratch.path))
    }

    private enum NamedAudioVariant { case bothNames, oneName, duplicate }

    private func namedAudioControl(in folder: URL, variant: NamedAudioVariant) throws -> URL {
        let named = try fixture("NativeFileCaptionNamedAudio", fileExtension: "m4v")
        guard variant != .bothNames else { return named }
        var input = try Data(contentsOf: named)
        // The named atom is in the tail moov. Keep its length unchanged so
        // these controls differ only in the authored name, not packet offsets.
        let header = Data("tnam".utf8) + Data([0, 0, 0, 0, 0x15, 0xc7])
        let soundtrackName = Data("Original Soundtrack".utf8)
        let nameBox = try #require(input.range(of: header + soundtrackName + Data([0])))
        if variant == .oneName {
            input.replaceSubrange(nameBox.lowerBound..<(nameBox.lowerBound + 4), with: Data("free".utf8))
        } else {
            let replacement = Data("Director Commentary".utf8)
            try #require(replacement.count == soundtrackName.count)
            let nameStart = nameBox.lowerBound + header.count
            input.replaceSubrange(nameStart..<(nameStart + soundtrackName.count), with: replacement)
        }
        let control = folder.appendingPathComponent("control.m4v")
        try input.write(to: control)
        return control
    }

    private func trackName(for option: AVMediaSelectionOption) async throws -> String? {
        let tagged = option.commonMetadata.first { $0.identifier?.rawValue.hasSuffix("/tnam") == true }
        return try await tagged?.load(.stringValue)
    }

    private final class FixtureBundleAnchor {}

    private func fixture(_ name: String, fileExtension: String = "mp4") throws -> URL {
        let sourceRoot = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let bundles = [Bundle(for: FixtureBundleAnchor.self), Bundle.main]
        let candidates = bundles.flatMap { bundle in
            [bundle.url(forResource: name, withExtension: fileExtension),
             bundle.url(forResource: name, withExtension: fileExtension, subdirectory: "Fixtures/NativeMedia")].compactMap { $0 }
        } + [sourceRoot.appendingPathComponent("Fixtures/NativeMedia/\(name).\(fileExtension)")]
        return try #require(candidates.first { FileManager.default.fileExists(atPath: $0.path) })
    }

    private func bytes(from url: URL) async throws -> Data {
        let (bytes, response) = try await URLSession.shared.data(from: url)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        return bytes
    }

    private func text(from url: URL) async throws -> String {
        String(decoding: try await bytes(from: url), as: UTF8.self)
    }

    private func exportTrack(_ track: String, from master: URL, to output: URL) async throws {
        let variant = try #require(URL(string: "\(track)/index.m3u8", relativeTo: master)?.absoluteURL)
        let playlist = try await text(from: variant)
        let urls = ["init.mp4"] + playlist.components(separatedBy: "\n").filter { $0.hasSuffix(".m4s") }
        var export = Data()
        for location in urls {
            let url = try #require(URL(string: location, relativeTo: variant)?.absoluteURL)
            export.append(try await bytes(from: url))
        }
        try export.write(to: output, options: .atomic)
    }
}
#endif
