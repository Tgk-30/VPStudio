#if os(visionOS)
import Foundation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U67: at the largest text the answer to a wrong code came at the top of the page while the viewer was at its end.
/// The real page with stand-in answers; nothing contacts a server.
@MainActor
@Suite("The answer to a two-factor code is seen", .serialized, .timeLimit(.minutes(2)))
struct YAWFTwoFactorAnswerTests {
    private final class Answers {
        var codes: [String] = []
        var refuses = true
    }

    private func page(_ answers: Answers, phase: YAWFTwoFactorView.Phase, size: DynamicTypeSize) -> SwiftUIViewDiagnosticHost.LiveHost {
        func answer(_ code: String, refusal: YAWFTwoFactorError) throws {
            answers.codes.append(code)
            if answers.refuses { throw refusal }
        }
        let server = YAWFTwoFactorView.Server(
            status: { Issue.record("The page was opened on a later step"); throw YAWFTwoFactorError.notStarted },
            begin: { Issue.record("Nothing was started"); throw YAWFTwoFactorError.notStarted },
            confirm: { try answer($0, refusal: .invalidCode) },
            disable: { try answer($1, refusal: .incorrectPasswordOrCode) })
        return SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            YAWFTwoFactorView(standIn: server, initialPhase: phase, initialCode: "135791", initialPassword: "harbor light")
        }.environment(IsolatedAppState.make()).environment(\.dynamicTypeSize, size), width: 1_100, height: 780)
    }

    private func settingUp() throws -> YAWFTwoFactorView.Phase {
        .settingUp(try JSONDecoder().decode(YAWFTwoFactorEnrollment.self, from: Data(#"""
            {"secret":"JBSWY3DPEHPK3PXP","otpauthUrl":"otpauth://totp/YAWF:evening?secret=JBSWY3DPEHPK3PXP&issuer=YAWF"}
            """#.utf8)))
    }

    @Test(arguments: [DynamicTypeSize.large, .accessibility5], [false, true])
    func aRefusedCodeIsAnsweredWhereTheViewerIs(size: DynamicTypeSize, turningOff: Bool) async throws {
        let answers = Answers()
        let host = page(answers, phase: turningOff ? .on : try settingUp(), size: size)
        defer { host.close() }
        let button = turningOff ? "Turn Off" : "Turn On"
        let refusal: YAWFTwoFactorError = turningOff ? .incorrectPasswordOrCode : .invalidCode
        func frame(_ matches: (String) -> Bool) -> CGRect? {
            SwiftUIViewDiagnosticHost.elements(host.rootView).first { matches($0.accessibilityLabel ?? "") }?.accessibilityFrame
        }
        func answer() -> CGRect? { frame { $0.contains(refusal.localizedDescription) } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { frame { $0 == button } != nil }, "\(host.accessibleText())")
        #expect(answer() == nil)
        #expect(host.activate(button))
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(4)) { answer() != nil }, "\(host.accessibleText())")
        #expect(answers.codes == ["135791"])
        // The page moves for a quarter of a second.
        try await Task.sleep(for: .milliseconds(700))
        let window = UIAccessibility.convertToScreenCoordinates(host.rootView.bounds, in: host.rootView)
        let told = try #require(answer()), press = try #require(frame { $0 == button })
        let code = try #require(frame { $0 == "Six-digit code" })
        print("U67_ANSWER \(size) \(button) answer=\(told) button=\(press) window=\(window)")
        #expect(window.insetBy(dx: -1, dy: -1).contains(told), "the answer is out of view: \(told)")
        #expect(told.minY >= code.maxY - 1 && told.maxY <= press.minY + 1, "the answer is not between the code and the button")
    }

    /// A second try takes the old answer away: the page that follows has a code field too, and must not open with it.
    @Test func anAcceptedCodeLeavesNoRefusalBehind() async throws {
        let answers = Answers()
        let host = page(answers, phase: try settingUp(), size: .large)
        defer { host.close() }
        let refusal = try #require(YAWFTwoFactorError.invalidCode.errorDescription)
        func says(_ words: String) -> Bool { host.accessibleText().contains { $0.contains(words) } }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.activate("Turn On") }, "\(host.accessibleText())")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { says(refusal) }, "\(host.accessibleText())")
        answers.refuses = false
        #expect(host.activate("Turn On"))
        let done = await SwiftUIViewDiagnosticHost.waitUntil { says("Two-factor sign-in is on.") }
        #expect(done, "\(host.accessibleText())")
        #expect(!says(refusal), "\(host.accessibleText())")
    }
}
#endif
