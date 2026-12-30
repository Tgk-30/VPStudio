import Foundation
import SwiftUI
import Testing
@testable import VPStudio

/// The licences screen must match what actually ships: FFmpeg's own reported
/// licence, the bundled LGPL text, and every resolved Swift package.
@MainActor
@Suite("Open-source licences", .serialized)
struct OpenSourceLicencesTests {
    @Test func ffmpegReportsLGPLAndTheLicenceTextShips() throws {
        #expect(OpenSourceLicences.ffmpegLicence.contains("LGPL version 2.1 or later"), "\(OpenSourceLicences.ffmpegLicence)")
        let text = try #require(OpenSourceLicences.lgplText)
        #expect(text.contains("GNU LESSER GENERAL PUBLIC LICENSE") && text.contains("Version 2.1"))
        #expect(!OpenSourceLicences.ffmpegConfiguration.contains("--enable-gpl"))
        let ffmpeg = try #require(OpenSourceComponent.all.first { $0.name.hasPrefix("FFmpeg") })
        #expect(ffmpeg.licence == "LGPL 2.1 or later")
    }

    @Test func appBundleDeclaresLocalNetworkAccessAndPrivacyReasons() throws {
        let description = Bundle.main.object(forInfoDictionaryKey: "NSLocalNetworkUsageDescription") as? String
        #expect(description?.contains("YAWF") == true)
        let url = try #require(Bundle.main.url(forResource: "PrivacyInfo", withExtension: "xcprivacy"))
        let data = try Data(contentsOf: url)
        let manifest = try #require(try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
        #expect(manifest["NSPrivacyTracking"] as? Bool == false)
        let apis = try #require(manifest["NSPrivacyAccessedAPITypes"] as? [[String: Any]])
        for (category, reasons) in ["UserDefaults": ["CA92.1"], "SystemBootTime": ["35F9.1"],
                                    "DiskSpace": ["E174.1", "85F4.1"], "FileTimestamp": ["C617.1", "3B52.1"]] {
            let api = apis.first { $0["NSPrivacyAccessedAPIType"] as? String == "NSPrivacyAccessedAPICategory" + category }
            let declared = try #require(api?["NSPrivacyAccessedAPITypeReasons"] as? [String])
            #expect(Set(declared) == Set(reasons))
        }
        let collected = try #require(manifest["NSPrivacyCollectedDataTypes"] as? [[String: Any]])
        for kind in ["UserID", "ProductInteraction", "OtherUserContent"] {
            let record = collected.first { $0["NSPrivacyCollectedDataType"] as? String == "NSPrivacyCollectedDataType" + kind }
            #expect(record?["NSPrivacyCollectedDataTypeTracking"] as? Bool == false)
            #expect(record?["NSPrivacyCollectedDataTypeLinked"] as? Bool == true)
        }
    }

