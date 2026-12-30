import Foundation

/// A deterministic, versioned Discover snapshot bundled into the application binary.
///
/// Production uses this snapshot only as an immediate first-paint fallback while an
/// OMDb-configured provider hydrates the same rows. Every app identity is the canonical,
/// media-typed OMDb identity. The legacy TMDb paths below are public artwork-CDN paths only:
/// resolving them through `MediaArtworkURLPolicy` does not call the TMDb metadata API and does
/// not require a TMDb credential.
enum BundledDiscoverSnapshot {
    static let currentVersion = "vpstudio-discover-snapshot/v1"

    struct Entry: Sendable {
        let imdbId: String
        let type: MediaType
        let title: String
        let year: Int
        let rating: Double
        let poster: String
        let backdrop: String

        var canonicalID: String {
            guard let id = IMDbIdentifierPolicy.canonicalMediaID(imdbID: imdbId, type: type) else {
                preconditionFailure("Bundled Discover snapshot contains an invalid IMDb id: \(imdbId)")
            }
            return id
        }
    }

    struct Snapshot: Sendable {
        let version: String
        let trendingMovies: [MediaPreview]
        let trendingShows: [MediaPreview]
        let popularMovies: [MediaPreview]
        let topRatedMovies: [MediaPreview]
        let nowPlayingMovies: [MediaPreview]
        let featuredBackdrops: [MediaPreview]

        var standardRows: [[MediaPreview]] {
            [trendingMovies, trendingShows, popularMovies, topRatedMovies, nowPlayingMovies]
        }

        var hasUsableStandardRows: Bool {
            standardRows.allSatisfy { !$0.isEmpty } && !featuredBackdrops.isEmpty
        }
    }

    static let movies: [Entry] = [
        Entry(imdbId: "tt15239678", type: .movie, title: "Dune: Part Two", year: 2024, rating: 8.2,
              poster: "/1pdfLvkbY9ohJlCjQH2CZjjYVvJ.jpg", backdrop: "/xOMo8BRK7PfcJv9JCnx7s5hj0PX.jpg"),
        Entry(imdbId: "tt15398776", type: .movie, title: "Oppenheimer", year: 2023, rating: 8.1,
              poster: "/8Gxv8gSFCU0XGDykEGv7zR1n2ua.jpg", backdrop: "/neeNHeXjMF5fXoCJRsOmkNGC7q.jpg"),
        Entry(imdbId: "tt9362722", type: .movie, title: "Spider-Man: Across the Spider-Verse", year: 2023, rating: 8.3,
              poster: "/8Vt6mWEReuy4Of61Lnj5Xj704m8.jpg", backdrop: "/9xfDWXAUbFXQK585JvByT5pEAhe.jpg"),
        Entry(imdbId: "tt6263850", type: .movie, title: "Deadpool & Wolverine", year: 2024, rating: 7.6,
              poster: "/8cdWjvZQUExUUTzyp4t6EDMubfO.jpg", backdrop: "/cOoVcVQ3i1m5b2xtqKBtoTSbxC1.jpg"),
        Entry(imdbId: "tt1877830", type: .movie, title: "The Batman", year: 2022, rating: 7.7,
              poster: "/74xTEgt7R36Fpooo50r9T25onhq.jpg", backdrop: "/rvtdN5XkWAfGX6xDuPL6yYS2seK.jpg"),
        Entry(imdbId: "tt29623480", type: .movie, title: "The Wild Robot", year: 2024, rating: 8.3,
              poster: "/eG9lz41mJqsI4J6ubMtVqD26q2J.jpg", backdrop: "/mQZJoIhTEkNhCYAqcHrQqhENLdu.jpg"),
        Entry(imdbId: "tt22022452", type: .movie, title: "Inside Out 2", year: 2024, rating: 7.6,
              poster: "/vpnVM9B6NMmQpWeZvzLvDESb2QY.jpg", backdrop: "/p5ozvmdgsmbWe0H8Xk7Rc8SCwAB.jpg"),
        Entry(imdbId: "tt9218128", type: .movie, title: "Gladiator II", year: 2024, rating: 6.8,
              poster: "/2cxhvwyEwRlysAmRH4iodkvo0z5.jpg", backdrop: "/tOqIwliWMovSIZ9DyvHcHI7p2im.jpg"),
    ]

