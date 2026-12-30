import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Player environment menu behaviour", .serialized)
struct PlayerEnvironmentMenuBehaviourTests {
    private func builtIn() -> [EnvironmentAsset] {
        [EnvironmentAsset(id: EnvironmentCatalogManager.bundledLakesideCabinID, name: "Lakeside Cabin", sourceType: .bundled,
                          assetPath: EnvironmentCatalogManager.bundledLakesideCabinAssetPath, thumbnailPath: nil, licenseName: nil,
                          sourceAttributionURL: nil, previewImagePath: nil, hdriYawOffset: nil, environmentTag: nil, isActive: false)]
    }

    private func imported() -> EnvironmentAsset {
        EnvironmentAsset(id: "qa-imported", name: "QA Imported Room", sourceType: .imported, assetPath: "/tmp/qa.usdz",
                         thumbnailPath: nil, licenseName: nil, sourceAttributionURL: nil, previewImagePath: nil,
                         hdriYawOffset: nil, environmentTag: nil, isActive: false)
    }

    private func openMenu(assets: [EnvironmentAsset], onSelect: @escaping (EnvironmentAsset) -> Void = { _ in },
                          onSelectCinema: @escaping () -> Void = {}, presented: Binding<Bool> = .constant(true))
        async -> (SwiftUIViewDiagnosticHost.LiveHost, [String]) {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            PlayerEnvironmentMenu(assets: assets, onSelectCinema: onSelectCinema, onSelect: onSelect, onDismiss: {},
                                  isPresented: presented)
                .environment(AppState(testHooks: .init())), width: 600, height: 800)
        await SwiftUIViewDiagnosticHost.waitUntil {
            let text = host.accessibleText() + host.presentedText()
            return (["Movie Window", "Cinema Environment", "Apple Environments"] + assets.map(\.name))
                .allSatisfy { label in text.contains { $0.hasPrefix(label) } }
        }
        return (host, host.accessibleText() + host.presentedText())
    }

    @Test func withNothingImportedTheBuiltInChoicesStillAppearInOrder() async throws {
        let (host, text) = await openMenu(assets: builtIn())
        defer { host.close() }
        let order = try ["Movie Window", "Cinema Environment", "Lakeside Cabin"].map { label in
            try #require(text.firstIndex { $0.hasPrefix(label) }, "\(label) missing from \(text)")
        }
        #expect(order == order.sorted(), "\(text)")
        #expect(text.contains { $0.hasPrefix("Apple Environments") }, "\(text)")
    }

    @Test func importedRoomsAreListedAlongsideBuiltInOnes() async {
        let (host, text) = await openMenu(assets: builtIn() + [imported()])
        defer { host.close() }
        #expect(text.contains { $0.hasPrefix("Lakeside Cabin") } && text.contains { $0.hasPrefix("QA Imported Room") }, "\(text)")
    }

    @Test func choosingARoomSelectsItAndClosesTheMenu() async {
        @MainActor final class Box { var chosen: String?; var presented = true }
        let box = Box()
        let binding = Binding(get: { box.presented }, set: { box.presented = $0 })
        let (host, _) = await openMenu(assets: builtIn() + [imported()], onSelect: { box.chosen = $0.id }, presented: binding)
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.activatePresented("QA Imported Room") }, "\(host.presentedText())")
        await SwiftUIViewDiagnosticHost.waitUntil { box.chosen != nil && !box.presented }
        #expect(box.chosen == "qa-imported")
        #expect(box.presented == false, "the menu closes before acting")
    }

    @Test func cinemaHasItsOwnAction() async {
        @MainActor final class Box { var cinema = 0 }
        let box = Box()
        let (host, _) = await openMenu(assets: builtIn(), onSelectCinema: { box.cinema += 1 })
        defer { host.close() }
        #expect(await SwiftUIViewDiagnosticHost.waitUntil { host.activatePresented("Cinema Environment") }, "\(host.presentedText())")
        await SwiftUIViewDiagnosticHost.waitUntil { box.cinema > 0 }
        #expect(box.cinema == 1)
    }
}
