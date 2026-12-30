import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor @Suite("Poster ratings")
struct PosterRatingPlacementTests {
    private func withAppearance(_ test: (VPAppearanceStore, UserDefaults) throws -> Void) throws {
        let key = "VPStudio.RatingPlacement.\(UUID())"
        let defaults = try #require(UserDefaults(suiteName: key))
        defer { defaults.removePersistentDomain(forName: key) }
        try test(VPAppearanceStore(defaults: defaults), defaults)
    }

    @Test func placementReopensWithTheLookAndDoesNotReplaceOtherChoices() throws {
        try withAppearance { store, defaults in
            let control = AppearancePosterRatings(store: store)
            #expect(store.preferences.posterRatings == .artwork)
            store.update { $0.posterSize = .compact; $0.motion = .reduced }
            var expected = store.preferences
            for placement in VPPosterRatingPlacement.allCases {
                control.select(placement)
                expected.posterRatings = placement
                #expect(VPAppearanceStore(defaults: defaults).preferences == expected)
            }
            let saved = try store.saveCurrentLook(named: "Clean", expected: expected)
            control.select(.caption)
            let reopened = VPAppearanceStore(defaults: defaults)
            let change = try #require(try reopened.applySavedLook(saved))
            #expect(reopened.preferences.posterRatings == .hidden)
            #expect(reopened.undoPreset(change))
            #expect(reopened.preferences.posterRatings == .caption)
            reopened.restoreDefaults()
            #expect(reopened.preferences.posterRatings == .artwork)
            #expect(reopened.savedLooks == [saved])
        }
    }

    @Test func legacyAndMalformedFieldsDoNotRewriteSavedDataOrOverrideAnUnreadableStore() throws {
        try withAppearance { store, defaults in
            for extra in ["", #","posterRatings":"unsupported""#, #","posterRatings":true"#] {
                let data = Data("{\"version\":1,\"posterSize\":\"large\"\(extra)}".utf8)
                defaults.set(data, forKey: VPAppearanceStore.storageKey)
                store.reload()
                #expect(store.preferences.posterSize == .large && store.preferences.posterRatings == .artwork)
                #expect(defaults.data(forKey: VPAppearanceStore.storageKey) == data)
            }
            let future = Data(#"{"version":35,"posterRatings":"hidden"}"#.utf8)
            defaults.set(future, forKey: VPAppearanceStore.storageKey)
            store.reload()
            AppearancePosterRatings(store: store).select(.caption)
            #expect(!store.canSave)
            #expect(defaults.data(forKey: VPAppearanceStore.storageKey) == future)
        }
    }

    @Test func settingsSearchAndQuickJumpFindTheSameControl() {
        for phrase in ["poster ratings", "ratings on posters", "hide ratings", "IMDb scores"] {
            #expect(SettingsNavigationCatalog.groups(matching: phrase).flatMap(\.destinations).contains(.appearance))
            #expect(QuickJump.results(phrase, preferences: .init(), canSaveTheme: true).contains(.setting(.appearance)))
        }
    }

    @Test func largeTextMovesTheScoreWithoutUndoingHidden() {
        for size in [DynamicTypeSize.accessibility1, .accessibility2, .accessibility3, .accessibility4, .accessibility5] {
            #expect(VPPosterRatingPlacement.artwork.resolved(for: size) == .caption)
            #expect(VPPosterRatingPlacement.caption.resolved(for: size) == .caption)
            #expect(VPPosterRatingPlacement.hidden.resolved(for: size) == .hidden)
        }
    }

    @Test func changingCaptionHeightRestoresTheTitleInsteadOfAStalePixelOffset() throws {
        let original = SearchViewportLayout(width: 820, posterWidth: 140, spacing: 12,
            textSize: "large", spotlightID: nil, gridOrigin: 80)
        let mark = SearchViewportBookmark(offset: 1480, layout: original, visibleID: "night")
        var changed = original
        changed.ratingsInCaption = true
        #expect(mark.target(in: original, contains: { _ in true }) == .point(1480))
        #expect(mark.target(in: changed, contains: { _ in true }) == .result("night"))
        var collection = DiscoverCollectionScrollSession.Layout(kind: .popularMovies,
            revision: UUID(), width: 820, posterWidth: 140, spacing: 12, textSize: .large)
        let previous = collection
        collection.ratingsInCaption = true
        #expect(previous != collection)

        let viewport = LibraryPosterViewport()
        let session = LibraryPosterScrollSession()
        let scope = LibraryPosterViewport.Scope(list: .watchlist, folderID: nil, sort: .dateAddedDesc, query: .init(""))
        func input(_ caption: Bool) -> LibraryPosterScrollSession.Ownership.Input {
            .init(viewport: ObjectIdentifier(viewport), layout: .init(scope: scope, ids: ["a", "b", "night", "c"],
                minimumWidth: 150, spacing: 12, textSize: .large, ratingsInCaption: caption))
        }
        let initial = try #require(session.attach(input(false), viewport: viewport, replacing: nil))
        session.visibleChanged(["night", "c"], lease: initial)
        let next = try #require(session.attach(input(true), viewport: viewport, replacing: initial))
        session.visibleChanged(["a"], lease: initial)
        #expect(session.takeRestore(lease: next) == "night")
    }

    #if canImport(UIKit)
    private let preview = MediaPreview(id: "night", type: .series, title: "Midnight Station", year: 2026, imdbRating: 8.7)
    private let personal = TasteEvent(eventType: .rated, feedbackScale: .zeroToHundred, feedbackValue: 100)

    private func render(_ view: some View, width: CGFloat, size: DynamicTypeSize = .large,
                        name: String? = nil) throws -> CGImage {
        let content = view.fixedSize(horizontal: false, vertical: true)
            .frame(width: width, alignment: .topLeading).background(.black)
            .environment(\.artworkDemandSuspended, true)
            .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
        let image = try #require(ImageRenderer(content: content).cgImage)
        if let name, let path = ProcessInfo.processInfo.environment["VPSTUDIO_RATING_QA"] {
            let png = try #require(UIImage(cgImage: image).pngData())
            try png.write(to: URL(fileURLWithPath: path).appending(path: name + ".png"))
        }
        return image
    }

    private func pixels(_ image: CGImage, _ rect: CGRect? = nil) throws -> Data {
        let cropped = try rect.map { try #require(image.cropping(to: $0)) } ?? image
        return try #require(UIImage(cgImage: cropped).pngData())
    }

    private func intensity(_ image: CGImage, x: Int, y: Int) throws -> UInt8 {
        let pixel = try #require(image.cropping(to: CGRect(x: x, y: y, width: 1, height: 1)))
        let context = try #require(CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8,
            bytesPerRow: 1, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: CGImageAlphaInfo.none.rawValue))
        context.draw(pixel, in: CGRect(x: 0, y: 0, width: 1, height: 1))
        return try #require(context.data).load(as: UInt8.self)
    }

