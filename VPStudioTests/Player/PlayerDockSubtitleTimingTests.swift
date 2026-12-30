import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Quick subtitle timing in the dock")
struct PlayerDockSubtitleTimingTests {
    private typealias Timing = PlayerDockSubtitleTiming
    private typealias Choice = PlayerDockSubtitles.Choice

    private func row(_ id: Choice.ID, selected: Bool = true) -> Choice {
        Choice(id: id, track: .init(name: "English", language: "en"), selected: selected,
               select: { Issue.record("Timing must not change tracks"); return false })
    }

    @Test func requiresOneLiveSelectionAndRetiresOnTrackReplacement() throws {
        func target(_ choices: [Choice], revision: UInt64 = 3) -> Timing.Target? {
            Timing.Target(choices: choices, revision: revision)
        }
        #expect(target([]) == nil)
        #expect(target([row(.native("5"), selected: false)]) == nil)
        #expect(target([row(.bitmap(5))]) == nil)
        #expect(target([row(.native("5")), row(.loaded(5))]) == nil)
        let current = try #require(target([row(.loaded(5))]))
        #expect(target([row(.loaded(5))], revision: 4) != current)
        #expect(target([row(.native("5"))]) != current)
        #expect(target([row(.compatibility("5"))]) != current)
        #expect(target([row(.loaded(4))]) != current)
        #expect(target([row(.native("5"), selected: false), row(.loaded(5))]) == current)
    }

    @Test func nudgesAccumulateInTheDirectionShownAndStopAtBothLimits() throws {
        let target = try #require(Timing.Target(choices: [row(.native("1"))], revision: 1))
        var current = 0
        var writes = 0
        func press(_ action: Timing.Action) {
            Timing.apply(action, current: current, scope: .title) { value in
                guard let value else { Issue.record("Title must receive an explicit offset"); return }
                current = value
                writes += 1
            }
        }
        func snapshot() -> Timing {
            .init(target: target, track: "English", milliseconds: current, scope: .title) { press($0) }
        }
        let initial = snapshot()
        #expect(!initial.canReset && initial.reading == "No offset")
        for _ in 0..<5 { initial.perform(.earlier) }
        #expect(current == 500 && snapshot().reading == "0.5s earlier")
        for _ in 0..<10 { initial.perform(.later) }
        #expect(current == -500 && snapshot().reading == "0.5s later")
        for _ in 0..<200 { initial.perform(.later) }
        #expect(current == -10_000 && writes == 110)
        for _ in 0..<250 { initial.perform(.earlier) }
        #expect(current == 10_000 && writes == 310)
        initial.perform(.reset)
        initial.perform(.reset)
        initial.perform(.retry(UUID()))
        #expect(current == 0 && writes == 311)
    }

    @Test func explicitZeroAndRestoringAnInheritedOffsetAreDifferentActions() throws {
        let target = try #require(Timing.Target(choices: [row(.loaded(0))], revision: 2))
        var changes: [Int?] = []
        func press(_ action: Timing.Action, override: Int?) {
            let panel = Timing(target: target, track: "English", milliseconds: override ?? -100,
                scope: .track(usesTitleDefault: override == nil)) { _ in }
            #expect(panel.canReset == (override != nil))
            #expect(panel.restoresTitle)
            Timing.apply(action, current: panel.milliseconds, scope: panel.scope) { changes.append($0) }
        }
        press(.reset, override: nil)
        #expect(changes.isEmpty)
        press(.earlier, override: nil)
        #expect(changes == [0])
        press(.reset, override: 0)
        #expect(changes == [0, nil])
        Timing.apply(.reset, current: 300, scope: .session) { changes.append($0) }
        #expect(changes == [0, nil, 0])
    }

