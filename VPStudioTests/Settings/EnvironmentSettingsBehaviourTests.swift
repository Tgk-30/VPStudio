import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Environment settings behaviour", .serialized)
struct EnvironmentSettingsBehaviourTests {
    static func imported(_ id: String, _ name: String) -> EnvironmentAsset {
        EnvironmentAsset(id: id, name: name, sourceType: .imported, assetPath: "/tmp/\(id).usdz", thumbnailPath: nil,
                         licenseName: nil, sourceAttributionURL: nil, previewImagePath: nil, hdriYawOffset: nil,
                         environmentTag: nil, isActive: false)
    }

    private func shown(_ assets: [EnvironmentAsset]) -> [String] {
        SwiftUIViewDiagnosticHost.accessibleText(
            NavigationStack { EnvironmentSettingsView(initialAssets: assets, disablesAutomaticTasks: true) }
                .environment(AppState(secretStore: TestSecretStore(), testHooks: .init())), height: 3_200)
    }

    private func index(_ text: [String], _ label: String) -> Int? { text.firstIndex(of: label) }

    @Test func sectionsAppearInTheOrderPeopleDecideIn() throws {
        let text = shown([])
        let order = try ["Apple Environments", "Start Playback In", "VPStudio Environments", "Imported Environments"]
            .map { label in try #require(index(text, label), "\(label) missing from \(text)") }
        #expect(order == order.sorted(), "\(text)")
    }

    @Test func playbackStartChoicesAndAppleGuidanceAreOffered() {
        let text = shown([])
        for choice in ["Movie Window", "VPStudio Cinema", "Saved Room", "Smart Room"] {
            #expect(text.contains(choice), "\(choice) missing from \(text)")
        }
        #expect(text.contains { $0.contains("For Apple Environments, use Expand in Apple's player.") })
    }

    @Test func anImportedRoomCanBeSelectedAndManaged() {
        let text = shown([Self.imported("qa-room", "QA Imported Room")])
        #expect(text.contains("QA Imported Room"))
        #expect(text.contains("Select QA Imported Room"))
        #expect(text.contains("More actions for QA Imported Room"))
        #expect(!text.contains { $0.contains("No imported environments yet") })
    }

    @Test func withNothingImportedThePageSaysSoAndOffersImport() {
        let text = shown([])
        #expect(text.contains { $0.contains("No imported environments yet") }, "\(text)")
        #expect(text.contains("Import Environment"), "\(text)")
        #expect(!text.contains { $0.hasPrefix("Select ") && $0 != "Select" }, "\(text)")
    }

    @Test func importCopyNamesEveryFormatTheCatalogAccepts() {
        let text = shown([])
        let list = EnvironmentImportValidationPolicy.supportedExtensionDisplayList
        #expect(text.contains { $0.contains(list) }, "\(text)")
        for ext in EnvironmentImportValidationPolicy.supportedExtensionOrder {
            #expect(list.contains(".\(ext)"), "\(ext) is accepted but not named")
        }
    }

    @Test func aFailedPlaybackStartSaveIsShownAndRetriesTheSameChoice() async {
        final class Retry { var start: EnvironmentPlaybackStart? }
        let retry = Retry()
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            EnvironmentPlaybackStartPanel(confirmed: nil, pending: nil, failure: .save(.cinema), isLoading: false,
                                          onSelect: { retry.start = $0 }, onReload: {}), height: 1_200)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(300))
        let text = host.accessibleText()
        #expect(text.contains { $0.contains("Couldn’t save VPStudio Cinema") }, "\(text)")
        host.activate("Retry Save")
        try? await Task.sleep(for: .milliseconds(300))
        #expect(retry.start == .cinema)
    }

    @Test func deleteControlsMeetTheMinimumTapTarget() {
        #expect(EnvironmentSettingsLayoutPolicy.deleteActionButtonSize >= VPSpace.minTapTarget)
        #expect(EnvironmentSettingsLayoutPolicy.deleteActionButtonSize > EnvironmentSettingsLayoutPolicy.deleteActionVisualSize)
        #expect((40...44).contains(EnvironmentSettingsLayoutPolicy.deleteActionVisualSize))
    }

    @Test func providerErrorsAreRedactedBeforeTheyAreShown() {
        struct SecretBearing: LocalizedError {
            var errorDescription: String? {
                "Environment import failed for https://assets.example.com/skybox.zip?token=environment-token-1234567890 clientSecret=environment-client-secret-1234567890"
            }
        }
        let shown = EnvironmentSettingsErrorPresentationPolicy.displayMessage(for: SecretBearing())
        // Batch 53: hidden values are left out of the sentence, not shown as "REDACTED".
        #expect(!shown.contains("REDACTED") && shown.hasPrefix("Environment import failed"))
        #expect(!shown.contains("environment-token-1234567890"))
        #expect(!shown.contains("environment-client-secret-1234567890"))
    }
}

/// With Reduce Transparency on, environment rows are drawn solid so text
/// stays legible over any room; otherwise they are translucent glass.
@MainActor
@Suite("Environment row legibility")
struct EnvironmentRowLegibilityTests {
    private func centreAlpha(reduceTransparency: Bool) throws -> CGFloat {
        let view = VPEnvironmentListRowBackground(reduceTransparencyOverride: reduceTransparency)
            .frame(width: 80, height: 40)
        let renderer = ImageRenderer(content: view)
        renderer.scale = 1
        let image = try #require(renderer.cgImage)
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                                             space: CGColorSpaceCreateDeviceRGB(),
                                             bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
        context.draw(image, in: CGRect(x: -40, y: -20, width: 80, height: 40))
        let pixel = try #require(context.data?.assumingMemoryBound(to: UInt8.self))
        return CGFloat(pixel[3]) / 255
    }

    @Test func rowsAreSolidWithReduceTransparencyAndTranslucentOtherwise() throws {
        #expect(try centreAlpha(reduceTransparency: true) > 0.98)
        #expect(try centreAlpha(reduceTransparency: false) < 0.6)
    }
}
