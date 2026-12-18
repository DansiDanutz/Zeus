// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "Zeus",
    platforms: [
        .macOS(.v15)
    ],
    products: [
        .executable(name: "ZeusApp", targets: ["ZeusApp"]),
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
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusVoice"]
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
            linkerSettings: [
                .linkedFramework("AppKit"),
                .linkedFramework("SwiftUI"),
            ]
        ),
        .testTarget(
            name: "ZeusCoreTests",
            dependencies: ["ZeusCore", "ZeusDesktop", "ZeusBrain", "ZeusVoice", "ZeusMCP", "ZeusUI"]
        ),
    ]
)
