import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// The title page's 3D toggle: which releases count as 3D, that the toggle
/// filters versions without being saved, and the extra "<title> 3D" search.
@MainActor
@Suite("3D versions")
struct ThreeDVersionTests {
    @Test func playable3DReleaseNamesAreRecognised() {
        for name in ["Avatar.2009.3D.1080p.BluRay.Half-SBS.x264", "Gravity 2013 3D HSBS 1080p",
                     "Hugo.2011.3D.1080p.BluRay.Half-OU", "Spatial.Video.MV-HEVC.Demo.2024"] {
            #expect(Fixtures.torrent(hash: name, title: name).isStereo3DRelease, "\(name)")
        }
        for name in ["Avatar.2009.1080p.BluRay.x264", "Dune.2021.2160p.Atmos.Spatial.Audio.mkv",
                     "Avatar.2009.3D.BluRay.MVC.ISO"] {
            #expect(!Fixtures.torrent(hash: name, title: name).isStereo3DRelease, "\(name)")
        }
    }

    @Test func theToggleKeepsOnly3DVersionsAndIsNeverSaved() throws {
        let flat = Fixtures.torrent(hash: "a", title: "Avatar.2009.1080p.BluRay.x264")
        let sbs = Fixtures.torrent(hash: "b", title: "Avatar.2009.3D.1080p.Half-SBS")
        var options = SourceFilterOptions.default
        #expect(SourceFilterPolicy.filtered([flat, sbs], options: options).count == 2)
        options.threeDOnly = true
        #expect(SourceFilterPolicy.filtered([flat, sbs], options: options).map(\.infoHash) == ["b"])
        #expect(options.activeDescriptions.contains("3D only"))
        let decoded = try JSONDecoder().decode(SourceFilterOptions.self, from: JSONEncoder().encode(options))
        #expect(!decoded.threeDOnly, "A title page's 3D choice must not become a saved limit")
    }

    /// The 3D rule is about the release the viewer chose. Its file is kept
    /// whatever its own name says, unless that name marks a 2D copy; the
    /// other limits still apply to the file.
    @Test func watchIn3DDoesNotTurnAwayAChosenReleasesPlainlyNamedFile() {
        var options = SourceFilterOptions.default
        options.threeDOnly = true
        options.threeDTitle = "Harbor"
        func kept(_ name: String, quality: VideoQuality = .hd1080p) -> Bool {
            SourceFilterPolicy.shouldKeepResolved(Fixtures.stream(quality: quality, fileName: name), options: options)
        }
        #expect(kept("Harbor.2009.1080p.BluRay.x264.mp4"), "the file of a 3D release need not say 3D")
        #expect(kept("Harbor.2009.3D.HSBS.1080p.mkv"))
        #expect(!kept("Harbor.2009.2D.1080p.BluRay.x264.mp4"), "the 2D copy in a pack that holds both")
        #expect(kept("Harbor.2009.2D.3D.1080p.mkv"), "a name that says both is not marked as the 2D copy")
        options.maximumQuality = .hd720p
        #expect(!kept("Harbor.2009.1080p.BluRay.x264.mp4"), "the page's other limits still judge the file")
    }

    /// Candidate 59 regression: every search named its title in the limits,
    /// so the page's limits never equalled the saved ones again and each
    /// search reset what was known about availability.
    @Test func namingTheTitleLeavesAnOrdinarySearchsLimitsAlone() {
        let state = TorrentSearchState()
        var saved = SourceFilterOptions.default
        saved.maximumQuality = .hd1080p
        state.setSourceFilterOptions(saved)
        state.setThreeDTitle("Harbor")
        #expect(state.sourceFilterOptions == saved, "with the toggle off the limits are the saved limits")
        state.setSourceFilterOptions(saved)
        #expect(state.sourceFilterOptions == saved)
        #expect(state.threeDTitle == "Harbor", "counting still knows the title")

        state.setThreeDOnly(true)
        #expect(state.sourceFilterOptions.threeDOnly && state.sourceFilterOptions.threeDTitle == "Harbor")
        state.setSourceFilterOptions(saved)
        #expect(state.sourceFilterOptions.threeDTitle == "Harbor", "reloaded limits keep the page's 3D choice and its title")
        state.setThreeDOnly(false)
        #expect(state.sourceFilterOptions == saved, "turning 3D off leaves no trace in the limits")
    }

