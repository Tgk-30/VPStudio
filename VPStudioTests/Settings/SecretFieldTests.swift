#if os(visionOS)
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// U82: which hidden fields the system may offer to save. That the question itself stays away can only be seen in the app.
@MainActor
@Suite("Hidden fields that hold no password of the wearer's", .serialized, .timeLimit(.minutes(1)))
struct SecretFieldTests {
    private func hiddenFields(_ view: UIView) -> [UITextField] {
        ((view as? UITextField).map { $0.isSecureTextEntry ? [$0] : [] } ?? []) + view.subviews.flatMap { hiddenFields($0) }
    }

    @Test func anotherPersonsPasswordIsNotOffered() async throws {
        let directory = try YAWFServerAccounts(serverName: "Harbor", identity: .init(username: "qa_owner", displayName: "Owner",
            profileId: "profile_1", role: .owner), roster: nil)
        let host = SwiftUIViewDiagnosticHost.LiveHost(ScrollView {
            YAWFServerAccountForm(directory: directory, draft: .constant(.init(password: "fixture-only-0")), onReview: {}, onCancel: {})
        }, width: 760, height: 1_200)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil(timeout: .seconds(5)) { hiddenFields(host.rootView).count == 1 },
                     "\(host.accessibleText())")
        let field = try #require(hiddenFields(host.rootView).first)
        #expect(field.textContentType == .oneTimeCode, "\(String(describing: field.textContentType))")
        #expect(field.text == "fixture-only-0")
    }
}
#endif
