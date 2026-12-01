// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "xpnd",
    platforms: [.macOS(.v14)],
    dependencies: [
        .package(url: "https://github.com/sparkle-project/Sparkle", exact: "2.10.1"),
        .package(url: "https://github.com/jpsim/Yams", exact: "6.2.2"),
    ],
    targets: [
        .executableTarget(
            name: "xpnd",
            dependencies: [
                .product(name: "Sparkle", package: "Sparkle"),
                .product(name: "Yams", package: "Yams"),
                "GhosttyKit",
                "xpndRDP",
            ],
            linkerSettings: [
                // Sparkle.framework goes in the app's Contents/Frameworks.
                .unsafeFlags(["-Xlinker", "-rpath", "-Xlinker", "@executable_path/../Frameworks"]),
                // What libghostty (Zig, static) links against: its renderer, fonts and keyboard layouts.
                .linkedFramework("Metal"), .linkedFramework("QuartzCore"), .linkedFramework("CoreText"),
                .linkedFramework("CoreVideo"), .linkedFramework("IOSurface"), .linkedFramework("Carbon"),
                .linkedLibrary("c++"),
            ]
        ),
        // libghostty, built by `make ghostty` (bin/build-ghostty.sh); git-ignored.
        .binaryTarget(name: "GhosttyKit", path: "vendor/GhosttyKit.xcframework"),
        // Static FreeRDP and OpenSSL, built by `make freerdp` (bin/build-freerdp.sh); git-ignored.
        .binaryTarget(name: "FreeRDP", path: "vendor/FreeRDP.xcframework"),
        // The only target that includes FreeRDP's headers.
        .target(
            name: "xpndRDP",
            dependencies: ["FreeRDP"],
            linkerSettings: [
                .linkedFramework("Cocoa"), .linkedFramework("IOKit"),
                .linkedFramework("CoreAudio"), .linkedFramework("AudioToolbox"),
                // FreeRDP decodes H.264 with VideoToolbox (WITH_APPLE_VIDEOTOOLBOX, on by default).
                .linkedFramework("VideoToolbox"),
                // Pulled in with the Mac client: rdpsnd's AVAudioEngine output and zlib.
                .linkedFramework("AVFoundation"), .linkedLibrary("z"),
                // The common client's macOS file clipboard (client_cliprdr_file_apple.m) uses UTType.
                .linkedFramework("UniformTypeIdentifiers"),
            ]
        ),
        .testTarget(name: "xpndTests", dependencies: ["xpnd", "xpndRDP"]),
    ]
)
