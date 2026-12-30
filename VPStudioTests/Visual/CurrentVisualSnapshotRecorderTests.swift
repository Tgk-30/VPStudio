import Foundation
import SwiftUI
import Testing
@testable import VPStudio

#if os(macOS)
import AppKit

@MainActor
@Suite("Current Visual Snapshot Recorder", .serialized)
struct CurrentVisualSnapshotRecorderTests {
    private struct SnapshotCase {
        let fileName: String
        let label: String
        let width: CGFloat
        let height: CGFloat
        let settleDuration: TimeInterval
        let minimumSampledColorCount: Int
        let makeView: @MainActor () -> AnyView

        init(
            fileName: String,
            label: String,
            width: CGFloat,
            height: CGFloat,
            settleDuration: TimeInterval,
            minimumSampledColorCount: Int = 7,
            makeView: @escaping @MainActor () -> AnyView
        ) {
            self.fileName = fileName
            self.label = label
            self.width = width
            self.height = height
            self.settleDuration = settleDuration
            self.minimumSampledColorCount = minimumSampledColorCount
            self.makeView = makeView
        }
    }

    private struct PNGInspection {
        let byteCount: Int
        let pixelWidth: Int
        let pixelHeight: Int
        let sampledColorCount: Int
    }

    private enum RecorderError: LocalizedError {
        case invalidPNG(URL)

        var errorDescription: String? {
            switch self {
            case let .invalidPNG(url):
                return "The visual snapshot is not a readable PNG: \(url.path)"
            }
        }
    }

    /// Opt in with an absolute directory so routine unit-test runs never mutate visual artifacts:
    ///
    /// `VPSTUDIO_VISUAL_SNAPSHOT_DIR=/absolute/output swift test --filter CurrentVisualSnapshotRecorderTests`
    @Test("records the deterministic current-state visual matrix when opted in")
    func recordsCurrentVisualMatrixWhenOptedIn() throws {
        guard let outputDirectory = requestedOutputDirectory() else { return }

        let scale: CGFloat = 2
        let cases = snapshotCases()
        var manifest = [
            "# VPStudio deterministic macOS-host visual matrix",
            "",
            "Generated from current production SwiftUI surfaces through deterministic QA fixtures.",
            "Canvas scale: \(Int(scale))x.",
            "",
            "## Captures",
            "",
        ]

        for snapshotCase in cases {
            let outputURL = outputDirectory.appendingPathComponent(snapshotCase.fileName)
            try SwiftUIViewDiagnosticHost.snapshot(
                snapshotCase.makeView(),
                to: outputURL,
                width: snapshotCase.width,
                height: snapshotCase.height,
                scale: scale,
                settleDuration: snapshotCase.settleDuration
            )

            let inspection = try inspectPNG(
                at: outputURL,
                expectedPixelWidth: Int((snapshotCase.width * scale).rounded()),
                expectedPixelHeight: Int((snapshotCase.height * scale).rounded())
            )
            #expect(inspection.byteCount > 4_096, "\(snapshotCase.label) should not encode as a trivial/blank PNG")
            #expect(
                inspection.sampledColorCount >= snapshotCase.minimumSampledColorCount,
                "\(snapshotCase.label) should contain visible pixel variation appropriate to that state"
            )

            manifest.append(
                "- `\(snapshotCase.fileName)` — \(snapshotCase.label); "
                    + "\(inspection.pixelWidth)x\(inspection.pixelHeight) px; "
                    + "\(inspection.byteCount) bytes; \(inspection.sampledColorCount) sampled colors."
            )
        }

        manifest.append(contentsOf: [
            "",
            "## Host-only evidence limits",
            "",
            "- `13-environments-tab-macos-unavailable.png` records the production macOS availability state, not the visionOS environment-card grid.",
            "- `14-environment-picker-macos-unavailable.png` records the production macOS availability state, not the visionOS picker sheet.",
            "- Player environment-menu rows and Apple Environment expansion are compiled only for visionOS and cannot be pixel-rendered by this AppKit harness.",
            "- The player capture proves the shared production chrome layout only; decoded video and visionOS window expansion still require runtime evidence.",
            "",
        ])

