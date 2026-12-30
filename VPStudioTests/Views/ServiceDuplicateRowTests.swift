import Testing
@testable import VPStudio

/// Journey J26: on Disney+ "Marvel" appeared twice, as a universe card and as the only
/// watch-order card under "Marvel Studios".
@Suite("Service page duplicate rows")
struct ServiceDuplicateRowTests {
    @Test func aStudioRowHoldingOnlyAUniverseShownAboveIsLeftOut() throws {
        #expect(!ServiceGuideGroups.showsDivision(["marvel"], shownByUniverses: ["marvel", "star-wars"]))
        #expect(ServiceGuideGroups.showsDivision(["marvel", "x-men"], shownByUniverses: ["marvel"]))
        #expect(ServiceGuideGroups.showsDivision(["x-men"], shownByUniverses: ["marvel"]))
        #expect(!ServiceGuideGroups.showsDivision([], shownByUniverses: []))
        // The real catalogue: Disney+'s "Marvel Studios" row holds only the Marvel universe's guide.
        let universes = try #require(ServiceUniverse.catalog["Disney+"])
        let shown = Set(universes.flatMap(\.guides))
        let brand = try #require(FranchiseBrand.all.first { $0.services.contains("Disney+") })
        let marvel = try #require(brand.collections.first { $0.0 == "Marvel Studios" })
        #expect(marvel.1 == ["marvel"] && shown.contains("marvel"), "\(marvel) \(shown)")
        #expect(!ServiceGuideGroups.showsDivision(marvel.1, shownByUniverses: shown))
    }
}
