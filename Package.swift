// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Zeus",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "ZeusApp", targets: ["ZeusApp"]),
        .executable(name: "ZeusHelper", targets: ["ZeusHelper"]),
        .executable(name: "zeus", targets: ["ZeusCLI"]),
        .library(name: "ZeusCore", targets: ["ZeusCore"]),
    ],
    targets: [
        .target(
            name: "ZeusCore",
            dependencies: [],
            linkerSettings: [
                .linkedFramework("Foundation"),
                .linkedFramework("Security"),
            ]
        ),
        .target(
            name: "ZeusDesktop",
            dependencies: ["ZeusCore"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("ApplicationServices"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreText"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Vision"),
            ]
        ),
        .target(
            name: "ZeusBrain",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusVoice"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreText"),
                .linkedFramework("VideoToolbox"),
                .linkedLibrary("sqlite3"),
            ]
        ),
        .target(
            name: "ZeusVoice",
            dependencies: ["ZeusCore"],
            linkerSettings: [
                .linkedFramework("AVFoundation"),
                .linkedFramework("Speech"),
            ]
        ),
        .target(
            name: "ZeusMCP",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusBrain", "ZeusVoice"]
        ),
        .executableTarget(
            name: "ZeusCLI",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusBrain", "ZeusVoice", "ZeusMCP"]
        ),
        .executableTarget(
            name: "ZeusHelper",
            dependencies: ["ZeusCore", "ZeusDesktop"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("Carbon"),
            ]
        ),
        .executableTarget(
            name: "ZeusApp",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusBrain", "ZeusVoice", "ZeusMCP", "ZeusUI"],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .target(
            name: "ZeusUI",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusBrain", "ZeusVoice", "ZeusMCP"],
            resources: [
                .copy("Resources/BlossomSurface.metal"),
                .copy("Resources/DockMotionBlur.metal"),
            ],
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("QuartzCore"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(
            name: "ZeusCoreTests",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusBrain", "ZeusVoice", "ZeusMCP", "ZeusUI"],
            exclude: ["Fixtures"]
        ),
    ]
)
