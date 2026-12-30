import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Quick Jump layout")
struct QuickJumpLayoutTests {
    #if canImport(UIKit)
    @Test func resultsWrapWithoutWideningTheSheet() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_QUICK_JUMP_RENDER_OUTPUT"]
        var activated = false
        func picture(_ name: String, _ rows: [QuickJump], width: CGFloat, size: DynamicTypeSize, dark: Bool = true) throws -> CGFloat {
            var appearance = VPAppearancePreferences()
            appearance.theme = .midnight
            let content = QuickJumpRows(rows: rows, active: rows.first, appearance: appearance) { _ in activated = true }
                .frame(width: width)
                .padding(16)
                .background(dark ? Color.black : Color.white)
                .environment(\.colorScheme, dark ? .dark : .light)
                .environment(\.dynamicTypeSize, size)
            let renderer = ImageRenderer(content: content)
            let image = try #require(renderer.uiImage)
            #expect(abs(image.size.width - width - 32) < 1)
            #expect(image.size.height >= CGFloat(rows.count) * VPSpace.minTapTarget)
            if let output {
                let file = URL(fileURLWithPath: output).appendingPathComponent("\(name).png")
                try #require(image.pngData()).write(to: file)
            }
            return image.size.height
        }
        func results(_ text: String) -> [QuickJump] {
            QuickJump.results(text, preferences: .init(), canSaveTheme: true)
        }
        let initial = Array(results("").prefix(10))
        _ = try picture("places", initial, width: 550, size: .large)
        _ = try picture("theme", results("theme"), width: 504, size: .large, dark: false)
        _ = try picture("captions", results("captions"), width: 380, size: .large)
        let title = results("Bleach: Thousand-Year Blood War (2022) Season 2 Episode 4")
        let standard = try picture("title", title, width: 356, size: .large)
        let large = try picture("large", title, width: 356, size: .accessibility5)
        #expect(large > standard)
        _ = try picture("settings", [.setting(.debrid), .theme(.midnight), .list(.history)], width: 360, size: .accessibility3)
        _ = try picture("hidden", [], width: 388, size: .large)
        #expect(!activated)
    }

    @Test func everyGuidePageFitsRegularAndAccessibleWidths() throws {
        let output = ProcessInfo.processInfo.environment["VPSTUDIO_QUICK_JUMP_RENDER_OUTPUT"]
        for lesson in QuickJumpLesson.allCases {
            _ = try #require(UIImage(systemName: lesson.icon))
            for large in [false, true] {
                var prefs = VPNavigationPreferences()
                prefs.setVisible(!large, for: .library)
                let width: CGFloat = large ? 360 : 498
                let card = QuickJumpLessonCard(lesson: lesson, preferences: prefs) { _ in Issue.record("Unexpected action") }
                    .frame(width: width)
                    .padding(24)
                    .background(VPColor.abyss)
                    .environment(\.colorScheme, .dark)
                    .environment(\.dynamicTypeSize, large ? .accessibility5 : .large)
                let image = try #require(ImageRenderer(content: card).uiImage)
                #expect(abs(image.size.width - width - 48) < 1)
                #expect(image.size.height > 180)
                if let output {
                    let name = "\(lesson)-\(large ? "large" : "regular").png"
                    try #require(image.pngData()).write(to: URL(fileURLWithPath: output).appendingPathComponent(name))
                }
            }
        }
    }
    #endif
}