    static let shows: [Entry] = [
        Entry(imdbId: "tt11280740", type: .series, title: "Severance", year: 2022, rating: 8.4,
              poster: "/pPHpeI2X1qEd1CS1SeyrdhZ4qnT.jpg", backdrop: "/ixgFmf1X59PUZam2qbAfskx2gQr.jpg"),
        Entry(imdbId: "tt3581920", type: .series, title: "The Last of Us", year: 2023, rating: 8.5,
              poster: "/dmo6TYuuJgaYinXBPjrgG9mB5od.jpg", backdrop: "/acevLdSl5I2MK5RYAm7gwAndt1w.jpg"),
        Entry(imdbId: "tt2788316", type: .series, title: "Shogun", year: 2024, rating: 8.4,
              poster: "/7O4iVfOMQmdCSxhOg1WnzG1AgYT.jpg", backdrop: "/6Tb87q9Tog30F5AAHh1gyDT2Vve.jpg"),
        Entry(imdbId: "tt11126994", type: .series, title: "Arcane", year: 2021, rating: 8.7,
              poster: "/abf8tHznhSvl9BAElD2cQeRr7do.jpg", backdrop: "/q8eejQcg1bAqImEV8jh8RtBD4uH.jpg"),
        Entry(imdbId: "tt4574334", type: .series, title: "Stranger Things", year: 2016, rating: 8.6,
              poster: "/uOOtwVbSr4QDjAGIifLDwpb2Pdl.jpg", backdrop: "/56v2KjBlU4XaOv9rVYEQypROD7P.jpg"),
        Entry(imdbId: "tt0903747", type: .series, title: "Breaking Bad", year: 2008, rating: 8.9,
              poster: "/3xnWaLQjelJDDF7LT1WBo6f4BRe.jpg", backdrop: "/tsRy63Mu5cu8etL1X7ZLyf7UP1M.jpg"),
        Entry(imdbId: "tt13443470", type: .series, title: "Wednesday", year: 2022, rating: 8.1,
              poster: "/36xXlhEpQqVVPuiZhfoQuaY4OlA.jpg", backdrop: "/iHSwvRVsRyxpX7FE7GbviaDvgGZ.jpg"),
        Entry(imdbId: "tt12637874", type: .series, title: "Fallout", year: 2024, rating: 8.3,
              poster: "/c15BtJxCXMrISLVmysdsnZUPQft.jpg", backdrop: "/coaPCIqQBPUZsOnJcWZxhaORcDT.jpg"),
    ]

    static func preview(_ entry: Entry) -> MediaPreview {
        MediaPreview(
            id: entry.canonicalID,
            type: entry.type,
            title: entry.title,
            year: entry.year,
            posterPath: entry.poster,
            backdropPath: entry.backdrop,
            imdbRating: entry.rating,
            tmdbId: nil
        )
    }

    static var moviePreviews: [MediaPreview] { movies.map(preview) }
    static var showPreviews: [MediaPreview] { shows.map(preview) }

    static let current: Snapshot = {
        let movies = moviePreviews
        let shows = showPreviews
        let featured = [movies[0], shows[0], movies[2], shows[2], shows[1]]

        return Snapshot(
            version: currentVersion,
            trendingMovies: movies,
            trendingShows: shows,
            popularMovies: Array(movies.reversed()),
            topRatedMovies: movies.sorted { ($0.imdbRating ?? 0) > ($1.imdbRating ?? 0) },
            nowPlayingMovies: Array(movies.prefix(6)),
            featuredBackdrops: featured
        )
    }()
}

