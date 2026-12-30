#if os(visionOS)
import Foundation
import SwiftUI
import Testing
@testable import VPStudio

@Suite("Room subtitle search")
@MainActor
struct ImmersiveSubtitleCatalogTests {
    private var results: [ImmersiveSubtitleCatalog.Result] {
        let names = ["Night.en.srt", "Night.en.CC.srt", "Night.forced.srt", "Night.SDH.srt", "Night [CC].vtt"]
        return names.enumerated().map { index, name in
            let file = Subtitle(id: String(index), language: "en", fileName: name, url: "", format: .srt)
            let presentation = PlayerSubtitleCatalogResultPresentation(file)
            return .init(id: file.id, name: presentation.name, detail: presentation.details.joined(separator: " · "),
                         role: presentation.role)
        }
    }

    @Test(arguments: [false, true])
    func roomFiltersBeforePagingAndKeepsTheCatalogRowIDs(largest: Bool) {
        let rows = results
        func page(_ index: Int) -> RoomSubtitleResultPage {
            .init(rows, filter: .captions, page: index, usesLargeText: largest)
        }
        let first = page(0)
        #expect(first.count == (largest ? 3 : 2))
        #expect(first.rows.count == (largest ? 1 : 2))
        #expect(first.results.counts[.forced] == 1)
        #expect((0..<first.count).flatMap { page($0).rows.map(\.id) } == ["1", "3", "4"])
        #expect(page(Int.max).rows.map(\.id) == ["4"])
        #expect(page(-1).index == 0)
        let narrowed = RoomSubtitleResultPage(rows, filter: .forced, page: 9, usesLargeText: largest)
        #expect(narrowed.index == 0 && narrowed.count == 1)
        #expect(narrowed.rows.map(\.id) == ["2"])
    }