    @Test func dockActionsRevalidateVisitAndTimingScopeBeforeWriting() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent()
            .deletingLastPathComponent().deletingLastPathComponent()
        let text = try String(contentsOf: root.appendingPathComponent("VPStudio/Views/Windows/Player/PlayerView.swift"),
                              encoding: .utf8)
        let start = try #require(text.range(of: "private func dockSubtitleTiming("))
        let end = try #require(text.range(of: "private var selectableAVSubtitleOptions:", range: start.upperBound..<text.endIndex))
        let section = text[start.upperBound..<end.lowerBound]
        #expect(section.contains("ownsDockSubtitleVisit(visit) && canOfferDockSubtitles && canAdjustSubtitleSync"))
        #expect(section.contains("Timing.Target(choices: dockSubtitleChoices, revision: engine.subtitleTranslationRevision) == target"))
        #expect(section.contains("guard ownsTarget(), subtitleTitleDefaultSave.phase(for: selection) != .saving"))
        #expect(section.contains("let live = engine.externalSubtitleTiming(for: selection)"))
        #expect(section.contains("engine.setExternalSubtitleTiming($0, for: selection)"))
        #expect(!section.contains("saveExternalSubtitleTimingAsTitleDefault"))
        #expect(section.contains("guard ownsTarget(), engine.selectedSubtitleTrack < 0, key == subtitleSyncTitleKey"))
        #expect(section.contains("nativeApplePlayer.retryIndexedSubtitleTiming(id, for: avPlayer)"))
        #expect(section.contains("applySubtitleOffset(value)"))
    }

    /// Subtitle Sync says why no line can be matched, in the place of the button that would do it.
    @Test func thePageSaysWhyNoLineCanBeMatched() throws {
        for (id, wait) in [(Choice.ID.native("1"), "Only for subtitle files"), (.loaded(0), "Getting ready")] {
            let target = try #require(Timing.Target(choices: [row(id)], revision: 1))
            let timing = Timing(target: target, track: "English", milliseconds: 0, scope: .title, perform: { _ in })
            #expect(timing.matchWait == wait)
            #expect(PlayerDockText.translatedTitles.contains(wait), "\(wait) is only in English")
        }
    }

    #if os(visionOS)
    @Test func compactPageFitsWithLargeTextAndKeepsControlsSteadyDuringRetry() throws {
        let loaded = row(.loaded(0))
        let native = row(.native("1"))
        let failure = UUID()
        for (name, window, size) in [
            ("regular", CGSize(width: 920, height: 540), DynamicTypeSize.large),
            ("short", CGSize(width: 320, height: 340), .large),
            ("large", CGSize(width: 424, height: 380), .xxxLarge),
            ("narrowAX", CGSize(width: 320, height: 340), .accessibility5),
            ("wideAX", CGSize(width: 940, height: 560), .accessibility5)
        ] {
            let limit = PlayerToolsMenuSize(container: window, usesAccessibilityText: size.isAccessibilitySize)
            func render(_ key: String, _ choice: Choice, scope: Timing.Scope = .title, value: Int = 500,
                        state: IndexedSubtitleTimingLoadState = .idle, online: Bool = true,
                        list: Bool = false, stale: Bool = false, off: Bool = false, query: String? = nil) throws -> UIImage {
                let target = try #require(Timing.Target(choices: [row(choice.id)], revision: 9))
                let page = Timing.Target(choices: [choice], revision: stale ? 8 : 9)
                let track = name == "regular" ? "English" : "Portuguese (Brazil) · Signs and songs · Extended edition"
                let timing = Timing(target: target, track: track, milliseconds: value, scope: scope, state: state,
                    perform: { _ in Issue.record("Unexpected timing action") })
                let extra = (1..<PlayerTrackFilter.minimumTrackCount).map { id in
                    Choice(id: .loaded(id), track: .init(name: "French", language: "fr"),
                           selected: false, select: { Issue.record(); return false })
                }
                let tracks = [choice] + (query == nil ? [] : extra)
                let panel = PlayerDockSubtitles(choices: tracks, isOff: off, canFind: online, container: window,
                    choose: { _ in Issue.record() }, turnOff: { Issue.record() }, manage: { Issue.record() },
                    find: { Issue.record() }, close: { Issue.record() }, timing: off ? nil : timing,
                    syncTarget: list ? nil : page, query: query)
                let image = try #require(ImageRenderer(content: panel.environment(\.dynamicTypeSize, size)
                    .environment(\.colorScheme, .dark)).uiImage)
                #expect(image.size.width <= limit.maxWidth && image.size.height <= limit.maxHeight)
                #expect(image.size.height >= 3 * VPSpace.minTapTarget)
                if let path = ProcessInfo.processInfo.environment["VPSTUDIO_DOCK_OUT"] {
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: path)
                        .appendingPathComponent("\(name)-\(key).png"))
                }
                return image
            }
            let list = try render("list", native, list: true)
            let stale = try render("retired", native, stale: true)
            #expect(stale.pngData() == list.pngData())
            _ = try render("offline", loaded, scope: .track(usesTitleDefault: true), online: false, list: true)
            _ = try render("off", row(.native("1"), selected: false), list: true, off: true)
            _ = try render("filter", native, list: true, query: "English")
            let sync = try render("sync", native)
            let loading = try render("loading", native, state: .loading)
            let retry = try render("retry", native, state: .failed(failure))
            #expect(sync.size == loading.size && sync.size == retry.size)
            #expect(sync.pngData() != loading.pngData() && loading.pngData() != retry.pngData())
            let zero = try render("session", native, scope: .session, value: 0)
            let inherited = try render("default", loaded, scope: .track(usesTitleDefault: true), value: -600)
            let early = try render("earliest", loaded, scope: .track(usesTitleDefault: false), value: 10_000)
            let late = try render("latest", loaded, scope: .track(usesTitleDefault: false), value: -10_000)
            #expect([zero, inherited, early, late].allSatisfy { $0.size == sync.size })
        }
    }
    #endif
}
