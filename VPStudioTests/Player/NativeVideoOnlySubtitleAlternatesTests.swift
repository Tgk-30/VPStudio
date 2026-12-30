import AVFoundation
import Foundation
import Testing
@testable import VPStudio

@MainActor
@Suite("Native loaded subtitles preserve actual source renditions", .serialized)
struct NativeVideoOnlySubtitleAlternatesTests {
    private let loaded: [NativeLoadedSubtitleHLS.Source] = [
        .init(id: 72, name: "English Dialog", language: "en", offset: 0,
              cues: [.init(id: 1, startTime: 1.25, endTime: 3.25, text: "BLUE WINDOW")]),
        .init(id: 97, name: "Alternate English", language: "eng", offset: 0.25,
              cues: [.init(id: 1, startTime: 1.25, endTime: 3.25, text: "GOLD LANTERN")])
    ]

    @Test(arguments: [false, true])
    func indexedSourceWithoutAuthoredTextCanOfferLoadedTracksWithoutChangingItsPictureOrSoundtrack(hasAudio: Bool) async throws {
        let name = hasAudio ? "NativeFileCaptionStereo.mp4" : "NativeFileCaptionPicture.mp4"
        let fixture = try fixture(name)
        let originalBytes = try Data(contentsOf: fixture)
        let (session, original, url) = try await prepare(fixture, type: .isoBaseMedia)
        defer { session.stop() }
        #expect(session.authoredRenditionCounts?.audio == (hasAudio ? 1 : 0))
        #expect(session.authoredRenditionCounts?.text == 0)
        let advisoryLegible = try await describe(original, label: "before", characteristic: .legible)
        let advisoryAudio = try await describe(original, label: "before", characteristic: .audible)
        let originalMaster = try await receive(url)
        let originalText = String(decoding: originalMaster, as: UTF8.self)
        #expect(!originalText.contains("TYPE=SUBTITLES") && !originalText.contains("TYPE=CLOSED-CAPTIONS"))
        #expect(originalText.contains("TYPE=AUDIO") == hasAudio)
        if let advisoryLegible { original.select(nil, in: advisoryLegible) }

        // Keep the actual original item alive: disposing it stops the shared
        // VOD origin even while the alternate owns its private listener.
        let rendition = try await NativeLoadedSubtitleRendition.prepareHLS(original: original,
            sources: loaded, preferredID: 97, sourceTime: 1.25)
        let choice = try #require(rendition.preferredLoadedOption)
        #expect(rendition.loadedID(for: choice) == 97)
        #expect(rendition.group.options.count == 2)
        #expect(Set(rendition.group.options.compactMap(rendition.loadedID(for:))) == [72, 97])
        #expect(rendition.embedded?.count ?? 0 == 0)
        #expect(rendition.audio?.count ?? 0 == (hasAudio ? 1 : 0))
        for option in rendition.group.options {
            rendition.item.select(option, in: rendition.group)
            #expect(rendition.item.currentMediaSelection.selectedMediaOption(in: rendition.group) == option)
        }
        rendition.item.select(nil, in: rendition.group)
        #expect(rendition.item.currentMediaSelection.selectedMediaOption(in: rendition.group) == nil)
        if let advisoryLegible, let placeholder = advisoryLegible.options.first {
            let mapping = try #require(rendition.embedded)
            #expect(mapping.canCopySelection(from: original))
            original.select(placeholder, in: advisoryLegible)
            #expect(original.currentMediaSelection.selectedMediaOption(in: advisoryLegible) == placeholder)
            #expect(!mapping.canCopySelection(from: original))
            #expect(mapping.alternateSelection(in: original) == nil)
            original.select(nil, in: advisoryLegible)
            #expect(mapping.canCopySelection(from: original))
        }
        if let advisoryAudio, let audio = rendition.audio {
            #expect(advisoryAudio.options.count == 1)
            original.select(advisoryAudio.options.first, in: advisoryAudio)
            #expect(audio.canCopySelection(from: original))
            #expect(audio.alternateSelection(in: original) == audio.alternateGroup.options.first)
        }

        let alternateURL = try #require((rendition.item.asset as? AVURLAsset)?.url)
        #expect(alternateURL != url)
        let alternate = String(decoding: try await receive(alternateURL), as: UTF8.self)
        #expect(alternate.contains("English Dialog") && alternate.contains("Alternate English"))
        #expect(alternate.contains("TYPE=AUDIO") == hasAudio)
        #expect(try await receive(url) == originalMaster)
        let originalPicture = try #require(URL(string: "t0/s0.m4s", relativeTo: url)?.absoluteURL)
        let alternatePicture = try #require(URL(string: "t0/s0.m4s", relativeTo: alternateURL)?.absoluteURL)
        #expect(try await receive(alternatePicture) == receive(originalPicture))
        if hasAudio {
            let originalSound = try #require(URL(string: "t1/s0.m4s", relativeTo: url)?.absoluteURL)
            let alternateSound = try #require(URL(string: "t1/s0.m4s", relativeTo: alternateURL)?.absoluteURL)
            #expect(try await receive(alternateSound) == receive(originalSound))
        }
        let texts = ["English Dialog": "BLUE WINDOW", "Alternate English": "GOLD LANTERN"]
        for (name, cue) in texts {
            let line = try #require(alternate.components(separatedBy: "\n").first { $0.contains("NAME=\"\(name)") })
            let playlistPath = try #require(line.components(separatedBy: "URI=\"").last?.dropLast())
            let playlist = try #require(URL(string: String(playlistPath), relativeTo: alternateURL)?.absoluteURL)
            let text = String(decoding: try await receive(playlist), as: UTF8.self)
            let paths = text.components(separatedBy: "\n").filter { $0.hasSuffix(".vtt") }
            var match = false
            for path in paths {
                let captionURL = try #require(URL(string: path, relativeTo: playlist)?.absoluteURL)
                let body = String(decoding: try await receive(captionURL), as: UTF8.self)
                if body.contains(cue) { match = true }
                #expect(!texts.values.contains { $0 != cue && body.contains($0) })
            }
            #expect(match)
        }
        #expect(try Data(contentsOf: fixture) == originalBytes)
        #expect(!session.snapshot.stopped && session.snapshot.videoEncodingAttempts == 0)
    }