        try FileManager.default.createDirectory(at: outputDirectory, withIntermediateDirectories: true)
        try manifest.joined(separator: "\n").write(
            to: outputDirectory.appendingPathComponent("manifest.md"),
            atomically: true,
            encoding: .utf8
        )
    }

    private func snapshotCases() -> [SnapshotCase] {
        [
            SnapshotCase(
                fileName: "01-main-bottom-tabs-settings.png",
                label: "Main window with selected Settings bottom tab and badges",
                width: 980,
                height: 820,
                settleDuration: 0.8,
                makeView: { mainBottomTabsView() }
            ),
            seededScreenCase(
                fileName: "02-discover.png",
                label: "Seeded Discover hero and media rows",
                screen: .discover,
                settleDuration: 1.5
            ),
            seededScreenCase(
                fileName: "03-search-results.png",
                label: "Seeded Search filters and matching results",
                screen: .searchResults,
                settleDuration: 1.2
            ),
            seededScreenCase(
                fileName: "04-library-populated.png",
                label: "Populated Library watchlist",
                screen: .library,
                settleDuration: 1.2
            ),
            SnapshotCase(
                fileName: "05-library-empty.png",
                label: "Empty Library watchlist",
                width: 980,
                height: 820,
                settleDuration: 0.8,
                makeView: { emptyLibraryView() }
            ),
            seededScreenCase(
                fileName: "06-downloads.png",
                label: "Downloading, resolving, and completed Downloads groups",
                screen: .downloads,
                settleDuration: 1.0
            ),
            seededScreenCase(
                fileName: "07-detail-movie.png",
                label: "Seeded movie Detail hero, metadata, and stream section",
                screen: .detailMovie,
                width: 1_100,
                settleDuration: 1.5
            ),
            seededScreenCase(
                fileName: "08-detail-series.png",
                label: "Seeded series Detail hero, season picker, and episodes",
                screen: .detailSeries,
                width: 1_100,
                settleDuration: 1.5
            ),
            seededScreenCase(
                fileName: "09-player-chrome.png",
                label: "Seeded production Player chrome and transport dock",
                screen: .player,
                width: 1_180,
                height: 720,
                settleDuration: 1.0
            ),
            seededScreenCase(
                fileName: "10-settings.png",
                label: "Settings category root",
                screen: .settings,
                width: 820,
                height: 900,
                settleDuration: 0.8
            ),
            seededScreenCase(
                fileName: "11-metadata-settings.png",
                label: "OMDb-first Metadata Settings",
                screen: .metadataSettings,
                width: 820,
                height: 900,
                settleDuration: 0.8
            ),
            seededScreenCase(
                fileName: "12-environment-settings.png",
                label: "Environment Settings with deterministic assets",
                screen: .environmentSettings,
                width: 820,
                height: 900,
                settleDuration: 0.8
            ),
            seededScreenCase(
                fileName: "13-environments-tab-macos-unavailable.png",
                label: "Production macOS availability state for the visionOS Environments tab",
                screen: .environmentsTab,
                settleDuration: 0.6,
                minimumSampledColorCount: 2
            ),
            seededScreenCase(
                fileName: "14-environment-picker-macos-unavailable.png",
                label: "Production macOS availability state for the visionOS environment picker",
                screen: .environmentPicker,
                settleDuration: 0.6,
                minimumSampledColorCount: 2
            ),
        ]
    }

    private func seededScreenCase(
        fileName: String,
        label: String,
        screen: TestScreen,
        width: CGFloat = 980,
        height: CGFloat = 820,
        settleDuration: TimeInterval,
        minimumSampledColorCount: Int = 7
    ) -> SnapshotCase {
        SnapshotCase(
            fileName: fileName,
            label: label,
            width: width,
            height: height,
            settleDuration: settleDuration,
            minimumSampledColorCount: minimumSampledColorCount,
            makeView: { seededScreenView(screen: screen, width: width, height: height) }
        )
    }

    private func seededScreenView(
        screen: TestScreen,
        width: CGFloat,
        height: CGFloat
    ) -> AnyView {
        let appState = AppState(testHooks: .init())
        appState.isBootstrapping = false
        return visualCanvas(
            TestScreenSheet(screen: screen)
                .environment(appState),
            width: width,
            height: height
        )
    }

    private func mainBottomTabsView() -> AnyView {
        let appState = AppState(testHooks: .init())
        appState.isBootstrapping = false
        appState.selectedTab = .settings
        appState.navigationLayout = .bottomTabBar
        return visualCanvas(
            ContentView(
                initialActiveDownloadCount: 3,
                initialSettingsWarningCount: 2,
                disablesAutomaticTasks: true
            )
            .environment(appState),
            width: 980,
            height: 820
        )
    }

    private func emptyLibraryView() -> AnyView {
        let appState = AppState(testHooks: .init())
        appState.isBootstrapping = false
        return visualCanvas(
            NavigationStack {
                LibraryView(
                    initialSelectedList: LibraryPreviewSeed.listType,
                    initialEntries: [],
                    initialFolders: LibraryPreviewSeed.folders,
                    initialMediaItems: [:],
                    initialIsLoadingSelection: false,
                    disablesAutomaticTasks: true
                )
            }
            .environment(appState),
            width: 980,
            height: 820
        )
    }

    private func visualCanvas<Content: View>(
        _ content: Content,
        width: CGFloat,
        height: CGFloat
    ) -> AnyView {
        AnyView(
            ZStack {
                Color.black
                content
            }
            .frame(width: width, height: height)
            .preferredColorScheme(.dark)
            .environment(\.locale, Locale(identifier: "en_US_POSIX"))
            .transaction { transaction in
                transaction.animation = nil
                transaction.disablesAnimations = true
            }
        )
    }

    private func requestedOutputDirectory() -> URL? {
        guard let rawPath = ProcessInfo.processInfo.environment["VPSTUDIO_VISUAL_SNAPSHOT_DIR"]?
            .trimmingCharacters(in: .whitespacesAndNewlines),
            !rawPath.isEmpty else {
            return nil
        }
        return URL(fileURLWithPath: rawPath, isDirectory: true).standardizedFileURL
    }

    private func inspectPNG(
        at url: URL,
        expectedPixelWidth: Int,
        expectedPixelHeight: Int
    ) throws -> PNGInspection {
        let data = try Data(contentsOf: url)
        guard let bitmap = NSBitmapImageRep(data: data) else {
            throw RecorderError.invalidPNG(url)
        }

        #expect(bitmap.pixelsWide == expectedPixelWidth, "\(url.lastPathComponent) should use the requested pixel width")
        #expect(bitmap.pixelsHigh == expectedPixelHeight, "\(url.lastPathComponent) should use the requested pixel height")

        var sampledColors = Set<UInt32>()
        let columnCount = 31
        let rowCount = 23
        for column in 0..<columnCount {
            let x = min(
                bitmap.pixelsWide - 1,
                max(0, Int(Double(column) / Double(columnCount - 1) * Double(bitmap.pixelsWide - 1)))
            )
            for row in 0..<rowCount {
                let y = min(
                    bitmap.pixelsHigh - 1,
                    max(0, Int(Double(row) / Double(rowCount - 1) * Double(bitmap.pixelsHigh - 1)))
                )
                guard let color = bitmap.colorAt(x: x, y: y)?.usingColorSpace(.sRGB) else { continue }
                let red = UInt32((color.redComponent * 31).rounded())
                let green = UInt32((color.greenComponent * 31).rounded())
                let blue = UInt32((color.blueComponent * 31).rounded())
                let alpha = UInt32((color.alphaComponent * 31).rounded())
                sampledColors.insert((red << 15) | (green << 10) | (blue << 5) | alpha)
            }
        }

        return PNGInspection(
            byteCount: data.count,
            pixelWidth: bitmap.pixelsWide,
            pixelHeight: bitmap.pixelsHigh,
            sampledColorCount: sampledColors.count
        )
    }
}
#endif