    @Test func bundledNoticesIncludeEachLibraryAndOpenFromSettings() async throws {
        let url = try #require(Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt"))
        let notices = try String(contentsOf: url, encoding: .utf8)
        #expect(!notices.contains("KSPlayer") && !notices.contains("GNU GENERAL PUBLIC LICENSE"))
        for component in OpenSourceComponent.all {
            #expect(notices.contains(component.name), "Missing notices for \(component.name)")
        }
        for phrase in ["VideoLAN and dav1d authors", "Gwendal Roué", "YaoYuan", "The SwiftCrypto Project",
                       "Hugging Face SAS", "Apache License", "GNU LESSER GENERAL PUBLIC LICENSE"] {
            #expect(notices.contains(phrase), "Missing attribution or terms: \(phrase)")
        }
        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { OpenSourceLicensesView() }, height: 3_000)
        defer { host.close() }
        let ready = await SwiftUIViewDiagnosticHost.waitUntil {
            host.accessibleText().contains { $0.contains("All third-party notices") }
        }
        try #require(ready)
        #expect(host.activate("All third-party notices"))
        let opened = await SwiftUIViewDiagnosticHost.waitUntil {
            host.presentedText().contains { $0.contains("FFmpeg 6.1.7") }
        }
        #expect(opened)
    }

    @Test func stereoAndDepthHaveTheirOwnAttributions() {
        for (name, licence) in [("edge264", "BSD 3-Clause"), ("Depth Anything V2 Small F16", "Apache 2.0")] {
            let entries = OpenSourceComponent.all.filter { $0.name == name }
            #expect(entries.count == 1)
            #expect(entries.first?.licence == licence)
            #expect(entries.first?.source.hasPrefix("https://") == true)
        }
    }

    @Test func everyResolvedPackageIsListed() throws {
        let root = TestSourceTree.url(#filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent()
        let resolved = root.appendingPathComponent(
            "VPStudio.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved")
        let pins = try #require(try JSONSerialization.jsonObject(with: Data(contentsOf: resolved)) as? [String: Any])["pins"]
            as? [[String: Any]]
        let sources = OpenSourceComponent.all.map { $0.source.lowercased() }
        for pin in try #require(pins) {
            let location = try #require(pin["location"] as? String).lowercased()
            let repository = location.hasSuffix(".git") ? String(location.dropLast(4)) : location
            #expect(sources.contains(repository), "\(repository) ships but isn't on the licences screen")
        }
        #expect(!sources.contains { $0.contains("ffmpegkit") }, "GPL FFmpegKit must not come back")
    }

    /// VPStudio ships no GPL code: no component on the screen is GPL (LGPL
    /// FFmpeg is distinct from GPL), and the app links no KSPlayer.
    @Test func nothingThatShipsIsGPL() {
        for component in OpenSourceComponent.all {
            #expect(!component.licence.hasPrefix("GPL"), "\(component.name) is \(component.licence)")
        }
        #expect(!OpenSourceComponent.all.contains { $0.name.localizedCaseInsensitiveContains("KSPlayer") })
        #expect(NSClassFromString("KSPlayer.KSMEPlayer") == nil && NSClassFromString("KSPlayer.KSPlayerLayer") == nil)
        let frameworks = (try? FileManager.default.contentsOfDirectory(atPath: Bundle.main.privateFrameworksPath ?? "")) ?? []
        #expect(!frameworks.contains { $0.localizedCaseInsensitiveContains("KSPlayer") || $0.contains("FFmpegKit") }, "\(frameworks)")
    }

    @Test func aboutLinksToTheLicencesAndTheLGPLTextOpens() async throws {
        let state = AppState(testHooks: .init())
        state.isBootstrapping = false
        let root = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { SettingsView(disablesAutomaticTasks: true) }
            .environment(state), height: 4_000)
        let linked = await SwiftUIViewDiagnosticHost.waitUntil {
            root.accessibleText().contains { $0.hasPrefix("Open-Source Licences") }
        }
        let rootText = root.accessibleText()
        root.close()
        #expect(linked, "\(rootText)")

        let host = SwiftUIViewDiagnosticHost.LiveHost(NavigationStack { OpenSourceLicensesView() }, height: 3_000)
        defer { host.close() }
        var text: [String] = []
        await SwiftUIViewDiagnosticHost.waitUntil {
            text = host.accessibleText()
            return text.contains { $0.hasPrefix("Show the LGPL 2.1 licence") }
                && text.contains { $0.contains("FFmpeg") } && text.contains { $0.contains("GRDB.swift") }
        }
        #expect(text.contains { $0.contains("FFmpeg 6.1.7") && $0.contains("LGPL 2.1 or later") }, "\(text)")
        #expect(text.contains { $0.contains("GRDB.swift") && $0.contains("MIT") }, "\(text)")
        #expect(host.activate("Show the LGPL 2.1 licence"))
        for _ in 0..<30 where !host.presentedText().contains(where: { $0.contains("LESSER GENERAL PUBLIC") }) {
            try? await Task.sleep(for: .milliseconds(100))
        }
        #expect(host.presentedText().contains { $0.contains("LESSER GENERAL PUBLIC") }, "\(host.presentedText().prefix(5))")
    }
}
