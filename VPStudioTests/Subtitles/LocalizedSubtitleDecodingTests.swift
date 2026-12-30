import Foundation
import Testing
@testable import VPStudio

@Suite("Localized legacy subtitle decoding")
struct LocalizedSubtitleDecodingTests {
    // Externally encoded golden bytes, not the decoder under test used in reverse.
    static let cases: [(tag: String, encoded: String, expected: String)] = [
        ("ja", "jp+CzI/qlsqCxYLcgr2J74KigtyCtYLlgqSBQg==", "次の場面でまた会いましょう。"),
        ("ko", "tNnAvSDA5bjpv6G8rSC4uLOqv+Qu", "다음 장면에서 만나요."),
        ("zh-Hans", "ztLDx9Taz8LSu8S7vPuhow==", "我们在下一幕见。"),
        ("zh-Hant", "p9qtzKZipFWkQLn1qKOhQw==", "我們在下一幕見。"),
        ("ru", "wvHy8OXy6Ozx/yDiIPHr5eTz/vnl6SDx9uXt5S4=", "Встретимся в следующей сцене."),
        ("pl", "WmG/87PmIGfqnGy5IGphn/Eu", "Zażółć gęślą jaźń."),
        ("el", "xevr5+3p6u/fIPXw/PTp9Ovv6S4=", "Ελληνικοί υπότιτλοι."),
        ("tr", "VPxya+dlIGFsdHlhev0u", "Türkçe altyazı."),
        ("he", "+ezl7Swg6/rl4enl+iDh8uH46fou", "שלום, כתוביות בעברית."),
        ("ar", "x+HK0czjySDH4drRyO3JIOXkxy4=", "الترجمة العربية هنا."),
        ("th", "vrqh0bnjy8Ho47mp0qHLuenS", "พบกันใหม่ในฉากหน้า"),
        ("vi", "SGXybiBn4/JwIGxh8mkg9dIgY2HSbmggdGnq7HAgdGhlby4=", "Hẹn gặp lại ở cảnh tiếp theo."),
    ]

