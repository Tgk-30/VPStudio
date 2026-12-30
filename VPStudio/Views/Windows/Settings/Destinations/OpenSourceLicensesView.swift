import SwiftUI
import Libavcodec

/// Third-party software that ships inside VPStudio and the terms it ships
/// under. FFmpeg is LGPL-2.1-or-later and dynamically linked, so the licence
/// text, the exact build configuration and how to get the source are shown.
struct OpenSourceComponent: Identifiable, Equatable {
    let name: String
    let licence: String
    let use: String
    let source: String
    var id: String { name }

    static let all: [OpenSourceComponent] = [
        .init(name: "FFmpeg 6.1.7", licence: "LGPL 2.1 or later",
              use: "Reading and decoding video, audio and subtitles.",
              source: "https://ffmpeg.org/releases/ffmpeg-6.1.7.tar.xz"),
        .init(name: "dav1d 1.5.5", licence: "BSD 2-Clause",
              use: "AV1 decoding, inside FFmpeg.", source: "https://code.videolan.org/videolan/dav1d"),
        .init(name: "edge264", licence: "BSD 3-Clause",
              use: "Decodes both views of progressive 3D video.",
              source: "https://github.com/tvlabs/edge264/tree/97f92e03d0fd809b9c79f04e67aa1c45bdd13275"),
        .init(name: "Depth Anything V2 Small F16", licence: "Apache 2.0",
              use: "Estimates depth for the 2D to 3D option.",
              source: "https://huggingface.co/apple/coreml-depth-anything-v2-small"),
        .init(name: "GRDB.swift", licence: "MIT", use: "The library database.", source: "https://github.com/groue/GRDB.swift"),
        .init(name: "yyjson", licence: "MIT", use: "Fast JSON reading.", source: "https://github.com/ibireme/yyjson"),
        .init(name: "Swift Collections", licence: "Apache 2.0", use: "Data structures.",
              source: "https://github.com/apple/swift-collections"),
        .init(name: "Swift Crypto", licence: "Apache 2.0", use: "Cryptography.", source: "https://github.com/apple/swift-crypto"),
        .init(name: "Swift ASN.1", licence: "Apache 2.0", use: "Certificate parsing.", source: "https://github.com/apple/swift-asn1"),
        .init(name: "Swift Transformers", licence: "Apache 2.0", use: "On-device AI models.",
              source: "https://github.com/huggingface/swift-transformers"),
        .init(name: "Swift Jinja", licence: "Apache 2.0", use: "AI prompt templates.",
              source: "https://github.com/huggingface/swift-jinja"),
    ]
}

enum OpenSourceLicences {
    /// The licence FFmpeg itself reports at runtime, so the screen can't drift
    /// from what actually shipped.
    static var ffmpegLicence: String { String(cString: avcodec_license()) }
    static var ffmpegConfiguration: String { String(cString: avcodec_configuration()) }

    static var lgplText: String? {
        Bundle.main.url(forResource: "FFmpeg-LGPL-2.1", withExtension: "txt")
            .flatMap { try? String(contentsOf: $0, encoding: .utf8) }
    }

    static let notices = Bundle.main.url(forResource: "ThirdPartyNotices", withExtension: "txt")
        .flatMap { try? String(contentsOf: $0, encoding: .utf8) }?
        .components(separatedBy: "\n\n━━ ") ?? []

    /// TMDB's API terms (section 3) require this exact notice and the TMDB
    /// logo, less prominent than VPStudio's own marks.
    static let tmdbNotice = "This application uses TMDB and the TMDB APIs but is not endorsed, certified, or otherwise approved by TMDB."
    static let tmdbSource = "Movie and TV information and images come from TMDB when a TMDB key is set. Streaming listings by region come from JustWatch via TMDB."
    static let omdbSource = "Ratings and title details come from OMDb when an OMDb key is set. VPStudio is not affiliated with OMDb."

    static let sourceOffer = """
        VPStudio uses modified FFmpeg shared libraries. The link above is the upstream source. \
        Ask the developer for the corresponding source, including the patches and build script \
        (tools/native-engine/build-ffmpeg-lgpl.sh). See LGPL section 6 for replacement or relinking \
        requirements and your rights to modify the library and debug your changes.
        """
}

struct OpenSourceLicensesView: View {
    @State private var showsLGPL = false
    @State private var showsNotices = false

    var body: some View {
        List {
            Button("All third-party notices") { showsNotices = true }
            Section {
                ForEach(OpenSourceComponent.all) { component in
                    VStack(alignment: .leading, spacing: VPSpace.tight) {
                        HStack {
                            Text(component.name).font(VPFont.bodyEmphasis)
                            Spacer()
                            Text(component.licence).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        }
                        Text(component.use).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                        Text(component.source).font(VPFont.caption).foregroundStyle(VPColor.textTertiary)
                            .textSelection(.enabled)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            Section("Catalog data") {
                VStack(alignment: .leading, spacing: VPSpace.tight) {
                    Image("TMDBAttributionLogo")
                        .resizable()
                        .scaledToFit()
                        .frame(height: 14)
                        .accessibilityLabel("TMDB")
                    Text(OpenSourceLicences.tmdbNotice).font(VPFont.caption)
                    Text(OpenSourceLicences.tmdbSource).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                }
                .accessibilityElement(children: .combine)
                Text(OpenSourceLicences.omdbSource).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
            }
            Section("FFmpeg") {
                LabeledContent("Reported licence", value: OpenSourceLicences.ffmpegLicence)
                Text(OpenSourceLicences.sourceOffer).font(VPFont.caption).foregroundStyle(VPColor.textSecondary)
                Button("Show the LGPL 2.1 licence") { showsLGPL = true }
                DisclosureGroup("Build configuration") {
                    Text(OpenSourceLicences.ffmpegConfiguration)
                        .font(.caption.monospaced()).foregroundStyle(VPColor.textSecondary).textSelection(.enabled)
                }
            }
        }
        .navigationTitle("Open-Source Licences")
        .sheet(isPresented: $showsNotices) {
            NavigationStack {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: VPSpace.normal) {
                        if OpenSourceLicences.notices.isEmpty {
                            Text("The notices are missing from this build.")
                        }
                        ForEach(OpenSourceLicences.notices.indices, id: \.self) { index in
                            Text(verbatim: OpenSourceLicences.notices[index])
                                .font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    .padding()
                }
                .navigationTitle("All third-party notices")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsNotices = false }.buttonStyle(VPBarButtonStyle(isText: true)) } }
            }
        }
        .sheet(isPresented: $showsLGPL) {
            NavigationStack {
                ScrollView {
                    Text(OpenSourceLicences.lgplText ?? "The licence text is missing from this build.")
                        .font(.caption.monospaced()).padding().textSelection(.enabled)
                }
                .navigationTitle("GNU LGPL 2.1")
                .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { showsLGPL = false }.buttonStyle(VPBarButtonStyle(isText: true)) } }
            }
        }
    }
}
