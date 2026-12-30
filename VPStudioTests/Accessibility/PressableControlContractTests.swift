import CoreMedia
import Foundation
import Testing
@testable import VPStudio

/// Regressions found by pressing the mounted app's controls.
@Suite("Pressable controls")
struct PressableControlContractTests {
    private static let root = TestSourceTree.url(#filePath)
        .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()

    private static func sources() throws -> [(name: String, lines: [String])] {
        let views = root.appendingPathComponent("VPStudio/Views")
        let files = FileManager.default.enumerator(at: views, includingPropertiesForKeys: nil)?
            .compactMap { $0 as? URL }.filter { $0.pathExtension == "swift" } ?? []
        return try files.map { ($0.lastPathComponent, try String(contentsOf: $0, encoding: .utf8)
            .components(separatedBy: "\n").map { $0.trimmingCharacters(in: .whitespaces) }) }
    }

    @Test func noButtonDiscardsItsOwnAccessibilityAction() throws {
        let files = try Self.sources()
        try #require(files.count > 100)
        var offenders: [String] = []
        for file in files {
            for (index, line) in file.lines.enumerated() where line.hasPrefix(".buttonStyle(") {
                // Only this button's own modifier chain, not a later view.
                for next in file.lines.dropFirst(index + 1).prefix(12) {
                    guard next.hasPrefix(".") || next.hasPrefix("//") || next.hasPrefix("#") else { break }
                    if next.hasPrefix(".accessibilityElement(children: .ignore)") { offenders.append("\(file.name):\(index + 1)") }
                }
            }
        }
        #expect(offenders.isEmpty, "Ignoring a button's children also removes its trait and action: \(offenders)")
    }

    @Test func borderedButtonsDoNotHideLightTextOnALightTint() throws {
        var offenders: [String] = []
        for file in try Self.sources() {
            for (index, line) in file.lines.enumerated()
            where line.hasPrefix(".buttonStyle(.bordered)") || line.hasPrefix(".buttonStyle(.borderedProminent)") {
                guard let next = file.lines.dropFirst(index + 1).first else { continue }
                if [".tint(.white)", ".tint(VPColor.textPrimary)", ".tint(VPColor.neutral)"].contains(next) {
                    offenders.append("\(file.name):\(index + 1)")
                }
            }
        }
        #expect(offenders.isEmpty, "\(offenders)")
    }

    @Test func maskedNativeCaptionLeavesNoBackgroundBehindTheAppsOwn() throws {
        let rule = try #require(NativeEmbeddedCaptionPolicy.nativeWebVTTMaskRule())
        let attributes = rule.textMarkupAttributes
        for key in [kCMTextMarkupAttribute_ForegroundColorARGB, kCMTextMarkupAttribute_BackgroundColorARGB,
                    kCMTextMarkupAttribute_CharacterBackgroundColorARGB] {
            #expect((attributes[key as String] as? [NSNumber])?.first?.doubleValue == 0)
        }
        // The system's caption window is sized by the text inside it.
        let size = try #require(attributes[kCMTextMarkupAttribute_RelativeFontSize as String] as? NSNumber)
        #expect(size.doubleValue > 0 && size.doubleValue <= 1)
    }

    @Test @MainActor func simklIsOfferedOnlyToRemoveASavedSignIn() {
        var snapshot = SettingsStatusSnapshot()
        #expect(SettingsStatusFormatter.status(for: .simkl, snapshot: snapshot).message != SettingsStatusFormatter.savedSimklSignIn)
        snapshot.hasSimklCredentials = true
        #expect(SettingsStatusFormatter.status(for: .simkl, snapshot: snapshot).message == SettingsStatusFormatter.savedSimklSignIn)
    }
}
