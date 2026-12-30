#if canImport(UIKit)
import Combine
import Foundation
import Observation
import SwiftUI
import Testing
import UIKit
@testable import VPStudio

/// The settings pages that show a stored key. One they could not read must never be deleted by what the page does by
/// itself, and one the viewer clears on purpose must go.
@Suite("Settings pages with a key that cannot be read", .serialized)
@MainActor
struct UnreadableKeyPagesTests {
    private static let first = "fixture-key-first", second = "fixture-key-second"
    nonisolated private static let cloudKeys = [
        SettingsKeys.anthropicApiKey, SettingsKeys.openAIApiKey, SettingsKeys.geminiApiKey,
        SettingsKeys.openRouterApiKey, SettingsKeys.mistralApiKey, SettingsKeys.minimaxApiKey
    ]

    @MainActor @Observable final class Shown {
        var page = true
        var path: [Int] = []
    }
    private struct Frame: View {
        @Bindable var shown: Shown
        let page: AnyView
        var body: some View {
            if shown.page {
                NavigationStack(path: $shown.path) { page.navigationDestination(for: Int.self) { _ in Text("Another page") } }
            }
        }
    }

    @MainActor private struct Page {
        let state: AppState, store: HeldSecretStore, shown: Shown
        let live: SwiftUIViewDiagnosticHost.LiveHost

        /// From top to bottom.
        func fields(secure: Bool = true) -> [UITextField] {
            func all(_ view: UIView) -> [UITextField] {
                ((view as? UITextField).map { [$0] } ?? []) + view.subviews.flatMap { all($0) }
            }
            return all(live.rootView).filter { $0.isSecureTextEntry == secure }
                .sorted { $0.convert($0.bounds, to: nil).minY < $1.convert($1.bounds, to: nil).minY }
        }
        func texts(secure: Bool = true) -> [String] { fields(secure: secure).compactMap { $0.text } }
        func type(_ text: String, into field: UITextField) {
            field.text = text
            field.sendActions(for: .editingChanged)
        }
        func says(_ words: String) -> Bool { live.accessibleText().contains { $0.contains(words) } }
        func reload() { NotificationCenter.default.post(name: .settingsDidChange, object: nil) }
    }

    private func prepare(_ saved: [String: String]) async throws -> (AppState, HeldSecretStore) {
        let store = HeldSecretStore()
        let state = IsolatedAppState.make(database: try await UnreadableChoiceTests.database(), secretStore: store)
        for (key, value) in saved { try await state.settingsManager.setString(key: key, value: value) }
        return (state, store)
    }
    private func mount(_ page: some View, _ state: AppState, _ store: HeldSecretStore) -> Page {
        let shown = Shown()
        return Page(state: state, store: store, shown: shown, live: SwiftUIViewDiagnosticHost.LiveHost(
            Frame(shown: shown, page: AnyView(page)).environment(state), width: 900, height: 2_600))
    }
    /// Without an Ollama address, so that the page shows the chosen provider's field also when its key is missing.
    private func aiPage(_ saved: [String: String], provider: AIProviderKind = .anthropic) async throws -> (AppState, HeldSecretStore) {
        let made = try await prepare(saved)
        try await made.0.settingsManager.setString(key: SettingsKeys.defaultAIProvider, value: provider.rawValue)
        try await made.0.settingsManager.setString(key: SettingsKeys.ollamaEndpoint, value: "")
        return made
    }
    private var ai: AISettingsView { AISettingsView(modelFetcher: AIModelListFetcher { _, _ in [] }) }

    private func eventually(_ condition: () async throws -> Bool) async throws -> Bool {
        let end = ContinuousClock.now + .seconds(20)
        while try await !condition() {
            guard ContinuousClock.now < end else { return false }
            try await Task.sleep(for: .milliseconds(20))
        }
        return true
    }
    /// Longer than a page waits before it saves a typed text.
    private func settle() async throws { try await Task.sleep(for: .seconds(1)) }

    // MARK: - AI Settings

