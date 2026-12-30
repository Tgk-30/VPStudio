import SwiftUI
import Testing
@testable import VPStudio

/// B6: Cast uses the same heading as other rows (title, no icon) and a quiet
/// trailing "See All ›" link that opens the searchable list and closes it again.
@MainActor
@Suite("Cast heading", .serialized)
struct CastHeadingTests {
    private let members = (1...6).map {
        TitleCastMember(id: $0, name: "Actor \($0)", character: "Role \($0)", profilePath: nil)
    }

    @Test func seeAllOpensTheListAndShowLessClosesIt() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(TitleCastRail(members: members), width: 1_100, height: 700)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Cast") },
                     "\(host.accessibleText())")
        let text = host.accessibleText()
        #expect(!text.contains { $0.hasPrefix("View All") }, "\(text)")
        #expect(host.activate("See all 6 cast members"), "\(text)")
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains("Name or character") }
        }, "\(host.accessibleText())")
        #expect(host.activate("Show less cast"), "\(host.accessibleText())")
        #expect(await SwiftUIViewDiagnosticHost.waitUntil {
            !host.accessibleText().contains { $0.contains("Name or character") }
        }, "\(host.accessibleText())")
    }

    @Test func threeOrFewerMembersHaveNoLink() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(TitleCastRail(members: Array(members.prefix(3))), width: 1_100, height: 700)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil { host.accessibleText().contains("Cast") })
        #expect(!host.accessibleText().contains { $0.hasPrefix("See all") }, "\(host.accessibleText())")
    }
}

/// B11: rail cast cards are the same height whatever the role's length.
@MainActor
@Suite("Cast card heights")
struct CastCardHeightTests {
    /// The card's laid-out height (no rendering: on candidate 45 an image render
    /// of the card with no role came back empty and threw).
    private func height(_ character: String?) -> CGFloat {
        let card = TitleCastCard(person: TitleCastMember(id: 1, name: "Actor", character: character, profilePath: nil),
                                 horizontal: false, onSelect: nil)
        let host = UIHostingController(rootView: card.environment(\.colorScheme, .dark))
        return host.sizeThatFits(in: CGSize(width: 128, height: CGFloat.greatestFiniteMagnitude)).height.rounded()
    }

    /// Live (candidate 44): "Zendaya", an empty line, then "MJ". The role
    /// follows a one-line name directly and the block keeps its full height.
    /// Measured from the name and role elements' frames (candidate 46: a pixel
    /// scan of the rendered card missed the role and could not see the gap).
    @Test func theRoleFollowsAOneLineNameDirectly() async throws {
        let host = SwiftUIViewDiagnosticHost.LiveHost(
            TitleCastCardText(name: "Zendaya", character: "MJ").frame(width: 128).environment(\.colorScheme, .dark),
            width: 200, height: 300)
        defer { host.close() }
        try #require(await SwiftUIViewDiagnosticHost.waitUntil {
            let labels = SwiftUIViewDiagnosticHost.elements(host.rootView).compactMap(\.accessibilityLabel)
            return labels.contains("Zendaya") && labels.contains("MJ")
        }, "\(host.accessibleText())")
        let elements = SwiftUIViewDiagnosticHost.elements(host.rootView)
        let name = try #require(elements.first { $0.accessibilityLabel == "Zendaya" }?.accessibilityFrame)
        let role = try #require(elements.first { $0.accessibilityLabel == "MJ" }?.accessibilityFrame)
        #expect(role.minY - name.maxY <= 6, "name \(name), role \(role)")
        // The block is still sized for two name lines and two role lines.
        let one = UIHostingController(rootView: TitleCastCardText(name: "Zendaya", character: "MJ"))
            .sizeThatFits(in: CGSize(width: 128, height: CGFloat.greatestFiniteMagnitude)).height
        let two = UIHostingController(rootView: TitleCastCardText(name: "A Much Longer Performer Name",
                                                                  character: "A role that also takes two lines"))
            .sizeThatFits(in: CGSize(width: 128, height: CGFloat.greatestFiniteMagnitude)).height
        #expect(abs(one - two) < 1, "\(one) vs \(two)")
        #expect(role.maxY - name.minY < one - 10, "spare room sits below the role")
    }

    @Test func rolesOfAnyLengthKeepOneCardHeight() throws {
        let short = height("Role")
        #expect(short > 144, "the portrait plus the text block: \(short)")
        #expect(height(nil) == short)
        #expect(height("A long character name that wraps well past two lines of the card") == short)
    }
}