    @Test func authoredAudioAndEmbeddedCaptionsRemainMappedOneForOne() async throws {
        let (session, original, _) = try await prepare(fixture("NativeMediaSeekableAVC.mkv"), type: .matroska)
        defer { session.stop() }
        let originalLegible = try await describe(original, label: "authored", characteristic: .legible)
        let originalAudio = try await describe(original, label: "authored", characteristic: .audible)
        let rendition = try await NativeLoadedSubtitleRendition.prepareHLS(original: original,
            sources: loaded, preferredID: nil, sourceTime: 1.25)
        #expect(rendition.embedded?.count == 2)
        #expect(rendition.audio?.count == 2)
        #expect(originalLegible?.options.count == 2 && originalAudio?.options.count == 2)
        let source = try #require(originalLegible)
        let embedded = try #require(rendition.embedded)
        for choice in source.options {
            original.select(choice, in: source)
            let next = try #require(embedded.alternateSelection(in: original))
            #expect(embedded.canCopySelection(from: original))
            #expect(embedded.original(for: next) == choice && rendition.loadedID(for: next) == nil)
        }
    }

    private func fixture(_ name: String) throws -> URL {
        let tests = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
        let candidates = [
            tests.appendingPathComponent("Fixtures/NativeMedia").appendingPathComponent(name),
            Bundle(for: BundleAnchor.self).resourceURL?.appendingPathComponent(name)
        ].compactMap { $0 }
        return try #require(candidates.first { FileManager.default.fileExists(atPath: $0.path) })
    }

    private final class BundleAnchor {}

    private func prepare(_ file: URL, type: NativeMediaInput.Container) async throws
        -> (NativeMediaVODSession, NativeMediaVODPlayerItem, URL) {
        let session = try NativeMediaVODSession(container: type, maximumVideoLookahead: 0) { _ in
            try NativeMediaFileReader(url: file)
        }
        let url = try await session.start(preparingSourceTime: 1.25)
        return (session, NativeMediaVODPlayerItem(url: url, session: session), url)
    }

    private func receive(_ url: URL) async throws -> Data {
        let (data, response) = try await URLSession.shared.data(from: url)
        try #require((response as? HTTPURLResponse)?.statusCode == 200)
        return data
    }

    private func describe(_ item: AVPlayerItem, label: String, characteristic: AVMediaCharacteristic) async throws -> AVMediaSelectionGroup? {
        let group = try await item.asset.loadMediaSelectionGroup(for: characteristic)
        print("INVENTORY \(label) \(characteristic.rawValue) allowsOff=\(group?.allowsEmptySelection as Any)")
        for option in group?.options ?? [] {
            print("  [\(option.mediaType.rawValue)] \(option.displayName) lang=\(option.extendedLanguageTag ?? "-") locale=\(option.locale?.identifier ?? "-") metadata=\(option.commonMetadata.map { $0.identifier?.rawValue ?? "-" }) legible=\(option.hasMediaCharacteristic(.legible)) audible=\(option.hasMediaCharacteristic(.audible)) forced=\(option.hasMediaCharacteristic(.containsOnlyForcedSubtitles))")
        }
        return group
    }
}