    /// The versions list asks for the count on every redraw: a name is judged
    /// once, again only when the title changes, and the count follows the rows.
    @Test func aRedrawDoesNotJudgeEveryNameAgain() {
        var judged: [String] = []
        var counter = ThreeDNameCounter { name, title in
            judged.append(name)
            return ThreeDReleaseName.counts(name, catalogueTitle: title)
        }
        let flat = "Harbor 3D Stories 2009 1080p", packed = "Harbor.2009.3D.1080p.Half-SBS"
        #expect(counter.count([flat, packed], title: "Harbor") == 2)
        #expect(counter.count([flat, packed, packed], title: "Harbor") == 3, "two copies of one name are two versions")
        #expect(judged == [flat, packed], "known names were judged again")
        let late = "Harbor.2009.2160p.WEB-DL"
        #expect(counter.count([packed, late], title: "Harbor") == 1, "a row that left is no longer counted")
        #expect(judged == [flat, packed, late])
        #expect(counter.count([flat, packed], title: "Harbor 3D Stories") == 1, "the title's own 3D is not a claim")
        #expect(judged.count == 5, "another title asks another question")
    }

    /// The number on the switch is the one it always was: each row judged by
    /// the 3D rule and added up, for a long list, on every later redraw too.
    @Test func theRememberedCountIsThePlainCount() {
        let tags = ["1080p.BluRay.x264", "3D.1080p.Half-SBS", "3D.BluRay.MVC.ISO", "2160p.WEB-DL.Spatial.Audio", "3D.1080p.bluray",
                    "HOU.1080p", "x264-SBS", "MV-HEVC.2160p", "180.VR.3D", "360p.WEB", "3D.Anaglyph.Red.Cyan", "1080p.BluRay.x264"]
        let heads = ["Harbor.2009", "Harbor 3D Stories 2009", "HARBOR.2009", "Hafen.\u{0130}stanbul.2009", "Harbor.2009"]
        let names = heads.flatMap { head in tags.map { head + "." + $0 } }
        let rows = names.enumerated().map { Fixtures.torrent(hash: "\($0.offset)", title: $0.element) }
        let state = TorrentSearchState()
        state.results = rows
        var counts: Set<Int> = []
        for title in [nil, "Harbor", "Harbor 3D Stories", "Harbor"] as [String?] {
            state.setThreeDTitle(title)
            let plain = names.count { ThreeDReleaseName.counts($0, catalogueTitle: title) }
            #expect(plain > 0 && plain < names.count)
            for _ in 0..<3 { #expect(state.threeDVersionCount == plain, "title \(title ?? "none")") }
            counts.insert(plain)
        }
        #expect(counts.count > 1, "the names must tell the titles apart, or a stale answer would pass")
    }

    /// Episode after episode under one title: the memory stays within its
    /// limit, and the list on screen is still judged once.
    @Test func aFullMemoryStartsAgainFromTheListBeingCounted() {
        var judged = 0
        var counter = ThreeDNameCounter { name, _ in
            judged += 1
            return name.contains("3D")
        }
        for episode in 1...12 {
            let names = (0..<300).map { "Harbor.S01E\(episode).\($0.isMultiple(of: 3) ? "3D.Half-SBS" : "1080p")-G\($0)" }
            for _ in 0..<2 { #expect(counter.count(names, title: "Harbor") == 100) }
            #expect(counter.answers.count <= ThreeDNameCounter.maximumNames)
            let before = judged
            #expect(counter.count(names, title: "Harbor") == 100)
            #expect(judged == before, "episode \(episode): \(judged - before) names of the list on screen were judged again")
        }
        #expect(judged > ThreeDNameCounter.maximumNames, "the lists must be enough to fill the memory")
        // One list longer than the memory is still counted right.
        let long = (0..<ThreeDNameCounter.maximumNames + 300).map { "Harbor.\($0.isMultiple(of: 3) ? "3D" : "1080p")-G\($0)" }
        for _ in 0..<2 { #expect(counter.count(long, title: "Harbor") == long.count { $0.contains("3D") }) }
        #expect(counter.answers.count <= ThreeDNameCounter.maximumNames)
    }

    @Test func theCountFollowsTheRowsAndTheTitle() {
        let state = TorrentSearchState()
        let own = Fixtures.torrent(hash: "a", title: "Harbor.3D.Stories.2009.1080p.BluRay.x264")
        let packed = Fixtures.torrent(hash: "b", title: "Harbor.3D.Stories.2009.3D.1080p.Half-SBS")
        state.results = [own, packed]
        #expect(state.threeDVersionCount == 2)
        state.setThreeDTitle("Harbor 3D Stories")
        #expect(state.threeDVersionCount == 1)
        state.results = [own]
        #expect(state.threeDVersionCount == 0)
    }

    @Test func theSearchStateMergesTheToggleIntoEveryLimitSet() {
        let state = TorrentSearchState()
        state.setThreeDOnly(true)
        state.setSourceFilterOptions(.default)
        #expect(state.sourceFilterOptions.threeDOnly, "Reloaded saved limits keep the page's 3D choice")
        state.setThreeDOnly(false)
        #expect(!state.sourceFilterOptions.threeDOnly)
    }

    @Test func theExtraSearchAsksFor3DAndKeepsOnlyThisTitle() {
        let movie = PlaybackSourceQuery(imdbID: "tt0499549", type: .movie, season: nil, episode: nil, title: "Avatar", year: 2009)
        let query = ThreeDReleaseSearchPolicy.query(for: movie)
        #expect(query.imdbID == nil && query.text == "Avatar 3D 2009")
        #expect(ThreeDReleaseSearchPolicy.matches("Avatar.2009.3D.Half-SBS", title: "Avatar", year: 2009, season: nil, episode: nil))
        #expect(ThreeDReleaseSearchPolicy.matches("Avatar 3D HSBS 1080p", title: "Avatar", year: 2009, season: nil, episode: nil))
        #expect(!ThreeDReleaseSearchPolicy.matches("Avatar.The.Way.of.Water.2022.3D.HSBS", title: "Avatar", year: 2009,
                                                   season: nil, episode: nil), "a longer title")
        #expect(!ThreeDReleaseSearchPolicy.matches("Avatar.2022.3D.HSBS", title: "Avatar", year: 2009, season: nil, episode: nil),
                "another year")
        #expect(ThreeDReleaseSearchPolicy.matches("Show.S01E02.3D.HSBS", title: "Show", year: 2020, season: 1, episode: 2))
        #expect(!ThreeDReleaseSearchPolicy.matches("Show.S01E03.3D.HSBS", title: "Show", year: 2020, season: 1, episode: 2))
    }

