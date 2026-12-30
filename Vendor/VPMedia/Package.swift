// swift-tools-version:5.9
import PackageDescription

// VPStudio's FFmpeg: LGPL-2.1-or-later dynamic frameworks (plus dav1d, BSD-2,
// inside Libavcodec), built by tools/native-engine/build-ffmpeg-lgpl.sh from
// FFmpeg 6.1.7. No GPL or version-3 components. Module names match FFmpegKit's,
// so code importing Libavcodec etc. builds unchanged.
let package = Package(
    name: "VPMedia",
    platforms: [.visionOS(.v1)],
    products: [
        .library(name: "VPMedia", targets: ["VPMedia", "CEdge264"]),
    ],
    targets: [
        .target(
            name: "VPMedia",
            dependencies: ["CEdge264", "Libavcodec", "Libavfilter", "Libavformat", "Libavutil", "Libswresample", "Libswscale"],
            linkerSettings: [
                .linkedFramework("AudioToolbox"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("VideoToolbox"),
                .linkedLibrary("z"),
                .linkedLibrary("bz2"),
                .linkedLibrary("iconv"),
            ]
        ),
        // edge264.c is a unity build: its included .c files must not compile again.
        .target(name: "CEdge264", exclude: ["upstream", "PROVENANCE.md"], sources: ["CEdge264.c"]),
        .binaryTarget(name: "Libavcodec", path: "Frameworks/Libavcodec.xcframework"),
        .binaryTarget(name: "Libavfilter", path: "Frameworks/Libavfilter.xcframework"),
        .binaryTarget(name: "Libavformat", path: "Frameworks/Libavformat.xcframework"),
        .binaryTarget(name: "Libavutil", path: "Frameworks/Libavutil.xcframework"),
        .binaryTarget(name: "Libswresample", path: "Frameworks/Libswresample.xcframework"),
        .binaryTarget(name: "Libswscale", path: "Frameworks/Libswscale.xcframework"),
    ]
)