    @Test(arguments: cases)
    func localImportUsesItsPickedLanguageAndPreservesTimedDialogue(_ fixture: (String, String, String)) throws {
        let (tag, encoded, expected) = fixture
        let file = FileManager.default.temporaryDirectory
            .appendingPathComponent("episode-\(UUID()).\(tag).srt")
        let bytes = try Self.fixtureData(encoded)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let imported = try PreparedExternalSubtitle.loadLocalFile(file)
        try Self.assertDialogue(imported, expected: expected)
        #expect(imported.subtitle.downloadURL == nil)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test(arguments: cases)
    func downloadedSubtitleUsesTheSelectedCatalogLanguagesBytes(_ fixture: (String, String, String)) async throws {
        let (tag, encoded, expected) = fixture
        let bytes = try Self.fixtureData(encoded)
        try await assertCatalogDownload(bytes, tag: tag, expected: expected)
    }

    @Test(arguments: [("ja.SDH", 0, "ja"), ("ru.forced", 4, "ru"), ("zh-Hant-TW.cc", 3, "zh-Hant-TW")])
    func aTerminalCaptionQualifierDoesNotHideTheLanguageNeededForDecoding(_ fixture: (String, Int, String)) throws {
        let (suffix, index, language) = fixture
        let (_, encoded, expected) = Self.cases[index]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("episode-\(UUID()).\(suffix).srt")
        let bytes = try Self.fixtureData(encoded)
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let imported = try PreparedExternalSubtitle.loadLocalFile(file)
        #expect(imported.subtitle.language == language)
        try Self.assertDialogue(imported, expected: expected)
        #expect(try Data(contentsOf: file) == bytes)
    }

    @Test(arguments: [true, false])
    func aUTF32ByteOrderMarkWorksForFileImportAndProviderDownload(littleEndian: Bool) async throws {
        let expected = "Hẹn gặp lại ở cảnh tiếp theo. 🎬"
        let content = "\u{FEFF}1\r\n00:00:01,000 --> 00:00:03,000\r\n<i>\(expected)</i>\r\n\r\n"
            + "2\r\n00:00:04,000 --> 00:00:05,000\r\nEnd\r\n"
        // Author the code units independently of Foundation's decoder.
        let bytes = Data(content.unicodeScalars.flatMap { scalar -> [UInt8] in
            let value = scalar.value
            let word = [24, 16, 8, 0].map { UInt8(truncatingIfNeeded: value >> $0) }
            return littleEndian ? Array(word.reversed()) : word
        })
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("external-\(UUID()).vi.srt")
        try bytes.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let imported = try PreparedExternalSubtitle.loadLocalFile(file)
        try Self.assertDialogue(imported, expected: expected)
        #expect(try Data(contentsOf: file) == bytes)
        try await assertCatalogDownload(bytes, tag: "vi", expected: expected)
    }

    @Test func anInvalidExplicitUTF32FileDoesNotFallBackToALegacyCodec() {
        let le = Data([0xFF, 0xFE, 0, 0])
        let be = Data([0, 0, 0xFE, 0xFF])
        for input in [
            le + Data([0x41, 0]), be + Data([0, 0, 0]),
            le + Data([0, 0xD8, 0, 0]), be + Data([0, 0x11, 0, 0]),
        ] {
            #expect(SubtitleTextDecoding.decode(input, language: "vi") == nil)
        }
    }

    private func assertCatalogDownload(_ bytes: Data, tag: String, expected: String) async throws {
        let lookup = try JSONSerialization.data(withJSONObject: ["data": [
            ["id": 80, "attributes": ["language": tag, "files": [["file_id": 81, "file_name": "Episode.srt"]]]]
        ]])
        let link = Data(#"{"link":"https://93.184.216.34/Episode.srt"}"#.utf8)
        let session = URLProtocolHarness.makeSession { request in
            let url = try #require(request.url)
            let response = try #require(HTTPURLResponse(url: url, statusCode: 200, httpVersion: nil, headerFields: nil))
            switch url.path {
            case "/api/v1/subtitles": return (response, lookup)
            case "/api/v1/download": return (response, link)
            case "/Episode.srt": return (response, bytes)
            default: throw URLError(.unsupportedURL)
            }
        }
        let service = OpenSubtitlesService(apiKey: "fixture", session: session, baseURL: "https://93.184.216.34/api/v1")
        let downloaded = try await service.downloadFirstMatch(query: "Episode", languages: [tag])
        let file = try #require(downloaded.downloadURL)
        defer { try? FileManager.default.removeItem(at: file) }
        #expect(try String(contentsOf: file, encoding: .utf8).contains(expected))
        try Self.assertDialogue(PreparedExternalSubtitle.load(downloaded), expected: expected)
    }

    @Test func manualLanguageCanReadAnUntaggedASSFileWithoutChangingIt() throws {
        let (_, encoded, expected) = Self.cases[0]
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("episode-\(UUID()).ass")
        let payload = Data("""
            [Events]
            Format: Layer, Start, End, Style, Name, MarginL, MarginR, MarginV, Effect, Text
            Dialogue: 0,0:00:01.00,0:00:03.00,Default,,0,0,0,,
            """.utf8) + (try #require(Data(base64Encoded: encoded))) + Data([0x0A])
        try payload.write(to: file)
        defer { try? FileManager.default.removeItem(at: file) }
        let imported = try PreparedExternalSubtitle.loadLocalFile(file, language: .language("ja"))
        #expect(imported.timeline.frame(at: 2)?.text == expected)
        #expect(imported.timeline.frame(at: 3)?.text == nil)
        #expect(try Data(contentsOf: file) == payload)
    }

    @Test func aLanguageHintDoesNotOverrideUnicodeOrAClaimedButInvalidBOM() throws {
        let utf8 = Data("1\n00:00:01,000 --> 00:00:03,000\n这里是中文字幕。\n".utf8)
        let utf16 = try #require("1\n00:00:01,000 --> 00:00:03,000\n这里是中文字幕。\n".data(using: .utf16BigEndian))
        let both = try #require(String(data: utf8, encoding: .utf8))
        #expect(SubtitleTextDecoding.decode(utf8, language: "zh-Hant") == both)
        #expect(SubtitleTextDecoding.decode(utf16, language: "zh-Hant") == both)
        #expect(SubtitleTextDecoding.decode(utf8, language: "vi") == both)
        #expect(SubtitleTextDecoding.decode(Data([0xEF, 0xBB, 0xBF, 0x8E, 0x9F]), language: "ja") == nil)
    }

    static func fixtureData(_ base64: String) throws -> Data {
        Data("1\r\n00:00:01,000 --> 00:00:03,000\r\n<i>".utf8)
            + (try #require(Data(base64Encoded: base64)))
            + Data("</i>\r\n\r\n2\r\n00:00:04,000 --> 00:00:05,000\r\nEnd\r\n".utf8)
    }

    static func assertDialogue(_ prepared: PreparedExternalSubtitle, expected: String) throws {
        #expect(prepared.timeline.frame(at: 2)?.text == expected)
        #expect(prepared.timeline.frame(at: 2)?.formatted != nil)
        #expect(prepared.timeline.frame(at: 3)?.text == nil)
        #expect(prepared.timeline.frame(at: 4)?.text == "End")
        #expect(prepared.timeline.frame(at: 5)?.text == nil)
        #expect(prepared.timeline.frame(at: 2)?.text == expected)
    }
}