    @Test(.timeLimit(.minutes(2)), arguments: cloudKeys)
    func anAIKeyThatCannotBeReadStaysAsItIsShown(key: String) async throws {
        let provider = try #require(AISettingsWriters.cloudKeyProviders[key])
        let (state, store) = try await aiPage([key: Self.first], provider: provider)
        let page = mount(ai, state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        await store.refuseReads(of: [key])
        page.reload()
        try #require(try await eventually { await store.refusals > 0 })
        try await settle()
        #expect(page.texts().contains(Self.first))
        #expect(try await store.kept(key) == Self.first)
    }

    /// Two reloads at once: the end of one once let the page save what the other could not read.
    @Test(.timeLimit(.minutes(2)))
    func aFailedReadBesideAnotherReloadDeletesNoAIKey() async throws {
        let saved = [SettingsKeys.anthropicApiKey: Self.first, SettingsKeys.openAIApiKey: Self.second]
        let (state, store) = try await aiPage(saved)
        let page = mount(ai, state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        try await settle()
        let one = await store.holdNextRead(of: SettingsKeys.anthropicApiKey)
        page.reload()
        await one.untilReached()
        let two = await store.holdNextRead(of: SettingsKeys.anthropicApiKey, thenFails: true)
        page.reload()
        await two.untilReached()
        try await settle()
        two.release()
        one.release()
        try await settle()
        #expect(page.texts().contains(Self.first))
        for (key, value) in saved { #expect(try await store.kept(key) == value, "\(key)") }
    }

    /// The page's other values are not saved while any reload still runs.
    @Test(.timeLimit(.minutes(2)))
    func theEndOfOneReloadDoesNotLetTheOtherSaveADefaultAddress() async throws {
        let key = SettingsKeys.ollamaEndpoint, address = "https://fixture.invalid"
        let (state, store) = try await aiPage([SettingsKeys.anthropicApiKey: Self.first]), database = state.database
        try await state.settingsManager.setString(key: key, value: address)
        let page = mount(ai, state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        try await settle()
        let one = await store.holdNextRead(of: SettingsKeys.anthropicApiKey)
        page.reload()
        await one.untilReached()
        let two = await store.holdNextRead(of: SettingsKeys.anthropicApiKey)
        page.reload()
        await two.untilReached()
        one.release()
        try await settle()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(key)) }
        two.release()
        try await settle()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await database.getSetting(key: key) == address)
    }

    @Test(.timeLimit(.minutes(2)))
    func anOlderReloadDoesNotBringBackAnOldAIKey() async throws {
        let key = SettingsKeys.anthropicApiKey
        let (state, store) = try await aiPage([key: Self.first])
        let older = await store.holdNextRead(of: key)
        let page = mount(ai, state, store)
        defer { page.live.close() }
        await older.untilReached()
        try await state.settingsManager.setString(key: key, value: Self.second)
        page.reload()
        try #require(try await eventually { page.texts().contains(Self.second) }, "\(page.live.accessibleText())")
        older.release()
        try await settle()
        #expect(page.texts().contains(Self.second))
        #expect(try await store.kept(key) == Self.second)
    }

    /// Four saved keys are one more than the page takes now. A refused change must not cost the key it was made to.
    @Test(.timeLimit(.minutes(2)))
    func aRefusedChangeKeepsTheSavedKey() async throws {
        let key = SettingsKeys.anthropicApiKey
        let (state, store) = try await aiPage(Dictionary(uniqueKeysWithValues: Self.cloudKeys.prefix(4).map { ($0, Self.first) }))
        let page = mount(ai, state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        page.type(Self.second, into: try #require(page.fields().first))
        try #require(try await eventually { page.says(AISettingsPolicy.cloudProviderLimitMessage) }, "\(page.live.accessibleText())")
        try await settle()
        #expect(try await store.kept(key) == Self.first)
        #expect(page.texts().contains(Self.first))
    }

    // MARK: - Switches that let a request out

    private func shown(_ name: String, _ page: Page) -> String? {
        SwiftUIViewDiagnosticHost.elements(page.live.rootView).first { $0.accessibilityLabel == name }?.accessibilityValue
    }

    /// Home asks the AI provider when this page says that a switch changed, so what the page only read is no change.
    @Test(.timeLimit(.minutes(2)))
    func anUnreadAutoGenerateSwitchStaysAsItIsShown() async throws {
        let key = SettingsKeys.aiAutoGenerate, name = "Auto-generate recommendations", row = "Show AI Curated Row"
        let (state, store) = try await aiPage([SettingsKeys.anthropicApiKey: Self.first]), database = state.database
        try await state.settingsManager.setBool(key: SettingsKeys.discoverAIRecommendationsEnabled, value: true)
        try await state.settingsManager.setBool(key: key, value: false)
        let saved = try await database.getSetting(key: key)
        var changes = 0
        let watch = NotificationCenter.default.publisher(for: .discoverAISettingsDidChange).sink { _ in changes += 1 }
        defer { watch.cancel() }
        let page = mount(ai, state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        try await settle()
        let off = try #require(shown(name, page))
        try #require(shown(row, page) != off)

        // Read by the same reload: once it shows, the reload has begun.
        try await state.settingsManager.setString(key: SettingsKeys.anthropicApiKey, value: Self.second)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(key)) }
        page.reload()
        try #require(try await eventually { page.texts().contains(Self.second) }, "\(page.live.accessibleText())")
        try await settle()
        #expect(shown(name, page) == off)
        #expect(changes == 0)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await database.getSetting(key: key) == saved)

        // The viewer's own change is saved and told to Home.
        #expect(page.live.activate(name))
        #expect(try await eventually { try await state.settingsManager.getBool(key: key) })
        #expect(try await eventually { changes == 1 })
    }

    @Test(.timeLimit(.minutes(2)))
    func anUnreadSubtitleSearchSwitchStaysAsItIsShown() async throws {
        let key = SettingsKeys.subtitleAutoSearch, name = "Auto-Search Subtitles"
        let (state, store) = try await prepare([:]), database = state.database
        try await state.settingsManager.setBool(key: key, value: false)
        let saved = try await database.getSetting(key: key)
        let page = mount(SubtitleSettingsView(), state, store)
        defer { page.live.close() }
        try #require(try await eventually { shown(name, page) != nil }, "\(page.live.accessibleText())")
        try await settle()
        let off = shown(name, page)
        // The page reads again when the viewer comes back to it.
        page.shown.path = [1]
        // On a busy Mac the other page is there while this one has not left yet, and a page that never left does not read.
        try #require(try await eventually { page.says("Another page") && shown(name, page) == nil }, "\(page.live.accessibleText())")
        try await settle()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(key)) }
        page.shown.path = []
        try #require(try await eventually { page.says(AppError.savedDataMessage) }, "\(page.live.accessibleText())")
        try await settle()
        #expect(shown(name, page) == off)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await database.getSetting(key: key) == saved)
        // Pressed by the viewer it shows the other value, so "off" above was off.
        #expect(page.live.activate(name))
        #expect(try await eventually { try await state.settingsManager.getBool(key: key) })
        #expect(try await eventually { shown(name, page) != off })
    }

