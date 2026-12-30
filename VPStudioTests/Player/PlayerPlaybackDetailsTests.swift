#if os(visionOS)
import SwiftUI
import Testing
@testable import VPStudio

@MainActor @Suite("About this video · active picture")
struct PlayerPlaybackDetailsTests {
    private let hd = CGSize(width: 1920, height: 1080)
    private let ultra = CGSize(width: 3840, height: 2160)
    private let window = CGSize(width: 1280.2, height: 719.8)
    private let source = Fixtures.stream(url: "https://93.184.216.34/opaque", quality: .uhd4k, codec: .h265,
        fileName: "The.Last.Train.2160p.HEVC.mkv", sizeBytes: 8_589_934_592)

    private func details(_ engine: PlayerEngineKind?, mode: PlayerPlaybackMode = .apple,
                         stream: StreamInfo? = nil, scope: PlaybackSessionScope = .standard,
                         picture: CGSize? = nil, bridge: Bool = false) -> PlayerPlaybackDetails? {
        PlayerPlaybackDetails(activeEngine: engine, stream: stream ?? source, scope: scope,
            route: .init(streamID: source.id, playbackMode: mode, orderedEngines: [engine ?? .avPlayer]),
            nativeBridge: bridge, picture: picture, window: window, version: "2.0 (42)")
    }

    @Test func actualEngineWinsOverPreferenceAndSourceLabel() throws {
        #expect(details(nil) == nil)
        let apple = try #require(details(.avPlayer, mode: .ksPlayerDirect, picture: hd, bridge: true))
        #expect(apple.summary == "Apple's player · 1920 × 1080 px")
        #expect(apple.explanation?.contains("Apple's player") == true)
        #expect(apple.window == "1280 × 720 pt")
        #expect(apple.version == "2.0 (42)")
        #expect(apple.file == source.fileName)
        #expect(apple.fileSize == source.sizeString)
        let plain = try #require(details(.avPlayer))
        #expect(plain.summary == "Apple's player")
        #expect(plain.explanation == nil)
        #expect(plain.picture == nil)
    }

    @Test func directAndRecoveryRequireTheCurrentRoute() throws {
        let recovered = try #require(details(.ksPlayer, picture: hd))
        #expect(recovered.summary == "VPStudio Player fallback · 1920 × 1080 px")
        #expect(recovered.explanation?.contains("another version") == true)
        let direct = try #require(details(.ksPlayer, mode: .ksPlayerDirect))
        #expect(direct.engine == "VPStudio Player")
        #expect(direct.explanation?.contains("Playback settings") == true)
        let other = Fixtures.stream(url: "https://93.184.216.34/new")
        for mode in [PlayerPlaybackMode.apple, .ksPlayerDirect] {
            let stale = try #require(details(.ksPlayer, mode: mode, stream: other))
            #expect(stale.engine == "VPStudio Player")
            #expect(stale.explanation == nil)
        }
    }

    @Test func sameShapeSwitchUpdatesPictureWithoutResizing() throws {
        let owner = NSObject()
        let first = try #require(PlayerPlaybackPicture(owner: owner, size: ultra))
        let second = try #require(PlayerPlaybackPicture(owner: owner, size: hd))
        #expect(PlayerAspectRatioPolicy.presentationChange(hd, previous: ultra.width / ultra.height) == nil)
        #expect(first != second)
        #expect(first.size(for: owner) == ultra)
        #expect(second.size(for: owner) == hd)
        #expect(second.size(for: NSObject()) == nil)
        #expect(second.size(for: nil) == nil)
        #expect(second == PlayerPlaybackPicture(owner: owner, size: hd))
    }

    @Test func invalidMeasurementsNeverFallBackToAnAdvertisedResolution() {
        for v in [CGFloat.nan, .infinity, -.infinity, 0, -1, 0.4, .greatestFiniteMagnitude] {
            let invalid = CGSize(width: v, height: 2160)
            #expect(PlayerPlaybackPicture(owner: NSObject(), size: invalid) == nil)
            #expect(details(.avPlayer, picture: invalid)?.picture == nil)
        }
    }

    @Test func privateSourcesAndSuspiciousFileNamesStayOutOfAbout() {
        for scope in [PlaybackSessionScope.cloudTransfer, .serverHistory] {
            #expect(details(.avPlayer, scope: scope)?.file == nil)
        }
        var server = source
        server.isTrustedConfiguredServerURL = true
        #expect(details(.avPlayer, stream: server)?.file == nil)
        let withHeaders = source.withRequestHeaders(["Accept": "video/*"])
        #expect(withHeaders.requestHeaders != nil)
        #expect(details(.avPlayer, stream: withHeaders)?.file == nil)
        for value in ["../name.mkv", "https://example.com/video.mp4", "item?key=test.mp4", "folder\\name.mkv",
                      "bad%2Fname.mkv", "name\nfile.mp4", "Bearer abc.mp4", "a@b.mkv", "name\u{202e}a.mkv",
                      "token=test.mkv", "path#id.mkv", "not.media", String(repeating: "a", count: 32) + ".mkv"] {
            let item = Fixtures.stream(fileName: value, sizeBytes: 0)
            #expect(details(.avPlayer, stream: item)?.file == nil)
            #expect(details(.avPlayer, stream: item)?.fileSize == nil)
        }
    }

    // Render both states of the production disclosure without a player or a window.
    private struct PreviewDisclosure: DisclosureGroupStyle {
        let open: Bool
        func makeBody(configuration: Configuration) -> some View {
            VStack(alignment: .leading, spacing: 12) {
                configuration.label
                if open { configuration.content }
            }
        }
    }

    @Test func readoutWrapsAcrossWidthsAndTextSizes() throws {
        let cases: [(String, PlayerPlaybackDetails?, CGFloat, DynamicTypeSize, Bool)] = [
            ("native", details(.avPlayer, picture: hd, bridge: true), 436, .large, false),
            ("recovery", details(.ksPlayer, picture: ultra), 300, .large, false),
            ("direct", details(.ksPlayer, mode: .ksPlayerDirect, picture: ultra), 386, .accessibility5, false),
            ("room", details(.avPlayer, picture: hd), 436, .large, true)
        ]
        for (name, playback, width, textSize, room) in cases {
            let snapshot = try #require(playback)
            let info = PlayerMediaInformation(title: "The Last Train", episodeID: nil, episodeTitle: nil,
                details: nil, episode: nil, posterURL: nil, quality: "4K / HDR10 / HEVC", player: nil,
                warnings: [], notice: nil, playback: snapshot)
            var collapsedHeight: CGFloat = 0
            for open in [false, true] {
                let subject = PlayerMediaInformationView(information: info, isRoom: room).roomContent
                    .disclosureGroupStyle(PreviewDisclosure(open: open))
                    .padding(24).frame(width: width, alignment: .leading)
                    .background(VPColor.abyss).environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, textSize)
                let image = try #require(ImageRenderer(content: subject).uiImage)
                #expect(image.size.width == width)
                #expect(image.size.height > collapsedHeight)
                if !open { collapsedHeight = image.size.height }
                if let folder = ProcessInfo.processInfo.environment["VPSTUDIO_QUALITY_OUTPUT"] {
                    let file = name + (open ? "-open.png" : "-closed.png")
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: folder).appending(path: file))
                }
            }
        }
    }
}
#endif
