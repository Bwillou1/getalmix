// swift-tools-version: 6.0
import PackageDescription

let package = Package(
    name: "SiliconVideoEngine",
    platforms: [
        .macOS(.v14)
    ],
    products: [
        .executable(name: "sve", targets: ["SiliconVideoEngine"])
    ],
    targets: [
        .executableTarget(
            name: "SiliconVideoEngine",
            swiftSettings: [
                .unsafeFlags(["-O", "-whole-module-optimization"], .when(configuration: .release))
            ],
            linkerSettings: [
                .linkedFramework("Metal"),
                .linkedFramework("MetalKit"),
                .linkedFramework("MetalFX"),
                .linkedFramework("CoreVideo"),
                .linkedFramework("CoreMedia"),
                .linkedFramework("CoreImage"),
                .linkedFramework("CoreGraphics"),
                .linkedFramework("AVFoundation"),
                .linkedFramework("AVFAudio"),
                .linkedFramework("VideoToolbox"),
                .linkedFramework("Vision"),
                .linkedFramework("ScreenCaptureKit"),
                .linkedFramework("Speech"),
                .linkedFramework("Accelerate"),
                .linkedFramework("Network"),
                .linkedFramework("FoundationModels")
            ]
        )
    ]
)
