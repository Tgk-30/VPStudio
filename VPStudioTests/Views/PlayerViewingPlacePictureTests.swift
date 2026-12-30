#if os(visionOS)
import Testing
import UIKit
@testable import VPStudio

/// The room picture in the player's Viewing sheet was read from disk and
/// decoded again on every body pass.
@MainActor @Suite("Player viewing place picture")
struct PlayerViewingPlacePictureTests {
    @Test func theBundledPictureIsReadOnceAndReused() throws {
        let first = try #require(PlayerViewingPlacePicture.picture("AsterCinemaSeats.jpg"))
        let second = try #require(PlayerViewingPlacePicture.picture("AsterCinemaSeats.jpg"))
        #expect(first === second, "the same decoded picture, not a second read")
        #expect(first.size.width > 0 && first.size.height > 0)
    }

    @Test func aPictureThatIsNotInTheBundleLeavesTheSymbol() {
        #expect(PlayerViewingPlacePicture.picture("no-such-picture.jpg") == nil)
    }
}
#endif
