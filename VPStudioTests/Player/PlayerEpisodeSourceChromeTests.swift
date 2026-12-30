import Foundation
import SwiftUI
import Testing
#if canImport(UIKit)
import UIKit
#endif
@testable import VPStudio

@MainActor
@Suite("Episode source start and recovery chrome")
struct PlayerEpisodeSourceChromeTests {
    @Test func compactStartPositionLeavesMoreRoomForVersions() throws {
        let old = try capture(PreviousStartOptions(), name: "before-start-largest")
        let strict = try capture(PlayerEpisodeSourceStartOptions(startsFromBeginning: .constant(false),
            requiresSavedPosition: true), name: "saved-only-largest")
        let optional = try capture(PlayerEpisodeSourceStartOptions(startsFromBeginning: .constant(false)),
            name: "resume-if-available-largest")
        let beginning = try capture(PlayerEpisodeSourceStartOptions(startsFromBeginning: .constant(true),
            requiresSavedPosition: true), name: "from-beginning-largest")
        for result in [strict, optional, beginning] {
            #expect(result.width == old.width && old.height - result.height >= 60)
        }
        print("QA_SOURCE_CHROME old=\(old.height) strict=\(strict.height) optional=\(optional.height) beginning=\(beginning.height)")
        let wide = try capture(PlayerEpisodeSourceStartOptions(startsFromBeginning: .constant(false),
            requiresSavedPosition: true), width: 640, size: .large, name: "wide-start")
        #expect(wide.width == 640 && wide.height > 100)
    }

    @Test func aCompactRefusalKeepsTheNoticeAndRecoveryWithoutAnotherButtonRow() throws {
        var attempts = 0
        let old = try capture(PreviousRefusal(), name: "before-warning-largest")
        let recovery = try capture(PlayerEpisodeSourceAdmissionNotice(error: .resumePositionUnavailable,
            onUseBeginning: { attempts += 1 }, onDismiss: { attempts += 1 }), name: "recovery-largest")
        let incompatible = try capture(PlayerEpisodeSourceAdmissionNotice(error: .sourceUnavailableInExpandedView,
            onUseBeginning: nil, onDismiss: { attempts += 1 }), name: "pick-another-largest")
        #expect(recovery.height < old.height && incompatible.height < recovery.height)
        #expect(attempts == 0)
        print("QA_SOURCE_WARNING old=\(old.height) recovery=\(recovery.height) alternate=\(incompatible.height)")
    }

    private struct PreviousStartOptions: View {
        var body: some View {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Text("Start Position").font(.headline)
                FlowLayout(spacing: VPSpace.tight) {
                    Button {} label: {
                        Label("Use Saved Position", systemImage: "checkmark.circle.fill")
                            .fixedSize(horizontal: false, vertical: true)
                    }.buttonStyle(VPButtonStyle(kind: .primary))
                    Button {} label: {
                        Label("Start from Beginning", systemImage: "backward.end")
                            .fixedSize(horizontal: false, vertical: true)
                    }.buttonStyle(VPButtonStyle(kind: .secondary))
                }
                Text("Resume on the matching version. If the saved time is unavailable, playback won’t start.")
                    .font(.callout).foregroundStyle(VPColor.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private struct PreviousRefusal: View {
        var body: some View {
            VStack(alignment: .leading, spacing: VPSpace.tight) {
                Label("Your saved position is no longer available.", systemImage: "exclamationmark.circle")
                    .font(.callout).foregroundStyle(VPColor.warning).fixedSize(horizontal: false, vertical: true)
                FlowLayout(spacing: VPSpace.tight, wrapsWideItems: true) {
                    Button {} label: {
                        Label("Start from Beginning", systemImage: "backward.end")
                            .fixedSize(horizontal: false, vertical: true)
                    }.buttonStyle(VPButtonStyle(kind: .secondary))
                    Button {} label: { Image(systemName: "xmark") }.buttonStyle(VPButtonStyle(kind: .icon))
                }
            }
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(VPColor.warning.opacity(0.12), in: RoundedRectangle(cornerRadius: 12))
        }
    }

    private func capture(_ body: some View, width: CGFloat = 420, size: DynamicTypeSize = .accessibility5,
                         name: String) throws -> CGSize {
        let renderer = ImageRenderer(content: body.padding(12).frame(width: width)
            .background(Color(red: 0.08, green: 0.13, blue: 0.19)).environment(\.colorScheme, .dark)
            .environment(\.dynamicTypeSize, size))
        renderer.scale = 2
        let image = try #require(renderer.cgImage)
        #if canImport(UIKit)
        if let path = ProcessInfo.processInfo.environment["VPSTUDIO_SILENT_SOURCE_CHROME_OUTPUT"] {
            let folder = URL(fileURLWithPath: path, isDirectory: true)
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            try #require(UIImage(cgImage: image).pngData()).write(to: folder.appending(path: name + ".png"))
        }
        #endif
        return .init(width: CGFloat(image.width) / renderer.scale, height: CGFloat(image.height) / renderer.scale)
    }
}