/// Compatibility name retained for the visual-QA fixtures that share the bundled content.
typealias DiscoverPreviewSeed = BundledDiscoverSnapshot

extension DiscoverViewModel {
    /// A `DiscoverViewModel` pre-populated from the production bundled snapshot for visual QA.
    /// `hasPerformedInitialLoad` is set so `DiscoverView`'s `.task` skips the network refresh (which
    /// would otherwise surface a "metadata setup required" panel over the seeded content).
    @MainActor
    static func seededPreview() -> DiscoverViewModel {
        let snapshot = BundledDiscoverSnapshot.current
        let viewModel = DiscoverViewModel()
        viewModel.trendingMovies = snapshot.trendingMovies
        viewModel.trendingShows = snapshot.trendingShows
        viewModel.popularMovies = snapshot.popularMovies
        viewModel.topRatedMovies = snapshot.topRatedMovies
        viewModel.nowPlayingMovies = snapshot.nowPlayingMovies
        viewModel.featuredBackdrops = snapshot.featuredBackdrops
        #if DEBUG && targetEnvironment(simulator)
        if FunctionalSimulatorQA.featuredContinuationMode != nil {
            let companion = MediaPreview(id: "movie-omdb-tt9786179", type: .movie, title: "Winter Passage",
                year: 2024, posterPath: nil, backdropPath: "/vpstudio-qa-artwork-history-winter-backdrop.jpg",
                imdbRating: nil, tmdbId: nil)
            let series = MediaPreview(id: FunctionalSimulatorQA.featuredContinuationTitleID, type: .series,
                title: "North Atlantic Dispatch", year: 2024, posterPath: "/vpstudio-qa-artwork-history-cedar-poster.jpg",
                backdropPath: "/vpstudio-qa-artwork-history-harbor-backdrop.jpg", imdbRating: 8.1, tmdbId: nil)
            if FunctionalSimulatorQA.checksFullFeaturedLineup {
                let names = ["Golden Cipher", "Signal at Dusk", "Blue Latitude"]
                let artwork = [series.backdropPath, companion.backdropPath, series.backdropPath]
                let extras = names.enumerated().map { index, name in
                    MediaPreview(id: "qa-featured-card-\(index)", type: .movie, title: name, year: 2020 + index,
                                 backdropPath: artwork[index])
                }
                viewModel.featuredBackdrops = [companion] + extras + [series]
            } else {
                viewModel.featuredBackdrops = [companion, series]
            }
            viewModel.trendingMovies = [companion]
            viewModel.trendingShows = [series]
            viewModel.popularMovies = []
            viewModel.topRatedMovies = []
            viewModel.nowPlayingMovies = []
        }
        #endif
        if QARuntimeOptions.seedContinueWatching {
            viewModel.trendingMovies = []
            viewModel.trendingShows = []
            viewModel.popularMovies = []
            viewModel.topRatedMovies = []
            viewModel.nowPlayingMovies = []
            let previews = Array(snapshot.trendingMovies.prefix(1)) + Array(snapshot.trendingShows.prefix(2))
            viewModel.continueWatching = previews.enumerated().map { index, item in
                var preview = item
                if preview.type == .series {
                    preview.seasonNumber = 1
                    preview.episodeNumber = index + 2
                    preview.episodeId = "qa-episode-\(index)"
                }
                return (WatchHistory(
                    id: "qa-resume-\(index)", mediaId: preview.id, episodeId: preview.episodeId,
                    title: preview.title, progress: Double(index + 1) * 900, duration: 5400,
                    lastFrameImagePath: index == 0 ? QARuntimeOptions.sampleURL.flatMap { $0.isFileURL ? $0.path : nil } : nil,
                    watchedAt: Date(), isCompleted: false
                ), preview)
            }
        }
        viewModel.isLoading = false
        viewModel.error = nil
        viewModel.hasPerformedInitialLoad = true
        return viewModel
    }
}