    /// Nothing is requested while the switch is unread, so the page must not show "on". It is on once it can be read.
    @Test(.timeLimit(.minutes(2)), arguments: [SettingsKeys.aiAutoGenerate, SettingsKeys.subtitleAutoSearch])
    func aSwitchThatWasNeverReadIsShownOffUntilItIsRead(key: String) async throws {
        let isAI = key == SettingsKeys.aiAutoGenerate
        let name = isAI ? "Auto-generate recommendations" : "Auto-Search Subtitles"
        let line = "This setting can't be read right now. Nothing is requested automatically."
        let (state, store) = try await aiPage([SettingsKeys.anthropicApiKey: Self.first]), database = state.database
        try await state.settingsManager.setBool(key: SettingsKeys.discoverAIRecommendationsEnabled, value: true)
        try await state.settingsManager.setBool(key: key, value: true)
        let saved = try await database.getSetting(key: key)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(key)) }
        let page = isAI ? mount(ai, state, store) : mount(SubtitleSettingsView(), state, store)
        defer { page.live.close() }
        func isDisabled() -> Bool? {
            SwiftUIViewDiagnosticHost.elements(page.live.rootView).first { $0.accessibilityLabel == name }?
                .accessibilityTraits.contains(.notEnabled)
        }
        #expect(try await eventually { page.says(line) }, "\(page.live.accessibleText())")
        try await settle()
        let unread = try #require(shown(name, page))
        #expect(isDisabled() == true)

        // Nobody tells the page: it reads again by itself.
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await eventually { !page.says(line) && isDisabled() == false }, "\(page.live.accessibleText())")
        #expect(shown(name, page) != unread)
        try await settle()
        #expect(try await database.getSetting(key: key) == saved)
    }

    // MARK: - A field that was empty because it could not be read

    @Test(.timeLimit(.minutes(2)))
    func aCharacterTypedAndRemovedDoesNotDeleteAnUnreadAIKey() async throws {
        let key = SettingsKeys.anthropicApiKey
        let (state, store) = try await aiPage([key: Self.first])
        await store.refuseReads(of: [key])
        let page = mount(ai, state, store)
        defer { page.live.close() }
        try #require(try await eventually { await store.refusals > 0 && !page.fields().isEmpty }, "\(page.live.accessibleText())")
        try await settle()
        page.type("x", into: try #require(page.fields().first))
        // Offered only for a filled field: the character has arrived.
        try #require(try await eventually { page.says("Delete API Key") }, "\(page.live.accessibleText())")
        page.type("", into: try #require(page.fields().first))
        try await settle()
        #expect(try await store.kept(key) == Self.first)
    }

    @Test(.timeLimit(.minutes(2)))
    func aCharacterTypedAndRemovedDoesNotDeleteAnUnreadTraktID() async throws {
        let key = SettingsKeys.traktClientId
        let (state, store) = try await prepare([key: Self.first])
        await store.refuseReads(of: [key])
        let page = mount(TraktSettingsView(initialShowAdvanced: true), state, store)
        defer { page.live.close() }
        try #require(try await eventually { await store.refusals > 0 && !page.fields(secure: false).isEmpty })
        try await settle()
        page.type("x", into: try #require(page.fields(secure: false).first))
        try await Task.sleep(for: .milliseconds(100))
        page.type("", into: try #require(page.fields(secure: false).first))
        try await Task.sleep(for: .milliseconds(100))
        // The store works again before the typed text would have been saved. The removed character must not follow.
        await store.refuseReads(of: [])
        try await settle()
        #expect(try await store.kept(key) == Self.first)
        page.reload()
        #expect(try await eventually { page.texts(secure: false).contains(Self.first) })
        try await settle()
        #expect(try await store.kept(key) == Self.first)
    }

    // MARK: - Clearing on purpose

    @Test(.timeLimit(.minutes(2)), arguments: [SettingsKeys.anthropicApiKey, SettingsKeys.traktClientId], [false, true])
    func aKeyClearedOnPurposeIsDeleted(key: String, closesAtOnce: Bool) async throws {
        let isAI = key == SettingsKeys.anthropicApiKey
        let (state, store) = try await aiPage([key: Self.first])
        let page = isAI ? mount(ai, state, store) : mount(TraktSettingsView(initialShowAdvanced: true), state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts(secure: isAI).contains(Self.first) }, "\(page.live.accessibleText())")
        page.type("", into: try #require(page.fields(secure: isAI).first { $0.text == Self.first }))
        if closesAtOnce {
            try await Task.sleep(for: .milliseconds(100))
            page.shown.page = false
        }
        #expect(try await eventually { try await store.kept(key) == nil })
        #expect(try await state.settingsManager.getString(key: key) == nil)
    }

    // MARK: - Movie & TV Metadata

    /// The TMDB field is the upper one.
    private func metadataField(_ key: String, _ page: Page) throws -> UITextField {
        let fields = page.fields()
        try #require(fields.count == 2, "\(fields.count) fields")
        return fields[key == SettingsKeys.tmdbApiKey ? 0 : 1]
    }
    private func save(_ text: String, _ key: String, _ page: Page) async throws {
        _ = try await eventually { page.fields().count == 2 }
        page.type(text, into: try metadataField(key, page))
        try #require(try await eventually { page.says("Unsaved changes") }, "\(page.live.accessibleText())")
        #expect(page.live.activate("Save changes"))
    }

    @Test(.timeLimit(.minutes(2)), arguments: [
        [SettingsKeys.tmdbApiKey, SettingsKeys.omdbApiKey], [SettingsKeys.omdbApiKey, SettingsKeys.tmdbApiKey]
    ])
    func savingOneCatalogueKeyKeepsTheOneThatCouldNotBeRead(keys: [String]) async throws {
        let unread = keys[0], other = keys[1]
        let (state, store) = try await prepare([unread: Self.first])
        await store.refuseReads(of: [unread])
        let page = mount(MetadataSettingsView(), state, store)
        defer { page.live.close() }
        try #require(try await eventually { await store.refusals > 0 && page.fields().count == 2 }, "\(page.live.accessibleText())")
        try await settle()
        try await save(Self.second, other, page)
        #expect(try await eventually { try await store.kept(other) == Self.second })
        try await settle()
        #expect(try await store.kept(unread) == Self.first)
        // The one just saved is known, so clearing it on purpose works.
        try await save("", other, page)
        #expect(try await eventually { try await store.kept(other) == nil })
        try await settle()
        #expect(try await store.kept(unread) == Self.first)
    }

    @Test(.timeLimit(.minutes(2)))
    func savingAKeyKeepsAPlanThatCouldNotBeRead() async throws {
        let (state, store) = try await prepare([:]), database = state.database, plan = SettingsKeys.tmdbProviderPlan
        try await state.settingsManager.setString(key: plan, value: MetadataProviderPlan.paid.rawValue)
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(plan)) }
        let page = mount(MetadataSettingsView(), state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.says(AppError.savedDataMessage) }, "\(page.live.accessibleText())")
        try await save(Self.second, SettingsKeys.omdbApiKey, page)
        #expect(try await eventually { try await store.kept(SettingsKeys.omdbApiKey) == Self.second })
        try await settle()
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        #expect(try await database.getSetting(key: plan) == MetadataProviderPlan.paid.rawValue)
    }

    @Test(.timeLimit(.minutes(2)))
    func nothingIsSavedBeforeTheCatalogueKeysAreRead() async throws {
        let key = SettingsKeys.tmdbApiKey
        let (state, store) = try await prepare([key: Self.first])
        let read = await store.holdNextRead(of: key)
        let page = mount(MetadataSettingsView(), state, store)
        defer { page.live.close() }
        await read.untilReached()
        let saves = await store.saves
        try await save(Self.second, SettingsKeys.omdbApiKey, page)
        try await settle()
        #expect(await store.saves == saves)
        read.release()
        #expect(try await eventually { page.texts().contains(Self.first) })
        #expect(try await store.kept(key) == Self.first)
    }

    /// The page reads again when the viewer comes back to it.
    @Test(.timeLimit(.minutes(2)))
    func aFailedSecondReadOfTheCatalogueKeysSavesNothingAway() async throws {
        let key = SettingsKeys.tmdbApiKey
        let (state, store) = try await prepare([key: Self.first])
        let page = mount(MetadataSettingsView(), state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        page.shown.path = [1]
        try #require(try await eventually { page.says("Another page") }, "\(page.live.accessibleText())")
        try await settle()
        await store.refuseReads(of: [key])
        page.shown.path = []
        try #require(try await eventually { await store.refusals > 0 && !page.says("Another page") }, "\(page.live.accessibleText())")
        try await settle()
        try await save(Self.second, SettingsKeys.omdbApiKey, page)
        #expect(try await eventually { try await store.kept(SettingsKeys.omdbApiKey) == Self.second })
        try await settle()
        #expect(try await store.kept(key) == Self.first)
    }

    // MARK: - Setup wizard

    private func wizard(omdb: String = "", tmdb: String = "", omdbPlan: MetadataProviderPlan = .free,
                        tmdbPlan: MetadataProviderPlan = .free) -> SetupWizardView {
        SetupWizardView(initialStep: SetupWizardStepIndex.catalog, initialOMDbApiKey: omdb, initialTMDbApiKey: tmdb,
                        initialOMDbPlan: omdbPlan, initialTMDbPlan: tmdbPlan)
    }
    private func pressContinue(_ page: Page) async throws {
        try #require(try await eventually { page.says("Continue") }, "\(page.live.accessibleText())")
        #expect(page.live.activate("Continue"))
    }

    @Test(.timeLimit(.minutes(2)))
    func leavingTheCatalogueStepBeforeItWasReadClearsNothing() async throws {
        let free = MetadataProviderPlan.free.rawValue, paid = MetadataProviderPlan.paid.rawValue
        try #require(free != paid)
        let (state, store) = try await prepare([
            SettingsKeys.omdbApiKey: Self.first, SettingsKeys.omdbProviderPlan: paid, SettingsKeys.tmdbProviderPlan: paid
        ])
        let read = await store.holdNextRead(of: SettingsKeys.omdbApiKey)
        let page = mount(wizard(tmdb: Self.second), state, store)
        defer { page.live.close() }
        await read.untilReached()
        try await pressContinue(page)
        #expect(try await eventually { try await store.kept(SettingsKeys.tmdbApiKey) == Self.second })
        try await settle()
        #expect(try await store.kept(SettingsKeys.omdbApiKey) == Self.first)
        #expect(try await state.database.getSetting(key: SettingsKeys.omdbProviderPlan) == paid)
        #expect(try await state.database.getSetting(key: SettingsKeys.tmdbProviderPlan) == paid)
        read.release()
    }

    /// Both keys and an AI provider are given, so that the step deletes no row: the fixture's view can't do that.
    private func finishWithUnreadPlan(_ plan: String, saved: MetadataProviderPlan, chosen: MetadataProviderPlan) async throws -> String? {
        let (state, store) = try await prepare([plan: saved.rawValue]), database = state.database
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.away(plan)) }
        let page = mount(SetupWizardView(
            initialStep: SetupWizardStepIndex.catalog, initialOMDbApiKey: Self.first, initialTMDbApiKey: Self.second,
            initialOMDbPlan: chosen, initialTMDbPlan: chosen, initialSelectedAIProvider: .openRouter), state, store)
        defer { page.live.close() }
        try await settle()
        try await pressContinue(page)
        // The provider is saved after the plans.
        #expect(try await eventually {
            try await database.getSetting(key: SettingsKeys.defaultAIProvider) == AIProviderOption.openRouter.rawValue
        }, "\(page.live.accessibleText())")
        try await database.writeInTransaction { try $0.execute(sql: UnreadableSetting.back) }
        return try await database.getSetting(key: plan)
    }

    @Test(.timeLimit(.minutes(2)), arguments: [SettingsKeys.omdbProviderPlan, SettingsKeys.tmdbProviderPlan])
    func finishingTheCatalogueStepKeepsAnUnreadPlan(plan: String) async throws {
        #expect(try await finishWithUnreadPlan(plan, saved: .paid, chosen: .free) == MetadataProviderPlan.paid.rawValue)
        // One the viewer chose is saved, read or not.
        #expect(try await finishWithUnreadPlan(plan, saved: .free, chosen: .paid) == MetadataProviderPlan.paid.rawValue)
    }

    @Test(.timeLimit(.minutes(2)))
    func aCatalogueKeyClearedOnPurposeInTheWizardIsDeleted() async throws {
        let (state, store) = try await prepare([SettingsKeys.tmdbApiKey: Self.first, SettingsKeys.omdbApiKey: Self.second])
        let page = mount(wizard(), state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.texts().contains(Self.first) }, "\(page.live.accessibleText())")
        try await settle()
        page.type("", into: try #require(page.fields().first { $0.text == Self.first }))
        try await Task.sleep(for: .milliseconds(100))
        try await pressContinue(page)
        #expect(try await eventually { try await store.kept(SettingsKeys.tmdbApiKey) == nil })
        #expect(try await store.kept(SettingsKeys.omdbApiKey) == Self.second)
    }

    /// The wizard opens with no AI provider and does not show the saved one, so "none" there is not a choice.
    @Test(.timeLimit(.minutes(2)))
    func runningSetupAgainKeepsTheSavedAIProvider() async throws {
        let saved = AIProviderKind.openAI.rawValue
        let (state, store) = try await prepare([SettingsKeys.defaultAIProvider: saved])
        let page = mount(wizard(tmdb: Self.first), state, store)
        defer { page.live.close() }
        try await settle()
        try await pressContinue(page)
        try #require(try await eventually { page.says("Skip for Now") }, "\(page.live.accessibleText())")
        #expect(try await store.kept(SettingsKeys.tmdbApiKey) == Self.first)
        #expect(try await state.settingsManager.getString(key: SettingsKeys.defaultAIProvider) == saved)
    }

    /// A first launch: nothing saved, one key typed, on to the next step.
    @Test(.timeLimit(.minutes(2)))
    func aFirstLaunchSavesTheTypedKeyAndGoesOn() async throws {
        let (state, store) = try await prepare([:])
        let page = mount(wizard(), state, store)
        defer { page.live.close() }
        try #require(try await eventually { page.says("Skip for Now") && !page.fields().isEmpty }, "\(page.live.accessibleText())")
        try await settle()
        page.type(Self.first, into: try #require(page.fields().first))
        try await pressContinue(page)
        // The next step has no key yet either, so its button says this again.
        #expect(try await eventually { page.says("Skip for Now") }, "\(page.live.accessibleText())")
        #expect(try await store.kept(SettingsKeys.tmdbApiKey) == Self.first)
        #expect(try await store.kept(SettingsKeys.omdbApiKey) == nil)
        for plan in [SettingsKeys.omdbProviderPlan, SettingsKeys.tmdbProviderPlan] {
            #expect(try await state.database.getSetting(key: plan) == MetadataProviderPlan.free.rawValue)
        }
        #expect(try await state.database.getSetting(key: SettingsKeys.defaultAIProvider) == nil)
    }
}
#endif
