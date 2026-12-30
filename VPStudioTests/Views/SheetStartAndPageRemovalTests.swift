#if os(visionOS)
import ObjectiveC
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// Calls back the moment UIKit has accepted a presentation, inside the call that asked for it.
/// Waiting for that moment from outside met it once in twelve tries (candidates 91 and 92): the
/// frame usually commits first.
@MainActor
enum PresentationAcceptance {
    static var accepted: ((_ presenting: UIViewController, _ presented: UIViewController) -> Void)?

    static func observing(_ body: () async throws -> Void) async throws {
        exchange()
        defer { accepted = nil; exchange() }
        try await body()
    }

    private static func exchange() {
        guard let own = class_getInstanceMethod(UIViewController.self, #selector(UIViewController.present(_:animated:completion:))),
              let test = class_getInstanceMethod(UIViewController.self, #selector(UIViewController.vpTestPresent(_:animated:completion:)))
        else { return }
        method_exchangeImplementations(own, test)
    }
}

extension UIViewController {
    @objc fileprivate func vpTestPresent(_ controller: UIViewController, animated: Bool, completion: (() -> Void)?) {
        // The two are exchanged: this is the system's own method.
        vpTestPresent(controller, animated: animated, completion: completion)
        PresentationAcceptance.accepted?(self, controller)
    }
}

/// Candidate 90's recheck ended in a system framework: "No source window", as a sheet's
/// transition began in a window the test had just taken apart. The question for the app is what
/// happens when the page that asked for a sheet goes away in that same gap, after UIKit has
/// accepted the presentation and before the frame commits: a player closing in the browser's
/// window, or a page popped, as its sheet is on its way up. The window stays in both. If this
/// can stop the app, this suite's process stops here and says so.
@MainActor
@Suite("A page leaving as its sheet starts", .serialized, .timeLimit(.minutes(3)))
struct SheetStartAndPageRemovalTests {
    @Observable final class Stage {
        var showsPage = true
        var showsSheet = false
        var path: [Int] = []
        var isLeaving = false
        /// Runs when SwiftUI takes the page's leaving into account.
        @ObservationIgnored var onLeaving: () -> Void = {}

        func leave() {
            isLeaving = true
            showsSheet = false
            showsPage = false
            path = []
        }
    }

    enum Way: String, CaseIterable { case replaced, popped }

    private struct Page: View {
        @Bindable var stage: Stage
        var body: some View {
            Text("Page").sheet(isPresented: $stage.showsSheet) { Text("Sheet") }
        }
    }

    private struct Root: View {
        @Bindable var stage: Stage
        let way: Way
        var body: some View {
            page.onChange(of: stage.isLeaving) { stage.onLeaving() }
        }

        @ViewBuilder private var page: some View {
            switch way {
            case .replaced:
                if stage.showsPage { Page(stage: stage) } else { Text("Home") }
            case .popped:
                NavigationStack(path: $stage.path) {
                    Text("Home").navigationDestination(for: Int.self) { _ in Page(stage: stage) }
                }
            }
        }
    }

    @Test(arguments: Way.allCases)
    func theAppSurvivesAPageThatLeavesBeforeItsSheetHasStarted(way: Way) async throws {
        var accepted = 0, left = 0
        try await PresentationAcceptance.observing {
            for round in 0..<6 {
                let stage = Stage()
                if way == .popped { stage.path = [1] }
                let host = SwiftUIViewDiagnosticHost.LiveHost(Root(stage: stage, way: way), width: 640, height: 600)
                defer { host.close() }
                try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Page") },
                             "\(way) \(round): the page never showed: \(host.accessibleText())")
                let root = try #require(host.rootView.window?.rootViewController)
                PresentationAcceptance.accepted = { presenting, presented in
                    PresentationAcceptance.accepted = nil
                    let isWaiting = { presenting.presentedViewController === presented && presented.viewIfLoaded?.window == nil }
                    if isWaiting() { accepted += 1 }
                    stage.onLeaving = { if isWaiting() { left += 1 } }
                    stage.leave()
                    host.rootView.setNeedsLayout()
                }
                stage.showsSheet = true
                try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { stage.isLeaving },
                             "\(way) \(round): the sheet was never asked for")
                let home = await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) {
                    host.accessibleText().contains("Home") && root.presentedViewController == nil
                }
                #expect(home, "\(way) \(round): after the page left: \(host.accessibleText()), presented \(String(describing: root.presentedViewController))")
            }
        }
        // Without these the test could pass by never meeting the gap at all.
        print("SHEET_GAP \(way) accepted \(accepted) of 6, page left before the sheet started \(left) of 6")
        #expect(accepted == 6, "\(way): the page was not told to leave between accepted and started")
        #expect(left > 0, "\(way): the sheet had always started by the time the page left, so nothing was checked")
    }
}
#endif