    @Test func changingPlacementOnlyTouchesTheChosenRegionAndNeverHidesPersonalFeedback() throws {
        try withAppearance { store, _ in
            let control = AppearancePosterRatings(store: store)
            let poster = MediaCardView(item: preview, userRating: personal, progressPercent: 0.43,
                                       posterWidth: 140, posterRank: 12, appearance: store)
            let badge = try render(poster, width: 144, name: "artwork")
            control.select(.caption)
            let caption = try render(poster, width: 144, name: "caption")
            control.select(.hidden)
            let hidden = try render(poster, width: 144, name: "hidden")
            let print = CGRect(x: 0, y: 0, width: 144, height: 210)
            let labels = CGRect(x: 0, y: 210, width: 144, height: CGFloat(hidden.height) - 210)
            let rank = CGRect(x: 0, y: 0, width: 56, height: 90)
            let strip = CGRect(x: 0, y: 195, width: 144, height: 15)
            #expect(try pixels(caption, print) == pixels(hidden, print))
            #expect(try pixels(badge, print) != pixels(hidden, print))
            #expect(try pixels(badge, rank) == pixels(hidden, rank))
            #expect(try pixels(badge, strip) == pixels(hidden, strip))
            // The poster's own title is usually printed in the lower half.
            let lowerHalf = CGRect(x: 0, y: 105, width: 144, height: 105)
            #expect(try pixels(badge, lowerHalf) == pixels(hidden, lowerHalf))
            #expect(try pixels(badge, labels) == pixels(hidden, labels))
            #expect(try pixels(caption) != pixels(hidden))
            var noPersonal = poster
            noPersonal.userRating = nil
            #expect(try pixels(render(noPersonal, width: 144)) != pixels(hidden))
        }
    }

