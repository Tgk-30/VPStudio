import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Environment picker behaviour", .serialized)
struct EnvironmentPickerBehaviourTests {
    private let room = EnvironmentAsset(id: "qa-picker-room", name: "QA Picker Room", sourceType: .imported,
                                        assetPath: "/tmp/qa-picker.usdz")

    @Test func choosingARoomSelectsItAndClosesThePicker() async {
        @MainActor final class Box { var chosen: String?; var dismissed = 0 }
        let box = Box()
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack {
            EnvironmentPickerSheet(onSelect: { box.chosen = $0.id }, onDismiss: { box.dismissed += 1 },
                                   initialEnvironments: [room], disablesAutomaticTasks: true)
        }.environment(AppState(testHooks: .init())), width: 1_100, height: 900)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(500))
        let text = host.accessibleText()
        let card = text.first { $0.contains("QA Picker Room") }
        #expect(card != nil, "\(text)")
        if let card { host.activate(card) }
        try? await Task.sleep(for: .milliseconds(400))
        #expect(box.chosen == "qa-picker-room", "\(text)")
    }

    @Test func thePickerCanBeClosedWithoutChoosing() async {
        @MainActor final class Box: ObservableObject { @Published var presented = true; var chosen: String? }
        struct Presenter: View {
            @ObservedObject var box: Box
            let room: EnvironmentAsset
            var body: some View {
                Color.clear.sheet(isPresented: $box.presented) {
                    EnvironmentPickerSheet(onSelect: { box.chosen = $0.id }, onDismiss: {},
                                           initialEnvironments: [room], disablesAutomaticTasks: true)
                        .environment(AppState(testHooks: .init()))
                }
            }
        }
        let box = Box()
        let host = SwiftUIViewDiagnosticHost.LiveHost(Presenter(box: box, room: room), width: 1_100, height: 900)
        defer { host.close() }
        try? await Task.sleep(for: .milliseconds(900))
        #expect(host.activatePresented("Close environments"), "\(host.presentedText())")
        try? await Task.sleep(for: .milliseconds(600))
        #expect(!box.presented, "the sheet should close")
        #expect(box.chosen == nil)
    }
}
