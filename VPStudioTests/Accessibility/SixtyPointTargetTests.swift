#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U31: the controls the walk of candidate 91 found under 60 pt, each mounted in its own surface and
/// measured. The title page's Back and Share are measured in TitlePageBarElementTests, the close
/// button of a dock panel in DockMenuPlacementTests.
@MainActor
@Suite("Sixty point targets", .serialized)
struct SixtyPointTargetTests {
    private func measure(_ labels: [String], in view: some View, width: CGFloat = 760, height: CGFloat = 700,
                         size: DynamicTypeSize = .large, surface: String) async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(view.environment(\.dynamicTypeSize, size)
            .environment(\.colorScheme, .dark), width: width, height: height)
        defer { host.close() }
        func frames(_ label: String) -> [CGRect] {
            SwiftUIViewDiagnosticHost.elements(host.rootView).filter {
                $0.accessibilityLabel?.hasPrefix(label) == true
                    && ($0.accessibilityTraits.contains(.button) || $0.accessibilityTraits.contains(.adjustable)
                        || $0.accessibilityTraits.contains(.toggleButton))
            }.map(\.accessibilityFrame)
        }
        for label in labels {
            _ = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { !frames(label).isEmpty }
            let found = frames(label)
            print("QA_TARGET \(surface) \(size) \(label) \(found)")
            // The bar's own element and the button inside it can both be listed. What the eyes can
            // press is the largest; the smaller must not be all there is.
            #expect(found.contains { $0.width >= VPSpace.minTapTarget - 0.5 && $0.height >= VPSpace.minTapTarget - 0.5 },
                    "\(surface), \(size): \(label) is \(found); on screen: \(host.accessibleText())")
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [DynamicTypeSize.large, .accessibility5])
    func theSourcesSheetsBar(size: DynamicTypeSize) async throws {
        try await measure(["Done", "Search Again"], in: DetailSourcesPanel(title: "Fixture Film", isSearching: false,
            isPlayerOpening: false, canRefresh: true, onRefresh: {}, onClose: {}) {
                ThreeDVersionToggle(isOn: false, count: 0, isSearching: false) { _ in }
            }, size: size, surface: "Sources")
    }

    @Test(.timeLimit(.minutes(1)), arguments: [DynamicTypeSize.large, .accessibility5])
    func theSourcesSheetsRows(size: DynamicTypeSize) async throws {
        try await measure(["Watch in 3D", "Error Details"], in: VStack {
            ThreeDVersionToggle(isOn: false, count: 0, isSearching: false) { _ in }
            DetailSourceSearchFailureCard(error: .network(.offline), isRetryDisabled: false, onRetry: {})
        }.padding(), height: 1_400, size: size, surface: "Sources rows")
    }

    @Test(.timeLimit(.minutes(1))) func theSynopsisMore() async throws {
        let long = String(repeating: "A long synopsis sentence that keeps going across the page. ", count: 12)
        try await measure(["More"], in: DetailSynopsis(text: long, lineLimit: 3).frame(width: 420), surface: "Synopsis")
    }

    @Test(.timeLimit(.minutes(1))) func theDocksVolume() async throws {
        try await measure(["Volume"], in: PlayerDockVolumeSlider(volume: .constant(0.5), sourceRevision: UUID(),
            onEditingChanged: { _, _ in }), surface: "Dock")
    }

    /// A word, a symbol and a menu with the shared style, in a real bar: the Viewing sheet, Playback
    /// Sources, Chapters and Jump to Time have no other bar buttons than these three kinds.
    @Test(.timeLimit(.minutes(1)), arguments: [DynamicTypeSize.large, .accessibility5])
    func theSharedBarButtons(size: DynamicTypeSize) async throws {
        try await measure(["Finish", "Close Menu", "Choices"], in: NavigationStack {
            Color.clear.navigationTitle("Viewing").toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Finish") {}.buttonStyle(VPBarButtonStyle(isText: true)) }
                ToolbarItem(placement: .primaryAction) {
                    Menu { Button("One") {} } label: { Label("Choices", systemImage: "ellipsis") }
                        .menuStyle(.button).buttonStyle(VPBarButtonStyle())
                }
                ToolbarItem(placement: .primaryAction) {
                    Button {} label: { Label("Close Menu", systemImage: "xmark") }.buttonStyle(VPBarButtonStyle())
                }
            }
        }, size: size, surface: "Bar")
    }

    enum Sheet: CaseIterable { case stats, export, filters, shortcuts, failure, server }

    /// Done, Cancel and Apply on sheets the walk of 91 did not open, each with its own view.
    @Test(.timeLimit(.minutes(3)), arguments: Sheet.allCases, [DynamicTypeSize.large, .accessibility5])
    func theSheetsDoneAndCancel(sheet: Sheet, size: DynamicTypeSize) async throws {
        switch sheet {
        case .stats:
            struct Unavailable: Error {}
            try await measure(["Done"], in: LibraryViewingStatsSheet { throw Unavailable() }, size: size, surface: "Viewing Stats")
        case .export:
            try await measure(["Done"], in: LibraryCSVExportSheet().environment(IsolatedAppState.make()), size: size, surface: "Export")
        case .filters:
            try await measure(["Cancel", "Apply"], in: ExploreFilterSheet(sortOption: .constant(.popularityDesc),
                selectedYear: .constant(nil), selectedYearRangePreset: .constant(nil), selectedLanguages: .constant(["en-US"]),
                genres: [Genre(id: 28, name: "Action")], selectedGenre: .constant(nil), selectedMinimumRating: .constant(nil),
                displayedSortOptions: [.popularityDesc, .ratingDesc], onApply: {}), size: size, surface: "Filters")
        case .shortcuts:
            try await measure(["Done"], in: PlayerKeyboardHelpView(configuration: PlayerKeyboardConfiguration()),
                size: size, surface: "Keyboard Shortcuts")
        case .failure:
            try await measure(["Done"], in: PlayerFailureDetailsView(content: .init(title: "Could not play", summary: nil, reason: nil)),
                size: size, surface: "Failure details")
        case .server:
            let database = try DatabaseManager(inMemoryNamed: UUID().uuidString)
            try await database.migrate()
            let browser = SourceBrowser(store: MediaSourceStore(database: database, secrets: TestSecretStore()))
            try await measure(["Cancel", "Connect"], in: SourceServerForm(browser: browser, source: nil) { _ in },
                size: size, surface: "Add Server")
        }
    }

    @Test(.timeLimit(.minutes(1)), arguments: [DynamicTypeSize.large, .accessibility5])
    func theNoticesWithACancel(size: DynamicTypeSize) async throws {
        try await measure(["Cancel"], in: RoomSwitchNotice(loading: true) {}, size: size, surface: "Room opening")
        try await measure(["OK"], in: RoomSwitchNotice(loading: false) {}, size: size, surface: "Room failed")
        try await measure(["Cancel expansion"], in: PlayerTransientFeedbackBanner(message: "Opening the room", onCancel: {}),
            size: size, surface: "Banner")
    }

    @Test(.timeLimit(.minutes(1))) func theRoomsScreenSliders() async throws {
        let domain = "sixty-room-\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        let picture = PlayerPicturePresentation(defaults: defaults)
        picture.screen.activate(try #require(RoomScreenPreferences.Room(type: .hdriSkybox, assetID: "sky")))
        try await measure(["Size", "Distance", "Height", "Tilt", "Curve"], in: RoomScreenControls(picture: picture)
            .frame(width: 440), surface: "Room")
    }

    /// A drag in the slider's wider band: as far as the hand moves, on whole steps, inside the range.
    @Test func aDragInTheBandMovesTheValueWithTheHand() {
        func value(_ start: Float, _ distance: CGFloat, width: CGFloat = 400) -> Float {
            VPTargetSlider.value(from: start, distance: distance, width: width, range: -50...150, step: 1)
        }
        #expect(value(0, 0) == 0)
        #expect(value(0, 100) == 50)
        #expect(value(0, -40) == -20)
        #expect(value(0, 3) == 2, "1.5 rounds to a whole step")
        #expect(value(140, 400) == 150 && value(-40, -400) == -50)
        #expect(value(7, 20, width: 0) == 7 && value(7, .nan) == 7)
    }
}
#endif