    @Test func roomSearchCanSubmitACorrectedTitleWhileKeepingTheLease() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let path = root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift")
        let view = try String(contentsOf: path, encoding: .utf8)
        let begin = try #require(view.range(of: "private func immersiveSubtitleCatalogAccess("))
        let end = try #require(view[begin.upperBound...].range(of: "private func immersiveSubtitleChoices("))
        let room = view[begin.lowerBound..<end.lowerBound]
        #expect(room.contains("manualTitleSeed(for: provider, mediaTitle: activeMediaTitle)"))
        #expect(room.contains("case .searchTitle(let title):"))
        #expect(room.contains("scheduleSubtitleCatalogRefresh(for: stream, manualTitle: manualTitle, canPublish: canPublish)"))
        #expect(room.contains("engine.immersiveTrackPicker.ownsSubtitleCatalog(leaseID)"))
        #expect(room.contains("role: presentation.role"))
    }

    @Test func invalidRejectedAndRetiredTitleChangesCannotReplaceAnExistingSearch() throws {
        let picker = ImmersiveTrackPicker()
        let room = ImmersiveSubtitleCatalog.Requests(titleSeed: "Bleach: Thousand-Year Blood War")
        var submitted: [String?] = []
        var canStart = true
        let lease = UUID()
        picker.showSubtitles(choices: [], ownsInventory: { true }, catalog: .init(id: lease, read: {
            var value = snapshot()
            value.searchTitle = room.searchTitle
            return value
        }, submit: { action in
            let draft: String?
            switch action {
            case .search: draft = nil
            case .searchTitle(let title): draft = title
            default: return false
            }
            return room.beginSearch(edited: draft) { canonical in
                guard canStart else { return nil }
                submitted.append(canonical)
                return UUID()
            }
        }, dismiss: {})) { _ in false }
        #expect(picker.openSubtitleCatalog(from: try #require(picker.presentation?.id)))
        let menuID = try #require(picker.presentation?.id)
        #expect(picker.submitSubtitleCatalog(.search, in: menuID))
        let original = try #require(room.search)
        #expect(!picker.submitSubtitleCatalog(.searchTitle("https://example.invalid/signed"), in: menuID))
        canStart = false
        #expect(!picker.submitSubtitleCatalog(.searchTitle("Alternate unopened"), in: menuID))
        #expect(room.ownsSearch(original, active: original) && submitted.count == 1)
        #expect(room.searchTitle?.current == room.searchTitle?.original)

        canStart = true
        #expect(picker.submitSubtitleCatalog(.searchTitle("  Bleach   Thousand Year Blood War  "), in: menuID))
        let corrected = try #require(room.search)
        #expect(corrected != original && !room.ownsSearch(original, active: corrected))
        #expect(picker.subtitleCatalog(in: menuID)?.searchTitle?.current == "Bleach Thousand Year Blood War")
        #expect(picker.submitSubtitleCatalog(.search, in: menuID))
        picker.dismiss(menuID)
        #expect(!picker.submitSubtitleCatalog(.searchTitle("Must not publish"), in: menuID))
        #expect(submitted == [nil, "Bleach Thousand Year Blood War", "Bleach Thousand Year Blood War"])
    }

    @Test func exactEpisodeIdentityDoesNotOfferOrAcceptAnEditedTitle() throws {
        let lookup = try #require(SubtitleCatalogLookup.resolve(imdbID: "tt14986406", tmdbID: nil,
            mediaTitle: "Bleach: Thousand-Year Blood War", fallbackQuery: "", episodeID: "episode-omdb-tt0088244",
            catalogCoordinate: EpisodePlaybackCoordinate(season: 2, episode: 3), requiresEpisode: true))
        for provider in [SubtitleCatalogProvider.openSubtitles, .yawfStream] {
            let room = ImmersiveSubtitleCatalog.Requests(
                titleSeed: lookup.manualTitleSeed(for: provider, mediaTitle: "Bleach: Thousand-Year Blood War"))
            #expect(room.searchTitle == nil)
            #expect(!room.beginSearch(edited: "Unrelated Title") { _ in
                Issue.record("An exact ID lookup must not submit a title correction.")
                return UUID()
            })
        }
    }

    @Test func roomTitleEditorAndIDLockedCatalogRenderAtBothTextSizes() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_TITLE_RENDER_OUTPUT"]
        let original = "Bleach: Thousand-Year Blood War"
        var editable = snapshot()
        editable.searchTitle = .init(original: original, current: original)
        for (label, size) in [("regular", DynamicTypeSize.large), ("largest", .accessibility5)] {
            func render(_ name: String, _ view: some View) throws {
                guard let output else { return }
                let renderer = ImageRenderer(content: view.padding(VPSpace.normal).frame(width: 464)
                    .background(Color.black).environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark))
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("room-title-\(label)-\(name).png"))
            }
            let entry = ImmersiveSubtitleCatalogView(snapshot: editable, onAction: { _ in false })
            let locked = ImmersiveSubtitleCatalogView(snapshot: snapshot(), onAction: { _ in false })
            let editableText = SwiftUIViewDiagnosticHost.accessibleText(entry.environment(\.dynamicTypeSize, size))
            let lockedText = SwiftUIViewDiagnosticHost.accessibleText(locked.environment(\.dynamicTypeSize, size))
            #expect(editableText.contains("Edit Search Title: \(original)"), "\(editableText)")
            #expect(!lockedText.isEmpty && !lockedText.contains { $0.contains("Edit Search Title") })
            try render("entry", entry)
            try render("id-locked", locked)
            let mixed = ImmersiveSubtitleCatalog.Snapshot(scope: "Night · Season 2, Episode 3", unavailableMessage: "",
                provider: .yawfStream, language: .preferred, pendingSearch: nil, pendingDownload: nil,
                resultID: UUID(), results: results, didSearch: true, message: nil)
            try render("results", ImmersiveSubtitleCatalogView(snapshot: mixed, onAction: { _ in
                Issue.record("Displaying results must not start a request")
                return false
            }))
            for (name, title) in [("corrected", "Bleach Thousand Year Blood War"), ("invalid", "https://example.invalid/signed")] {
                var searches: [String] = []
                let editor = RoomSubtitleTitleEditor(draft: .constant(title), originalTitle: original, provider: .yawfStream,
                    onSearch: { searches.append($0) }, onCancel: { Issue.record("Cancelled search") })
                let host = SwiftUIViewDiagnosticHost.LiveHost(editor.environment(\.dynamicTypeSize, size))
                defer { host.close() }
                let buttons = SwiftUIViewDiagnosticHost.elements(host.rootView)
                let search = try #require(buttons.first { $0.accessibilityLabel == "Search" }, "\(host.accessibleText())")
                #expect(search.accessibilityTraits.contains(.notEnabled) == (name == "invalid"))
                #expect(searches.isEmpty)
                _ = search.accessibilityActivate()
                #expect(searches == (name == "invalid" ? [] : [title]))
                try render(name, editor)
            }
        }
    }

    @Test(arguments: [false, true])
    func eachLanguageIsReachableOnABoundedRoomPage(usesLargeText: Bool) {
        var available: [SubtitleCatalogLanguage] = []
        for group in SubtitleCatalogLanguage.Group.allCases {
            let first = RoomSubtitleLanguagePage(group: group, index: -1, usesLargeText: usesLargeText)
            let last = RoomSubtitleLanguagePage(group: group, index: Int.max, usesLargeText: usesLargeText)
            #expect(first.index == 0 && last.index == first.count - 1)
            for index in 0..<first.count {
                let page = RoomSubtitleLanguagePage(group: group, index: index, usesLargeText: usesLargeText)
                #expect(!page.rows.isEmpty && page.rows.count <= (usesLargeText ? 2 : 4))
                available.append(contentsOf: page.rows)
            }
        }
        #expect(Set(available) == Set(SubtitleCatalogLanguage.allCases.filter { $0 != .preferred }))
        #expect(available.count == Set(available).count)
        #expect(available.count == 39)
    }

    @Test func choosingAnotherLanguageDoesNotSubmitASearchOrEscapeTheRoomLease() throws {
        let picker = ImmersiveTrackPicker()
        let lease = UUID()
        var language = SubtitleCatalogLanguage.preferred
        var searches: [[String]] = []
        picker.showSubtitles(choices: [], ownsInventory: { true }, catalog: .init(id: lease, read: {
            snapshot(language: language)
        }, submit: { action in
            switch action {
            case .chooseLanguage(let value): language = value; return true
            case .search: searches.append(language.codes(preferred: ["en"])); return true
            default: return false
            }
        }, dismiss: {})) { _ in false }
        #expect(picker.openSubtitleCatalog(from: try #require(picker.presentation?.id)))
        let menu = try #require(picker.presentation?.id)
        #expect(picker.submitSubtitleCatalog(.chooseLanguage(.vietnamese), in: menu))
        #expect(picker.subtitleCatalog(in: menu)?.language == .vietnamese && searches.isEmpty)
        #expect(picker.submitSubtitleCatalog(.search, in: menu))
        picker.dismiss(menu)
        #expect(!picker.submitSubtitleCatalog(.chooseLanguage(.brazilianPortuguese), in: menu))
        #expect(searches == [["vi"]])
    }

    @Test func roomLanguageChooserAtBothTextSizes() throws {
        guard let output = ProcessInfo.processInfo.environment["VPSTUDIO_ROOM_LANGUAGE_RENDER_OUTPUT"] else { return }
        for (label, size) in [("regular", DynamicTypeSize.large), ("largest", .accessibility5)] {
            let portugalPage = size.isAccessibilitySize ? 3 : 1
            let vietnamPage = size.isAccessibilitySize ? 3 : 1
            let states: [(String, SubtitleCatalogLanguage.Group?, Int, SubtitleCatalogLanguage)] = [
                ("groups", nil, 0, .preferred),
                ("chinese", .eastAndSoutheastAsian, 0, .traditionalChinese),
                ("portuguese", .common, portugalPage, .brazilianPortuguese),
                ("vietnamese", .eastAndSoutheastAsian, vietnamPage, .vietnamese)
            ]
            for (state, group, page, selection) in states {
                let view = RoomSubtitleLanguageChoices(selection: selection, group: group, page: page,
                    onGroup: { _ in }, onPage: { _ in }, onSelect: { _ in }, onCancel: {})
                    .padding(VPSpace.normal).frame(width: 464)
                    .background(Color.black)
                    .environment(\.dynamicTypeSize, size).environment(\.colorScheme, .dark)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                let data = try #require(renderer.uiImage?.pngData())
                try data.write(to: URL(fileURLWithPath: output).appendingPathComponent("room-language-\(label)-\(state).png"))
            }
        }
    }

    @Test func onlyTheCurrentCatalogCanStartWorkOrCloseAfterSelection() throws {
        let picker = ImmersiveTrackPicker()
        var searches = 0
        var dismissals = 0
        func makeAccess(_ id: UUID) -> ImmersiveSubtitleCatalog.Access {
            .init(id: id, read: { snapshot() }, submit: { action in
                guard case .search = action else { return false }
                searches += 1
                return true
            }, dismiss: { dismissals += 1 })
        }
        let first = UUID()
        picker.showSubtitles(choices: [], ownsInventory: { true }, catalog: makeAccess(first)) { _ in false }
        let root = try #require(picker.presentation)
        #expect(root.offersSubtitleCatalog)
        #expect(!picker.submitSubtitleCatalog(.search, in: root.id))
        #expect(picker.openSubtitleCatalog(from: root.id))
        let retired = try #require(picker.presentation)
        #expect(retired.kind == .subtitleCatalog && retired.kind.returnsToSubtitles)
        #expect(picker.ownsSubtitleCatalog(first))
        #expect(picker.submitSubtitleCatalog(.search, in: retired.id))
        #expect(searches == 1)

        let second = UUID()
        picker.showSubtitles(choices: [], ownsInventory: { true }, catalog: makeAccess(second)) { _ in false }
        #expect(dismissals == 1)
        #expect(picker.openSubtitleCatalog(from: try #require(picker.presentation?.id)))
        let current = try #require(picker.presentation)
        picker.finishSubtitleCatalog(first)
        picker.dismiss(retired.id)
        #expect(!picker.submitSubtitleCatalog(.search, in: retired.id))
        #expect(picker.presentation?.id == current.id && searches == 1 && dismissals == 1)
        picker.finishSubtitleCatalog(second)
        #expect(picker.presentation == nil && dismissals == 2)
    }

    @Test func roomChangeHidesTheResultsAndRetiresOnlyOnce() throws {
        let picker = ImmersiveTrackPicker()
        var sameRoom = true, retired = 0
        let lease = UUID()
        picker.showSubtitles(choices: [], ownsInventory: { sameRoom }, catalog: .init(id: lease,
            read: { snapshot() }, submit: { _ in true }, dismiss: { retired += 1 })) { _ in false }
        #expect(picker.openSubtitleCatalog(from: try #require(picker.presentation?.id)))
        let menu = try #require(picker.presentation?.id)
        #expect(picker.subtitleCatalog(in: menu)?.scope == "Season 2, Episode 3")
        sameRoom = false
        #expect(picker.subtitleCatalog(in: menu) == nil && !picker.ownsSubtitleCatalog(lease))
        #expect(!picker.submitSubtitleCatalog(.search, in: menu))
        #expect(picker.presentation?.needsRefresh == true && retired == 1)
        picker.dismiss(menu)
        #expect(retired == 1)
    }

    @Test func theLeaseCannotCancelOrSelectAGenerationFromAnotherSurface() {
        let room = ImmersiveSubtitleCatalog.Requests()
        let oldSearch = UUID(), newSearch = UUID(), download = UUID()
        #expect(!room.ownsSearch(nil, active: nil) && !room.ownsDownload(nil, active: nil))
        room.search = oldSearch
        room.download = download
        #expect(room.ownsSearch(oldSearch, active: oldSearch))
        #expect(room.ownsDownload(download, active: download))
        #expect(!room.ownsSearch(oldSearch, active: newSearch))
        #expect(!room.ownsDownload(download, active: nil))
        room.search = newSearch
        #expect(!room.ownsSearch(oldSearch, active: newSearch))
        #expect(room.ownsSearch(newSearch, active: newSearch))
    }

    @Test func requestsReuseTheExactCatalogAndFileCommitWithAnExtraRoomOwnershipCheck() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let source = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"), encoding: .utf8)
        func body(_ start: String, _ end: String) throws -> Substring {
            let first = try #require(source.range(of: start))
            let last = try #require(source.range(of: end, range: first.upperBound..<source.endIndex))
            return source[first.lowerBound..<last.lowerBound]
        }
        let access = try body("private func immersiveSubtitleCatalogAccess(", "private func immersiveSubtitleChoices(")
        for boundary in ["allowsOnlinePlaybackFeatures", "activeEpisodeId == episodeID",
                         "engine.immersiveTrackPicker.ownsSubtitleCatalog(leaseID)",
                         "lookup = subtitleCatalogLookup(for: stream)",
                         "scheduleSubtitleCatalogRefresh(for: stream, manualTitle: manualTitle, canPublish: canPublish)",
                         "requests.ownsSearch(resultID, active: subtitleCatalogMutationID)",
                         "case .direct(let subtitle)", "case .server(let entry)", "onSelected: selected",
                         "if cancellingSearch { cancelSubtitleCatalogRefresh() }",
                         "if cancellingDownload { cancelPendingSubtitleDownload() }"] {
            #expect(access.contains(boundary))
        }
        let search = try body("private func refreshSubtitleCatalog(", "private func refreshYAWFSubtitleCatalog(")
        let yawf = try body("private func refreshYAWFSubtitleCatalog(", "private func scheduleSubtitleDownload(")
        #expect(search.contains("lookup.search(using: service"))
        #expect(search.contains("requestedLanguage == subtitleCatalogLanguage"))
        #expect(yawf.contains("canPublish?() != false && acceptsPlayerLifecycleCallbacks"))
        let download = try body("private func downloadAndSelectSubtitle(", "private func installDownloadedSubtitle(")
        let validation = try #require(download.range(of: "ExternalSubtitleDownloadTransaction.validateAndCommit("))
        let commit = try #require(download.range(of: "try installDownloadedSubtitle("))
        #expect(download[validation.upperBound..<commit.lowerBound].contains("canPublish?() != false && acceptsPlayerLifecycleCallbacks"))
        #expect(download[commit.upperBound...].contains("onSelected?()"))
    }

    private func snapshot(language: SubtitleCatalogLanguage = .french) -> ImmersiveSubtitleCatalog.Snapshot {
        .init(scope: "Season 2, Episode 3", unavailableMessage: "No match", provider: .yawfStream,
              language: language, pendingSearch: nil, pendingDownload: nil, resultID: nil, results: [],
              didSearch: false, message: nil)
    }
}
#endif
