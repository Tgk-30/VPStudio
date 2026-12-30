#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Names that must stay readable at the largest text size (acceptance session of candidate 97, U64 and U65).
@MainActor
@Suite("Names at the largest text", .serialized, .timeLimit(.minutes(2)))
struct LargestTextNamesTests {
    /// "Paused" stood 23 points high beside "Download Storage" at 41. At the standard size nothing may move.
    @Test func theDownloadsHeadingsGrowWithTheText() async throws {
        let standard = try await headingHeight(.large), largest = try await headingHeight(.accessibility5)
        print("U64_HEADING standard=\(standard) largest=\(largest)")
        #expect(abs(standard - UIFont.systemFont(ofSize: 19, weight: .bold).lineHeight) <= 1, "the standard size moved: \(standard)")
        #expect(largest > standard * 1.4, "the heading does not grow: \(standard) to \(largest)")
    }

    private func headingHeight(_ size: DynamicTypeSize) async throws -> CGFloat {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("download-headings-\(UUID())", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let database = try DatabaseManager(inMemoryNamed: "download-headings-\(UUID().uuidString)")
        try await database.migrate()
        try await database.saveDownloadTask(DownloadTask(id: "paused-copy", mediaId: "movie-tmdb-713", fileName: "Harbor.mp4",
            status: .paused, progress: 0.5, bytesWritten: 10, totalBytes: 20, destinationPath: nil,
            mediaTitle: "Harbor", mediaType: "movie"))
        let manager = DownloadManager(database: database, downloadsDirectory: root, performer: { _, _, _ in
            Issue.record("Looking at the page must not start a transfer")
            throw CancellationError()
        }, resumePersistedDownloadsOnInit: false)
        let app = IsolatedAppState.make(database: database, downloadManager: manager)
        let model = DownloadsViewModel(appState: app, downloadManager: manager)
        await model.load()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            DownloadsView(viewModel: model, disablesAutomaticTasks: true)
        }.environment(app).environment(\.dynamicTypeSize, size), width: 1_100, height: 1_600)
        defer { host.close() }
        func heading() -> NSObject? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first {
                $0.accessibilityLabel == "Paused" && $0.accessibilityTraits.contains(.header)
            }
        }
        if await !SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(2), { heading() != nil }) { host.activate("Manage") }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { (heading()?.accessibilityFrame.height ?? 0) > 0 }
        try #require(shown, "\(host.accessibleText())")
        return try #require(heading()).accessibilityFrame.height
    }

    /// A field that is filled in keeps its name: for VoiceOver on the field itself, for the eye above it.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func aFilledFieldKeepsItsName(_ size: DynamicTypeSize) async throws {
        func field(named: Bool) -> some View {
            let control = TextField("", text: .constant("135791")).vpSettingsFieldSurface()
            return VStack(alignment: .leading) {
                if named { VPSettingsField("Six-digit code") { control } } else { control }
            }.environment(\.dynamicTypeSize, size)
        }
        func height(named: Bool) -> CGFloat {
            UIHostingController(rootView: field(named: named)).sizeThatFits(in: CGSize(width: 600, height: 2_000)).height
        }
        let name = UIHostingController(rootView: Text("Six-digit code").font(VPFont.rowTitle).environment(\.dynamicTypeSize, size))
            .sizeThatFits(in: CGSize(width: 600, height: 2_000)).height
        let added = height(named: true) - height(named: false)
        #expect(added >= name, "\(size): no room for the name, added \(added), the name is \(name) high")
        let host = SwiftUIViewDiagnosticHost.LiveHost(field(named: true), width: 640, height: 400)
        defer { host.close() }
        let labelled = await SwiftUIViewDiagnosticHost.waitUntil {
            SwiftUIViewDiagnosticHost.elements(host.rootView).contains {
                $0.accessibilityLabel == "Six-digit code" && $0.accessibilityValue == "135791"
            }
        }
        #expect(labelled, "\(size): \(host.accessibleText())")
        #expect(named("Six-digit code", in: host) == 1, "the name above is read out as well")
    }

    /// The real section of Two-Factor Sign-In, filled in: both names stand once, and Turn Off can be pressed.
    @Test(arguments: [DynamicTypeSize.large, .accessibility5])
    func twoFactorKeepsBothNamesWhenFilledIn(_ size: DynamicTypeSize) async throws {
        var turnedOff = 0
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            YAWFTwoFactorOnSection(password: .constant("harbor light"), code: .constant("135791"), isWorking: false) { turnedOff += 1 }
                .environment(\.dynamicTypeSize, size), width: 900, height: 1_400)
        defer { host.close() }
        let shown = await SwiftUIViewDiagnosticHost.waitUntil { named("Six-digit code", in: host) > 0 }
        #expect(shown, "\(size): \(host.accessibleText())")
        #expect(named("Six-digit code", in: host) == 1)
        // Read from the text field itself: lists of elements can leave out a password field that is filled in.
        let secure = fields(host.rootView).filter(\.isSecureTextEntry)
        #expect(secure.map(\.accessibilityLabel) == ["Account password"], "\(size)")
        // A placeholder would be read as the value of an empty field, and the name heard twice.
        #expect(fields(host.rootView).allSatisfy { ($0.placeholder ?? "").isEmpty }, "\(size)")
        #expect(host.activate("Turn Off"))
        #expect(turnedOff == 1)
    }

    private func named(_ name: String, in host: SwiftUIViewDiagnosticHost.LiveHost) -> Int {
        SwiftUIViewDiagnosticHost.elements(host.rootView).filter { $0.accessibilityLabel == name }.count
    }

    private func fields(_ view: UIView) -> [UITextField] {
        ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap { fields($0) }
    }
}
#endif