    /// What an indexer keeps for the toggle's search. The policy tests here
    /// passed while every usual 3D name was turned away one step earlier,
    /// where an indexer's answer is checked against the title: the query was
    /// titled "Avatar 3D", and "3D" or "HSBS" after the year read as a conflict.
    @Test func anIndexerKeepsUsual3DNamesForThe3DSearchAndForThePlainOne() async throws {
        let kept = ["Avatar.2009.3D.1080p.BluRay.Half-SBS.x264", "Avatar 3D 2009 HSBS 1080p", "Avatar.2009.3D.Half-OU",
                    "Avatar.2009.1080p.BluRay.x264"]
        let others = ["Avatar.The.Way.of.Water.2022.3D.1080p.HSBS", "Avatar.2022.3D.HSBS.1080p"]
        let indexer = TitleOnlyIndexer(rows: (kept + others).map { Fixtures.torrent(hash: $0, title: $0) })
        let movie = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Avatar", year: 2009)

        let extra = try await indexer.sources(for: ThreeDReleaseSearchPolicy.query(for: movie))
        #expect(await indexer.asked == ["Avatar 3D 2009"], "3D is a search word")
        #expect(extra.map(\.title) == kept, "a sequel and another year are still turned away")
        let merged = ThreeDReleaseSearchPolicy.merging(extra, into: [], for: movie)
        #expect(merged.map(\.title) == Array(kept.prefix(3)), "only the 3D copies of this film are added")

        let plain = try await indexer.sources(for: movie)
        #expect(plain.map(\.title) == kept, "a 3D copy is the same film, not a conflict")
    }