    @Test func missingAndInvalidScoresNeverProduceAChipOrProviderLabel() throws {
        try withAppearance { store, _ in
            for placement in VPPosterRatingPlacement.allCases {
                store.update { $0.posterRatings = placement }
                @MainActor func picture(_ score: Double?) throws -> Data {
                    var item = preview
                    item.imdbRating = score
                    let poster = MediaCardView(item: item, posterWidth: 140, ratingSourceLabel: "IMDb", appearance: store)
                    return try pixels(render(poster, width: 144))
                }
                let unrated = try picture(nil)
                for score in [-1.0, 0, .nan, .infinity, 10.1] {
                    #expect(try picture(score) == unrated)
                }
                #expect(try (picture(8.7) == unrated) == (placement == .hidden))
            }
        }
    }

    @Test func accessibilityUsesTheCaptionAndResumeTilesIgnorePlacement() throws {
        try withAppearance { store, _ in
            let poster = MediaCardView(item: preview, userRating: personal, posterWidth: 240, appearance: store)
            let tile = MediaCardView(item: preview, progressPercent: 0.55, presentation: .continueWatching,
                                     remainingSeconds: 1320, appearance: store)
            var captions = [Data]()
            var resumes = [Data]()
            for placement in VPPosterRatingPlacement.allCases {
                store.update { $0.posterRatings = placement }
                let large = try render(poster, width: 244, size: .accessibility5, name: "large-\(placement.rawValue)")
                captions.append(try pixels(large))
                resumes.append(try pixels(render(tile, width: 320)))
                #expect(store.preferences.posterRatings == placement)
            }
            #expect(captions[0] == captions[1] && captions[0] != captions[2])
            #expect(Set(resumes).count == 1)
        }
    }

    @Test func liveChoiceLayoutsAndBrightScheduledArtUseTheSameStore() throws {
        try withAppearance { store, _ in
            let control = AppearancePosterRatings(store: store)
            for placement in VPPosterRatingPlacement.allCases {
                control.select(placement)
                let width: CGFloat = placement == .artwork ? 760 : 394
                let size: DynamicTypeSize = placement == .hidden ? .accessibility5 : .large
                let image = try render(control.padding(16), width: width, size: size, name: "choice-\(placement.rawValue)")
                #expect(image.width == Int(width) && image.height > 100)
            }
            control.select(.artwork)
            _ = try render(control.padding(16), width: 394, size: .accessibility5, name: "choice-adaptive")
            var item = preview
            item.posterPath = "/\(UUID()).jpg"
            item.imdbRating = 10
            let context = try #require(CGContext(data: nil, width: 96, height: 144, bitsPerComponent: 8, bytesPerRow: 0,
                space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
            context.setFillColor(CGColor(gray: 1, alpha: 1))
            context.fill(CGRect(x: 0, y: 0, width: 96, height: 144))
            let art = try #require(context.makeImage())
            SecureArtworkMemoryCache.shared.store(art, for: try #require(item.posterURL), maximumPixelSize: 512)
            let today = try #require(ReleaseCalendarDay(rawValue: "2026-12-15"))
            let date = LibraryScheduledEpisode(release: .init(media: item, date: today), today: today)
            let poster = MediaCardView(item: item, progressPercent: 0.6, posterWidth: 140,
                                       ratingSourceLabel: "IMDb", libraryScheduledEpisode: date, appearance: store)
            let badge = try render(poster, width: 144, size: .xxxLarge, name: "scheduled")
            // At 60%, a white fill needs a visible edge against the white print.
            #expect(try intensity(badge, x: 40, y: 95) > 240)
            #expect(try intensity(badge, x: 40, y: 195) < 145)
            #expect(try intensity(badge, x: 40, y: 198) > 230)
            #expect(try intensity(badge, x: 100, y: 198) < 130)
            control.select(.hidden)
            let hidden = try render(poster, width: 144, size: .xxxLarge)
            // The date keeps its place; the score goes under it, clear of the lower half.
            let dateRow = CGRect(x: 0, y: 0, width: 144, height: 32), lowerHalf = CGRect(x: 0, y: 105, width: 144, height: 105)
            #expect(try pixels(badge, dateRow) == pixels(hidden, dateRow))
            #expect(try pixels(badge, lowerHalf) == pixels(hidden, lowerHalf))
            #expect(try pixels(badge) != pixels(hidden))
        }
    }
    #endif
}