    @Test func aFilmNamedWith3DIsNotTakenForA3DCopyOfAnotherFilm() async throws {
        let names = ["Saw.3D.2010.1080p.BluRay.x264", "Saw 3D 1080p BluRay", "Saw.2004.3D.HSBS.1080p"]
        let indexer = TitleOnlyIndexer(rows: names.map { Fixtures.torrent(hash: $0, title: $0) })
        let first = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Saw", year: 2004)
        #expect(try await indexer.sources(for: first).map(\.title) == ["Saw.2004.3D.HSBS.1080p"],
                "without this film's year, 3D after the title may be another film's name")
        #expect(try await indexer.sources(for: ThreeDReleaseSearchPolicy.query(for: first)).map(\.title)
                == ["Saw.2004.3D.HSBS.1080p"])
        let seventh = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Saw 3D", year: 2010)
        #expect(try await indexer.sources(for: seventh).map(\.title) == Array(names.prefix(2)))
    }

    @Test func aLayoutTagThatIsAlsoAWordNeedsTheNameToSay3D() async throws {
        let names = ["Docteur.2020.3D.HOU.1080p", "Docteur.Fou.2020.1080p.BluRay", "Docteur.2020.FOU.1080p"]
        let indexer = TitleOnlyIndexer(rows: names.map { Fixtures.torrent(hash: $0, title: $0) })
        let film = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Docteur", year: 2020)
        #expect(try await indexer.sources(for: film).map(\.title) == ["Docteur.2020.3D.HOU.1080p"],
                "\"Docteur Fou\" is another film, and a bare FOU without 3D is not proof of a layout")
    }

    @Test func anEpisodes3DSearchKeepsTheEpisode() async throws {
        let names = ["Show.S01E02.3D.HSBS.1080p", "Show.3D.S01E02.1080p", "Show.S01E03.3D.HSBS.1080p"]
        let indexer = TitleOnlyIndexer(rows: names.map { Fixtures.torrent(hash: $0, title: $0) })
        let episode = PlaybackSourceQuery(imdbID: nil, type: .series, season: 1, episode: 2, title: "Show", year: 2020)
        let extra = try await indexer.sources(for: ThreeDReleaseSearchPolicy.query(for: episode))
        #expect(await indexer.asked == ["Show 3D S01E02"])
        #expect(extra.map(\.title) == Array(names.prefix(2)))
    }

    @Test func mergingAddsOnlyNewMatching3DRows() {
        let movie = PlaybackSourceQuery(imdbID: nil, type: .movie, season: nil, episode: nil, title: "Avatar", year: 2009)
        let existing = [Fixtures.torrent(hash: "AAA", title: "Avatar.2009.3D.Half-SBS")]
        let extra = [Fixtures.torrent(hash: "aaa", title: "Avatar.2009.3D.Half-SBS"),          // same hash
                     Fixtures.torrent(hash: "bbb", title: "Avatar.2009.3D.Half-OU"),           // new 3D
                     Fixtures.torrent(hash: "ccc", title: "Avatar.2009.1080p.x264"),           // not 3D
                     Fixtures.torrent(hash: "ddd", title: "Avatar.The.Way.of.Water.2022.3D.HSBS")] // other title
        let merged = ThreeDReleaseSearchPolicy.merging(extra, into: existing, for: movie)
        #expect(merged.map(\.infoHash) == ["AAA", "bbb"])
    }

    @Test func theToggleSaysWhatItWillDo() {
        #expect(ThreeDVersionToggle(isOn: false, count: 0, isSearching: false) { _ in }.detail == "Find and play a 3D version.")
        #expect(ThreeDVersionToggle(isOn: false, count: 2, isSearching: false) { _ in }.detail == "2 3D versions found.")
        #expect(ThreeDVersionToggle(isOn: true, count: 1, isSearching: false) { _ in }.detail
                == "1 3D version. Play picks the best one.")
        #expect(ThreeDVersionToggle(isOn: true, count: 0, isSearching: true) { _ in }.detail == "Searching for 3D versions…")
        let text = SwiftUIViewDiagnosticHost.accessibleText(
            ThreeDVersionToggle(isOn: true, count: 3, isSearching: false) { _ in }, height: 200)
        #expect(text.contains { $0.contains("Watch in 3D") }, "\(text)")
    }
}

/// Answers every title search with the same rows, the way a text indexer
/// returns whatever its own search matched, and has no catalog ID route.
private actor TitleOnlyIndexer: TorrentIndexer {
    nonisolated let name = "TitleOnly"
    private let rows: [TorrentResult]
    private(set) var asked: [String] = []

    init(rows: [TorrentResult]) { self.rows = rows }

    func search(imdbId: String, type: MediaType, season: Int?, episode: Int?) async throws -> [TorrentResult] {
        Issue.record("no catalog ID was given, so none can be asked for")
        return []
    }

    func searchByQuery(query: String, type: MediaType) async throws -> [TorrentResult] {
        asked.append(query)
        return rows
    }
}
